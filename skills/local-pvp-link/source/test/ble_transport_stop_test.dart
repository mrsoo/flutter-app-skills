// test/ble_transport_stop_test.dart
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/app/progress.dart';
import 'package:one_blade/app/screens/duel_lobby_screen.dart';
import 'package:one_blade/net/ble_advert.dart';
import 'package:one_blade/net/ble_discovery.dart';
import 'package:one_blade/net/ble_fake.dart';
import 'package:one_blade/net/ble_radio.dart';
import 'package:one_blade/net/ble_transport.dart';
import 'package:one_blade/net/lobby_controller.dart';
import 'package:one_blade/net/loopback_transport.dart';
import 'package:one_blade/net/net_route.dart';
import 'package:one_blade/net/protocol.dart';
import 'package:one_blade/net/transport.dart';

Presence pres(String id) => Presence(id: id, name: 'N$id', crest: 'c', sword: 's', blade: 'b', catalog: kCatalog);

/// Radio giả bọc [FakeBleRadio], giữ được từng lệnh như radio thật treo: mở ống, thôi dò, phát; đưa ống đến tay.
class GateRadio implements BleRadio {
  GateRadio(this.inner);

  final FakeBleRadio inner;
  Completer<void>? openGate, stopScanGate, advertiseGate, readyGate;
  final _accepted = StreamController<BlePipe>.broadcast(sync: true);
  int stopScans = 0, stopAdverts = 0;

  /// Số lần phát tới sẽ hỏng (radio ném lỗi); số lần đã thử phát.
  int failAdverts = 0, adverts = 0;

  /// Số đường truyền đang phục vụ GATT trên radio này (serve chưa unserve), cao nhất từng có.
  int serving = 0, maxServing = 0;

  /// Đưa một ống đến như central vừa nối vào.
  void accept(BlePipe p) => _accepted.add(p);

  @override
  Future<BleBlock?> ready() async {
    await readyGate?.future;
    return inner.ready();
  }
  @override
  Stream<BleSighting> get sightings => inner.sightings;
  @override
  Stream<BleBlock?> get blocks => inner.blocks;
  @override
  Stream<BlePipe> get accepted => StreamGroup.merge(inner.accepted, _accepted.stream);
  @override
  bool get rescans => false;
  @override
  Future<void> startScan() => inner.startScan();
  @override
  Future<void> stopScan() async {
    stopScans++;
    await stopScanGate?.future;
    await inner.stopScan();
  }

  @override
  Future<void> advertise(BleAdvert a) async {
    adverts++;
    await advertiseGate?.future;
    if (failAdverts > 0) {
      failAdverts--;
      throw StateError('advertise failed');
    }
    await inner.advertise(a);
  }

  @override
  Future<void> stopAdvertise() async {
    stopAdverts++;
    await inner.stopAdvertise();
  }

  @override
  Future<void> serve(Uint8List Function() presence) {
    serving++;
    if (serving > maxServing) maxServing = serving;
    return inner.serve(presence);
  }

  @override
  Future<void> unserve() {
    if (serving > 0) serving--;
    return inner.unserve();
  }
  @override
  Future<Uint8List> readPresence(Object handle) => inner.readPresence(handle);
  @override
  Future<BlePipe> open(Object handle) async {
    await openGate?.future;
    return inner.open(handle);
  }
}

/// Gộp hai luồng phát chung (đủ cho test này).
abstract final class StreamGroup {
  static Stream<T> merge<T>(Stream<T> a, Stream<T> b) {
    late StreamController<T> c;
    final subs = <StreamSubscription<T>>[];
    c = StreamController<T>.broadcast(
        sync: true,
        onListen: () => subs.addAll([a.listen(c.add), b.listen(c.add)]),
        onCancel: () {
          for (final s in subs) {
            unawaited(s.cancel());
          }
          subs.clear();
        });
    return c.stream;
  }
}

