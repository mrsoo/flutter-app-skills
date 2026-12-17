# Kiến trúc đấu tại chỗ (One Blade)

Nguồn: `source/lib/` (chụp từ One Blade, commit ở `source/SOURCE_COMMIT`).

## Các lớp (trên xuống)

1. **UI**: `duel_lobby_screen.dart` (sảnh, công tắc đường, màn chặn Bluetooth, lifecycle), `versus_screen.dart` (trận, kết quả, đấu lại, đầu hàng).
2. **Phiên**: `net/lobby_controller.dart`: hiện diện, chào + đổi thẻ, thách, trả lời, bắt đầu, bận, gỡ hoà khi hai bên cùng thách lại.
3. **Đồng bộ trận**: `net/match_host.dart`, `net/match_guest.dart`. Hai lớp này nói với game qua các hook trên `DuelGame`
   (`duel_versus.dart`, `versus.dart`).
4. **Giao thức**: `net/protocol.dart` và `net/player_card.dart`. Phần này viết riêng cho từng game.
5. **Đường truyền** (`MatchTransport` / `MatchLink`):
   - **LAN**: `lan_transport.dart` + `bonjour_discovery.dart` + `manual_discovery.dart`/`room_code.dart` (mã phòng
     cho mạng lọc mDNS; `LanTransport` gộp hai nguồn, lộ `RoomCodes`).
   - **BLE**: `ble_transport` → `ble_discovery` + `ble_link` → `ble_channel` → `ble_frame` → `ble_radio` (interface)
     → `ble_radio_le` (plugin).
6. **Chọn đường**: `net/net_route.dart`.

## Phần chung và phần riêng

| File | Mức chung | Phần dính game cần sửa |
|---|---|---|
| `transport.dart`, `loopback_transport.dart` | chung | chỉ import `Presence`, `NetMsg` |
| `lan_transport.dart` | chung | `HelloMsg`, tên MethodChannel `one_blade/net`, tên multicast lock |
| `bonjour_discovery.dart` | chung | kiểu dịch vụ `_oneblade._tcp`, các trường `Presence` trong TXT |
| `manual_discovery.dart`, `room_code.dart` | chung | mã phòng: UDP unicast `who`/`here` cổng `kRoomPort` 41753 (đổi cho app mới) |
| `net_route.dart` | chung | `OB_ROUTE`, tên channel |
| `link_timing.dart` | chung | `InputDelay` gõ kiểu `RingTouch` |
| `ble_frame`, `ble_channel`, `ble_link` | chung | `ble_link` dùng `DgKind` để nhận gói ảnh chụp |
| `ble_radio`, `ble_radio_le`, `ble_advert`, `ble_discovery`, `ble_transport`, `ble_fake` | chung | **UUID** `0b1ade2x-…`, `kManufacturerId`, Presence |
| `lobby_controller.dart` | ~80% chung | `PlayerCard`, `Progress`, `kRealmRegions`, `bestOf` 1/3 |
| `protocol.dart`, `player_card.dart` | riêng | viết lại cho game mới |
| `match_host.dart`, `match_guest.dart` | mỏng, riêng | hook của `DuelGame` |
| `duel_versus.dart`, `versus.dart` (`ShotBuffer` dùng chung được), 2 màn | riêng | |

## Ràng buộc ngầm khi port (bảng trên chưa nói hết)

- `ble_link.dart` đọc `DgKind.shot` / `DgKind.shotCompact`. **Giữ enum `DgKind {shot, inputs, ping, pong, shotCompact}`
  đúng tên, đúng thứ tự**, vì byte 0 của datagram là chỉ số enum.
- `ble_advert.dart` import `catalogStampOf` từ `protocol.dart`. Protocol mới phải export hàm này.
- `bonjour_discovery.parseTxt` viết cứng các khoá `crest`/`sword`/`blade`. Đổi sang khoá Presence mới. TXT: mỗi cặp
  khoá=giá trị tối đa 255 byte, nên tên người chơi phải chặn độ dài (One Blade chặn 32).
- `Presence.fromJson` kẹp giá trị theo `kCardMaxHp`/`kMoves`. Đổi sang giới hạn của game mới.
- `lobby_controller` đổi `PlayerCard` trong `HelloMsg`. Game mới cần một thẻ thay thế (tên, ngoại hình, những gì máy
  kia cần để dựng nhân vật), kiểm hợp lệ ngay lúc giải mã, có giới hạn cỡ.
- `InputDelay` gõ kiểu `RingTouch`; `ShotBuffer` gọi `MatchShot.lerp`. Đổi sang kiểu của game mới, hoặc tổng quát hoá
  bằng generic.
