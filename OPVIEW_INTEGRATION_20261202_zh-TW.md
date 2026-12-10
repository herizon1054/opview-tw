# opview 修改整合清單（2026-11-27 ～ 2026-12-02）

> **2026-12-10 更新**：opview 已整個拿掉實驗模式（E2E）切換按鈕，comma 端 `/api/experimental_mode` 端點、`common.py` 實驗模式函式、`COMMA_EXPERIMENTAL_ENDPOINT_zh-TW.md`、dp `test_experimental_mode.py` 一併移除，不用再移植。下文關於實驗模式按鈕 / 端點的內容僅為歷史紀錄。

> 基準：opview repo commit `b72836b`（v216，2026-11-27 00:18）。
> 範圍：這段期間所有 opview App 端與 comma 端（dplcc、dp0111pre、Candy0707 test）的修改，給整合用。
> 版本號已更新為 **v2.0.17（versionCode 217）**（`pubspec.yaml`、README 更新紀錄）。

---

## 0. 怎麼整合

| 包 | 內容 | 放到哪裡 |
|---|---|---|
| `opview-v2.0.16-integrate-20261202.zip` | 自 `b72836b` 以來所有新增 / 修改的檔案（94 個：程式 59、設定 1（`pubspec.yaml`）、文件 16、`docs/comma_reference/` 18），保留目錄結構；**已含 12-02 尋找愛車（1.10 節）** | 解壓到 opview repo 根目錄覆蓋 |
| `openpilot-dplcc-opview-20261202.zip` | dplcc 要更新的 11 個檔案 | dplcc repo 根目錄 |
| `openpilot-dp0111pre-opview-20261202.zip` | dp0111pre 要更新的 11 個檔案 | dp0111pre repo 根目錄 |
| `openpilot-candy-test-opview-20261202.zip` | Candy test 要更新的 11 個檔案（已含 `openpilot/` 這一層） | Candy repo 根目錄 |

**覆蓋後另外刪除 1 個檔案**（zip 覆蓋不會刪檔）：`lib/services/tdx_support.dart`（見 1.12）。

建議順序：
1. comma 端三個分支先更新（含 C++，要重新編譯）。尋找愛車只改 App，comma 端不用動。App 新功能（專業模式除錯通道、實驗模式不可用變灰、:5088 IPv6）需要新版 comma 端；舊版 comma 端 App 也能用，只是這些功能沒有資料。
2. opview 覆蓋後執行：
   ```
   flutter pub get
   flutter analyze --no-fatal-infos
   flutter test
   ```
3. 實車照第 6 節的清單確認。

> 這份清單取代今天陸續給的各個小包（`opview-debug-header`、`opview-ping-fix`、`*-stream-fix`、`*-opview-unified-*`、`*-opview-20261201c` 等），以這次的包為準。

---

## 1. App 端功能修改

### 1.1 專業除錯模式（2026-11-27 起，新功能）

**設定位置**：顯示設定 → 開發者選項（「關於 opview」連點三下）→「專業模式」，和「測試模式」並排。總開關打開後，下面八個區塊各自開關（預設全開）：雷達點（全部 / 動態 / 靜態）、前車目標、方向燈 / 盲點、轉向角 / 橫向加速度、onroadEvents 警示、加速度趨勢圖、裝置狀態、除錯區塊。只有直向顯示；專業模式一律不用「3D 道路畫面」。

**直向道路畫面**（`sp_onroad.dart`，照 Candy0707/openpilot master 的 sunnypilot onroad UI）：
- sunnypilot HUD：車速、MAX 框、實驗模式鈕（`SpHud`，2026-11-28）
- 前車原版紅色三角 chevron、原版路徑顏色（`model_renderer.dart` spStyle）
- 雷達點（除錯通道 0–120 m 點雲）、前車目標（leadsV3 信心度）
- 方向燈 / 盲點圖示（新增 `assets/icons/turn_signal_left.png`、`blind_spot_left.png`）
- 轉向角 / 橫向加速度、onroadEvents 警示框（含 sunnypilot 的 onroadEventsSP）

