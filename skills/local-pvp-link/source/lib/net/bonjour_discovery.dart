// lib/net/bonjour_discovery.dart
import 'dart:async';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';

import 'protocol.dart';
import 'transport.dart';

/// Dò người bằng Bonjour/mDNS (spec giao hữu, mục 3.4; iOS chặn UDP broadcast nếu thiếu entitlement multicast): mỗi
/// máy quảng bá dịch vụ `_oneblade._tcp` tên là id máy, cổng TCP, gói hiện diện nằm trong bản ghi TXT; máy khác dò,
/// phân giải ra địa chỉ. Đổi gói hiện diện (bận, đổi tên) thì quảng bá lại.
class BonjourDiscovery implements PeerDiscovery {
  BonjourDiscovery({Future<List<InternetAddress>> Function(String host)? lookup})
      : _lookup = lookup ?? ((h) => InternetAddress.lookup(h, type: InternetAddressType.IPv4));

  static const type = '_oneblade._tcp';

  /// Hỏi địa chỉ IPv4 theo tên máy (`xxx.local.`): Bonjour trên Apple có lúc chỉ trả IPv6 link-local trước rồi thôi
  /// hỏi, nên máy đó không bao giờ hiện (hay mãi sau mới hiện, khi họ quảng bá lại).
  final Future<List<InternetAddress>> Function(String host) _lookup;

  BonsoirBroadcast? _cast;
  BonsoirDiscovery? _disc;
  StreamSubscription<BonsoirDiscoveryEvent>? _sub;
  Presence? _me;
  bool _started = false;
  final _peers = <String, Peer>{};
  final _out = StreamController<List<Peer>>.broadcast();
  final _clock = Stopwatch()..start();
  // quảng bá lại nối đuôi nhau, không chồng lệnh lên nền tảng
  Future<void> _castChain = Future.value();

  @override
  Stream<List<Peer>> get peers => _out.stream;

  static Map<String, String> _txt(Presence p) => {for (final e in p.toJson().entries) e.key: '${e.value}'};

  /// Gói hiện diện từ bản ghi TXT (ai trong mạng cũng ghi được); hỏng thì null.
  static Presence? parseTxt(Map<String, String> a) {
    try {
      return Presence.tryFromJson({
        'id': a['id'], 'name': a['name'], 'crest': a['crest'], 'sword': a['sword'], 'blade': a['blade'],
        'port': int.parse(a['port']!), 'busy': a['busy'] == 'true', 'net': int.parse(a['net']!),
        'cat': int.parse(a['cat']!),
      });
    } catch (_) {
      return null;
    }
  }

  /// Chỉ lấy địa chỉ IPv4 (ổ cắm TCP và UDP của đường truyền bind IPv4, nối IPv6 sẽ hỏng); bỏ link-local 169.254.
  /// Không có thì null: hỏi lại theo tên máy ([_resolved]).
  static String? pickAddress(List<String> addrs) {
    for (final a in addrs) {
      if (RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(a) && !a.startsWith('169.254.')) return a;
    }
    return null;
  }

  Future<void> _advertise(Presence me) async {
    await _cast?.stop();
    final c = _cast = BonsoirBroadcast(
        service: BonsoirService(name: me.id, type: type, port: me.port, attributes: _txt(me)));
    await c.initialize();
    await c.start();
  }

  void _queueAdvertise(Presence me) {
    _castChain = _castChain.then((_) async {
      // đã dừng giữa chừng thì không quảng bá lại
      if (_started) await _advertise(me);
    }).catchError((Object e) {
      debugPrint('BonjourDiscovery: advertise: $e');
    });
  }

  /// Tên dịch vụ [name] có thuộc máy id [id] không: đúng id, hay id kèm số nền tảng tự thêm khi trùng tên lúc quảng
  /// bá lại (Android đổi thành `id (2)`).
  static bool ownsName(String name, String id) => name == id || name.startsWith('$id (');

