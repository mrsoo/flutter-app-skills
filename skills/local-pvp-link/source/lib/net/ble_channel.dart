// lib/net/ble_channel.dart
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'ble_frame.dart';

/// Một lời nhắn tin cậy đang bay: các khung, lúc xếp lần đầu, lúc khung cuối ra dây gần nhất, số khung còn chờ ra dây.
class _Out {
  _Out(this.frames, this.first);

  final List<Uint8List> frames;
  final double first;
  double? sentAt;
  int queued = 0;
}

/// Một gói nhanh chờ gửi: loại (byte đầu), dữ liệu; chia khung lúc bắt đầu ra dây (số thứ tự gói nhanh tăng theo thứ
/// tự ra dây), rồi lấy dần từng khung.
class _Fast {
  _Fast(this.kind, this.data);

  final int kind;
  Uint8List data;
  int seq = 0;
  List<Uint8List>? frames;
  int next = 0;

  bool get started => frames != null;
}

/// Lớp tin cậy trên một đường BLE (spec Bluetooth, mục 4), thuần Dart, giờ do người gọi đưa vào:
/// - Lời nhắn tin cậy ([send]): đánh số 16 bit vòng, chia khung vừa [maxFrame]; đầu kia báo đã nhận số lớn nhất đã
///   giao đúng thứ tự; khung cuối ra dây quá [resendMs] (radio dồn thì [resendRtts] lần khứ hồi) mà chưa được báo nhận
///   thì gửi lại cả lời nhắn; xếp quá [lostMs] mà chưa được báo nhận là mất kết nối. Bên nhận giao đúng thứ tự, bỏ
///   bản trùng (vẫn báo nhận lại).
/// - Gói nhanh ([sendFast]): không gửi lại. Gói cùng loại (byte đầu, ví dụ ảnh chụp) mới đè gói cũ chưa bắt đầu ra
///   dây; gói đang ra dây dở thì gửi cho xong (bỏ dở là phí cả gói). Bên nhận thiếu mảnh thì bỏ cả gói.
/// - Đếm hàng chờ gói nhanh ([fastBacklog]): Apple ghi không chờ phản hồi xong ngay, hàng chờ nằm trong CoreBluetooth
///   nên Dart không thấy (bản thử Task 1). Bên nhận báo số gói nhanh mới nhất ghép đủ (2 byte, gộp vào khung báo
///   nhận); bên gửi giữ danh sách gói đã giao radio chưa được báo, đo khứ hồi gói được báo ([fastRtt]) so với khứ
///   hồi nền của dây ([fastBaseRtt]). Báo nhận này chỉ để đo, không gửi lại gì.
/// - Hạn mức gói nhanh trong radio: mỗi loại, hàng chờ ước trong radio đủ [fastBudget] gói, hay số gói đã giao chưa
///   được báo nhận đủ [fastFlightCap], thì gói mới chờ trong Dart (gói mới hơn đè), không dồn vào radio. Lời nhắn tin
///   cậy không bị hạn mức này chặn.
/// Người gọi lấy khung ra dây bằng [take] mỗi khi dây rảnh (báo nhận đi trước, rồi hai làn xen nhau từng khung), đưa
/// khung nhận vào [receive], gọi [tick] đều (gửi lại, canh mất, quên gói nhanh quá cũ).
class BleChannel {
  BleChannel(
      {required this.maxFrame,
      required this.onMessage,
      required this.onFast,
      required this.onClosed,
      int firstSeq = 0})
    : _nextSeq = firstSeq & 0xffff,
      _delivered = (firstSeq - 1) & 0xffff;

  static const double resendMs = 200, lostMs = 3000;

  /// Chờ gửi lại: [resendMs] (spec), nhưng radio đang giữ hàng chờ ẩn (khứ hồi gói nhanh đo được dài) thì chờ tới
  /// chừng này lần khứ hồi: gửi lại sớm hơn khứ hồi chỉ chất thêm bản trùng vào hàng chờ trong radio.
  static const double resendRtts = 2;

  /// Số lời nhắn chưa được báo nhận tối đa cùng bay; lời nhắn sau chờ.
  static const window = 32;

  /// Khứ hồi hiện tại ([fastRtt]) là số nhỏ nhất của chừng này mẫu gần nhất (chừng 0,2 giây ở 30 ảnh): một ảnh lắc
  /// chậm không tính là dồn; radio dồn thì mọi ảnh cùng chậm.
  static const rttSamples = 6;