**直向下方面板**（`portrait_panel.dart`、`debug_overlay.dart`）：不顯示儀表卡片、LINE、停車查詢，改成：
- 加速度趨勢圖（aEgo / 控制命令 / 實際送出，10 秒）
- 裝置狀態（CPU 溫度、RAM、風扇、磁碟剩餘）
- 除錯區塊：錯誤 / 程序事件、對時、端到端延遲、comma 與手機各通道頻寬、雷達點雲俯視圖；右上「分享」輸出完整報告（含 traceback）

**資料通道**（`debug_link.dart`、`webrtc_client.dart`、`connection_manager.dart`、`transport.dart`、`impl/webrtc_transport.dart`）：
- 在同一條 WebRTC 連線多開 label `opviewDebug` 的 data channel（2026-11-28 起可靠、有序）
- 1 Hz ping / pong 對時，算各 service 的端到端延遲
- 接收主通道的 `opviewDebugHealth`（每 2 秒）；comma 說除錯通道已中斷時自動重開（每 15 秒最多一次、每段連線最多 5 次）

**今天（12-01 / 12-02）的修正**：
| 修正 | 檔案 |
|---|---|
| 除錯區塊標題精簡為「專業除錯模式 · 無回應 / 卡住 / 已中斷」，詳細原因只進 log 與分享報告 | `debug_overlay.dart`、`debug_link.dart`（`commaStatus`） |
| 沒連線（OFFLINE / 重連中）不再誤報「comma 未回應」：主通道連上並收到 300 筆（約 2 秒）後才判斷 | `debug_link.dart`（`mainFlowing`） |
| ping 一筆都送不出去（pong 0/0）：flutter_webrtc 可能錯過除錯通道的 open 事件，改成 App 自己記錄開啟狀態（收到 open 事件或任何除錯訊息都算）。**實車已確認**：pong 292/292 | `webrtc_client.dart`（`_debugOpen`） |
| 外觀與介面配色一致（共用面板外框、標題主色、內文白色） | `debug_overlay.dart` |

### 1.2 開發者選項整理（2026-11-30 ～ 12-01）

```
開發者選項（「關於 opview」連點三下）
├ 測試模式
│  ├（測試模式開啟時）TDX 測試模式
│  └（測試模式開啟時）重播測試
└ 專業模式
   └（專業模式開啟時）八個區塊開關
```
- 3D 道路畫面裡的「效能測試」只在測試模式開啟時顯示。
- 「車型 3D 辨識」改名「3D 道路畫面」（避免使用者以為 comma 端能辨識車型），程式註解、log、說明文字全部同步。
- 檔案：`viewer_settings.dart`、`viewer_settings_dialog.dart`、`object_detection.dart`、`detector_perf.dart`、`offline_perf_test_page.dart`、`perf_report_dialog.dart`、`ObjectDetector.kt`、`lane_model_view.dart`、`cluster_hud.dart`、`road_capture.dart` 註解。

### 1.3 取消「公制 km/h」開關（2026-12-01）
- 速度單位固定 km/h；`metric` 唯讀回傳 `true`，載入時刪除舊的 `viewer_metric`。
- 檔案：`viewer_settings.dart`、`viewer_settings_dialog.dart`。

### 1.4 近距離警示：低速條件（2026-12-01）
沒有另外的開關，跟著原本的「近距離警示」。

| 條件 | 一般（原本） | 低速（新增） |
|---|---|---|
| 本車車速 | 20–70 km/h | 1 ≤ 車速 < 20 km/h |
| 視覺信心度 | ≥ 0.2 | ≥ 0.5 |
| 車頭到目標 | < 2 m～3.25 m（隨車速） | < 1.5 m（12-01 03:06 由 2 m 改） |
| 持續 | 連續 5 幀 | 0.5 秒（至少 2 幀） |
| 聲音 | 嗶一聲 | 語音「注意碰撞」（只要開啟近距離警示就有；語速同起步提醒） |
| 冷卻 | 30 秒 | 30 秒，各自計算 |

