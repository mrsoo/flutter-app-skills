// test/net_route_test.dart
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/net/net_route.dart';

class _Wifi implements WifiProbe {
  _Wifi(this.on);

  /// null: hỏi lỗi (không biết).
  bool? on;
  int asked = 0;

  @override
  Future<bool?> hasWifi() async {
    asked++;
    return on;
  }
}

(String, List<InternetAddress>) nic(String name, String ip) => (name, [InternetAddress(ip)]);

void main() {
  test('iPhone: Wi-Fi là en0 có IPv4 không loopback; dữ liệu di động, IPv6, loopback không tính', () {
    const p = TargetPlatform.iOS;
    expect(wifiUp([nic('en0', '192.168.1.5')], p), isTrue);
    expect(wifiUp([nic('pdp_ip0', '10.0.0.2')], p), isFalse);
    expect(wifiUp([nic('en0', 'fe80::1')], p), isFalse);
    expect(wifiUp([nic('en0', '127.0.0.1')], p), isFalse);
    expect(wifiUp([nic('en2', '192.168.1.5')], p), isFalse);
    expect(wifiUp(const [], p), isFalse);
    expect(wifiUp([nic('en0', '169.254.12.3')], p), isFalse, reason: 'link-local: không có mạng thật');
  });

  test('máy phát điểm truy cập tính là có Wi-Fi (máy phát và máy bắt cùng đường Wi-Fi)', () {
    expect(wifiUp([nic('pdp_ip0', '10.0.0.2'), nic('bridge100', '172.20.10.1')], TargetPlatform.iOS), isTrue);
    for (final n in ['swlan0', 'ap0', 'wlan1', 'softap0']) {
      expect(wifiUp([nic('rmnet_data0', '10.1.2.3'), nic(n, '192.168.43.1')], TargetPlatform.android), isTrue,
          reason: n);
    }
    expect(wifiUp([nic('ap0', '169.254.1.1')], TargetPlatform.android), isFalse);
  });

  test('Android: Wi-Fi là wlan0; mạng di động (rmnet), link-local không tính', () {
    const p = TargetPlatform.android;
    expect(wifiUp([nic('wlan0', '192.168.43.7')], p), isTrue);
    expect(wifiUp([nic('rmnet_data0', '10.1.2.3')], p), isFalse);
    expect(wifiUp([nic('en0', '192.168.1.5')], p), isFalse);
    expect(wifiUp([nic('wlan0', '169.254.7.7')], p), isFalse);
  });

  test('Mac: mọi cổng en* có IPv4 (Wi-Fi hay dây mạng) đều là có mạng cục bộ', () {
    const p = TargetPlatform.macOS;
    expect(wifiUp([nic('en1', '192.168.1.9')], p), isTrue);
    expect(wifiUp([nic('en0', '10.0.0.3')], p), isTrue);
    expect(wifiUp([nic('utun3', '10.8.0.2')], p), isFalse);
    expect(wifiUp([nic('en0', '169.254.3.3')], p), isFalse);
  });

  test('ép đường bằng cờ dựng: ble, wifi; rỗng thì hỏi cổng mạng', () async {
    final w = _Wifi(true);
    expect(await RouteWatch(w, forced: 'ble').check(), NetRoute.ble);
    expect(await RouteWatch(_Wifi(false), forced: 'wifi').check(), NetRoute.wifi);
    expect(await RouteWatch(w, forced: '').check(), NetRoute.wifi);
    w.on = false;
    expect(await RouteWatch(w, forced: '').check(), NetRoute.ble);
    w.on = null;
    expect(await RouteWatch(w, forced: '').check(), NetRoute.wifi, reason: 'không biết: Wi-Fi');
  });

  testWidgets('canh đường: hỏi mỗi 2 giây; Wi-Fi sang Bluetooth phải 3 lần liền không có Wi-Fi, Bluetooth sang Wi-Fi '
      'ngay; chỉ báo khi đổi; dừng thì thôi hỏi', (tester) async {
    final w = _Wifi(true);
    final got = <NetRoute>[];
    final r = RouteWatch(w, forced: '')..start(NetRoute.wifi, got.add);
    await tester.pump(const Duration(seconds: 2));
    expect(w.asked, 1);
    expect(got, isEmpty);
    w.on = false;
    await tester.pump(const Duration(seconds: 4));
    expect(got, isEmpty, reason: 'mới hai lần không có Wi-Fi');
    await tester.pump(const Duration(seconds: 2));
    expect(got, [NetRoute.ble]);
    await tester.pump(const Duration(seconds: 2));
    expect(got, [NetRoute.ble], reason: 'không đổi thì không báo lại');
    w.on = true;
    await tester.pump(const Duration(seconds: 2));
    expect(got, [NetRoute.ble, NetRoute.wifi], reason: 'có Wi-Fi lại: báo ngay');
    r.stop();
    w.on = false;
    final asked = w.asked;
    await tester.pump(const Duration(seconds: 10));
    expect(w.asked, asked);
    expect(got, [NetRoute.ble, NetRoute.wifi]);
  });

  testWidgets('Wi-Fi chập chờn (mất một, hai nhịp) không đổi đường; lần hỏi không biết thì bỏ qua, không đếm',
      (tester) async {
    final w = _Wifi(true);
    final got = <NetRoute>[];
    final r = RouteWatch(w, forced: '')..start(NetRoute.wifi, got.add);
    for (final on in [false, true, false, false, true, false, null, false, null]) {
      w.on = on;
      await tester.pump(const Duration(seconds: 2));
    }
    expect(got, isEmpty);
    w.on = false;
    await tester.pump(const Duration(seconds: 2));
    expect(got, [NetRoute.ble], reason: 'đủ ba lần không có Wi-Fi (lần không biết không cắt chuỗi)');
    w.on = null;
    await tester.pump(const Duration(seconds: 6));
    expect(got, [NetRoute.ble]);
    r.stop();
  });
}
