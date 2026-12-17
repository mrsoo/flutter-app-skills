// lib/game/versus.dart
import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'fighter.dart' show Stats;
import 'gear_draw.dart' show GearLook;

/// Vai của máy này trong trận giao hữu (spec giao hữu, mục 3): chủ phòng tính trận, khách vẽ theo ảnh chụp.
enum VersusRole { host, guest }

/// Loại sự kiện ngón tay.
enum TouchKind { down, move, up, cancel }

/// Một sự kiện ngón tay đã quy về vòng kiếm của người chạm (spec giao hữu, mục 3.1): toạ độ tương đối tâm vòng chia bán
/// kính vòng, theo màn của chính người đó (người đó luôn đứng bên trái màn mình). [pointer] là số ngón (16 bit).
class RingTouch {
  const RingTouch(this.kind, this.pointer, this.nx, this.ny);

  final TouchKind kind;
  final int pointer;
  final double nx, ny;

  @override
  bool operator ==(Object other) =>
      other is RingTouch && other.kind == kind && other.pointer == pointer && other.nx == nx && other.ny == ny;

  @override
  int get hashCode => Object.hash(kind, pointer, nx, ny);

  @override
  String toString() => 'RingTouch($kind, $pointer, $nx, $ny)';
}

/// Một bên trận giao hữu, dựng từ thẻ trang bị: tên nhân vật, gia huy, kiếm (id và tên), chỉ số đã cộng thuộc tính
/// đồ, đồ để vẽ, quyền phổ đã luyện thành, mẫu đầu ensō (cố định theo hạt giống trận cho hai máy vẽ giống nhau).
class VersusSide {
  const VersusSide(
      {required this.name,
      required this.crest,
      required this.sword,
      required this.blade,
      required this.stats,
      required this.gear,
      this.mastered = const {},
      this.head = 0});

  final String name, crest, sword, blade;
  final Stats stats;
  final GearLook gear;
  final Set<String> mastered;
  final int head;
}

/// Cấu hình trận giao hữu của máy này: [me] là người ở máy này (luôn bên trái), [them] là người ở máy kia; thể thức
/// [bestOf] (1 hoặc 3); [seed] hạt giống cầu của chủ phòng (khách dựng cùng cầu, lật).
class VersusSetup {
  const VersusSetup({required this.role, required this.me, required this.them, required this.bestOf, required this.seed});

  final VersusRole role;
  final VersusSide me, them;
  final int bestOf;
  final int seed;

  /// Số hiệp phải thắng: 1 hiệp thì 1, ba hiệp thì 2.
  static int toWinOf(int bestOf) => bestOf ~/ 2 + 1;
  int get toWin => toWinOf(bestOf);
}

/// Kết quả trận giao hữu, theo góc nhìn máy này; [surrendered]: bên thua đã đầu hàng (tỉ số là số hiệp lúc đầu hàng).
class VersusResult {
  const VersusResult({required this.won, required this.myScore, required this.theirScore, this.surrendered = false});

  final bool won, surrendered;
  final int myScore, theirScore;
}

double _l(double a, double b, double u) => a + (b - a) * u;

List<Offset> _lerpPts(List<Offset> a, List<Offset> b, double u) =>
    [for (var i = 0; i < math.min(a.length, b.length); i++) Offset(_l(a[i].dx, b[i].dx, u), _l(a[i].dy, b[i].dy, u))];

List<Offset> _flip(List<Offset> p) => [for (final o in p) Offset(-o.dx, o.dy)];

/// Ảnh chụp một người đấu (spec giao hữu, mục 3.2): chỗ đứng, hướng mặt, trạng thái và nhịp, tầng, máu, vệt máu, thế,
/// lúc hết vỡ thế, combo, bộ múa (chỉ số trong `kMoves`), cờ, khung xương đã giải (12 khớp; ragdoll là các điểm thân),
/// kiếm văng và nón văng (hai điểm mỗi thứ) nếu có; Khí (spec Khí, mục 3: chủ phòng tính, khách chỉ vẽ; null là chủ
/// phòng bản cũ không gửi) và bit thấp số lần thiếu Khí ([qiShort], đổi thì vòng kiếm máy khách loé xám). Hai trường
/// Khí là trường tuỳ chọn trong gói: máy bản cũ bỏ qua.
///
/// Toạ độ không theo màn: x là hoành độ thế giới (gốc giữa cầu lúc mở trận), y của mọi điểm là độ cao so với mặt cầu
/// (y − ground của máy gửi; âm là trên mặt cầu). Máy nhận cộng ground của chính nó, nên hai máy khác tỉ lệ màn vẫn đặt
/// người đúng trên mặt cầu.
class FighterShot {
  const FighterShot({
    required this.x,
    required this.dir,
    required this.state,
    required this.t,
    required this.dur,
    required this.h,
    required this.hp,
    required this.hpGhost,
    required this.posture,
    required this.brokenUntil,
    required this.move,
    required this.routine,
    required this.dead,
    required this.ringOut,
    required this.swordOut,
    required this.walking,
    required this.joints,
    this.sword,
    this.hat,
    this.qi,
    this.qiShort = 0,
  });

