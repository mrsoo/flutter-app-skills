// lib/net/room_code.dart
import 'dart:io';
import 'dart:typed_data';

/// Mã phòng (spec Wi-Fi bị chặn dò tìm, mục B): 5 chữ số là 16 bit thấp của IPv4 Wi-Fi máy mình. Máy nhập mã ghép 16
/// bit cao của chính nó, nên chỉ đúng khi hai máy cùng dải /16 (192.168.x.x, phần lớn mạng văn phòng).
String? roomCodeOf(InternetAddress ip) {
  if (ip.type != InternetAddressType.IPv4) return null;
  final b = ip.rawAddress;
  return (b[2] << 8 | b[3]).toString().padLeft(5, '0');
}

/// Địa chỉ của mã [code] trong dải /16 của [mine]; mã không đúng 5 chữ số, quá 65535, hay [mine] không phải IPv4 thì
/// null.
InternetAddress? hostOfCode(String code, InternetAddress mine) {
  if (mine.type != InternetAddressType.IPv4 || !RegExp(r'^\d{5}$').hasMatch(code)) return null;
  final n = int.parse(code);
  if (n > 0xffff) return null;
  final b = mine.rawAddress;
  return InternetAddress.fromRawAddress(Uint8List.fromList([b[0], b[1], n >> 8, n & 0xff]));
}
