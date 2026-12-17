// lib/net/protocol.dart
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart' show debugPrint;

import '../game/fighter.dart' show ComboKind, FState;
import '../game/gear.dart' show kAttachments, kGear;
import '../game/moves.dart' show kMoves;
import '../game/versus.dart';
import '../game/world.dart' show kRealmRegions;
import 'player_card.dart';

export 'player_card.dart';

// Gói nhận từ dây có thể hỏng: các hàm `try...` ở dưới trả null thay vì ném lỗi lên người gọi.

/// Phiên bản giao thức mạng; đổi cách mã hoá gói thì tăng. 2: ảnh chụp mang độ trễ khứ hồi, y tính theo mặt cầu.
/// 3: thêm sự kiện bụi đáp, giọt mực vẩy, câu trách, câu cúi chào ([FxKind.landDust], [FxKind.chiburi],
/// [FxKind.riseSay], [FxKind.ritualLine]). 4: đầu hàng ([SurrenderMsg], cờ đầu hàng trong [OverMsg]).
const kNetVersion = 4;

/// Dấu FNV-1a 32 bit của một danh sách id (có dấu phân cách, nên `ab` khác `a`,`b`).
int catalogStampOf(Iterable<String> ids) {
  var h = 0x811c9dc5;
  void mix(int c) {
    h ^= c;
    h = (h * 0x01000193) & 0xffffffff;
  }

  for (final id in ids) {
    id.codeUnits.forEach(mix);
    mix(0x2c);
  }
  return h;
}

/// Dấu danh mục của bản đang chạy: đồ, phụ kiện, quyền phổ, vùng. Hai máy khác dấu là khác phiên bản, không cho thách.
final int kCatalog = catalogStampOf([
  ...kGear.keys,
  ...kAttachments.keys,
  for (final m in kMoves) m.id,
  for (final r in kRealmRegions) ...r,
]);

/// Gói hiện diện ở sảnh (spec giao hữu, mục 2.2), phát mỗi giây: id máy (ngẫu nhiên mỗi lần mở sảnh), tên nhân vật,
/// gia huy, kiếm (id, tên), cổng TCP, đang bận, phiên bản giao thức, dấu danh mục; máu tối đa và số quyền phổ đã luyện
/// thành (hiện trên thẻ người ở sảnh). Hai số sau là trường thêm: bản cũ bỏ qua, gói của bản cũ thiếu thì 0 và -1
/// (không hiện), nên không tăng [kNetVersion].
class Presence {
  const Presence(
      {required this.id,
      required this.name,
      required this.crest,
      required this.sword,
      required this.blade,
      this.port = 0,
      this.busy = false,
      this.net = kNetVersion,
      required this.catalog,
      this.hp = 0,
      this.scrolls = -1});

  final String id, name, crest, sword, blade;
  final int port, net, catalog;
  final bool busy;

  /// Máu tối đa (0: không biết); số quyền phổ đã luyện thành (-1: không biết).
  final int hp, scrolls;

  /// Cùng phiên bản giao thức và cùng danh mục với bản đang chạy.
  bool get compatible => net == kNetVersion && catalog == kCatalog;

  Presence copyWith({int? port, bool? busy}) => Presence(
      id: id, name: name, crest: crest, sword: sword, blade: blade, port: port ?? this.port, busy: busy ?? this.busy,
      net: net, catalog: catalog, hp: hp, scrolls: scrolls);

  Map<String, Object?> toJson() => {
        'id': id, 'name': name, 'crest': crest, 'sword': sword, 'blade': blade, 'port': port, 'busy': busy, 'net': net,
        'cat': catalog, if (hp > 0) 'hp': hp, if (scrolls >= 0) 'scr': scrolls,
      };

  /// Giải gói hiện diện nhận từ UDP (ai trong mạng cũng gửi được); hỏng thì trả null, không ném lỗi.
  static Presence? tryFromJson(Object? j) {
    if (j is! Map) return null;
    try {
      return Presence.fromJson(j.cast<String, Object?>());
    } catch (_) {
      return null;
    }
  }