/// Hỏi Wi-Fi giả; [on] đổi được giữa chừng.
class _Wifi implements WifiProbe {
  _Wifi(this.on);

  bool on;

  @override
  Future<bool> hasWifi() async => on;
}

void main() {
  test('kết nối đến khi không ai nghe incoming: đóng ngay (không thành kết nối mồ côi sống nhờ giữ nhịp)', () async {
    final air = FakeBleAir(auto: true);
    final ra = air.radio(), rb = air.radio();
    final ta = BleTransport(radio: ra), tb = BleTransport(radio: rb);
    var peers = <Peer>[];
    ta.peers.listen((p) => peers = p);
    await ta.start(pres('1'));
    await tb.start(pres('2'));
    await pumpEventQueue(times: 100);
    final la = await ta.connect(peers.single);
    await pumpEventQueue(times: 100);
    // tb không ai nghe incoming: kết nối của tb đóng, khung chào đóng tới ta
    expect(la.closed, isTrue);
    await ta.stop();
    await tb.stop();
  });

  test('dừng: thôi nhận kết nối đến trước tiên; central nối vào lúc đang dừng không thành kết nối', () async {
    final air = FakeBleAir(auto: true);
    final r = GateRadio(air.radio());
    final t = BleTransport(radio: r);
    final inc = <MatchLink>[];
    t.incoming.listen(inc.add);
    await t.start(pres('1'));
    r.stopScanGate = Completer<void>();
    final stopping = t.stop();
    await pumpEventQueue();
    // dò đang thôi (radio chậm): một central nối vào lúc này
    final (pipe, other) = air.pair();
    r.accept(pipe);
    await pumpEventQueue();
    expect(inc, isEmpty);
    r.stopScanGate!.complete();
    await stopping;
    await other.close();
  });

  testWidgets('nối quá 5 giây (bỏ chờ) mà ống mở xong muộn: ống muộn bị đóng, máy kia thấy đóng', (tester) async {
    final air = FakeBleAir(auto: true);
    final ra = GateRadio(air.radio()), rb = air.radio();
    final ta = BleTransport(radio: ra, timers: false), tb = BleTransport(radio: rb, timers: false);
    var peers = <Peer>[];
    ta.peers.listen((p) => peers = p);
    final inc = <BlePipe>[];
    rb.accepted.listen(inc.add);
    // tb có người nghe kết nối đến (không thì tb tự đóng kết nối đến, che mất điều cần thử)
    tb.incoming.listen((_) {});
    await ta.start(pres('1'));
    await tb.start(pres('2'));
    await tester.pump();
    ra.openGate = Completer<void>();
    Object? err;
    unawaited(ta.connect(peers.single).then((_) {}, onError: (Object e) => err = e));
    await tester.pump(const Duration(milliseconds: 4900));
    expect(err, isNull);
    await tester.pump(const Duration(milliseconds: 200));
    expect(err, isA<TimeoutException>());
    ra.openGate!.complete();
    await tester.pump();
    var closed = false;
    unawaited(inc.single.closed.then((_) => closed = true));
    await tester.pump();
    expect(closed, isTrue);
    await ta.stop();
    await tb.stop();
  });

  testWidgets('dừng dò khi lệnh radio đang treo (phát lại không trả lời): chờ tối đa 2 giây rồi vẫn thôi dò, thôi phát',
      (tester) async {
    final air = FakeBleAir(auto: true);
    final r = GateRadio(air.radio());
    final d = BleDiscovery(r, timers: false);
    await d.start(pres('1'));
    r.advertiseGate = Completer<void>();
    // đổi hiện diện: phát lại (treo) nằm trong hàng lệnh radio
    d.update(Presence(id: '1', name: 'khác', crest: 'c', sword: 's', blade: 'b', catalog: kCatalog));
    await tester.pump();
    var stopped = false;
    unawaited(d.stop().then((_) => stopped = true));
    await tester.pump(const Duration(milliseconds: 1900));
    expect(stopped, isFalse);
    await tester.pump(const Duration(milliseconds: 200));
    expect(stopped, isTrue);
    expect((r.stopScans, r.stopAdverts), (1, 1));
    expect(BleDiscovery.chainWait, const Duration(seconds: 2));
  });

  group('một radio chỉ một đường truyền Bluetooth chạy', () {
    test('đường truyền mở sau trên cùng radio thắng: dừng đường truyền đang giữ radio, chờ nó nhả rồi mới mở',
        () async {
      final air = FakeBleAir(auto: true);
      final r = GateRadio(air.radio());
      final ta = BleTransport(radio: r, timers: false), tb = BleTransport(radio: r, timers: false);
      await ta.start(pres('1'));
      await tb.start(pres('2'));
      expect((ta.debugHoldsRadio, tb.debugHoldsRadio, r.serving, r.maxServing), (false, true, 1, 1));
      expect(r.inner.advert!.tag, bleTag('2'));
      // sảnh cũ dừng muộn: không đụng radio của sảnh mới
      await ta.stop();
      expect((r.serving, r.inner.advert?.tag), (1, bleTag('2')));
      await tb.stop();
      expect((r.serving, r.inner.advert, r.inner.scanning), (0, null, false));
    });

    test('dừng lúc đang chờ Bluetooth sẵn sàng (lời xin quyền): cắt ngang ngay, lần mở ném lỗi, không mở dở', () async {
      final air = FakeBleAir(auto: true);
      final r = GateRadio(air.radio())..readyGate = Completer<void>();
      final t = BleTransport(radio: r, timers: false);
      final f = expectLater(t.start(pres('1')), throwsStateError);
      await pumpEventQueue();
      await t.stop();
      await f;
      expect((t.debugHoldsRadio, r.serving, r.inner.advert, r.inner.scanning), (false, 0, null, false));
      r.readyGate!.complete();
      await pumpEventQueue();
      expect((r.serving, r.inner.advert), (0, null), reason: 'ready trả lời muộn: không mở gì');
    });

    test('dừng chồng (sảnh dừng, đường truyền mới giành radio cùng lúc): một lần dọn, không gỡ phục vụ của người sau',
        () async {
      final air = FakeBleAir(auto: true);
      final r = GateRadio(air.radio());
      final ta = BleTransport(radio: r, timers: false), tb = BleTransport(radio: r, timers: false);
      await ta.start(pres('1'));
      r.stopScanGate = Completer<void>();
      final fa = ta.stop();
      final fb = tb.start(pres('2'));
      await pumpEventQueue();
      r.stopScanGate!.complete();
      r.stopScanGate = null;
      await fa;
      await fb;
      expect((r.serving, r.maxServing, r.inner.advert?.tag), (1, 1, bleTag('2')));
      await tb.stop();
    });

    testWidgets('Wi-Fi bật tắt nhanh lúc Bluetooth đang chờ sẵn sàng: không lúc nào hai đường truyền Bluetooth cùng '
        'chạy; cuối cùng sảnh chạy Bluetooth', (tester) async {
      final air = FakeBleAir(auto: true);
      final r = GateRadio(air.radio())..readyGate = Completer<void>();
      final wifi = _Wifi(false);
      var made = 0;
      final lan = LoopbackNet(auto: true);
      await tester.pumpWidget(MaterialApp(
          home: DuelLobbyScreen(
              progress: Progress()..setHeroName('An'),
              transportFor: (route) {
                if (route == NetRoute.wifi) return LoopbackTransport(lan);
                made++;
                return BleTransport(radio: r, timers: false);
              },
              routes: RouteWatch(wifi, forced: ''),
              onMatch: (_, _, _) async {})));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('lobby_ble_wait')), findsOneWidget);
      // Wi-Fi bật (đổi ngay), tắt (đổi sau ba lần hỏi), bật, tắt
      for (final (on, secs) in [(true, 2), (false, 6), (true, 2), (false, 6)]) {
        wifi.on = on;
        await tester.pump(Duration(seconds: secs));
      }
      r.readyGate!.complete();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byKey(const ValueKey('lobby_route_ble')), findsOneWidget);
      expect((made, r.serving, r.maxServing), (1, 1, 1));
      expect(r.inner.advert, isNotNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 100));
      expect((r.serving, r.inner.advert), (0, null));
    });

    testWidgets('Bluetooth chờ lời xin quyền mãi mà Wi-Fi bật: sảnh sang Wi-Fi ngay, không chờ Bluetooth',
        (tester) async {
      final air = FakeBleAir(auto: true);
      final r = GateRadio(air.radio())..readyGate = Completer<void>();
      final wifi = _Wifi(false);
      final lan = LoopbackNet(auto: true);
      final w = LobbyController(transport: LoopbackTransport(lan), progress: Progress()..setHeroName('Wi'), id: 'Wi');
      await w.start();
      await tester.pumpWidget(MaterialApp(
          home: DuelLobbyScreen(
              progress: Progress()..setHeroName('An'),
              transportFor: (route) =>
                  route == NetRoute.wifi ? LoopbackTransport(lan) : BleTransport(radio: r, timers: false),
              routes: RouteWatch(wifi, forced: ''),
              onMatch: (_, _, _) async {})));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('lobby_ble_wait')), findsOneWidget);
      wifi.on = true;
      await tester.pump(const Duration(seconds: 2));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byKey(const ValueKey('lobby_route_wifi')), findsOneWidget);
      expect(find.byKey(const ValueKey('lobby_ble_wait')), findsNothing);
      expect(find.text('Wi'), findsOneWidget);
      expect((r.serving, r.inner.advert), (0, null));
      await tester.pumpWidget(const SizedBox());
      await w.stop();
      await tester.pump(const Duration(milliseconds: 100));
    });

    testWidgets('rời sảnh Bluetooth rồi mở sảnh mới ngay (sảnh cũ đang dừng): sảnh mới chờ, không chạy chồng',
        (tester) async {
      final air = FakeBleAir(auto: true);
      final r = GateRadio(air.radio());
      Widget lobby(String name) => MaterialApp(
          key: ValueKey(name),
          home: DuelLobbyScreen(
              progress: Progress()..setHeroName(name),
              transportFor: (_) => BleTransport(radio: r, timers: false),
              routes: RouteWatch(_Wifi(false), forced: ''),
              onMatch: (_, _, _) async {}));
      await tester.pumpWidget(lobby('An'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(r.serving, 1);
      // sảnh cũ đang thôi phát (lệnh treo) khi sảnh mới mở
      r.stopScanGate = Completer<void>();
      await tester.pumpWidget(lobby('Bình'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(r.maxServing, 1);
      r.stopScanGate!.complete();
      r.stopScanGate = null;
      await tester.pump(const Duration(milliseconds: 100));
      expect((r.serving, r.maxServing), (1, 1));
      expect(r.inner.advert, isNotNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 100));
      expect((r.serving, r.inner.advert), (0, null));
    });
  });

  testWidgets('phát sóng hỏng: thử lại sau 3 giây với gói mới nhất; hỏng liền 3 lần thì báo (advertOk false); phát lại '
      'được thì hết báo', (tester) async {
    final air = FakeBleAir(auto: true);
    final r = GateRadio(air.radio());
    final d = BleDiscovery(r, clock: () => air.now);
    await d.start(pres('1'));
    expect(r.inner.advert!.ver, 0);
    r.failAdverts = 10;
    d.update(Presence(id: '1', name: 'khác', crest: 'c', sword: 's', blade: 'b', catalog: kCatalog));
    await tester.pump();
    expect((r.adverts, d.advertOk.value), (2, true));
    await tester.pump(const Duration(seconds: 3));
    expect((r.adverts, d.advertOk.value), (3, true));
    await tester.pump(const Duration(seconds: 3));
    expect((r.adverts, d.advertOk.value), (4, false));
    r.failAdverts = 0;
    await tester.pump(const Duration(seconds: 3));
    expect((r.adverts, d.advertOk.value), (5, true));
    expect(r.inner.advert!.ver, 1, reason: 'phát gói của phiên bản mới nhất');
    await tester.pump(const Duration(seconds: 9));
    expect(r.adverts, 5, reason: 'phát được rồi thì thôi thử lại');
    await d.stop();
  });

  testWidgets('phát sóng hỏng ngay lúc mở sảnh: sảnh vẫn mở (dò, phục vụ), thử lại sau 3 giây như lúc đổi gói',
      (tester) async {
    final air = FakeBleAir(auto: true);
    final r = GateRadio(air.radio())..failAdverts = 1;
    final t = BleTransport(radio: r);
    await t.start(pres('1'));
    expect((r.inner.advert, r.inner.scanning, r.serving), (null, true, 1));
    await tester.pump(const Duration(seconds: 3));
    expect(r.adverts, 2);
    expect(r.inner.advert, isNotNull);
    await t.stop();
    t.dispose();
  });

  group('Bluetooth tắt, bật lại khi đang ở sảnh', () {
    testWidgets('tắt: dừng sảnh, màn chặn trong 1 giây; bật lại: tự mở lại (phục vụ, phát, dò), máy kia thấy lại',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final air = FakeBleAir(auto: true);
      final mine = air.radio(), theirs = air.radio();
      final them = LobbyController(
          transport: BleTransport(radio: theirs, timers: false), progress: Progress()..setHeroName('Bình'), id: 'b');
      await them.start();
      await tester.pumpWidget(MaterialApp(
          home: DuelLobbyScreen(
              progress: Progress()..setHeroName('Thanh Phong'),
              transportFor: (_) => BleTransport(radio: mine, timers: false),
              routes: RouteWatch(_Wifi(false), forced: ''),
              onMatch: (_, _, _) async {})));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Bình'), findsOneWidget);
      mine.power(BleBlock.off);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('lobby_ble_block')), findsOneWidget);
      expect(find.text('Bình'), findsNothing);
      expect((mine.scanning, mine.advert), (false, null));
      mine.power(null);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byKey(const ValueKey('lobby_ble_block')), findsNothing);
      expect(find.text('Bình'), findsOneWidget);
      expect((mine.scanning, mine.advert != null), (true, true), reason: 'phát lại: máy kia thấy lại');
      air.beacon();
      await tester.pump(const Duration(milliseconds: 100));
      expect(them.peers.map((p) => p.presence.name), contains('Thanh Phong'));
      await tester.pumpWidget(const SizedBox());
      await them.stop();
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('mở sảnh lúc Bluetooth tắt: màn chặn; bật lên thì tự vào sảnh, không cần bấm thử lại', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final air = FakeBleAir(auto: true);
      final mine = air.radio()..block = BleBlock.off, theirs = air.radio();
      final them = LobbyController(
          transport: BleTransport(radio: theirs, timers: false), progress: Progress()..setHeroName('Bình'), id: 'b');
      await them.start();
      await tester.pumpWidget(MaterialApp(
          home: DuelLobbyScreen(
              progress: Progress()..setHeroName('Thanh Phong'),
              transportFor: (_) => BleTransport(radio: mine, timers: false),
              routes: RouteWatch(_Wifi(false), forced: ''),
              onMatch: (_, _, _) async {})));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byKey(const ValueKey('lobby_ble_block')), findsOneWidget);
      mine.power(null);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byKey(const ValueKey('lobby_ble_block')), findsNothing);
      expect(find.text('Bình'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await them.stop();
      await tester.pump(const Duration(seconds: 3));
    });
  });
}
