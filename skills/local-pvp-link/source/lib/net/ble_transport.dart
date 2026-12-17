// lib/net/ble_transport.dart
import 'dart:async';

import 'package:flutter/foundation.dart';

import 'ble_discovery.dart';
import 'ble_link.dart';
import 'ble_radio.dart';
import 'ble_radio_le.dart';
import 'protocol.dart';
import 'transport.dart';

/// Đường truyền Bluetooth khi không có Wi-Fi (spec Bluetooth): dò người bằng [BleDiscovery]; người thách là central
/// nối vào peripheral của người nhận ([connect]); central nối vào máy này thành kết nối đến ([incoming]). Bluetooth tắt
/// hay thiếu quyền thì [start] ném [BleBlocked]. Radio mặc định ([LeRadio.shared]) tạo lười: iPhone hỏi quyền
/// Bluetooth lúc tạo bộ quản lý, nên chỉ hỏi khi sảnh Bluetooth mở lần đầu.
class BleTransport implements MatchTransport, PresenceHealth, CancellableStart {
  BleTransport({BleRadio? radio, this.clock, this.timers = true}) : _given = radio;

  final BleRadio? _given;

  /// Đồng hồ ms đơn điệu cho dò người và kết nối (null: `Stopwatch` của từng lớp); test đưa giờ giả.
  final double Function()? clock;

  /// Tự hẹn giờ (quét máy im, dò lại, tick kết nối); test giờ giả tắt.
  final bool timers;

  /// Mở ống tới người được thách tối đa chừng này.
  static const openTimeout = Duration(seconds: 5);

  /// Radio mặc định là [LeRadio.shared]: bộ quản lý của thư viện là một cho cả app, mỗi sảnh không tạo radio mới.
  late final BleRadio _radio = _given ?? LeRadio.shared;

  /// Chỉ cho test: radio đang dùng.
  @visibleForTesting
  BleRadio get debugRadio => _radio;
  late final BleDiscovery _disc = BleDiscovery(_radio, clock: clock, timers: timers);
  final _incoming = StreamController<MatchLink>.broadcast();
  StreamSubscription<BlePipe>? _acc;

  /// Một radio chỉ một đường truyền chạy (radio dùng chung cả app): giữ radio từ lúc [start] tới khi [stop] xong. Theo
  /// radio: đường truyền đang giữ.
  static final _owners = Expando<BleTransport>();
  bool _holding = false;

  /// Tăng mỗi lần [stop]: lần mở đang chạy mà đã bị dừng thì thôi mở.
  int _stops = 0;

  /// Lần mở đang chạy; lần dừng đang chạy (gọi [stop] chồng thì chờ chung một lần); [stop] hoàn tất [_cut] để cắt
  /// ngang lúc chờ Bluetooth sẵn sàng (lời xin quyền lần đầu chờ tới 30 giây).
  Future<void>? _starting, _stopping;
  Completer<void>? _cut;

  /// Chỉ cho test: đường truyền này đang giữ radio.
  @visibleForTesting
  bool get debugHoldsRadio => _holding;

  /// Giữ radio. Sảnh mở sau thắng: đường truyền khác đang giữ (sảnh cũ đang đóng dở, hay quên đóng) thì dừng nó, chờ nó
  /// nhả; không có cảnh chờ mãi.
  Future<void> _acquire() async {
    assert(!_holding, 'BleTransport.start: đang chạy, phải stop trước');
    for (var o = _owners[_radio]; o != null && !identical(o, this); o = _owners[_radio]) {
      await o.stop();
    }
    assert(_owners[_radio] == null || identical(_owners[_radio], this),
        'BleTransport: radio đang được đường truyền khác dùng');
    _owners[_radio] = this;
    _holding = true;
  }

  void _release() {
    if (!_holding) return;
    _holding = false;
    if (identical(_owners[_radio], this)) _owners[_radio] = null;
  }

  /// Đã bị dừng từ lúc lần mở này bắt đầu: thôi mở ([stop] dọn phần đã mở).
  void _checkStopped(int stops) {
    if (stops != _stops) throw StateError('BleTransport.start: đã dừng trong lúc mở');
  }

  /// Lý do Bluetooth đang bị chặn (null: chạy được): lần mở gần nhất bị chặn, hay radio báo đổi trạng thái (tắt, bật
  /// lại) kể cả khi đường truyền đã dừng. Sảnh nghe để dừng, hiện màn chặn, và tự mở lại khi Bluetooth bật lại.
  ValueListenable<BleBlock?> get block => _block;
  final _block = ValueNotifier<BleBlock?>(null);
  StreamSubscription<BleBlock?>? _blockSub;

