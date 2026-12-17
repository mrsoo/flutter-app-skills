// lib/net/ble_link.dart
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'ble_channel.dart';
import 'ble_frame.dart';
import 'ble_radio.dart';
import 'link_timing.dart';
import 'protocol.dart';
import 'transport.dart';

/// Một kết nối trận qua BLE (spec Bluetooth, mục 4): lời nhắn ([send]) thành JSON UTF-8 đi làn tin cậy của
/// [BleChannel], gói nhanh ([sendFast]) đi làn nhanh; khung ra [BlePipe] với tối đa [writeWindow] lần ghi chưa xong.
/// Nhịp ảnh ([shotHz]) theo [ShotRate]: ngay trước `sendFast` một ảnh chụp, lấy mẫu hàng chờ ảnh cộng 1 (ảnh mới), xem
/// [_shotQueue]. Ảnh gửi dạng gọn ([compactShots]). Đóng ([close]): báo đóng ngay ở máy mình; lời nhắn đã xếp (chào
/// về) đi hết và được báo nhận (tối đa 1 giây), rồi khung chào đóng, rồi cắt ống: đầu kia biết đóng ngay, nghe được
/// lời chào về. [udpPort] là 0.
///
/// Giữ nhịp: peripheral Apple không có sự kiện ngắt, máy kia đi im lặng thì ống không báo gì. Lặng [keepMs] không gửi
/// lời nhắn nào thì gửi một lời nhắn rỗng (đầu kia báo nhận, không giao lên trên); không nghe khung hợp lệ nào quá
/// [quietMs] là mất kết nối. Mọi trạng thái chờ trên kết nối (thẻ đang mở, chờ trả lời, chờ bắt đầu, giữa hai trận)
/// nhờ đó biết máy kia đã đi.
class BleLink with LinkInbox implements MatchLink {
  BleLink(this._pipe, {double Function()? clock, bool autoTick = true}) : _clock = clock ?? _wallMs {
    _heardAt = _sentAt = _clock();
    _ch = BleChannel(maxFrame: _pipe.maxFrame, onMessage: _onMessage, onFast: _onFast, onClosed: (_) => _shut());
    _sub = _pipe.frames.listen((f) {
      if (_dead) return;
      final now = _clock();
      // chỉ khung giải được mới tính là còn nghe: khung rác không giữ kết nối sống
      if (BleFrame.tryDecode(f) != null) _heardAt = now;
      try {
        _ch.receive(f, now);
      } catch (e) {
        // kênh không ném với khung rác; lỡ có thì bỏ khung đó, vẫn đẩy khung chờ (báo nhận) ra dây
        debugPrint('BleLink: receive: $e');
      }
      _drain();
    }, onError: (Object _) => _shut(), onDone: _shut);
    unawaited(_pipe.closed.then((_) => _shut(), onError: (Object _) => _shut()));
    if (autoTick) _timer = Timer.periodic(const Duration(milliseconds: tickMs), (_) => tick());
  }

  /// Số lần ghi chưa xong tối đa cùng lúc (kết quả bản thử, Task 1).
  static const writeWindow = 1;

  /// Nhịp tự gọi [tick] (gửi lại 200 ms của kênh lệch tối đa chừng này).
  static const tickMs = 20;

  /// Một lần ghi chưa xong quá chừng này là ống kẹt: mất kết nối, như lời nhắn không được báo nhận quá
  /// [BleChannel.lostMs] (kênh chỉ canh được khi có lời nhắn đang bay; trận chỉ có gói nhanh thì phải canh ở đây).
  static const double stallMs = BleChannel.lostMs;

  /// Lặng chừng này không gửi lời nhắn nào thì gửi lời nhắn rỗng giữ nhịp (đầu kia nghe khung ít nhất mỗi chừng ấy).
  static const double keepMs = 1000;

  /// Không nghe khung hợp lệ nào quá chừng này là mất kết nối (như canh 3 giây của trận).
  static const double quietMs = BleChannel.lostMs;

