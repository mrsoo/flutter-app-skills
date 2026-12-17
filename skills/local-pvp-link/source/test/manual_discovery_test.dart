import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/net/manual_discovery.dart';
import 'package:one_blade/net/protocol.dart';
import 'package:one_blade/net/transport.dart';

Presence me(String id, String name, {int port = 4000, bool busy = false}) =>
    Presence(id: id, name: name, crest: 'c', sword: 's', blade: 'b', port: port, busy: busy, catalog: kCatalog);

const _every = Duration(milliseconds: 100), _ttl = Duration(milliseconds: 400);

ManualDiscovery disc(String ip, {int? peerPort}) => ManualDiscovery(
    port: 0, peerPort: peerPort, local: () async => InternetAddress(ip), every: _every, ttl: _ttl);

/// Chờ tới khi [d] báo danh sách thoả [ok] (tối đa 3 giây).
Future<List<Peer>> until(ManualDiscovery d, bool Function(List<Peer>) ok) async {
  if (ok(d.current)) return d.current;
  return d.peers.firstWhere(ok).timeout(const Duration(seconds: 3));
}

void main() {
  late ManualDiscovery a, b;

  setUp(() async {
    a = disc('127.0.0.1');
    await a.start(me('a', 'An', port: 5001));
    b = disc('127.0.0.2', peerPort: a.boundPort);
    await b.start(me('b', 'Binh', port: 5002));
  });

  tearDown(() async {
    await a.stop();
    await b.stop();
  });

  test('my code comes from my Wi-Fi address', () {
    expect(a.code.value, '00001');
    expect(b.code.value, '00002');
  });

  test('joining a code makes both sides see each other with the TCP port', () async {
    expect(await b.join('00001'), isTrue);
    final onB = await until(b, (l) => l.isNotEmpty);
    expect(onB.single.presence.name, 'An');
    expect(onB.single.presence.port, 5001);
    expect(onB.single.address, '127.0.0.1');
    final onA = await until(a, (l) => l.isNotEmpty);
    expect(onA.single.presence.name, 'Binh');
    expect(onA.single.presence.port, 5002);
  });

  test('a presence change reaches the other side on the next beat', () async {
    expect(await b.join('00001'), isTrue);
    a.update(me('a', 'An', port: 5001, busy: true));
    final onB = await until(b, (l) => l.isNotEmpty && l.single.presence.busy);
    expect(onB.single.presence.busy, isTrue);
  });

  test('a peer that stops drops off both lists after the ttl', () async {
    expect(await b.join('00001'), isTrue);
    await until(a, (l) => l.isNotEmpty);
    await b.stop();
    expect(await until(a, (l) => l.isEmpty), isEmpty);
  });

  test('a code nobody answers gives false', () async {
    expect(await b.join('99999'), isFalse);
    expect(await b.join('65000', wait: const Duration(milliseconds: 300)), isFalse);
    expect(b.current, isEmpty);
  });

  test('bad codes and my own code give false at once', () async {
    expect(await b.join('12'), isFalse);
    expect(await b.join('00002'), isFalse);
  });

  test('junk datagrams and packets with my own id show nobody', () async {
    final s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    final to = InternetAddress.loopbackIPv4;
    s.send(utf8.encode('not json'), to, a.boundPort);
    s.send(utf8.encode('{"t":"who"}'), to, a.boundPort);
    s.send(utf8.encode(jsonEncode({'t': 'who', 'p': me('a', 'Fake').toJson()})), to, a.boundPort);
    s.send(utf8.encode(jsonEncode({'t': 'here', 'p': {'id': 'x'}})), to, a.boundPort);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(a.current, isEmpty);
    s.close();
  });

  test('a taken port means no code, and start still finishes', () async {
    final c = ManualDiscovery(port: a.boundPort, local: () async => InternetAddress('127.0.0.3'));
    await c.start(me('c', 'Chi'));
    expect(c.code.value, isNull);
    expect(await c.join('00001'), isFalse);
    await c.stop();
  });

  test('no more than maxPeers people are recorded through codes', () async {
    final host = ManualDiscovery(port: 0, local: () async => InternetAddress('127.0.0.1'), maxPeers: 1,
        every: _every, ttl: _ttl);
    await host.start(me('h', 'Host'));
    final x = disc('127.0.0.4', peerPort: host.boundPort);
    await x.start(me('x', 'Xa'));
    expect(await x.join('00001'), isTrue);
    final b2 = disc('127.0.0.5', peerPort: host.boundPort);
    await b2.start(me('b2', 'Ba'));
    expect(await b2.join('00001', wait: const Duration(milliseconds: 400)), isFalse);
    expect((await until(host, (l) => l.isNotEmpty)).single.presence.id, 'x');
    await x.stop();
    await b2.stop();
    await host.stop();
  });
}
