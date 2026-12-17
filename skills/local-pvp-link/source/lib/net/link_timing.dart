// lib/net/link_timing.dart
import 'dart:math' as math;

import '../game/versus.dart';

/// Độ trễ khứ hồi đo bằng ping mỗi giây (spec giao hữu, mục 3.3), trung bình trượt (mẫu mới nặng một phần tư). Nửa độ
/// trễ có trần [maxHalf]: mạng xấu bất thường thì chủ phòng không bị giữ thao tác quá lâu (trận vẫn chơi được, chỉ lệch).
class LatencyMeter {
  static const maxHalf = 150.0;

  double? _rtt;
  int _n = 0;

  void add(double rttMs) {
    final r = _rtt;
    _rtt = r == null ? rttMs : r * .75 + rttMs * .25;
    _n++;
  }

  double get rtt => _rtt ?? 0;
  double get halfRtt => math.min(maxHalf, rtt / 2);
  int get samples => _n;
}

/// Hàng giữ thao tác của chủ phòng: mỗi thao tác chỉ có hiệu lực sau khi đã giữ đủ độ trễ (nửa độ trễ khứ hồi).
class InputDelay {
  final _q = <(double, RingTouch)>[];

  void push(RingTouch t, double now) => _q.add((now, t));

  /// Bỏ mọi thao tác đang giữ (thôi nối trận).
  void clear() => _q.clear();

  /// Các thao tác đã giữ đủ [delayMs] tính tới [now], đúng thứ tự.
  List<RingTouch> due(double now, double delayMs) {
    final out = <RingTouch>[];
    while (_q.isNotEmpty && now - _q.first.$1 >= delayMs) {
      out.add(_q.removeAt(0).$2);
    }
    return out;
  }
}

/// Canh mất kết nối: không nghe gói nào quá [timeoutMs] (3 giây, spec giao hữu mục 2.8) là mất.
class LinkWatch {
  LinkWatch({this.timeoutMs = 3000});

  final double timeoutMs;
  double? _last;

  void seen(double now) => _last = now;

  /// Chưa từng nghe gì thì tính từ lần hỏi đầu tiên (đồng hồ không phải bắt đầu từ 0), không báo mất ngay.
  bool expired(double now) {
    final l = _last ??= now;
    return now - l > timeoutMs;
  }
}

/// Bỏ gói cũ đến muộn hay gói trùng (thao tác gửi kèm lặp lại): chỉ nhận số thứ tự lớn hơn mọi số đã nhận.
class SeqFilter {
  int _last = -1;

  bool fresh(int seq) {
    if (seq <= _last) return false;
    _last = seq;
    return true;
  }

  /// Trận mới trên cùng kết nối: số thứ tự đếm lại từ đầu.
  void reset() => _last = -1;
}

/// Nhịp ảnh chụp đường truyền cho phép (spec Bluetooth, mục 4): mặc định 30 ảnh mỗi giây; lúc giao một ảnh mà hàng
/// chờ gửi đã dồn quá [maxQueued] ảnh (tính cả ảnh mới) thì hạ [slowHz]; thông thoáng lại (mỗi lần giao, hàng chờ chỉ
/// còn ảnh mới) đủ thời gian chờ nâng ([clearNeedMs], gốc [clearMs]) thì nâng về [fastHz]. Dồn đúng 2 ảnh: không hạ,
/// cũng không tính là thông thoáng.
///
/// Chống bập bênh (dây chỉ chở được giữa 20 và 30 ảnh mỗi giây): vừa nâng chưa tới [reboundMs] đã phải hạ lại thì thời
/// gian chờ nâng gấp đôi (5 → 10 → 20 giây..., trần [maxClearMs]); giữ 30 yên được [stableMs] thì về lại [clearMs].
///
/// Hàng chờ do người gọi đo. Trên BLE không lấy được từ thư viện: Apple ghi không chờ phản hồi xong ngay, hàng chờ nằm
/// trong CoreBluetooth, Dart không thấy (bản thử Task 1). Nên BLE đếm bằng báo nhận gói nhanh của chính mình:
/// `BleChannel.fastBacklog` (ảnh chờ trong Dart chưa bắt đầu ra dây, cộng ảnh dồn trong radio đo qua khứ hồi), cộng 1
/// cho ảnh sắp giao, lấy mẫu ngay trước `sendFast` ảnh đó.
class ShotRate {
  static const fastHz = 30, slowHz = 20, maxQueued = 2;
  static const double clearMs = 5000, reboundMs = 10000, maxClearMs = 60000, stableMs = 60000;

  int _hz = fastHz;
  double? _clearSince, _raisedAt;
  double _clearNeed = clearMs;

  int get hz => _hz;

  /// Thời gian thông thoáng cần có để nâng về 30 (gấp đôi mỗi lần bập bênh).
  double get clearNeedMs => _clearNeed;

  /// Lúc giao một ảnh: [queued] là số ảnh trong hàng chờ gửi, tính cả ảnh đang giao.
  void sample(int queued, double now) {
    final up = _raisedAt;
    if (up != null && now - up >= stableMs) {
      // giữ 30 yên đủ lâu: thôi phạt
      _clearNeed = clearMs;
      _raisedAt = null;
    }
    if (queued > maxQueued) {
      if (_hz == fastHz) {
        final r = _raisedAt;
        if (r != null && now - r < reboundMs) _clearNeed = math.min(_clearNeed * 2, maxClearMs);
        _raisedAt = null;
      }
      _hz = slowHz;
      _clearSince = null;
    } else if (queued <= 1) {
      final since = _clearSince ??= now;
      if (_hz == slowHz && now - since >= _clearNeed) {
        _hz = fastHz;
        _raisedAt = now;
      }
    } else {
      _clearSince = null;
    }
  }
}
