---
name: local-pvp-link
description: Use when adding nearby two-device multiplayer with no server (same Wi-Fi, or Bluetooth LE when there is no Wi-Fi) to a Flutter app or game, or when the user says to apply the Wi-Fi/Bluetooth versus from One Blade ("đấu qua wifi bluetooth", "đấu giao hữu", "apply local pvp", "chơi 2 máy gần nhau"); also when debugging Bonjour/mDNS discovery, BLE central+peripheral links, or bluetooth_low_energy quirks.
---

# Local PvP link: Wi-Fi (Bonjour + TCP/UDP) và BLE

## Tổng quan

Đây là bộ đấu hai máy của One Blade, đã chạy trận thật iPhone ↔ Mac qua cả Wi-Fi lẫn BLE. Có Wi-Fi thì đi Wi-Fi:
Bonjour dò người, TCP cho lời nhắn tin cậy, UDP cho gói nhanh. Không có Wi-Fi thì đi BLE: mỗi máy vừa là central vừa
là peripheral, một lớp tin cậy tự viết. Phía trên hai đường chung một interface `MatchTransport`/`MatchLink`.

"Apply" nghĩa là **port lớp đường truyền có sẵn sang app mới và viết lại phần giao thức của game**. Không thiết kế
lại từ đầu. Hơn 37 lỗi thật đã được sửa sẵn trong code này. Viết lại từ trí nhớ là gặp lại chúng.

## Tài liệu kèm

| File | Đọc khi |
|---|---|
| `reference/architecture.md` | trước khi code: các lớp, file chung/riêng, interface, mô hình host/guest, khuôn gói |
| `reference/platform-setup.md` | lúc sửa pubspec, Info.plist, entitlements, manifest, Kotlin/Swift |
| `reference/pitfalls.md` | trước khi "dọn gọn" bất cứ đoạn nào trông thừa; lúc gỡ lỗi trên máy thật |
| `reference/testing.md` | lúc port test và thử trên máy |
| `source/` | code chụp từ One Blade (commit trong `source/SOURCE_COMMIT`) |

**Nguồn code**: có repo One Blade trên máy thì lấy `lib/net/` ở đó (bản mới nhất).
Không có thì dùng `source/`. Muốn cập nhật bản chụp thì chạy `bash scripts/refresh.sh <repo one_blade>`.

## Quyết định mặc định (không bàn lại nếu người dùng không đòi)

- **Host-authoritative, guest là con rối.** Người thách làm host, chạy game thật. Guest gửi input, nhận ảnh chụp
  30 Hz (BLE dồn hàng thì 20 Hz), nội suy trễ 100 ms. **Không** làm lockstep hay rollback, vì không cần sim
  deterministic giữa iOS và Android.
- **Mỗi lúc một đường**, chọn theo cổng mạng (`net_route.dart`). Không chạy song song hai đường.
- **Gói**: `bonsoir ^7.1.6`, `bluetooth_low_energy: 6.2.1` (ghim), override `bluez: 0.9.0`. Không dùng
  `permission_handler`, `connectivity_plus`, `flutter_blue_plus` (chỉ có central, đòi license).

## Các bước apply

1. **Khảo sát app đích**: vòng lặp game, đọc input, dựng hình, có sẵn sảnh hay màn chọn chưa. App không phải Flutter thì
   chỉ dùng `reference/` làm thiết kế, không chép code, và báo người dùng điều đó.
2. **Chép lớp đường truyền** vào `lib/net/`: `transport`, `loopback_transport`, `lan_transport`, `bonjour_discovery`,
   `manual_discovery`, `room_code`, `net_route`, `link_timing`, `ble_*` (cả `ble_fake`), và `tool/ble_probe_main.dart`. Giữ nguyên logic. Đọc mục
   "Ràng buộc ngầm khi port" trong `reference/architecture.md` trước khi sửa.
