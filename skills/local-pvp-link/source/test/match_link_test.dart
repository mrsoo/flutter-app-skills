import 'dart:convert';
import 'dart:typed_data';

import 'package:flame/game.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/app/progress.dart';
import 'package:one_blade/game/duel_game.dart';
import 'package:one_blade/game/fighter.dart';
import 'package:one_blade/game/versus.dart';
import 'package:one_blade/net/loopback_transport.dart';
import 'package:one_blade/net/match_guest.dart';
import 'package:one_blade/net/match_host.dart';
import 'package:one_blade/net/protocol.dart';
import 'package:one_blade/net/transport.dart';

VersusSide side(String name, {int head = 0}) => VersusSide(
      name: name, crest: kPlayerCrests.first, sword: 'bamboo_sword', blade: '$name blade', stats: kPlayerStats,
      gear: Progress().gearLookOf(), head: head,
    );

/// Đầu kết nối ghi lại mọi thứ gửi đi (đếm ảnh chụp, ping, sự kiện), rồi chuyển cho kết nối thật.
class Spy implements MatchLink {
  Spy(this.inner);

  final MatchLink inner;
  final fast = <Uint8List>[];
  final msgs = <NetMsg>[];

  /// Gói nhanh kế tiếp khớp điều kiện này thì rơi (không tới đầu kia), dùng một lần.
  bool Function(Uint8List b)? dropNext;

  /// Nhịp ảnh ép cho chủ phòng (giả đường truyền hạ nhịp); null: theo kết nối thật.
  int? hz;

  /// Ép dạng ảnh gọn (giả BLE); null: theo kết nối thật.
  bool? compact;

  @override
  int get shotHz => hz ?? inner.shotHz;

  @override
  bool get compactShots => compact ?? inner.compactShots;

  int count(DgKind k) => fast.where((b) => datagramKind(b) == k).length;

  @override
  set onMessage(void Function(NetMsg m)? f) => inner.onMessage = f;

  @override
  set onDatagram(void Function(Uint8List b)? f) => inner.onDatagram = f;

  @override
  int get udpPort => inner.udpPort;

  @override
  void send(NetMsg m) {
    msgs.add(m);
    inner.send(m);
  }

  @override
  void sendFast(Uint8List bytes) {
    fast.add(bytes);
    if (dropNext?.call(bytes) ?? false) {
      dropNext = null;
      return;
    }
    inner.sendFast(bytes);
  }

  @override
  Future<void> get done => inner.done;

  @override
  bool get closed => inner.closed;

  @override
  Future<void> close() => inner.close();
}

/// Chủ phòng và khách nối bằng mạng giả: trễ một chiều [latency] ms, rơi [loss] gói nhanh.
class Net {
  Net({double latency = 40, double loss = 0, int seed = 3, bool begin = true})
      : net = LoopbackNet(latencyMs: latency, loss: loss, seed: seed) {
    final (a, b) = net.pair();
    hostLink = Spy(a);
    guestLink = Spy(b);
    host = DuelGame(
        seed: 7, progress: hostProgress, region: 'dojo', night: false,
        versus: VersusSetup(role: VersusRole.host, me: side('Host'), them: side('Guest', head: 1), bestOf: 1, seed: 11))
      ..onGameResize(Vector2(390, 844));
    guest = DuelGame(
        seed: 8, progress: guestProgress, region: 'dojo', night: false,
        versus: VersusSetup(
            role: VersusRole.guest, me: side('Guest', head: 1), them: side('Host'), bestOf: 1, seed: 11))
      ..onGameResize(Vector2(390, 844));
    mh = MatchHost(game: host, link: hostLink, clock: () => net.now)..start();
    mg = MatchGuest(game: guest, link: guestLink, clock: () => net.now)..start();
    if (begin) host.begin(0);
  }

  final LoopbackNet net;
  late final Spy hostLink, guestLink;
  final hostProgress = Progress()..setHaptics(false), guestProgress = Progress()..setHaptics(false);
  late final DuelGame host, guest;
  late final MatchHost mh;
  late final MatchGuest mg;

  void step([int n = 1]) {
    for (var i = 0; i < n; i++) {
      net
        ..now += 16
        ..flush();
      host.update(.016);
      guest.update(.016);
    }
  }

