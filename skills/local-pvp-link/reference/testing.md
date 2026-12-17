# Test không cần hai máy

## Fake (chép kèm, chỉ đổi import)

- `source/lib/net/loopback_transport.dart`: `LoopbackNet`/`LoopbackTransport`/`LoopbackLink`.
  - Test tự điều `now` và `flush()`.
  - Chỉnh được `latencyMs`, `loss` (chỉ gói nhanh), `cut`.
  - Chế độ `auto` (microtask) dùng cho widget test.
  - Lời nhắn tin cậy đi qua codec JSON thật.
- `source/lib/net/ble_fake.dart`: `FakeBleAir`/`FakeBlePipe`/`FakeBleRadio`.
  - Giả trễ, jitter (đảo thứ tự), rơi, nhân đôi gói, `cut`.
  - `maxFrame` 182 (MTU 185), `beacon()` để giả quảng bá.
  - Ghi lại các pipe đã mở, đếm được khung.
- `LeRadio` nhận factory `CentralManager`/`PeripheralManager` tiêm từ ngoài, cờ `apple`/`android`, và các hàm
  sdk/quyền/location. Nhờ vậy test được tật của từng nền trên manager giả.
- **Tiêm đồng hồ ở mọi chỗ** (`clock:`, `timers:false`, `autoTick:false`). Cấm `DateTime.now()` trong lớp mạng.

## Bộ test nên port (`source/test/`)

| Test | Phủ |
|---|---|
| `protocol_test`, `bonjour_parse_test`, `versus_types_test` | codec, TXT hai chiều, chọn địa chỉ, lật gương |
| `loopback_test`, `link_timing_test`, `lan_link_test` | TCP/UDP thật trên 127.0.0.1, khung bị cắt lẻ byte, TCP_NODELAY, gói rác, dọn khi start lỗi |
| `match_link_test` | trúng đòn, rơi 25%, trễ nửa RTT, 30 Hz, theo 20/30, đổi ảnh chụp gọn, nhịp, mất 3 s, đầu hàng |
| `versus_host_test`, `versus_guest_test`, `versus_screen_test` | host/guest/màn trận |
| `ble_frame_test`, `ble_channel_test` | khung, độ tin cậy (66.000 lời nhắn quay vòng seq, có rơi, trùng, đảo) |
| `ble_link_test`, `ble_discovery_test`, `ble_transport_stop_test` | link, dò, dừng giữa chừng |
| `ble_radio_le_test` | tật Darwin (gộp write, khung cũ), treo và timeout, MTU Android |
| `ble_match_test`, `ble_versus_test` | cả trận + sảnh thật qua BLE giả (MTU 185, 30 ms, rơi 10%) |
| `lobby_controller_test`, `lobby_screen_test` | máy trạng thái sảnh, UI sảnh |
| `net_route_test` | luật cổng mạng, hotspot, chống dao động |
| `ble_platform_config_test` | khoá Info.plist, entitlements, App Nap, manifest, Kotlin |

## Máy thật

1. **Wi-Fi Mac ↔ iPhone**: cùng mạng. Mở app Mac bằng `open …/X.app`.
2. **BLE không cần tắt Wi-Fi**: dựng với `--dart-define=OB_ROUTE=ble` (đổi tên cờ theo app).
3. **Đo phần cứng BLE**: `source/tool/ble_probe_main.dart`.
4. iOS Simulator không có Bluetooth.
5. Theo `~/.claude/CLAUDE.md`, cài iPhone qua không dây: build profile/release, cài bằng `devicectl`, rồi `flutter attach`.
   Không dùng `flutter run`.

## Mã phòng (Wi-Fi lọc mDNS)

- `manual_discovery_test`: UDP thật trên loopback (cổng 0, `peerPort` chéo, `local` trả 127.0.0.x; macOS chỉ mở
  127.0.0.1 nên máy được hỏi phải ở 127.0.0.1): nối, thấy nhau hai chiều, đổi bận lan sang, `stop` rơi sau ttl, gói
  rác, cổng bận, giới hạn số người.
- `room_code_test`, `lan_merge_test`, `lobby_room_code_test` (lời dặn sau 8 s, thẻ mã gõ số, mã null ẩn nút).
- Máy thật: hai máy trên Wi-Fi văn phòng; một máy đọc mã ở thẻ mã, máy kia nhập, hai bên hiện nhau trên võ đài.