  factory Presence.fromJson(Map<String, Object?> j) => Presence(
        id: j['id']! as String,
        name: j['name']! as String,
        crest: j['crest']! as String,
        sword: j['sword']! as String,
        blade: j['blade']! as String,
        port: j['port']! as int,
        busy: j['busy'] as bool? ?? false,
        net: j['net']! as int,
        catalog: j['cat']! as int,
        // trường thêm (bản cũ không gửi), ai trong mạng cũng gửi được: sai kiểu thì coi như không biết, số quá lớn thì
        // chặn lại
        hp: switch (j['hp']) { final int v when v > 0 => v.clamp(1, kCardMaxHp.toInt()), _ => 0 },
        scrolls: switch (j['scr']) { final int v when v >= 0 => v.clamp(0, kMoves.length), _ => -1 },
      );
}

/// Lời nhắn tin cậy (TCP, không được mất): chào và thẻ trang bị, lời thách, trả lời, bắt đầu, sự kiện, đầu hàng, hết
/// trận, chào về.
sealed class NetMsg {
  const NetMsg();

  Map<String, Object?> toJson();

  /// Giải một lời nhắn nhận từ dây; sai khuôn, thiếu trường, sai kiểu, loại lạ thì trả null, không ném lỗi.
  static NetMsg? tryFromJson(Object? j) {
    if (j is! Map) {
      debugPrint('NetMsg: not a map (${j.runtimeType}), dropped');
      return null;
    }
    try {
      return fromJson(j.cast<String, Object?>());
    } catch (e) {
      // ghi lý do vào log máy (lời chào hỏng thì sảnh không có thẻ người kia, lời thách bị từ chối "failed")
      debugPrint('NetMsg: bad "${j['t']}" dropped: $e');
      return null;
    }
  }

  static NetMsg fromJson(Map<String, Object?> j) => switch (j['t']) {
        'hello' => HelloMsg(
            card: PlayerCard.fromJson((j['card']! as Map).cast<String, Object?>()),
            udpPort: j['udp']! as int,
            net: j['net']! as int,
            catalog: j['cat']! as int,
            // id máy (bản cũ không gửi, hay sai kiểu): rỗng
            id: switch (j['id']) { final String s => s, _ => '' }),
        'challenge' => ChallengeMsg(
            bestOf: j['bestOf']! as int,
            region: j['region']! as String,
            night: j['night'] as bool? ?? false,
            rain: j['rain'] as bool? ?? false),
        'reply' => ReplyMsg(accept: j['accept']! as bool, reason: j['reason'] as String?),
        'start' => StartMsg(seed: j['seed']! as int),
        'fx' => FxBatchMsg([
            for (final e in j['events']! as List) FxEvent.fromJson((e as Map).cast<String, Object?>()),
          ]),
        'over' => OverMsg(
            hostWon: j['hostWon']! as bool,
            hostScore: j['hs']! as int,
            guestScore: j['gs']! as int,
            surrendered: j['sur'] as bool? ?? false),
        'surrender' => const SurrenderMsg(),
        'bye' => const ByeMsg(),
        final t => throw FormatException('NetMsg: unknown type $t'),
      };
}

/// Chào khi vừa nối: thẻ trang bị, cổng UDP của mình, phiên bản giao thức, dấu danh mục, id máy trong sảnh (phân xử
/// hai lời thách chéo; rỗng là không biết).
class HelloMsg extends NetMsg {
  const HelloMsg({required this.card, required this.udpPort, required this.net, required this.catalog, this.id = ''});

  final PlayerCard card;
  final int udpPort, net, catalog;
  final String id;

  bool get compatible => net == kNetVersion && catalog == kCatalog;

  @override
  Map<String, Object?> toJson() =>
      {'t': 'hello', 'card': card.toJson(), 'udp': udpPort, 'net': net, 'cat': catalog, if (id.isNotEmpty) 'id': id};
}

/// Lời thách: thể thức (1 hoặc 3 hiệp), sân (id vùng), trời (đêm, mưa; bản cũ không gửi thì ngày nắng).
class ChallengeMsg extends NetMsg {
  const ChallengeMsg({required this.bestOf, required this.region, this.night = false, this.rain = false});

  final int bestOf;
  final String region;
  final bool night, rain;

  @override
  Map<String, Object?> toJson() =>
      {'t': 'challenge', 'bestOf': bestOf, 'region': region, if (night) 'night': true, if (rain) 'rain': true};
}

