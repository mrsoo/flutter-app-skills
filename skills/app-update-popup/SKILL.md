---
name: app-update-popup
description: Use when a Flutter iOS app has no "new version on the App Store" prompt, when the user asks for an update popup / "popup cập nhật" / "báo bản mới", or when building, uploading or releasing any iOS app (TestFlight, App Store, "build testflight", "phát hành") — check the app has this prompt and remind the user if it does not.
---

# Popup "Đã có bản mới" (App Store, không backend)

## Tổng quan

App hỏi trang tra cứu công khai của Apple `itunes.apple.com/lookup?bundleId=…` xem App Store đang bán bản nào. Mới hơn bản đang cài thì hiện popup "Đã có <App> X" kèm **mục "Có gì mới" của App Store**, nút Để sau / Cập nhật (mở App Store). Không cần server, không thêm gói pub.

Rút từ hai app iOS đã phát hành (Kinbook, Twang). Code mẫu đã chạy thật, kèm test: `reference/` cạnh file này.

## Khi nào dùng

- Người dùng bảo thêm popup cập nhật / báo bản mới vào app.
- **Mỗi lần build/upload/phát hành app iOS** (TestFlight, App Store) của bất kỳ project nào: kiểm tra app đã có chưa (`bash <thư mục skill này>/scripts/check.sh <thư mục app>`). Chưa có thì **nhắc người dùng** một dòng, đề nghị thêm; không tự thêm khi chưa có lệnh.
- Android (Google Play) không thuộc skill này.

## Cách làm (Flutter)

1. Chép `reference/app_update.dart`, `reference/update_dialog.dart` vào `lib/core/update/`; `reference/app_update_test.dart` vào `test/update/`.
2. Đổi mọi `CHANGE_ME`: bundle id, **Apple ID số** của app (App Store Connect → App Information), tên package trong test, widget gốc, chữ tiêu đề. Màu/font/import theo theme của app.
3. Cần sẵn: `package_info_plus` (bản đang cài), `url_launcher` (mở App Store), `shared_preferences` (lưu trạng thái). App không có thì thêm 3 gói này — không thêm gói nào khác (không `upgrader`, `new_version_plus`, `http`).
4. Chuỗi l10n: chèn `reference/l10n/app_en.arb.part` và `app_vi.arb.part` vào **cuối** file `.arb`, trước dấu `}` (thêm dấu phẩy sau khoá cũ cuối cùng; đổi `<App>`), chạy `flutter gen-l10n`.
5. `main.dart`, **sau** khi đã có prefs, không IO trước `runApp`: tạo `AppUpdateService.instance` (null ở chế độ demo/chụp màn hình), `language` = ngôn ngữ giao diện app đang dùng ('vi' hoặc 'en'), `installedVersion: installedIosVersion`, `fetch: httpFetchText`.
6. Bọc màn chính bằng `UpdateAnnouncer(service:, busy:, child:)` — nằm **dưới** splash, trong `MaterialApp`. `busy` = đang phát/ghi/tập thì không chen popup.
7. Màn Cài đặt / Giới thiệu: dòng "Có bản X · Cập nhật" khi `available != null` (người đã bấm Để sau vẫn tìm lại được).
8. Chạy test, chụp popup (flutter test + font thật), thử thật: `curl "https://itunes.apple.com/lookup?bundleId=<id>&country=vn&lang=vi_vn&t=$(date +%s)"`.

## Luật phải giữ (đều có trong code mẫu)

| Luật | Vì sao |
|---|---|
| Popup lấy **`releaseNotes`** ("Có gì mới") và gửi `lang=vi_vn`/`en_us` theo **ngôn ngữ giao diện** | Không có `lang` Apple trả tiếng của cửa hàng (jp → tiếng Nhật) |
| Đổi ngôn ngữ giao diện thì hỏi lại ngay, không chờ hạn | "Có gì mới" phải theo ngôn ngữ mới |
| Mỗi lần hỏi gắn `t=<thời gian>` | Máy chủ Apple giữ câu trả lời cũ cả ngày sau phát hành (đã gặp thật 2026-12-17: `vn` vẫn báo bản cũ khi cửa hàng đã bán bản mới) |
| Hỏi tối đa 6 giờ/lần; lỗi mạng thì im lặng, **không** ghi giờ đã hỏi | Lần mở sau hỏi lại |
| So phiên bản từng số, thiếu số = 0 | Apple có thể trả `1.0` cho bản `1.0.0` |
| Popup **một lần mỗi bản** (`markShown`); không có nút "Bỏ qua bản này", không nhắc hằng ngày | Thiết kế đã chốt, dùng thật ở Kinbook; dòng trong Cài đặt thay cho nhắc lại |
| Chỉ hiện ở màn chính (`Navigator.canPop() == false`) và khi không bận; không được thì để lần mở sau | Không đè lên màn đang dùng |
| Chỉ iOS (`Platform.isIOS`), bản đang cài null thì không hỏi | Trang tra cứu này chỉ có cho App Store; Google Play cần cách khác (In-App Updates), skill chưa làm |

## Nhắc người dùng khi phát hành

- Popup lấy chữ từ ô **"What's New in This Version"** trên App Store Connect: phát hành bản mới phải điền ô này (VI + EN), để trống thì popup chỉ có dòng "Bạn đang dùng bản …".
- Chức năng chỉ có tác dụng **từ bản thứ hai có nó**: người đang dùng bản chưa có code sẽ không thấy popup.
- Bản đã phát hành trên App Store thì không nhận thêm build cùng số phiên bản: tăng phiên bản (1.0.0 → 1.0.1) trước khi build.

## Lỗi hay gặp

- Gọi `PlatformDispatcher.instance` trong `main.dart` mà không import `dart:ui` → dùng `WidgetsBinding.instance.platformDispatcher`.
- Ghi lại file `.arb` bằng `json.dump` làm đổi định dạng cả file → chỉ chèn khoá mới vào cuối.
- Đặt `UpdateAnnouncer` ngoài `MaterialApp` → không có Navigator, popup không hiện.
