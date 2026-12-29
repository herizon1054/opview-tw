#!/usr/bin/env bash
# 把 flutter build ios --release --no-codesign 的結果檢查後打包成「沒有簽章」的 IPA（macOS 用；CI 與本機共用）
# 輸出 dist/opview-ios-<commit>-unsigned.ipa；安裝前要用自己的 Apple ID 簽章，見 IOS_zh-TW.md
set -euo pipefail
# 變數一律寫成 ${x}：macOS 內建的 bash 3.2 會把緊接在後面的中文標點當成變數名稱
cd "$(dirname "$0")/.."

app=build/ios/iphoneos/Runner.app
[ -d "${app}" ] || { echo "找不到 ${app}，先執行 flutter build ios --release --no-codesign"; exit 1; }

# 少了這些檔案，App 編得過但功能會失效
missing=0
for f in Runner Info.plist \
         detector \
         Frameworks/App.framework/flutter_assets/assets/map \
         Frameworks/MapLibre.framework \
         Frameworks/WebRTC.framework; do
  if [ -e "${app}/${f}" ]; then echo "有：${f}"; else echo "缺少：${f}"; missing=1; fi
done
ls -l "${app}/detector" || true
for f in android/app/src/main/assets/detector/*; do
  [ -e "${app}/detector/$(basename "${f}")" ] || { echo "缺少模型：$(basename "${f}")"; missing=1; }
done
[ "${missing}" = 0 ] || exit 1

ver=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${app}/Info.plist")
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${app}/Info.plist")
minos=$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "${app}/Info.plist")
arch=$(lipo -archs "${app}/Runner")
sha=${GITHUB_SHA:-$(git rev-parse HEAD)}; sha=${sha:0:7}

rm -rf dist/ios
mkdir -p dist/ios/Payload
cp -R "${app}" dist/ios/Payload/
ipa="opview-ios-${sha}-unsigned.ipa"
rm -f "dist/${ipa}"
(cd dist/ios && zip -qry "../${ipa}" Payload)

{
  echo "### iOS IPA（沒有簽章）"
  echo "- 分支：\`${GITHUB_REF_NAME:-本機}\`，commit：\`${sha}\`"
  echo "- 版本：${ver}（${build}），最低 iOS ${minos}，${arch}，$(xcodebuild -version | head -1)"
  echo "- 大小：$(du -h "dist/${ipa}" | cut -f1)"
  echo "- 不能直接點開安裝：要先用自己的 Apple ID 簽章，步驟見 \`IOS_zh-TW.md\`"
} | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
