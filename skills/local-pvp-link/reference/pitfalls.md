# Lỗi đã gặp và cách sửa (One Blade, 2026-10-31 → 11-03)

Mỗi mục: triệu chứng → nguyên nhân → cách sửa. Mã commit trong ngoặc là commit ở repo One Blade.
Code sửa đã nằm sẵn trong `source/`. Khi port, **giữ nguyên các chỗ sửa này**, đừng "dọn gọn" cho mất.

## LAN / Bonjour

1. **iPhone không thấy ai khi dò bằng UDP broadcast.** iOS 14 trở lên chặn broadcast nếu thiếu entitlement multicast.
   Sửa: dùng Bonjour (`bonsoir`) từ đầu (e51231df).
2. **Android không thấy ai.** Android lọc mất gói mDNS. Sửa: giữ `MulticastLock` suốt lúc sảnh mở.
3. **Peer không hiện, hoặc chỉ hiện ở lần quảng bá sau.** Resolver trên Darwin chỉ trả địa chỉ IPv6 link-local.
   Sửa: chỉ lấy IPv4, bỏ 169.254; không có thì `InternetAddress.lookup(host, IPv4)` với timeout 3 s (436d9cd0).
4. **Một máy hiện hai dòng.** Android đổi tên dịch vụ trùng thành `id (2)`. Sửa: `ownsName` nhận tên đổi, mỗi id
   giữ một dòng (2f1af8ef).
5. **Có exception không ai bắt.** Lỗi ghi TCP nổ muộn trên `socket.done`. Sửa: bắt lỗi rồi đóng link; bắt cả lỗi
   handler datagram. Lời nhắn không mã hoá được (NaN trong JSON) thì bỏ, không đóng link (a82b107b).
6. **Về lại từ nền thì sảnh chết.** iOS thu hồi server socket khi app ở nền. Sửa: `listen(onError:)`; sảnh dừng khi
   `paused`, mở lại khi `resumed`, lấy cổng mới.
7. **Hiệu ứng đến trễ 40 ms sau ảnh chụp.** Do Nagle. Sửa: `tcpNoDelay = true`.
8. **Rò multicast lock và server socket.** Do `start` lỗi giữa chừng. Sửa: `start` tự dọn rồi ném lại lỗi.
9. **Báo nhầm "khác phiên bản".** Máy kia tự khoá màn hình, sảnh của nó đóng link. Đóng link xoá cờ "cùng bản", mà
   `challenge()` lại xét cờ này trước `link.closed`. Sửa: xét `closed` trước (báo `lost`); chưa đọc được hello thì
   báo `failed`; chỉ báo `version` khi lệch thật (c9c6391e).
10. **Nối mãi vào một máy đã đi.** Sửa: peer nối hỏng thì ẩn đi tới lần nó quảng bá sau.
11. **Wi-Fi công ty: Bluetooth nối được, Wi-Fi không ai thấy ai, dù đủ quyền** (TestFlight, 2026-12-02). Router văn
    phòng, mạng khách, mesh lọc multicast (mDNS) nhưng vẫn cho unicast. Bonjour **không báo lỗi** trường hợp này:
    không ai trả lời trông y hệt không ai mở game, sảnh "đang tìm" mãi. Cách xác định trên Mac cùng mạng:
    `dns-sd -B _companion-link._tcp local.` chỉ thấy chính máy mình, còn `ping` tới máy khác (lấy từ `arp -an`) thông.
    Sửa: thêm mã phòng `ManualDiscovery` (`manual_discovery.dart`, `room_code.dart`): mã 5 số = 16 bit thấp IPv4 Wi-Fi,
    máy nhập mã ghép 16 bit cao của nó; hỏi thăm unicast `who`/`here` qua cổng UDP cố định `kRoomPort`, hỏi lại 2 s,
    6 s im thì bỏ; `LanTransport` gộp hai nguồn (`mergePeers`, trùng id giữ bản Bonjour) và lộ `RoomCodes`. Sảnh Wi-Fi
    vắng 8 s thì hiện lời dặn kèm nút Bluetooth và nút mã (`room_code_card.dart`). Không dò cả dải địa chỉ, không xin
    entitlement multicast (router vẫn chặn), không QR (người dùng chốt) (c4c2c42f).

## Vòng đời sảnh

11. **Quảng bá ma, socket mở mãi.** `stop` được gọi lúc `start` chưa xong. Sửa: xếp mọi start/stop vào một chuỗi
    future; start bị một stop sau vượt qua thì bỏ. Đường BLE thêm `CancellableStart` (2f1af8ef, 2905d801).