- `kManufacturerId = 0xFFFF` giữ được, vì quét BLE đã lọc theo service UUID riêng.
- **Cỡ gói gọn**: ngân sách ≤196 B đặt theo MTU thật iPhone ↔ Mac (515). MTU 185 (fake, máy cũ) cho 175 B tải mỗi
  khung, nên gói 196 B đi 2 mảnh: chạy được nhưng tốn hơn. Gói càng nhỏ càng tốt; 30 Hz × gói ≤175 B là ổn nhất.
- **Input liên tục** (kéo vợt, joystick): One Blade gửi mỗi chạm một gói. Kiểu điều khiển liên tục thì gộp tối đa
  60 Hz rồi đo bằng bản profile. Con số này chưa kiểm chứng.

## Interface

```dart
abstract class MatchLink {           // một kết nối hai máy
  set onMessage(void Function(NetMsg m)? f);   // tin cậy (TCP / BLE reliable lane)
  set onDatagram(void Function(Uint8List b)? f); // nhanh, rơi được (UDP / BLE fast lane)
  int get udpPort; int get shotHz; bool get compactShots;
  void send(NetMsg m); void sendFast(Uint8List bytes);
  Future<void> get done; bool get closed; Future<void> close();
}
abstract class MatchTransport {      // dò người + nhận/nối
  Stream<List<Peer>> get peers; Stream<MatchLink> get incoming;
  Future<void> start(Presence me); void update(Presence me);
  Future<MatchLink> connect(Peer p); Future<void> stop();
}
```

- `LinkInbox`: mixin giữ lời nhắn tin cậy trong hàng chờ tới khi có người nhận. Sảnh gỡ handler thì trận gắn vào,
  không mất lời nhắn.
- `CancellableStart`: gọi `stop()` giữa lúc `start()` còn chờ thì huỷ được lần mở đó (BLE chờ lời xin quyền tới 30 s).
- `PresenceHealth`: `presenceOk`. Phát sóng BLE hỏng 3 lần liền thì sảnh báo "người khác có thể không thấy bạn".

## Mô hình quyền: host-authoritative, chuyển input, không rollback

- **Người thách là host.** Host chạy game thật. Đấu sĩ bên phải đọc input của máy kia (toạ độ lật gương).
- **Guest là con rối.** Guest không chạy luật. Guest dựng hình từ ảnh chụp của host (lật gương), phát lại hiệu ứng
  theo giờ game. Vật lý riêng chỉ chạy cho đồ trang trí.
- **Input**: chạm đã chuẩn hoá `RingTouch(kind, pointer, nx, ny)`, 15 byte mỗi chạm. Guest gửi ngay từng chạm. Mỗi
  datagram kèm 8 chạm gần nhất, đánh seq u32; host lọc trùng bằng `SeqFilter`. Nhịp 250 ms gửi lại, để chữa lỗi rơi
  mất chạm "nhấc tay" cuối cùng.
- **Công bằng độ trễ**: chạm của chính host đi qua `InputDelay` thêm `min(150, rtt/2)` ms. Chạm của guest áp dụng ngay.
- **Phản hồi tại chỗ**: cả hai máy hiện ngay hiệu ứng chạm (vòng sáng, vệt kiếm) bằng cùng hình học vuốt với bộ đọc
  input thật, nên không lệch.
- **Host gửi**:
  - ảnh chụp ở `link.shotHz` (30, BLE dồn hàng thì xuống 20). Lên lịch bằng `_after(due, every, now)`: không trôi
    giờ, không dồn cục bù;
  - ping mỗi 1 s, giữ 8 ping. RTT đo ở host, gửi kèm mỗi ảnh chụp cho HUD guest;
  - nhịp 250 ms (datagram input rỗng) khi không có gói nhanh nào đi;
  - hiệu ứng gom theo khung thành `FxBatchMsg`, đi đường tin cậy;
  - `OverMsg` khi có kết quả.
- **Đồng hồ**: giờ trên ảnh chụp lấy từ `clock()` đơn điệu (Stopwatch), **không lấy giờ game**, vì giờ game dừng lúc
  hit-stop. Guest (`ShotBuffer`) tính offset = min(recvMs − sentMs), dựng hình ở `now − offset − 100 ms`, nội suy giữa
  hai ảnh chụp kẹp hai bên, buffer 32.
- **Còn sống**: 3 s không có gói giải được (`LinkWatch`), hoặc `link.done`, hoặc `ByeMsg` thì huỷ trận, không xử
  kết quả. Gói rác không tính là còn sống.
- **Đấu lại** dùng lại link cũ: `reclaim(link)` trả link về sảnh. Tạo `MatchHost`/`MatchGuest` mới để đặt lại bộ lọc seq.

