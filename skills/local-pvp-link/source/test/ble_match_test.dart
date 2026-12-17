// test/ble_match_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flame/game.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/app/progress.dart';
import 'package:one_blade/game/duel_game.dart';
import 'package:one_blade/game/fighter.dart';
import 'package:one_blade/game/versus.dart';
import 'package:one_blade/net/ble_fake.dart';
import 'package:one_blade/net/ble_link.dart';
import 'package:one_blade/net/ble_transport.dart';
import 'package:one_blade/net/lobby_controller.dart';
import 'package:one_blade/net/match_guest.dart';
import 'package:one_blade/net/match_host.dart';
import 'package:one_blade/net/protocol.dart';
import 'package:one_blade/net/transport.dart';

VersusSide side(String name, {int head = 0}) => VersusSide(
      name: name, crest: kPlayerCrests.first, sword: 'bamboo_sword', blade: '$name blade', stats: kPlayerStats,
      gear: Progress().gearLookOf(), head: head,
    );

/// Đếm ảnh chụp tới, đầy đủ ([full]) và gọn ([compact]) (bọc người nhận gói nhanh của kết nối thật).
class CountShots implements MatchLink {
  CountShots(this.inner);

  final MatchLink inner;
  int full = 0, compact = 0;

  int get shots => full + compact;

  @override
  set onMessage(void Function(NetMsg m)? f) => inner.onMessage = f;

  @override
  set onDatagram(void Function(Uint8List b)? f) => inner.onDatagram = f == null
      ? null
      : (b) {
          switch (datagramKind(b)) {
            case DgKind.shot:
              full++;
            case DgKind.shotCompact:
              compact++;
            default:
              break;
          }
          f(b);
        };

  @override
  int get udpPort => inner.udpPort;

  @override
  int get shotHz => inner.shotHz;

  @override
  bool get compactShots => inner.compactShots;

  @override
  void send(NetMsg m) => inner.send(m);

  @override
  void sendFast(Uint8List bytes) => inner.sendFast(bytes);

  @override
  Future<void> get done => inner.done;

  @override
  bool get closed => inner.closed;

  @override
  Future<void> close() => inner.close();
}

/// Chủ phòng và khách nối bằng BLE giả kiểu spec mục 8: MTU 185 (khung 182), trễ 30 ms, rơi 10% khung.
class BleNet {
  BleNet({double loss = .1, int seed = 5}) : air = FakeBleAir(latencyMs: 30, loss: loss, maxFrame: 182, seed: seed) {
    final (p, q) = air.pair();
    hostLink = BleLink(p, clock: () => air.now, autoTick: false);
    guestBle = BleLink(q, clock: () => air.now, autoTick: false);
    guestLink = CountShots(guestBle);
    host = DuelGame(
        seed: 7, progress: hostProgress, region: 'dojo', night: false,
        versus: VersusSetup(role: VersusRole.host, me: side('Host'), them: side('Guest', head: 1), bestOf: 1, seed: 11))
      ..onGameResize(Vector2(390, 844));
    guest = DuelGame(
        seed: 8, progress: guestProgress, region: 'dojo', night: false,
        versus: VersusSetup(
            role: VersusRole.guest, me: side('Guest', head: 1), them: side('Host'), bestOf: 1, seed: 11))
      ..onGameResize(Vector2(390, 844));
    mh = MatchHost(game: host, link: hostLink, clock: () => air.now)..start();
    mg = MatchGuest(game: guest, link: guestLink, clock: () => air.now)..start();
    host.begin(0);
  }

  final FakeBleAir air;
  late final BleLink hostLink, guestBle;
  late final CountShots guestLink;
  final hostProgress = Progress()..setHaptics(false), guestProgress = Progress()..setHaptics(false);
  late final DuelGame host, guest;
  late final MatchHost mh;
  late final MatchGuest mg;

