// lib/net/match_guest.dart
import 'package:flutter/foundation.dart';

import '../game/duel_game.dart';
import '../game/versus.dart';
import 'link_timing.dart';
import 'protocol.dart';
import 'transport.dart';

/// Khách trận giao hữu (spec giao hữu, mục 3): [game] chạy chế độ bù nhìn. Mỗi thao tác ngón tay gửi đi ngay (không
/// giữ), gói kèm [keep] thao tác gần nhất (gói rơi không làm mất thao tác; chủ phòng lọc trùng theo số thứ tự); không
/// chạm thì cứ [beatEveryMs] gửi lại một gói như nhịp tim. Ảnh chụp nhận về lật trước khi đưa vào game (bộ đệm ảnh bỏ
/// gói cũ, gói trùng theo số thứ tự; độ trễ khứ hồi cho HUD đi kèm ảnh); ping trả pong nguyên số; tin hết trận thành
/// kết quả của máy này (đã lật); đầu hàng thì gửi lời đầu hàng cho chủ phòng ([surrender]). Giữa trận không nghe gì
/// quá 3 giây (hay kết nối đóng, chủ phòng chào về) là mất kết nối: thôi gửi, gỡ móc khỏi game, báo [onLost]; không ai
/// thắng thua.
class MatchGuest {
  MatchGuest({required this.game, required this.link, required this.clock, this.onLost});

  static const keep = 8;
  static const double beatEveryMs = 250;

  final DuelGame game;
  final MatchLink link;

  /// Đồng hồ ms đơn điệu của máy này (app: `Stopwatch`; test: giờ của mạng giả).
  final double Function() clock;

  /// Mất kết nối giữa trận (gọi một lần); màn trận đặt lại được sau khi dựng.
  VoidCallback? onLost;

  final _watch = LinkWatch();
  final _sent = <(int, RingTouch)>[];
  int _seq = 0;
  double _lastBeat = -1e9;
  bool _running = false, _lost = false, _surrendered = false;

  bool get lost => _lost;

  /// Khách đầu hàng: gửi lời đầu hàng cho chủ phòng (chủ phòng nắm luật, đặt kết quả rồi gửi tin hết trận). Chỉ gửi một
  /// lần; đã có kết quả, đã thôi nối thì bỏ. Trả true khi đã gửi. Tin hết trận không tới (rớt mạng) thì canh mất kết
  /// nối như thường.
  bool surrender() {
    if (!_running || _surrendered || game.versusResult.value != null) return false;
    _surrendered = true;
    link.send(const SurrenderMsg());
    return true;
  }

  void start() {
    if (_running) return;
    _running = true;
    _watch.seen(clock());
    game
      ..onTouch = _onTouch
      ..onTick = _tick;
    link
      ..onDatagram = _onDatagram
      ..onMessage = _onMessage;
    // kết nối đóng (chủ phòng đi, mạng đứt hẳn): không chờ đủ 3 giây
    link.done.then((_) => _lose());
  }

  /// Thôi nối (hết trận, rời màn, mất kết nối): gỡ mọi móc khỏi game và kết nối, từ đây không gửi gì nữa; kết nối vẫn
  /// mở cho sảnh nhận lại (đấu lại).
  void stop() {
    if (!_running) return;
    _running = false;
    game
      ..onTouch = null
      ..onTick = null;
    link
      ..onDatagram = null
      ..onMessage = null;
  }

  void _onTouch(RingTouch t) {
    _sent.add((_seq++, t));
    if (_sent.length > keep) _sent.removeAt(0);
    _flush();
  }

  void _flush() {
    _lastBeat = clock();
    link.sendFast(encodeInputs(_sent));
  }

  void _onDatagram(Uint8List b) {
    if (!_running) return;
    // chỉ gói giải được mới tính là còn nghe: gói rác không giữ kết nối sống
    switch (datagramKind(b)) {
      case DgKind.shot || DgKind.shotCompact:
        // Wi-Fi gửi ảnh đầy đủ, Bluetooth gửi ảnh gọn: cùng một đường vào game
        if ((b[0] == DgKind.shot.index ? tryDecodeShot(b) : tryDecodeShotCompact(b)) case final s?) {
          _watch.seen(clock());
          game.pushShot(s.mirrored());
        }
      case DgKind.ping:
        if (tryDecodePing(b) case (final seq, final sent)) {
          _watch.seen(clock());
          link.sendFast(encodePing(DgKind.pong, seq, sent));
        }
      case DgKind.inputs:
        // nhịp tim của chủ phòng (gói thao tác rỗng): chỉ để biết còn nghe
        if (tryDecodeInputs(b) != null) _watch.seen(clock());
      case DgKind.pong || null:
        break;
    }
  }

  void _onMessage(NetMsg m) {
    if (!_running) return;
    _watch.seen(clock());
    switch (m) {
      case FxBatchMsg(:final events):
        game.pushFx(events);
      case OverMsg(:final hostWon, :final hostScore, :final guestScore, :final surrendered):
        game.versusResult.value ??=
            VersusResult(won: !hostWon, myScore: guestScore, theirScore: hostScore, surrendered: surrendered);
      case ByeMsg():
        _lose();
      default:
        break;
    }
  }

  void _tick() {
    final now = clock();
    if (now - _lastBeat >= beatEveryMs) _flush();
    if (_watch.expired(now)) _lose();
  }

  /// Mất kết nối giữa trận: huỷ trận (không kết quả), thôi gửi, báo màn trận. Đã có kết quả thì không còn là mất kết
  /// nối giữa trận.
  void _lose() {
    if (_lost || !_running || game.versusResult.value != null) return;
    _lost = true;
    stop();
    onLost?.call();
  }
}
