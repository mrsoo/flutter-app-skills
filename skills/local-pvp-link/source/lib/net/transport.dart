// lib/net/transport.dart
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;

import 'protocol.dart';

/// Một người đang mở sảnh trong mạng: gói hiện diện, địa chỉ (IP với LAN, `loop:n` với đường truyền giả), lúc nghe
/// thấy gần nhất (ms).
class Peer {
  const Peer(this.presence, this.address, this.seenMs);

  final Presence presence;
  final String address;
  final double seenMs;
}

/// Kết nối hai máy (spec giao hữu, mục 3.4): lời nhắn tin cậy ([send], TCP) và gói nhanh ([sendFast], UDP, có thể rơi).
/// Người nhận đặt lại được: sảnh nhận lúc chào, thách; trận nhận lúc đánh; hết trận sảnh nhận lại để đấu lại.
abstract class MatchLink {
  set onMessage(void Function(NetMsg m)? f);
  set onDatagram(void Function(Uint8List b)? f);

  /// Cổng UDP của đầu này (gửi cho đầu kia trong lời chào); đường truyền giả là 0.
  int get udpPort;

  /// Số ảnh chụp mỗi giây đường truyền đang cho phép chủ phòng gửi (spec Bluetooth, mục 4): Wi-Fi luôn 30; BLE 30, hàng
  /// chờ dồn thì 20.
  int get shotHz;

  /// Đường truyền hẹp (BLE) muốn ảnh chụp dạng gọn ([encodeShotCompact]); Wi-Fi và mạng giả dùng bản đầy đủ.
  bool get compactShots;

  void send(NetMsg m);
  void sendFast(Uint8List bytes);

  /// Xong khi kết nối đóng (đầu kia đi, mạng đứt, hay tự đóng).
  Future<void> get done;
  bool get closed;
  Future<void> close();
}

/// Hộp thư chung của các kết nối: lời nhắn tới khi chưa có người nhận thì xếp hàng, có người nhận thì giao hết; gói
/// nhanh không chờ (rơi thì thôi, như UDP).
mixin LinkInbox implements MatchLink {
  void Function(NetMsg m)? _onMessage;
  void Function(Uint8List b)? _onDatagram;
  final _held = <NetMsg>[];

  @override
  int get shotHz => 30;

  @override
  bool get compactShots => false;

  @override
  set onMessage(void Function(NetMsg m)? f) {
    _onMessage = f;
    // giao từng lời nhắn, đọc lại người nhận hiện tại: nếu giữa chừng bị đổi hay gỡ thì phần còn lại đi theo người mới
    while (_held.isNotEmpty && _onMessage != null) {
      _onMessage!(_held.removeAt(0));
    }
  }

  @override
  set onDatagram(void Function(Uint8List b)? f) => _onDatagram = f;

  void deliverMessage(NetMsg m) {
    final f = _onMessage;
    if (f == null) {
      _held.add(m);
    } else {
      f(m);
    }
  }

  void deliverDatagram(Uint8List b) => _onDatagram?.call(b);
}

/// Cách dò người trong mạng (UDP broadcast, Bonjour...).
abstract class PeerDiscovery {
  Stream<List<Peer>> get peers;
  Future<void> start(Presence me);
  void update(Presence me);
  Future<void> stop();
}

/// Đường truyền tự báo được máy này còn báo hiện diện được không (Bluetooth: phát sóng hỏng liền mấy lần thì false,
/// vẫn thử lại; phát lại được thì true). Sảnh báo người chơi khi false.
abstract interface class PresenceHealth {
  ValueListenable<bool> get presenceOk;
}

/// Đường truyền mà [MatchTransport.stop] gọi lúc [MatchTransport.start] còn đang chờ thì cắt ngang lần mở đó (lần mở
/// ném lỗi, không mở dở): sảnh đổi đường, rời sảnh không phải chờ mở xong (Bluetooth chờ lời xin quyền tới 30 giây).
abstract interface class CancellableStart {}

/// Đường truyền có mã phòng (spec Wi-Fi bị chặn dò tìm, mục B): mã của máy này (null: không có) và nối theo mã của
/// người kia (true khi người đó trả lời; người đó hiện trong [MatchTransport.peers] của cả hai máy).
abstract interface class RoomCodes {
  ValueListenable<String?> get roomCode;
  Future<bool> joinCode(String code);
}

/// Đường truyền của sảnh và trận (spec giao hữu, mục 3.4): dò người, nhận kết nối đến, nối tới một người. Sau này gắn
/// thêm BLE mà không đổi phần trên.
abstract class MatchTransport {
  Stream<List<Peer>> get peers;
  Stream<MatchLink> get incoming;
  Future<void> start(Presence me);
  void update(Presence me);
  Future<MatchLink> connect(Peer p);
  Future<void> stop();
}
