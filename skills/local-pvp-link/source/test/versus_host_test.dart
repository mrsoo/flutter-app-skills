import 'dart:convert';
import 'dart:math' as math;

import 'package:flame/game.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/app/progress.dart';
import 'package:one_blade/game/bridge_plan.dart';
import 'package:one_blade/game/duel_game.dart';
import 'package:one_blade/game/fighter.dart';
import 'package:one_blade/game/moves.dart';
import 'package:one_blade/game/sword_ring.dart';
import 'package:one_blade/game/versus.dart';
import 'package:one_blade/net/protocol.dart';

VersusSide side(String name, {int head = 0, Set<String> mastered = const {}}) => VersusSide(
      name: name, crest: kPlayerCrests.first, sword: 'bamboo_sword', blade: '$name blade', stats: kPlayerStats,
      gear: Progress().gearLookOf(), head: head, mastered: mastered,
    );

/// Trận giao hữu ở máy chủ phòng, chưa nối mạng: vào đánh, hai người đứng trong tầm nhau.
DuelGame host(Progress p, {int bestOf = 1, Set<String> theirMoves = const {}, Vector2? screen}) {
  final g = DuelGame(
      seed: 7, progress: p, region: 'dojo', night: false,
      versus: VersusSetup(
          role: VersusRole.host, me: side('Host'), them: side('Guest', head: 1, mastered: theirMoves), bestOf: bestOf,
          seed: 11))
    ..onGameResize(screen ?? Vector2(390, 844))
    ..begin(0);
  for (var i = 0; i < 400 && g.phase != Phase.fight; i++) {
    g.update(.016);
  }
  expect(g.phase, Phase.fight);
  g.pl
    ..x = -60
    ..dir = 1;
  g.en
    ..x = 60
    ..dir = -1;
  return g;
}

void frames(DuelGame g, int n) {
  for (var i = 0; i < n; i++) {
    g.update(.016);
  }
}

