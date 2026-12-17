// test/ble_channel_test.dart
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/net/ble_channel.dart';
import 'package:one_blade/net/ble_frame.dart';
import 'package:one_blade/net/link_timing.dart';

Uint8List bytes(int n, int seed) => Uint8List.fromList([for (var i = 0; i < n; i++) (i * 13 + seed) & 0xff]);

/// Hai đầu kênh nối bằng dây giả kiểu BLE: mỗi chiều [frameMs] ms ra được một khung (nhịp radio), khung tới sau
/// [latencyMs] cộng lắc ngẫu nhiên tới [jitterMs] (nên lộn thứ tự được), rơi với xác suất [loss], nhân đôi với xác suất
/// [dup]; [cut] cắt hẳn dây. Mỗi 20 ms gọi `tick` hai đầu.
/// [radioMsAtoB] giả hàng chờ giấu trong radio chiều a → b (như CoreBluetooth ghi không chờ phản hồi: lần ghi xong
/// ngay, khung xếp trong radio, mỗi khung chiếm [radioMsAtoB] ms mới ra không khí); 0 là không có hàng chờ ẩn.
class Wire {
  Wire(
      {this.maxFrame = 182,
      this.latencyMs = 30,
      this.jitterMs = 0,
      this.loss = 0,
      this.dup = 0,
      this.frameMs = 2,
      this.radioMsAtoB = 0,
      int seed = 1,
      int firstSeq = 0})
    : _rnd = Random(seed) {
    a = BleChannel(
        maxFrame: maxFrame, firstSeq: firstSeq, onMessage: aGot.add, onFast: aFast.add, onClosed: (l) => aClosed = l);
    b = BleChannel(
        maxFrame: maxFrame,
        firstSeq: firstSeq,
        onMessage: (d) {
          bGot.add(d);
          bGotAt.add(now);
        },
        onFast: (d) {
          bFast.add(d);
          bFastAt.add(now);
        },
        onClosed: (l) => bClosed = l);
  }

  final int maxFrame, frameMs;
  final double latencyMs, jitterMs, loss, dup;
  final Random _rnd;
  late final BleChannel a, b;
  final aGot = <Uint8List>[], bGot = <Uint8List>[], aFast = <Uint8List>[], bFast = <Uint8List>[];
  final bGotAt = <double>[], bFastAt = <double>[];
  bool? aClosed, bClosed;
  bool cut = false;
  double radioMsAtoB;
  double radioFreeAt = 0;
  int ms = 0, framesAtoB = 0;
  final _air = <(double, BleChannel, Uint8List)>[];

  double get now => ms.toDouble();

  void run(int forMs) {
    for (var i = 0; i < forMs; i++) {
      ms++;
      if (ms % frameMs == 0) {
        final fa = a.take(now), fb = b.take(now);
        if (fa != null) {
          framesAtoB++;
          _post(b, fa);
        }
        if (fb != null) _post(a, fb);
      }
      if (ms % 20 == 0) {
        a.tick(now);
        b.tick(now);
      }
      final due = _air.where((e) => e.$1 <= now).toList()..sort((x, y) => x.$1.compareTo(y.$1));
      for (final e in due) {
        _air.remove(e);
        e.$2.receive(e.$3, now);
      }
    }
  }

  void _post(BleChannel to, Uint8List f) {
    if (cut) return;
    var leave = now;
    if (to == b && radioMsAtoB > 0) {
      // khung chờ radio rảnh rồi chiếm radio [radioMsAtoB] ms
      leave = (radioFreeAt > now ? radioFreeAt : now) + radioMsAtoB;
      radioFreeAt = leave;
    }
    if (loss > 0 && _rnd.nextDouble() < loss) return;
    final n = dup > 0 && _rnd.nextDouble() < dup ? 2 : 1;
    for (var i = 0; i < n; i++) {
      _air.add((leave + latencyMs + (jitterMs > 0 ? _rnd.nextDouble() * jitterMs : 0), to, f));
    }
  }
}

