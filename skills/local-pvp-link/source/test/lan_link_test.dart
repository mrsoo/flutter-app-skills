import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/app/progress.dart';
import 'package:one_blade/game/versus.dart';
import 'package:one_blade/net/lan_transport.dart';
import 'package:one_blade/net/protocol.dart';
import 'package:one_blade/net/transport.dart';

/// Kết nối Wi-Fi thật nhưng trên 127.0.0.1: khung TCP ghép đúng khi bị cắt vụn, lời nhắn và gói UDP qua lại được.

/// Dựng hai đầu LanLink nối nhau qua TCP thật trên 127.0.0.1, kèm socket thô của đầu gửi để bơm byte hỏng.
Future<(LanLink, LanLink, Socket)> _pair() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final accepted = server.first.then(LanLink.wrap);
  final raw = await Socket.connect(InternetAddress.loopbackIPv4, server.port);
  final a = await LanLink.wrap(raw);
  final b = await accepted;
  await server.close();
  return (a, b, raw);
}

Uint8List _rawFrame(List<int> body) {
  final out = Uint8List(4 + body.length);
  ByteData.sublistView(out).setUint32(0, body.length);
  out.setRange(4, out.length, body);
  return out;
}

class _NoDiscovery implements PeerDiscovery {
  Presence? started;
  bool stopped = false;

  @override
  Stream<List<Peer>> get peers => const Stream.empty();

  @override
  Future<void> start(Presence me) async => started = me;

  @override
  void update(Presence me) => started = me;

  @override
  Future<void> stop() async => stopped = true;
}

