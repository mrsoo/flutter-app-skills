---
name: app-store-kit
description: Use when a mobile app needs App Store Connect documentation, ASO metadata, privacy/support drafts, or promotional screenshots for a release handoff, including requests in Vietnamese for hồ sơ App Store or ảnh quảng bá.
---

# App Store Kit

Produce documents **and actual promotional image files** from verified app behavior. A raw screenshot collection is a source, not a finished promotional set.

## Establish facts

Read project instructions, current source/configuration, existing store material, and relevant Claude project memory. Reuse supplied author, email, URLs and decisions; record their source. Ask only for consequential facts still missing. An author brand and a legal publisher identity are separate fields.

Verify features against code rather than an outdated README. Check bundle ID, signing account, supported devices/locales, version, downloads/offline behavior, permissions, multiplayer, SDK/data flows and monetization. Browse current official Apple references before stating store limits or submission requirements.

Default to local preparation. Uploading builds, submitting for review and releasing are the owner's to run: prepare the `Makefile` targets and say the command, never run `make ios-upload`/`ios-release` yourself (One Blade owner, 2026-11-30). App-code changes, branch integration, Git push, website deployment and account/resource creation follow the user's existing authorization. Preserve requested dev/release branch differences; respect instructions about folders and simulators.

## Settle encryption before the first build

Every upload asks Export Compliance until `ITSAppUsesNonExemptEncryption` is in `ios/Runner/Info.plist`, and a build without it shows **Missing Compliance** until someone answers the questions by hand. Resolve this during the kit run, not after upload:

1. Find every crypto use in shipped code (`grep` for AES, cipher, pointycastle, encrypt, CryptoSwift, OpenSSL, libsodium; inspect pubspec/Podfile/Gradle). Hashing (SHA-256) and OS HTTPS are not the problem.
2. If all encryption is the OS's own (HTTPS via the system, CommonCrypto/CryptoKit on iOS), set `ITSAppUsesNonExemptEncryption` = `NO` and say so in `submission.md`.
3. If the app ships its own encryption (for example asset packs decrypted with a Dart/JS crypto library), do **not** set `NO`: that would be a false declaration. Present it to the owner as a decision with the root fix first: move the decryption onto the OS (CommonCrypto on iOS, javax.crypto on Android) through a platform channel, keep the third-party library only in tests, verify the native code decrypts real packs byte-for-byte, then set `NO`. The alternative (answer "standard algorithms", French declaration or drop France) goes second. Done in One Blade, 2026-11-30.
4. Exemption claims ("only copy protection") are legal judgments: never choose them for the owner.

## Deliverable contract

Every project uses the **same fixed layout**, so kits look alike across apps. The kit folder holds exactly these entries and nothing else:

```
docs/app-store/
  copy-paste.md            the one file the owner fills App Store Connect from
  publish-guide.md         fact table (value, source), status table, build/upload steps, Apple links
  submission.md            review, age rating, privacy, encryption, rights decisions
  privacy-and-support.md   public URLs, hosting, where the page source lives
  metadata.json            machine-readable fields for the checker
  promo-input.json         compositor input; fonts point into the app's own assets
  screenshots/<locale>/<device>/  + provenance.json
  designed/<locale>/<device>/     + index.html, preview.png, manifest.json
```

Outside the kit: capture/generator scripts in `tool/app_store/`, public pages in `site/public/` (+ `firebase.json`, `.firebaserc`), signing in `Makefile` and `ios/ExportOptions-*.plist`, ZIP in `build/app-store/` (never committed).

**Clean up on every run.** Delete anything else in the kit folder: logs, font patches, copied fonts, README/verification/reference notes, old drafts, stale ZIPs, files from an earlier layout. Fold any fact worth keeping into `publish-guide.md` first. If the project keeps store material elsewhere (for example `store/`), move it into this layout and remove the old folder. Mark unavailable components individually inside `publish-guide.md`.

| Artifact | Contents |
| --- | --- |
| `metadata.json` | Machine-readable localized fields for the checker; never the thing the user copies from |
| `copy-paste.md` | **The one file the user fills App Store Connect from**, top to bottom in the order the pages appear: App Information → App Privacy → Pricing and Availability → Version page per locale (screenshot folder, promotional text, description, keywords, support URL, version, copyright) → Build, App Review Information (contact, notes), release choice → Submit. Every pasteable value sits alone in a ```text fence with real line breaks and its character/byte count; choices are written as "Chọn …"; owner-only values (phone) are marked to type in |
| `submission.md` | Review notes, login/demo instructions, factual privacy/age/encryption/rights questions |
| `privacy-and-support.md` | App-specific policy/support text, known contact, public URL or explicit draft status |
| `publish-guide.md` | Exact App Store Connect fields, build-upload prerequisite, URLs, screenshots, remaining owner decisions |
| `screenshots/` | Original images with capture provenance |
| `designed/` | Exported promotional PNGs with localized headlines outside truthful app imagery |
| `designed/index.html`, preview, manifest, ZIP | Visible gallery, review sheet, source/dimension/check records, portable handoff |

See [release-content.md](references/release-content.md) for content and conditional hosting guidance.

## Produce and inspect images

Reuse the app's capture/composition tools when suitable; run them. Otherwise read [promo-tools.md](references/promo-tools.md) and use the bundled compositor. Use truthful captures and approved art/fonts. Fit each device separately, preserve screenshot aspect ratio, and localize copy without inventing translated UI.

**iPhone size rule.** Export the iPhone set at **1206 × 2622** portrait by default: App Store Connect requires the "iPhone with Dynamic Island (medium display)" slot (accepts 1206×2622, 1179×2556 and their landscape forms; observed 2026-11-30). Add a 6.9" set (1320×2868 or 1290×2796) only when the app's version page actually shows a large-display slot. Do this whether the images come from the bundled compositor or from the project's own capture tool. Device group name for iPhone records starts with `iphone`.

Capture type is explicit: physical-device, simulator, widget-render, or mock. Permission to use a simulator follows project instructions. Composing widget renders does not turn them into verified iOS screenshots.

View the contact sheet and full-size representatives of every locale/device group. Inspect each scene for clipping and misleading claims. Fix problems and re-export.

## Verify and hand off

Run `python3 scripts/verify_kit.py <kit-directory>` using the absolute script path resolved from this skill. Check current Apple dimensions separately. Report command results and unverified work.

Return links to **preview/gallery first**, copy-paste content, publish guide and ZIP. Distinguish prepared, published, uploaded and reviewed states.

## Common mistakes

- Asking again for contact information already supplied in memory.
- Delivering captions or raw PNGs while calling promotional images complete.
- Treating no analytics as proof of “Data Not Collected,” or AES as TLS-only.
- Leaving `ITSAppUsesNonExemptEncryption` unset and only describing the crypto in `submission.md`: the owner uploads, sees Missing Compliance and has to rebuild (One Blade, 2026-11-30). Settle it before the first build, see above.
- Claiming archive/TestFlight success from widget tests or public privacy from a local HTML file.
- Exporting only a 6.9" iPhone set (1320×2868): App Store Connect rejects it in the required medium-display slot with "File dimensions are invalid" (Solo Front, 2026-11-30).
- Pointing the user at `metadata.json` to copy from: pasted JSON strings show literal `\n` (Solo Front, 2026-11-30).
- Splitting copy text across many files or folders. The owner wants one `copy-paste.md` read top to bottom; generate it from `metadata.json` and the review notes, check it holds no literal `\n`, and open it for the user.
- Naming a screenshot slot in the guide ("iPhone 6.9\"") that the user's version page does not show. Use the slot label App Store Connect displays.