  void toFight() {
    for (var i = 0; i < 500 && host.phase != Phase.fight; i++) {
      step();
    }
    host.pl
      ..x = -60
      ..dir = 1;
    host.en
      ..x = 60
      ..dir = -1;
    step(30);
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

  test('khách vuốt tới: đòn trúng bên chủ phòng; ảnh chụp về khớp trạng thái chủ phòng', () {
    final n = Net()..toFight();
    expect(n.guest.phase, Phase.fight);
    expect(n.guest.pl.x, closeTo(-n.host.en.x, .01));
    expect(n.guest.en.x, closeTo(-n.host.pl.x, .01));
    n.guestSwipe();
    for (var i = 0; i < 90 && n.host.pl.hp == n.host.pl.stats.maxHp; i++) {
      n.step();
    }
    expect(n.host.pl.hp, lessThan(n.host.pl.stats.maxHp));
    n.step(20);
    expect(n.guest.en.hp, n.host.pl.hp);
    expect(n.guest.popCount, greaterThan(0));
  });

  test('rơi 25% gói nhanh: thao tác gửi kèm vẫn tới đủ, đòn vẫn ra', () {
    final n = Net(loss: .25)..toFight();
    n.guestSwipe();
    for (var i = 0; i < 120 && n.host.pl.hp == n.host.pl.stats.maxHp; i++) {
      n.step();
    }
    expect(n.host.pl.hp, lessThan(n.host.pl.stats.maxHp));
  });

  test('đo độ trễ khứ hồi bằng ping; thao tác của chủ phòng giữ nửa độ trễ rồi mới có hiệu lực', () {
    final n = Net(latency: 60)..toFight();
    n.step(70); // hơn một giây: có ping, pong
    expect(n.mh.latency.samples, greaterThan(0));
    expect(n.mh.latency.rtt, inInclusiveRange(110, 150));
    final half = n.mh.latency.halfRtt;
    n.host.pointerDown(1, n.host.ringCenter * n.host.scale);
    n.step();
    expect(n.host.pl.state, isNot(FState.guard), reason: 'chưa đủ nửa độ trễ');
    n.step((half / 16).ceil() + 1);
    expect(n.host.pl.state, FState.guard);
    n.host.pointerUp(1);
  });

  test('thao tác của khách không bị giữ: tới chủ phòng là có hiệu lực ngay', () {
    final n = Net(latency: 60)..toFight();
    n.step(70);
    expect(n.mh.latency.halfRtt, greaterThan(40));
    n.guest.pointerDown(9, n.guest.ringCenter * n.guest.scale);
    // trễ một chiều 60 ms: gói tới chủ phòng ở khung thứ tư, nạp ngay vào bộ đọc bên phải, khung đó đã đỡ
    n.step(4);
    expect(n.host.en.state, FState.guard);
    n.guest.pointerUp(9);
  });

  test('độ trễ khứ hồi hiện ở HUD cả hai máy: chủ phòng đo, khách lấy từ ảnh chụp', () {
    final n = Net(latency: 60);
    expect((n.host.pingMs, n.guest.pingMs), (null, null));
    for (var i = 0; i < 200 && n.mh.latency.samples == 0; i++) {
      n.step();
    }
    // khách vẽ trễ (nội suy 100 ms cộng đường truyền): chờ ảnh mang số mới tới khách, chưa tới ping kế
    n.step(30);
    expect(n.host.pingMs, n.mh.latency.rtt.round());
    expect(n.host.pingMs, inInclusiveRange(110, 150));
    expect(n.guest.pingMs, n.host.pingMs);
  });

  test('30 ảnh chụp mỗi giây, một ping mỗi giây; ảnh đóng dấu giờ thật (không theo giờ trận)', () {
    final n = Net()..toFight();
    final s0 = n.hostLink.count(DgKind.shot), p0 = n.hostLink.count(DgKind.ping);
    n.step(125); // 2 giây
    expect(n.hostLink.count(DgKind.shot) - s0, inInclusiveRange(59, 61));
    expect(n.hostLink.count(DgKind.ping) - p0, inInclusiveRange(1, 3));
    // dấu giờ gửi của ảnh là đồng hồ máy (giờ mạng giả), không phải giờ trận (đứng lúc khựng đòn, chậm lúc kết liễu)
    n.guestSwipe();
    for (var i = 0; i < 90 && n.host.pl.hp == n.host.pl.stats.maxHp; i++) {
      n.step();
    }
    n.step(30);
    final shots = [for (final b in n.hostLink.fast.where((b) => datagramKind(b) == DgKind.shot)) tryDecodeShot(b)!];
    final last = shots.last, back = shots[shots.length - 31];
    expect(last.sentMs, closeTo(n.net.now, 40));
    expect(last.sentMs - back.sentMs, closeTo(1000, 40));
    expect(last.gt - back.gt, lessThan(990), reason: 'đòn trúng làm giờ trận khựng');
  });

  test('đường truyền cho 20 ảnh mỗi giây thì chủ phòng gửi 20; cho lại 30 thì gửi 30; mạng giả (như Wi-Fi) luôn 30',
      () {
    final n = Net()..toFight();
    expect(n.net.pair().$1.shotHz, 30);
    expect(n.hostLink.shotHz, 30);
    n.hostLink.hz = 20;
    n.step(10);
    final s0 = n.hostLink.count(DgKind.shot);
    n.step(125); // 2 giây
    expect(n.hostLink.count(DgKind.shot) - s0, inInclusiveRange(39, 41));
    n.hostLink.hz = 30;
    n.step(10);
    final s1 = n.hostLink.count(DgKind.shot);
    n.step(125);
    expect(n.hostLink.count(DgKind.shot) - s1, inInclusiveRange(59, 61));
  });

  test('đường truyền đòi ảnh gọn (BLE) thì chủ phòng gửi ảnh gọn; mặc định (Wi-Fi) gửi ảnh đầy đủ', () {
    final n = Net()..toFight();
    expect(n.hostLink.compactShots, isFalse);
    n.step(10);
    expect(n.hostLink.count(DgKind.shotCompact), 0);
    n.hostLink.compact = true;
    final full0 = n.hostLink.count(DgKind.shot);
    n.step(30);
    expect(n.hostLink.count(DgKind.shotCompact), greaterThan(10));
    expect(n.hostLink.count(DgKind.shot), full0);
  });

  test('gói thao tác cũ, lặp lại thì bỏ (lọc theo số thứ tự); gói rác không làm sập', () {
    final net = LoopbackNet(latencyMs: 20);
    final (a, b) = net.pair();
    final host = DuelGame(
        seed: 7, progress: Progress()..setHaptics(false), region: 'dojo', night: false,
        versus: VersusSetup(role: VersusRole.host, me: side('Host'), them: side('Guest', head: 1), bestOf: 1, seed: 11))
      ..onGameResize(Vector2(390, 844));
    final mh = MatchHost(game: host, link: a, clock: () => net.now)..start();
    host.begin(0);
    void step([int k = 1]) {
      for (var i = 0; i < k; i++) {
        net
          ..now += 16
          ..flush();
        host.update(.016);
        // nhịp tim giả của khách: chủ phòng không báo mất kết nối
        if (i % 10 == 0) b.sendFast(encodeInputs(const []));
      }
    }

    for (var i = 0; i < 500 && host.phase != Phase.fight; i++) {
      step();
    }
    step(30);
    const down = RingTouch(TouchKind.down, 3, 0, 0), up = RingTouch(TouchKind.up, 3, 0, 0);
    b.sendFast(encodeInputs(const [(0, down)]));
    step(3);
    expect(host.en.state, FState.guard);
    b.sendFast(encodeInputs(const [(0, down), (1, up)]));
    step(3);
    expect(host.en.state, isNot(FState.guard));
    // gói cũ tới muộn (chỉ có thao tác số 0): không đỡ lại
    b
      ..sendFast(encodeInputs(const [(0, down)]))
      ..sendFast(Uint8List.fromList([DgKind.inputs.index, 9, 1, 2]))
      ..sendFast(Uint8List.fromList([DgKind.pong.index, 1]))
      ..sendFast(Uint8List.fromList([DgKind.shot.index, 1, 2, 3]))
      ..sendFast(Uint8List(0))
      ..sendFast(Uint8List.fromList([200, 1, 2]));
    step(3);
    expect(host.en.state, isNot(FState.guard));
    expect(mh.lost, isFalse);
    // pong lạ (số ping chưa từng gửi, giờ gửi vô lý) không làm hỏng độ trễ đo
    b
      ..sendFast(encodePing(DgKind.pong, 999, 0))
      ..sendFast(encodePing(DgKind.pong, 0, double.nan))
      ..sendFast(encodePing(DgKind.pong, 0, net.now + 5000));
    step();
    expect(mh.latency.samples, 0);
  });

  test('gói rác tới khách không làm sập; khách vẫn nhận ảnh chụp sau đó', () {
    final n = Net()..toFight();
    n.hostLink
      ..sendFast(Uint8List.fromList([DgKind.shot.index, 1, 2, 3]))
      ..sendFast(Uint8List.fromList([DgKind.ping.index, 1]))
      ..sendFast(Uint8List(0));
    n.step(10);
    expect(n.mg.lost, isFalse);
    expect(n.guest.pl.x, closeTo(-n.host.en.x, .01));
  });

  test('chưa có người (chưa có ảnh chụp), rơi 25% gói nhanh: nhịp tim chủ phòng giữ khách khỏi báo mất nhầm', () {
    // hạt giống 2: có lúc rơi liền hai ping, chỉ nghe ping 1 Hz thì khách báo mất nhầm
    final n = Net(loss: .25, seed: 2, begin: false)..step(625); // 10 giây
    expect(n.host.inFight, isFalse);
    expect((n.mh.lost, n.mg.lost), (false, false));
  });

  test('chỉ nhận gói rác: không tính là còn nghe, quá 3 giây thì mất kết nối (cả chủ phòng lẫn khách)', () {
    final net = LoopbackNet(latencyMs: 20);
    final (a, b) = net.pair();
    final (c, d) = net.pair();
    final host = DuelGame(
        seed: 7, progress: Progress()..setHaptics(false), region: 'dojo', night: false,
        versus: VersusSetup(role: VersusRole.host, me: side('Host'), them: side('Guest', head: 1), bestOf: 1, seed: 11))
      ..onGameResize(Vector2(390, 844));
    final guest = DuelGame(
        seed: 8, progress: Progress()..setHaptics(false), region: 'dojo', night: false,
        versus: VersusSetup(
            role: VersusRole.guest, me: side('Guest', head: 1), them: side('Host'), bestOf: 1, seed: 11))
      ..onGameResize(Vector2(390, 844));
    final mh = MatchHost(game: host, link: a, clock: () => net.now)..start();
    final mg = MatchGuest(game: guest, link: d, clock: () => net.now)..start();
    host.begin(0);
    final junk = [
      Uint8List.fromList([DgKind.inputs.index, 9, 1, 2]),
      Uint8List.fromList([DgKind.pong.index, 1]),
      Uint8List.fromList([DgKind.shot.index, 1, 2, 3]),
      Uint8List.fromList([DgKind.ping.index, 1]),
      Uint8List(0),
      Uint8List.fromList([200, 1, 2]),
    ];
    for (var i = 0; i < 200; i++) {
      for (final j in junk) {
        b.sendFast(j);
        c.sendFast(j);
      }
      net
        ..now += 16
        ..flush();
      host.update(.016);
      guest.update(.016);
    }
    expect((mh.lost, mg.lost), (true, true));
  });

  test('stop bỏ các thao tác chủ phòng đang giữ: nối lại thì không nhả thao tác cũ', () {
    final n = Net(latency: 60)..toFight();
    n.step(70);
    expect(n.mh.latency.halfRtt, greaterThan(40));
    n.host.pointerDown(1, n.host.ringCenter * n.host.scale);
    n.mh
      ..stop()
      ..start();
    n.step(20);
    expect(n.host.pl.state, isNot(FState.guard));
  });

  test('gói mang thao tác nhấc tay cuối của khách bị rơi: nhịp tim gửi lại, chủ phòng thả đỡ trong khoảng 250 ms', () {
    final n = Net()..toFight();
    n.guest.pointerDown(9, n.guest.ringCenter * n.guest.scale);
    n.step(4);
    expect(n.host.en.state, FState.guard);
    n.guestLink.dropNext = (b) => datagramKind(b) == DgKind.inputs;
    n.guest.pointerUp(9);
    n.step(4);
    expect(n.host.en.state, FState.guard, reason: 'gói nhấc tay đã rơi');
    var frames = 4;
    while (frames < 40 && n.host.en.state == FState.guard) {
      n.step();
      frames++;
    }
    // nhịp tim 250 ms sau lần gửi cuối, cộng 40 ms đường truyền, làm tròn lên khung 16 ms
    expect(n.host.en.state, isNot(FState.guard));
    expect(frames * 16, lessThanOrEqualTo(250 + 40 + 32));
  });

  test('mất kết nối quá 3 giây: cả hai bên huỷ trận; dưới 3 giây thì chưa', () {
    final n = Net()..toFight();
    var hostLost = 0, guestLost = 0;
    n.mh.onLost = () => hostLost++;
    n.mg.onLost = () => guestLost++;
    n.net.cut = true;
    // gói cuối của khách (nhịp tim mỗi 250 ms) có thể đã đi trước lúc cắt tới 250 ms: 2,6 s sau khi cắt chắc chưa quá
    // 3 s
    n.step((2600 / 16).floor());
    expect(n.mh.lost || n.mg.lost, isFalse);
    n.step(40);
    expect(n.mh.lost, isTrue);
    expect(n.mg.lost, isTrue);
    expect((hostLost, guestLost), (1, 1));
    // không thắng thua; thôi gửi hẳn, gỡ móc khỏi game
    expect(n.host.versusResult.value, isNull);
    expect(n.guest.versusResult.value, isNull);
    final hs = n.hostLink.fast.length + n.hostLink.msgs.length, gs = n.guestLink.fast.length;
    n.step(120);
    expect(n.hostLink.fast.length + n.hostLink.msgs.length, hs);
    expect(n.guestLink.fast.length, gs);
    expect(
        (n.host.onTick, n.host.onTouch, n.host.fxOut, n.guest.onTick, n.guest.onTouch), (null, null, null, null, null));
    expect((hostLost, guestLost), (1, 1));
  });

  test('đầu kia đóng kết nối: mất kết nối ngay, không chờ 3 giây', () async {
    final n = Net()..toFight();
    var hostLost = 0;
    n.mh.onLost = () => hostLost++;
    await n.guestLink.close();
    n.step(4);
    await Future<void>.delayed(Duration.zero);
    expect(n.mh.lost, isTrue);
    expect(hostLost, 1);
    n.step(4);
    // khách tự đóng: báo mất ngay ở máy mình
    expect(n.mg.lost, isTrue);
  });

  test('dừng giữa chừng: gỡ móc, thôi gửi, không báo mất kết nối về sau', () async {
    final n = Net()..toFight();
    var lost = 0;
    n.mh
      ..onLost = (() => lost++)
      ..stop();
    n.mg
      ..onLost = (() => lost++)
      ..stop();
    final hs = n.hostLink.fast.length, gs = n.guestLink.fast.length;
    n
      ..net.cut = true
      ..step(250);
    await n.hostLink.close();
    await Future<void>.delayed(Duration.zero);
    expect((n.hostLink.fast.length, n.guestLink.fast.length), (hs, gs));
    expect((n.mh.lost, n.mg.lost, lost), (false, false, 0));
  });

  test('hết trận: khách nhận kết quả (đã lật); không thưởng ở cả hai máy', () {
    final n = Net()..toFight();
    final hb = jsonEncode(n.hostProgress.toJson()), gb = jsonEncode(n.guestProgress.toJson());
    n.host.pl.hp = 1;
    n.guestSwipe();
    for (var i = 0; i < 1500 && n.guest.versusResult.value == null; i++) {
      n.step();
    }
    expect(n.host.versusResult.value!.won, isFalse);
    final r = n.guest.versusResult.value!;
    expect(r.won, isTrue);
    expect((r.myScore, r.theirScore), (1, 0));
    expect(n.hostLink.msgs.whereType<OverMsg>(), hasLength(1));
    expect(jsonEncode(n.hostProgress.toJson()), hb);
    expect(jsonEncode(n.guestProgress.toJson()), gb);
    // hết trận rồi thì rớt mạng không còn là "mất kết nối giữa trận": thẻ kết quả giữ nguyên
    n
      ..net.cut = true
      ..step(250);
    expect((n.mh.lost, n.mg.lost), (false, false));
  });

  group('đầu hàng', () {
    test('chủ phòng đầu hàng: thua cả trận ngay, khách thắng (tin hết trận mang cờ đầu hàng); không thưởng', () {
      final n = Net()..toFight();
      final hb = jsonEncode(n.hostProgress.toJson()), gb = jsonEncode(n.guestProgress.toJson());
      n.mh.surrender();
      final h = n.host.versusResult.value!;
      expect((h.won, h.surrendered), (false, true));
      n.step(10);
      final g = n.guest.versusResult.value!;
      expect((g.won, g.surrendered, g.myScore, g.theirScore), (true, true, 0, 0));
      final over = n.hostLink.msgs.whereType<OverMsg>().single;
      expect((over.hostWon, over.surrendered), (false, true));
      expect(n.guestLink.msgs.whereType<SurrenderMsg>(), isEmpty);
      expect(jsonEncode(n.hostProgress.toJson()), hb);
      expect(jsonEncode(n.guestProgress.toJson()), gb);
    });

    test('khách đầu hàng: gửi lời đầu hàng, chủ phòng đặt mình thắng rồi gửi tin hết trận; khách thua', () {
      final n = Net()..toFight();
      expect(n.mg.surrender(), isTrue);
      // khách không tự đặt kết quả: chủ phòng nắm luật
      expect(n.guest.versusResult.value, isNull);
      n.step(10);
      final h = n.host.versusResult.value!;
      expect((h.won, h.surrendered), (true, true));
      final g = n.guest.versusResult.value!;
      expect((g.won, g.surrendered), (false, true));
      expect(n.hostLink.msgs.whereType<OverMsg>().single.hostWon, isTrue);
    });

    test('bấm liền hai lần: một lời đầu hàng; đã có kết quả thì đầu hàng bị bỏ', () {
      final n = Net()..toFight();
      expect(n.mg.surrender(), isTrue);
      expect(n.mg.surrender(), isFalse);
      n.step(10);
      expect(n.guestLink.msgs.whereType<SurrenderMsg>(), hasLength(1));
      // hết trận rồi: chủ phòng đầu hàng không đổi kết quả, không gửi tin hết trận thứ hai
      n.mh.surrender();
      n.host.versusConcede(mine: true);
      expect(n.host.versusResult.value!.won, isTrue);
      expect(n.hostLink.msgs.whereType<OverMsg>(), hasLength(1));
      expect(n.mg.surrender(), isFalse);
    });

    test('hết trận thường rồi mới đầu hàng: bỏ, kết quả giữ nguyên', () {
      final n = Net()..toFight();
      n.host.pl.hp = 1;
      n.guestSwipe();
      for (var i = 0; i < 1500 && n.guest.versusResult.value == null; i++) {
        n.step();
      }
      n.mh.surrender();
      expect(n.mg.surrender(), isFalse);
      n.step(10);
      expect((n.host.versusResult.value!.won, n.host.versusResult.value!.surrendered), (false, false));
      expect((n.guest.versusResult.value!.won, n.guest.versusResult.value!.surrendered), (true, false));
      expect(n.hostLink.msgs.whereType<OverMsg>(), hasLength(1));
    });

    test('đầu hàng lúc lễ mở màn (chưa vào đánh) được: khách đầu hàng, chủ phòng thắng', () {
      final n = Net()..step(5);
      expect(n.host.phase, isNot(Phase.fight));
      expect(n.mg.surrender(), isTrue);
      n.step(10);
      expect((n.host.versusResult.value!.won, n.guest.versusResult.value!.won), (true, false));
    });

    test('khách đầu hàng lúc rớt mạng: tin hết trận không tới, quá 3 giây thì mất kết nối như thường', () {
      final n = Net()..toFight();
      n.net.cut = true;
      expect(n.mg.surrender(), isTrue);
      n.step(250);
      expect(n.guest.versusResult.value, isNull);
      expect(n.mg.lost, isTrue);
    });
  });
}
