// test/link_timing_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/game/versus.dart';
import 'package:one_blade/net/link_timing.dart';

void main() {
  test('độ trễ khứ hồi: trung bình trượt, nửa độ trễ, có trần', () {
    final m = LatencyMeter();
    expect(m.rtt, 0);
    expect(m.halfRtt, 0);
    m.add(100);
    expect(m.rtt, 100);
    m.add(200);
    expect(m.rtt, 125); // 100 · 0,75 + 200 · 0,25
    expect(m.halfRtt, 62.5);
    expect(m.samples, 2);
    m.add(5000);
    expect(m.halfRtt, LatencyMeter.maxHalf);
  });

  test('giữ thao tác: chỉ nhả khi đã giữ đủ, đúng thứ tự', () {
    final d = InputDelay();
    const a = RingTouch(TouchKind.down, 1, 0, 0), b = RingTouch(TouchKind.up, 1, 0, 0);
    d.push(a, 0);
    d.push(b, 30);
    expect(d.due(40, 50), isEmpty);
    expect(d.due(50, 50), [a]);
    expect(d.due(79, 50), isEmpty);
    expect(d.due(80, 50), [b]);
    // độ trễ 0: nhả ngay
    d.push(a, 100);
    expect(d.due(100, 0), [a]);
  });

  test('canh mất kết nối: quá 3 giây không nghe gì là mất', () {
    final w = LinkWatch()..seen(1000);
    expect(w.expired(3999), isFalse);
    expect(w.expired(4001), isTrue);
    w.seen(4001);
    expect(w.expired(5000), isFalse);
  });

  test('lọc số thứ tự: gói cũ hay trùng thì bỏ', () {
    final f = SeqFilter();
    expect(f.fresh(0), isTrue);
    expect(f.fresh(0), isFalse);
    expect(f.fresh(3), isTrue);
    expect(f.fresh(2), isFalse);
    expect(f.fresh(4), isTrue);
  });

  test('canh mất kết nối: chưa nghe gì thì tính từ lần hỏi đầu; đúng 3 giây chưa mất', () {
    final w = LinkWatch();
    expect(w.expired(50000), isFalse);
    expect(w.expired(52999), isFalse);
    expect(w.expired(53001), isTrue);
    final v = LinkWatch()..seen(1000);
    expect(v.expired(4000), isFalse);
  });

  test('lọc số thứ tự: reset cho trận mới đếm lại từ đầu', () {
    final f = SeqFilter();
    expect(f.fresh(10), isTrue);
    f.reset();
    expect(f.fresh(0), isTrue);
    expect(f.fresh(0), isFalse);
  });

  group('nhịp ảnh BLE (spec Bluetooth mục 4)', () {
    test('mặc định 30; hàng chờ dồn quá 2 ảnh thì hạ 20', () {
      final r = ShotRate();
      expect(r.hz, 30);
      r.sample(1, 0);
      r.sample(2, 33);
      expect(r.hz, 30, reason: 'dồn 2 ảnh chưa phải quá 2');
      r.sample(3, 66);
      expect(r.hz, 20);
    });

    test('thông thoáng lại đủ 5 giây thì nâng về 30; chưa đủ thì giữ 20', () {
      final r = ShotRate()..sample(3, 0);
      r.sample(1, 100);
      r.sample(1, 5099);
      expect(r.hz, 20);
      r.sample(1, 5100);
      expect(r.hz, 30);
    });

    test('đang chờ nâng mà dồn lại thì tính lại từ đầu; dồn 2 ảnh không tính là thông thoáng', () {
      final r = ShotRate()..sample(3, 0);
      r.sample(1, 1000);
      r.sample(3, 4000);
      r.sample(1, 5500);
      r.sample(1, 9000);
      expect(r.hz, 20);
      r.sample(2, 9500);
      r.sample(1, 10000);
      r.sample(1, 14999);
      expect(r.hz, 20);
      r.sample(1, 15000);
      expect(r.hz, 30);
    });

    test('bập bênh: vừa nâng chưa tới 10 giây đã hạ lại thì thời gian chờ nâng gấp đôi, trần 60 giây', () {
      final r = ShotRate()..sample(3, 0);
      var t = 0.0;
      for (final need in [5000.0, 10000, 20000, 40000, 60000, 60000]) {
        expect(r.clearNeedMs, need);
        r.sample(1, t + 1);
        r.sample(1, t + need);
        expect(r.hz, 20, reason: 'chưa đủ ${need + 1} ms');
        r.sample(1, t + need + 1);
        expect(r.hz, 30);
        t += need + 1 + ShotRate.reboundMs - 1;
        r.sample(3, t);
        expect(r.hz, 20);
      }
    });

    test('hạ lại sau 10 giây kể từ lúc nâng: không phạt; giữ 30 yên 60 giây thì thôi phạt', () {
      final r = ShotRate()..sample(3, 0);
      r.sample(1, 1);
      r.sample(1, 5001);
      r.sample(3, 6000);
      expect(r.clearNeedMs, 10000);
      r.sample(1, 6001);
      r.sample(1, 16001);
      expect(r.hz, 30);
      r.sample(3, 16001 + ShotRate.reboundMs);
      expect((r.hz, r.clearNeedMs), (20, 10000), reason: 'hạ sau đủ 10 giây: không gấp đôi');
      r.sample(1, 30000);
      r.sample(1, 40000);
      expect(r.hz, 30);
      r.sample(1, 40000 + ShotRate.stableMs - 1);
      expect(r.clearNeedMs, 10000);
      r.sample(1, 40000 + ShotRate.stableMs);
      expect(r.clearNeedMs, ShotRate.clearMs);
    });
  });
}