12. **Máy kia báo mất kết nối khi mình kéo Control Center.** Sảnh rời khi `paused`/`hidden` (không có màn trận) và
    quay lại khi `resumed`. Sửa: màn trận **bỏ qua `inactive`** (Control Center, cuộc gọi đến), vì dừng ở đó là máy kia
    mất kết nối sau 3 s. Ticker theo `TickerMode`, xuống nền thì dừng quét và quảng bá BLE.
13. **Hai bên cùng bấm đấu lại.** Gỡ hoà bằng id sảnh trong hello: bên id nhỏ âm thầm rút và nhận lời thách của bên
    kia. 5 s không có Start thì báo không nối được.
14. **Tự rút lời thách lại bị báo "mất kết nối".** Sửa: rút thì im lặng (lý do `_withdrawn`). Nhận `ByeMsg` thì báo
    "<tên> đã rời", không báo "mất".
15. **Bị thách lúc đang bận.** Tự từ chối với lý do `busy`, trừ lời thách đấu lại đi trên link của trận hiện tại.
    Chờ trả lời 30 s; bên thách chờ 32 s.
16. **Mất lời nhắn lúc chuyển từ sảnh sang trận.** `LinkInbox` giữ hàng chờ tới khi màn trận gắn handler.

## Đồng bộ trận

17. **Guest bị báo mất kết nối trước khi đấu sĩ kịp hiện.** Ping 1 Hz gặp rơi gói. Sửa:
    - host gửi nhịp 250 ms;
    - chỉ gói giải được mới tính là còn sống;
    - `stop()` xoá chạm host còn giữ;
    - guest gửi lại theo nhịp, chữa chạm "nhấc tay" bị rơi (ce42b261).
18. **Lệch toạ độ giữa hai cỡ màn, guest crash vì gói hỏng.** Sửa: y tính theo mặt đất; guest kẹp chỉ số; kiểm ảnh
    chụp (số hữu hạn, enum trong miền, hướng mặt khác 0) (82b5c905, 70c3e4a3).
19. **Buffer guest lệch khi có hit-stop.** Giờ game dừng lúc hit-stop. Sửa: ảnh chụp dùng giờ thật (Stopwatch).

## BLE

20. **Write-without-response trên Darwin "xong" ngay rồi rơi gói âm thầm khi hàng chờ CoreBluetooth đầy.** Cửa sổ ghi
    phía Dart không hãm được. Đo được: 370 B ở 30 Hz dồn hàng chờ 180 ms; dừng-và-chờ thì rơi 19–62% ảnh chụp. Sửa:
    - ảnh chụp gọn 160–196 B;
    - tự đo hàng chờ qua ack của gói nhanh;
    - ngân sách theo loại gói;
    - `ShotRate` 30↔20 Hz có chống dao động (6baa4f5c, 02454204, 296972fb).
21. **Trên Mac: trễ tăng, hàng chờ dồn.** App Nap bóp timer. Sửa: tắt App Nap trong `MainFlutterWindow.swift`.
22. **Peripheral Apple không nhận được event ngắt kết nối.** Sửa:
    - keepalive (lời nhắn tin cậy rỗng mỗi 1 s) + 3 s im lặng là mất, áp cho mọi trạng thái chờ;
    - central đóng thì bỏ đăng ký notify trước (giới hạn 1 s) rồi mới ngắt (238b274c, 0471c6e9).
23. **Gói đến lộn thứ tự (Darwin gộp write).** `bluetooth_low_energy_darwin` 6.2.1: nhiều write-without-response đến
    thành một value, mỗi lần chèn ở offset 0, nên gói sau đứng trước. Sửa:
    - prefix 2 byte độ dài;
    - `splitWire` chỉ tách khi đúng là ghép của ≥2 khung;
    - trên Apple thì đảo lại thứ tự;
    - **đổi họ UUID** (0471c6e9).
    Luật: mỗi lần đổi cách đóng khung thì đổi họ UUID, để bản cũ và bản mới không thấy nhau.
24. **Khung cũ của central trước lọt vào pipe mới.** Peripheral Apple không cắt được central. Sửa: bỏ khung đến trước
    khi đăng ký, ngay trước mọi await; giữ tối đa 32 khung sớm trong khoảng từ đăng ký tới lúc trả lời độ dài notify.
25. **Treo hoặc mất callback trên Android.** Plugin Android không xếp hàng thao tác GATT, notify ghi đè callback đang
    chờ. Sửa:
    - mỗi pipe ghi lần lượt từng gói;
    - đọc presence trên pipe đang đấu thì xếp sau các lần ghi;
    - thao tác trên cùng một máy xếp chuỗi (`_one`);
    - đóng pipe thì làm hỏng ngay mọi lần ghi còn chờ (3776eebd, ca5e0082).