void main() {
  group('lời nhắn tin cậy', () {
    test('dây sạch: tới đủ, đúng thứ tự, đúng ruột; lời nhắn dài chia nhiều mảnh', () {
      final w = Wire();
      final sent = [for (var i = 0; i < 20; i++) bytes(1 + i * 97, i)];
      for (final m in sent) {
        w.a.send(m, w.now);
      }
      w.run(2000);
      expect(w.bGot, sent);
      expect(w.a.settled, isTrue);
    });

    test('dây BLE xấu (MTU 185, 30 ms, rơi 10%, lắc 25 ms nên lộn thứ tự, trùng 5%): 200 lời nhắn tới đủ, đúng thứ '
        'tự, mỗi lời một lần; không báo mất', () {
      final w = Wire(loss: .1, jitterMs: 25, dup: .05, seed: 7);
      final sent = [for (var i = 0; i < 200; i++) bytes(20 + (i * 37) % 900, i)];
      for (var i = 0; i < sent.length; i++) {
        w.a.send(sent[i], w.now);
        w.b.send(sent[sent.length - 1 - i], w.now);
        w.run(16);
      }
      w.run(5000);
      expect(w.bGot, sent);
      expect(w.aGot, sent.reversed.toList());
      expect((w.aClosed, w.bClosed), (null, null));
      expect(w.a.settled && w.b.settled, isTrue);
    });

    test('chưa được báo nhận sau 200 ms thì gửi lại cả lời nhắn; được báo nhận thì thôi', () {
      final out = <Uint8List>[];
      final c = BleChannel(maxFrame: 182, onMessage: (_) {}, onFast: (_) {}, onClosed: (_) {})
        ..send(bytes(300, 1), 0);
      for (Uint8List? f; (f = c.take(10)) != null;) {
        out.add(f!);
      }
      expect(out, hasLength(2));
      c.tick(209);
      expect(c.take(209), isNull, reason: 'mới 199 ms kể từ khung cuối');
      c.tick(210);
      expect(c.take(210), out[0]);
      expect(c.take(210), out[1]);
      // đầu kia báo nhận số 0: thôi gửi lại
      c.receive(BleFrame(BleKind.ack, 0, 0, 0, Uint8List(0)).encode(), 220);
      c.tick(1000);
      expect(c.take(1000), isNull);
      expect(c.settled, isTrue);
    });

    test('gửi lại quá 3 giây mà chưa được nhận: mất kết nối (một lần); dưới 3 giây thì chưa', () {
      final w = Wire()..cut = true;
      w.a.send(bytes(50, 1), w.now);
      w.run(2990);
      expect(w.aClosed, isNull);
      w.run(40);
      expect(w.aClosed, isTrue);
      expect(w.a.closed, isTrue);
      w.a.send(bytes(50, 2), w.now);
      expect(w.a.take(w.now), isNull);
    });

    test('bản trùng bỏ; đầu nhận báo nhận lại để đầu gửi thôi gửi', () {
      final got = <Uint8List>[];
      final c = BleChannel(maxFrame: 182, onMessage: got.add, onFast: (_) {}, onClosed: (_) {});
      final f = splitFrames(BleKind.reliable, 0, bytes(10, 1), 182)!.single;
      c.receive(f, 0);
      expect(BleFrame.tryDecode(c.take(0)!)!.kind, BleKind.ack);
      c.receive(f, 5);
      expect(got, hasLength(1));
      final ack = BleFrame.tryDecode(c.take(5)!)!;
      expect((ack.kind, ack.seq), (BleKind.ack, 0));
    });

    test('lời nhắn tới trước lời nhắn đứng trước nó: giữ lại, giao đúng thứ tự khi lời trước tới', () {
      final got = <Uint8List>[];
      final c = BleChannel(maxFrame: 182, onMessage: got.add, onFast: (_) {}, onClosed: (_) {});
      c.receive(splitFrames(BleKind.reliable, 1, bytes(5, 2), 182)!.single, 0);
      expect(got, isEmpty);
      c.receive(splitFrames(BleKind.reliable, 0, bytes(5, 1), 182)!.single, 1);
      expect(got, [bytes(5, 1), bytes(5, 2)]);
    });

    test('lời nhắn đã ghép đủ đang chờ lời trước: bản gửi lại thiếu mảnh không mở lại mảnh ghép dở; giao đúng một lần',
        () {
      final got = <Uint8List>[];
      final c = BleChannel(maxFrame: 182, onMessage: got.add, onFast: (_) {}, onClosed: (_) {});
      final m0 = bytes(300, 1), m1 = bytes(300, 2);
      final f0 = splitFrames(BleKind.reliable, 0, m0, 182)!, f1 = splitFrames(BleKind.reliable, 1, m1, 182)!;
      for (final f in f1) {
        c.receive(f, 0);
      }
      c.receive(f1[0], 1);
      expect(c.partials, 0);
      for (final f in f0) {
        c.receive(f, 2);
      }
      expect(got, [m0, m1]);
      expect(c.partials, 0);
    });

    test('mảnh khai tổng số khác mảnh đang ghép: ghép lại theo mảnh mới, không kẹt', () {
      final got = <Uint8List>[];
      final c = BleChannel(maxFrame: 182, onMessage: got.add, onFast: (_) {}, onClosed: (_) {})
        ..receive(BleFrame(BleKind.reliable, 0, 0, 3, bytes(10, 9)).encode(), 0);
      final m0 = bytes(300, 1);
      for (final f in splitFrames(BleKind.reliable, 0, m0, 182)!) {
        c.receive(f, 1);
      }
      expect(got, [m0]);
      expect(c.partials, 0);
    });

    test('66000 lời nhắn hai mảnh (quấn qua 65536), rơi 10%, trùng 5%, lộn thứ tự: tới đủ, đúng ruột, không rò mảnh',
        () {
      final rnd = Random(21);
      final got = <Uint8List>[];
      final a = BleChannel(maxFrame: 182, onMessage: (_) {}, onFast: (_) {}, onClosed: (_) => fail('a đóng'));
      final b = BleChannel(maxFrame: 182, onMessage: got.add, onFast: (_) {}, onClosed: (_) => fail('b đóng'));
      const n = 66000;
      Uint8List msg(int i) => bytes(200 + i % 100, i)
        ..[0] = i & 0xff
        ..[1] = (i >> 8) & 0xff
        ..[2] = i >> 16;
      void carry(BleChannel from, BleChannel to, double t) {
        final fs = [for (Uint8List? f; (f = from.take(t)) != null;) f!]..shuffle(rnd);
        for (final f in fs) {
          if (rnd.nextDouble() < .1) continue;
          to.receive(f, t);
          if (rnd.nextDouble() < .05) to.receive(f, t);
        }
      }

      var t = 0.0;
      for (var i = 0; i < n || !a.settled; i++) {
        if (i < n) a.send(msg(i), t);
        carry(a, b, t);
        carry(b, a, t);
        t += 10;
        a.tick(t);
        b.tick(t);
      }
      expect(got, hasLength(n));
      for (var i = 0; i < n; i++) {
        expect(_eq(got[i], msg(i)), isTrue, reason: 'lời nhắn $i');
      }
      expect(b.partials, 0);
    });

    test('chờ gửi lại theo khứ hồi có trần lostMs / 4; khứ hồi cũ quá 1 giây thì bỏ, chờ gửi lại về 200 ms', () {
      final c = BleChannel(maxFrame: 512, onMessage: (_) {}, onFast: (_) {}, onClosed: (_) {});
      // khứ hồi gói nhanh đo được 2 giây (radio nghẽn nặng)
      for (var i = 0; i < BleChannel.rttSamples; i++) {
        c.sendFast(bytes(20, i)..[0] = 0);
        c.take(i * 10.0);
        c.receive(BleFrame(BleKind.ack, 0xffff, 0, 0, Uint8List.fromList([i, 0])).encode(), i * 10 + 2000);
      }
      expect(c.fastRtt, 2000);
      c.send(bytes(10, 1), 2100);
      while (c.take(2100) != null) {}
      c.tick(2100 + BleChannel.lostMs / 4 - 1);
      expect(c.hasOutgoing, isFalse);
      c.tick(2100 + BleChannel.lostMs / 4);
      expect(c.hasOutgoing, isTrue, reason: 'trần lostMs / 4 dù 2 lần khứ hồi là 4 giây');
      while (c.take(2850) != null) {}
      c.tick(2850 + BleChannel.resendMs);
      expect(c.hasOutgoing, isFalse, reason: 'khứ hồi còn mới: chưa gửi lại sau 200 ms');
      // gói nhanh thôi gửi: quá 1 giây sau mẫu cuối thì khứ hồi cũ bỏ, chờ gửi lại về 200 ms như spec
      c.tick(2050 + BleChannel.rttForgetMs + 1);
      expect(c.fastRtt, isNull);
      expect(c.hasOutgoing, isTrue);
    });

    test('báo nhận gói nhanh cũ hay trùng không tính là đầu kia còn nghe (không gia hạn trần gói đang bay)', () {
      final c = BleChannel(maxFrame: 512, onMessage: (_) {}, onFast: (_) {}, onClosed: (_) {});
      Uint8List fastAck(int s) => BleFrame(BleKind.ack, 0xffff, 0, 0, Uint8List.fromList([s, 0])).encode();
      c.sendFast(bytes(20, 0)..[0] = 0);
      c.take(0);
      c.receive(fastAck(0), 60);
      // trần gói đang bay đầy, đầu kia im
      for (var i = 1; i <= BleChannel.fastFlightCap; i++) {
        c.sendFast(bytes(20, i)..[0] = 0);
        expect(c.take(100), isNotNull);
      }
      c.sendFast(bytes(20, 99)..[0] = 0);
      expect(c.take(100), isNull);
      // báo nhận cũ (số 0) lặp lại muộn: vẫn tính là im, quá nền + 400 ms thì nhả trần
      final free = 100 + 60 + BleChannel.fastStallMs;
      c.receive(fastAck(0), free - 10);
      expect(c.take(free), isNotNull);
    });

    test('báo nhận tới thì khung gửi lại đang xếp của lời nhắn đó bỏ ngay: không còn gì ra dây', () {
      final c = BleChannel(maxFrame: 182, onMessage: (_) {}, onFast: (_) {}, onClosed: (_) {})..send(bytes(300, 1), 0);
      while (c.take(0) != null) {}
      c.tick(300);
      expect(c.hasOutgoing, isTrue, reason: 'gửi lại đã xếp');
      c.receive(BleFrame(BleKind.ack, 0, 0, 0, Uint8List(0)).encode(), 310);
      expect(c.hasOutgoing, isFalse);
      expect(c.settled, isTrue);
    });

    test('cửa sổ: 40 lời nhắn xếp liền, chỉ 32 bay khi chưa có báo nhận; vẫn tới đủ', () {
      final w = Wire();
      for (var i = 0; i < 40; i++) {
        w.a.send(bytes(10, i), w.now);
      }
      final seqs = <int>{};
      for (Uint8List? f; (f = w.a.take(w.now)) != null;) {
        seqs.add(BleFrame.tryDecode(f!)!.seq);
      }
      expect(seqs, hasLength(BleChannel.window));
      w.run(3000);
      expect(w.bGot, [for (var i = 0; i < 40; i++) bytes(10, i)]);
    });

    test('số thứ tự quấn qua 65535 vẫn đúng thứ tự', () {
      final w = Wire(firstSeq: 65530, loss: .1, seed: 3);
      final sent = [for (var i = 0; i < 20; i++) bytes(30, i)];
      for (final m in sent) {
        w.a.send(m, w.now);
      }
      w.run(4000);
      expect(w.bGot, sent);
    });

    test('lời nhắn quá cỡ (quá 255 mảnh) bị bỏ, lời nhắn sau vẫn đi', () {
      final w = Wire();
      w.a.send(bytes(maxPayload(182) * kBleMaxParts + 1, 1), w.now);
      w.a.send(bytes(10, 2), w.now);
      w.run(500);
      expect(w.bGot, [bytes(10, 2)]);
    });
  });

  group('gói nhanh', () {
    test('ảnh 370 byte 30 lần mỗi giây, rơi 10% khung: ảnh tới đều nguyên vẹn, thứ tự tăng; ảnh thiếu mảnh bị bỏ', () {
      final w = Wire(loss: .1, seed: 11);
      final sent = <Uint8List>[];
      for (var i = 0; i < 300; i++) {
        // byte 1, 2 mang số ảnh: ảnh nào cũng khác nhau (bytes() lặp lại sau 256 hạt giống)
        final s = bytes(370, i)
          ..[0] = 0
          ..[1] = i & 0xff
          ..[2] = i >> 8;
        sent.add(s);
        w.a.sendFast(s);
        w.run(33);
      }
      w.run(200);
      // mỗi ảnh ba khung: tới nguyên cả ba chừng 0,9^3 = 73%
      expect(w.bFast.length, inInclusiveRange(180, 260));
      var last = -1;
      for (final g in w.bFast) {
        final i = sent.indexWhere((s) => _eq(s, g));
        expect(i, greaterThan(last), reason: 'ảnh nguyên vẹn và tới theo thứ tự gửi');
        last = i;
      }
    });

    test('ảnh mới đè ảnh cũ chưa gửi: hai ảnh xếp liền thì chỉ ảnh mới ra dây', () {
      final c = BleChannel(maxFrame: 182, onMessage: (_) {}, onFast: (_) {}, onClosed: (_) {});
      c.sendFast(bytes(370, 1)..[0] = 0);
      c.sendFast(bytes(370, 2)..[0] = 0);
      expect(c.pendingFast(0), 1);
      final fs = <Uint8List>[];
      for (Uint8List? f; (f = c.take(0)) != null;) {
        fs.add(f!);
      }
      expect(fs, hasLength(3));
      final fa = FastAssembler();
      Uint8List? out;
      for (final f in fs) {
        out = fa.add(BleFrame.tryDecode(f)!) ?? out;
      }
      expect(out, bytes(370, 2)..[0] = 0);
    });

    test('ảnh đang gửi dở thì gửi cho xong; ảnh chờ sau nó bị ảnh mới hơn đè', () {
      final c = BleChannel(maxFrame: 182, onMessage: (_) {}, onFast: (_) {}, onClosed: (_) {});
      c.sendFast(bytes(370, 1)..[0] = 0);
      final first = c.take(0)!;
      c.sendFast(bytes(370, 2)..[0] = 0);
      c.sendFast(bytes(370, 3)..[0] = 0);
      expect(c.pendingFast(0), 2);
      final fs = [first];
      for (Uint8List? f; (f = c.take(0)) != null;) {
        fs.add(f!);
      }
      final fa = FastAssembler();
      final got = [for (final f in fs) fa.add(BleFrame.tryDecode(f)!)].whereType<Uint8List>().toList();
      expect(got, [bytes(370, 1)..[0] = 0, bytes(370, 3)..[0] = 0]);
    });

    test('gói khác loại (byte đầu) không đè nhau: ảnh và ping cùng tới, theo thứ tự lấy ra dây', () {
      final w = Wire();
      final shot = bytes(370, 1)..[0] = 0, ping = bytes(13, 2)..[0] = 2;
      w.a.sendFast(shot);
      w.a.sendFast(ping);
      w.run(200);
      expect(w.bFast, [shot, ping]);
    });

    test('lời nhắn tin cậy và gói nhanh xen nhau từng khung, báo nhận đi trước', () {
      final c = BleChannel(maxFrame: 182, onMessage: (_) {}, onFast: (_) {}, onClosed: (_) {});
      c.send(bytes(300, 1), 0);
      c.sendFast(bytes(300, 2)..[0] = 0);
      c.receive(splitFrames(BleKind.reliable, 0, bytes(3, 3), 182)!.single, 0);
      final kinds = [for (Uint8List? f; (f = c.take(0)) != null;) BleFrame.tryDecode(f!)!.kind];
      expect(kinds, [BleKind.ack, BleKind.reliable, BleKind.fast, BleKind.reliable, BleKind.fast]);
    });
  });

  group('hàng chờ ảnh (nhịp 30 ↔ 20)', () {
    test('radio giấu hàng chờ (lần ghi xong ngay, 55 ms một khung): hạn mức gói nhanh giữ lời nhắn tin cậy và ảnh tới '
        'trong trần trễ, không báo mất nhầm; hạ 20 sớm; radio thông lại thì đủ 5 giây nâng về 30 và giữ 30', () {
      // radio ra một khung mỗi 55 ms: dưới cả 20 ảnh mỗi giây, hàng chờ còn dồn tới khi radio thông
      final w = Wire(maxFrame: 512, frameMs: 1, radioMsAtoB: 55, seed: 5);
      final s = Shooter(w, msgEveryMs: 250);
      s.run(6000);
      expect(s.backlogMax, greaterThan(ShotRate.maxQueued));
      expect(s.rate.hz, ShotRate.slowHz);
      expect(s.changes.first.$1, lessThan(1000), reason: 'hạ nhịp sớm, không để hàng chờ dồn lâu');
      expect(w.aClosed, isNull, reason: 'lời nhắn không kẹt sau hàng ảnh tới mức báo mất 3 giây');
      expect(s.msgDelays(), hasLength(greaterThanOrEqualTo(6000 ~/ 250 - 2)));
      // trần: radio giữ tối đa chừng fastFlightCap ảnh cộng một hai khung lời nhắn, mỗi khung 55 ms, cộng 30 ms trễ
      const bound = (BleChannel.fastFlightCap + 2) * 55 + 30;
      expect(s.msgDelays().reduce(max), lessThan(bound), reason: 'lời nhắn không kẹt sau hàng ảnh dồn mãi');
      expect(s.shotAges().reduce(max), lessThan(bound), reason: 'ảnh tới có trần trễ');
      w.radioMsAtoB = 0;
      s.run(9000);
      expect(s.rate.hz, ShotRate.fastHz);
      final up = s.changes.last;
      expect(up.$2, ShotRate.fastHz);
      expect(up.$1, inInclusiveRange(6000 + ShotRate.clearMs, 6000 + ShotRate.clearMs + 1500),
          reason: 'hàng chờ cũ trong radio ra hết rồi mới tính 5 giây thông thoáng');
      expect(s.changes, hasLength(2), reason: 'nâng về 30 rồi thì giữ 30');
    });

    test('dây chở được 25 ảnh mỗi giây (radio 40 ms một khung): không bập bênh 30 ↔ 20 mỗi chừng 7 giây, thời gian chờ '
        'nâng gấp đôi rồi ngồi yên ở 20', () {
      final w = Wire(maxFrame: 512, frameMs: 1, radioMsAtoB: 40, seed: 4);
      final s = Shooter(w)..run(120000);
      final ups = [for (final c in s.changes) if (c.$2 == ShotRate.fastHz) c.$1];
      expect(ups.length, lessThanOrEqualTo(4), reason: 'nâng lúc $ups');
      for (var i = 2; i < ups.length; i++) {
        expect(ups[i] - ups[i - 1], greaterThan(ups[i - 1] - ups[i - 2]), reason: 'khoảng giữa hai lần nâng dài dần');
      }
      expect(s.rate.clearNeedMs, greaterThanOrEqualTo(40000));
      expect(s.rate.hz, ShotRate.slowHz);
    });

    test('dây lành kiểu BLE (MTU 185 ảnh hai khung, MTU 515 ảnh một khung; trễ 30, lắc 25, rơi 10%): 30 ảnh mỗi giây '
        'suốt 20 giây, không hạ nhịp; lắc 60 cũng vậy', () {
      for (final (mf, lat, jit) in [(182, 30.0, 25.0), (512, 30.0, 25.0), (512, 30.0, 60.0)]) {
        final w = Wire(maxFrame: mf, latencyMs: lat, jitterMs: jit, loss: .1, seed: mf);
        final s = Shooter(w)..run(20000);
        expect(s.changes, isEmpty, reason: 'khung $mf: nhịp không đổi (hàng chờ lớn nhất ${s.backlogMax})');
        expect(w.bFast.length, greaterThan(250), reason: 'ảnh vẫn chảy (lắc 60 lộn thứ tự mảnh nên bỏ nhiều ảnh hơn)');
      }
    });

    test('dây lành mà khứ hồi nền quá trần 120 ms: tới chừng 200 ms vẫn giữ 30; dài hơn nữa thì hạ 20 một lần rồi ngồi '
        'yên (không bập bênh), ảnh vẫn chảy chừng 20 mỗi giây, lời nhắn tới đủ, không báo mất nhầm', () {
      for (final (lat, hz) in [(75.0, ShotRate.fastHz), (110.0, ShotRate.slowHz)]) {
        final w = Wire(maxFrame: 512, latencyMs: lat, jitterMs: 10, seed: 3);
        final s = Shooter(w, msgEveryMs: 500)..run(60000);
        expect(w.a.fastBaseRtt, BleChannel.maxBaseRttMs, reason: 'trễ $lat: khứ hồi nền thật ${w.a.fastRtt} quá trần');
        expect(s.rate.hz, hz, reason: 'trễ $lat');
        expect(s.changes.length, lessThanOrEqualTo(1), reason: 'trễ $lat: đổi nhịp ${s.changes}');
        expect(w.bFast.length / 60, greaterThanOrEqualTo(hz == ShotRate.fastHz ? 29 : 18), reason: 'trễ $lat');
        expect((w.aClosed, w.bClosed), (null, null));
        expect(w.bGot, hasLength(s.msgAt.length));
      }
    });

    test('dây đứt giữa trận: không còn báo nhận, ảnh kẹt, hạ 20 trong chừng nửa giây', () {
      final w = Wire(maxFrame: 512, seed: 9);
      final s = Shooter(w)..run(2000);
      expect(s.changes, isEmpty);
      w.cut = true;
      s.run(1000);
      expect(s.rate.hz, ShotRate.slowHz);
      expect(s.changes.single.$1, lessThan(2000 + 600));
    });

    test('đếm hàng chờ ẩn: khứ hồi hiện tại vượt nền bao nhiêu thì đếm ảnh giao trong chừng ấy ms; một ảnh lắc chậm '
        'không tính; hết hạn mức thì ảnh chờ trong Dart; radio im thì đếm ảnh kẹt; quên sau 1 giây', () {
      final c = BleChannel(maxFrame: 512, onMessage: (_) {}, onFast: (_) {}, onClosed: (_) {});
      var n = 0;
      int? hand(double at) {
        c.sendFast(bytes(180, n++)..[0] = 0);
        final f = c.take(at);
        return f == null ? null : BleFrame.tryDecode(f)!.seq;
      }

      void ack(int s, double at) =>
          c.receive(BleFrame(BleKind.ack, 0xffff, 0, 0, Uint8List.fromList([s & 0xff, s >> 8])).encode(), at);
      expect(c.fastRtt, isNull);
      expect(c.fastBacklog(0, 0), 0, reason: 'chưa có số đo khứ hồi, chưa ảnh nào kẹt');
      // dây lành: khứ hồi 60
      for (var i = 0; i < BleChannel.rttSamples; i++) {
        ack(hand(i * 100.0)!, i * 100 + 60);
      }
      expect((c.fastRtt, c.fastBaseRtt), (60, 60));
      // một ảnh lắc chậm (260): khứ hồi hiện tại vẫn 60
      ack(hand(600)!, 860);
      expect(c.fastRtt, 60);
      // radio dồn: mọi ảnh khứ hồi 260, tức chờ trong radio chừng 200 ms
      for (var i = 1; i < BleChannel.rttSamples; i++) {
        ack(hand(600 + i * 100.0)!, 600 + i * 100 + 260);
      }
      expect(c.fastRtt, 260);
      hand(1200);
      hand(1250);
      final last = hand(1300)!;
      expect(hand(1310), isNull, reason: 'đủ hạn mức ${BleChannel.fastBudget} ảnh trong radio: ảnh mới chờ trong Dart');
      expect(c.pendingFast(0), 1);
      expect(c.hasOutgoing, isFalse, reason: 'ảnh chờ hạn mức không phải khung ra được');
      expect(c.fastBacklog(0, 1310), 1 + 3, reason: 'một ảnh chờ trong Dart, ba ảnh giao trong 200 - 20 ms vừa qua');
      expect(c.fastBacklog(0, 1400), 1 + 2);
      expect(c.fastBacklog(2, 1310), 0, reason: 'chỉ đếm đúng loại');
      // ảnh cuối được báo nhận: hạn mức trống, ảnh chờ ra dây
      ack(last, 1400);
      expect(c.hasOutgoing, isTrue);
      expect(BleFrame.tryDecode(c.take(1400)!)!.seq, last + 1);
      // radio thông lại (khứ hồi 50, nền xuống 50)
      for (var i = 0; i < BleChannel.rttSamples; i++) {
        ack(hand(1410 + i * 10.0)!, 1460 + i * 10);
      }
      expect((c.fastRtt, c.fastBaseRtt), (50, 50));
      expect(c.fastBacklog(0, 1520), 0);
      // radio im: ảnh giao quá nền + 400 ms chưa được báo nhận là kẹt
      hand(1600);
      hand(1610);
      expect(c.fastBacklog(0, 1610 + 50 + BleChannel.fastStallMs - 1), 1);
      expect(c.fastBacklog(0, 1610 + 50 + BleChannel.fastStallMs), 2);
      c.tick(1610 + BleChannel.fastForgetMs + 1);
      expect(c.fastBacklog(0, 1610 + BleChannel.fastForgetMs + 1), 0);
    });

    test('ảnh đang ghi dở không tính vào hàng chờ (đã rời hàng chờ)', () {
      final c = BleChannel(maxFrame: 182, onMessage: (_) {}, onFast: (_) {}, onClosed: (_) {});
      c.sendFast(bytes(370, 1)..[0] = 0);
      c.take(0);
      expect((c.pendingFast(0), c.fastBacklog(0, 0)), (1, 0));
      c.sendFast(bytes(370, 2)..[0] = 0);
      expect(c.fastBacklog(0, 0), 1);
    });

    test('khứ hồi nền theo dây: dây chậm hẳn thì sau tối đa hai khung nền theo kịp, hết tính là dồn; nền trần 120 ms',
        () {
      for (final (slow, base) in [(110.0, 110.0), (200.0, BleChannel.maxBaseRttMs)]) {
        final c = BleChannel(maxFrame: 512, onMessage: (_) {}, onFast: (_) {}, onClosed: (_) {});
        var seq = 0;
        void shot(double at, double rtt) {
          c.sendFast(bytes(180, seq)..[0] = 0);
          c.take(at);
          c.receive(BleFrame(BleKind.ack, 0xffff, 0, 0, Uint8List.fromList([seq & 0xff, seq >> 8])).encode(), at + rtt);
          seq++;
        }

        for (var t = 0.0; t < 1000; t += 33) {
          shot(t, 60);
        }
        for (var t = 1000.0; t < 1000 + 2 * BleChannel.baseWindowMs + 100; t += 33) {
          shot(t, slow);
        }
        expect((c.fastRtt, c.fastBaseRtt), (slow, base));
      }
    });

    test('đầu nhận báo nhận gói nhanh (số gói mới nhất ghép đủ), gộp vào khung báo nhận', () {
      final c = BleChannel(maxFrame: 182, onMessage: (_) {}, onFast: (_) {}, onClosed: (_) {});
      for (var i = 3; i < 6; i++) {
        c.receive(splitFrames(BleKind.fast, i, bytes(20, i)..[0] = 0, 182)!.single, 0);
      }
      c.receive(splitFrames(BleKind.reliable, 0, bytes(5, 1), 182)!.single, 0);
      final ack = BleFrame.tryDecode(c.take(0)!)!;
      expect((ack.kind, ack.seq), (BleKind.ack, 0));
      expect(ack.data, [5, 0]);
      expect(c.take(0), isNull, reason: 'một khung báo nhận cho cả hai làn');
    });
  });

  group('đóng và rác', () {
    test('khung đóng: đầu kia báo đóng không phải mất; từ đó không nhận, không gửi', () {
      final w = Wire();
      w.b.receive(BleChannel.closeFrame(), w.now);
      expect(w.bClosed, isFalse);
      w.b.send(bytes(5, 1), w.now);
      expect(w.b.take(w.now), isNull);
    });

    test('khung rác (ngắn, loại lạ, mảnh sai) bị bỏ, không ném lỗi; kênh vẫn chạy', () {
      final w = Wire();
      for (final junk in [Uint8List(0), Uint8List(3), Uint8List.fromList([7, 0, 0, 0, 0]), bytes(40, 9)]) {
        w.b.receive(junk, w.now);
      }
      w.a.send(bytes(10, 1), w.now);
      w.run(300);
      expect(w.bGot, [bytes(10, 1)]);
    });

    test('shut: thôi hẳn, không báo đóng', () {
      final w = Wire();
      w.a.shut();
      expect(w.a.closed, isTrue);
      expect(w.aClosed, isNull);
    });
  });
}

