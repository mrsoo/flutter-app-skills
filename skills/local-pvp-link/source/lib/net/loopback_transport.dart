// lib/net/loopback_transport.dart
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'protocol.dart';
import 'transport.dart';

/// Mạng giả trong bộ nhớ cho test: mọi gói tới sau [latencyMs] (giờ [now] do test đẩy, gọi [flush] để giao), gói nhanh
/// rơi với xác suất [loss]; [cut] cắt hẳn mạng. [auto]: giao ngay ở microtask kế (test giao diện, trễ 0).
class LoopbackNet {
  LoopbackNet({this.latencyMs = 0, this.loss = 0, int seed = 1, this.auto = false}) : _rnd = math.Random(seed);

  final double latencyMs, loss;
  final bool auto;
  final math.Random _rnd;
  double now = 0;
  bool cut = false;
  final _queue = <(double, void Function())>[];
  final _transports = <LoopbackTransport>[];
  int _ports = 0;

  void _post(void Function() f, {bool fast = false}) {
    if (cut) return;
    if (fast && loss > 0 && _rnd.nextDouble() < loss) return;
    _queue.add((now + latencyMs, f));
    if (auto) scheduleMicrotask(flush);
  }

  /// Giao mọi gói đã tới hạn, theo thứ tự gửi.
  void flush() {
    while (_queue.isNotEmpty && _queue.first.$1 <= now) {
      _queue.removeAt(0).$2();
    }
  }

  /// Hai đầu một kết nối.
  (LoopbackLink, LoopbackLink) pair() {
    final a = LoopbackLink._(this), b = LoopbackLink._(this);
    a._peer = b;
    b._peer = a;
    return (a, b);
  }

  void _announce() {
    for (final t in _transports) {
      if (!t._on) continue;
      t._peers.add([
        for (final o in _transports)
          if (!identical(o, t) && o._on && o._me != null) Peer(o._me!, 'loop:${o._port}', now),
      ]);
    }
  }
}

class LoopbackLink with LinkInbox implements MatchLink {
  LoopbackLink._(this._net);

  final LoopbackNet _net;
  late LoopbackLink _peer;
  final _done = Completer<void>();

  @override
  int get udpPort => 0;

  @override
  bool get closed => _done.isCompleted;

  @override
  Future<void> get done => _done.future;

  @override
  void send(NetMsg m) {
    if (closed) return;
    // đi qua bộ mã JSON như trên mạng thật
    sendRaw(jsonDecode(jsonEncode(m.toJson())));
  }

  /// Gửi nguyên dữ liệu JSON thô (test dùng để giả lời nhắn hỏng).
  @visibleForTesting
  void sendRaw(Object? j) {
    if (closed) return;
    _net._post(() {
      if (_peer.closed) return;
      final m2 = NetMsg.tryFromJson(j); // dữ liệu từ đường truyền: chỉ dùng bản giải an toàn
      if (m2 != null) _peer.deliverMessage(m2);
    });
  }

  @override
  void sendFast(Uint8List bytes) {
    if (closed) return;
    final copy = Uint8List.fromList(bytes);
    _net._post(() {
      if (!_peer.closed) _peer.deliverDatagram(copy);
    }, fast: true);
  }

  @override
  Future<void> close() async {
    if (closed) return;
    _done.complete();
    _net._post(() {
      if (!_peer.closed) _peer._done.complete();
    });
  }
}

/// Sảnh giả: mọi [LoopbackTransport] cùng một [LoopbackNet] thấy nhau như cùng Wi-Fi.
class LoopbackTransport implements MatchTransport {
  LoopbackTransport(this.net) : _port = ++net._ports {
    net._transports.add(this);
  }

  final LoopbackNet net;
  final int _port;
  Presence? _me;
  bool _on = false;
  final _peers = StreamController<List<Peer>>.broadcast();
  final _incoming = StreamController<MatchLink>.broadcast();

  @override
  Stream<List<Peer>> get peers => _peers.stream;

  @override
  Stream<MatchLink> get incoming => _incoming.stream;

  @override
  Future<void> start(Presence me) async {
    _me = me.copyWith(port: _port);
    _on = true;
    net._announce();
  }

  @override
  void update(Presence me) {
    _me = me.copyWith(port: _port);
    net._announce();
  }

  @override
  Future<MatchLink> connect(Peer p) async {
    final other = net._transports.firstWhere(
      (t) => t._on && 'loop:${t._port}' == p.address,
      orElse: () => throw StateError('LoopbackTransport.connect: không có máy nào ở ${p.address}'),
    );
    final (mine, theirs) = net.pair();
    other._incoming.add(theirs);
    return mine;
  }

  @override
  Future<void> stop() async {
    _on = false;
    _peers.add(const []);
    net._announce();
  }
}
