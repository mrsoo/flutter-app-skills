# Release content and conditional actions

## Evidence and reuse

Maintain a brief fact table in `publish-guide.md` (there is no kit README): value, source, status (verified/proposed/owner decision). Inspect relevant CLAUDE.md, source, credits/settings, configuration and existing project memory before asking the user. Memory paths belong to the active project; do not scan unrelated conversations. Keep user-supplied public contact details in app output, not in this reusable skill.

Known author/email are reusable facts. A missing legal entity does not invalidate the known author; keep legal-name confirmation separate instead of asking for everything again. Never infer membership, team ownership or distribution eligibility from installed development certificates.

## Store content

Read current official sources, record the check date and supporting links:

- Product-page guidance: https://developer.apple.com/app-store/product-page/
- Field limits: https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/
- Device image requirements: https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/
- Review: https://developer.apple.com/app-store/review/guidelines/
- Upload: https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/
- Submit: https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-app/

The validator's baseline limits are name/subtitle 30 characters, promotional text 170 characters, description 4000 characters and keywords 100 UTF-8 bytes. Recheck against Apple; update the checker if requirements change. Explain counts for multilingual keywords rather than treating characters and bytes as interchangeable.

Optimize the first visible description lines and first screenshots around the actual player/user benefit. Select relevant search terms without repeating the full app name or competitor trademarks. ASO copy is an editorial proposal; do not invent search-volume measurements, rankings or conversion gains. EN/VI is a useful default for an English/Vietnamese app when the user has not chosen otherwise; respect the app's actual UI locales and the user's requested markets.

Separate fields for brand/author, legal publisher, copyright and review contact. Metadata source format consumed by the checker:

```json
{
  "bundle_id": "com.jadeforge.sword",
  "support_email": "support@jadeforge.dev",
  "localizations": {
    "en-US": {
      "name": "Jade Sword",
      "subtitle": "Ink sword duels",
      "promotional_text": "Read the blade. Time your parry.",
      "keywords": "parry,ink,combat",
      "description": "Sword duels in a world painted in ink."
    }
  }
}
```

The example is synthetic; discover values for each app. Missing owner-only fields can remain explicitly draft in internal documents. Public pages and final pasted listing text contain no unresolved placeholders.

## Privacy, support and review

Derive policy and review notes from real data flows: local saves, backups, downloads/CDN, nearby discovery/profile exchange, support email, analytics, ads and payments. Describe offline limits precisely. Treat SDK manifests, App Privacy labels and a privacy policy as related but distinct checks. Use current Apple questions for age ratings and content rights, including actual violence or user content. Avoid universal “None” answers.

Document actual crypto implementation. Asset-pack AES implemented outside the OS is additional to HTTPS; propose moving it onto the OS crypto (see SKILL.md, Settle encryption) rather than leaving the Info.plist key unset; leave exemption/legal conclusions to the owner. Never put encryption keys or credentials in the kit, review notes or public website.

Review notes provide concrete navigation, download conditions and multiplayer device/permission requirements. Only say no login is required when verified. First-release guidance should not demand update-only fields.

## Website when requested

A policy draft is not a public URL. For an authorized deployment, reuse the user's selected provider/account. For Firebase, inspect the CLI login and project list, identify the intended project, and avoid overwriting unrelated hosting sites. Creating a new project/site follows the deployment scope and applicable approval rules. Deploy only an explicitly prepared static public directory, never the entire docs folder, source repository, private audit or screenshot kit.

Reuse known author/contact. Describe hosting-related data processing if applicable; use no analytics or client Firebase SDK unless requested. Verify public privacy/support URLs return the intended HTML without login, then update metadata and the guide. If deployment fails, retain the local files and report that no public URL was verified. Do not repeatedly create resources after ambiguous results; inspect existing state first.

## Developer controls and publishing

Only change app release flags when requested. If main is release and a separate branch keeps dev tools, preserve that split and verify both refs without blindly merging the release flags back. Use the user's current directory/worktree preference; the skill itself grants no worktree, push or publishing authorization.

The guide starts with the file the user should read, followed by App Store Connect field mapping and links to copyable content. For screenshots, name the slot exactly as App Store Connect labels it (currently "iPhone with Dynamic Island (medium display)", 1206×2622) and give the folder of images sized for that slot. Tabs for iPad, Apple Watch or other device classes the binary does not support are not filled; tell the user to report it if a slot still demands images after the build is attached. Explain that browser forms do not replace building/signing/uploading the binary from supported tools. Include Xcode/Transporter instructions appropriate to the stack and verified account, followed by build processing, TestFlight, selecting the build, review notes, questionnaires, price/territories, submit and manual/automatic release.

A new bundle ID or signing account needs matching App ID/signing on that account. If a team is unknown, leave it unselected; do not guess from another project. State remaining in-app privacy-link or binary validation work separately from completed website/docs work. Never call the whole app store-ready merely because this kit is complete.
