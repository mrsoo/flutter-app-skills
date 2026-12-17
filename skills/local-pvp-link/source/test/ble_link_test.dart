// test/ble_link_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/app/progress.dart';
import 'package:one_blade/net/ble_channel.dart';
import 'package:one_blade/net/ble_fake.dart';
import 'package:one_blade/net/ble_frame.dart';
import 'package:one_blade/net/ble_link.dart';
import 'package:one_blade/net/ble_radio.dart';
import 'package:one_blade/net/protocol.dart';

/// Hai đầu [BleLink] trên một cặp ống của [air], giờ theo không khí giả, tick tay.
(BleLink, BleLink, FakeBlePipe, FakeBlePipe) linkPair(FakeBleAir air) {
  final (p, q) = air.pair();
  return (
    BleLink(p, clock: () => air.now, autoTick: false),
    BleLink(q, clock: () => air.now, autoTick: false),
    p,
    q,
  );
}

/// Chạy [ms] ms giờ giả, mỗi 5 ms giao khung tới hạn và tick hai đầu; nhường vòng sự kiện để tương lai (ghi giữ,
/// đóng) chạy tiếp.
Future<void> run(FakeBleAir air, List<BleLink> links, int ms) async {
  for (var t = 0; t < ms; t += 5) {
    air
      ..now += 5
      ..flush();
    for (final l in links) {
      l.tick();
    }
    await Future<void>.delayed(Duration.zero);
  }
}

Uint8List shot(int i) => Uint8List(370)
  ..[0] = DgKind.shot.index
  ..[1] = i & 0xff
  ..[2] = i >> 8;

