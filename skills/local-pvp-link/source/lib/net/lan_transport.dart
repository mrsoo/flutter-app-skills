// lib/net/lan_transport.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'bonjour_discovery.dart';
import 'manual_discovery.dart';
import 'protocol.dart';
import 'transport.dart';

/// Khung TCP: 4 byte độ dài (big-endian) rồi JSON UTF-8.
Uint8List frameOf(Map<String, Object?> json) {
  final body = utf8.encode(jsonEncode(json));
  final out = Uint8List(4 + body.length);
  ByteData.sublistView(out).setUint32(0, body.length);
  out.setRange(4, out.length, body);
  return out;
}

/// Ghép các mảnh TCP thành khung trọn (TCP không giữ ranh giới gói). Khung quá khổ thì ném [FormatException] (mất nhịp
/// khung, không cứu được: người gọi đóng kết nối).
class FrameReader {
  Uint8List _pending = Uint8List(0);

  List<Map<String, Object?>> add(List<int> chunk) {
    final all = Uint8List(_pending.length + chunk.length)
      ..setRange(0, _pending.length, _pending)
      ..setRange(_pending.length, _pending.length + chunk.length, chunk);
    final out = <Map<String, Object?>>[];
    var at = 0;
    while (all.length - at >= 4) {
      final n = ByteData.sublistView(all, at, at + 4).getUint32(0);
      if (n > 1 << 20) throw const FormatException('frame too large');
      if (all.length - at - 4 < n) break;
      // khung hỏng ruột (không phải UTF-8, không phải JSON, không phải map) thì bỏ khung đó, vẫn giữ nhịp khung sau
      try {
        final j = jsonDecode(utf8.decode(all.sublist(at + 4, at + 4 + n)));
        if (j is Map) out.add(j.cast<String, Object?>());
      } catch (_) {
        debugPrint('FrameReader: bad frame dropped');
      }
      at += 4 + n;
    }
    _pending = all.sublist(at);
    return out;
  }
}

/// Kênh nền tảng của lớp mạng: khoá multicast trên Android (máy lọc gói mDNS khi không giữ khoá); mức API, quyền
/// Bluetooth, định vị trên Android. iOS và môi trường test không có kênh này: bỏ qua.
abstract final class NetPlatform {
  static const _ch = MethodChannel('one_blade/net');

  static Future<void> lockMulticast(bool on) async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<void>('multicastLock', on);
    } catch (e) {
      debugPrint('NetPlatform.lockMulticast: $e');
    }
  }

  /// Mức API Android (0: không phải Android, hay kênh lỗi).
  static Future<int> androidSdk() async {
    if (kIsWeb || !Platform.isAndroid) return 0;
    try {
      return await _ch.invokeMethod<int>('sdkInt') ?? 0;
    } catch (e) {
      debugPrint('NetPlatform.androidSdk: $e');
      return 0;
    }
  }

  /// Chờ người dùng trả lời hộp thoại xin quyền tối đa chừng này; quá thì coi như chưa cấp (sảnh có nút thử lại).
  static const permissionWait = Duration(minutes: 2);

  /// Xin quyền Bluetooth (12 trở lên "Thiết bị lân cận", 11 trở xuống vị trí); true khi đã đủ. Không phải Android:
  /// true (iPhone, Mac hỏi quyền lúc tạo bộ quản lý Bluetooth).
  static Future<bool> blePermissions() async {
    if (kIsWeb || !Platform.isAndroid) return true;
    try {
      return await _ch.invokeMethod<bool>('blePermissions').timeout(permissionWait) ?? false;
    } catch (e) {
      debugPrint('NetPlatform.blePermissions: $e');
      return false;
    }
  }

  /// Định vị đang bật (Android 11 trở xuống cần để dò BLE); không phải Android: true.
  static Future<bool> locationOn() async {
    if (kIsWeb || !Platform.isAndroid) return true;
    try {
      return await _ch.invokeMethod<bool>('locationOn') ?? true;
    } catch (e) {
      debugPrint('NetPlatform.locationOn: $e');
      return true;
    }
  }
}

/// Một kết nối Wi-Fi: TCP cho lời nhắn, mỗi đầu một cổng UDP riêng cho gói nhanh (cổng UDP đầu kia biết qua lời
/// chào). Gói UDP không từ địa chỉ đầu kia thì bỏ.
class LanLink with LinkInbox implements MatchLink {
  LanLink._(this._socket, this._udp);

  final Socket _socket;
  final RawDatagramSocket _udp;
  final _reader = FrameReader();
  final _done = Completer<void>();
  int? _peerUdp;

  static Future<LanLink> wrap(Socket s) async {
    // tắt gom gói Nagle: sự kiện hiệu ứng (lời nhắn nhỏ, mỗi khung) đi ngay, không chậm sau ảnh chụp UDP tới 40 ms
    s.setOption(SocketOption.tcpNoDelay, true);
    final udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    return LanLink._(s, udp).._listen();
  }

  /// Chỉ cho test: socket TCP của kết nối (kiểm tuỳ chọn socket).
  @visibleForTesting
  Socket get debugSocket => _socket;

  String get _peerAddress => _socket.remoteAddress.address;

  void _listen() {
    _socket.listen((chunk) {
      try {
        for (final j in _reader.add(chunk)) {
          final m = NetMsg.tryFromJson(j);
          if (m == null) continue;
          if (m is HelloMsg) _peerUdp = m.udpPort;
          deliverMessage(m);
        }
      } catch (e) {
        debugPrint('LanLink: $e');
        unawaited(close());
      }
    }, onDone: () => unawaited(close()), onError: (Object _) => unawaited(close()));
    // lỗi ghi TCP nổi lên ở `done` (bất đồng bộ): bắt lại và đóng liên kết, không để thành lỗi chưa bắt
    _socket.done.then((_) {}, onError: (Object e) {
      debugPrint('LanLink: socket error: $e');
      unawaited(close());
    });
    _udp.listen((ev) {
      if (ev != RawSocketEvent.read) return;
      try {
        final d = _udp.receive();
        if (d == null || d.address.address != _peerAddress) return;
        deliverDatagram(d.data);
      } catch (e) {
        // người nhận gói nhanh ném lỗi thì bỏ gói đó, không để lỗi thoát ra ngoài
        debugPrint('LanLink: datagram handler: $e');
      }
    });
  }

