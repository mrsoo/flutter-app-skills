// lib/net/ble_advert.dart
import 'dart:typed_data';

import 'protocol.dart' show catalogStampOf;

/// Miền mã máy: 36^6 (6 ký tự base36).
const kTagSpace = 2176782336;

/// Miền số phiên bản hiện diện: 36^2 (2 ký tự base36), đếm vòng.
const kVerSpace = 1296;

/// Mã hãng của dữ liệu hãng trong gói phát sóng Android (0xFFFF: mã dành cho thử nghiệm, không thuộc hãng nào).
const kManufacturerId = 0xFFFF;

/// Mã máy ngắn trong gói phát sóng theo id máy ở sảnh (spec Bluetooth, mục 3): nhận người theo mã này, không theo địa
/// chỉ Bluetooth (Android đổi địa chỉ ngẫu nhiên).
int bleTag(String id) => catalogStampOf([id]) % kTagSpace;

final _name = RegExp(r'^[0-9a-z]{8}$');

/// Gói phát sóng của One Blade ngoài UUID dịch vụ: mã máy, số phiên bản hiện diện (đổi khi bận, đổi đồ). Apple phát
/// thành tên 8 ký tự (≤ 8 byte, spec mục 3); Android phát thành 6 byte dữ liệu hãng (tên phát sóng Android là tên
/// Bluetooth của điện thoại).
class BleAdvert {
  const BleAdvert(this.tag, this.ver);

  final int tag, ver;

  String toName() => tag.toRadixString(36).padLeft(6, '0') + ver.toRadixString(36).padLeft(2, '0');

  Uint8List toManufacturer() => (ByteData(6)
        ..setUint32(0, tag, Endian.little)
        ..setUint16(4, ver, Endian.little))
      .buffer
      .asUint8List();

  /// Giải gói phát sóng nhận từ sóng (ai cũng phát được): tên đúng khuôn trước, không thì dữ liệu hãng; sai khuôn, số
  /// ngoài miền thì null.
  static BleAdvert? tryParse({String? name, Uint8List? manufacturer}) {
    if (name != null && _name.hasMatch(name)) {
      return BleAdvert(int.parse(name.substring(0, 6), radix: 36), int.parse(name.substring(6), radix: 36));
    }
    if (manufacturer != null && manufacturer.length == 6) {
      final d = ByteData.sublistView(manufacturer);
      final tag = d.getUint32(0, Endian.little), ver = d.getUint16(4, Endian.little);
      if (tag < kTagSpace && ver < kVerSpace) return BleAdvert(tag, ver);
    }
    return null;
  }

  @override
  bool operator ==(Object other) => other is BleAdvert && other.tag == tag && other.ver == ver;

  @override
  int get hashCode => Object.hash(tag, ver);

  @override
  String toString() => 'BleAdvert(${toName()})';
}