- 檔案：`proximity_alert.dart`、`alert_sound.dart`、`app.dart`、`viewer_settings_dialog.dart`。

### 1.5 錄影空檔（2026-11-28）
- `third_party/flutter_webrtc/.../VideoFileRenderer.java`：編碼器改在 render thread 非同步初始化，依序試硬體 / 軟體編碼器，失敗原因寫 log。
- `road_capture.dart`：錄影 8 秒後檔案仍 0 byte 就提早停止並提示「沒有啟動成功」；停止時 0 byte 刪檔。
- `webrtc_native_log.dart`：錄影相關原生 log 進 App log；過濾 loopback STUN 失敗、dcSCTP WRONG_SEQUENCE 這類無害訊息（11-30）。
- **還沒在手機上確認**錄影已不再是空檔。

### 1.6 實驗模式按鈕與 :5088 IPv4 / IPv6（2026-11-28 ～ 11-30）
- 新增 `comma_host.dart`：IPv4 / IPv6 判斷；`withCommaHost` 手上是 IPv6 而且知道 IPv4 時先試 IPv4，連不到才試下一個。
- `connection_manager.dart`：記住最近看到的 IPv4，新增 `commaApiHost`（IPv4 優先）；只找到 IPv6 時多搜尋 20 秒等區網掃描。
- `comma_experimental_api.dart`：GET `available` / `reason`；403 / 409 回 `CommaExperimentalRefused`。
- `augmented_road_view.dart`：進畫面與每次重連後 GET 一次；不能開時按鈕變灰「實驗 不可用」，按下只顯示原因。POST 回應與要求不同時，最多等 1.5 秒看 `selfdriveState.experimentalMode` 已切換就算成功（11-30）。
- `comma_models_api.dart`、`comma_auto_hold_api.dart`、`app.dart`：一律走 `withCommaHost` / `commaApiHost`。

### 1.7 TDX 金鑰 Token HTTP 400（2026-11-28）
- 新增 `tdx/tdx_auth.dart`：清理金鑰（空白、換行、全形空白、零寬字元、BOM）、解析 Keycloak 錯誤代碼、依代碼給中文訊息。
- `tdx_traffic_service.dart`、`parking/parking_api.dart`、`parking/parking_config.dart`：用清理過的金鑰；Token 失敗清快取；log 不記金鑰。
- 401 / 403 訊息統一（`tdxAuthFailedMessage`、`tdxForbiddenMessage`）。

### 1.8 其他（2026-11-27）
- 主畫面取消「錄影查詢」「截圖查詢」按鈕（回到四顆；12-02 再加「尋找愛車」，見 1.10）；錄影查詢移到顯示設定 → Gemini 語音助理 →「錄影上限」下方。檔案：`home_page.dart`、`captures_page.dart`、`gemini_settings_dialog.dart`、`VoiceAssistant.kt`（通知權限改在設定畫面詢問）。
- `assistant_overlay.dart`：語音按鈕位置改用 HUD 本身尺寸（側欄顯示時不偏移）。
- `ui_state.dart`：解析專業模式用到的欄位（`selfdriveState.engageable`、`carState.vEgoCluster` / `vCruiseCluster` 等）。

### 1.9 App 端完整檔案清單（程式 59 個）

