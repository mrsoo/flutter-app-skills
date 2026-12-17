// test/ble_platform_config_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Khoá cấu hình quyền Bluetooth (spec Bluetooth mục 5). Android chưa thử trên máy thật: test này là lớp giữ.
void main() {
  test('iOS, macOS: lời xin quyền Bluetooth EN/VI; iOS không bật chế độ nền Bluetooth; Mac có entitlement', () {
    for (final f in ['ios/Runner/Info.plist', 'macos/Runner/Info.plist']) {
      final s = File(f).readAsStringSync();
      expect(s, contains('<key>NSBluetoothAlwaysUsageDescription</key>'), reason: f);
      expect(s, contains('Bluetooth để đấu giao hữu'), reason: f);
      expect('<key>NSBluetoothAlwaysUsageDescription</key>'.allMatches(s), hasLength(1), reason: '$f: không lặp khoá');
      expect(s, isNot(contains('bluetooth-central')), reason: 'không chơi khi app ở nền');
      expect(s, isNot(contains('bluetooth-peripheral')), reason: 'không chơi khi app ở nền');
    }
    for (final f in ['macos/Runner/DebugProfile.entitlements', 'macos/Runner/Release.entitlements']) {
      expect(File(f).readAsStringSync(), contains('com.apple.security.device.bluetooth'), reason: f);
    }
  });

  test('macOS: nửa Wi-Fi có quyền mạng (sandbox), xin mạng cục bộ EN/VI, dịch vụ Bonjour; App Nap tắt trong code', () {
    for (final f in ['macos/Runner/DebugProfile.entitlements', 'macos/Runner/Release.entitlements']) {
      final s = File(f).readAsStringSync();
      for (final k in [
        'com.apple.security.app-sandbox', 'com.apple.security.device.bluetooth', 'com.apple.security.network.client',
        'com.apple.security.network.server',
      ]) {
        expect(s, contains('<key>$k</key>\n\t<true/>'), reason: '$f: $k');
      }
    }
    for (final f in ['ios/Runner/Info.plist', 'macos/Runner/Info.plist']) {
      final s = File(f).readAsStringSync();
      expect(s, contains('<key>NSLocalNetworkUsageDescription</key>'), reason: f);
      expect(s, contains('Tìm bạn cùng Wi-Fi để đấu giao hữu'), reason: f);
      expect(RegExp(r'<key>NSBonjourServices</key>\s*<array>\s*<string>_oneblade._tcp</string>').hasMatch(s), isTrue,
          reason: f);
    }
    final w = File('macos/Runner/MainFlutterWindow.swift').readAsStringSync();
    expect(w, contains('beginActivity'));
    expect(w, contains('.latencyCritical'));
  });

  test('Android: 11 trở xuống Bluetooth cũ và vị trí (giới hạn API 30); 12 trở lên Thiết bị lân cận', () {
    final m = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    String? perm(String name) =>
        RegExp('<uses-permission[^>]*android:name="android.permission.$name"[^>]*/>').firstMatch(m)?.group(0);
    // vị trí thô: thư viện coi Bluetooth "chưa cấp quyền" trên 11 trở xuống khi thiếu vị trí thô hay vị trí chính
    // xác
    for (final p in ['BLUETOOTH', 'BLUETOOTH_ADMIN', 'ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION']) {
      expect(perm(p), contains('android:maxSdkVersion="30"'), reason: p);
    }
    expect(perm('BLUETOOTH_SCAN'), contains('android:usesPermissionFlags="neverForLocation"'));
    expect(perm('BLUETOOTH_ADVERTISE'), isNotNull);
    expect(perm('BLUETOOTH_CONNECT'), isNotNull);
    expect(m, contains('android:name="android.hardware.bluetooth_le" android:required="false"'));
    final g = File('android/app/build.gradle.kts').readAsStringSync();
    expect(g, contains('minSdk = maxOf(flutter.minSdkVersion, 24)'));
  });

  test('Android: kênh one_blade/net xin quyền BLE theo mức API, đọc mức API, đọc định vị', () {
    final k = File('android/app/src/main/kotlin/com/example/one_blade/MainActivity.kt').readAsStringSync();
    for (final s in [
      '"sdkInt"', '"blePermissions"', '"locationOn"', 'Build.VERSION.SDK_INT >= 31', 'BLUETOOTH_SCAN',
      'BLUETOOTH_ADVERTISE', 'BLUETOOTH_CONNECT', 'ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION',
      'onRequestPermissionsResult',
    ]) {
      expect(k, contains(s), reason: s);
    }
  });
}
