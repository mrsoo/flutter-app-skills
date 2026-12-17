// lib/net/ble_radio.dart
import 'dart:async';
import 'dart:typed_data';

import 'ble_advert.dart';

/// Lý do không chạy được sảnh Bluetooth; sảnh ghi cách bật lại theo lý do và loại máy (spec Bluetooth, mục 5).
enum BleBlock { off, denied, locationDenied, locationOff, unsupported }

/// [BleRadio.ready] báo chặn: [BleTransport.start] ném lỗi này cho sảnh.
class BleBlocked implements Exception {
  const BleBlocked(this.reason);

  final BleBlock reason;

  @override
  String toString() => 'BleBlocked(${reason.name})';
}

/// Trạng thái Bluetooth của máy (gộp từ thư viện).
enum RadioState { unknown, unsupported, unauthorized, off, on }

/// Lý do chặn theo trạng thái Bluetooth [s] và quyền; null là chạy được. Android: [permitted] là đã cấp quyền (12 trở
/// lên "Thiết bị lân cận", 11 trở xuống vị trí), [locationOn] là đã bật định vị (chỉ xét 11 trở xuống: [sdk] ≤ 30).
BleBlock? blockOf(RadioState s, {bool android = false, int sdk = 0, bool permitted = true, bool locationOn = true}) {
  final old = android && sdk <= 30;
  if (!permitted) return old ? BleBlock.locationDenied : BleBlock.denied;
  switch (s) {
    case RadioState.unsupported:
      return BleBlock.unsupported;
    case RadioState.unauthorized:
      return old ? BleBlock.locationDenied : BleBlock.denied;
    case RadioState.off || RadioState.unknown:
      return BleBlock.off;
    case RadioState.on:
      break;
  }
  return old && !locationOn ? BleBlock.locationOff : null;
}

/// Một lần thấy gói phát sóng của One Blade: khoá của nền tảng để nối (thư viện tự giữ), gói đã giải.
class BleSighting {
  const BleSighting(this.handle, this.advert);

  final Object handle;
  final BleAdvert advert;
}

/// Một ống GATT hai chiều đã mở (spec Bluetooth, mục 4): central ghi không chờ phản hồi vào `toPeripheral`, peripheral
/// báo qua `toCentral`.
abstract class BlePipe {
  /// Byte tối đa một lần ghi hay báo (MTU trừ 3 byte ATT). Cố định từ lúc [BleRadio.open] trả ống hay
  /// [BleRadio.accepted] báo ống: MTU phải thương lượng xong trước đó; `BleLink` chỉ đọc một lần lúc dựng.
  int get maxFrame;

  /// Khung nhận từ đầu kia.
  Stream<Uint8List> get frames;

  /// Gửi một khung; trả tương lai khi radio phải chờ (người gọi giới hạn số lần ghi chưa xong), không thì xong ngay.
  /// Ghi chồng khi lần trước chưa xong (khung chào đóng của `BleLink`) thì ống xếp hàng, giữ thứ tự. Ống đóng thì mọi
  /// lần ghi đang chờ xong ngay (báo lỗi), không treo.
  FutureOr<void> write(Uint8List frame);

  /// Xong khi ống đóng (đầu kia đi, mất sóng, hay tự đóng).
  Future<void> get closed;
  Future<void> close();
}

/// Radio BLE của một máy: vừa peripheral (phát sóng, máy chủ GATT có đặc tính hiện diện), vừa central (dò, đọc hiện
/// diện, nối trận). Bản thật: `LeRadio`; test: `FakeBleRadio`.
abstract class BleRadio {
  /// Bluetooth bật và đủ quyền chưa (hỏi quyền nếu chưa hỏi); null là chạy được.
  Future<BleBlock?> ready();

  /// Bluetooth đổi trạng thái sau lần [ready] đầu (tắt, bật lại, thu hồi quyền): lý do chặn mới, null là chạy được
  /// lại; chỉ báo khi đổi. Bluetooth tắt thì máy chủ GATT, phát sóng, dò đều mất: bật lại phải mở lại từ đầu.
  Stream<BleBlock?> get blocks;

  Stream<BleSighting> get sightings;
  Future<void> startScan();
  Future<void> stopScan();
  Future<void> advertise(BleAdvert a);
  Future<void> stopAdvertise();

  /// Mở máy chủ GATT; đặc tính hiện diện đọc ra [presence] lúc đọc.
  Future<void> serve(Uint8List Function() presence);
  Future<void> unserve();

  /// Nối nhanh, đọc đặc tính hiện diện, ngắt (spec Bluetooth, mục 3). Người gọi bỏ chờ sớm thì radio vẫn tự ngắt
  /// kết nối của lượt đọc đó.
  Future<Uint8List> readPresence(Object handle);

  /// Nối làm central, đăng ký báo, trả ống trận.
  Future<BlePipe> open(Object handle);

  /// Ống trận của central nối vào máy này (central đã đăng ký báo).
  Stream<BlePipe> get accepted;

  /// Dò liên tục không báo lại máy đã thấy (Apple): người dò phải dò lại định kỳ để nghe tiếp gói phát sóng.
  bool get rescans;
}