/// Trả lời lời thách; từ chối thì lý do: `declined`, `busy`, `timeout`, `version`, `failed` (chưa nhận lời chào đọc
/// được; bản cũ đọc là bị từ chối).
class ReplyMsg extends NetMsg {
  const ReplyMsg({required this.accept, this.reason});

  final bool accept;
  final String? reason;

  @override
  Map<String, Object?> toJson() => {'t': 'reply', 'accept': accept, if (reason != null) 'reason': reason};
}

/// Chủ phòng bắt đầu trận: hạt giống cầu.
class StartMsg extends NetMsg {
  const StartMsg({required this.seed});

  final int seed;

  @override
  Map<String, Object?> toJson() => {'t': 'start', 'seed': seed};
}

/// Sự kiện hiệu ứng của một khung trên máy chủ phòng.
class FxBatchMsg extends NetMsg {
  const FxBatchMsg(this.events);

  final List<FxEvent> events;

  @override
  Map<String, Object?> toJson() => {'t': 'fx', 'events': [for (final e in events) e.toJson()]};
}

/// Hết trận (theo góc nhìn chủ phòng); [surrendered]: bên thua đã đầu hàng.
class OverMsg extends NetMsg {
  const OverMsg({required this.hostWon, required this.hostScore, required this.guestScore, this.surrendered = false});

  final bool hostWon, surrendered;
  final int hostScore, guestScore;

  @override
  Map<String, Object?> toJson() =>
      {'t': 'over', 'hostWon': hostWon, 'hs': hostScore, 'gs': guestScore, if (surrendered) 'sur': true};
}

/// Khách đầu hàng: thua cả trận; chủ phòng (nắm luật) đặt kết quả rồi gửi [OverMsg] như hết trận thường.
class SurrenderMsg extends NetMsg {
  const SurrenderMsg();

  @override
  Map<String, Object?> toJson() => {'t': 'surrender'};
}

/// Rời đi (về sảnh, đóng thẻ).
class ByeMsg extends NetMsg {
  const ByeMsg();

  @override
  Map<String, Object?> toJson() => {'t': 'bye'};
}

/// Loại gói nhanh (UDP), byte đầu của gói.
enum DgKind { shot, inputs, ping, pong, shotCompact }

DgKind? datagramKind(Uint8List b) => b.isEmpty || b[0] >= DgKind.values.length ? null : DgKind.values[b[0]];

class _W {
  _W(int cap) : _b = ByteData(cap);

  final ByteData _b;
  int _o = 0;

  void u8(int v) => _b.setUint8(_o++, v);
  void i8(int v) => _b.setInt8(_o++, v);
  void u16(int v) {
    _b.setUint16(_o, v, Endian.little);
    _o += 2;
  }

  void i16(int v) {
    _b.setInt16(_o, v, Endian.little);
    _o += 2;
  }

  void u32(int v) {
    _b.setUint32(_o, v, Endian.little);
    _o += 4;
  }

  void f32(double v) {
    _b.setFloat32(_o, v, Endian.little);
    _o += 4;
  }

  void f64(double v) {
    _b.setFloat64(_o, v, Endian.little);
    _o += 8;
  }

  void pt(Offset p) {
    f32(p.dx);
    f32(p.dy);
  }

  Uint8List done() => Uint8List.fromList(_b.buffer.asUint8List(0, _o));
}

class _R {
  _R(Uint8List b) : _b = ByteData.sublistView(b);

  final ByteData _b;
  int _o = 0;

  int u8() => _b.getUint8(_o++);
  int i8() => _b.getInt8(_o++);
  int u16() {
    final v = _b.getUint16(_o, Endian.little);
    _o += 2;
    return v;
  }

  int i16() {
    final v = _b.getInt16(_o, Endian.little);
    _o += 2;
    return v;
  }

  int u32() {
    final v = _b.getUint32(_o, Endian.little);
    _o += 4;
    return v;
  }

  double f32() {
    final v = _b.getFloat32(_o, Endian.little);
    _o += 4;
    return v;
  }

  double f64() {
    final v = _b.getFloat64(_o, Endian.little);
    _o += 8;
    return v;
  }

  Offset pt() => Offset(f32(), f32());
}