  /// Khứ hồi nền ([fastBaseRtt]) là số nhỏ nhất trong khung giờ này và khung trước: dây đổi nhịp (khoảng nối dài
  /// hơn, máy khác) thì sau tối đa hai khung nền theo kịp, không bị ghim 20 ảnh.
  static const double baseWindowMs = 5000;

  /// Khứ hồi hiện tại trên nền dưới mức này thì chưa tính là dồn (lắc còn lại sau khi lấy số nhỏ nhất).
  static const double fastSlackMs = 20;

  /// Gói đã giao radio quá khứ hồi nền cộng chừng này mà chưa được báo nhận là kẹt (đầu kia im, hay radio nghẽn hẳn
  /// nên không có số đo mới). Ảnh mất không tới mức này: ảnh sau được báo nhận thì gỡ cả ảnh mất; phải mất liền chừng
  /// mười ảnh mới có hai ảnh kẹt (dây giả rơi 10% khung, ảnh hai khung: 250 ms còn hạ nhịp nhầm, 400 ms thì không).
  static const double fastStallMs = 400;

  /// Gói nhanh đã giao radio quá chừng này thì quên (không đếm mãi, chừng 30 ảnh là trần).
  static const double fastForgetMs = 1000;

  /// Mẫu khứ hồi cũ quá chừng này thì bỏ: qua cơn nghẽn mà gói nhanh thôi gửi, khứ hồi cũ không giữ chờ gửi lại cao
  /// mãi, cũng không tính hàng chờ theo số đo đã cũ.
  static const double rttForgetMs = 1000;

  /// Hạn mức hàng chờ trong radio, mỗi loại: hàng chờ ước (gói giao trong D ms vừa qua, D là khứ hồi vượt nền, như
  /// [fastBacklog]) đủ chừng này gói thì gói mới chờ trong Dart. Lời nhắn tin cậy đứng sau tối đa chừng ấy gói, độ trễ
  /// ảnh có trần. Hạn mức đặt trên hàng chờ, không trên số gói đang bay: dây lành ở 30 ảnh mỗi giây vốn có 2–5 gói đang
  /// bay (bản thử Task 1: trung bình 2,1, lớn nhất 4–5), dây khứ hồi dài hay lắc nhiều còn hơn, mà không có hàng chờ.
  static const fastBudget = 3;

  /// Trần số gói mỗi loại đã giao radio chưa được báo nhận: chặn lúc radio vừa nghẽn mà số đo khứ hồi chưa kịp lên
  /// (lấy số nhỏ nhất vài mẫu nên chậm vài nhịp). Đầu kia im quá nền cộng [fastStallMs] (không báo nhận gói nhanh nào)
  /// thì gói giao quá mức đó thôi tính vào trần: không kẹt hẳn khi các gói trong trần đều mất.
  static const fastFlightCap = 8;

  /// Trần khứ hồi nền: dây ngồi lâu ở mức chậm (radio dồn suốt hai khung nền) không kéo nền lên theo, không nuốt mất
  /// hàng chờ thật. Bản thử Task 1 khứ hồi p99 83–122 ms; số này phải kiểm lại trên máy ở Task 10.
  static const double maxBaseRttMs = 120;

  /// Byte tối đa một khung (một lần ghi hay báo); MTU đổi thì đặt lại, gói chia sau đó theo cỡ mới.
  int maxFrame;
  final void Function(Uint8List data) onMessage, onFast;

  /// Đầu kia chào đóng ([lost] false) hay gửi lại quá [lostMs] ([lost] true); gọi một lần.
  final void Function(bool lost) onClosed;

  int _nextSeq, _delivered, _fastSeq = 0;
  int? _fastGot;
  final _rtts = Queue<({double rtt, double at})>();
  double? _baseCur, _basePrev, _baseFrom;
  bool _closed = false, _ackDue = false, _fastAckDue = false, _lastRel = false;
  double _now = 0; // giờ của lần gọi gần nhất có giờ (cho [hasOutgoing])
  double? _fastAckAt; // lần gần nhất báo nhận gói nhanh tiến lên (số mới hơn)
  int? _fastAcked; // số gói nhanh lớn nhất đã được báo nhận
  final _flight = <int, _Out>{}; // map literal giữ thứ tự chèn (cũ trước)
  final _waiting = Queue<Uint8List>();
  final _rel = Queue<(int, Uint8List)>();
  final _fast = <_Fast>[];
  final _handed = Queue<({int seq, int kind, double at})>();
  final _in = <int, BleParts>{};
  final _ready = <int, Uint8List>{};
  final _fastIn = FastAssembler();

