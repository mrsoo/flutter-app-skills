// lib/net/ble_fake.dart
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'ble_advert.dart';
import 'ble_radio.dart';

/// Không khí giả cho test BLE (như `LoopbackNet`): khung tới sau [latencyMs] cộng lắc tới [jitterMs] (lộn thứ tự được),
/// rơi với xác suất [loss], nhân đôi với xác suất [dup] (giờ [now] do test đẩy, gọi [flush] để giao); [cut] cắt hẳn.
/// [auto]: giao ở microtask kế, trễ 0 (test sảnh). Mỗi ống ghi tối đa [maxFrame] byte (MTU 185 trừ 3).
class FakeBleAir {
  FakeBleAir(
      {this.latencyMs = 0,
      this.jitterMs = 0,
      this.loss = 0,
      this.dup = 0,
      this.maxFrame = 182,
      int seed = 1,
      this.auto = false})
    : _rnd = math.Random(seed);

  final double latencyMs, jitterMs, loss, dup;
  final int maxFrame;
  final bool auto;
  final math.Random _rnd;
  double now = 0;
  bool cut = false;
  int _order = 0;
  final _queue = <(double, int, void Function())>[];
  final _radios = <FakeBleRadio>[];

  /// Mọi ống đã mở trong không khí này (test đếm khung đã ghi).
  final pipes = <FakeBlePipe>[];

  void _post(void Function() f, {bool lossy = true}) {
    if (cut) return;
    if (lossy && loss > 0 && _rnd.nextDouble() < loss) return;
    final copies = lossy && dup > 0 && _rnd.nextDouble() < dup ? 2 : 1;
    for (var i = 0; i < copies; i++) {
      _queue.add((now + latencyMs + (jitterMs > 0 ? _rnd.nextDouble() * jitterMs : 0), _order++, f));
    }
    if (auto) scheduleMicrotask(flush);
  }

  /// Giao mọi khung đã tới hạn, sớm trước.
  void flush() {
    while (true) {
      (double, int, void Function())? best;
      for (final e in _queue) {
        if (e.$1 <= now && (best == null || e.$1 < best.$1 || (e.$1 == best.$1 && e.$2 < best.$2))) best = e;
      }
      if (best == null) return;
      _queue.remove(best);
      best.$3();
    }
  }

  /// Hai đầu một ống GATT.
  (FakeBlePipe, FakeBlePipe) pair() {
    final a = FakeBlePipe._(this), b = FakeBlePipe._(this);
    a._peer = b;
    b._peer = a;
    pipes
      ..add(a)
      ..add(b);
    return (a, b);
  }

  /// Radio của một máy trong không khí này.
  FakeBleRadio radio() {
    final r = FakeBleRadio._(this);
    _radios.add(r);
    return r;
  }

  /// Một lượt phát sóng: mọi máy đang dò thấy mọi máy đang phát (trừ chính mình).
  void beacon() {
    for (final r in _radios) {
      if (!r.scanning) continue;
      for (final o in _radios) {
        final a = o.advert;
        if (!identical(o, r) && a != null) r._sightings.add(BleSighting(o, a));
      }
    }
  }
}

class FakeBlePipe implements BlePipe {
  FakeBlePipe._(this._air);

  final FakeBleAir _air;
  late FakeBlePipe _peer;
  final _in = StreamController<Uint8List>.broadcast(sync: true);
  final _closed = Completer<void>();
  final _held = <(Completer<void>, void Function())>[];

  /// Radio đầy: lần ghi trả tương lai, khung chỉ ra không khí khi [release].
  bool hold = false;

  /// Mọi khung đã ghi (test đếm).
  final written = <Uint8List>[];

  @override
  int get maxFrame => _air.maxFrame;

  @override
  Stream<Uint8List> get frames => _in.stream;

  @override
  Future<void> get closed => _closed.future;

  @override
  FutureOr<void> write(Uint8List frame) {
    if (_closed.isCompleted) throw StateError('FakeBlePipe: closed');
    written.add(frame);
    final copy = Uint8List.fromList(frame);
    void post() => _air._post(() {
      if (!_peer._closed.isCompleted) _peer._in.add(copy);
    });
    if (!hold) {
      post();
      return null;
    }
    final c = Completer<void>();
    _held.add((c, post));
    return c.future;
  }

  /// Nhả các lần ghi đang giữ: khung ra không khí, tương lai xong.
  void release() {
    for (final (c, post) in [..._held]) {
      post();
      c.complete();
    }
    _held.clear();
  }

  /// Chỉ cho test: đưa khung thô vào như nhận từ đầu kia.
  void inject(Uint8List frame) => _in.add(frame);

  @override
  Future<void> close() async {
    if (_closed.isCompleted) return;
    _closed.complete();
    _air._post(() {
      if (!_peer._closed.isCompleted) _peer._closed.complete();
    }, lossy: false);
  }
}

class FakeBleRadio implements BleRadio {
  FakeBleRadio._(this._air);

  final FakeBleAir _air;
  final _sightings = StreamController<BleSighting>.broadcast(sync: true);
  final _accepted = StreamController<BlePipe>.broadcast(sync: true);
  final _blocks = StreamController<BleBlock?>.broadcast(sync: true);
  Uint8List Function()? _presence;

  /// Lý do chặn [ready] trả về (null: chạy được); đổi giữa chừng bằng [power].
  BleBlock? block;

  /// Bluetooth đổi trạng thái giữa chừng ([b] null: bật lại): như máy thật, tắt thì mất máy chủ GATT, phát sóng, dò;
  /// báo [blocks].
  void power(BleBlock? b) {
    if (b == block) return;
    block = b;
    if (b != null) {
      advert = null;
      scanning = false;
      _presence = null;
    }
    _blocks.add(b);
  }

  /// Máy này nối không tới (đã đi mà sóng chưa báo, app sập).
  bool unreachable = false;

  @override
  bool rescans = false;

  int reads = 0;
  bool scanning = false;
  BleAdvert? advert;

  @override
  Stream<BleSighting> get sightings => _sightings.stream;

  @override
  Stream<BlePipe> get accepted => _accepted.stream;

  @override
  Stream<BleBlock?> get blocks => _blocks.stream;

  @override
  Future<BleBlock?> ready() async => block;

  @override
  Future<void> startScan() async {
    scanning = true;
    if (_air.auto) scheduleMicrotask(_air.beacon);
  }

  @override
  Future<void> stopScan() async => scanning = false;

  @override
  Future<void> advertise(BleAdvert a) async {
    advert = a;
    if (_air.auto) scheduleMicrotask(_air.beacon);
  }

  @override
  Future<void> stopAdvertise() async => advert = null;

  @override
  Future<void> serve(Uint8List Function() presence) async => _presence = presence;

  @override
  Future<void> unserve() async => _presence = null;

  FakeBleRadio _reach(Object handle) {
    final o = handle as FakeBleRadio;
    if (o.unreachable || o._presence == null || _air.cut) throw StateError('FakeBleRadio: unreachable');
    return o;
  }

  @override
  Future<Uint8List> readPresence(Object handle) async {
    reads++;
    return Uint8List.fromList(_reach(handle)._presence!());
  }

  @override
  Future<BlePipe> open(Object handle) async {
    final o = _reach(handle);
    final (mine, theirs) = _air.pair();
    o._accepted.add(theirs);
    return mine;
  }
}
