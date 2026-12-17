// test/ble_frame_test.dart
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/net/ble_advert.dart';
import 'package:one_blade/net/ble_frame.dart';
import 'package:one_blade/net/protocol.dart';

Uint8List bytes(int n, [int seed = 0]) => Uint8List.fromList([for (var i = 0; i < n; i++) (i * 7 + seed) & 0xff]);

void main() {
  group('khung', () {
    test('mã rồi giải ra đúng loại, số thứ tự, mảnh, dữ liệu', () {
      final f = BleFrame(BleKind.reliable, 0xbeef, 2, 3, bytes(10)).encode();
      expect(f.length, kBleHeader + 10);
      final g = BleFrame.tryDecode(f)!;
      expect((g.kind, g.seq, g.part, g.parts), (BleKind.reliable, 0xbeef, 2, 3));
      expect(g.data, bytes(10));
    });

    test('khung hỏng: ngắn, độ dài sai, loại lạ, mảnh vượt tổng, tổng 0 thì null, không ném lỗi', () {
      // khung thô: 2 byte độ dài phần sau rồi loại, số thứ tự, mảnh, tổng
      Uint8List raw(List<int> v) => Uint8List.fromList([v.length, 0, ...v]);
      expect(BleFrame.tryDecode(Uint8List(0)), isNull);
      expect(BleFrame.tryDecode(raw([0, 1, 0, 0])), isNull);
      expect(BleFrame.tryDecode(raw([9, 0, 0, 0, 1])), isNull);
      expect(BleFrame.tryDecode(raw([0, 0, 0, 3, 3])), isNull);
      expect(BleFrame.tryDecode(raw([1, 0, 0, 0, 0])), isNull);
      expect(BleFrame.tryDecode(Uint8List.fromList([6, 0, 2, 5, 0, 0, 0])), isNull, reason: 'độ dài khai sai');
      expect(BleFrame.tryDecode(Uint8List.fromList([2, 5, 0, 0, 0])), isNull, reason: 'khuôn cũ không độ dài');
      // báo nhận, chào đóng không có mảnh: tổng 0 là hợp lệ
      expect(BleFrame.tryDecode(raw([2, 5, 0, 0, 0]))!.seq, 5);
      expect(BleFrame.tryDecode(raw([3, 0, 0, 0, 0]))!.kind, BleKind.close);
    });

    test('lần nhận gộp nhiều khung (Darwin gộp lần ghi không chờ phản hồi): tách đúng từng khung, đúng thứ tự; một '
        'khung hay khung rác thì trả nguyên', () {
      final a = BleFrame(BleKind.fast, 3, 0, 1, bytes(40)).encode();
      final r = BleFrame(BleKind.reliable, 7, 0, 1, bytes(12, 3)).encode();
      final k = BleFrame(BleKind.ack, 2, 0, 0, Uint8List.fromList([3, 0])).encode();
      for (final group in [
        [a, r],
        [k, a, r],
      ]) {
        final got = splitWire(Uint8List.fromList([for (final f in group) ...f]));
        expect(got, group);
        expect([for (final f in got) BleFrame.tryDecode(f)!.kind], [for (final f in group) BleFrame.tryDecode(f)!.kind]);
      }
      expect(splitWire(a), [a]);
      final junk = Uint8List.fromList([9, 1, 2]);
      expect(splitWire(junk), [junk]);
      // khung cuối cụt: không tách (trả nguyên, người nhận bỏ)
      final cut = Uint8List.fromList([...a, ...r.sublist(0, 5)]);
      expect(splitWire(cut), [cut]);
    });

    test('số thứ tự vòng 16 bit: sau, trước, quấn qua 65535', () {
      expect(seqAfter(1, 0), isTrue);
      expect(seqAfter(0, 1), isFalse);
      expect(seqAfter(5, 5), isFalse);
      expect(seqAfter(0, 0xffff), isTrue);
      expect(seqAfter(0xfffe, 3), isFalse);
      expect(seqAfter(0x7fff, 0), isTrue);
      expect(seqAfter(0x8000, 0), isFalse);
    });

    test('chia mảnh: ảnh 370 byte ở MTU 185 (khung 182) ra ba khung, khung nào cũng vừa', () {
      final fs = splitFrames(BleKind.fast, 7, bytes(370), 182)!;
      expect(fs, hasLength(3));
      expect(fs.every((f) => f.length <= 182), isTrue);
      expect(maxPayload(182), 175);
      final ds = [for (final f in fs) BleFrame.tryDecode(f)!];
      expect([for (final d in ds) (d.seq, d.part, d.parts)], [(7, 0, 3), (7, 1, 3), (7, 2, 3)]);
      expect([for (final d in ds) ...d.data], bytes(370));
    });

    test('chia mảnh: MTU 512 (khung 509) một khung; dữ liệu rỗng một khung; quá 255 mảnh thì null', () {
      expect(splitFrames(BleKind.fast, 0, bytes(370), 509), hasLength(1));
      expect(splitFrames(BleKind.reliable, 0, Uint8List(0), 182), hasLength(1));
      expect(splitFrames(BleKind.reliable, 0, bytes(175 * 255), 182), hasLength(255));
      expect(splitFrames(BleKind.reliable, 0, bytes(175 * 255 + 1), 182), isNull);
      expect(splitFrames(BleKind.reliable, 0, bytes(3), kBleHeader), isNull);
    });
  });

  test('ảnh gọn (đứng ~164 byte) ở MTU 185 vừa một khung; tối đa 196 byte thì hai khung', () {
    expect(splitFrames(BleKind.fast, 1, bytes(164), 182), hasLength(1));
    expect(splitFrames(BleKind.fast, 1, bytes(196), 182), hasLength(2));
    expect(splitFrames(BleKind.fast, 1, bytes(196), 509), hasLength(1));
    expect(DgKind.shotCompact.index, 4);
  });

  group('ghép mảnh', () {
    List<BleFrame> frames(BleKind k, int seq, int n, int seed) =>
        [for (final f in splitFrames(k, seq, bytes(n, seed), 182)!) BleFrame.tryDecode(f)!];

    test('lộn thứ tự, mảnh trùng: ghép đúng một lần', () {
      final fs = frames(BleKind.reliable, 1, 400, 3);
      final p = BleParts(fs.first.parts);
      expect(p.add(fs[2]), isNull);
      expect(p.add(fs[2]), isNull);
      expect(p.add(fs[0]), isNull);
      expect(p.add(fs[1]), bytes(400, 3));
      expect(p.add(fs[1]), isNull);
    });

    test('mảnh khai sai tổng số thì bỏ', () {
      final p = BleParts(3);
      expect(p.add(BleFrame(BleKind.reliable, 1, 0, 2, bytes(4))), isNull);
    });

    test('gói nhanh: gói mới hơn tới thì bỏ gói đang ghép dở (thiếu mảnh là bỏ cả gói)', () {
      final a = frames(BleKind.fast, 10, 370, 1), b = frames(BleKind.fast, 11, 370, 2);
      final fa = FastAssembler();
      expect(fa.add(a[0]), isNull);
      expect(fa.add(a[1]), isNull);
      expect(fa.add(b[0]), isNull);
      // mảnh cuối của gói 10 tới muộn: gói 10 đã bỏ
      expect(fa.add(a[2]), isNull);
      expect(fa.add(b[1]), isNull);
      expect(fa.add(b[2]), bytes(370, 2));
    });

    test('gói nhanh: gói cũ tới sau gói mới, gói đã giao tới lại thì bỏ', () {
      final a = frames(BleKind.fast, 10, 370, 1), b = frames(BleKind.fast, 11, 370, 2);
      final fa = FastAssembler();
      for (final f in b.take(2)) {
        expect(fa.add(f), isNull);
      }
      expect(fa.add(b[2]), bytes(370, 2));
      for (final f in [...a, ...b]) {
        expect(fa.add(f), isNull);
      }
    });

    test('gói nhanh: số thứ tự quấn từ 65535 về 0 vẫn tính là mới hơn', () {
      final fa = FastAssembler();
      expect(fa.add(frames(BleKind.fast, 0xffff, 10, 1).single), bytes(10, 1));
      expect(fa.add(frames(BleKind.fast, 0, 10, 2).single), bytes(10, 2));
    });
  });

  group('gói phát sóng', () {
    test('mã máy: 6 ký tự base36 ổn định theo id, khác id thì khác mã', () {
      expect(bleTag('123456'), bleTag('123456'));
      expect(bleTag('123456'), isNot(bleTag('123457')));
      expect(bleTag('x'), inInclusiveRange(0, kTagSpace - 1));
    });

    test('tên 8 ký tự (Apple) và dữ liệu hãng 6 byte (Android) giải ra như nhau', () {
      const a = BleAdvert(2176782335, 1295);
      expect(a.toName(), 'zzzzzzzz');
      expect(a.toName().length, 8);
      expect(a.toManufacturer(), hasLength(6));
      final b = BleAdvert(bleTag('42'), 7);
      expect(BleAdvert.tryParse(name: b.toName()), b);
      expect(BleAdvert.tryParse(manufacturer: b.toManufacturer()), b);
      expect(BleAdvert.tryParse(name: 'junk', manufacturer: b.toManufacturer()), b);
    });

    test('gói phát sóng lạ (tên khác khuôn, dữ liệu hãng sai cỡ, số ngoài miền) thì null', () {
      expect(BleAdvert.tryParse(), isNull);
      expect(BleAdvert.tryParse(name: 'iPhone'), isNull);
      expect(BleAdvert.tryParse(name: 'ABCDEFGH'), isNull);
      expect(BleAdvert.tryParse(name: '0000000'), isNull);
      expect(BleAdvert.tryParse(manufacturer: Uint8List(5)), isNull);
      expect(BleAdvert.tryParse(manufacturer: Uint8List.fromList([0xff, 0xff, 0xff, 0xff, 0, 0])), isNull);
      expect(BleAdvert.tryParse(manufacturer: Uint8List.fromList([0, 0, 0, 0, 0x10, 0x05])), isNull);
    });
  });
}
