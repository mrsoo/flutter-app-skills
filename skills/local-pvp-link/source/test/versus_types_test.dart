// test/versus_types_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/game/versus.dart';

FighterShot fighter(double x, {double dir = 1, int state = 0, double hp = 100}) => FighterShot(
      x: x, dir: dir, state: state, t: 10, dur: 100, h: 1, hp: hp, hpGhost: hp, posture: 20, brokenUntil: -1,
      move: -1, routine: -1, dead: false, ringOut: false, swordOut: false, walking: false,
      joints: [for (var i = 0; i < 12; i++) Offset(x + i, 400 - i * 10.0)],
    );

MatchShot shot(int seq, double sent, {double lx = -75, double rx = 75, int round = 0, int phase = 2}) => MatchShot(
      seq: seq, sentMs: sent, gt: sent, phase: phase, phaseT: sent, round: round, scoreL: 1, scoreR: 0, tilt: .05,
      on: true, stampAt: 1e9, ritual: 0, ritualRun: -1, leftWon: true, faller: -1,
      l: fighter(lx), r: fighter(rx, dir: -1, hp: 80),
    );

void main() {
  test('lật trái phải: đổi vai hai bên, x đảo dấu, hướng mặt đảo, khớp xương đảo, tỉ số đổi chỗ', () {
    final s = shot(1, 0);
    final m = s.mirrored();
    expect(m.l.x, -75); // bên phải cũ (x 75) thành bên trái
    expect(m.l.hp, 80);
    expect(m.l.dir, 1);
    expect(m.r.x, 75);
    expect(m.r.dir, -1);
    expect(m.l.joints[3], const Offset(-78, 370));
    expect(m.scoreL, 0);
    expect(m.scoreR, 1);
    expect(m.leftWon, isFalse);
    expect(m.ritual, 1);
    expect(m.tilt, -.05);
    final back = m.mirrored();
    expect(back.l.x, s.l.x);
    expect(back.r.joints, s.r.joints);
    expect(back.scoreL, s.scoreL);
  });

  test('nội suy: vị trí, khớp xương giữa hai ảnh; trạng thái lấy ảnh gần hơn; khác hiệp thì không nội suy', () {
    final a = shot(1, 0, lx: -100), b = shot(2, 100, lx: -60);
    final m = MatchShot.lerp(a, b, .25);
    expect(m.l.x, closeTo(-90, 1e-9));
    expect(m.l.joints[0].dx, closeTo(-90, 1e-9));
    expect(m.gt, closeTo(25, 1e-9));
    expect(m.seq, 1);
    final c = shot(3, 200, lx: 0, round: 1);
    expect(MatchShot.lerp(b, c, .4).l.x, -60);
    expect(MatchShot.lerp(b, c, .6).round, 1);
  });

  test('bộ đệm: gói cũ đến muộn thì bỏ; vẽ trễ 100 ms theo giờ máy chủ; nội suy giữa hai gói', () {
    final buf = ShotBuffer();
    expect(buf.sample(0), isNull);
    // máy khách nhận trễ 40 ms so với lúc máy chủ gửi
    buf.add(shot(1, 0, lx: -100), 40);
    buf.add(shot(3, 66, lx: -34), 106);
    buf.add(shot(2, 33, lx: -67), 120); // đến muộn sau gói 3: bỏ
    expect(buf.length, 2);
    // giờ máy khách 173 → giờ máy chủ 133 → trừ trễ vẽ 100 → 33: giữa gói 1 và gói 3, phần 0,5
    final m = buf.sample(173)!;
    expect(m.l.x, closeTo(-67, 1e-9));
    // quá gói mới nhất thì giữ gói mới nhất
    expect(buf.sample(1000)!.l.x, -34);
    // trước gói đầu thì gói đầu
    expect(buf.sample(0)!.l.x, -100);
  });

  test('sự kiện: JSON đi về nguyên vẹn', () {
    const e = FxEvent(FxKind.pop, 1234.5, [10, -20.5, 4294967295, 26, -1], '#hit');
    final back = FxEvent.fromJson(e.toJson());
    expect(back.kind, FxKind.pop);
    expect(back.gt, 1234.5);
    expect(back.n, e.n);
    expect(back.s, '#hit');
  });

  test('cần thắng mấy hiệp: 1 hiệp là 1, ba hiệp là 2', () {
    expect(VersusSetup.toWinOf(1), 1);
    expect(VersusSetup.toWinOf(3), 2);
  });
}
