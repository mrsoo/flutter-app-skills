# flutter-app-skills

Bộ skill Claude Code cho **app Flutter**: tính năng và phát hành lên App Store. Mỗi skill rút từ app Flutter đã phát hành thật.

Phạm vi: `app-update-popup` và `local-pvp-link` viết cho Flutter (code mẫu Dart, kèm native iOS/Android khi cần); popup cập nhật chỉ cho iOS / App Store. `app-store-kit` dùng được cho mọi app lên App Store.

| Skill | Dùng khi |
|---|---|
| [`app-update-popup`](skills/app-update-popup) | Thêm popup "Đã có bản mới" (App Store, không cần server); tự nhắc kiểm tra mỗi lần build / phát hành iOS |
| [`app-store-kit`](skills/app-store-kit) | Soạn hồ sơ App Store Connect: mô tả, từ khoá, quyền riêng tư, trang hỗ trợ, ảnh quảng bá, `copy-paste.md` để điền theo thứ tự |
| [`local-pvp-link`](skills/local-pvp-link) | Đấu hai máy gần nhau không cần server: Wi-Fi (Bonjour + TCP/UDP), không có Wi-Fi thì Bluetooth LE |

## Cài

Trong Claude Code:

```
/plugin marketplace add mrsoo/flutter-app-skills
/plugin install flutter-app-skills@flutter-app-skills
```

Chỉ lấy một skill:

```bash
git clone https://github.com/mrsoo/flutter-app-skills.git
cp -r flutter-app-skills/skills/app-update-popup ~/.claude/skills/
```

Mở phiên Claude Code mới rồi nói việc cần làm ("thêm popup báo bản mới", "soạn hồ sơ App Store", "đấu qua Wi-Fi /
Bluetooth"), hoặc gõ tên skill.

## Cấu trúc

```
.claude-plugin/      plugin.json + marketplace.json
skills/<tên>/        SKILL.md (nội dung chính), reference/, scripts/, source/
```

---

## English

Claude Code skills for **Flutter apps**, each taken from a Flutter app already on the store. The update popup and the
versus link are Flutter (Dart reference code, plus native iOS/Android where needed); the update popup is iOS / App
Store only. app-store-kit works for any App Store app.

- **app-update-popup**: an App Store "new version is out" popup with the store's What's New text, no backend; also
  reminds you on every iOS build or release when an app lacks it.
- **app-store-kit**: App Store Connect release material (description, keywords, privacy, support page, promo shots,
  a `copy-paste.md` filled in page order).
- **local-pvp-link**: nearby two-device versus with no server, over Wi-Fi (Bonjour + TCP/UDP) or Bluetooth LE.

Install with `/plugin marketplace add mrsoo/flutter-app-skills` then `/plugin install flutter-app-skills@flutter-app-skills`,
or copy one folder from `skills/` into `~/.claude/skills/`. Skill text is mostly in Vietnamese.
