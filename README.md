# app-dev-skills

Bộ skill Claude Code dùng khi làm và phát hành app Flutter. Mỗi skill rút từ app đã phát hành thật.

| Skill | Dùng khi |
|---|---|
| [`app-update-popup`](skills/app-update-popup) | Thêm popup "Đã có bản mới" (App Store, không cần server); tự nhắc kiểm tra mỗi lần build / phát hành iOS |
| [`app-store-kit`](skills/app-store-kit) | Soạn hồ sơ App Store Connect: mô tả, từ khoá, quyền riêng tư, trang hỗ trợ, ảnh quảng bá, `copy-paste.md` để điền theo thứ tự |
| [`local-pvp-link`](skills/local-pvp-link) | Đấu hai máy gần nhau không cần server: Wi-Fi (Bonjour + TCP/UDP), không có Wi-Fi thì Bluetooth LE |

## Cài

Trong Claude Code:

```
/plugin marketplace add mrsoo/app-dev-skills
/plugin install app-dev-skills@app-dev-skills
```

Chỉ lấy một skill:

```bash
git clone https://github.com/mrsoo/app-dev-skills.git
cp -r app-dev-skills/skills/app-update-popup ~/.claude/skills/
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

Claude Code skills for building and shipping Flutter apps, each taken from an app already on the store.

- **app-update-popup**: an App Store "new version is out" popup with the store's What's New text, no backend; also
  reminds you on every iOS build or release when an app lacks it.
- **app-store-kit**: App Store Connect release material (description, keywords, privacy, support page, promo shots,
  a `copy-paste.md` filled in page order).
- **local-pvp-link**: nearby two-device versus with no server, over Wi-Fi (Bonjour + TCP/UDP) or Bluetooth LE.

Install with `/plugin marketplace add mrsoo/app-dev-skills` then `/plugin install app-dev-skills@app-dev-skills`,
or copy one folder from `skills/` into `~/.claude/skills/`. Skill text is mostly in Vietnamese.