void main() {
  test('khung TCP: cắt vụn từng byte, dồn hai khung một mảnh, vẫn ra đúng', () {
    final a = frameOf({'t': 'bye'}), b = frameOf({'t': 'start', 'seed': 5});
    final r = FrameReader();
    final out = <Map<String, Object?>>[];
    for (final byte in a) {
      out.addAll(r.add([byte]));
    }
    out.addAll(r.add([...b, ...a]));
    expect(out.map((j) => j['t']), ['bye', 'start', 'bye']);
    expect(out[1]['seed'], 5);
    expect(jsonEncode(out[0]), '{"t":"bye"}');
  });

  test('khung hỏng ruột (không phải JSON, không phải map) bị bỏ, khung sau vẫn ra; khung quá khổ ném lỗi', () {
    final r = FrameReader();
    final out = r.add([
      ..._rawFrame(utf8.encode('{not json')),
      ..._rawFrame([0xff, 0xfe]),
      ..._rawFrame(utf8.encode('[1,2]')),
      ...frameOf({'t': 'bye'}),
    ]);
    expect(out.map((j) => j['t']), ['bye']);
    expect(() => r.add([0x7f, 0xff, 0xff, 0xff]), throwsFormatException);
  });

  test('hai LanLink qua TCP và UDP trên 127.0.0.1', () async {
    final (a, b, _) = await _pair();
    final card = PlayerCard.of(Progress());
    final gotB = <NetMsg>[], dgB = <Uint8List>[];
    b
      ..onMessage = gotB.add
      ..onDatagram = dgB.add;
    a.onMessage = (_) {};
    a.send(HelloMsg(card: card, udpPort: a.udpPort, net: kNetVersion, catalog: kCatalog));
    b.send(HelloMsg(card: card, udpPort: b.udpPort, net: kNetVersion, catalog: kCatalog));
    await Future<void>.delayed(const Duration(milliseconds: 150));
    a.send(const ChallengeMsg(bestOf: 3, region: 'bamboo'));
    a.sendFast(encodePing(DgKind.ping, 7, 123));
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(gotB.whereType<HelloMsg>(), hasLength(1));
    expect(gotB.whereType<ChallengeMsg>().single.region, 'bamboo');
    expect(tryDecodePing(dgB.single), (7, 123.0));
    await a.close();
    await b.done.timeout(const Duration(seconds: 2));
    expect(b.closed, isTrue);
  });

  test('kênh TCP tắt gom gói Nagle (TCP_NODELAY) ở cả hai đầu', () async {
    final (a, b, _) = await _pair();
    // IPPROTO_TCP / TCP_NODELAY = 1 trên macOS, Linux, iOS, Android
    bool noDelay(LanLink l) =>
        ByteData.sublistView(l.debugSocket.getRawOption(RawSocketOption(RawSocketOption.levelTcp, 1, Uint8List(4))))
            .getInt32(0, Endian.host) !=
        0;
    expect((noDelay(a), noDelay(b)), (true, true));
    await a.close();
    await b.close();
  });

  test('lời nhắn sai khuôn và loại lạ bị bỏ, liên kết vẫn sống và nhận lời nhắn kế', () async {
    final (a, b, raw) = await _pair();
    final got = <NetMsg>[];
    b.onMessage = got.add;
    raw.add(_rawFrame(utf8.encode('{"t":"nope"}')));
    raw.add(_rawFrame(utf8.encode('{"t":"challenge","bestOf":"x"}')));
    raw.add(_rawFrame(utf8.encode('garbage')));
    a.send(const ChallengeMsg(bestOf: 1, region: 'r'));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(b.closed, isFalse);
    expect(got.single, isA<ChallengeMsg>());
    await a.close();
    await b.close();
  });

  test('lời nhắn không mã hoá được (số không hữu hạn): bỏ lời nhắn đó, liên kết vẫn sống', () async {
    final (a, b, _) = await _pair();
    final got = <NetMsg>[];
    b.onMessage = got.add;
    a.send(const FxBatchMsg([FxEvent(FxKind.shake, 1, [double.nan])]));
    a.send(const ChallengeMsg(bestOf: 1, region: 'r'));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect((a.closed, b.closed), (false, false));
    expect(got.single, isA<ChallengeMsg>());
    await a.close();
    await b.close();
  });

  test('khung quá khổ thì đóng liên kết, không ném lỗi ra ngoài', () async {
    final (a, b, raw) = await _pair();
    b.onMessage = (_) {};
    raw.add([0x7f, 0xff, 0xff, 0xff, 1, 2, 3]);
    await b.done.timeout(const Duration(seconds: 2));
    expect(b.closed, isTrue);
    await a.close();
  });

  test('gói UDP rác không làm sập liên kết', () async {
    final (a, b, _) = await _pair();
    final card = PlayerCard.of(Progress());
    final dg = <Uint8List>[];
    b.onDatagram = dg.add;
    b.onMessage = (_) {};
    a.onMessage = (_) {};
    a.send(HelloMsg(card: card, udpPort: a.udpPort, net: kNetVersion, catalog: kCatalog));
    b.send(HelloMsg(card: card, udpPort: b.udpPort, net: kNetVersion, catalog: kCatalog));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    a.sendFast(Uint8List.fromList([250, 1, 2]));
    a.sendFast(Uint8List(0));
    a.sendFast(encodePing(DgKind.ping, 1, 2));
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(b.closed, isFalse);
    expect(dg.map(tryDecodePing).whereType<(int, double)>(), hasLength(1));
    await a.close();
    await b.close();
  });

  test('LanTransport: nhận kết nối đến, nối tới, gói hiện diện mang cổng TCP thật, dừng thì gỡ', () async {
    final da = _NoDiscovery(), db = _NoDiscovery();
    final ta = LanTransport(discovery: da), tb = LanTransport(discovery: db);
    final me = Presence(id: 'b', name: 'B', crest: 'c', sword: 's', blade: 'bl', catalog: kCatalog);
    await tb.start(me);
    await ta.start(Presence(id: 'a', name: 'A', crest: 'c', sword: 's', blade: 'bl', catalog: kCatalog));
    expect(db.started!.port, greaterThan(0));
    final inc = tb.incoming.first;
    final link = await ta.connect(Peer(db.started!, '127.0.0.1', 0));
    final got = await inc.timeout(const Duration(seconds: 2));
    final seen = <NetMsg>[];
    got.onMessage = seen.add;
    link.send(const ByeMsg());
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(seen.single, isA<ByeMsg>());
    await link.close();
    await got.close();
    await ta.stop();
    await tb.stop();
    expect(da.stopped && db.stopped, isTrue);
  });

  test('đầu kia đập socket rồi mình gửi: không có lỗi chưa bắt, liên kết báo đã đóng', () async {
    final errors = <Object>[];
    await runZonedGuarded(() async {
      final (a, b, raw) = await _pair();
      a.onMessage = (_) {};
      b.onMessage = (_) {};
      raw.destroy();
      for (var i = 0; i < 20; i++) {
        b.send(const ChallengeMsg(bestOf: 1, region: 'r'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await b.done.timeout(const Duration(seconds: 2));
      expect(b.closed, isTrue);
      await a.close();
    }, (e, _) => errors.add(e));
    expect(errors, isEmpty);
  });

  test('LanTransport.start: dò người lỗi thì nhả cổng và ném lại lỗi', () async {
    final t = LanTransport(discovery: _FailingDiscovery());
    await expectLater(
        t.start(Presence(id: 'a', name: 'A', crest: 'c', sword: 's', blade: 'b', catalog: kCatalog)), throwsStateError);
    // khởi động lại được: máy không kẹt cổng, trạng thái sạch
    await t.stop();
  });
}

class _FailingDiscovery extends _NoDiscovery {
  @override
  Future<void> start(Presence me) async => throw StateError('boom');
}
