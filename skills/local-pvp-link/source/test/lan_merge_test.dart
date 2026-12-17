import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/net/lan_transport.dart';
import 'package:one_blade/net/protocol.dart';
import 'package:one_blade/net/transport.dart';

Peer peer(String id, String name, String addr) =>
    Peer(Presence(id: id, name: name, crest: 'c', sword: 's', blade: 'b', port: 4000, catalog: kCatalog), addr, 0);

void main() {
  test('one row per player: Bonjour wins over the room code copy', () {
    final out = mergePeers([peer('a', 'An', '10.0.0.2')], [peer('a', 'An', '10.0.0.9'), peer('b', 'Binh', '10.0.0.3')]);
    expect([for (final p in out) p.presence.id], ['a', 'b']);
    expect(out.first.address, '10.0.0.2');
  });

  test('either source alone passes through, sorted by name', () {
    expect(mergePeers(const [], [peer('z', 'Zed', '1'), peer('y', 'Al', '2')]).map((p) => p.presence.name), ['Al', 'Zed']);
    expect(mergePeers([peer('a', 'An', '1')], const []).single.presence.id, 'a');
  });
}