  bool get closed => _closed;

  /// Còn khung ra dây được ngay (gói nhanh bị hạn mức chặn không tính; tính theo giờ của lần gọi gần nhất).
  bool get hasOutgoing => _ackDue || _fastAckDue || _rel.isNotEmpty || _nextFast(_now) != null;

  /// Mọi lời nhắn đã được báo nhận và không còn gì chờ ra dây.
  bool get settled => _flight.isEmpty && _waiting.isEmpty && !hasOutgoing;

  /// Số gói nhanh loại [kind] đang chờ hay đang ra dây dở (chỉ phần Dart thấy).
  int pendingFast(int kind) => _fast.where((f) => f.kind == kind).length;

  /// Số mảnh lời nhắn đang ghép dở (cho test: không rò).
  @visibleForTesting
  int get partials => _in.length;

  /// Khứ hồi gói nhanh hiện tại (giao radio tới lúc nghe báo nhận; nhỏ nhất [rttSamples] mẫu gần nhất), null khi
  /// chưa có.
  double? get fastRtt {
    double? m;
    for (final r in _rtts) {
      if (_now - r.at > rttForgetMs) continue;
      if (m == null || r.rtt < m) m = r.rtt;
    }
    return m;
  }

  /// Khứ hồi nền của dây (nhỏ nhất trong khung [baseWindowMs] này và khung trước, có trần [maxBaseRttMs]), null khi
  /// chưa có.
  double? get fastBaseRtt {
    final c = _baseCur, p = _basePrev;
    final b = c == null ? p : (p == null ? c : math.min(c, p));
    return b == null ? null : math.min(b, maxBaseRttMs);
  }

  /// Gói chờ trong radio chừng này ms (khứ hồi hiện tại vượt nền quá [fastSlackMs]); âm hay 0 là radio thông.
  double get _late {
    final rtt = fastRtt;
    return rtt == null ? 0 : rtt - (fastBaseRtt ?? 0) - fastSlackMs;
  }

  /// Loại [kind] còn hạn mức bắt đầu gói mới lúc [now]: hàng chờ ước dưới [fastBudget], số gói đang bay dưới
  /// [fastFlightCap].
  bool _canStart(int kind, double now) {
    final late = _late, stall = (fastBaseRtt ?? 0) + fastStallMs;
    final ack = _fastAckAt;
    final silent = ack == null || now - ack >= stall;
    var queued = 0, flying = 0;
    for (final h in _handed) {
      if (h.kind != kind) continue;
      final age = now - h.at;
      if (age < late) queued++;
      if (!silent || age < stall) flying++;
    }
    return queued < fastBudget && flying < fastFlightCap;
  }

  /// Gói nhanh ra dây kế tiếp: gói đang ra dây dở (gửi cho xong), không thì gói đầu tiên mà loại của nó còn hạn mức.
  _Fast? _nextFast(double now) {
    for (final p in _fast) {
      if (p.started) return p;
    }
    for (final p in _fast) {
      if (_canStart(p.kind, now)) return p;
    }
    return null;
  }

  /// Hàng chờ gói nhanh loại [kind] lúc [now], cho `ShotRate.sample`. Người gọi lấy mẫu ngay trước `sendFast` gói
  /// mới cùng loại, cộng 1 cho gói mới đó: `rate.sample(ch.fastBacklog(kind, now) + 1, now)`. Gồm:
  /// - gói chờ trong Dart chưa bắt đầu ra dây (gói đang ghi dở không tính: nó đã rời hàng chờ; với gói mới đè gói cũ
  ///   thì tối đa 1);
  /// - cộng gói dồn trong radio, Dart không thấy. Khứ hồi hiện tại vượt nền quá [fastSlackMs] chừng D ms là gói chờ
  ///   trong radio chừng D ms, nên gói đã giao trong D ms vừa qua còn nằm trong hàng chờ: đếm các gói đó. Ảnh mất
  ///   không làm khứ hồi tăng (chỉ đo gói tới), nên dây rơi gói không bị tính là dồn;
  /// - radio im hẳn (không có số đo mới): đếm gói giao quá nền cộng [fastStallMs] chưa được báo; lấy số lớn hơn.
  int fastBacklog(int kind, double now) {
    _now = now;
    final base = fastBaseRtt ?? 0, late = _late;
    var recent = 0, stuck = 0;
    for (final h in _handed) {
      if (h.kind != kind) continue;
      final age = now - h.at;
      if (age < late) recent++;
      if (age >= base + fastStallMs) stuck++;
    }
    final waiting = _fast.where((f) => f.kind == kind && !f.started).length;
    return waiting + math.max(recent, stuck);
  }

