// lib/net/manual_discovery.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'net_route.dart';
import 'protocol.dart';
import 'room_code.dart';
import 'transport.dart';

/// Cổng UDP cố định của mã phòng: ai cũng nghe ở cổng này nên mã chỉ cần mang địa chỉ.
const kRoomPort = 41753;

/// Dò người bằng mã phòng (spec Wi-Fi bị chặn dò tìm, mục B), cho mạng lọc multicast (mDNS) mà vẫn cho unicast: mỗi
/// máy nghe UDP ở [port]; máy nhập mã gửi gói `who` kèm gói hiện diện của mình tới địa chỉ của mã, máy kia ghi người
/// hỏi rồi đáp `here` kèm gói hiện diện của nó. Máy nhập mã hỏi lại mỗi [every]; ai im quá [ttl] thì bỏ. Hai máy đều
/// thấy nhau trong sảnh như người dò bằng Bonjour, thách đấu y như cũ (nối TCP theo cổng trong gói hiện diện).
class ManualDiscovery implements PeerDiscovery {
  ManualDiscovery(
      {this.port = kRoomPort,
      int? peerPort,
      Future<InternetAddress?> Function()? local,
      this.every = const Duration(seconds: 2),
      this.ttl = const Duration(seconds: 6),
      this.maxPeers = 8})
      : peerPort = peerPort ?? port,
        _local = local ?? wifiAddress;

  /// Cổng nghe của máy này (0: cổng tự chọn, cho test); cổng nghe của máy kia (gửi `who` tới đây).
  final int port, peerPort;
  final Duration every, ttl;

  /// Số người tối đa ghi qua mã (gói `who` ai trong mạng cũng gửi được).
  final int maxPeers;

  final Future<InternetAddress?> Function() _local;
  final _code = ValueNotifier<String?>(null);
  final _out = StreamController<List<Peer>>.broadcast();
  final _clock = Stopwatch()..start();
  final _seen = <String, Peer>{};
  final _targets = <String, InternetAddress>{};
  final _waiters = <String, Completer<bool>>{};
  RawDatagramSocket? _sock;
  InternetAddress? _mine;
  Presence? _me;
  Timer? _beat;
  List<Peer> _current = const [];

  /// Mã của máy này; null: chưa mở, không mở được cổng, hay không biết địa chỉ Wi-Fi.
  ValueListenable<String?> get code => _code;

  /// Danh sách đang có (bản cuối đã phát).
  List<Peer> get current => _current;

  /// Cổng đang nghe (0: chưa mở).
  int get boundPort => _sock?.port ?? 0;

  @override
  Stream<List<Peer>> get peers => _out.stream;

  @override
  Future<void> start(Presence me) async {
    await stop();
    _me = me;
    try {
      final s = _sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, port);
      s.listen((e) {
        if (e != RawSocketEvent.read) return;
        final dg = s.receive();
        if (dg != null) _onDatagram(dg);
      }, onError: (Object e) => debugPrint('ManualDiscovery: socket: $e'));
    } catch (e) {
      // cổng bị chiếm: không có mã, sảnh Bonjour vẫn chạy
      debugPrint('ManualDiscovery: bind $port: $e');
      _sock = null;
      return;
    }
    final mine = _mine = await _local();
    if (_sock == null) return; // dừng trong lúc hỏi địa chỉ
    _code.value = mine == null ? null : roomCodeOf(mine);
    _beat = Timer.periodic(every, (_) => _tick());
  }

  /// Nối tới máy có mã [code]: true khi máy đó trả lời trong [wait]. Mã sai, mã của mình, chưa mở cổng thì false ngay.
  Future<bool> join(String code, {Duration wait = const Duration(seconds: 4)}) async {
    final mine = _mine, s = _sock;
    if (s == null || mine == null || code == _code.value) return false;
    final host = hostOfCode(code, mine);
    if (host == null) return false;
    final key = host.address;
    if (!_targets.containsKey(key) && _targets.length >= maxPeers) return false;
    _targets[key] = host;
    final done = _waiters[key] ??= Completer<bool>();
    _ask(host);
    final ok = await done.future.timeout(wait, onTimeout: () => false);
    if (identical(_waiters[key], done)) _waiters.remove(key);
    if (!ok) _targets.remove(key);
    return ok;
  }

  void _ask(InternetAddress to) {
    final me = _me;
    if (me != null) _send({'t': 'who', 'p': me.toJson()}, to, peerPort);
  }

  void _send(Map<String, Object?> m, InternetAddress to, int toPort) {
    try {
      _sock?.send(utf8.encode(jsonEncode(m)), to, toPort);
    } catch (e) {
      debugPrint('ManualDiscovery: send: $e');
    }
  }

  /// Gói đến (ai trong mạng cũng gửi được): sai khuôn, gói hiện diện hỏng, id của mình thì bỏ.
  void _onDatagram(Datagram dg) {
    final Object? j;
    try {
      j = jsonDecode(utf8.decode(dg.data));
    } catch (_) {
      return;
    }
    if (j is! Map) return;
    final t = j['t'], p = Presence.tryFromJson(j['p']), me = _me;
    if (p == null || me == null || p.id == me.id || (t != 'who' && t != 'here')) return;
    if (!_seen.containsKey(p.id) && _seen.length >= maxPeers) return;
    _seen[p.id] = Peer(p, dg.address.address, _clock.elapsedMilliseconds.toDouble());
    if (t == 'who') _send({'t': 'here', 'p': me.toJson()}, dg.address, dg.port);
    final w = _waiters.remove(dg.address.address);
    if (t == 'here' && w != null && !w.isCompleted) w.complete(true);
    _emit();
  }

  /// Nhịp: hỏi lại các mã đã nhập, bỏ người im quá [ttl].
  void _tick() {
    for (final h in _targets.values) {
      _ask(h);
    }
    final now = _clock.elapsedMilliseconds;
    final before = _seen.length;
    _seen.removeWhere((_, x) => now - x.seenMs > ttl.inMilliseconds);
    if (_seen.length != before) _emit();
  }

  void _emit() {
    _current = _seen.values.toList()..sort((a, b) => a.presence.name.compareTo(b.presence.name));
    _out.add(_current);
  }

  @override
  void update(Presence me) => _me = me;

  @override
  Future<void> stop() async {
    _beat?.cancel();
    _beat = null;
    _sock?.close();
    _sock = null;
    _mine = null;
    _code.value = null;
    for (final w in _waiters.values) {
      if (!w.isCompleted) w.complete(false);
    }
    _waiters.clear();
    _targets.clear();
    final had = _seen.isNotEmpty || _current.isNotEmpty;
    _seen.clear();
    if (had) _emit();
  }
}