26. **Lệnh plugin treo vĩnh viễn.** CoreBluetooth connect không có timeout; gọi Darwin sai lúc thì không bao giờ trả
    lời. Sửa: **mọi lệnh có hạn**:

    | Lệnh | Hạn |
    |---|---|
    | read presence | 3 s |
    | open | 4.5 s (dưới 5 s của transport) |
    | disconnect, respond, notify-length | 2 s |
    | serve, advertise, scan | 2 s |

    Lệnh stop chỉ ghi log rồi đi tiếp.
27. **Event ngắt kết nối đến muộn đóng nhầm pipe mới cùng máy.** Sửa: ghi sổ disconnect cũ (`_isLate`, cửa sổ 10 s).
28. **Pipe mở muộn sau khi connect đã bỏ cuộc lúc 5 s vẫn sống.** Sửa: pipe đến muộn thì đóng ngay. Link đến mà không có
    ai nghe cũng đóng ngay (nếu không, keepalive giữ nó sống mãi). Stop thì ngừng nhận link đến trước tiên (14301b7d).
29. **Đọc presence nhận về gói rỗng.** Manager của plugin dùng chung cả app. Sửa: chỉ có một `LeRadio.shared`; mỗi lúc
    chỉ một `BleTransport` giữ radio, sảnh mới dừng chủ cũ và chờ chủ cũ nhả (57e992d6, 2905d801).
30. **Hỏi quyền sai lúc.**
    - Tạo manager trên iOS/macOS là bật hộp xin quyền Bluetooth. Sửa: tạo manager lười trong `ready()`, chỉ khi sảnh
      đi đường không Wi-Fi.
    - Trạng thái "unknown": chờ tối đa 30 s cho người dùng trả lời.
    - Android: xin quyền **trước** khi tạo manager.
    - Đường Wi-Fi không bao giờ chờ hộp xin quyền này.
31. **Tắt rồi bật lại Bluetooth thì sảnh im luôn.** Sửa: `LeRadio` canh cả hai manager. Có chặn thì hiện màn chặn;
    Bluetooth về thì tự mở lại. Bị từ chối quyền thì thêm nút Mở Cài đặt (9c8b8def, 6adc6002).
32. **Pipe nối với độ dài đoán bừa.** Sửa: hỏi độ dài notify hỏng 2 lần thì coi là nối hỏng, không đoán 20 byte.
    Central Android xin MTU 512; Apple tự thương lượng. `maxFrame` chốt lúc tạo pipe, vì Apple không có `mtuChanged`.
33. **Quảng bá hỏng lúc mở sảnh làm hỏng cả sảnh.** Sửa: không cho hỏng sảnh, đi đường thử lại mỗi 3 s.
34. **Test treo dưới giờ giả.** Do stop await việc huỷ subscription. Sửa: stop không await nữa.
35. **Wi-Fi chập chờn làm đường đổi qua lại.** Sửa: chờ 3 lần hỏi liền, bỏ lần không biết; link-local không tính là
    Wi-Fi; cổng hotspot tính là Wi-Fi.
36. **Chỉnh thông số BLE trên máy thật.** Bản profile ghi mỗi giây một dòng cho mỗi link BLE (`fastRtt`,
    `fastBaseRtt`, `fastBacklog`, `shotHz`, `maxFrame`). Bản release im lặng. Kèm app đo phần cứng
    `source/tool/ble_probe_main.dart` (`--dart-define=PROBE_ROLE=`).
37. **Android đổi tên máy người dùng.** `startAdvertising(name:)` của plugin Android gọi `adapter.setName`. Sửa:
    Android quảng bá bằng manufacturer data, không dùng name. Ngân sách gói quảng bá: flags 3 + UUID 128 bit 18 +
    manufacturer data 10 = 31 byte.

## Đã kiểm chứng và chưa kiểm chứng

- **Đã chạy trên máy thật**:
  - BLE iPhone 16 Pro ↔ Mac: một trận đủ (2026-11-01). MTU 515, ảnh chụp gọn 160 B ở 30 Hz, một chiều p50 26–27 ms,
    rơi 0%.
  - Wi-Fi Mac ↔ iPhone.
- **Chưa chạy trên máy thật**: Android (mới có build và test khoá cấu hình). Port sang app mới có Android thì phải báo
  rõ phần này chưa kiểm chứng.