void _putFighter(_W w, FighterShot f) {
  w
    ..f32(f.x)
    ..i8(f.dir < 0 ? -1 : 1)
    ..u8(f.state)
    ..f32(f.t)
    ..f32(f.dur)
    ..u8(f.h)
    ..f32(f.hp)
    ..f32(f.hpGhost)
    ..f32(f.posture)
    ..f32(f.brokenUntil)
    ..i8(f.move)
    ..i16(f.routine)
    ..u8((f.dead ? 1 : 0) |
        (f.ringOut ? 2 : 0) |
        (f.swordOut ? 4 : 0) |
        (f.walking ? 8 : 0) |
        (f.sword != null ? 16 : 0) |
        (f.hat != null ? 32 : 0));
  f.joints.forEach(w.pt);
  f.sword?.forEach(w.pt);
  f.hat?.forEach(w.pt);
}

FighterShot _getFighter(_R r) {
  final x = r.f32(), dir = r.i8().toDouble(), state = r.u8(), t = r.f32(), dur = r.f32(), h = r.u8();
  final hp = r.f32(), ghost = r.f32(), posture = r.f32(), broken = r.f32(), move = r.i8(), routine = r.i16();
  final flags = r.u8();
  final joints = [for (var i = 0; i < 12; i++) r.pt()];
  final sword = flags & 16 != 0 ? [r.pt(), r.pt()] : null;
  final hat = flags & 32 != 0 ? [r.pt(), r.pt()] : null;
  return FighterShot(
    x: x, dir: dir, state: state, t: t, dur: dur, h: h, hp: hp, hpGhost: ghost, posture: posture, brokenUntil: broken,
    move: move, routine: routine, dead: flags & 1 != 0, ringOut: flags & 2 != 0, swordOut: flags & 4 != 0,
    walking: flags & 8 != 0, joints: joints, sword: sword, hat: hat,
  );
}

/// Ảnh chụp trận thành gói UDP (little-endian, khoảng 370 byte).
Uint8List encodeShot(MatchShot s) {
  final w = _W(512)
    ..u8(DgKind.shot.index)
    ..u32(s.seq)
    ..f64(s.sentMs)
    ..f32(s.gt)
    ..u8(s.phase)
    ..f32(s.phaseT)
    ..u8(s.round)
    ..u8(s.scoreL)
    ..u8(s.scoreR)
    ..f32(s.tilt)
    ..u8((s.on ? 1 : 0) | (s.leftWon ? 2 : 0))
    ..f32(s.stampAt)
    ..i8(s.ritual)
    ..f32(s.ritualRun)
    ..i8(s.faller)
    ..u16(s.pingMs == null ? _noPing : s.pingMs!.clamp(0, _noPing - 1));
  _putFighter(w, s.l);
  _putFighter(w, s.r);
  // Khí (trường tuỳ chọn, sau phần chính: máy bản cũ đọc đủ phần chính rồi bỏ qua phần dư): Khí hai bên, bit thiếu Khí
  w
    ..u8(_qiByte(s.l.qi))
    ..u8(_qiByte(s.r.qi))
    ..u8((s.l.qiShort & 1) | ((s.r.qiShort & 1) << 1));
  return w.done();
}

/// Khí trong gói đầy đủ: 0 là không gửi, còn lại 1 + Khí × 50 (bước 0,02 hạt).
int _qiByte(double? qi) => qi == null || !qi.isFinite ? 0 : 1 + (qi.clamp(0.0, 5.0) * 50).round();
double? _qiOfByte(int v) => v == 0 ? null : (v - 1) / 50;

MatchShot decodeShot(Uint8List b) {
  final r = _R(b)..u8();
  final seq = r.u32(), sent = r.f64(), gt = r.f32(), phase = r.u8(), phaseT = r.f32(), round = r.u8();
  final sl = r.u8(), sr = r.u8(), tilt = r.f32(), flags = r.u8(), stampAt = r.f32(), ritual = r.i8();
  final ritualRun = r.f32(), faller = r.i8(), ping = r.u16();
  var l = _getFighter(r), rr = _getFighter(r);
  // gói của chủ phòng bản cũ không có phần Khí
  if (b.length - r._o >= 3) {
    final ql = r.u8(), qr = r.u8(), short = r.u8();
    l = l.withQi(_qiOfByte(ql), short & 1);
    rr = rr.withQi(_qiOfByte(qr), (short >> 1) & 1);
  }
  return MatchShot(
    seq: seq, sentMs: sent, gt: gt, phase: phase, phaseT: phaseT, round: round, scoreL: sl, scoreR: sr, tilt: tilt,
    on: flags & 1 != 0, stampAt: stampAt, ritual: ritual, ritualRun: ritualRun, leftWon: flags & 2 != 0,
    faller: faller, l: l, r: rr, pingMs: ping == _noPing ? null : ping,
  );
}

