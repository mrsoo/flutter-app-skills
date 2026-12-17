import 'dart:convert';
import 'dart:math' as math;

import 'package:flame/game.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/app/progress.dart';
import 'package:one_blade/app/strings.dart';
import 'package:one_blade/game/duel_game.dart';
import 'package:one_blade/game/fighter.dart';
import 'package:one_blade/game/sfx.dart';
import 'package:one_blade/game/skeleton.dart';
import 'package:one_blade/game/versus.dart';

VersusSide side(String name, {int head = 0}) => VersusSide(
      name: name, crest: kPlayerCrests.first, sword: 'bamboo_sword', blade: '$name blade', stats: kPlayerStats,
      gear: Progress().gearLookOf(), head: head,
    );

/// Chủ phòng và khách trong một tiến trình, không qua mạng: mỗi khung chủ phòng chụp, khách nhận ảnh đã lật và sự
/// kiện; chạm của khách đi thẳng vào bộ đọc bên phải của chủ phòng. [guestScreen]: màn khách (mặc định cùng cỡ).
/// [dropFx]: không giao sự kiện cho khách (khách chỉ còn ảnh chụp).
class Pair {
  Pair({Vector2? guestScreen, this.dropFx = false}) {
    host = DuelGame(
        seed: 7, progress: Progress()..setHaptics(false), region: 'dojo', night: false,
        versus: VersusSetup(role: VersusRole.host, me: side('Host'), them: side('Guest', head: 1), bestOf: 1, seed: 11))
      ..onGameResize(Vector2(390, 844));
    guest = DuelGame(
        seed: 8, progress: guestProgress, region: 'dojo', night: false,
        versus: VersusSetup(
            role: VersusRole.guest, me: side('Guest', head: 1), them: side('Host'), bestOf: 1, seed: 11))
      ..onGameResize(guestScreen ?? Vector2(390, 844));
    host
      ..fxOut = (e) {
        fx.add(e);
        log.add(e);
        if (host.phase == Phase.banner) bannerLog.add(e);
      }
      ..begin(0);
    guest.onTouch = host.remoteTouch;
  }

  late final DuelGame host, guest;
  final bool dropFx;
  final guestProgress = Progress()..setHaptics(false);
  final fx = <FxEvent>[];

  /// Mọi sự kiện chủ phòng đã gửi.
  final log = <FxEvent>[];

  /// Sự kiện chủ phòng gửi trong pha băng rôn (mở trận).
  final bannerLog = <FxEvent>[];
  int _seq = 0;
  double _t = 0;

  void step([int n = 1]) {
    for (var i = 0; i < n; i++) {
      host.update(.016);
      _t += 16;
      guest
        ..pushShot(host.versusShot(_seq++, _t).mirrored())
        ..pushFx(dropFx ? const [] : List.of(fx));
      fx.clear();
      guest.update(.016);
    }
  }

  /// Vào đánh, hai người đứng yên trong tầm nhau (đứng đủ lâu để ảnh trễ của khách đuổi kịp).
  void toFight() {
    for (var i = 0; i < 400 && host.phase != Phase.fight; i++) {
      step();
    }
    host.pl
      ..x = -60
      ..dir = 1;
    host.en
      ..x = 60
      ..dir = -1;
    step(20);
  }

  /// Khách vuốt tới trên màn của mình.
  void guestSwipe() {
    final g = guest, c = g.ringCenter;
    g.pointerDown(9, c * g.scale);
    for (var k = 1; k <= 4; k++) {
      g.pointerMove(9, (c + Offset(DuelGame.ringR * k / 4, 0)) * g.scale);
    }
    g.pointerUp(9);
  }
}