  final double x, dir, t, dur, hp, hpGhost, posture, brokenUntil;
  final double? qi;
  final int qiShort;
  final int state, h, move, routine;
  final bool dead, ringOut, swordOut, walking;
  final List<Offset> joints;
  final List<Offset>? sword, hat;

  FighterShot _with({double? x, double? dir, List<Offset>? joints, List<Offset>? sword, List<Offset>? hat, double? t,
          double? hp, double? hpGhost, double? posture, double? qi, int? qiShort}) =>
      FighterShot(
        x: x ?? this.x, dir: dir ?? this.dir, state: state, t: t ?? this.t, dur: dur, h: h, hp: hp ?? this.hp,
        hpGhost: hpGhost ?? this.hpGhost, posture: posture ?? this.posture, brokenUntil: brokenUntil, move: move,
        routine: routine, dead: dead, ringOut: ringOut, swordOut: swordOut, walking: walking,
        joints: joints ?? this.joints, sword: sword ?? this.sword, hat: hat ?? this.hat, qi: qi ?? this.qi,
        qiShort: qiShort ?? this.qiShort,
      );

  /// Bản có Khí [qi] và bit thiếu Khí [short] (giải gói: hai trường tuỳ chọn đọc sau phần chính).
  FighterShot withQi(double? qi, int short) => FighterShot(
        x: x, dir: dir, state: state, t: t, dur: dur, h: h, hp: hp, hpGhost: hpGhost, posture: posture,
        brokenUntil: brokenUntil, move: move, routine: routine, dead: dead, ringOut: ringOut, swordOut: swordOut,
        walking: walking, joints: joints, sword: sword, hat: hat, qi: qi, qiShort: short,
      );

  /// Lật trái phải quanh tâm sàn (x = 0).
  FighterShot mirrored() => _with(
        x: -x,
        dir: -dir,
        joints: _flip(joints),
        sword: sword == null ? null : _flip(sword!),
        hat: hat == null ? null : _flip(hat!),
      );

  /// Nội suy chỗ đứng, khung xương, thế; trạng thái, máu (giữ nét gọn của thanh máu) lấy ảnh gần hơn.
  static FighterShot lerp(FighterShot a, FighterShot b, double u) {
    final n = u < .5 ? a : b;
    final sa = a.sword, sb = b.sword, ha = a.hat, hb = b.hat;
    return n._with(
      x: _l(a.x, b.x, u),
      joints: _lerpPts(a.joints, b.joints, u),
      t: a.state == b.state ? _l(a.t, b.t, u) : n.t,
      posture: _l(a.posture, b.posture, u),
      qi: a.qi != null && b.qi != null ? _l(a.qi!, b.qi!, u) : n.qi,
      sword: sa != null && sb != null ? _lerpPts(sa, sb, u) : n.sword,
      hat: ha != null && hb != null ? _lerpPts(ha, hb, u) : n.hat,
    );
  }
}

/// Ảnh chụp trận (spec giao hữu, mục 3.2), chủ phòng gửi 30 lần mỗi giây: số thứ tự, giờ gửi (đồng hồ chủ phòng, ms),
/// giờ trận, pha (`Phase.index`) và thời gian pha, số hiệp, tỉ số hai bên, độ nghiêng sàn, đang đánh, mốc dấu kết trận,
/// người làm lễ (-1 không, 0 trái, 1 phải) và đã làm bao lâu, bên trái thắng hiệp vừa rồi, người đang rơi khe
/// (-1 không, 0 trái, 1 phải), hai người (toạ độ theo mặt cầu, xem [FighterShot]), độ trễ khứ hồi chủ phòng đo được
/// ([pingMs], ms; null là chưa đo) để HUD máy khách hiện cùng số.
class MatchShot {
  const MatchShot({
    required this.seq,
    required this.sentMs,
    required this.gt,
    required this.phase,
    required this.phaseT,
    required this.round,
    required this.scoreL,
    required this.scoreR,
    required this.tilt,
    required this.on,
    required this.stampAt,
    required this.ritual,
    required this.ritualRun,
    required this.leftWon,
    required this.faller,
    required this.l,
    required this.r,
    this.pingMs,
  });