  static final _wall = Stopwatch()..start();
  static double _wallMs() => _wall.elapsedMicroseconds / 1000;

  final BlePipe _pipe;
  final double Function() _clock;
  late final BleChannel _ch;
  late final StreamSubscription<Uint8List> _sub;
  Timer? _timer;
  final _rate = ShotRate();
  final _done = Completer<void>();
  Completer<void>? _settled;
  int _inFlight = 0;
  double _writeAt = 0; // lúc giao lần ghi gần nhất trả tương lai (cửa sổ 1: chính là lần ghi đang chờ)
  late double _heardAt, _sentAt; // lúc nghe khung hợp lệ gần nhất, lúc xếp lời nhắn gần nhất (cả lời nhắn giữ nhịp)
  double _loggedAt = 0; // lúc ghi dòng số đo gần nhất (bản profile)
  bool _dead = false, _draining = false;

  @override
  int get udpPort => 0;

  @override
  int get shotHz => _rate.hz;

  @override
  bool get compactShots => true;

  @override
  bool get closed => _done.isCompleted;

  @override
  Future<void> get done => _done.future;

  /// Gửi lại, canh mất (tự gọi mỗi [tickMs]; test tắt `autoTick` và gọi tay theo giờ giả).
  void tick() {
    if (_dead) return;
    final now = _clock();
    if (_inFlight > 0 && now - _writeAt >= stallMs) {
      debugPrint('BleLink: write stalled ${(now - _writeAt).round()} ms, link lost');
      _shut();
      return;
    }
    if (now - _heardAt > quietMs) {
      debugPrint('BleLink: peer silent ${(now - _heardAt).round()} ms, link lost');
      _shut();
      return;
    }
    if (!closed && now - _sentAt >= keepMs) {
      // lời nhắn rỗng giữ nhịp: đầu kia báo nhận (máy này nghe), đầu kia nghe khung (biết máy này còn)
      _sentAt = now;
      _ch.send(Uint8List(0), now);
    }
    _ch.tick(now);
    _drain();
    // bản profile: mỗi giây một dòng số đo của kết nối (chỉnh hằng số trên máy thật); bản phát hành im
    if (kProfileMode && now - _loggedAt >= 1000) {
      _loggedAt = now;
      debugPrint('BleLink: fastRtt ${_ch.fastRtt?.round()} fastBaseRtt ${_ch.fastBaseRtt?.round()} fastBacklog '
          '${_ch.fastBacklog(DgKind.shotCompact.index, now)} shotHz ${_rate.hz} maxFrame ${_pipe.maxFrame}');
    }
  }

  @override
  void send(NetMsg m) {
    if (closed) return;
    final Uint8List bytes;
    try {
      bytes = Uint8List.fromList(utf8.encode(jsonEncode(m.toJson())));
    } catch (e) {
      // lời nhắn không mã hoá được (số không hữu hạn...): bỏ lời nhắn đó, kết nối vẫn sống
      debugPrint('BleLink.send: cannot encode ${m.runtimeType}: $e');
      return;
    }
    final now = _sentAt = _clock();
    _ch.send(bytes, now);
    _drain();
  }

  @override
  void sendFast(Uint8List bytes) {
    if (closed || bytes.isEmpty) return;
    final k = datagramKind(bytes);
    if (k == DgKind.shot || k == DgKind.shotCompact) {
      // lấy trước khi ảnh mới đè ảnh đang chờ
      final now = _clock();
      _rate.sample(_shotQueue(bytes[0], now) + 1, now);
    }
    _ch.sendFast(bytes);
    _drain();
  }