// ---------- ảnh chụp gọn cho Bluetooth ----------
//
// Đường BLE chỉ có vài trăm byte mỗi khung nên ảnh chụp lượng tử hoá: ≤ 196 byte (đứng ~164, kiếm và nón văng cả hai
// người là tối đa), so với ~370 byte của [encodeShot] (Wi-Fi dùng bản đầy đủ, không đổi).
// - Toạ độ thế giới (x, mọi điểm khớp, kiếm, nón; đơn vị theo mặt cầu như [FighterShot]): int16, bước 1/4 đơn vị, miền
//   ±8191,75, sai số tối đa 0,125; ngoài miền thì kẹp.
// - Thời gian (ms): giờ gửi và giờ trận u32 bước 0,25 ms (sai số 0,125 ms); nhịp pha, nhịp trạng thái, độ dài trạng
//   thái, lễ u16 bước 1 ms (miền 0..65535, kẹp); mốc dấu kết trận u16, 0xffff là chưa tới; lúc hết vỡ thế là i16 ms
//   lệch so với giờ trận, cờ riêng cho "không vỡ".
// - Máu, vệt máu, thế: u16 bước 1/4 (miền 0..16383,75). Độ nghiêng sàn: i16 bước 1/4096 (±8 rad).
// - Số thứ tự u32, tỉ số, hiệp, chiêu, tầng, trạng thái: nguyên như bản đầy đủ.

const _qWorld = 4.0, _qTime = 4.0, _qVital = 4.0, _qTilt = 4096.0;
const _shotNever = 0xffff;

int _qi(double v, double scale, int lo, int hi) =>
    v.isNaN ? 0 : (v * scale).clamp(lo.toDouble(), hi.toDouble()).round();

void _cpt(_W w, Offset p) {
  w
    ..i16(_qi(p.dx, _qWorld, -32768, 32767))
    ..i16(_qi(p.dy, _qWorld, -32768, 32767));
}

Offset _gpt(_R r) => Offset(r.i16() / _qWorld, r.i16() / _qWorld);

void _putFighterCompact(_W w, FighterShot f, double gt) {
  final broken = f.brokenUntil >= 0;
  w
    ..i16(_qi(f.x, _qWorld, -32768, 32767))
    ..u8(f.state)
    ..u16(_qi(f.t, 1, 0, 65535))
    ..u16(_qi(f.dur, 1, 0, 65535))
    // cờ: 0 chết, 1 ra bãi, 2 kiếm văng, 3 đi bộ, 4 có kiếm, 5 có nón, 6 hướng phải, 7 đang vỡ thế, 8-9 tầng,
    // 10-14 Khí (0 không gửi, còn lại 1 + Khí × 6), 15 bit thiếu Khí; máy bản cũ không đọc các bit 10-15
    ..u16((f.dead ? 1 : 0) |
        (f.ringOut ? 2 : 0) |
        (f.swordOut ? 4 : 0) |
        (f.walking ? 8 : 0) |
        (f.sword != null ? 16 : 0) |
        (f.hat != null ? 32 : 0) |
        (f.dir >= 0 ? 64 : 0) |
        (broken ? 128 : 0) |
        ((f.h & 3) << 8) |
        (_qiBits(f.qi) << 10) |
        ((f.qiShort & 1) << 15))
    ..u16(_qi(f.hp, _qVital, 0, 65535))
    ..u16(_qi(f.hpGhost, _qVital, 0, 65535))
    ..u16(_qi(f.posture, _qVital, 0, 65535))
    ..i16(broken ? _qi(f.brokenUntil - gt, 1, -32768, 32767) : 0)
    ..i8(f.move.clamp(-1, 127).toInt())
    ..i8(f.routine.clamp(-1, 127).toInt());
  for (final p in [...f.joints, ...?f.sword, ...?f.hat]) {
    _cpt(w, p);
  }
}