  void step([int n = 1]) {
    for (var i = 0; i < n; i++) {
      air
        ..now += 16
        ..flush();
      hostLink.tick();
      guestBle.tick();
      host.update(.016);
      guest.update(.016);
    }
  }

  void toFight() {
    for (var i = 0; i < 500 && host.phase != Phase.fight; i++) {
      step();
    }
    face();
  }

  /// Đặt hai người trong tầm nhau (đòn trước đẩy lùi thì đặt lại), đứng đủ lâu cho đòn trước hết hồi đòn và hồi nhịp
  /// chung (nhát vuốt sớm quá thì rơi khỏi đệm chờ 180 ms).
  void face() {
    host.pl
      ..x = -60
      ..dir = 1;
    host.en
      ..x = 60
      ..dir = -1;
    step(45);
  }

  /// Khách vuốt tới (sang phải trên màn khách).
  void guestSwipe() {
    final c = guest.ringCenter;
    guest.pointerDown(9, c * guest.scale);
    for (var k = 1; k <= 4; k++) {
      guest.pointerMove(9, (c + Offset(DuelGame.ringR * k / 4, 0)) * guest.scale);
      step();
    }
    guest.pointerUp(9);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('trận trọn trên BLE giả (MTU 185, trễ 30 ms, rơi 10%): khách vuốt trúng; hết trận khách nhận kết quả đã lật; '
      'không báo mất; không thưởng', () {
    final n = BleNet()..toFight();
    final hb = jsonEncode(n.hostProgress.toJson()), gb = jsonEncode(n.guestProgress.toJson());
    n.guestSwipe();
    for (var i = 0; i < 120 && n.host.pl.hp == n.host.pl.stats.maxHp; i++) {
      n.step();
    }
    expect(n.host.pl.hp, lessThan(n.host.pl.stats.maxHp), reason: 'thao tác khách tới chủ phòng qua BLE');
    n
      ..face()
      ..host.pl.hp = 1
      ..guestSwipe();
    for (var i = 0; i < 2000 && n.guest.versusResult.value == null; i++) {
      n.step();
    }
    expect(n.host.versusResult.value!.won, isFalse);
    final r = n.guest.versusResult.value!;
    expect((r.won, r.myScore, r.theirScore), (true, 1, 0));
    expect((n.mh.lost, n.mg.lost), (false, false));
    expect((n.hostLink.closed, n.guestBle.closed), (false, false));
    expect(jsonEncode(n.hostProgress.toJson()), hb);
    expect(jsonEncode(n.guestProgress.toJson()), gb);
  });

  test('ảnh chụp tới khách đều dù rơi khung: 2 giây ít nhất 30 ảnh (30 ảnh mỗi giây, mỗi ảnh ba khung)', () {
    final n = BleNet()..toFight();
    final s0 = n.guestLink.shots;
    n.step(125);
    expect(n.guestLink.shots - s0, greaterThanOrEqualTo(30));
    // BLE đòi ảnh gọn: chủ phòng không gửi ảnh đầy đủ nào
    expect((n.guestLink.full, n.guestLink.compact > 0), (0, true));
    expect(n.hostLink.shotHz, 30, reason: 'không khí giả không giữ ghi: hàng chờ không dồn');
  });

  test('mất sóng giữa trận quá 3 giây: hai bên huỷ trận, không ai thắng; dưới 3 giây thì chưa', () {
    final n = BleNet()..toFight();
    n.air.cut = true;
    n.step((2600 / 16).floor());
    expect(n.mh.lost || n.mg.lost, isFalse);
    n.step(60);
    expect((n.mh.lost, n.mg.lost), (true, true));
    expect((n.host.versusResult.value, n.guest.versusResult.value), (null, null));
  });

  test('sảnh qua BLE giả: thấy nhau, mở thẻ, thách, nhận lời; hai bên vào trận đúng vai, cùng hạt giống, kết nối BLE',
      () async {
    final air = FakeBleAir(auto: true);
    LobbyController ctl(String name) => LobbyController(
        transport: BleTransport(radio: air.radio()), progress: Progress()..setHeroName(name), id: name);
    final a = ctl('An'), b = ctl('Bình');
    await a.start();
    await b.start();
    await pumpEventQueue(times: 200);
    expect(a.peers.single.presence.name, 'Bình');
    final (link, card, ok) = await a.open(a.peers.single);
    expect((card.name, ok, link.udpPort), ('Bình', true, 0));
    final pa = <MatchPlan>[], pb = <MatchPlan>[];
    a.starts.listen(pa.add);
    b.starts.listen(pb.add);
    final f = a.challenge(link, bestOf: 3, region: 'dojo');
    await pumpEventQueue(times: 200);
    expect(b.incoming, isNotNull);
    b.accept();
    expect(await f, isNull);
    await pumpEventQueue(times: 200);
    expect((pa.single.role, pb.single.role), (VersusRole.host, VersusRole.guest));
    expect(pa.single.seed, pb.single.seed);
    expect(pb.single.link, isA<BleLink>());
    await a.endMatch(pa.single.link);
    await pumpEventQueue(times: 200);
    expect(pb.single.link.closed, isTrue, reason: 'khung chào đóng tới: máy kia biết đóng ngay');
    await b.endMatch(pb.single.link);
    await a.stop();
    await b.stop();
  });

  group('sảnh qua BLE giả, giờ giả', () {
    late FakeBleAir air;
    late FakeBleRadio ra, rb;
    late BleTransport tb;
    late LobbyController a, b;
    late List<MatchLink> bLinks;
    late Timer beat;

    /// Chạy [ms] ms giờ giả (hẹn giờ của lớp BLE và sảnh chạy theo).
    Future<void> wait(WidgetTester tester, int ms) async {
      for (var t = 0; t < ms; t += 50) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    /// Hai sảnh thật trên BLE giả (giao ngay), đồng hồ giả của test; sóng phát đều mỗi nửa giây.
    Future<void> boot(WidgetTester tester) async {
      double clock() => tester.binding.clock.now().microsecondsSinceEpoch / 1000;
      air = FakeBleAir(auto: true);
      ra = air.radio();
      rb = air.radio();
      tb = BleTransport(radio: rb, clock: clock);
      a = LobbyController(
          transport: BleTransport(radio: ra, clock: clock), progress: Progress()..setHeroName('An'), id: 'An');
      b = LobbyController(transport: tb, progress: Progress()..setHeroName('Bình'), id: 'Bình');
      bLinks = [];
      tb.incoming.listen(bLinks.add);
      beat = Timer.periodic(const Duration(milliseconds: 500), (_) => air.beacon());
      await a.start();
      await b.start();
      await wait(tester, 100);
      expect(a.peers.single.presence.name, 'Bình');
    }

    Future<void> shutdown(WidgetTester tester) async {
      beat.cancel();
      final s = Future.wait([a.stop(), b.stop()]);
      await wait(tester, 2000);
      await s;
    }

    /// An mở thẻ Bình: kết nối của An.
    Future<MatchLink> open(WidgetTester tester) async {
      final f = a.open(a.peers.single);
      await wait(tester, 100);
      final (link, _, ok) = await f;
      expect(ok, isTrue);
      return link;
    }

    testWidgets('máy kia đi im (không phát nữa): quá 4 giây thì rời danh sách; dưới 4 giây thì chưa', (tester) async {
      await boot(tester);
      rb.advert = null;
      await wait(tester, 3500);
      expect(a.peers, hasLength(1));
      await wait(tester, 1600);
      expect(a.peers, isEmpty);
      await shutdown(tester);
    });

    testWidgets('mở thẻ nối hỏng: người đó ẩn; họ đổi hiện diện (số phiên bản mới, đọc lại) thì hiện lại',
        (tester) async {
      await boot(tester);
      rb.unreachable = true;
      final f = expectLater(a.open(a.peers.single), throwsA(isA<StateError>()));
      await wait(tester, 100);
      await f;
      expect(a.peers, isEmpty);
      await wait(tester, 1000);
      expect(a.peers, isEmpty, reason: 'chưa đổi gì: vẫn ẩn');
      rb.unreachable = false;
      b.progress.setHeroName('Bình Minh');
      tb.update(b.me);
      await wait(tester, 600);
      expect(a.peers.single.presence.name, 'Bình Minh');
      await shutdown(tester);
    });

    testWidgets('đang mở thẻ, mất sóng: quá 3 giây thì kết nối đóng ở cả hai máy (không ai báo ngắt)', (tester) async {
      await boot(tester);
      final link = await open(tester);
      air.cut = true;
      await wait(tester, 2800);
      expect((link.closed, bLinks.single.closed), (false, false));
      await wait(tester, 500);
      expect((link.closed, bLinks.single.closed), (true, true));
      await shutdown(tester);
    });

    testWidgets('đang chờ trả lời (và đang có lời thách đến), mất sóng: quá 3 giây người thách báo mất kết nối, lời '
        'thách đến biến mất; hai bên hết bận', (tester) async {
      await boot(tester);
      final link = await open(tester);
      Notice? got;
      unawaited(a.challenge(link, bestOf: 1, region: 'dojo').then((n) => got = n));
      await wait(tester, 100);
      expect((a.busy, b.incoming != null), (true, true));
      air.cut = true;
      await wait(tester, 2700);
      expect((got, b.incoming != null), (null, true));
      await wait(tester, 600);
      expect(got, Notice.lost);
      expect(b.incoming, isNull);
      expect((a.busy, b.busy), (false, false));
      await shutdown(tester);
    });

    testWidgets('đã nhận lời, chờ bắt đầu, mất sóng (lời bắt đầu không tới): quá 3 giây thì hết bận, không chờ đủ 5 '
        'giây', (tester) async {
      await boot(tester);
      final link = await open(tester);
      final pa = <MatchPlan>[], pb = <MatchPlan>[];
      a.starts.listen(pa.add);
      b.starts.listen(pb.add);
      unawaited(a.challenge(link, bestOf: 1, region: 'dojo'));
      await wait(tester, 100);
      b.accept();
      // lời nhận đã ra sóng; cắt trước khi lời bắt đầu đi
      air.cut = true;
      await wait(tester, 100);
      expect((pa.length, pb.length, b.busy), (1, 0, true));
      await wait(tester, 3300);
      expect((b.busy, bLinks.single.closed, pa.single.link.closed), (false, true, true));
      await shutdown(tester);
    });

    testWidgets('giữa hai trận (thẻ kết quả, sảnh nhận lại kết nối), mất sóng: quá 3 giây kết nối đóng ở cả hai máy, '
        'không phải chào về', (tester) async {
      await boot(tester);
      final link = await open(tester);
      final pa = <MatchPlan>[], pb = <MatchPlan>[];
      a.starts.listen(pa.add);
      b.starts.listen(pb.add);
      unawaited(a.challenge(link, bestOf: 1, region: 'dojo'));
      await wait(tester, 100);
      b.accept();
      await wait(tester, 100);
      final (la, lb) = (pa.single.link, pb.single.link);
      a.reclaim(la);
      b.reclaim(lb);
      // thẻ kết quả mở lâu: kết nối vẫn sống nhờ giữ nhịp
      await wait(tester, 10000);
      expect((la.closed, lb.closed), (false, false));
      air.cut = true;
      await wait(tester, 2800);
      expect((la.closed, lb.closed), (false, false));
      await wait(tester, 500);
      expect((la.closed, lb.closed), (true, true));
      expect((a.saidBye(la), b.saidBye(lb)), (false, false));
      final e = Future.wait([a.endMatch(la), b.endMatch(lb)]);
      await wait(tester, 100);
      await e;
      await shutdown(tester);
    });
  });
}