/// Người ở máy kia vuốt từ lõi ra theo ([dx], [dy]) trên màn của họ (họ đứng bên trái màn họ: dx dương là tới).
void remoteSwipe(DuelGame g, double dx, double dy) {
  g.remoteTouch(const RingTouch(TouchKind.down, 9, 0, 0));
  for (var k = 1; k <= 4; k++) {
    g.remoteTouch(RingTouch(TouchKind.move, 9, dx * k / 4, dy * k / 4));
  }
  g.remoteTouch(const RingTouch(TouchKind.up, 9, 0, 0));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('người máy kia vuốt tới trên màn họ: bên phải chém giữa về bên trái, trúng', () {
    final g = host(Progress()..setHaptics(false));
    remoteSwipe(g, 1, 0);
    expect(g.en.state, FState.windup);
    expect(g.en.h, 1);
    for (var i = 0; i < 60 && g.pl.hp == g.pl.stats.maxHp; i++) {
      g.update(.016);
    }
    expect(g.pl.hp, lessThan(g.pl.stats.maxHp));
  });

  test('chạm của chủ phòng: phản hồi tại chỗ ngay, luật chỉ áp khi lớp mạng trả về (localTouch)', () {
    final g = host(Progress()..setHaptics(false));
    final touches = <RingTouch>[];
    g.onTouch = touches.add;
    g.pointerDown(1, g.ringCenter * g.scale);
    expect(touches.single, const RingTouch(TouchKind.down, 1, 0, 0));
    expect(g.debugStepBursts, 1); // icon nút đỡ bung ngay
    expect(g.pl.state, isNot(FState.guard));
    g.localTouch(touches.single);
    expect(g.pl.state, FState.guard);
  });

  test('không có AI: đứng yên năm giây, bên phải không ra đòn', () {
    final g = host(Progress()..setHaptics(false));
    frames(g, 320);
    expect(g.pl.hp, g.pl.stats.maxHp);
    expect(g.en.state, FState.idle);
  });

  test('không thưởng, không ghi tiến trình; thua hiệp thì đếm tỉ số; đủ hiệp thì có kết quả', () {
    final p = Progress()..setHaptics(false);
    final before = jsonEncode(p.toJson());
    final g = host(p);
    g.pl.hp = 1;
    remoteSwipe(g, 1, 0);
    for (var i = 0; i < 120 && g.phase != Phase.ending; i++) {
      g.update(.016);
    }
    expect(g.phase, Phase.ending);
    expect(g.vsScore, [0, 1]);
    for (var i = 0; i < 1200 && g.versusResult.value == null; i++) {
      g.update(.016);
    }
    final r = g.versusResult.value!;
    expect(r.won, isFalse);
    expect((r.myScore, r.theirScore), (0, 1));
    expect(jsonEncode(p.toJson()), before);
    expect(g.menu.value, isNull);
  });

  test('ba hiệp: thua hiệp đầu thì sang hiệp hai, chưa có kết quả', () {
    final g = host(Progress()..setHaptics(false), bestOf: 3);
    g.pl.hp = 1;
    remoteSwipe(g, 1, 0);
    for (var i = 0; i < 1400 && g.round == 0; i++) {
      g.update(.016);
    }
    expect(g.round, 1);
    expect(g.phase, Phase.banner);
    expect(g.versusResult.value, isNull);
    expect(g.vsScore, [0, 1]);
    expect(g.pl.hp, g.pl.stats.maxHp);
  });

  test('HUD ghi tên nhân vật hai bên; độ trễ chưa đo cho tới khi lớp mạng đặt', () {
    final g = host(Progress());
    expect(g.debugNames, ('Host', 'Guest'));
    expect(g.pingMs, isNull);
    g.pingMs = 42;
    frames(g, 2);
    expect(g.pingMs, 42);
  });

  test('hộp thư sự kiện: trúng đòn thì có tiếng, mực, chữ bật (khoá chữ, không phải chữ theo ngôn ngữ)', () {
    final g = host(Progress()..setHaptics(false));
    final fx = <FxEvent>[];
    g.fxOut = fx.add;
    remoteSwipe(g, 1, 0);
    frames(g, 40);
    final kinds = fx.map((e) => e.kind).toSet();
    expect(kinds, containsAll([FxKind.sound, FxKind.inkHit, FxKind.pop, FxKind.shake]));
    expect(fx.where((e) => e.kind == FxKind.pop).map((e) => e.s), contains('#hit'));
    expect(fx.every((e) => e.gt <= g.gt), isTrue);
  });

  test('hộp thư sự kiện: sự kiện có số không hữu hạn bị bỏ (không làm hỏng mã hoá JSON, không đóng kết nối)', () {
    final g = host(Progress());
    final fx = <FxEvent>[];
    g.fxOut = fx.add;
    g.debugFx(FxKind.shake, [double.nan]);
    g.debugFx(FxKind.shake, [double.infinity]);
    g.debugFx(FxKind.shake, [double.negativeInfinity]);
    expect(fx, isEmpty);
    g.debugFx(FxKind.shake, [7]);
    expect(fx.single.n, [7]);
    expect(() => jsonEncode(FxBatchMsg(fx).toJson()), returnsNormally);
    expect(const FxEvent(FxKind.shake, double.nan, [1]).finite, isFalse);
  });

  test('ảnh chụp đúng trạng thái chủ phòng', () {
    final g = host(Progress());
    final s = g.versusShot(3, 99);
    expect(s.seq, 3);
    expect(s.sentMs, 99);
    expect(s.l.x, g.pl.x);
    expect(s.r.x, g.en.x);
    expect(s.r.dir, -1);
    expect(s.l.hp, g.pl.hp);
    expect(s.l.joints, hasLength(12));
    expect(s.phase, Phase.fight.index);
    expect(s.round, 0);
    expect(s.ritual, -1);
  });

  test('cầu lật cho máy khách: có mặt cầu ở x khi và chỉ khi cầu gốc có mặt cầu ở −x', () {
    final a = BridgePlan(seed: 41, density: 1.3), b = BridgePlan(seed: 41, density: 1.3, mirror: true);
    for (var x = -6000.0; x <= 6000; x += 3.7) {
      expect(b.deckAt(x), a.deckAt(-x), reason: 'x = $x');
    }
  });

  // ---------- thêm ngoài brief: các điểm nối từ Task 6 ----------

  test('thao tác của máy kia không bung icon, không đụng vòng kiếm của chủ phòng', () {
    final g = host(Progress()..setHaptics(false));
    remoteSwipe(g, 1, 0);
    expect(g.en.state, FState.windup);
    expect(g.debugStepBursts, 0);
    expect(g.lastMove, isNull);
  });

  test('người máy kia ra chiêu theo quyền phổ trên thẻ của họ (chém giữa rồi kéo chấm tới: Truy phong)', () {
    // chấm combo nằm ở chỗ nghỉ phía lưng, trên màn của họ (họ quay mặt sang phải)
    final dot = Offset.fromDirection(dotRest(1), kDotR) / DuelGame.ringR;
    DuelGame play(Set<String> theirs) {
      final g = host(Progress()..setHaptics(false), theirMoves: theirs);
      remoteSwipe(g, 1, 0);
      frames(g, 45);
      expect(g.en.state, FState.idle);
      g.remoteTouch(RingTouch(TouchKind.down, 4, dot.dx, dot.dy));
      frames(g, 3);
      expect(g.en.state, FState.stance);
      g
        ..remoteTouch(const RingTouch(TouchKind.move, 4, .5, .3))
        ..remoteTouch(const RingTouch(TouchKind.move, 4, .9, 0))
        ..remoteTouch(const RingTouch(TouchKind.up, 4, 0, 0));
      // nhát chém vừa xong còn hồi nhịp chung (250 ms): thả chấm sớm thì đứng thế thủ chờ hết nhịp rồi mới ra
      for (var i = 0; i < 40 && g.en.state == FState.stance; i++) {
        frames(g, 1);
      }
      return g;
    }

    final known = play({'chase_wind'});
    expect(known.en.state, FState.routine);
    expect(known.en.routine, 'chase_wind');
    expect(known.lastMove, isNull); // chiêu của máy kia không ghi vào bộ đọc của chủ phòng
    final unknown = play(const {});
    expect(unknown.en.state, FState.combo);
  });

  test('trận giao hữu không tạm dừng (máy kia vẫn đánh)', () {
    final g = host(Progress()..setHaptics(false))..pause();
    expect(g.onHold.value, isFalse);
    expect(g.menu.value, isNull);
  });

  test('trận thường: HUD vẫn ghi tên kiếm người chơi và tên đối thủ, không có tỉ số giao hữu', () {
    final p = Progress();
    final g = DuelGame(seed: 7, progress: p, region: 'dojo', night: false)
      ..onGameResize(Vector2(390, 844))
      ..begin(0);
    expect(g.debugNames, (p.bladeName(g.pl.sword), g.lineup[0].name));
    expect(g.vsScore, [0, 0]);
  });

  // ---------- sửa vòng 1 ----------

  test('toạ độ không theo màn: hai chủ phòng khác tỉ lệ màn cho cùng ảnh chụp và cùng sự kiện (y theo mặt cầu)', () {
    (List<MatchShot>, List<FxEvent>) run(Vector2 screen) {
      final g = host(Progress()..setHaptics(false), screen: screen);
      final fx = <FxEvent>[];
      g.fxOut = fx.add;
      // nhát chí mạng: thân thành ragdoll rơi xuống sàn (vật lý theo ground của máy); đòn thường không còn quật ngã
      // người thế cao (người dùng 2026-11-02)
      g.pl.hp = 1;
      remoteSwipe(g, 1, 0);
      final shots = <MatchShot>[];
      for (var i = 0; i < 90; i++) {
        g.update(.016);
        shots.add(g.versusShot(i, i * 16.0));
      }
      return (shots, fx);
    }

    final (sa, fa) = run(Vector2(390, 700));
    final (sb, fb) = run(Vector2(390, 900));
    expect(sa.any((s) => s.l.state == FState.rag.index), isTrue);
    void near(Offset a, Offset b) {
      expect(a.dx, closeTo(b.dx, 1e-3));
      expect(a.dy, closeTo(b.dy, 1e-3));
    }

    for (var i = 0; i < sa.length; i++) {
      final a = sa[i], b = sb[i];
      for (final (x, y) in [(a.l, b.l), (a.r, b.r)]) {
        expect(x.state, y.state);
        expect(x.x, closeTo(y.x, 1e-3));
        expect(x.joints.length, y.joints.length);
        for (var k = 0; k < x.joints.length; k++) {
          near(x.joints[k], y.joints[k]);
        }
        // đứng trên mặt cầu: chân chạm sàn ở độ cao 0, không theo ground của máy
        if (x.state == FState.idle.index) expect(x.joints.map((o) => o.dy).reduce(math.max), closeTo(0, 4));
      }
    }
    expect(fa.length, fb.length);
    expect(fa, isNotEmpty);
    for (var i = 0; i < fa.length; i++) {
      expect(fa[i].kind, fb[i].kind);
      expect(fa[i].s, fb[i].s);
      for (var k = 0; k < fa[i].n.length; k++) {
        expect(fa[i].n[k], closeTo(fb[i].n[k], 1e-3), reason: '${fa[i].kind} n[$k]');
      }
    }
    final hit = fa.firstWhere((e) => e.kind == FxKind.inkHit);
    expect(hit.n[1], lessThan(0)); // chỗ chém trúng ở trên mặt cầu
  });

  /// Chủ phòng chạm [pts] (toạ độ tương đối tâm vòng): phản hồi tại chỗ, rồi lớp mạng trả ngay về luật ([localTouch]).
  void hostDrag(DuelGame g, List<Offset> pts, {int holdFrames = 0}) {
    final touches = <RingTouch>[];
    g.onTouch = (t) {
      touches.add(t);
      g.localTouch(t);
    };
    g.pointerDown(1, (g.ringCenter + pts.first) * g.scale);
    frames(g, holdFrames);
    for (final p in pts.skip(1)) {
      g.pointerMove(1, (g.ringCenter + p) * g.scale);
    }
  }

  test('phản hồi tại chỗ cùng hướng với luật: giữ ô dưới rồi vuốt ngang ra là chém giữa, không phải chém thấp', () {
    final g = host(Progress()..setHaptics(false));
    // ra khỏi lõi ở (60, 45): so với tâm là chéo xuống (thấp), so với chỗ giữ ô (0, 40) là ngang (giữa)
    hostDrag(g, const [Offset(0, 40), Offset(20, 42), Offset(40, 44), Offset(60, 45)]);
    expect(g.debugStepBurst, MoveStep.cutMid);
    expect(g.pl.state, FState.windup);
    expect(g.pl.h, 1);
  });

  test('phản hồi tại chỗ cùng hướng với luật: giữ ô giữa, đi ngang ô dưới rồi ra lõi, hướng tính từ ô đã giữ', () {
    final g = host(Progress()..setHaptics(false));
    // giữ ô giữa đủ lâu, trượt nhanh xuống ô dưới rồi ra (60, 50): từ ô đã giữ (0, 0) là chém thấp; nếu tính từ chỗ vào
    // ô dưới (0, 30) thì thành chém giữa
    hostDrag(g, const [Offset.zero, Offset(0, 30), Offset(60, 50)], holdFrames: 13);
    expect(g.debugStepBurst, MoveStep.cutLow);
    expect(g.pl.state, FState.windup);
    expect(g.pl.h, 2);
  });

  test('độ trễ: màu và số vạch theo mốc (150 ms vẫn là chậm, đất); ảnh chụp mang số của chủ phòng sang khách', () {
    expect([for (final ms in [null, 0, 79, 80, 150, 151, 900]) pingGradeOf(ms)], [
      PingGrade.none, PingGrade.good, PingGrade.good, PingGrade.warm, PingGrade.warm, PingGrade.bad, PingGrade.bad,
    ]);
    expect([for (final g in PingGrade.values) g.bars], [0, 3, 2, 1]);
    final g = host(Progress())..pingMs = 57;
    final shot = g.versusShot(1, 0);
    expect(shot.pingMs, 57);
    final other = host(Progress())..pingFromShot(shot.mirrored());
    expect(other.pingMs, 57);
  });
}