  @override
  int get udpPort => _udp.port;

  @override
  bool get closed => _done.isCompleted;

  @override
  Future<void> get done => _done.future;

  @override
  void send(NetMsg m) {
    if (closed) return;
    final Uint8List frame;
    try {
      frame = frameOf(m.toJson());
    } catch (e) {
      // lời nhắn không mã hoá được (số không hữu hạn...): bỏ lời nhắn đó, kết nối vẫn sống
      debugPrint('LanLink.send: cannot encode ${m.runtimeType}: $e');
      return;
    }
    try {
      _socket.add(frame);
    } catch (e) {
      debugPrint('LanLink.send: $e');
      unawaited(close());
    }
  }

  @override
  void sendFast(Uint8List bytes) {
    final p = _peerUdp;
    if (p == null || closed) return;
    try {
      _udp.send(bytes, _socket.remoteAddress, p);
    } catch (e) {
      debugPrint('LanLink.sendFast: $e');
    }
  }

  @override
  Future<void> close() async {
    if (closed) return;
    _done.complete();
    _udp.close();
    try {
      await _socket.close();
    } catch (_) {}
    _socket.destroy();
  }
}

/// Đường truyền Wi-Fi chung mạng: dò người bằng [PeerDiscovery] (mặc định Bonjour), nhận kết nối TCP ở một cổng
/// tự chọn (ghi trong gói hiện diện), nối TCP tới người khác. Thêm mã phòng ([ManualDiscovery]) cho mạng lọc mDNS:
/// danh sách người là hợp hai nguồn ([mergePeers]).
class LanTransport implements MatchTransport, RoomCodes {
  LanTransport({PeerDiscovery? discovery, ManualDiscovery? manual})
      : _disc = discovery ?? BonjourDiscovery(),
        _manual = manual ?? ManualDiscovery() {
    // đường truyền sống cùng sảnh (sảnh giữ, đổi đường thì dùng lại): nghe hai nguồn suốt đời nó
    _disc.peers.listen((l) => _emit(bonjour: l));
    _manual.peers.listen((l) => _emit(manual: l));
  }

  final PeerDiscovery _disc;
  final ManualDiscovery _manual;
  List<Peer> _fromBonjour = const [], _fromCode = const [];
  ServerSocket? _server;
  final _incoming = StreamController<MatchLink>.broadcast();
  final _peers = StreamController<List<Peer>>.broadcast();

  void _emit({List<Peer>? bonjour, List<Peer>? manual}) {
    _fromBonjour = bonjour ?? _fromBonjour;
    _fromCode = manual ?? _fromCode;
    _peers.add(mergePeers(_fromBonjour, _fromCode));
  }

  @override
  Stream<List<Peer>> get peers => _peers.stream;

  @override
  ValueListenable<String?> get roomCode => _manual.code;

  @override
  Future<bool> joinCode(String code) => _manual.join(code);

  @override
  Stream<MatchLink> get incoming => _incoming.stream;

  @override
  Future<void> start(Presence me) async {
    await NetPlatform.lockMulticast(true);
    ServerSocket? s;
    try {
      s = _server = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
      s.listen((sock) async {
        try {
          _incoming.add(await LanLink.wrap(sock));
        } catch (e) {
          debugPrint('LanTransport: $e');
          sock.destroy();
        }
      }, onError: (Object e) {
        // cổng nghe lỗi (iOS thu hồi socket khi app nằm nền lâu...): ghi lại, không để thành lỗi chưa bắt; sảnh dừng
        // rồi mở lại khi app lên thì có cổng mới
        debugPrint('LanTransport: server socket: $e');
      });
      await _disc.start(me.copyWith(port: s.port));
      try {
        await _manual.start(me.copyWith(port: s.port));
      } catch (e) {
        // mã phòng hỏng không làm hỏng sảnh: Bonjour vẫn chạy
        debugPrint('LanTransport: room code: $e');
      }
    } catch (_) {
      // khởi động dở thì nhả hết: cổng nghe, khoá multicast, rồi ném lại lỗi
      _server = null;
      await s?.close();
      await NetPlatform.lockMulticast(false);
      rethrow;
    }
  }

  @override
  void update(Presence me) {
    final p = me.copyWith(port: _server?.port ?? 0);
    _disc.update(p);
    _manual.update(p);
  }

  @override
  Future<MatchLink> connect(Peer p) async =>
      LanLink.wrap(await Socket.connect(p.address, p.presence.port, timeout: const Duration(seconds: 3)));

  @override
  Future<void> stop() async {
    await _manual.stop();
    await _disc.stop();
    await _server?.close();
    _server = null;
    await NetPlatform.lockMulticast(false);
  }
}

/// Hợp danh sách người dò bằng Bonjour [bonjour] và qua mã phòng [manual]: một người một dòng (trùng id thì giữ bản
/// Bonjour), xếp theo tên.
List<Peer> mergePeers(List<Peer> bonjour, List<Peer> manual) {
  final ids = {for (final p in bonjour) p.presence.id};
  return [...bonjour, for (final p in manual) if (!ids.contains(p.presence.id)) p]
    ..sort((a, b) => a.presence.name.compareTo(b.presence.name));
}
