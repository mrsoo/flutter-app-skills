// lib/net/net_route.dart
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Đường truyền của sảnh (spec Bluetooth, mục 2): có Wi-Fi thì Wi-Fi, không thì Bluetooth.
enum NetRoute { wifi, ble }

/// Đường ép khi dựng (`--dart-define=OB_ROUTE=ble` hay `wifi`; rỗng: theo Wi-Fi). Để thử Bluetooth trên Mac phát
/// triển (Mac phải giữ mạng) và trên iPhone mà không tắt Wi-Fi.
const kForcedRoute = String.fromEnvironment('OB_ROUTE');

/// Có Wi-Fi không: cổng mạng Wi-Fi có địa chỉ IPv4 không phải loopback, không phải link-local (169.254.x.x: không có
/// mạng thật). iPhone `en0`, Android `wlan0` (spec mục 2); Mac: mọi cổng `en*` (Mac để bàn dùng dây mạng, cũng là mạng
/// cục bộ). Máy đang phát điểm truy cập cũng tính là có Wi-Fi (máy phát và máy bắt cùng đi đường Wi-Fi, thấy nhau):
/// iPhone `bridge*` (`bridge100`), Android `swlan0`, `ap0`, `wlan1`, `softap*`.
bool wifiUp(Iterable<(String, Iterable<InternetAddress>)> ifs, TargetPlatform platform) =>
    wifiAddressOf(ifs, platform) != null;

/// IPv4 thật đầu tiên của cổng Wi-Fi (cùng luật [wifiUp]); không có thì null. Mã phòng lấy từ địa chỉ này.
InternetAddress? wifiAddressOf(Iterable<(String, Iterable<InternetAddress>)> ifs, TargetPlatform platform) {
  bool wifiName(String n) => switch (platform) {
    TargetPlatform.android =>
      n == 'wlan0' || n == 'wlan1' || n == 'swlan0' || n == 'ap0' || n.startsWith('softap'),
    TargetPlatform.iOS => n == 'en0' || n.startsWith('bridge'),
    _ => n.startsWith('en'),
  };
  bool real(InternetAddress a) =>
      a.type == InternetAddressType.IPv4 && !a.isLoopback && !(a.rawAddress[0] == 169 && a.rawAddress[1] == 254);
  for (final i in ifs) {
    if (!wifiName(i.$1)) continue;
    for (final a in i.$2) {
      if (real(a)) return a;
    }
  }
  return null;
}

/// Địa chỉ Wi-Fi của máy này ([wifiAddressOf] trên cổng mạng thật); hỏi lỗi thì null.
Future<InternetAddress?> wifiAddress() async {
  try {
    final list = await NetworkInterface.list(type: InternetAddressType.IPv4);
    return wifiAddressOf([for (final i in list) (i.name, i.addresses)], defaultTargetPlatform);
  } catch (e) {
    debugPrint('wifiAddress: $e');
    return null;
  }
}

/// Hỏi máy có Wi-Fi không; null: không biết (hỏi lỗi).
abstract class WifiProbe {
  Future<bool?> hasWifi();
}

/// Hỏi cổng mạng thật (`NetworkInterface.list`, không thêm thư viện). Hỏi lỗi thì trả null (không biết: giữ đường cũ).
class InterfaceWifiProbe implements WifiProbe {
  @override
  Future<bool?> hasWifi() async {
    try {
      final list = await NetworkInterface.list(type: InternetAddressType.IPv4);
      return wifiUp([for (final i in list) (i.name, i.addresses)], defaultTargetPlatform);
    } catch (e) {
      debugPrint('InterfaceWifiProbe: $e');
      return null;
    }
  }
}

/// Canh đường của sảnh: [check] chọn đường (cờ dựng [forced] trước, không thì hỏi [probe]; không biết thì Wi-Fi);
/// [start] hỏi mỗi [every], đường đổi thì báo. Wi-Fi sang Bluetooth phải [bleAfter] lần hỏi liền không có Wi-Fi (Wi-Fi
/// chập chờn một nhịp không làm rớt sảnh, lời thách đang chờ); Bluetooth sang Wi-Fi thì báo ngay. Lần hỏi không biết
/// thì bỏ qua.
class RouteWatch {
  RouteWatch(this.probe, {this.every = const Duration(seconds: 2), this.forced = kForcedRoute, this.bleAfter = 3});

  final WifiProbe probe;
  final Duration every;
  final String forced;
  final int bleAfter;
  Timer? _timer;
  int _gen = 0;

  /// Đường theo một lần hỏi; null: không biết.
  Future<NetRoute?> _read() async => switch (forced) {
    'ble' => NetRoute.ble,
    'wifi' => NetRoute.wifi,
    _ => switch (await probe.hasWifi()) {
      true => NetRoute.wifi,
      false => NetRoute.ble,
      null => null,
    },
  };

  /// Đường lúc mở sảnh (một lần hỏi; không biết thì Wi-Fi).
  Future<NetRoute> check() async => await _read() ?? NetRoute.wifi;

  void start(NetRoute current, void Function(NetRoute r) onChange) {
    stop();
    final gen = _gen;
    var last = current;
    var asking = false;
    var misses = 0;
    _timer = Timer.periodic(every, (_) async {
      if (asking) return;
      asking = true;
      final r = await _read();
      asking = false;
      // đã dừng hay đã canh lại từ đầu trong lúc hỏi: bỏ kết quả cũ; không biết: bỏ qua
      if (gen != _gen || r == null) return;
      if (r == NetRoute.wifi) misses = 0;
      if (r == last) return;
      if (r == NetRoute.ble && ++misses < bleAfter) return;
      misses = 0;
      last = r;
      onChange(r);
    });
  }

  void stop() {
    _gen++;
    _timer?.cancel();
    _timer = null;
  }
}

/// Mở Cài đặt của app (quyền Bluetooth bị từ chối, spec Bluetooth mục 5): iPhone trang của One Blade trong Cài đặt,
/// Android trang thông tin ứng dụng (mục Quyền), Mac mục Bluetooth trong Quyền riêng tư & Bảo mật. Kênh lỗi thì thôi.
Future<void> openAppSettings() async {
  try {
    await const MethodChannel('one_blade/net').invokeMethod<void>('openSettings');
  } catch (e) {
    debugPrint('openAppSettings: $e');
  }
}
