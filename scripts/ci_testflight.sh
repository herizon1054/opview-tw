#!/usr/bin/env bash
# TestFlight：封裝（archive）→ 用 Apple 雲端憑證簽章 → 直接上傳 App Store Connect（macOS 用）
#   scripts/ci_testflight.sh archive   封裝與檢查，不需要 Apple 帳號
#   scripts/ci_testflight.sh upload    簽章並上傳，需要 ASC_KEY_ID、ASC_ISSUER_ID、ASC_KEY_P8、APPLE_TEAM_ID
# 不需要自己做憑證或描述檔：exportArchive 用 App Store Connect API 金鑰（權限「管理」）使用雲端管理的發佈憑證。
# 不經過 GitHub Artifacts，不受 Artifacts 存放額度影響。
# 變數一律寫成 ${x}：macOS 內建的 bash 3.2 會把緊接在後面的中文標點當成變數名稱
set -euo pipefail
cd "$(dirname "$0")/.."

archive=build/ios/testflight/Runner.xcarchive
bundle=${IOS_BUNDLE_ID:?沒有設定 IOS_BUNDLE_ID}
run=${GITHUB_RUN_NUMBER:-0}
# 同一個版本號每次上傳的 build 都要比之前大：pubspec 的 build 加上 Actions 執行編號，例如 221.250
base=$(sed -n 's/^version: .*+\([0-9]*\).*/\1/p' pubspec.yaml)
# OSM 判定送不送指令給車子：TestFlight 預設不送（見 TESTFLIGHT_zh-TW.md 的退件風險）
control=${OPVIEW_OSM_CONTROL:-false}

do_archive() {
  # 只改 App 自己的 Bundle ID；用 xcodebuild 參數改會連套件的一起改掉，上傳會被拒絕
  sed -i '' "s/PRODUCT_BUNDLE_IDENTIFIER = org.dragonpilot.opview;/PRODUCT_BUNDLE_IDENTIFIER = ${bundle};/" ios/Runner.xcodeproj/project.pbxproj
  flutter build ios --release --no-codesign --config-only \
    --build-number "${base}.${run}" --dart-define="OPVIEW_OSM_CONTROL=${control}"
  # 封裝時不需要開發憑證（那會要求團隊先登記一台 iPhone）：先用本機簽章，匯出時才換成發佈憑證
  xcodebuild archive -quiet -workspace ios/Runner.xcworkspace -scheme Runner -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "${archive}" \
    CODE_SIGN_IDENTITY=- AD_HOC_CODE_SIGNING_ALLOWED=YES CODE_SIGN_STYLE=Automatic \
    DEVELOPMENT_TEAM="${APPLE_TEAM_ID:-}"

  app="${archive}/Products/Applications/Runner.app"
  plist() { /usr/libexec/PlistBuddy -c "Print :$1" "${app}/Info.plist"; }
  bad=0
  [ "$(plist CFBundleIdentifier)" = "${bundle}" ] || { echo "Bundle ID 沒有換成功"; bad=1; }
  [ "$(plist CFBundleVersion)" = "${base}.${run}" ] || { echo "build 編號不對"; bad=1; }
  [ -d "${app}/detector" ] || { echo "缺少辨識模型"; bad=1; }
  [ -f "${app}/PrivacyInfo.xcprivacy" ] || { echo "缺少隱私資訊檔"; bad=1; }
  # Apple 會檢查：套件不能和 App 用同一個 Bundle ID
  dup=$(for f in "${app}"/Frameworks/*.framework; do /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${f}/Info.plist"; done | sort | uniq -d)
  [ -z "${dup}" ] || { echo "套件的 Bundle ID 重複：${dup}"; bad=1; }
  [ "${bad}" = 0 ] || exit 1
  echo "封裝完成：$(plist CFBundleShortVersionString)（$(plist CFBundleVersion)），${bundle}，OSM 指令：${control}"
}

do_upload() {
  : "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${ASC_KEY_P8:?}" "${APPLE_TEAM_ID:?}"
  work=$(mktemp -d)
  trap 'rm -rf "${work}"' EXIT
  (umask 077; printf '%s\n' "${ASC_KEY_P8}" > "${work}/key.p8")
  cat > "${work}/ExportOptions.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>${APPLE_TEAM_ID}</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
P
  xcodebuild -exportArchive -archivePath "${archive}" -exportOptionsPlist "${work}/ExportOptions.plist" \
    -exportPath "${work}/out" -allowProvisioningUpdates \
    -authenticationKeyPath "${work}/key.p8" -authenticationKeyID "${ASC_KEY_ID}" -authenticationKeyIssuerID "${ASC_ISSUER_ID}"
  {
    echo "### 已上傳到 App Store Connect"
    echo "- build：${base}.${run}，Bundle ID：${bundle}"
    echo "- Apple 處理完會寄信，之後到 App Store Connect → TestFlight 送審，步驟見 \`TESTFLIGHT_zh-TW.md\`"
  } | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
}

case "${1:-}" in
  archive) do_archive ;;
  upload)  do_upload ;;
  *) echo "用法：scripts/ci_testflight.sh archive|upload"; exit 1 ;;
esac