3. **Đổi định danh**:
   - MethodChannel `one_blade/net`. Có ở 5 chỗ: `lan_transport.dart`, `net_route.dart`, `AppDelegate.swift`,
     `MainFlutterWindow.swift`, `MainActivity.kt`;
   - bỏ kênh `one_blade/perf` (của riêng One Blade);
   - kiểu dịch vụ Bonjour `_oneblade._tcp` (tên tối đa 15 ký tự), sửa cả trong Info.plist iOS và macOS;
   - **họ UUID BLE** `0b1ade2x-…` trong `ble_radio_le.dart`, và họ `0b1ade1x-…` của `ble_probe_main.dart`. Sinh họ mới
     bằng `uuidgen`, giữ đuôi …0/1/2/3. Dùng chung UUID của One Blade thì hai app thấy nhau, nối nhầm;
   - cổng mã phòng `kRoomPort` 41753 trong `manual_discovery.dart` (chọn số khác, khỏi đụng One Blade);
   - tên multicast lock, cờ `OB_ROUTE`, package Kotlin, chuỗi usage, chuỗi `reason` App Nap;
   - import `package:one_blade/` trong test, đường dẫn Kotlin và chuỗi EN/VI viết cứng trong `ble_platform_config_test`.
   Sau đó `grep -rni "one_blade\|oneblade\|one blade\|0b1ade\|OB_ROUTE"` phải sạch.
4. **Viết `protocol.dart` cho game mới**:
   - `Presence` (giữ `id, name, port, busy, net, catalog`);
   - các `NetMsg`: hello, challenge, reply, start, fx, over, bye, cùng các tin riêng của game;
   - `kNetVersion`, `kCatalog` = FNV-1a trên các id nội dung;
   - ảnh chụp: bản đầy đủ cho UDP, bản gọn **≤ ~196 B** cho BLE.
   Mọi decoder `try…` trả null, kiểm số hữu hạn và kẹp chỉ số.
5. **Gắn vào game**: viết `match_host`/`match_guest` theo hook của game đích (input từ xa, ảnh chụp ra, fx ra, kết quả).
   Giờ trên ảnh chụp lấy từ Stopwatch, không lấy giờ game. Nếu game cần phản xạ nhanh hơn đấu kiếm (bóng, bắn súng),
   guest sẽ thấy trễ khoảng rtt/2 + 100 ms. Muốn bù trễ (host tua lại khi xét va chạm của guest) thì đó là quyết
   định của người dùng: nêu phương án, thử trên máy, không tự làm rollback.
6. **Sảnh**: port `lobby_controller.dart` (bỏ phần dính `PlayerCard`/`Progress`). UI làm theo luật giao diện của app
   đích, không chép giao diện One Blade. Bắt buộc có: nút mã phòng + thẻ nhập mã (đường có `RoomCodes`), và lời dặn khi
   sảnh Wi-Fi vắng 8 s kèm nút chuyển Bluetooth và nút mã (mạng văn phòng lọc mDNS, xem pitfalls LAN mục 11).
7. **Cấu hình nền tảng**: chép đủ theo `reference/platform-setup.md`, gồm cả tắt App Nap trên macOS và
   `tools:node="replace"` trên Android.
8. **Test**: port bộ test trong `reference/testing.md`, đổi theo protocol mới. Chạy `flutter analyze` và `flutter test`,
   phải sạch.
9. **Máy thật**: thử Wi-Fi rồi BLE (`--dart-define=OB_ROUTE=ble`). Báo kết quả trung thực: Android chưa từng chạy
   trên máy thật ở One Blade.

## Sai lầm hay gặp

| Sai | Đúng |
|---|---|
| Dò bằng UDP broadcast | Bonjour (iOS chặn broadcast nếu thiếu entitlement Apple duyệt) |
| Chỉ có Bonjour trên Wi-Fi | Thêm mã phòng unicast + lời dặn 8 s: Wi-Fi văn phòng lọc mDNS, Bonjour không báo lỗi |
| Bỏ `MulticastLock` trên Android | Giữ khoá suốt lúc sảnh mở |
| Tin event disconnect của BLE | Keepalive 1 s + 3 s im lặng là mất (peripheral Apple không có event) |
| Gọi lệnh plugin BLE không hạn giờ | Lệnh nào cũng có timeout (CoreBluetooth connect treo vĩnh viễn) |
| `startAdvertising(name:)` trên Android | Dùng manufacturer data (lệnh kia đổi tên máy người dùng) |
| Tạo BLE manager lúc mở app | Tạo lười, chỉ khi đi đường BLE (tạo manager là bật hộp xin quyền) |
| Dừng trận khi `inactive` | Chỉ dừng khi `paused`/`hidden` |
| Đổi cách đóng khung BLE mà giữ UUID | Đổi họ UUID |
| "Dọn" đoạn code trông thừa | Tra `reference/pitfalls.md` trước khi xoá |