  final int seq, phase, round, scoreL, scoreR, ritual, faller;
  final int? pingMs;
  final double sentMs, gt, phaseT, tilt, stampAt, ritualRun;
  final bool on, leftWon;
  final FighterShot l, r;

  static int _side(int s) => s < 0 ? s : 1 - s;

  /// Lật cho máy khách: đổi vai hai bên, x đảo dấu quanh tâm sàn, sàn nghiêng ngược.
  MatchShot mirrored() => MatchShot(
        seq: seq, sentMs: sentMs, gt: gt, phase: phase, phaseT: phaseT, round: round, scoreL: scoreR, scoreR: scoreL,
        tilt: -tilt, on: on, stampAt: stampAt, ritual: _side(ritual), ritualRun: ritualRun, leftWon: !leftWon,
        faller: _side(faller), l: r.mirrored(), r: l.mirrored(), pingMs: pingMs,
      );

  /// Nội suy giữa hai ảnh cùng hiệp, cùng pha; khác hiệp hay khác pha thì lấy ảnh gần hơn nguyên vẹn.
  static MatchShot lerp(MatchShot a, MatchShot b, double u) {
    final n = u < .5 ? a : b;
    if (a.round != b.round || a.phase != b.phase) return n;
    return MatchShot(
      seq: n.seq, sentMs: _l(a.sentMs, b.sentMs, u), gt: _l(a.gt, b.gt, u), phase: n.phase,
      phaseT: _l(a.phaseT, b.phaseT, u), round: n.round, scoreL: n.scoreL, scoreR: n.scoreR, tilt: _l(a.tilt, b.tilt, u),
      on: n.on, stampAt: n.stampAt, ritual: n.ritual,
      ritualRun: a.ritual == b.ritual ? _l(a.ritualRun, b.ritualRun, u) : n.ritualRun, leftWon: n.leftWon,
      faller: n.faller, l: FighterShot.lerp(a.l, b.l, u), r: FighterShot.lerp(a.r, b.r, u), pingMs: n.pingMs,
    );
  }
}

/// Sự kiện hiệu ứng một lần (spec giao hữu, mục 3.2), chủ phòng gửi kèm, không mất; máy khách phát lại đúng lúc giờ trận
/// tới [gt]. Số liệu trong [n] theo từng loại (x là hoành độ thế giới; y là độ cao so với mặt cầu, y − ground của chủ
/// phòng, âm là trên mặt cầu, máy khách cộng ground của nó như [FighterShot]; bên: 0 trái, 1 phải):
/// - [FxKind.sound]: `Sfx.index`, x, y, âm lượng.
/// - [FxKind.inkHit]: x, y, nặng (0/1), kết liễu (0/1). [FxKind.splash]: x, y, hướng, số giọt.
/// - [FxKind.burst]: x, y, số vệt, to (0/1). [FxKind.dust]: x, cỡ, khoảng hai chân, trôi. [FxKind.dustAt]: x, cỡ, khoảng.
/// - [FxKind.pop]: x, y, màu ARGB, cỡ chữ, hướng vết; [s] là `#khoá` của chữ có sẵn (hit, block...) hoặc chữ thô.
/// - [FxKind.shake]: biên độ. [FxKind.punch]: x, y, độ giật. [FxKind.finisher]: x, y. [FxKind.flash]: không số.
/// - [FxKind.moveBanner]: bên; [s] là id quyển. [FxKind.cutProps]: bên, tầng.
/// - [FxKind.knock]: x vật, vận tốc ngang, x nơi chạm. [FxKind.kickWind]: bên, giờ sinh, (tuỳ chọn) 1 là mũi chân sau.
/// - [FxKind.passLine]: x, y, hướng, giờ sinh, dựng đứng (1) hay nằm ngang (0). [FxKind.passHit]: giờ. [FxKind.dashSlice]: x, y, hướng, góc, giờ sinh.
/// - [FxKind.cheer]: bên người chém, mức (`kd`). [FxKind.buzz]: bên, kiểu rung (0 mạnh, 1 vừa, 2 nhẹ, 3 chọn).
/// - [FxKind.glow]: bên (vòng kiếm loé lúc gạt).
/// - [FxKind.landDust]: x (bụi mực lúc đáp sau cú lộn mở trận). [FxKind.chiburi]: x, y mũi kiếm, hướng vẩy (giọt mực
///   vẩy khỏi lưỡi kiếm trong lễ kết trận).
/// - [FxKind.riseSay]: bên người nói (chém người đang đứng dậy thì nói câu trách).
/// - [FxKind.ritualLine]: bên người thắng, chủ phòng thắng (0/1), chỉ số câu trong `RitualLines.pool` (câu nói lúc cúi
///   chào; mỗi máy hiện câu đó theo ngôn ngữ của mình).
///
/// - [FxKind.gust]: x, hướng thổi, giờ sinh (luồng gió mực của chiêu Thính phong).
/// - [FxKind.strain]: bên, lần lặp thứ mấy (thanh thế rung báo đòn lặp).
///
/// [arity]: số con số chủ phòng gửi cho loại đó (ít hơn là gói hỏng, máy khách bỏ qua).
enum FxKind {
  sound(4),
  inkHit(4),
  splash(4),
  burst(4),
  dust(4),
  dustAt(3),
  pop(5),
  shake(1),
  punch(3),
  finisher(2),
  flash(0),
  moveBanner(1),
  cutProps(2),
  knock(3),
  kickWind(2),
  passLine(4),
  passHit(1),
  dashSlice(5),
  cheer(2),
  buzz(2),
  glow(1),
  landDust(1),
  chiburi(3),
  riseSay(1),
  ritualLine(3),
  gust(3),
  petals(4),
  sparks(4),
  steam(1),
  strain(2);