HelloMsg hello(String name) =>
    HelloMsg(card: PlayerCard.of(Progress()..setHeroName(name)), udpPort: 0, net: kNetVersion, catalog: kCatalog);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('lời nhắn qua JSON đi đúng thứ tự; udpPort 0; nhịp ảnh mặc định 30', () async {
    final air = FakeBleAir(latencyMs: 30);
    final (a, b, _, _) = linkPair(air);
    final got = <NetMsg>[];
    b.onMessage = got.add;
    a
      ..send(hello('An'))
      ..send(const ChallengeMsg(bestOf: 3, region: 'dojo'))
      ..send(const StartMsg(seed: 9));
    await run(air, [a, b], 200);
    expect(got.map((m) => m.runtimeType), [HelloMsg, ChallengeMsg, StartMsg]);
    expect((got[0] as HelloMsg).card.name, 'An');
    expect((a.udpPort, a.shotHz), (0, 30));
  });

  test('MTU 185, trễ 30 ms, rơi 10%, lắc 20 ms: 60 lời nhắn đủ, đúng thứ tự; gói nhanh tới nguyên vẹn hay không tới',
      () async {
    final air = FakeBleAir(latencyMs: 30, jitterMs: 20, loss: .1, seed: 4);
    final (a, b, _, _) = linkPair(air);
    final got = <int>[], fast = <Uint8List>[];
    b
      ..onMessage = ((m) => got.add((m as StartMsg).seed))
      ..onDatagram = fast.add;
    for (var i = 0; i < 60; i++) {
      a
        ..send(StartMsg(seed: i))
        ..sendFast(shot(i));
      await run(air, [a, b], 35);
    }
    await run(air, [a, b], 3000);
    expect(got, [for (var i = 0; i < 60; i++) i]);
    expect(fast.length, inInclusiveRange(25, 60));
    for (final f in fast) {
      final i = f[1] | (f[2] << 8);
      expect(f, shot(i));
    }
    expect((a.closed, b.closed), (false, false));
  });

  test('lời nhắn hỏng (không phải JSON, loại lạ), khung rác: bỏ, liên kết sống, lời nhắn sau vẫn tới', () async {
    final air = FakeBleAir();
    final (_, q) = air.pair();
    final b = BleLink(q, clock: () => air.now, autoTick: false);
    final got = <NetMsg>[];
    b.onMessage = got.add;
    // một đầu kênh giả làm máy kia, bơm thẳng khung vào ống
    final peer = BleChannel(maxFrame: 182, onMessage: (_) {}, onFast: (_) {}, onClosed: (_) {});
    peer
      ..send(Uint8List.fromList(utf8.encode('not json')), 0)
      ..send(Uint8List.fromList(utf8.encode(jsonEncode({'t': 'weird'}))), 0)
      ..send(Uint8List.fromList(utf8.encode(jsonEncode(const ByeMsg().toJson()))), 0);
    for (final junk in [Uint8List(0), Uint8List.fromList([9, 9, 9, 9, 9]), Uint8List(2)]) {
      q.inject(junk);
    }
    for (Uint8List? f; (f = peer.take(0)) != null;) {
      q.inject(f!);
    }
    expect(got.single, isA<ByeMsg>());
    expect(b.closed, isFalse);
  });

  test('đóng có chào: lời chào về tới trước khi đầu kia biết đóng; đầu kia biết đóng ngay, không chờ 3 giây', () async {
    final air = FakeBleAir(latencyMs: 30);
    final (a, b, _, _) = linkPair(air);
    final got = <NetMsg>[];
    b.onMessage = got.add;
    a.send(const ByeMsg());
    final closing = a.close();
    expect(a.closed, isTrue, reason: 'đóng là báo đóng ngay ở máy mình');
    await run(air, [a, b], 300);
    await closing;
    expect(got.single, isA<ByeMsg>());
    expect(b.closed, isTrue);
  });

  test('đầu kia cắt ống (mất sóng, tắt Bluetooth): kết nối báo đóng', () async {
    final air = FakeBleAir(latencyMs: 30);
    final (a, _, _, q) = linkPair(air);
    await q.close();
    await run(air, [a], 100);
    expect(a.closed, isTrue);
  });

  test('lời nhắn không được báo nhận quá 3 giây: đóng (mất kết nối); dưới 3 giây thì chưa', () async {
    final air = FakeBleAir(latencyMs: 30);
    final (a, b, _, _) = linkPair(air);
    air.cut = true;
    a.send(const StartMsg(seed: 1));
    await run(air, [a, b], 2900);
    expect(a.closed, isFalse);
    await run(air, [a, b], 200);
    expect(a.closed, isTrue);
  });

  test('nhịp ảnh: radio đầy (ghi bị giữ) thì ảnh dồn quá 2, hạ 20; thông thoáng 5 giây thì về 30', () async {
    final air = FakeBleAir(latencyMs: 10);
    final (a, b, p, _) = linkPair(air);
    p.hold = true;
    // ghi bị giữ: ảnh đầu (và các khung đi lọt cửa sổ ghi) nằm lại; ảnh sau dồn dần tới quá 2 thì hạ nhịp
    var n = 0;
    while (a.shotHz == 30 && n < 12) {
      a.sendFast(shot(n++));
    }
    expect(a.shotHz, 20);
    expect(n, greaterThan(2), reason: 'dồn 2 ảnh chưa phải quá 2');
    p
      ..hold = false
      ..release();
    await run(air, [a, b], 50);
    for (var i = 20; i < 20 + 160; i++) {
      a.sendFast(shot(i));
      await run(air, [a, b], 35);
    }
    expect(a.shotHz, 30);
  });

  test('ảnh gọn (BLE gửi dạng gọn) cũng lấy mẫu nhịp: ghi bị giữ thì hạ 20', () {
    final air = FakeBleAir(latencyMs: 10);
    final (a, _, p, _) = linkPair(air);
    expect(a.compactShots, isTrue);
    p.hold = true;
    var n = 0;
    while (a.shotHz == 30 && n < 12) {
      a.sendFast(Uint8List(180)
        ..[0] = DgKind.shotCompact.index
        ..[1] = n++);
    }
    expect((a.shotHz, n), (20, 3));
  });

  /// Một đầu [BleLink] mà đầu kia im (không báo nhận gói nhanh): giao đủ trần gói đang bay rồi ảnh sau bị giữ trong
  /// Dart. Trả số khung đã ghi lúc ảnh bị giữ.
  Future<(BleLink, FakeBlePipe, int)> capped(FakeBleAir air) async {
    final (p, _) = air.pair();
    final a = BleLink(p, clock: () => air.now, autoTick: false);
    for (var i = 0; i < BleChannel.fastFlightCap; i++) {
      a.sendFast(shot(i));
      air.now += 10;
    }
    final w = p.written.length;
    a.sendFast(shot(99));
    expect(p.written.length, w, reason: 'đủ trần gói đang bay: ảnh mới chờ trong Dart');
    return (a, p, w);
  }

  test('ảnh bị hạn mức giữ lại: tick đẩy ra khi hạn mức nhả, không cần ảnh mới', () async {
    final air = FakeBleAir();
    final (a, p, w) = await capped(air);
    air.now += BleChannel.fastStallMs;
    expect(p.written.length, w, reason: 'chưa tick thì chưa ai đẩy');
    a.tick();
    expect(p.written.length, greaterThan(w));
    // khung đầu của ảnh: sau phần đầu khung là byte loại rồi số ảnh
    expect(p.written[w][kBleHeader + 1], 99, reason: 'ảnh bị giữ là ảnh ra dây');
  });

  test('ảnh bị hạn mức giữ lại: nhận báo nhận gói nhanh thì đẩy ra ngay', () async {
    final air = FakeBleAir();
    final (_, p, w) = await capped(air);
    final peer = BleChannel(maxFrame: 182, onMessage: (_) {}, onFast: (_) {}, onClosed: (_) {});
    for (final f in p.written) {
      peer.receive(f, air.now);
    }
    p.inject(peer.take(air.now)!);
    expect(p.written.length, greaterThan(w));
  });

  test('người nhận gói nhanh ném lỗi: bỏ gói, liên kết sống, lời nhắn sau vẫn tới', () async {
    final air = FakeBleAir(latencyMs: 10);
    final (a, b, _, _) = linkPair(air);
    final got = <NetMsg>[];
    b
      ..onDatagram = ((_) => throw StateError('boom'))
      ..onMessage = got.add;
    a.sendFast(shot(1));
    await run(air, [a, b], 50);
    a.send(const StartMsg(seed: 5));
    await run(air, [a, b], 50);
    expect((got.single as StartMsg).seed, 5);
    expect((a.closed, b.closed), (false, false));
  });

  test('ống ghi lỗi (ném ngay hay tương lai lỗi): kết nối báo đóng, không ném ra ngoài', () async {
    for (final sync in [true, false]) {
      final pipe = _BrokenPipe(sync: sync);
      final a = BleLink(pipe, clock: () => 0, autoTick: false);
      a.send(const StartMsg(seed: 1));
      await Future<void>.delayed(Duration.zero);
      expect(a.closed, isTrue, reason: 'sync: $sync');
      expect(pipe.closedByLink, isTrue);
    }
  });

  test('giờ mặc định, tự tick: lời nhắn đi về, đóng thì thôi tick', () async {
    final air = FakeBleAir(auto: true);
    final (p, q) = air.pair();
    final a = BleLink(p), b = BleLink(q);
    final got = Completer<NetMsg>();
    b.onMessage = got.complete;
    a.send(const StartMsg(seed: 7));
    expect((await got.future.timeout(const Duration(seconds: 2)) as StartMsg).seed, 7);
    await a.close();
    await b.done.timeout(const Duration(seconds: 2));
    expect((a.closed, b.closed), (true, true));
  });

  test('ống giữ lần ghi quá 3 giây, chỉ có gói nhanh: đóng (mất kết nối); dưới 3 giây thì chưa', () async {
    final air = FakeBleAir(latencyMs: 10);
    final (a, _, p, _) = linkPair(air);
    p.hold = true;
    a.sendFast(shot(1));
    await run(air, [a], 2900);
    expect(a.closed, isFalse);
    await run(air, [a], 200);
    expect(a.closed, isTrue);
  });

  test('người nhận lời nhắn ném lỗi: bỏ lỗi, vẫn báo nhận (không mất kết nối), lời nhắn sau vẫn tới', () async {
    final air = FakeBleAir(latencyMs: 30);
    final (a, b, _, _) = linkPair(air);
    final got = <int>[];
    b.onMessage = (m) {
      final seed = (m as StartMsg).seed;
      if (seed == 1) throw StateError('boom');
      got.add(seed);
    };
    a
      ..send(const StartMsg(seed: 1))
      ..send(const StartMsg(seed: 2));
    await run(air, [a, b], 3500);
    expect(got, [2]);
    expect((a.closed, b.closed), (false, false));
  });

  test('dòng khung của ống báo lỗi hay kết thúc: kết nối báo đóng', () async {
    for (final end in [true, false]) {
      final pipe = _BrokenPipe(sync: true);
      final a = BleLink(pipe, clock: () => 0, autoTick: false);
      end ? await pipe.endFrames() : pipe.failFrames();
      await Future<void>.delayed(Duration.zero);
      expect(a.closed, isTrue, reason: 'end: $end');
      expect(pipe.closedByLink, isTrue);
    }
  });

  test('lặng (không lời nhắn nào): mỗi giây một lời nhắn rỗng giữ nhịp; đầu kia không nhận gì; 10 giây không ai đóng',
      () async {
    final air = FakeBleAir(latencyMs: 30, loss: .1, seed: 3);
    final (a, b, p, q) = linkPair(air);
    final got = <NetMsg>[];
    a.onMessage = got.add;
    b.onMessage = got.add;
    await run(air, [a, b], 10000);
    expect((a.closed, b.closed), (false, false));
    expect(got, isEmpty, reason: 'lời nhắn giữ nhịp không tới tay người nhận');
    bool keep(Uint8List f) => f[kBleKindAt] == BleKind.reliable.index && f.length == kBleHeader;
    expect(p.written.where(keep).length, greaterThanOrEqualTo(9));
    expect(q.written.where(keep).length, greaterThanOrEqualTo(9));
  });

  for (final quiet in [true, false]) {
    test('đầu kia đi im (peripheral Apple không báo ngắt), ${quiet ? 'lặng' : 'đang có lời nhắn'}: quá 3 giây không '
        'nghe khung nào thì cả hai đầu đóng; dưới 3 giây thì chưa (tính từ khung cuối)', () async {
      final air = FakeBleAir(latencyMs: 30);
      final (a, b, _, _) = linkPair(air);
      // giữ nhịp lúc 2000 ms, khung cuối (báo nhận) tới lúc 2060 ms; cắt ngay sau đó
      await run(air, [a, b], 2065);
      air.cut = true;
      if (!quiet) a.send(const StartMsg(seed: 1));
      await run(air, [a, b], 2900);
      expect((a.closed, b.closed), (false, false));
      await run(air, [a, b], 200);
      expect((a.closed, b.closed), (true, true));
    });
  }

  test('đóng khi lời nhắn chưa được báo nhận mà ống chết: không chờ hết 1 giây', () async {
    final air = FakeBleAir(latencyMs: 30);
    final (a, _, p, _) = linkPair(air);
    air.cut = true;
    a.send(const StartMsg(seed: 1));
    final w = Stopwatch()..start();
    final closing = a.close();
    await Future<void>.delayed(Duration.zero);
    await p.close();
    await closing;
    expect(w.elapsedMilliseconds, lessThan(500));
  });

  group('lý do chặn Bluetooth', () {
    test('iPhone, Mac: tắt, chưa cho quyền, không có Bluetooth; bật thì chạy', () {
      expect(blockOf(RadioState.on), isNull);
      expect(blockOf(RadioState.off), BleBlock.off);
      expect(blockOf(RadioState.unknown), BleBlock.off);
      expect(blockOf(RadioState.unauthorized), BleBlock.denied);
      expect(blockOf(RadioState.unsupported), BleBlock.unsupported);
    });

    test('Android 12 trở lên: thiếu quyền "Thiết bị lân cận" là bị từ chối; định vị tắt không sao', () {
      expect(blockOf(RadioState.on, android: true, sdk: 31, permitted: false), BleBlock.denied);
      expect(blockOf(RadioState.on, android: true, sdk: 34, locationOn: false), isNull);
    });

    test('Android 11 trở xuống: thiếu quyền vị trí, định vị tắt đều chặn', () {
      expect(blockOf(RadioState.on, android: true, sdk: 30, permitted: false), BleBlock.locationDenied);
      expect(blockOf(RadioState.unauthorized, android: true, sdk: 29), BleBlock.locationDenied);
      expect(blockOf(RadioState.on, android: true, sdk: 30, locationOn: false), BleBlock.locationOff);
      expect(blockOf(RadioState.off, android: true, sdk: 26, locationOn: false), BleBlock.off);
      expect(blockOf(RadioState.on, android: true, sdk: 26), isNull);
    });
  });
}

/// Ống hỏng: mọi lần ghi lỗi ([sync]: ném ngay, không thì trả tương lai lỗi).
class _BrokenPipe implements BlePipe {
  _BrokenPipe({required this.sync});

  final bool sync;
  final _in = StreamController<Uint8List>.broadcast();
  final _closed = Completer<void>();
  bool closedByLink = false;

  @override
  int get maxFrame => 182;

  @override
  Stream<Uint8List> get frames => _in.stream;

  @override
  Future<void> get closed => _closed.future;

  @override
  FutureOr<void> write(Uint8List frame) {
    if (sync) throw StateError('radio gone');
    return Future<void>.error(StateError('radio gone'));
  }

  /// Dòng khung kết thúc (thư viện đóng dòng) / báo lỗi.
  Future<void> endFrames() => _in.close();
  void failFrames() => _in.addError(StateError('stream broke'));

  @override
  Future<void> close() async {
    closedByLink = true;
    if (!_closed.isCompleted) _closed.complete();
  }
}
