// test/ble_discovery_test.dart
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/app/progress.dart';
import 'package:one_blade/net/ble_advert.dart';
import 'package:one_blade/net/ble_discovery.dart';
import 'package:one_blade/net/ble_fake.dart';
import 'package:one_blade/net/ble_link.dart';
import 'package:one_blade/net/ble_radio.dart';
import 'package:one_blade/net/ble_transport.dart';
import 'package:one_blade/net/lobby_controller.dart';
import 'package:one_blade/net/protocol.dart';
import 'package:one_blade/net/transport.dart';

Presence pres(String id, {bool busy = false}) =>
    Presence(id: id, name: 'N$id', crest: 'c', sword: 's', blade: 'b', busy: busy, catalog: kCatalog);

/// Hai máy dò nhau trên không khí giả, giờ theo [air], không hẹn giờ (test gọi `sweep`, `air.beacon`).
class Two {
  Two() {
    ra = air.radio();
    rb = air.radio();
    da = BleDiscovery(ra, clock: () => air.now, timers: false);
    db = BleDiscovery(rb, clock: () => air.now, timers: false);
    da.peers.listen((p) => seen = p);
  }

  final air = FakeBleAir();
  late final FakeBleRadio ra, rb;
  late final BleDiscovery da, db;
  List<Peer> seen = const [];

  Future<void> start() async {
    await ra.serve(() => da.presenceBytes);
    await rb.serve(() => db.presenceBytes);
    await da.start(pres('1'));
    await db.start(pres('2'));
    await beacon();
  }

  Future<void> beacon() async {
    air.beacon();
    await pumpEventQueue();
  }
}