  @override
  Stream<List<Peer>> get peers => _disc.peers;

  @override
  ValueListenable<bool> get presenceOk => _disc.advertOk;

  @override
  Stream<MatchLink> get incoming => _incoming.stream;

  BleLink _link(BlePipe p, String role) {
    // bản profile: ghi số đo trên máy thật (bản phát hành im)
    if (kProfileMode) debugPrint('BleLink open: role $role, maxFrame ${p.maxFrame}');
    return BleLink(p, clock: clock, autoTick: timers);
  }

  @override
  Future<void> start(Presence me) {
    final f = _start(me);
    _starting = f;
    return f.whenComplete(() {
      if (identical(_starting, f)) _starting = null;
    });
  }

  Future<void> _start(Presence me) async {
    final stops = _stops;
    final cut = _cut = Completer<void>();
    await _acquire();
    _checkStopped(stops);
    // nghe Bluetooth đổi trạng thái từ lần mở đầu tới khi bỏ hẳn (cả lúc đã dừng: bật lại thì sảnh mở lại)
    _blockSub ??= _radio.blocks.listen((b) => _block.value = b);
    // chờ Bluetooth sẵn sàng; [stop] cắt ngang được
    final block = await Future.any([_radio.ready(), cut.future.then((_) => null)]);
    _checkStopped(stops);
    _block.value = block;
    if (block != null) {
      _release();
      throw BleBlocked(block);
    }
    _acc = _radio.accepted.listen((p) {
      final l = _link(p, 'peripheral');
      // không ai nhận kết nối đến (sảnh đã thôi nghe): đóng ngay, không để kết nối mồ côi sống nhờ giữ nhịp
      if (!_incoming.hasListener) {
        unawaited(l.close());
        return;
      }
      _incoming.add(l);
    });
    try {
      await _radio.serve(() => _disc.presenceBytes);
      _checkStopped(stops);
      await _disc.start(me);
      _checkStopped(stops);
    } catch (_) {
      // bị dừng giữa chừng: [stop] (đang chờ lần mở này) dọn
      if (stops != _stops) rethrow;
      // mở dở thì nhả hết rồi ném lại lỗi
      unawaited(_acc?.cancel());
      _acc = null;
      await _disc.stop();
      try {
        await _radio.unserve();
      } catch (_) {}
      _release();
      rethrow;
    }
  }

  @override
  void update(Presence me) => _disc.update(me);

  @override
  Future<MatchLink> connect(Peer p) async {
    final h = _disc.handleOf(p);
    if (h == null) throw StateError('BleTransport.connect: ${p.address} không còn trong tầm');
    final f = _radio.open(h);
    try {
      return _link(await f.timeout(openTimeout), 'central');
    } catch (e) {
      // ống mở xong muộn sau khi đã bỏ chờ: đóng nó, không để kết nối thừa với máy kia
      if (e is TimeoutException) unawaited(f.then((p) => p.close(), onError: (Object _) {}));
      // sảnh ẩn người nối hỏng tới khi lúc nghe thấy tăng: đọc lại hiện diện ở gói phát sóng tới (cùng phiên bản cũng
      // đọc), đọc được thì người đó hiện lại
      _disc.reread(p);
      rethrow;
    }
  }

  @override
  Future<void> stop() => _stopping ??= _stop().whenComplete(() => _stopping = null);

  Future<void> _stop() async {
    _stops++;
    // cắt ngang lúc chờ Bluetooth sẵn sàng; chờ lần mở đang chạy dừng lại (các lệnh radio đều có hạn) rồi mới dọn
    final c = _cut;
    if (c != null && !c.isCompleted) c.complete();
    final s = _starting;
    if (s != null) {
      try {
        await s;
      } catch (_) {}
    }
    // thôi nhận kết nối đến trước tiên: central nối vào lúc đang dừng không thành kết nối mồ côi
    // không chờ huỷ đăng ký (như sảnh): luồng phát chung huỷ ngay, tương lai nó trả về hoàn tất ở vùng gốc
    unawaited(_acc?.cancel());
    _acc = null;
    // không giữ radio (chưa mở, mở hỏng): không đụng radio, đường truyền khác có thể đang dùng nó
    if (!_holding) return;
    await _disc.stop();
    try {
      await _radio.unserve();
    } catch (_) {}
    _release();
  }

  /// Bỏ hẳn đường truyền (sảnh đóng, sau [stop]).
  void dispose() {
    unawaited(_blockSub?.cancel());
    _blockSub = null;
    _block.dispose();
    _disc.dispose();
  }
}