/// Mọi sự kiện chủ phòng gửi mang đúng số con số của loại đó ([FxKind.arity]).
void expectArity(List<FxEvent> log) {
  for (final e in log) {
    expect(e.n.length, e.kind.arity, reason: '${e.kind}');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // các bài test dưới đọc nhịp của bài lễ cũ (bụi đáp, tiếng vút, vẩy mực)
  setUpAll(() {
    DuelGame.debugOpening = 0;
    DuelGame.debugClosing = 0;
  });

  test('khách thấy mình bên trái: chỗ đứng lật, đúng người, cùng pha, cùng hiệp', () {
    final p = Pair()..toFight();
    final h = p.host, g = p.guest;
    expect(g.phase, Phase.fight);
    expect(g.round, h.round);
    expect(g.pl.x, closeTo(-h.en.x, .01));
    expect(g.en.x, closeTo(-h.pl.x, .01));
    expect(g.pl.dir, -h.en.dir);
    expect(g.pl.hp, h.en.hp);
    expect(g.pl.isPlayer, isTrue);
  });

  test('cầu của khách là cầu chủ phòng lật', () {
    final p = Pair()..toFight();
    for (var x = -4000.0; x <= 4000; x += 9.1) {
      expect(p.guest.plan!.deckAt(x), p.host.plan!.deckAt(-x), reason: 'x = $x');
    }
  });

  test('khách không chạy luật: chạm chỉ phản hồi tại chỗ và giao đi', () {
    final p = Pair()..toFight();
    final sent = <RingTouch>[];
    p.guest.onTouch = sent.add;
    p.guest.pointerDown(1, p.guest.ringCenter * p.guest.scale);
    expect(sent.single.kind, TouchKind.down);
    expect(p.guest.debugStepBursts, 1);
    p.step(3);
    expect(p.guest.pl.state, isNot(FState.guard));
  });

  test('khách vuốt tới: đòn trúng ở chủ phòng, khách thấy máu bên kia giảm, chữ bật lên', () {
    final p = Pair()..toFight();
    final g = p.guest;
    p.guestSwipe();
    expect(p.host.en.state, FState.windup);
    for (var i = 0; i < 80 && p.host.pl.hp == p.host.pl.stats.maxHp; i++) {
      p.step();
    }
    p.step(15);
    expect(p.host.pl.hp, lessThan(p.host.pl.stats.maxHp));
    expect(g.en.hp, lessThan(g.en.stats.maxHp));
    expect(g.popCount, greaterThan(0));
  });

  test('hết hiệp: khách theo tỉ số (đã lật) và dấu, tiến trình khách không đổi', () {
    final p = Pair()..toFight();
    final before = jsonEncode(p.guestProgress.toJson());
    p.host.pl.hp = 1;
    final g = p.guest;
    p.guestSwipe();
    for (var i = 0; i < 700 && !g.stampShown; i++) {
      p.step();
    }
    expect(g.vsScore, [1, 0]);
    expect(g.phase, Phase.ending);
    expect(g.stampShown, isTrue);
    expect(jsonEncode(p.guestProgress.toJson()), before);
    expectArity(p.log);
    expect(p.log.map((e) => e.kind).toSet(),
        containsAll([FxKind.landDust, FxKind.chiburi, FxKind.inkHit, FxKind.ritualLine, FxKind.buzz, FxKind.cheer]));
  });

  test('câu cúi chào: chủ phòng gửi câu đã chọn, khách hiện đúng câu đó (không tự bốc)', () {
    final p = Pair()..toFight();
    p.host.pl.hp = 1;
    p.guestSwipe();
    for (var i = 0; i < 700 && !p.guest.stampShown; i++) {
      p.step();
    }
    final line = p.log.singleWhere((e) => e.kind == FxKind.ritualLine);
    // người thắng là người bên phải chủ phòng (người ở máy khách)
    expect(line.n[0], 1);
    expect(line.n[1], 0);
    expect(p.host.debugRitualSay, isNotEmpty);
    expect(p.guest.debugRitualSay, p.host.debugRitualSay);
    // khách không có sự kiện thì không có câu (không tự bốc câu khác)
    final q = Pair(dropFx: true)..toFight();
    q.host.pl.hp = 1;
    q.guestSwipe();
    for (var i = 0; i < 700 && !q.guest.stampShown; i++) {
      q.step();
    }
    expect(q.host.debugRitualSay, isNotEmpty);
    expect(q.guest.debugRitualSay, isEmpty);
  });

  test('chữ hụt đà (chém người đang đứng dậy) gửi bằng khoá; khách hiện theo ngôn ngữ của máy mình', () {
    final p = Pair()..toFight();
    p.host.en
      ..state = FState.rise
      ..t = 0
      ..blend = false;
    p.host.localTouch(const RingTouch(TouchKind.down, 1, 0, 0));
    for (var k = 1; k <= 4; k++) {
      p.host.localTouch(RingTouch(TouchKind.move, 1, k / 4, 0));
    }
    p.host.localTouch(const RingTouch(TouchKind.up, 1, 0, 0));
    for (var i = 0; i < 60 && !p.log.any((e) => e.kind == FxKind.pop); i++) {
      p.step();
    }
    final pop = p.log.firstWhere((e) => e.kind == FxKind.pop);
    expect(pop.s, '#overreach');
    p.step(12);
    expect(p.guest.debugPops.map((e) => e.$1), contains(S.popOverreach));
    // chủ phòng chém người đang đứng dậy: chủ phòng nói câu trách; ở máy khách người nói là người bên phải
    expect(p.host.debugRiseSayBy, same(p.host.pl));
    expect(p.log.where((e) => e.kind == FxKind.riseSay).map((e) => e.n[0]), [0]);
    expect(p.guest.debugRiseSayBy, same(p.guest.en));
    expectArity(p.log);
  });

  test('câu trách khi chém người đang đứng dậy: người ở máy khách chém thì cũng nói, khách thấy mình nói', () {
    final p = Pair()..toFight();
    p.host.pl
      ..state = FState.rise
      ..t = 0
      ..blend = false;
    p.guestSwipe();
    for (var i = 0; i < 60 && !p.log.any((e) => e.kind == FxKind.riseSay); i++) {
      p.step();
    }
    expect(p.log.where((e) => e.kind == FxKind.riseSay).map((e) => e.n[0]), [1]);
    expect(p.host.debugRiseSayBy, same(p.host.en));
    p.step(12);
    expect(p.guest.debugRiseSayBy, same(p.guest.pl));
    expectArity(p.log);
  });

  test('ảnh chụp hỏng (combo, bộ múa, trạng thái ngoài miền; thiếu khớp) không làm khách đổ', () {
    final p = Pair()..toFight();
    final g = p.guest, s = p.host.versusShot(100000, 1e7).mirrored();
    FighterShot bad(FighterShot f, {List<Offset>? joints}) => FighterShot(
          x: f.x, dir: f.dir, state: 99, t: f.t, dur: f.dur, h: 7, hp: f.hp, hpGhost: f.hpGhost, posture: f.posture,
          brokenUntil: f.brokenUntil, move: 10, routine: 99, dead: f.dead, ringOut: f.ringOut, swordOut: f.swordOut,
          walking: f.walking, joints: joints ?? f.joints,
        );
    g.pushShot(MatchShot(
      seq: s.seq, sentMs: s.sentMs, gt: s.gt, phase: 9, phaseT: s.phaseT, round: s.round, scoreL: s.scoreL,
      scoreR: s.scoreR, tilt: s.tilt, on: s.on, stampAt: s.stampAt, ritual: s.ritual, ritualRun: s.ritualRun,
      leftWon: s.leftWon, faller: s.faller, l: bad(s.l), r: bad(s.r, joints: const [Offset.zero]),
    ));
    for (var i = 0; i < 20; i++) {
      g.update(.016);
    }
    expect(g.pl.move, isNull);
    expect(g.pl.routine, isNull);
  });

  test('khách màn khác cỡ: người đứng trên mặt cầu của máy khách (điểm ảnh chụp theo mặt cầu)', () {
    final p = Pair(guestScreen: Vector2(390, 700))..toFight();
    final h = p.host, g = p.guest;
    expect(g.ground, isNot(closeTo(h.ground, 20)));
    for (final f in [g.pl, g.en]) {
      final j = g.jointsOf(f), feet = math.max(j[J.ff].dy, j[J.bf].dy);
      expect(feet, closeTo(g.ground, 4), reason: 'chân ${f.isPlayer ? 'trái' : 'phải'}');
    }
    // cùng dáng với chủ phòng (lật), chỉ dời theo mặt cầu
    final hj = h.jointsOf(h.en), gj = g.jointsOf(g.pl);
    expect(gj[J.head].dy - g.ground, closeTo(hj[J.head].dy - h.ground, 1.5));
    expect(gj[J.head].dx, closeTo(-hj[J.head].dx, 1.5));
  });

  test('khách màn khác cỡ: chữ bật lên và mực theo mặt cầu của máy khách', () {
    final p = Pair(guestScreen: Vector2(390, 700))..toFight();
    final g = p.guest;
    p.guestSwipe();
    for (var i = 0; i < 80 && p.host.pl.hp == p.host.pl.stats.maxHp; i++) {
      p.step();
    }
    p.step(12);
    expect(g.popCount, greaterThan(0));
    // chữ bật lên trên đầu (235 trên mặt cầu) theo mặt cầu máy khách
    expect(g.debugPops.first.$2, closeTo(g.ground - 235, 1));
    // vệt nổ mực đúng tầm chém giữa trên mặt cầu máy khách; không hạt nào bay lên trời
    expect(g.debugParts.any((o) => (o.dy - (g.ground - kCutLevel[1])).abs() < 1), isTrue);
    expect(g.debugParts.where((o) => o.dy < g.ground - 300), isEmpty);
  });

  /// Số hạt mực của [g] quanh hoành độ [x] (±[r]).
  int partsNear(DuelGame g, double x, [double r = 25]) => g.debugParts.where((o) => (o.dx - x).abs() <= r).length;

  test('chủ phòng gửi bụi đáp lúc mở trận và rung đáp của hai bên; khách phát lại, lật', () {
    final p = Pair()..toFight();
    final lands = p.log.where((e) => e.kind == FxKind.landDust).toList();
    expect(lands, hasLength(2));
    expect(lands.map((e) => e.n[0].sign).toSet(), {-1.0, 1.0});
    final buzz = p.bannerLog.where((e) => e.kind == FxKind.buzz && e.n[1] == 2).map((e) => e.n[0]).toList();
    expect(buzz, unorderedEquals([0.0, 1.0]));
    // phát lại trên máy khách: sáu vệt và một làn sương ở x đã lật, ngay trên mặt cầu của khách
    final g = p.guest;
    expect(partsNear(g, -400), 0);
    g
      ..pushFx([FxEvent(FxKind.landDust, g.gt, [400])])
      ..update(.016);
    expect(partsNear(g, -400), 7);
    expect(g.debugParts.where((o) => o.dx == -400 && o.dy == g.ground - 4), hasLength(1));
  });

  test('tiếng vút nghi thức mở trận: mỗi người chỉ nghe tiếng của mình', () {
    final p = Pair()..toFight();
    final swings = [
      for (final e in p.bannerLog)
        if (e.kind == FxKind.sound && e.n[0] == Sfx.swing.index) e,
    ];
    // chủ phòng tự nghe tiếng của mình (không gửi); khách nghe tiếng của người bên phải chủ phòng (xoay kiếm, đá)
    expect(swings, hasLength(2));
    expect(swings.every((e) => e.n[1] > 0), isTrue);
  });

  test('lễ kết trận: giọt mực vẩy khỏi lưỡi kiếm là sự kiện của chủ phòng, khách phát lại', () {
    final p = Pair()..toFight();
    p.host.pl.hp = 1;
    p.guestSwipe();
    for (var i = 0; i < 700 && !p.guest.stampShown; i++) {
      p.step();
    }
    final drops = p.log.where((e) => e.kind == FxKind.chiburi).toList();
    expect(drops, hasLength(1));
    // mũi kiếm trên mặt cầu: y theo mặt cầu là số âm; người thắng là người bên phải chủ phòng, vẩy về phía mặt
    expect(drops.single.n[1], lessThan(0));
    final g = p.guest;
    expect(partsNear(g, -500), 0);
    g
      ..pushFx([FxEvent(FxKind.chiburi, g.gt, [500, -100, 1])])
      ..update(.016);
    expect(partsNear(g, -500), 6);
    for (final o in g.debugParts.where((o) => (o.dx + 500).abs() <= 25)) {
      expect(o.dx, lessThanOrEqualTo(-500));
      expect(o.dy, lessThan(g.ground - 90));
    }
  });

  test('khách không chạy kịch bản nghi thức: không có sự kiện thì không có bụi đáp, không có lễ', () {
    final p = Pair(dropFx: true)..toFight();
    final g = p.guest;
    expect(g.phase, Phase.fight);
    expect(g.debugParts, isEmpty);
    p.host.pl.hp = 1;
    p.guestSwipe();
    for (var i = 0; i < 700 && !g.stampShown; i++) {
      p.step();
    }
    expect(g.stampShown, isTrue);
    // mọi hạt mực (trúng đòn, bụi ngã, giọt vẩy) đều tới từ sự kiện
    expect(g.debugParts, isEmpty);
  });

  test('sự kiện hỏng (thiếu số, sai chỉ số) bị bỏ qua, không đổ trận', () {
    final p = Pair()..toFight();
    final g = p.guest;
    g
      ..pushFx([
        FxEvent(FxKind.sound, g.gt, [9999, 0, 0, 1]),
        FxEvent(FxKind.splash, g.gt, [1]),
        FxEvent(FxKind.moveBanner, g.gt, [0], 'no_such_move'),
        FxEvent(FxKind.pop, g.gt, [0, 0]),
        FxEvent(FxKind.cheer, g.gt, []),
      ])
      ..update(.016);
    p.step(2);
    expect(g.phase, Phase.fight);
  });

  test('khách nhận độ trễ khứ hồi trong ảnh chụp lên HUD', () {
    final p = Pair();
    p.host.pingMs = 57;
    p.toFight();
    expect(p.guest.pingMs, 57);
  });
}