void main() {
  test('thấy nhau: phát, dò, đọc hiện diện; địa chỉ ble:<mã máy>; không thấy chính mình', () async {
    final t = Two();
    await t.start();
    expect(t.seen.single.presence.name, 'N2');
    expect(t.seen.single.address, 'ble:${bleTag('2')}');
    expect(t.da.handleOf(t.seen.single), same(t.rb));
    expect(t.ra.advert!.tag, bleTag('1'));
  });

  test('đổi hiện diện (bận): số phiên bản đổi, máy kia đọc lại; cùng phiên bản thì không đọc lại', () async {
    final t = Two();
    await t.start();
    await t.beacon();
    await t.beacon();
    expect(t.ra.reads, 1);
    t.db.update(pres('2', busy: true));
    await pumpEventQueue();
    expect(t.rb.advert!.ver, 1);
    await t.beacon();
    expect(t.ra.reads, 2);
    expect(t.seen.single.presence.busy, isTrue);
    // gói hiện diện y hệt: không đổi số phiên bản
    t.db.update(pres('2', busy: true));
    await pumpEventQueue();
    expect(t.rb.advert!.ver, 1);
  });

  test('im quá 4 giây (không còn thấy gói phát sóng) thì bỏ khỏi danh sách; đúng 4 giây thì chưa', () async {
    final t = Two();
    await t.start();
    t.air.now = 4000;
    t.da.sweep();
    expect(t.seen, hasLength(1));
    t.air.now = 4001;
    t.da.sweep();
    expect(t.seen, isEmpty);
    // thấy lại thì hiện lại
    await t.beacon();
    expect(t.seen, hasLength(1));
  });

  test('nối đọc hỏng: ẩn, không đọc lại khi chưa đổi gì; im quá 4 giây rồi thấy lại thì đọc lại', () async {
    final t = Two();
    t.rb.unreachable = true;
    await t.start();
    expect(t.seen, isEmpty);
    await t.beacon();
    expect(t.ra.reads, 1);
    t.air.now = 5000;
    t.da.sweep();
    t.rb.unreachable = false;
    await t.beacon();
    expect(t.ra.reads, 2);
    expect(t.seen.single.presence.name, 'N2');
  });

  test('gói hiện diện hỏng hay không khớp mã máy trong gói phát sóng: bỏ, không ném lỗi', () async {
    final t = Two();
    await t.start();
    await t.rb.serve(() => Uint8List.fromList(utf8.encode(jsonEncode(pres('9').toJson()))));
    t.db.update(pres('2', busy: true));
    await pumpEventQueue();
    await t.beacon();
    expect(t.seen, isEmpty);
    await t.rb.serve(() => Uint8List.fromList([1, 2, 3]));
    t.db.update(pres('2'));
    await pumpEventQueue();
    await t.beacon();
    expect(t.seen, isEmpty);
  });

  test('bận thì thôi dò, vẫn phát (máy khác thấy mình bận); hết bận thì dò lại', () async {
    final t = Two();
    await t.start();
    t.db.update(pres('2', busy: true));
    await pumpEventQueue();
    expect(t.rb.scanning, isFalse);
    expect(t.rb.advert, isNotNull);
    t.db.update(pres('2'));
    await pumpEventQueue();
    expect(t.rb.scanning, isTrue);
  });

  test('hết bận: người thấy từ trước lúc bận không hiện như danh sách mới, phải thấy lại gói phát sóng mới hiện (không '
      'đọc lại nếu cùng phiên bản); người đã đi lúc mình bận thì không hiện', () async {
    final t = Two();
    await t.start();
    expect(t.seen.single.presence.name, 'N2');
    final reads = t.ra.reads;
    t.da.update(pres('1', busy: true));
    await pumpEventQueue();
    expect(t.ra.scanning, isFalse);
    t.da.update(pres('1'));
    await pumpEventQueue();
    expect(t.ra.scanning, isTrue);
    expect(t.seen, isEmpty, reason: 'chưa nghe lại thì chưa biết họ còn đó');
    await t.beacon();
    expect(t.seen.single.presence.name, 'N2');
    expect(t.ra.reads, reads, reason: 'cùng phiên bản: không đọc lại');
    // bận lần nữa; máy kia đi trong lúc mình bận
    t.da.update(pres('1', busy: true));
    await pumpEventQueue();
    await t.db.stop();
    t.da.update(pres('1'));
    await pumpEventQueue();
    await t.beacon();
    expect(t.seen, isEmpty);
    t.air.now += BleDiscovery.goneMs + 1;
    t.da.sweep();
    expect(t.seen, isEmpty);
  });

  test('dừng: thôi phát, thôi dò, danh sách trống', () async {
    final t = Two();
    await t.start();
    await t.da.stop();
    expect((t.ra.scanning, t.ra.advert), (false, null));
    expect(t.seen, isEmpty);
  });

  test('gói phát sóng của chính mình (máy khác trùng mã) không vào danh sách', () async {
    final t = Two();
    await t.start();
    final r3 = t.air.radio();
    await r3.advertise(BleAdvert(bleTag('1'), 0));
    await r3.serve(() => Uint8List.fromList(utf8.encode(jsonEncode(pres('1').toJson()))));
    await t.beacon();
    expect(t.seen.map((p) => p.presence.id), ['2']);
  });

  group('BleTransport', () {
    test('Bluetooth tắt hay thiếu quyền: start ném BleBlocked đúng lý do, không phát gì', () async {
      final air = FakeBleAir(auto: true);
      final r = air.radio()..block = BleBlock.denied;
      final t = BleTransport(radio: r);
      await expectLater(
          t.start(pres('1')), throwsA(isA<BleBlocked>().having((e) => e.reason, 'reason', BleBlock.denied)));
      expect(r.advert, isNull);
    });

    test('nối tới: hai đầu có BleLink, lời nhắn qua lại; đầu kia nhận ở incoming; dừng thì thôi phát', () async {
      final air = FakeBleAir(auto: true);
      final ra = air.radio(), rb = air.radio();
      final ta = BleTransport(radio: ra), tb = BleTransport(radio: rb);
      final inc = <MatchLink>[];
      tb.incoming.listen(inc.add);
      var peers = <Peer>[];
      ta.peers.listen((p) => peers = p);
      await ta.start(pres('1'));
      await tb.start(pres('2'));
      await pumpEventQueue(times: 100);
      expect(peers.single.presence.id, '2');
      final la = await ta.connect(peers.single);
      await pumpEventQueue(times: 100);
      expect(la, isA<BleLink>());
      expect(inc.single, isA<BleLink>());
      final got = <NetMsg>[];
      inc.single.onMessage = got.add;
      la.send(const StartMsg(seed: 5));
      await pumpEventQueue(times: 100);
      expect((got.single as StartMsg).seed, 5);
      await la.close();
      await pumpEventQueue(times: 100);
      expect(inc.single.closed, isTrue);
      await ta.stop();
      await tb.stop();
      expect((ra.advert, rb.advert), (null, null));
    });

    test('Bluetooth tắt, bật lại: block theo radio, kể cả khi đường truyền đã dừng; mở bị chặn rồi bật lại thì hết '
        'chặn', () async {
      final air = FakeBleAir(auto: true);
      final r = air.radio();
      final t = BleTransport(radio: r, timers: false);
      final seen = <BleBlock?>[];
      t.block.addListener(() => seen.add(t.block.value));
      await t.start(pres('1'));
      r.power(BleBlock.off);
      expect((t.block.value, r.advert, r.scanning), (BleBlock.off, null, false));
      await t.stop();
      r.power(null);
      expect(t.block.value, isNull);
      expect(seen, [BleBlock.off, null]);
      t.dispose();

      final r2 = air.radio()..block = BleBlock.off;
      final t2 = BleTransport(radio: r2, timers: false);
      await expectLater(t2.start(pres('2')), throwsA(isA<BleBlocked>()));
      expect(t2.block.value, BleBlock.off);
      r2.power(null);
      expect(t2.block.value, isNull);
      t2.dispose();
    });

    test('nối hỏng một lần: người đó được đọc lại hiện diện ở gói phát sóng tới (cùng phiên bản), sảnh hiện lại họ',
        () async {
      final air = FakeBleAir(auto: true);
      final ra = air.radio(), rb = air.radio();
      final a = LobbyController(transport: BleTransport(radio: ra, timers: false), progress: Progress(), id: '1');
      final bc = LobbyController(transport: BleTransport(radio: rb, timers: false), progress: Progress(), id: '2');
      await a.start();
      await bc.start();
      await pumpEventQueue(times: 100);
      final p = a.peers.single;
      final reads = ra.reads;
      rb.unreachable = true;
      await expectLater(a.open(p), throwsA(anything));
      expect(a.peers, isEmpty, reason: 'nối hỏng: ẩn');
      rb.unreachable = false;
      air.beacon();
      await pumpEventQueue(times: 100);
      expect(ra.reads, greaterThan(reads), reason: 'cùng phiên bản vẫn đọc lại');
      expect(a.peers.single.presence.id, '2', reason: 'đọc lại được thì hiện lại');
      await a.stop();
      await bc.stop();
    });

    test('nối tới người đã rời tầm (không còn trong danh sách): lỗi', () async {
      final air = FakeBleAir(auto: true);
      final t = BleTransport(radio: air.radio());
      await t.start(pres('1'));
      await expectLater(t.connect(Peer(pres('9'), 'ble:12345', 0)), throwsA(isA<StateError>()));
      await t.stop();
    });
  });
}