| 類別 | 檔案 |
|---|---|
| 新增 | `lib/services/parked_car.dart`、`test/parked_car_test.dart`、`lib/services/debug_link.dart`、`lib/services/comma_host.dart`、`lib/services/tdx/tdx_auth.dart`、`lib/selfdrive/ui/onroad/debug_overlay.dart`、`lib/selfdrive/ui/onroad/sp_onroad.dart`、`assets/icons/turn_signal_left.png`、`assets/icons/blind_spot_left.png`、`assets/icons/chffr_wheel.png`、`test/debug_link_test.dart`、`test/sp_onroad_test.dart`、`test/comma_host_test.dart`、`test/tdx_auth_test.dart`、`test/captures_page_test.dart`（12-02 補） |
| 修改 | `lib/app.dart`、`lib/selfdrive/ui/home/{captures_page,home_page}.dart`、`lib/selfdrive/ui/onroad/{assistant_overlay,augmented_road_view,cluster_hud,lane_model_view,model_renderer,portrait_panel}.dart`、`lib/selfdrive/ui/settings/{gemini_settings_dialog,offline_perf_test_page,perf_report_dialog,viewer_settings_dialog}.dart`、`lib/selfdrive/ui/ui_state.dart`、`lib/services/{alert_sound,comma_auto_hold_api,comma_experimental_api,comma_models_api,connection_manager,detector_perf,object_detection,proximity_alert,transport,viewer_settings,webrtc_native_log}.dart`、`lib/services/assistant/road_capture.dart`、`lib/services/impl/webrtc_transport.dart`、`lib/services/parking/{parking_api,parking_config}.dart`、`lib/services/tdx/tdx_traffic_service.dart`、`lib/system/webrtc/webrtc_client.dart`、`android/.../ObjectDetector.kt`、`android/.../VoiceAssistant.kt`、`third_party/flutter_webrtc/android/.../record/VideoFileRenderer.java`、`android/app/src/main/res/xml/update_paths.xml`（錄影查詢 Android 9 以下用的 FileProvider 路徑，12-02 補） |
| 測試修改 | `test/{comma_experimental_api,detector_perf,home_page,lane_junction_heading,proximity_alert,viewer_features,viewer_settings_dialog}_test.dart`（`viewer_settings_dialog_test`：12-02 補，1.4 低速說明多一行「模型信心度」） |

`assets/icons/chffr_wheel.png` 是實際圖檔（不是 LFS 指標），之前從 dplcc 複製過來。

### 1.10 尋找愛車（2026-12-02，新功能）
- 主畫面新增「尋找愛車」按鈕：直向在車型卡片下方獨立一排（下面仍是 2×2）；橫向和其他按鈕同一排五顆（在「離開程式」前）。
- 車輛**打 P 檔**（`carState.gearShifter` 由 P 以外的已知檔位變成 `park`）時，用**手機 GPS** 記錄停車位置，只留最新一筆，存手機本機（SharedPreferences `parked_car_spot`）。剛連上就在 P（檔位還是 unknown）不記錄；持續 P 不重複。
- 定位：`getCurrentPosition` 高精度最多 20 秒；失敗改用 2 分鐘內的最後已知位置；都沒有 → 記錄失敗、保留上一筆。座標不寫 log。
- 點按鈕 → Google Maps **標點**（`/maps/search/?api=1&query=lat,lon`，不自動導航）。
- 按鈕小字：`今天 22:05 記錄` / `記錄位置中…` / `記錄失敗，沿用 …` / `尚未記錄（P 檔自動記錄）`。
- 沒有記錄時提示「尚未記錄停車位置：在 opview 連線中，車輛打 P 檔時會自動記錄」；連點只留一則提示（`clearSnackBars`），開地圖中連點不重複開。
- 限制：檔位只有 opview 連線串流中收得到（主畫面不建立 WebRTC），所以要在 opview 連線中打 P 檔才會記錄。
- 檔案：新增 `lib/services/parked_car.dart`、`test/parked_car_test.dart`、`FIND_MY_CAR_zh-TW.md`；修改 `lib/selfdrive/ui/ui_state.dart`（`parkEvents`）、`lib/app.dart`（訂閱 `parkEvents`，和 1.4 低速近距離警示的修改合併在同一份）、`lib/selfdrive/ui/home/home_page.dart`、`test/home_page_test.dart`。