/// Bắn ảnh chụp (loại 0, 180 byte như ảnh gọn BLE) từ a sang b theo nhịp [ShotRate]: ngay trước mỗi `sendFast` lấy mẫu
/// hàng chờ ([BleChannel.fastBacklog] cộng ảnh mới), ghi lại lúc đổi nhịp. [msgEveryMs] khác 0 thì thêm một lời nhắn
/// tin cậy mỗi chừng ấy ms (số lời nhắn ở 3 byte đầu).
class Shooter {
  Shooter(this.w, {this.msgEveryMs = 0});

  final Wire w;
  final int msgEveryMs;
  final rate = ShotRate();
  final changes = <(double, int)>[];
  final shotAt = <double>[], msgAt = <double>[];
  int backlogMax = 0;
  double _next = 0;

  void run(int forMs) {
    for (var k = 0; k < forMs; k++) {
      if (msgEveryMs > 0 && w.ms % msgEveryMs == 0) {
        final i = msgAt.length;
        msgAt.add(w.now);
        w.a.send(
            bytes(40, i)
              ..[0] = i & 0xff
              ..[1] = (i >> 8) & 0xff
              ..[2] = i >> 16,
            w.now);
      }
      if (w.now >= _next) {
        final q = w.a.fastBacklog(0, w.now) + 1;
        backlogMax = max(backlogMax, q);
        final hz = rate.hz;
        rate.sample(q, w.now);
        if (rate.hz != hz) changes.add((w.now, rate.hz));
        final i = shotAt.length;
        shotAt.add(w.now);
        w.a.sendFast(bytes(180, i)
          ..[0] = 0
          ..[1] = i & 0xff
          ..[2] = (i >> 8) & 0xff);
        _next += 1000 / rate.hz;
      }
      w.run(1);
    }
  }

  /// Độ trễ từng lời nhắn tin cậy đã tới (gửi tới lúc giao).
  List<double> msgDelays() => [
        for (var j = 0; j < w.bGot.length; j++)
          w.bGotAt[j] - msgAt[w.bGot[j][0] | (w.bGot[j][1] << 8) | (w.bGot[j][2] << 16)],
      ];

  /// Tuổi từng ảnh đã tới (giao `sendFast` tới lúc ghép đủ bên kia).
  List<double> shotAges() => [
        for (var j = 0; j < w.bFast.length; j++) w.bFastAt[j] - shotAt[w.bFast[j][1] | (w.bFast[j][2] << 8)],
      ];
}

bool _eq(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