## Giao thức dây

- `kNetVersion` + dấu danh mục `kCatalog` (FNV-1a trên mọi id nội dung). Khác nhau thì không cho thách.
- Trường tuỳ chọn thêm sau không tăng version: bản cũ bỏ qua, thiếu thì nhận giá trị mặc định.
- Mọi decoder là `try…`, trả null, ghi `debugPrint`. Không bao giờ ném lỗi lên từ dữ liệu trên dây.
- **TCP**: 4 byte độ dài big-endian + JSON UTF-8. Khung trên 1 MiB thì đóng link; thân hỏng thì bỏ khung, giữ sync.
  Bật `tcpNoDelay`.
- **UDP**: mỗi `LanLink` bind một `RawDatagramSocket(anyIPv4, 0)` riêng. Cổng gửi trong Hello. Bỏ datagram không đến
  từ IP của peer TCP. Byte 0 là `DgKind {shot, inputs, ping, pong, shotCompact}`. Full shot khoảng 370 B, little-endian.
- **Ảnh chụp gọn (BLE)**: int16 lượng tử (toạ độ 1/4, giờ u32 0.25 ms...), cờ bit. Gói ≤196 B, đứng yên khoảng 164 B.
- **Khung BLE**: header 7 byte `[len u16][kind u8: reliable|fast|ack|close][seq u16][part u8][parts u8]`, khung tối
  đa = MTU−3 (20..512).
- **`BleChannel`**:
  - làn tin cậy: cửa sổ 32, ack dồn, gửi lại sau `max(200, 2×fastRtt)`, 3 s không ack là mất;
  - làn nhanh: gói mới thay gói cũ chưa gửi, không gửi lại;
  - ước lượng hàng chờ ẩn trong CoreBluetooth qua ack của gói nhanh;
  - ngân sách gói nhanh: 3 gói trong hàng chờ, 8 gói đang bay.
- **`ShotRate`**: hàng chờ >2 thì 20 Hz. Hàng chờ ≤1 suốt 5 s thì lên lại 30 Hz. Hạ lại trong vòng 10 s sau khi lên
  thì nhân đôi thời gian chờ, tối đa 60 s.
- **`BleLink`**:
  - cửa sổ ghi 1, tick 20 ms;
  - keepalive là lời nhắn tin cậy rỗng khi 1 s chưa gửi gì;
  - mất link khi 3 s không có khung hợp lệ hoặc khi một lần ghi treo quá 3 s;
  - `close()` chờ tối đa 1 s cho bye được ack, rồi gửi khung close.
- **GATT**: một service, 3 characteristic: presence (read, đọc dài có offset), toPeripheral (write + writeWithoutResponse),
  toCentral (notify). Central ghi không chờ phản hồi; peripheral notify riêng cho central đó.

## Dò người, chọn đường

- **Bonjour**:
  - tên dịch vụ = id sảnh (u32 ngẫu nhiên mỗi lần mở), cổng = cổng TCP;
  - TXT = các trường Presence đổi sang chuỗi;
  - Presence đổi thì quảng bá lại (dừng rồi mở `BonsoirBroadcast` mới), xếp nối tiếp trong chuỗi future.
- **Quảng bá BLE**:
  - tag = hash(id) % 36^6, kèm bộ đếm phiên bản;
  - Apple: local name 8 ký tự base36;
  - Android: manufacturer data `0xFFFF`, 6 byte;
  - thấy tag mới hoặc version mới thì nối nhanh, đọc characteristic presence, rồi ngắt;
  - nhận peer theo tag, không theo địa chỉ BLE (Android đổi địa chỉ ngẫu nhiên);
  - 4 s không nghe quảng bá thì bỏ peer.
- **Đường**: `wifiUp()` xét tên cổng mạng (iOS `en0`/`bridge*`, Android `wlan0|wlan1|swlan0|ap0|softap*`, Mac `en*`)
  có IPv4 thật (không loopback, không 169.254). `RouteWatch` hỏi mỗi 2 s. Wi-Fi sang BLE phải 3 lần liền không có Wi-Fi;
  BLE sang Wi-Fi đổi ngay. Mỗi lúc chỉ chạy **một** đường. Người chơi ép được đường (auto|wifi|ble). Đổi đường giữa
  trận thì hoãn tới hết trận.
- **Thư viện BLE**: `bluetooth_low_energy` (MIT), vì có đủ central + peripheral, biết central nào ghi, notify riêng
  từng central. `flutter_blue_plus` chỉ có central và đòi license thương mại. `flutter_ble_peripheral` thiếu event.