### 1.11 近距離警示說明排版（2026-12-02）
- 【觸發條件】下分「中高速（20–70 km/h）」「低速（1–19 km/h）」兩組，組名獨立一行、兩組之間空一行；【提醒方式】分別寫「中高速：嗶一聲」「低速：語音『注意碰撞』」；說明不再列 1.6 kHz、【需要】（comma 端 webrtcd）與「語速同起步提醒」。只改說明文字，判斷邏輯不變。
- 檔案：`lib/selfdrive/ui/settings/viewer_settings_dialog.dart`（`_helpProximity`）。


### 1.12 檔案整理（2026-12-02）
- **刪除** `lib/services/tdx_support.dart`：TDX 內建到 App 後已沒有任何程式引用（`TDX_BUILTIN_zh-TW.md` 原本就列為刪除，但檔案還在）。
- 「車型 3D 辨識」改名「3D 道路畫面」時留下的文字瑕疵一起修正：中文緊接「3D」沒有空格（例如「不支援3D 道路畫面」→「不支援 3D 道路畫面」）、重複字「3D 道路畫面畫面」→「3D 道路畫面」。使用者看得到的有：效能測試建議、「此裝置不支援 3D 道路畫面」、自動關閉提示、辨識相關設定說明。只改文字，判斷邏輯不變。
- `android/app/src/main/assets/detector/LICENSE-efficientdet_lite1.txt` 第一行的舊名稱改成「3D 道路畫面」。
- `SHA256SUMS` 全部重新計算：原本少列約 40 個檔案（語音助理、TDX 語音、效能測試、Lite1 模型等 v2.0.11 之後新增的檔案），現在列出 repo 內全部檔案（不含 `.git`）。
- 其他檢查過、**沒有**多餘的：`lib/` 其餘 Dart 檔都有被引用；`assets/perf_test/frames/*.jpg` 由離線效能測試動態載入；`assets/logo.png` 給 `scripts/generate_icons.py` 產生圖示；`docs/comma_reference/` 與其 README 一致。

- **對照 opview-main（`b72836b`）重新檢查後補上**：之前的整合包漏了 `android/app/src/main/res/xml/update_paths.xml`（沒有它，Android 9 以下從錄影查詢開啟錄影會失敗）與 `test/captures_page_test.dart`；`test/orientation_test.dart` 和 main 完全相同，從整合包移除（沒有修改）。
- README「主畫面」功能說明與目錄說明補上尋找愛車。
---

## 2. comma 端修改（三個分支）

### 2.1 共用模組 `system/opview/`（2026-12-01，三個分支同一份）
- `common.py`：opview 開關 `opview_enabled()`（`OpviewEnabled` / `dp_dev_opview` 任一）、:5088 實驗模式與 Auto Hold 的判斷與回應。
- `stream.py`：service 別名、精簡欄位、雷達點、eGPU（UsbGpu / chestnut 自動判斷）、Auto Hold 欄位、主通道訊息組裝、專業模式除錯通道（aiortc / libdatachannel 兩種）。
- `tests/test_opview_shared.py`：20 項。
- 分支差異一律執行時偵測，**不要在單一分支修改**；改 opview repo 的 `docs/comma_reference/shared/` 再複製。目前版本 `OPVIEW_STREAM_VERSION = "2026-12-01c"`。

