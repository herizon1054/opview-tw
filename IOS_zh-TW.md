# opview iOS 版說明

日期：2026-12-29　分支：`newmain`

iOS 版和 Android 共用同一份 Flutter 程式，另外補上 iPhone 端的原生程式（Swift）與 GitHub 編譯流程。Android 的行為沒有改變。

---

## 1. 在 GitHub 編譯

1. 打開 repo 的 **Actions** 頁，左邊選 **CI**，按右邊的 **Run workflow**。
2. **Use workflow from** 選 `newmain`。
3. 勾選 **只建置 iOS**，再按綠色的 **Run workflow**。
4. 跑完後點進那一次執行，到最下面的 **Artifacts** 下載 `opview-ios-…`。
5. 解壓縮，裡面是 `opview-ios-xxxxxxx-unsigned.ipa`。

| 勾選 | 會跑什麼 |
|---|---|
| 都不勾 | 測試＋Android APK（和以前相同） |
| 只建置 iOS | 只產生 iOS 的 IPA |
| 同時建置 iOS | 測試＋APK＋IPA |

**費用：** 私人 repo 的 macOS 每分鐘費用約是 Linux 的 10 倍（2026-12 為每分鐘 0.062 美元）。GitHub 免費方案每月附 12 美元額度，全部拿來編 iOS 大約是 190 分鐘。額度用完而且沒有設定付款方式時，GitHub 會停止執行，不會自動扣款。

**編譯結果（2026-12-29，Actions 第 247 次執行）：**

| 項目 | 結果 |
|---|---|
| 程式分析 | 0 個問題 |
| 測試 | 844 項全部通過（含 4 項 iOS 新測試） |
| iOS 編譯與打包 | 成功：2.1.3（221）、arm64、最低 iOS 14、Xcode 26.6，IPA 31 MB，大約 5 分鐘 |
| 上傳 IPA | **失敗：GitHub 帳號的 Artifacts 存放額度已用完** |

**存放額度用完怎麼辦：** 免費方案的 Artifacts 額度是 500 MB，同一個帳號的所有 repo 共用，按「存放大小 × 時間」累計。這時 APK 和 IPA 都編得成，但檔案傳不上來，那次執行會顯示紅色。
- 額度在每個計費週期開始時歸零，日期看 GitHub 的 **Settings → Billing**。歸零後再執行一次即可。
- 現在刪掉舊的 Artifacts 只會讓之後少累計，已經累計的不會退回，所以不會馬上恢復。
- 先下載需要的 APK，再刪掉用不到的舊 Artifacts，下個週期比較不會又用完。

---

## 2. 從 Windows 裝到 iPhone

編出來的 IPA **沒有簽章**，不能直接點開安裝，要先用自己的 Apple ID 簽章。三種做法：

| 做法 | 費用 | 可以用多久 | 適合 |
|---|---|---|---|
| **Sideloadly＋免費 Apple ID** | 免費 | 7 天，到期要重新安裝 | 先試用 |
| **Sideloadly＋Apple 開發者帳號** | 每年 99 美元 | 最長 1 年 | 自己長期使用 |
| **TestFlight** | 每年 99 美元 | 每個測試版 90 天 | 用一個連結給其他人安裝；步驟與退件風險見 [TESTFLIGHT_zh-TW.md](TESTFLIGHT_zh-TW.md) |

### Sideloadly 步驟

1. 在 Windows 安裝 **網頁版** 的 iTunes（從 Apple 網站下載，不是 Microsoft Store 版），再安裝 Sideloadly（sideloadly.io）。
2. 用傳輸線連接 iPhone，在 iPhone 上選「信任這部電腦」。
3. 把 IPA 拖進 Sideloadly，輸入自己的 Apple ID，按 **Start**。
4. iPhone：**設定 → 一般 → VPN 與裝置管理**，信任自己的 Apple ID。
5. iOS 16 以上還要到 **設定 → 隱私權與安全性 → 開發者模式** 打開，手機會重新開機。
6. 打開 opview，依畫面允許「區域網路」與「位置」。沒有允許區域網路就找不到 comma。

**注意：**
- Sideloadly 不是 Apple 的軟體，登入時要輸入 Apple ID。可以另外申請一個專用的 Apple ID。
- 免費 Apple ID 同時最多裝 3 個自簽 App。
- 更新時用同一個 Apple ID 直接覆蓋安裝，設定與金鑰會保留。先移除再裝就會清空。
- Apple ID 密碼、憑證、金鑰不要放進程式碼或貼在對話裡。以後如果要讓 GitHub 直接簽章，憑證與密碼由你自己放到 repo 的 **Settings → Secrets and variables → Actions**。