  /// Khung chào đóng (gửi thẳng ra dây lúc đóng kết nối).
  static Uint8List closeFrame() => BleFrame(BleKind.close, 0, 0, 0, Uint8List(0)).encode();

  void send(Uint8List data, double now) {
    if (_closed) return;
    _now = now;
    _waiting.add(data);
    _admit(now);
  }

  void _admit(double now) {
    while (_waiting.isNotEmpty && _flight.length < window) {
      final data = _waiting.removeFirst();
      final frames = splitFrames(BleKind.reliable, _nextSeq, data, maxFrame);
      if (frames == null) {
        debugPrint('BleChannel: message too large (${data.length} B), dropped');
        continue;
      }
      final o = _flight[_nextSeq] = _Out(frames, now);
      _queue(_nextSeq, o);
      _nextSeq = (_nextSeq + 1) & 0xffff;
    }
  }

  void _queue(int seq, _Out o) {
    for (final f in o.frames) {
      _rel.add((seq, f));
    }
    o.queued = o.frames.length;
  }

  void sendFast(Uint8List data) {
    if (_closed || data.isEmpty) return;
    if (data.length > maxPayload(maxFrame) * kBleMaxParts) {
      debugPrint('BleChannel: fast packet too large (${data.length} B), dropped');
      return;
    }
    final i = _fast.indexWhere((f) => f.kind == data[0] && !f.started);
    if (i >= 0) {
      _fast[i].data = data;
    } else {
      _fast.add(_Fast(data[0], data));
    }
  }

  /// Khung kế ra dây, hay null khi không còn gì.
  Uint8List? take(double now) {
    if (_closed) return null;
    _now = now;
    if (_ackDue || _fastAckDue) {
      _ackDue = _fastAckDue = false;
      // báo nhận gộp: số lời nhắn lớn nhất đã giao đúng thứ tự, kèm số gói nhanh mới nhất ghép đủ (nếu đã có)
      final g = _fastGot;
      final data = g == null ? Uint8List(0) : Uint8List.fromList([g & 0xff, g >> 8]);
      return BleFrame(BleKind.ack, _delivered, 0, 0, data).encode();
    }
    // khung của lời nhắn đã được báo nhận (gửi lại xếp trước khi báo nhận tới): bỏ
    while (_rel.isNotEmpty && !_flight.containsKey(_rel.first.$1)) {
      _rel.removeFirst();
    }
    final p = _nextFast(now);
    final rel = _rel.isNotEmpty, fast = p != null;
    if (rel && (!fast || !_lastRel)) {
      _lastRel = true;
      final (seq, f) = _rel.removeFirst();
      final o = _flight[seq]!;
      if (--o.queued == 0) o.sentAt = now;
      return f;
    }
    if (p == null) return null;
    _lastRel = false;
    var frames = p.frames;
    if (frames == null) {
      p.seq = _fastSeq;
      frames = p.frames = splitFrames(BleKind.fast, _fastSeq, p.data, maxFrame);
      _fastSeq = (_fastSeq + 1) & 0xffff;
      if (frames == null) {
        _fast.remove(p);
        return take(now);
      }
    }
    final f = frames[p.next++];
    if (p.next == frames.length) {
      _fast.remove(p);
      _handed.add((seq: p.seq, kind: p.kind, at: now));
    }
    return f;
  }