### 2.2 功能與修正
| 項目 | 說明 |
|---|---|
| 專業模式除錯通道 | 接受 `opviewDebug` 通道；點雲、統計、錯誤、程序、加速度、橫向、事件、裝置、ping / pong；主通道每 2 秒 `opviewDebugHealth`；每一項各自 try |
| 訂閱分批建立 | 除錯通道接上時原本一次建 9 個 sub_sock，改成每一輪 tick 一個，避免主通道停頓；完成時 log `opview debug: subscriptions ready (cost/max/span)` |
| onroadEventsSP 修正 | sunnypilot 的 onroadEventsSP 是 struct（取 `.events`）；一個來源壞掉不影響另一個。**實車已確認** |
| `selfdriveState.engageable` | 專業模式 HUD 實驗模式鈕 |
| :5088 | GET 多 `reason`；POST 不能開回 403、未確認說明回 409；IPv4 + IPv6 雙協定 |
| 串流最大 720p | comma 3 / 3X 1152×720、comma 4 1280×720，三個分支 `loggerd.h` 同一段（comma 3 這點與上游不同，刻意） |
| 只為 opview 時不編碼車內鏡頭 | dp 兩個分支新增（Candy 原本就有）；有人要 driver 鏡頭時 webrtcd 寫 `IsLiveStreaming` 才補開（與上游不同，刻意） |
| Candy test 補欄位 | eGPU、personality、MEM / CPU / TEMP |

### 2.3 各分支檔案

**dplcc、dp0111pre**（11 個，兩個分支內容相同，只有 `common/params_keys.h` 各自保留原本的差異）：
| 檔案 | 說明 |
|---|---|
| `system/opview/__init__.py`、`common.py`、`stream.py`、`tests/__init__.py`、`tests/test_opview_shared.py` | 共用模組（新增） |
| `system/webrtc/webrtcd.py` | aiortc 傳輸層，接共用模組；driver 鏡頭請求寫 `IsLiveStreaming` |
| `dragonpilot/dashy/serverd.py` | :5088 實驗模式 / Auto Hold 交給 `common.py`、雙協定 |
| `system/loggerd/loggerd.h` | 720p |
| `system/loggerd/encoderd.cc` | 延後車內鏡頭編碼 |
| `common/params_keys.h` | 新增 `IsLiveStreaming` |
| `system/manager/process_config.py` | `opview_enabled()` |

**Candy0707 test**（11 個，都在 `openpilot/` 底下）：
| 檔案 | 說明 |
|---|---|
| `system/opview/`（5 個） | 共用模組（新增） |
| `system/webrtc/webrtcd.py`、`system/webrtc/tests/test_opview.py` | libdatachannel 傳輸層與測試 |
| `sunnypilot/opview/opviewd.py` | :5088（實驗模式 / Auto Hold 交給 `common.py`） |
| `system/loggerd/loggerd.h`、`system/loggerd/encoderd.cc` | 720p、`opview_enabled_param()` |
| `system/manager/process_config.py` | `opview_enabled()` |

C++ 有改（`loggerd.h`、`encoderd.cc`、dp 的 `params_keys.h`），覆蓋後要重新編譯。

---

## 3. 文件

| 文件 | 內容 |
|---|---|
| `OPVIEW_PORTING_zh-TW.md` | 移植指南重寫：第 0 節共用模組與新分支步驟、720p、B4、除錯通道（含 8.2.1 分批訂閱）、兩系差異、各分支狀態 |
| `docs/comma_reference/` | 改成 `shared/`、`dragonpilot/`、`sunnypilot/` 三個資料夾；sunnypilot 參考改用 Candy0707 test |
| `DEBUG_MODE_zh-TW.md`（新） | 專業除錯模式完整說明 |
| `OPVIEW_THREE_ISSUES_DONE_zh-TW.md`（新） | 錄影、實驗模式、TDX 三個問題的修改紀錄 |
| `PROXIMITY_ALERT_zh-TW.md` | 低速條件 |
| `FIND_MY_CAR_zh-TW.md`（新） | 尋找愛車說明 |
| `README.md`、`BRANCH_zh-TW.md`、`LANDSCAPE_HUD_zh-TW.md`、`GEMINI_ASSISTANT_zh-TW.md`、`COMMA_EXPERIMENTAL_ENDPOINT_zh-TW.md`、`AUTO_HOLD_BUTTON_zh-TW.md`、`OBJECT_DETECTION_zh-TW.md`、`HELP_LAYOUT_REVIEW_zh-TW.md` | 設定位置、命名、comma 端位置更新 |
| `third_party/flutter_webrtc/OPVIEW_PATCH_zh-TW.md` | 新增錄影修正一節 |
| `SHA256SUMS` | 重新計算 |

