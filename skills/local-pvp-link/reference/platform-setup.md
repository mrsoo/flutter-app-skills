# Cấu hình nền tảng (chép nguyên, đổi tên app)

File gốc đầy đủ: `source/native/`. Thay `one_blade` / `oneblade` / `One Blade` bằng tên app mới ở **mọi** chỗ.

## pubspec.yaml

```yaml
dependencies:
  bonsoir: ^7.1.6
  bluetooth_low_energy: 6.2.1      # ghim đúng bản: code ráp theo API và các tật của bản này
dependency_overrides:
  # bluetooth_low_energy_linux đòi bluez ^0.8.2 (dbus 0.7), bonsoir_linux đòi dbus 0.8: chặn nhau.
  # bluez 0.9.0 chỉ nâng dbus, API giữ nguyên.
  bluez: 0.9.0
```

**Không** thêm `permission_handler`, `connectivity_plus`, `network_info_plus`. Wi-Fi dò bằng `NetworkInterface.list`. Quyền BLE
trên Android xin qua MethodChannel tự viết (bên dưới).

## iOS `ios/Runner/Info.plist`

```xml
<key>NSLocalNetworkUsageDescription</key>
<string>Find friends on the same Wi-Fi for a friendly match.</string>
<key>NSBonjourServices</key>
<array>
	<string>_myapp._tcp</string>   <!-- PHẢI trùng đúng kiểu dịch vụ trong bonjour_discovery.dart -->
</array>
<key>NSBluetoothAlwaysUsageDescription</key>
<string>Find a friend nearby over Bluetooth when there is no Wi-Fi.</string>
```

- **Không** thêm `UIBackgroundModes` `bluetooth-central` / `bluetooth-peripheral`. App xuống nền thì đóng sảnh.
  Test `ble_platform_config_test` khoá điều này.
- **Không** dùng UDP broadcast hay multicast tự viết. iOS 14 trở lên đòi entitlement
  `com.apple.developer.networking.multicast`, phải xin Apple duyệt. Bonjour không cần entitlement này.

### `AppDelegate.swift`: channel `<app>/net`, chỉ có `openSettings`

Xem `source/native/ios/AppDelegate.swift`. Lệnh `openSettings` mở `UIApplication.openSettingsURLString`. Bỏ kênh
`one_blade/perf` trong file này (của riêng One Blade).

- **Mẫu mới** (`FlutterImplicitEngineDelegate`, có `SceneDelegate.swift`): đăng ký channel trong
  `didInitializeImplicitFlutterEngine` qua `registrar(forPlugin: "NetPlatform")`, như One Blade.
- **Mẫu cũ** (không có SceneDelegate): đăng ký trong `application(_:didFinishLaunchingWithOptions:)`, qua
  `(window?.rootViewController as! FlutterViewController).binaryMessenger` hoặc `registrar(forPlugin:)`, trước
  `GeneratedPluginRegistrant.register`.

## macOS

- `macos/Runner/Info.plist`: cùng 3 khoá như iOS.
- `DebugProfile.entitlements` **và** `Release.entitlements`: `com.apple.security.app-sandbox`,
  `com.apple.security.network.client`, `com.apple.security.network.server`, `com.apple.security.device.bluetooth`
  (DebugProfile có thêm `cs.allow-jit`).
- `MainFlutterWindow.swift`: **tắt App Nap** suốt đời app. App Nap bóp timer, làm hàng chờ BLE dồn và tăng độ trễ.

```swift
private static let noNap = ProcessInfo.processInfo.beginActivity(
  options: [.userInitiated, .latencyCritical], reason: "Friendly match: steady timers for the match link")
```

  Cùng file có lệnh `openSettings`, mở `x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth`.
- Thử trên Mac: mở app bằng `open build/macos/.../X.app`. Chạy thẳng binary trong bundle thì TCC làm app crash.

## Android `AndroidManifest.xml`

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android" xmlns:tools="http://schemas.android.com/tools">
<uses-permission android:name="android.permission.INTERNET"/>
<uses-permission android:name="android.permission.ACCESS_NETWORK_STATE"/>
<uses-permission android:name="android.permission.ACCESS_WIFI_STATE"/>
<uses-permission android:name="android.permission.CHANGE_WIFI_MULTICAST_STATE"/>
<uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30" tools:node="replace"/>
<uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30" tools:node="replace"/>
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" tools:node="replace"/>
<uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" android:maxSdkVersion="30" tools:node="replace"/>
<uses-permission android:name="android.permission.BLUETOOTH_SCAN" android:usesPermissionFlags="neverForLocation"
    tools:targetApi="s" tools:node="replace"/>
<uses-permission android:name="android.permission.BLUETOOTH_ADVERTISE"/>
<uses-permission android:name="android.permission.BLUETOOTH_CONNECT"/>
<uses-feature android:name="android.hardware.bluetooth_le" android:required="false"/>
```

- `android/app/build.gradle.kts`: `minSdk = maxOf(flutter.minSdkVersion, 24)`. Test cấu hình kiểm dòng này.
- Phải có `tools:node="replace"`. Thiếu nó thì manifest của plugin gộp vào, xoá mất giới hạn `maxSdkVersion`.
- Phải có COARSE. Trên API 30 trở xuống, plugin BLE kiểm cả COARSE lẫn FINE.
- Không có `NEARBY_WIFI_DEVICES`.

### `MainActivity.kt`: channel `<app>/net`

Xem `source/native/android/MainActivity.kt`. Gồm các lệnh:

- `multicastLock(bool)`: `WifiManager.createMulticastLock("<app>_lobby").apply { setReferenceCounted(false) }`. Dart giữ
  khoá từ `LanTransport.start` tới `stop`. Không có khoá thì Android lọc mất gói mDNS, không thấy ai.
- `sdkInt`.
- `blePermissions`: API ≥31 xin SCAN + ADVERTISE + CONNECT; dưới 31 xin COARSE + FINE. Lần xin cũ còn treo thì trả
  `false` cho nó trước khi xin lại. `onDestroy` trả `false`. Request code 4711.
- `locationOn`: API ≥28 dùng `isLocationEnabled`; dưới 28 xét provider GPS/NETWORK. Android ≤11 phải bật Location mới
  quét BLE được.
- `openSettings`: `ACTION_APPLICATION_DETAILS_SETTINGS`.

Phía Dart (`NetPlatform` trong `lan_transport.dart`): không làm gì trên nền khác Android. `blePermissions` chờ tối đa 2 phút.
Lỗi thiếu channel chỉ ghi log, không ném.

## Test khoá cấu hình

Port `source/test/ble_platform_config_test.dart`. Test này đọc Info.plist (iOS + macOS), entitlements, `MainFlutterWindow.swift`
(App Nap), AndroidManifest và `MainActivity.kt`. Ai lỡ xoá một khoá thì test đỏ.
