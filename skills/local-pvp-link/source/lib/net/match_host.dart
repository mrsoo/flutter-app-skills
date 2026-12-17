// lib/net/match_host.dart
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../game/duel_game.dart';
import '../game/versus.dart';
import 'link_timing.dart';
import 'protocol.dart';
import 'transport.dart';

/// Chủ phòng trận giao hữu (spec giao hữu, mục 3): trận thật chạy ở [game]; thao tác của khách nạp vào bộ đọc bên phải
/// ngay khi tới (lọc trùng theo số thứ tự); thao tác của chính chủ phòng giữ lại nửa độ trễ khứ hồi rồi mới có hiệu lực
/// (công bằng độ trễ, mục 3.3); mỗi khung gửi sự kiện hiệu ứng (tin cậy), gửi ảnh chụp theo nhịp đường truyền cho
/// phép ([MatchLink.shotHz], Wi-Fi 30 lần mỗi giây), mỗi giây một ping, lặng quá 250 ms thì một nhịp tim (gói
/// nhanh); độ trễ đo được hiện ở HUD và đi kèm ảnh chụp sang khách. Giữa
/// trận không nghe gói hợp lệ nào quá 3 giây (hay kết nối đóng, khách chào về) là mất kết nối: thôi gửi, gỡ móc khỏi
/// game, báo [onLost]; không ai thắng thua.
class MatchHost {
  MatchHost({required this.game, required this.link, required this.clock, this.onLost});

  static const double pingEveryMs = 1000;

  /// Nhịp tim: chưa có ảnh chụp (chưa dựng người) thì cứ chừng ấy không gửi gói nhanh nào là gửi một gói thao tác rỗng,
  /// để khách không chỉ nghe ping mỗi giây (rơi liền hai ping là quá 3 giây, báo mất nhầm).
  static const double beatEveryMs = 250;

  /// Số ping chờ pong tối đa (ping cũ hơn coi như rơi).
  static const _pingsKept = 8;

  final DuelGame game;
  final MatchLink link;

  /// Đồng hồ ms đơn điệu của máy này (app: `Stopwatch`; test: giờ của mạng giả). Đóng dấu giờ gửi ảnh chụp: phải là
  /// giờ thật, không phải giờ trận (giờ trận đứng lúc khựng đòn, bộ đệm ảnh của khách sẽ lệch).
  final double Function() clock;

  /// Mất kết nối giữa trận (gọi một lần); màn trận đặt lại được sau khi dựng.
  VoidCallback? onLost;

  final latency = LatencyMeter();
  final _delay = InputDelay();
  final _watch = LinkWatch();
  final _inputs = SeqFilter();
  final _fx = <FxEvent>[];

  /// Ping đã gửi chưa có pong: số thứ tự → giờ gửi (pong phải trả đúng cả hai mới tính).
  final _pings = <int, double>{};
  int _seq = 0, _pingSeq = 0;
  double? _nextShot, _nextPing;
  double _lastFast = -1e9;
  bool _running = false, _lost = false, _overSent = false;

  bool get lost => _lost;

  void start() {
    if (_running) return;
    _running = true;
    _watch.seen(clock());
    game
      ..onTouch = ((t) => _delay.push(t, clock()))
      ..fxOut = _fx.add
      ..onTick = _tick;
    link
      ..onDatagram = _onDatagram
      ..onMessage = _onMessage;
    game.versusResult.addListener(_onResult);
    // kết nối đóng (khách đi, mạng đứt hẳn): không chờ đủ 3 giây
    link.done.then((_) => _lose());
  }

  /// Thôi nối (hết trận, rời màn, mất kết nối): gỡ mọi móc khỏi game và kết nối, từ đây không gửi gì nữa; kết nối vẫn
  /// mở cho sảnh nhận lại (đấu lại).
  void stop() {
    if (!_running) return;
    _running = false;
    game
      ..onTouch = null
      ..fxOut = null
      ..onTick = null;
    link
      ..onDatagram = null
      ..onMessage = null;
    game.versusResult.removeListener(_onResult);
    _fx.clear();
    // thao tác của chủ phòng đang giữ nửa độ trễ thì bỏ: nối lại không nhả thao tác cũ
    _delay.clear();
  }

