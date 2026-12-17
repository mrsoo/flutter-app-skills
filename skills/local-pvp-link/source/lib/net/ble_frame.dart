// lib/net/ble_frame.dart
import 'dart:math' as math;
import 'dart:typed_data';

/// Loại khung trên dây BLE (byte đầu): lời nhắn tin cậy, gói nhanh, báo đã nhận, chào đóng.
enum BleKind { reliable, fast, ack, close }

/// Đầu khung (spec Bluetooth, mục 4): độ dài phần sau nó (2 byte, little-endian), loại (1 byte), số thứ tự (2 byte,
/// little-endian), mảnh thứ mấy (1), tổng số mảnh (1). Báo nhận mang số lớn nhất đã giao đúng thứ tự ở chỗ số thứ tự,
/// mảnh 0 trên 0; dữ liệu báo nhận (nếu có) là 2 byte little-endian số gói nhanh mới nhất đã ghép đủ (để bên gửi đo
/// hàng chờ, `BleChannel.fastBacklog`).
///
/// Độ dài đầu khung (từ 2026-11-01, đổi cùng UUID dịch vụ để bản cũ không thấy bản mới): thư viện Darwin gộp nhiều lần
/// ghi không chờ phản hồi tới cùng lúc thành một giá trị (`didReceiveWrite`), nên một lần nhận có thể là vài khung nối
/// nhau ([splitWire] tách lại).
const kBleHeader = 7;

/// Byte độ dài ở đầu khung.
const kBleLen = 2;

/// Vị trí byte loại, mảnh thứ mấy trong khung đã mã (test đọc khung thô).
const kBleKindAt = kBleLen, kBlePartAt = kBleLen + 3;

/// Số mảnh tối đa của một lời nhắn hay gói nhanh (tổng số mảnh nằm trong 1 byte).
const kBleMaxParts = 255;

/// Một khung: một lần ghi (central) hay một lần báo (peripheral).
class BleFrame {
  const BleFrame(this.kind, this.seq, this.part, this.parts, this.data);

  final BleKind kind;
  final int seq, part, parts;
  final Uint8List data;

  Uint8List encode() {
    final len = kBleHeader - kBleLen + data.length;
    final out = Uint8List(kBleHeader + data.length)
      ..[0] = len & 0xff
      ..[1] = (len >> 8) & 0xff
      ..[2] = kind.index
      ..[3] = seq & 0xff
      ..[4] = (seq >> 8) & 0xff
      ..[5] = part
      ..[6] = parts;
    out.setRange(kBleHeader, out.length, data);
    return out;
  }

  /// Giải một khung nhận từ dây; ngắn, độ dài sai, loại lạ, mảnh sai (tổng 0, mảnh vượt tổng) thì null, không ném lỗi.
  static BleFrame? tryDecode(Uint8List b) {
    if (b.length < kBleHeader || (b[0] | (b[1] << 8)) != b.length - kBleLen || b[2] >= BleKind.values.length) {
      return null;
    }
    final kind = BleKind.values[b[2]], part = b[5], parts = b[6];
    final chunked = kind == BleKind.reliable || kind == BleKind.fast;
    if (chunked && (parts == 0 || part >= parts)) return null;
    return BleFrame(kind, b[3] | (b[4] << 8), part, parts, Uint8List.sublistView(b, kBleHeader));
  }
}

/// Tách một lần nhận thành các khung theo byte độ dài đầu khung. Chỉ tách khi lần nhận là đúng hai khung trở lên nối
/// nhau, phủ kín; còn lại (một khung, khung rác) trả nguyên như một khung (người nhận tự bỏ khung giải không được).
List<Uint8List> splitWire(Uint8List b) {
  final out = <Uint8List>[];
  var at = 0;
  while (at + kBleHeader <= b.length) {
    final end = at + kBleLen + (b[at] | (b[at + 1] << 8));
    if (end - at < kBleHeader || end > b.length) break;
    out.add(Uint8List.sublistView(b, at, end));
    at = end;
  }
  return at == b.length && out.length > 1 ? out : [b];
}

/// Số thứ tự 16 bit vòng: [a] tới sau [b] (cách nhau dưới nửa vòng).
bool seqAfter(int a, int b) {
  final d = (a - b) & 0xffff;
  return d != 0 && d < 0x8000;
}

/// Byte dữ liệu một khung chứa được khi khung tối đa [maxFrame] byte (MTU trừ 3 byte ATT).
int maxPayload(int maxFrame) => maxFrame - kBleHeader;

/// Chia [data] thành các khung tối đa [maxFrame] byte; khung quá nhỏ hay quá [kBleMaxParts] mảnh thì null (người gọi
/// bỏ gói).
List<Uint8List>? splitFrames(BleKind kind, int seq, Uint8List data, int maxFrame) {
  final room = maxPayload(maxFrame);
  if (room <= 0) return null;
  final parts = data.isEmpty ? 1 : (data.length + room - 1) ~/ room;
  if (parts > kBleMaxParts) return null;
  return [
    for (var i = 0; i < parts; i++)
      BleFrame(kind, seq & 0xffff, i, parts,
              Uint8List.sublistView(data, math.min(data.length, i * room), math.min(data.length, (i + 1) * room)))
          .encode(),
  ];
}

/// Ghép mảnh của một số thứ tự: mảnh trùng bỏ, mảnh khai tổng số khác thì bỏ; đủ mảnh thì trả dữ liệu ghép (một lần).
class BleParts {
  BleParts(this.parts) : _got = List<Uint8List?>.filled(parts, null);

  final int parts;
  final List<Uint8List?> _got;
  int _n = 0;
  bool _done = false;

  Uint8List? add(BleFrame f) {
    if (_done || f.parts != parts || f.part >= parts || _got[f.part] != null) return null;
    _got[f.part] = Uint8List.fromList(f.data);
    if (++_n < parts) return null;
    _done = true;
    final b = BytesBuilder(copy: false);
    for (final p in _got) {
      b.add(p!);
    }
    return b.takeBytes();
  }
}

/// Ghép gói nhanh (spec Bluetooth, mục 4): chỉ giữ gói mới nhất; mảnh của gói mới hơn tới thì bỏ gói đang ghép dở
/// (thiếu mảnh là bỏ cả gói); mảnh của gói cũ hơn, của gói đã giao thì bỏ.
class FastAssembler {
  int? _seq;
  BleParts? _cur;

  Uint8List? add(BleFrame f) {
    final s = _seq;
    if (s == null || seqAfter(f.seq, s)) {
      _seq = f.seq;
      _cur = BleParts(f.parts);
    } else if (f.seq != s) {
      return null;
    }
    final c = _cur;
    if (c == null) return null;
    final out = c.add(f);
    if (out != null) _cur = null;
    return out;
  }
}
