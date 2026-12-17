#!/bin/bash
# Kiểm tra một app Flutter đã có popup báo bản mới trên App Store chưa (skill app-update-popup).
# Dùng: bash check.sh [thư mục app]   (mặc định: thư mục hiện tại)
# Thoát 0 = đã có; 1 = chưa có; 2 = không phải app Flutter.
set -uo pipefail
APP="${1:-.}"
[ -f "$APP/pubspec.yaml" ] || { echo "Không thấy pubspec.yaml trong $APP: không phải app Flutter." >&2; exit 2; }
# Chỉ tìm trong code Dart, bỏ file ngôn ngữ (l10n) cho đỡ nhiễu.
files=$(grep -rls --include='*.dart' --exclude='app_localizations*' "itunes.apple.com" "$APP/lib")
if [ -n "$files" ]; then
  echo "Đã có popup báo bản mới:"
  echo "$files" | sed 's/^/  /'
  # Bundle id trong code phải là một trong các bundle id của project iOS (app chính, không phải widget/test).
  code_id=$(grep -rhoE --include='*.dart' "Bundle[Ii]d *= *'[^']+'" "$APP/lib" | head -1 | sed -E "s/.*'([^']+)'/\1/")
  ios_ids=$(grep -hoE 'PRODUCT_BUNDLE_IDENTIFIER = [^;]+;' "$APP/ios/Runner.xcodeproj/project.pbxproj" 2>/dev/null \
    | sed -E 's/PRODUCT_BUNDLE_IDENTIFIER = "?([^";]+)"?;/\1/' | sort -u)
  if [ -n "$code_id" ] && [ -n "$ios_ids" ] && ! echo "$ios_ids" | grep -qx "$code_id"; then
    echo "CẢNH BÁO: bundle id trong code ($code_id) không có trong project iOS: $(echo $ios_ids)." >&2
  fi
  if grep -rqs --include='*.dart' "CHANGE_ME" "$APP/lib"; then
    echo "CẢNH BÁO: còn CHANGE_ME trong lib/ chưa thay." >&2
  fi
  exit 0
fi
echo "Chưa có popup báo bản mới (không thấy itunes.apple.com trong lib/)."
exit 1