  /// Hàng chờ ảnh loại [kind] lúc [now], chưa tính ảnh mới. [BleChannel.fastBacklog] thấy ảnh chờ trong Dart và ảnh
  /// dồn trong radio đo qua báo nhận (Apple: ghi xong ngay, hàng chờ nằm trong CoreBluetooth), nhưng không tính ảnh
  /// đang ghi dở. Ống giữ lần ghi (radio đầy, kiểu Android) thì ảnh ghi dở kẹt lại mà chưa giao radio xong, báo nhận
  /// không đo được: [BleChannel.pendingFast] (chờ cộng ghi dở) thấy nó. Lấy số lớn hơn; ống thông thì lần ghi xong
  /// nhanh, ảnh ghi dở không đọng tới ảnh sau, số lớn hơn là [BleChannel.fastBacklog].
  int _shotQueue(int kind, double now) => math.max(_ch.fastBacklog(kind, now), _ch.pendingFast(kind));

  void _onMessage(Uint8List data) {
    // lời nhắn rỗng: giữ nhịp, đã báo nhận ở kênh, không giao lên trên
    if (closed || data.isEmpty) return;
    final Object? j;
    try {
      j = jsonDecode(utf8.decode(data));
    } catch (_) {
      debugPrint('BleLink: bad message dropped');
      return;
    }
    // dữ liệu từ đường truyền: chỉ dùng bản giải an toàn
    final m = NetMsg.tryFromJson(j);
    if (m == null) return;
    try {
      deliverMessage(m);
    } catch (e) {
      // người nhận lời nhắn ném lỗi: lời nhắn đã giao (đã báo nhận), không để lỗi thoát ra làm hỏng kênh
      debugPrint('BleLink: message handler: $e');
    }
  }

  void _onFast(Uint8List data) {
    if (closed) return;
    try {
      deliverDatagram(data);
    } catch (e) {
      // người nhận gói nhanh ném lỗi thì bỏ gói đó, không để lỗi thoát ra ngoài
      debugPrint('BleLink: datagram handler: $e');
    }
  }

  /// Đẩy khung ra ống tới khi hết khung hay đủ [writeWindow] lần ghi chưa xong.
  void _drain() {
    if (_draining) return;
    _draining = true;
    try {
      while (!_dead && _inFlight < writeWindow) {
        final f = _ch.take(_clock());
        if (f == null) break;
        final FutureOr<void> r;
        try {
          r = _pipe.write(f);
        } catch (e) {
          _fail(e);
          break;
        }
        if (r is Future<void>) {
          _inFlight++;
          _writeAt = _clock();
          unawaited(r.then((_) {}, onError: _fail).whenComplete(() {
            _inFlight--;
            _drain();
          }));
        }
      }
    } finally {
      _draining = false;
    }
    final s = _settled;
    if (s != null && !s.isCompleted && _ch.settled && _inFlight == 0) s.complete();
  }

  void _fail(Object e, [StackTrace? _]) {
    debugPrint('BleLink: write failed: $e');
    _shut();
  }

  @override
  Future<void> close() async {
    if (closed) return;
    _done.complete();
    // lời nhắn đã xếp (chào về...) đi hết và được báo nhận rồi mới chào đóng: đầu kia biết máy này tự rời
    if (!_dead && !_ch.settled) {
      final s = _settled = Completer<void>();
      _drain();
      await s.future.timeout(const Duration(seconds: 1), onTimeout: () {});
    }
    if (!_dead) {
      try {
        await Future.sync(() => _pipe.write(BleChannel.closeFrame())).timeout(const Duration(milliseconds: 300));
      } catch (_) {}
    }
    _shut();
  }

  /// Cắt hẳn: thôi kênh, thôi nghe, đóng ống; kết nối báo đã đóng.
  void _shut() {
    if (_dead) return;
    _dead = true;
    _ch.shut();
    // [close] đang chờ lời nhắn được báo nhận: ống đã chết, thôi chờ
    final s = _settled;
    if (s != null && !s.isCompleted) s.complete();
    _timer?.cancel();
    unawaited(_sub.cancel());
    unawaited(_pipe.close());
    if (!_done.isCompleted) _done.complete();
  }
}