/// Khí trong gói gọn: 5 bit, 0 là không gửi, còn lại 1 + Khí × 6 (bước 1/6 hạt).
int _qiBits(double? qi) => qi == null || !qi.isFinite ? 0 : 1 + (qi.clamp(0.0, 5.0) * 6).round();

FighterShot _getFighterCompact(_R r, double gt) {
  final x = r.i16() / _qWorld, state = r.u8(), t = r.u16().toDouble(), dur = r.u16().toDouble();
  final flags = r.u16(), hp = r.u16() / _qVital, ghost = r.u16() / _qVital, posture = r.u16() / _qVital;
  final broken = r.i16(), move = r.i8(), routine = r.i8();
  final joints = [for (var i = 0; i < 12; i++) _gpt(r)];
  final sword = flags & 16 != 0 ? [_gpt(r), _gpt(r)] : null;
  final hat = flags & 32 != 0 ? [_gpt(r), _gpt(r)] : null;
  return FighterShot(
    x: x, dir: flags & 64 != 0 ? 1 : -1, state: state, t: t, dur: dur, h: (flags >> 8) & 3, hp: hp, hpGhost: ghost,
    posture: posture, brokenUntil: flags & 128 != 0 ? gt + broken : -1, move: move, routine: routine,
    dead: flags & 1 != 0, ringOut: flags & 2 != 0, swordOut: flags & 4 != 0, walking: flags & 8 != 0,
    joints: joints, sword: sword, hat: hat,
    qi: switch ((flags >> 10) & 31) { 0 => null, final v => (v - 1) / 6 },
    qiShort: (flags >> 15) & 1,
  );
}

/// Ảnh chụp trận thành gói gọn cho BLE (little-endian, ≤ 196 byte); độ chính xác ghi ở đầu mục này.
Uint8List encodeShotCompact(MatchShot s) {
  final gt = (_qi(s.gt, _qTime, 0, 0xffffffff)) / _qTime;
  final w = _W(256)
    ..u8(DgKind.shotCompact.index)
    ..u32(s.seq & 0xffffffff)
    ..u32(_qi(s.sentMs, _qTime, 0, 0xffffffff))
    ..u32(_qi(s.gt, _qTime, 0, 0xffffffff))
    ..u8(s.phase)
    ..u16(_qi(s.phaseT, 1, 0, 65535))
    ..u8(s.round)
    ..u8(s.scoreL)
    ..u8(s.scoreR)
    ..i16(_qi(s.tilt, _qTilt, -32768, 32767))
    ..u8((s.on ? 1 : 0) | (s.leftWon ? 2 : 0))
    ..u16(s.stampAt.isNaN || s.stampAt >= _shotNever ? _shotNever : _qi(s.stampAt, 1, 0, _shotNever - 1))
    ..i8(s.ritual)
    ..u16(_qi(s.ritualRun, 1, 0, 65535))
    ..i8(s.faller)
    ..u16(s.pingMs == null ? _noPing : s.pingMs!.clamp(0, _noPing - 1).toInt());
  _putFighterCompact(w, s.l, gt);
  _putFighterCompact(w, s.r, gt);
  return w.done();
}

/// Giải gói ảnh chụp gọn nhận từ dây; gói ngắn, thừa byte, sai loại, giá trị ngoài miền thì trả null.
MatchShot? tryDecodeShotCompact(Uint8List b) {
  if (datagramKind(b) != DgKind.shotCompact) return null;
  try {
    final r = _R(b)..u8();
    final seq = r.u32(), sent = r.u32() / _qTime, gt = r.u32() / _qTime, phase = r.u8(), phaseT = r.u16().toDouble();
    final round = r.u8(), sl = r.u8(), sr = r.u8(), tilt = r.i16() / _qTilt, flags = r.u8(), stamp = r.u16();
    final ritual = r.i8(), ritualRun = r.u16().toDouble(), faller = r.i8(), ping = r.u16();
    final l = _getFighterCompact(r, gt), rr = _getFighterCompact(r, gt);
    if (r._o != b.length) return null;
    final s = MatchShot(
      seq: seq, sentMs: sent, gt: gt, phase: phase, phaseT: phaseT, round: round, scoreL: sl, scoreR: sr, tilt: tilt,
      on: flags & 1 != 0, stampAt: stamp == _shotNever ? 1e9 : stamp.toDouble(), ritual: ritual, ritualRun: ritualRun,
      leftWon: flags & 2 != 0, faller: faller, l: l, r: rr, pingMs: ping == _noPing ? null : ping,
    );
    return _shotSane(s) ? s : null;
  } catch (_) {
    return null;
  }
}