  void _onDatagram(Uint8List b) {
    if (!_running) return;
    // chỉ gói giải được mới tính là còn nghe: gói rác không giữ kết nối sống
    switch (datagramKind(b)) {
      case DgKind.inputs:
        final items = tryDecodeInputs(b);
        if (items == null) return;
        _watch.seen(clock());
        // khách gửi kèm vài thao tác gần nhất: thao tác đã nạp (hay gói cũ tới muộn) thì bỏ
        for (final (seq, t) in items) {
          if (_inputs.fresh(seq)) game.remoteTouch(t);
        }
      case DgKind.pong:
        if (tryDecodePing(b) case (final seq, final sent)) {
          _watch.seen(clock());
          _onPong(seq, sent);
        }
      case DgKind.shot || DgKind.shotCompact || DgKind.ping || null:
        break;
    }
  }

  void _onPong(int seq, double sent) {
    final at = _pings[seq];
    // pong lạ (số chưa gửi, giờ gửi không khớp) thì bỏ
    if (at == null || sent != at) return;
    _pings.remove(seq);
    latency.add(clock() - at);
    game.pingMs = latency.rtt.round();
    // đo trên máy thật (flutter attach, bản profile): mỗi giây một dòng
    if (kProfileMode) debugPrint('MatchHost rtt ${latency.rtt.toStringAsFixed(1)} ms');
  }

  void _onMessage(NetMsg m) {
    if (!_running) return;
    _watch.seen(clock());
    switch (m) {
      case ByeMsg():
        _lose();
      // khách đầu hàng: chủ phòng thắng cả trận, tin hết trận đi như thường ([_onResult])
      case SurrenderMsg():
        game.versusConcede(mine: false);
      default:
        break;
    }
  }

  /// Chủ phòng đầu hàng: khách thắng cả trận, tin hết trận (mang cờ đầu hàng) đi như thường. Đã có kết quả, đã thôi nối
  /// thì bỏ.
  void surrender() {
    if (_running) game.versusConcede(mine: true);
  }

  /// Cuối mỗi khung của trận: nhả thao tác đã giữ đủ, gửi sự kiện, ảnh chụp, ping tới hạn, canh mất kết nối.
  void _tick() {
    final now = clock();
    for (final t in _delay.due(now, latency.halfRtt)) {
      game.localTouch(t);
    }
    if (_fx.isNotEmpty) {
      link.send(FxBatchMsg(List.of(_fx)));
      _fx.clear();
    }
    if (game.inFight && now >= (_nextShot ??= now)) {
      final shot = game.versusShot(_seq++, now);
      _sendFast(link.compactShots ? encodeShotCompact(shot) : encodeShot(shot), now);
      // nhịp ảnh do đường truyền cho (Wi-Fi 30; BLE 30 hay 20 theo hàng chờ), đọc lại mỗi ảnh; hạn kế tính từ hạn cũ
      // nên đổi nhịp không trôi, không gửi dồn
      _nextShot = _after(_nextShot!, 1000 / math.max(1, link.shotHz), now);
    }
    if (now >= (_nextPing ??= now)) {
      _pings[_pingSeq] = now;
      if (_pings.length > _pingsKept) _pings.remove(_pings.keys.first);
      _sendFast(encodePing(DgKind.ping, _pingSeq++, now), now);
      _nextPing = _after(_nextPing!, pingEveryMs, now);
    }
    if (now - _lastFast >= beatEveryMs) _sendFast(encodeInputs(const []), now);
    if (_watch.expired(now)) _lose();
  }

  void _sendFast(Uint8List b, double now) {
    _lastFast = now;
    link.sendFast(b);
  }

  /// Hạn kế của nhịp đều [every] (khung 60 Hz vẫn ra đúng 30 ảnh mỗi giây); khung bị kẹt lâu thì không gửi dồn bù.
  static double _after(double due, double every, double now) {
    final next = due + every;
    return next < now ? now + every : next;
  }

  void _onResult() {
    final r = game.versusResult.value;
    if (r == null || _overSent || !_running) return;
    _overSent = true;
    link.send(OverMsg(hostWon: r.won, hostScore: r.myScore, guestScore: r.theirScore, surrendered: r.surrendered));
  }

  /// Mất kết nối giữa trận: huỷ trận (không kết quả), thôi gửi, báo màn trận. Đã hết trận (có kết quả) thì không còn là
  /// mất kết nối giữa trận: thẻ kết quả giữ nguyên, màn tự về sảnh.
  void _lose() {
    if (_lost || !_running || game.versusResult.value != null) return;
    _lost = true;
    stop();
    onLost?.call();
  }
}