---

## 4. 測試

| 位置 | 項目 | 狀態 |
|---|---|---|
| App | `debug_link_test`、`sp_onroad_test`、`comma_host_test`、`tdx_auth_test`、`comma_experimental_api_test`、`proximity_alert_test`、`viewer_features_test` 等 | 沙箱沒有 Flutter；**請在本機跑 `flutter analyze` 與 `flutter test`**。12-01 以前的版本你本機跑過；今天改的 `debug_link.dart`、`debug_overlay.dart`、`webrtc_client.dart` 還沒在本機驗證 |
| App 尋找愛車 | `parked_car_test`（P 檔事件、座標存取、Google Maps 網址）、`home_page_test`（五顆按鈕、連點提示只留一則） | GEMINI 分支 CI 跑過前兩版；最後的連點 / 文字修正與這份合併後的 `app.dart` 還沒在本機跑 |
| comma 共用模組 | `test_opview_shared.py` 20 項 | stub 環境兩種匯入結構都通過 |
| Candy | `test_opview.py` 21 項、`test_opviewd.py` 11 項 | stub 環境通過（IPv6 一項沙箱略過） |
| dp | `test_experimental_mode.py`、`test_auto_hold.py` 8 項；webrtcd 送出 / 壅塞 / 除錯通道 | stub 環境通過；`test_stream_session.py` 需要 aiortc，請在 comma 上跑 |
| dp encoderd | 延後車內鏡頭 | 用 stub 標頭單獨編譯並執行過；完整編譯請在 comma 上 |

---

## 5. 刻意與上游不同的地方

| 項目 | 上游 | 這裡 | 原因 |
|---|---|---|---|
| comma 3 串流尺寸 | 原尺寸 1928×1208 | 1152×720 | 手機硬體解碼器撐不住 |
| `encoderd --stream` | 一律編三顆鏡頭 | opview 開啟時延後車內鏡頭 | opview 不看車內鏡頭，省 CPU |
| dp 區網帶 `bridge_services_in` | — | 允許 | dp 的 bodyteleop 需要 |
| 專業模式 HUD | — | DESIRED STEER 用 `steeringAngleDesiredDeg`；右側只放轉向角 / 橫向加速度；雷達點用除錯通道 10 Hz 點雲 | 見 `DEBUG_MODE_zh-TW.md` 第 5 節 |

---

## 6. 實車確認清單

| 項目 | 狀態 |
|---|---|
| 專業模式 ping / 對時 / 端到端延遲 | ✓ 12-01 20:10 報告：pong 292/292、e2e p50 約 35 ms |
| onroadEvents（含 SP）即時更新 | ✓ 同上 |
| 除錯通道可靠模式、無丟棄 / 壅塞 | ✓ 同上（Candy test） |
| 除錯訂閱分批建立耗時 | 待確認：comma log `subscriptions ready` |
| dp 分支專業模式（aiortc） | 待確認 |
| 串流 720p（comma 3 / 3X / 4） | 待確認 |
| dp 延後車內鏡頭 | 待確認：comma log `stream encoderd: opview only …`；`opview_cpu_probe.py` 量 stream_encoderd |
| 錄影不再是空檔 | 待確認 |
| 實驗模式不可用變灰、IPv6 熱點 | 待確認 |
| TDX 金鑰錯誤訊息 | 待確認 |
| 除錯區塊標題（沒連線不誤報） | 待確認 |
| 尋找愛車：opview 連線中打 P 檔 → 主畫面小字更新 → 點按鈕 Google Maps 標點位置正確 | 待確認 |
| 尋找愛車：室內停車場（收不到衛星）的記錄結果 | 待確認 |