/// Độ trễ khứ hồi trong ảnh chụp: số không dấu 16 bit, giá trị này là chưa đo.
const _noPing = 0xffff;

/// Gói thao tác: (số thứ tự, thao tác); máy khách gửi kèm vài thao tác gần nhất để gói rơi không làm mất thao tác.
Uint8List encodeInputs(List<(int, RingTouch)> items) {
  assert(items.length <= 255, 'encodeInputs: số thao tác phải <= 255');
  if (items.length > 255) items = items.sublist(items.length - 255);
  final w = _W(2 + items.length * 15)
    ..u8(DgKind.inputs.index)
    ..u8(items.length);
  for (final (seq, t) in items) {
    w
      ..u32(seq)
      ..u8(t.kind.index)
      ..u16(t.pointer & 0xffff)
      ..f32(t.nx)
      ..f32(t.ny);
  }
  return w.done();
}

List<(int, RingTouch)> decodeInputs(Uint8List b) {
  final r = _R(b)..u8();
  final n = r.u8();
  return [
    for (var i = 0; i < n; i++)
      (r.u32(), RingTouch(TouchKind.values[r.u8()], r.u16(), r.f32(), r.f32())),
  ];
}

/// Ping (chủ phòng gửi mỗi giây) và pong (khách gửi trả nguyên số): số thứ tự, giờ gửi của chủ phòng.
Uint8List encodePing(DgKind kind, int seq, double ms) => (_W(13)
      ..u8(kind.index)
      ..u32(seq)
      ..f64(ms))
    .done();

(int, double) decodePing(Uint8List b) {
  final r = _R(b)..u8();
  return (r.u32(), r.f64());
}

/// Giải gói ảnh chụp nhận từ dây; gói ngắn, hỏng, sai loại thì trả null.
MatchShot? tryDecodeShot(Uint8List b) {
  if (datagramKind(b) != DgKind.shot) return null;
  try {
    final s = decodeShot(b);
    return _shotSane(s) ? s : null;
  } catch (_) {
    return null;
  }
}

/// Giải gói thao tác nhận từ dây; gói ngắn, hỏng, sai loại thì trả null.
List<(int, RingTouch)>? tryDecodeInputs(Uint8List b) {
  if (datagramKind(b) != DgKind.inputs) return null;
  try {
    return decodeInputs(b);
  } catch (_) {
    return null;
  }
}

/// Giải gói ping hay pong nhận từ dây; gói ngắn, hỏng, sai loại thì trả null.
(int, double)? tryDecodePing(Uint8List b) {
  final k = datagramKind(b);
  if (k != DgKind.ping && k != DgKind.pong) return null;
  try {
    return decodePing(b);
  } catch (_) {
    return null;
  }
}

/// Ảnh chụp từ dây hợp lệ: số hữu hạn, chỉ số enum trong miền (state, tầng, pha, combo, bộ múa), hướng mặt khác 0.
bool _shotSane(MatchShot s) {
  bool ok(FighterShot f) =>
      f.state < FState.values.length &&
      f.h <= 2 &&
      f.move >= -1 &&
      f.move < ComboKind.values.length &&
      f.routine >= -1 &&
      f.routine < kMoves.length &&
      f.dir != 0 &&
      [f.x, f.dir, f.t, f.dur, f.hp, f.hpGhost, f.posture, f.brokenUntil].every((v) => v.isFinite) &&
      f.joints.every((o) => o.dx.isFinite && o.dy.isFinite) &&
      [...?f.sword, ...?f.hat].every((o) => o.dx.isFinite && o.dy.isFinite);
  return s.phase < kShotPhases &&
      [s.sentMs, s.gt, s.phaseT, s.tilt, s.stampAt, s.ritualRun].every((v) => v.isFinite) &&
      ok(s.l) &&
      ok(s.r);
}

/// Số pha trận (`Phase` của duel_game: menu, banner, fight, ending).
const kShotPhases = 4;
