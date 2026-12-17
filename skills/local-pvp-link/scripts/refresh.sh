#!/usr/bin/env bash
# Chụp lại mã nguồn đấu Wi-Fi/BLE từ One Blade vào source/ của skill.
# Dùng: bash scripts/refresh.sh <đường dẫn repo one_blade>
set -euo pipefail
SRC="${1:?Thiếu đường dẫn repo one_blade}"
DST="$(cd "$(dirname "$0")/.." && pwd)/source"
[ -d "$SRC/lib/net" ] || { echo "Không thấy $SRC/lib/net" >&2; exit 1; }

rm -rf "$DST"
mkdir -p "$DST/lib/net" "$DST/test" "$DST/tool" "$DST/native/ios" "$DST/native/macos" "$DST/native/android"
cp "$SRC"/lib/net/*.dart "$DST/lib/net/"
cp "$SRC/lib/game/duel_versus.dart" "$SRC/lib/game/versus.dart" \
   "$SRC/lib/app/screens/duel_lobby_screen.dart" "$SRC/lib/app/screens/room_code_card.dart" \
   "$SRC/lib/app/screens/versus_screen.dart" "$DST/lib/"
cp "$SRC/tool/ble_probe_main.dart" "$DST/tool/"
for t in ble_channel ble_discovery ble_frame ble_link ble_match ble_platform_config ble_radio_le \
         ble_transport_stop ble_versus bonjour_parse lan_link link_timing lobby_controller lobby_screen loopback \
         match_link net_route protocol manual_discovery room_code lan_merge lobby_room_code versus_guest versus_host versus_screen versus_types; do
  [ -f "$SRC/test/${t}_test.dart" ] && cp "$SRC/test/${t}_test.dart" "$DST/test/" || echo "bỏ qua: ${t}_test.dart"
done
cp "$SRC/ios/Runner/AppDelegate.swift" "$SRC/ios/Runner/Info.plist" "$DST/native/ios/"
cp "$SRC/macos/Runner/MainFlutterWindow.swift" "$SRC/macos/Runner/Info.plist" \
   "$SRC/macos/Runner/DebugProfile.entitlements" "$SRC/macos/Runner/Release.entitlements" "$DST/native/macos/"
cp "$SRC/android/app/src/main/AndroidManifest.xml" "$DST/native/android/"
find "$SRC/android/app/src/main/kotlin" -name MainActivity.kt -exec cp {} "$DST/native/android/" \;
cp "$SRC/pubspec.yaml" "$DST/native/pubspec.one_blade.yaml"
# Bản chụp đưa lên repo công khai: tên gói trung tính (com.example.one_blade), bỏ cách xưng riêng.
find "$DST" -type f \( -name '*.dart' -o -name '*.kt' -o -name '*.swift' -o -name '*.yaml' -o -name '*.xml' -o -name '*.plist' \) \
  -exec perl -CSD -Mutf8 -pi -e 's{com([./])[a-z0-9_]+([./])one_blade}{com$1example$2one_blade}g; s{[Tt]hủ trưởng}{người dùng}g' {} +
git -C "$SRC" rev-parse --short HEAD > "$DST/SOURCE_COMMIT"
echo "Đã chụp $(cat "$DST/SOURCE_COMMIT") vào $DST"