---

## 3. 功能對照

### iPhone 做不到的（畫面上已經隱藏）

| 功能 | 原因 | iOS 版的處理 |
|---|---|---|
| LINE 通知讀取 | iOS 不允許讀其他 App 的通知 | 顯示設定不列「Line通知顯示」這一頁 |
| 懸浮窗 | iOS 不允許畫在其他 App 上面 | 設定項目隱藏 |
| App 內更新 | iOS 不允許 App 自己安裝新版 | 只顯示目前版本；更新要重新安裝 IPA |
| 離開程式按鈕 | iOS 的 App 不能自己關閉 | 按鈕隱藏；從 App 切換器往上滑掉 |

### 可以用，但做法和 Android 不同

| 功能 | iOS 的做法 | 差別 |
|---|---|---|
| 背景保持連線 | 離開 App 後持續使用定位 | 會多耗電，iPhone 會顯示定位指示；沒有允許位置權限時，離開 App 就會斷線 |
| 語音播報 | iOS 內建語音（zh-TW） | 不用預先合成；聲音可能和 Android 不同，語速是換算的估計值 |
| 提示音輸出 | 跟著目前的輸出（喇叭、藍牙、CarPlay） | iOS 不能強制只從手機喇叭播 |
| 語音助理聆聽 | Apple 語音辨識（zh-TW） | 第一次開啟會先說明資料送給誰，同意才開；再問麥克風與語音辨識權限 |
| 截圖、錄影 | 存到「照片」的 opview 相簿 | 刪除時系統會再問一次；存檔後不跳通知 |
| 3D 道路畫面、號誌辨識 | 同一份模型檔，TensorFlow Lite | 只用 CPU，沒有 GPU / NPU 選項 |
| 離線地圖 | 同一份地圖檔，MapLibre iOS 版 | 無 |
| 氣壓計（高架判定） | CoreMotion | 大約每秒一筆；第一次會問「動作與健身」權限 |
| 螢幕亮度 | 調整整支手機的亮度 | 離開 App 時還原 |
| log 與 OSM 資料位置 | 「檔案」App → 我的 iPhone → opview | 接電腦時 iTunes 的檔案共享也拿得到 |

### 和 Android 相同

影像與 HUD、自動尋找 comma、裝置設定、OSM 判定、TDX 路況與停車場、尋找愛車、起步與近距離提醒、版面與顏色設定。

---

## 4. 還沒有測試的部分

**以下都沒有在真的 iPhone 上跑過。** 目前只確認程式分析、單元測試與 GitHub 編譯。第一次裝好後建議照這個順序看：

1. 連線：同一個 Wi-Fi 能不能找到 comma、影像順不順。
2. iPhone 開個人熱點給 comma 時能不能連上。這裡改過 WebRTC 的網路設定，最需要實測。
3. 切到導航 App 或關螢幕後，提示音與 TDX 語音還在不在。
4. 語音助理、截圖、錄影有沒有存到「照片」。
5. 離線地圖的路名、日夜切換。
6. 3D 道路畫面的速度與發熱。
7. OSM 判定的 log 有沒有寫入。**先只看 log，不要直接相信它會控制車子**。

有問題時到 **顯示設定 → 帳號與工具** 分享 log。

---

## 5. 其他事項

- App 圖示沿用專案裡原本的舊 iOS 圖示，沒有重新產生。
- 最低支援 iOS 14。
- Bundle ID：`org.dragonpilot.opview`（Sideloadly 用免費 Apple ID 簽章時會自動加上字尾）

## 6. 主要檔案

| 檔案 | 內容 |
|---|---|
| `.github/workflows/ci.yml`、`scripts/ci_ipa.sh` | iOS 編譯、檢查、打包 IPA |
| `ios/Podfile`、`ios/Runner.xcodeproj` | 套件與專案設定 |
| `ios/Runner/Info.plist` | 權限說明文字、背景模式 |
| `ios/Runner/AppDelegate.swift` | 註冊各個原生功能 |
| `ios/Runner/Opview*.swift` | 聲音與背景、log、助理、氣壓計、地圖、辨識 |
| `lib/services/app_platform.dart` | Dart 端判斷 iOS，差異集中在這裡 |
| `third_party/flutter_webrtc/ios/` | 熱點連線、擷取畫面的修正（見 `OPVIEW_PATCH_zh-TW.md`） |
| `test/ios_platform_test.dart` | iOS 隱藏項目的測試 |
