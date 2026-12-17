// test/protocol_test.dart
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/app/progress.dart';
import 'package:one_blade/game/attributes.dart';
import 'package:one_blade/game/fighter.dart';
import 'package:one_blade/game/versus.dart';
import 'package:one_blade/net/protocol.dart';

FighterShot fighter(double x, {bool rag = false}) => FighterShot(
      x: x, dir: x < 0 ? 1 : -1, state: rag ? 8 : 2, t: 33.5, dur: 170, h: 2, hp: 87.5, hpGhost: 95.25, posture: 42,
      brokenUntil: -1, move: rag ? -1 : 1, routine: rag ? 7 : -1, dead: rag, ringOut: false, swordOut: rag,
      walking: !rag, joints: [for (var i = 0; i < 12; i++) Offset(x + i * 1.5, 420 - i * 12.25)],
      sword: rag ? const [Offset(10, 20), Offset(30, 40)] : null,
      hat: rag ? const [Offset(-5, 300), Offset(23, 302)] : null,
    );

NetMsg roundTrip(NetMsg m) => NetMsg.fromJson(jsonDecode(jsonEncode(m.toJson())) as Map<String, Object?>);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ảnh chụp: mã hoá nhị phân rồi giải ra đúng (độ chính xác float32), dưới 512 byte', () {
    final s = MatchShot(
      seq: 70000, sentMs: 123456.789, gt: 45678.5, phase: 3, phaseT: 812.25, round: 2, scoreL: 1, scoreR: 1,
      tilt: -.125, on: false, stampAt: 1e9, ritual: 1, ritualRun: 640.5, leftWon: true, faller: 0, l: fighter(-80),
      r: fighter(90, rag: true),
    );
    final b = encodeShot(s);
    expect(b.length, lessThan(512));
    expect(datagramKind(b), DgKind.shot);
    final d = decodeShot(b);
    expect(d.seq, 70000);
    expect(d.sentMs, 123456.789);
    expect(d.gt, closeTo(45678.5, .01));
    expect([d.phase, d.round, d.scoreL, d.scoreR, d.ritual, d.faller], [3, 2, 1, 1, 1, 0]);
    expect(d.on, isFalse);
    expect(d.leftWon, isTrue);
    expect(d.stampAt, closeTo(1e9, 100));
    expect(d.l.x, -80);
    expect(d.l.dir, 1);
    expect(d.l.walking, isTrue);
    expect(d.l.sword, isNull);
    expect(d.r.state, 8);
    expect(d.r.routine, 7);
    expect(d.r.dead, isTrue);
    expect(d.r.sword, const [Offset(10, 20), Offset(30, 40)]);
    expect(d.r.hat![1], const Offset(23, 302));
    for (var i = 0; i < 12; i++) {
      expect((d.l.joints[i] - s.l.joints[i]).distance, lessThan(.01));
    }
    expect(d.r.hpGhost, 95.25);
    expect(d.pingMs, isNull);
  });

  test('ảnh chụp mang độ trễ khứ hồi của chủ phòng (u16): chưa đo, số thường, số quá lớn bị kẹp', () {
    MatchShot shot(int? ping) => MatchShot(
          seq: 1, sentMs: 0, gt: 0, phase: 2, phaseT: 0, round: 0, scoreL: 0, scoreR: 0, tilt: 0, on: true, stampAt: 0,
          ritual: -1, ritualRun: -1, leftWon: false, faller: -1, l: fighter(-80), r: fighter(80), pingMs: ping,
        );
    expect(decodeShot(encodeShot(shot(null))).pingMs, isNull);
    expect(decodeShot(encodeShot(shot(0))).pingMs, 0);
    expect(decodeShot(encodeShot(shot(42))).pingMs, 42);
    expect(decodeShot(encodeShot(shot(70000))).pingMs, 0xfffe);
    expect(shot(42).mirrored().pingMs, 42);
    expect(MatchShot.lerp(shot(40), shot(60), .7).pingMs, 60);
  });

  test('thao tác: gói nhiều sự kiện có số thứ tự, giải ra đúng', () {
    final items = [
      (5, const RingTouch(TouchKind.down, 3, 0, 0)),
      (6, const RingTouch(TouchKind.move, 3, .5, -.25)),
      (7, const RingTouch(TouchKind.up, 3, 0, 0)),
    ];
    final b = encodeInputs(items);
    expect(datagramKind(b), DgKind.inputs);
    expect(decodeInputs(b), items);
    expect(decodeInputs(encodeInputs(const [])), isEmpty);
  });

  test('ping, pong', () {
    final b = encodePing(DgKind.pong, 42, 98765.5);
    expect(datagramKind(b), DgKind.pong);
    expect(decodePing(b), (42, 98765.5));
  });

  test('lời nhắn tin cậy: JSON đi về nguyên vẹn', () {
    final card = PlayerCard.of(Progress()..setHeroName('Bạch Vân'));
    final msgs = <NetMsg>[
      HelloMsg(card: card, udpPort: 50123, net: kNetVersion, catalog: kCatalog),
      HelloMsg(card: card, udpPort: 50123, net: kNetVersion, catalog: kCatalog, id: '4242'),
      const ChallengeMsg(bestOf: 3, region: 'bamboo'),
      const ChallengeMsg(bestOf: 1, region: 'mirror_lake', night: true, rain: true),
      const ReplyMsg(accept: false, reason: 'busy'),
      const ReplyMsg(accept: true),
      const StartMsg(seed: 777),
      const FxBatchMsg([FxEvent(FxKind.shake, 10, [7]), FxEvent(FxKind.moveBanner, 11, [1], 'lotus_bloom')]),
      const OverMsg(hostWon: true, hostScore: 2, guestScore: 1),
      const OverMsg(hostWon: false, hostScore: 1, guestScore: 0, surrendered: true),
      const SurrenderMsg(),
      const ByeMsg(),
    ];
    for (final m in msgs) {
      expect(roundTrip(m).toJson(), m.toJson(), reason: m.runtimeType.toString());
    }
    expect(() => NetMsg.fromJson({'t': 'nope'}), throwsFormatException);
  });

  test('hiện diện: JSON đi về; khác phiên bản hay khác danh mục thì không tương thích', () {
    final p = Presence(id: 'a1', name: 'Hắc Long', crest: kPlayerCrests.first, sword: 'war_katana', blade: 'Kagerou',
        port: 4000, catalog: kCatalog);
    final q = Presence.fromJson(jsonDecode(jsonEncode(p.toJson())) as Map<String, Object?>);
    expect(q.toJson(), p.toJson());
    expect(q.compatible, isTrue);
    expect(Presence.fromJson({...p.toJson(), 'net': kNetVersion + 1}).compatible, isFalse);
    expect(Presence.fromJson({...p.toJson(), 'cat': kCatalog ^ 1}).compatible, isFalse);
    expect(p.copyWith(busy: true).busy, isTrue);
  });

  test('dấu danh mục: cùng danh sách cùng dấu, thêm một id là khác dấu', () {
    expect(catalogStampOf(['a', 'b']), catalogStampOf(['a', 'b']));
    expect(catalogStampOf(['a', 'b']), isNot(catalogStampOf(['a', 'b', 'c'])));
    expect(catalogStampOf(['ab']), isNot(catalogStampOf(['a', 'b'])));
  });

  test('thẻ trang bị: dựng từ tiến trình, chỉ số như trận thường, JSON đi về', () {
    final p = Progress()
      ..setHeroName('Thanh Phong')
      ..grant('war_katana')
      ..equipSword('war_katana')
      ..nameBlade('war_katana', 'Tsukikage');
    final c = PlayerCard.of(p);
    expect(c.name, 'Thanh Phong');
    expect(c.sword, 'war_katana');
    expect(c.blade, 'Tsukikage');
    expect(c.equipped['sword'], 'war_katana');
    expect(c.equipped['head'], p.equipped.values.first);
    final s = c.side(head: 1);
    final want = applyAttrs(kPlayerStats, p.attrs());
    expect(s.stats.dmg, want.dmg);
    expect(s.stats.maxHp, want.maxHp);
    expect(c.maxHp, want.maxHp);
    expect(s.gear.sword, 'war_katana');
    expect(s.head, 1);
    final back = PlayerCard.fromJson(jsonDecode(jsonEncode(c.toJson())) as Map<String, Object?>);
    expect(back.toJson(), c.toJson());
    expect(back.attrSet[Attr.strength], c.attrSet[Attr.strength]);
  });

  test('gói hỏng từ dây: bị từ chối (null), không ném lỗi', () {
    expect(NetMsg.tryFromJson({'t': 'nope'}), isNull);
    expect(NetMsg.tryFromJson({'t': 'start'}), isNull);
    expect(NetMsg.tryFromJson({'t': 'start', 'seed': 'x'}), isNull);
    expect(NetMsg.tryFromJson({'t': 'fx', 'events': [{'k': 999, 'g': 1, 'n': []}]}), isNull);
    expect(NetMsg.tryFromJson({'t': 'fx', 'events': [{'k': 'a'}]}), isNull);
    expect(NetMsg.tryFromJson({'t': 'hello', 'card': {}, 'udp': 1, 'net': 1, 'cat': 1}), isNull);
    expect(NetMsg.tryFromJson('rác'), isNull);
    expect(NetMsg.tryFromJson(null), isNull);
    expect(NetMsg.tryFromJson({'t': 'bye'}), isA<ByeMsg>());
    // đầu hàng: gói không cần trường nào; tin hết trận cũ (không có cờ đầu hàng) là không đầu hàng, cờ sai kiểu bị bỏ
    expect(NetMsg.tryFromJson({'t': 'surrender'}), isA<SurrenderMsg>());
    expect((NetMsg.tryFromJson({'t': 'over', 'hostWon': true, 'hs': 1, 'gs': 0})! as OverMsg).surrendered, isFalse);
    expect(NetMsg.tryFromJson({'t': 'over', 'hostWon': true, 'hs': 1, 'gs': 0, 'sur': 'x'}), isNull);
    expect(NetMsg.tryFromJson({'t': 'over', 'sur': true}), isNull);
    final shot = encodeShot(MatchShot(
      seq: 1, sentMs: 1, gt: 1, phase: 0, phaseT: 0, round: 0, scoreL: 0, scoreR: 0, tilt: 0, on: true, stampAt: 0,
      ritual: -1, ritualRun: 0, leftWon: false, faller: -1, l: fighter(-80), r: fighter(90),
    ));
    expect(tryDecodeShot(shot), isNotNull);
    expect(tryDecodeShot(Uint8List.sublistView(shot, 0, 100)), isNull);
    expect(tryDecodeShot(Uint8List(0)), isNull);
    expect(tryDecodeShot(Uint8List.fromList([9, 1, 2])), isNull);
    expect(tryDecodeShot(encodePing(DgKind.ping, 1, 2)), isNull);
    final inp = encodeInputs([(1, const RingTouch(TouchKind.down, 1, 0, 0))]);
    expect(tryDecodeInputs(inp), hasLength(1));
    expect(tryDecodeInputs(Uint8List.sublistView(inp, 0, 5)), isNull);
    final badKind = Uint8List.fromList([DgKind.inputs.index, 1, 0, 0, 0, 0, 77, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
    expect(tryDecodeInputs(badKind), isNull);
    expect(tryDecodePing(encodePing(DgKind.ping, 3, 4.5)), (3, 4.5));
    expect(tryDecodePing(Uint8List.fromList([DgKind.pong.index, 1])), isNull);
    expect(tryDecodePing(shot), isNull);
  });

  test('sửa vòng 1: thẻ và hiện diện từ dây', () {
    final good = PlayerCard.of(Progress()..setHeroName('A')).toJson();
    Map<String, Object?> hello(Map<String, Object?> card) =>
        {'t': 'hello', 'card': card, 'udp': 1, 'net': 1, 'cat': 1};
    expect(NetMsg.tryFromJson(hello(good)), isA<HelloMsg>());
    // id máy: bản cũ không gửi hay sai kiểu thì rỗng, lời chào vẫn nhận
    expect((NetMsg.tryFromJson(hello(good))! as HelloMsg).id, '');
    expect((NetMsg.tryFromJson({...hello(good), 'id': 7})! as HelloMsg).id, '');
    expect((NetMsg.tryFromJson({...hello(good), 'id': '7'})! as HelloMsg).id, '7');
    expect(NetMsg.tryFromJson(hello({...good, 'equipped': {'head': 5}})), isNull);
    expect(NetMsg.tryFromJson(hello({...good, 'attrs': {'strength': 'x'}})), isNull);
    expect(NetMsg.tryFromJson(hello({...good, 'forge': {'x': 'y'}})), isNull);
    final bad = {
      ...good,
      'sword': 'nope',
      'equipped': {'head': 'nope', 'body': 'nope', 'sword': 'nope', 'zzz': 'a'},
      'forge': {'nope': 3},
      'sockets': {'nope': ['x']},
      'attrs': {'strength': 99999, 'poise': -99999, 'bogus': 3},
      'maxHp': 1e12,
    };
    final c = (NetMsg.tryFromJson(hello(bad))! as HelloMsg).card;
    c.look();
    c.attrSet;
    c.toJson();
    expect(c.attrSet[Attr.strength], kAttrMax);
    expect(c.attrSet[Attr.poise], kAttrMin);
    expect(c.maxHp, kCardMaxHp);
    expect(c.forge, isEmpty);
    expect(c.equipped['head'], isNot('nope'));
    expect(c.side(head: 0).gear.sword, isNot('nope'));
    expect(Presence.tryFromJson(null), isNull);
    expect(Presence.tryFromJson('x'), isNull);
    expect(Presence.tryFromJson({'id': 1}), isNull);
    expect(Presence.tryFromJson({}), isNull);
    final p = Presence(id: 'a', name: 'b', crest: 'c', sword: 'd', blade: 'e', catalog: kCatalog);
    expect(Presence.tryFromJson(p.toJson())!.id, 'a');
  });

  test('sửa vòng 1: ảnh chụp ngoài miền bị từ chối', () {
    MatchShot shot({int phase = 0, FighterShot? l}) => MatchShot(
          seq: 1, sentMs: 1, gt: 1, phase: phase, phaseT: 0, round: 0, scoreL: 0, scoreR: 0, tilt: 0, on: true,
          stampAt: 0, ritual: -1, ritualRun: 0, leftWon: false, faller: -1, l: l ?? fighter(-80), r: fighter(90),
        );
    expect(tryDecodeShot(encodeShot(shot())), isNotNull);
    expect(tryDecodeShot(encodeShot(shot(phase: 9))), isNull);
    expect(tryDecodeShot(encodeShot(shot(l: fighter(double.nan)))), isNull);
    expect(tryDecodeShot(encodeShot(shot(l: fighter(double.infinity)))), isNull);
    // combo ngoài miền ComboKind, bộ múa ngoài kMoves, hướng mặt 0: bỏ
    FighterShot bad({int move = -1, int routine = -1}) => FighterShot(
          x: -80, dir: 1, state: 2, t: 0, dur: 0, h: 1, hp: 50, hpGhost: 50, posture: 0, brokenUntil: -1, move: move,
          routine: routine, dead: false, ringOut: false, swordOut: false, walking: false,
          joints: [for (var i = 0; i < 12; i++) Offset(-80, -i * 10.0)],
        );
    expect(tryDecodeShot(encodeShot(shot(l: bad()))), isNotNull);
    expect(tryDecodeShot(encodeShot(shot(l: bad(move: 3, routine: 51)))), isNotNull);
    expect(tryDecodeShot(encodeShot(shot(l: bad(move: 4)))), isNull);
    expect(tryDecodeShot(encodeShot(shot(l: bad(move: 10)))), isNull);
    expect(tryDecodeShot(encodeShot(shot(l: bad(routine: 52)))), isNull);
    expect(tryDecodeShot(encodeShot(shot(l: bad(routine: 99)))), isNull);
    expect(tryDecodeShot(encodeShot(shot(l: bad(routine: -2)))), isNull);
    // hướng mặt 0 (máy gửi luôn ghi ±1; gói hỏng): bỏ
    final d0 = encodeShot(shot(l: bad()));
    d0[46] = 0; // dir i8 của người trái (ngay trước state ở byte 47)
    expect(tryDecodeShot(d0), isNull);
    final b = encodeShot(shot());
    b[47] = 200; // state của người trái (sau 42 byte đầu kể cả độ trễ u16, x f32, dir i8)
    expect(tryDecodeShot(b), isNull);
    final many = encodeInputs([for (var i = 0; i < 255; i++) (i, const RingTouch(TouchKind.up, 1, 0, 0))]);
    expect(many.length, 2 + 255 * 15);
  });
}
