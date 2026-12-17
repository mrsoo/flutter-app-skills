# Promotional screenshot tools

## Input and output

Prefer an existing trustworthy project compositor/capture command. The bundled Pillow compositor is a portable fallback for existing PNG/JPEG screenshots; it creates marketing layouts rather than synthesizing gameplay. It requires Pillow plus project-approved TrueType/OpenType fonts. If Pillow is missing, install it in an appropriate isolated Python environment subject to normal permissions; no global Python changes are needed.

Create `promo-input.json` in the kit. Each record is one exported scene in one locale/device group. Source and font paths resolve relative to this JSON; output names resolve under the output directory. Set dimensions from the current Apple requirements. A complete record example:

```json
{
  "brand": "JADE SWORD",
  "font": "../../assets/fonts/Alegreya.ttf",
  "small_font": "../../assets/fonts/BeVietnamPro-Regular.ttf",
  "colors": {"paper": "#eee7d7", "ink": "#201f1b", "accent": "#ad352b"},
  "images": [
    {
      "source": "screenshots/en-US/iphone/01-duel.png",
      "output": "en-US/iphone/01-duel.png",
      "locale": "en-US",
      "device": "iphone",
      "width": 1206,
      "height": 2622,
      "headline": "One thumb.\nA world of duels.",
      "subtitle": "Swordplay made for one hand.",
      "capture_source": "widget-render",
      "ios_release_verified": false
    }
  ]
}
```

Paths/values above are an example, not app defaults, **except the iPhone size**: 1206 × 2622 is the default iPhone export (required "iPhone with Dynamic Island (medium display)" slot). Add separate records at 1320 × 2868 only when the version page shows a large-display slot. `verify_kit.py` rejects iPhone records at other sizes and any locale without a medium-display iPhone image. Add records for all requested scenes, languages and device groups. A typical set has 5–7 scenes per group; follow the user's quantity and Apple's current range rather than requiring 28 images for every app. Storefront-only promotional translations are fine, but a screenshot must show the app's real UI language.

Resolve the skill's own directory first (Claude provides its base path when invoked), then run the interpreter, not the script as an executable:

```sh
python3 <skill-directory>/scripts/compose_promos.py docs/app-store/promo-input.json --output docs/app-store/designed
python3 <skill-directory>/scripts/verify_kit.py docs/app-store --zip build/app-store/store-kit.zip
```

Substitute the absolute skill directory; filenames are real arguments, not shell snippets supplied by the manifest. Output includes `designed/index.html`, `designed/preview.png` and `designed/manifest.json`. The verifier follows relative source paths in that manifest, checks image hashes/provenance, metadata limits, generated gallery links and public-output placeholders, and can create a checked ZIP. It does not certify Apple acceptance, signing, SDK manifests, legal declarations or screenshot-size policy.

## Visual checks

Inspect the preview and one full-size image per locale/device group, plus each scene's typography. The compositor reduces oversized text to fit and fails if it cannot fit; shorten unclear headlines rather than accepting tiny type. Use enough screenshot area to show the feature. Capture a different moment if characters overlap or the controls are illegible. Verify static illustrations and typography do not imply features absent from the app.

Original screenshots stay untouched. A capture made by widget/Flame rendering remains a render after composition. If the source is not release-verified, retain that status in the manifest and handoff. iPad layouts use their own source image and aspect ratio; do not stretch an iPhone image to impersonate an iPad capture.

## Failure handling

Missing source/font, unsafe output path, duplicate output, unknown provenance and text overflow are actionable failures; fix the input and rerun. Source paths may not alias output destinations. Do not replace a failed render with fabricated screenshots or quietly omit a requested locale/device group.