  /// Gói hiện diện của dịch vụ tên [name] với bản ghi TXT [txt]; hỏng, hay id trong gói không khớp tên dịch vụ (giả
  /// mạo hay hỏng) thì null.
  static Presence? presenceOf(String name, Map<String, String> txt) {
    final p = parseTxt(txt);
    return p != null && ownsName(name, p.id) ? p : null;
  }

  /// Khoá danh sách là tên dịch vụ (thêm, bớt cùng một khoá); một máy chỉ giữ một dòng: dòng cũ cùng id dưới tên
  /// khác (trước khi bị đổi tên) thì bỏ.
  void _resolved(BonsoirService s) {
    final p = presenceOf(s.name, s.attributes);
    if (p == null || p.id == _me?.id) return;
    final host = pickAddress(s.hostAddresses);
    if (host != null) return _add(s.name, p, host);
    final name = s.hostname;
    if (name == null || name.isEmpty) return;
    // Bonjour chỉ trả IPv6: hỏi IPv4 theo tên máy; trong lúc chờ mà dừng dò hay người đó đi thì thôi
    unawaited(_lookup(name).timeout(const Duration(seconds: 3)).then((addrs) {
      final a = pickAddress([for (final x in addrs) x.address]);
      if (a != null && _started) _add(s.name, p, a);
    }).catchError((Object e) {
      debugPrint('BonjourDiscovery: lookup $name: $e');
    }));
  }

  void _add(String service, Presence p, String host) {
    _peers
      ..removeWhere((name, x) => name != service && x.presence.id == p.id)
      ..[service] = Peer(p, host, _clock.elapsedMilliseconds.toDouble());
    _emit();
  }

  @override
  Future<void> start(Presence me) async {
    if (_started) await stop();
    _started = true;
    _me = me;
    try {
      await _advertise(me);
      final d = _disc = BonsoirDiscovery(type: type);
      await d.initialize();
      _sub = d.eventStream!.listen(_onEvent);
      await d.start();
    } catch (_) {
      // khởi động dở thì dừng phần đã dựng, ném lại lỗi
      await stop();
      rethrow;
    }
  }

  void _onEvent(BonsoirDiscoveryEvent event) {
    switch (event) {
      case BonsoirDiscoveryServiceFoundEvent():
        final d = _disc;
        final mine = _me?.id;
        if (d != null && (mine == null || !ownsName(event.service.name, mine))) {
          unawaited(event.service.resolve(d.serviceResolver).catchError((Object e) {
            debugPrint('BonjourDiscovery: resolve: $e');
          }));
        }
      case BonsoirDiscoveryServiceResolvedEvent():
        _resolved(event.service);
      case BonsoirDiscoveryServiceUpdatedEvent():
        _resolved(event.service);
      case BonsoirDiscoveryServiceLostEvent():
        if (_peers.remove(event.service.name) != null) _emit();
      case BonsoirDiscoveryServiceResolveFailedEvent():
        debugPrint('BonjourDiscovery: resolve failed');
      case BonsoirDiscoveryUnknownEvent():
        debugPrint('BonjourDiscovery: unknown event');
      case BonsoirDiscoveryStartedEvent() || BonsoirDiscoveryStoppedEvent():
        break;
    }
  }

  void _emit() => _out.add(_peers.values.toList()..sort((a, b) => a.presence.name.compareTo(b.presence.name)));

  @override
  void update(Presence me) {
    _me = me;
    if (_started) _queueAdvertise(me);
  }

  @override
  Future<void> stop() async {
    _started = false;
    await _castChain;
    await _sub?.cancel();
    _sub = null;
    try {
      await _cast?.stop();
    } catch (e) {
      debugPrint('BonjourDiscovery: stop broadcast: $e');
    }
    try {
      await _disc?.stop();
    } catch (e) {
      debugPrint('BonjourDiscovery: stop discovery: $e');
    }
    _cast = null;
    _disc = null;
    _peers.clear();
    _emit();
  }
}
