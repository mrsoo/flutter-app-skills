import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/net/bonjour_discovery.dart';
import 'package:one_blade/net/protocol.dart';

/// Phần thuần của Bonjour (đọc bản ghi TXT, chọn địa chỉ); phần gọi nền tảng không test được ở đây.
void main() {
  final me =
      Presence(id: 'x1', name: 'Kai', crest: 'c', sword: 's', blade: 'b', port: 4000, busy: true, catalog: kCatalog);

  test('bản ghi TXT khứ hồi đúng gói hiện diện', () {
    final txt = {for (final e in me.toJson().entries) e.key: '${e.value}'};
    final p = BonjourDiscovery.parseTxt(txt)!;
    expect((p.id, p.name, p.port, p.busy, p.net, p.catalog), ('x1', 'Kai', 4000, true, kNetVersion, kCatalog));
  });

  test('bản ghi TXT thiếu hay sai kiểu thì null, không ném lỗi', () {
    expect(BonjourDiscovery.parseTxt(const {}), isNull);
    expect(BonjourDiscovery.parseTxt({'id': 'a', 'port': 'abc'}), isNull);
  });

  test('tên dịch vụ bị nền tảng đổi khi quảng bá lại ("id (2)") vẫn nhận; id không khớp tên thì bỏ', () {
    final txt = {for (final e in me.toJson().entries) e.key: '${e.value}'};
    expect(BonjourDiscovery.presenceOf('x1', txt)?.id, 'x1');
    expect(BonjourDiscovery.presenceOf('x1 (2)', txt)?.id, 'x1');
    expect(BonjourDiscovery.presenceOf('x1 (13)', txt)?.id, 'x1');
    expect(BonjourDiscovery.presenceOf('x12', txt), isNull);
    expect(BonjourDiscovery.presenceOf('y1', txt), isNull);
    expect(BonjourDiscovery.presenceOf('x1 (2)', const {}), isNull);
    expect(BonjourDiscovery.ownsName('x1 (2)', 'x1'), isTrue);
    expect(BonjourDiscovery.ownsName('x1(2)', 'x1'), isFalse);
  });

  test('chọn địa chỉ: ưu tiên IPv4', () {
    expect(BonjourDiscovery.pickAddress(['fe80::1', '192.168.1.5']), '192.168.1.5');
    expect(BonjourDiscovery.pickAddress(['fe80::1']), isNull);
    expect(BonjourDiscovery.pickAddress(['fe80::1', 'fd00::2']), isNull);
    expect(BonjourDiscovery.pickAddress(['169.254.3.4', '10.0.0.7']), '10.0.0.7');
    expect(BonjourDiscovery.pickAddress([]), isNull);
  });
}