  const FxKind(this.arity);
  final int arity;
}

class FxEvent {
  const FxEvent(this.kind, this.gt, this.n, [this.s = '']);

  final FxKind kind;
  final double gt;
  final List<double> n;
  final String s;

  /// Mọi số đều hữu hạn (JSON không mã hoá được NaN, vô cực).
  bool get finite => gt.isFinite && n.every((x) => x.isFinite);

  Map<String, Object?> toJson() => {'k': kind.index, 'g': gt, 'n': n, if (s.isNotEmpty) 's': s};

  factory FxEvent.fromJson(Map<String, Object?> j) => FxEvent(
        FxKind.values[j['k']! as int],
        (j['g']! as num).toDouble(),
        [for (final x in j['n']! as List) (x as num).toDouble()],
        j['s'] as String? ?? '',
      );
}

/// Bộ đệm ảnh chụp của máy khách (spec giao hữu, mục 3.2): bỏ gói cũ đến muộn, ước lượng lệch đồng hồ hai máy bằng độ
/// lệch nhỏ nhất (giờ nhận − giờ gửi), vẽ trễ [delayMs] so với giờ chủ phòng để luôn có hai ảnh kẹp hai bên mà nội suy.
class ShotBuffer {
  ShotBuffer({this.delayMs = 100});

  final double delayMs;
  final _shots = <MatchShot>[];
  double? _offset;

  int get length => _shots.length;

  /// Gói [s] nhận lúc [recvMs] (đồng hồ máy khách).
  void add(MatchShot s, double recvMs) {
    if (_shots.isNotEmpty && s.seq <= _shots.last.seq) return;
    final o = recvMs - s.sentMs;
    final off = _offset;
    _offset = off == null ? o : math.min(off, o);
    _shots.add(s);
    if (_shots.length > 32) _shots.removeAt(0);
  }

  /// Ảnh chụp để vẽ ở giờ máy khách [nowMs]; chưa có gói nào thì null.
  MatchShot? sample(double nowMs) {
    final off = _offset;
    if (_shots.isEmpty || off == null) return null;
    final t = nowMs - off - delayMs;
    if (t <= _shots.first.sentMs) return _shots.first;
    for (var i = _shots.length - 1; i > 0; i--) {
      final a = _shots[i - 1], b = _shots[i];
      if (a.sentMs <= t) {
        if (t >= b.sentMs) return b;
        return MatchShot.lerp(a, b, (t - a.sentMs) / (b.sentMs - a.sentMs));
      }
    }
    return _shots.last;
  }
}

/// Độ trễ khứ hồi trên HUD trận giao hữu: chưa đo, tốt (dưới [kPingWarm] ms), chậm (tới [kPingBad] ms), kém (trên
/// [kPingBad] ms). Ba vạch sóng sáng theo [bars].
enum PingGrade {
  none(0),
  good(3),
  warm(2),
  bad(1);

  const PingGrade(this.bars);
  final int bars;
}

const kPingWarm = 80, kPingBad = 150;

PingGrade pingGradeOf(int? ms) => ms == null
    ? PingGrade.none
    : ms < kPingWarm
    ? PingGrade.good
    : ms <= kPingBad
    ? PingGrade.warm
    : PingGrade.bad;