  /// Một khung nhận từ dây (ai trong tầm cũng ghi được: chỉ dùng bản giải an toàn).
  void receive(Uint8List bytes, double now) {
    if (_closed) return;
    _now = now;
    final f = BleFrame.tryDecode(bytes);
    if (f == null) return;
    switch (f.kind) {
      case BleKind.ack:
        _flight.removeWhere((seq, _) => !seqAfter(seq, f.seq));
        // khung gửi lại của lời nhắn đã được báo nhận: bỏ ngay (để [hasOutgoing] đúng)
        _rel.removeWhere((e) => !_flight.containsKey(e.$1));
        if (f.data.length >= 2) _onFastAck(f.data[0] | (f.data[1] << 8), now);
        _admit(now);
      case BleKind.close:
        _close(false);
      case BleKind.fast:
        if (_fastIn.add(f) case final d?) {
          _fastGot = f.seq;
          _fastAckDue = true;
          onFast(d);
        }
      case BleKind.reliable:
        _onReliable(f);
    }
  }

  /// Đầu kia đã ghép đủ gói nhanh số [seq] lúc [now]: đo khứ hồi gói đó; gói đó và mọi gói trước nó (tới rồi, mất,
  /// hay bị đè) thôi đếm.
  void _onFastAck(int seq, double now) {
    final last = _fastAcked;
    // chỉ báo nhận tiến lên mới tính là đầu kia còn nghe (bản trùng, báo nhận cũ tới muộn thì không)
    if (last == null || seqAfter(seq, last)) {
      _fastAcked = seq;
      _fastAckAt = now;
    }
    while (_handed.isNotEmpty && !seqAfter(_handed.first.seq, seq)) {
      final h = _handed.removeFirst();
      if (h.seq == seq) _sampleRtt(now - h.at, now);
    }
  }

  void _sampleRtt(double rtt, double now) {
    _rtts.add((rtt: rtt, at: now));
    if (_rtts.length > rttSamples) _rtts.removeFirst();
    final from = _baseFrom ??= now;
    if (now - from >= baseWindowMs) {
      _basePrev = _baseCur;
      _baseCur = null;
      _baseFrom = now;
    }
    final c = _baseCur;
    _baseCur = c == null ? rtt : math.min(c, rtt);
  }

  void _onReliable(BleFrame f) {
    _ackDue = true;
    final ahead = (f.seq - _delivered) & 0xffff;
    // đã giao (bản trùng) hay ngoài cửa sổ: chỉ báo nhận lại
    if (ahead == 0 || ahead > window) return;
    // đã ghép đủ, đang chờ lời nhắn trước: bản gửi lại bỏ (không mở lại mảnh ghép dở)
    if (_ready.containsKey(f.seq)) return;
    var parts = _in[f.seq];
    // mảnh khai tổng số khác mảnh đang ghép (mảnh rác, mảnh cũ): ghép lại từ đầu theo mảnh mới, không kẹt
    if (parts == null || parts.parts != f.parts) parts = _in[f.seq] = BleParts(f.parts);
    final data = parts.add(f);
    if (data == null) return;
    _in.remove(f.seq);
    _ready[f.seq] = data;
    for (var next = (_delivered + 1) & 0xffff; _ready.containsKey(next); next = (next + 1) & 0xffff) {
      _delivered = next;
      _in.remove(next);
      onMessage(_ready.remove(next)!);
      if (_closed) return;
    }
  }

  /// Gửi lại lời nhắn quá [resendMs] (hay [resendRtts] lần khứ hồi gói nhanh, lấy số lớn hơn, trần [lostMs] / 4) chưa
  /// được báo nhận; quá [lostMs] là mất kết nối; quên gói nhanh quá [fastForgetMs].
  void tick(double now) {
    if (_closed) return;
    _now = now;
    // có trần lostMs / 4: radio dồn nặng vẫn gửi lại kịp vài lần trước khi tính là mất
    final resendAfter = math.min(math.max(resendMs, resendRtts * (fastRtt ?? 0)), lostMs / 4);
    while (_handed.isNotEmpty && now - _handed.first.at > fastForgetMs) {
      _handed.removeFirst();
    }
    for (final MapEntry(key: seq, value: o) in _flight.entries) {
      if (now - o.first >= lostMs) {
        _close(true);
        return;
      }
      final at = o.sentAt;
      if (o.queued == 0 && at != null && now - at >= resendAfter) {
        o.sentAt = null;
        _queue(seq, o);
      }
    }
  }

  /// Thôi hẳn (đóng từ phía mình): không gửi, không nhận, không báo [onClosed].
  void shut() => _closed = true;

  void _close(bool lost) {
    if (_closed) return;
    _closed = true;
    onClosed(lost);
  }
}
