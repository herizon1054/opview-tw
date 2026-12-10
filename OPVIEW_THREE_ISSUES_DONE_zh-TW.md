# opview 三個問題：修改紀錄（2026-11-28）

> **2026-12-10 更新**：opview 已整個拿掉實驗模式（E2E）切換按鈕，comma 端 `/api/experimental_mode` 端點、`common.py` 實驗模式函式、`COMMA_EXPERIMENTAL_ENDPOINT_zh-TW.md`、dp `test_experimental_mode.py` 一併移除，不用再移植。下文關於實驗模式按鈕 / 端點的內容僅為歷史紀錄。

對應 `OPVIEW_THREE_ISSUES_zh-TW.md` 的三節。這份只記「改了什麼、怎麼驗證、還沒驗證什麼」。

---

## 1. 錄影產生空檔

| 檔案 | 修改 |
|---|---|
| `third_party/flutter_webrtc/android/src/main/java/com/cloudwebrtc/webrtc/record/VideoFileRenderer.java` | 換成附件版本：編碼器改在 render thread 非同步初始化（IDLE / INIT / READY / FAILED），依序嘗試所有支援 Surface 輸入的 H.264 編碼器（硬體優先，`createByCodecName`），每次失敗都 `cleanupEncoderTry()`，log 改走 `Logging.w/e`，略過 `BUFFER_FLAG_CODEC_CONFIG`，`mediaMuxer.release()` 一定執行。**另外加了**：`release()` 先在 EGL context 還在時釋放 `frameDrawer` / `drawer`（GL 物件），再 `cleanupEncoderTry()`。 |
| `third_party/flutter_webrtc/OPVIEW_PATCH_zh-TW.md` | 新增第 2 節「錄影」：症狀、原因、修法、App 端、驗證狀態。 |
| `lib/services/webrtc_native_log.dart` | 原生 log 篩選加 `encoder|record|muxer|VideoFileRenderer`，錄影相關 log 會進 App log。 |
| `lib/services/assistant/road_capture.dart` | 錄影 8 秒後檔案仍是 0 byte → 自動停止並提示「錄影沒有啟動成功」；停止時 0 byte → 刪檔，提示「錄影沒有啟動成功，已經停止，沒有存檔」或「沒有錄到畫面，所以沒有存檔」；存相簿失敗提示「錄影存檔失敗，沒有存到相簿」。 |

驗證：Java 用 stub 跑 javac 編譯通過；**還沒在手機上錄過**。如果手機上仍是空檔，新的 log 會顯示是哪一個編碼器、哪一步失敗；下一步可以加 ByteBuffer 輸入的備援。

---

## 2. 實驗模式切換失敗

### comma 端（:5088）

| 分支 | 檔案 |
|---|---|
| openpilot-dplcc、openpilot-dp0111pre | `dragonpilot/dashy/serverd.py`、`dragonpilot/dashy/tests/test_experimental_mode.py`（兩個分支檔案相同） |
| Candy0707/openpilot `test` | `openpilot/sunnypilot/opview/opviewd.py`、`openpilot/sunnypilot/opview/tests/test_opviewd.py` |

- **IPv4 / IPv6 都聽**
  - dp serverd：`web.run_app` 改成 `AppRunner` + 每個位址一個 `TCPSite`，預設 `0.0.0.0` 與 `::`（asyncio 對 IPv6 socket 會設 `IPV6_V6ONLY`，兩個不互搶）。某個位址綁不上只記 warning，至少一個成功就繼續；SIGINT / SIGTERM 照樣執行 `on_cleanup`（與 `run_app` 相同）。`--host` 可重複指定。
  - sp opviewd：預設 `--host ::`，IPv6 socket 設 `IPV6_V6ONLY=0`（同一個 socket 收 IPv4）；系統沒有 IPv6 時自動改聽 `0.0.0.0`。
- **GET 回報能不能開**：多帶 `reason`；可以開時是空字串。`available` 判斷不變（alpha long → `AlphaLongitudinalEnabled`，否則 `CarParams.openpilotLongitudinalControl`；從未發動 = 不能開）。
- **POST**：不能開回 **403**；只有「尚未確認實驗模式說明」回 409。仍然不寫 `ExperimentalModeConfirmed`。

### App 端

| 檔案 | 修改 |
|---|---|
| `lib/services/comma_host.dart`（新） | IPv4 / IPv6 判斷；`withCommaHost`：手上是 IPv6 而且知道 IPv4 時先試 IPv4，連不到（被拒 / 沒路由 / 逾時）才試下一個；comma 有 HTTP 回應時不換位址。 |
| `lib/services/connection_manager.dart` | 記住最近一次看到的 IPv4（mDNS、區網掃描、快取）；新增 `commaApiHost`（IPv4 優先）。找到的 comma 只有 IPv6 時，搜尋多留 20 秒等區網掃描找到 IPv4（WebRTC 照常用 IPv6 連線）。 |
| `lib/app.dart` | 主畫面（車型、裝置設定）與道路畫面（實驗模式、Auto Hold、OP 設定）改用 `commaApiHost`。 |
| `lib/services/comma_experimental_api.dart` | 新增 `getCommaExperimentalStatus`（`available` / `reason`）、`CommaExperimentalRefused`（403 / 409）；get / set 都走 `withCommaHost`。 |
| `lib/services/comma_models_api.dart`、`comma_auto_hold_api.dart` | 也走 `withCommaHost`。 |
| `lib/selfdrive/ui/onroad/augmented_road_view.dart` | 進入畫面約 1 秒後、每次串流重新連上時 GET 一次；`available == false` 時按鈕變灰「實驗 不可用」，按下只顯示原因、不送 POST，並在背景再讀一次；POST 被 403 拒絕時也變灰；實驗模式已開著時仍可以關。按鈕開 / 關狀態仍以 `selfdriveState.experimentalMode` 為準。 |

相容性：
- 舊版 comma 沒有 `available`：維持原本行為（照送 POST，comma 回 409 時顯示原因）。
- 有 `available` 但沒有 `reason`（2026-11-28 以前的 dp / sp 版本）：按鈕一樣變灰，顯示通用原因「此車目前無法開啟實驗模式（未使用 openpilot 縱向控制，或尚未發動過）」。

---

## 3. TDX 金鑰 Token HTTP 400

| 檔案 | 修改 |
|---|---|
| `lib/services/tdx/tdx_auth.dart`（新） | `cleanTdxCredential`（去掉空白、換行、全形空白、零寬字元、BOM）、`parseTdxTokenError`（Keycloak `error` / `error_description`）、`tdxTokenErrorMessage`（依代碼）、`TdxTokenException`。 |
| `lib/services/tdx/tdx_traffic_service.dart` | 用清理過的金鑰；Token 失敗時 log 只記 HTTP 狀態與錯誤代碼（不記金鑰），清掉 Token 快取，顯示依代碼的訊息。 |
| `lib/services/parking/parking_api.dart` | Token 請求失敗與查詢資料失敗分開處理：Token 失敗清掉記憶體與 `parking_token_v3` 快取，訊息與路況相同；資料 API 的錯誤照舊。 |
| `lib/services/parking/parking_config.dart` | 儲存金鑰時清理（原本只有 `trim()`）。 |

訊息對照：

| 情況 | 顯示 |
|---|---|
| `invalid_client` | TDX 金鑰錯誤：Client ID 或 Client Secret 不正確（請確認沒有對調，重新從 TDX 會員中心複製） |
| `unauthorized_client` | TDX 金鑰沒有權限：帳號可能還在審核中，或這組金鑰已停用 |
| `invalid_request` | TDX 金鑰欄位不完整：請確認兩個欄位都有填 |
| HTTP 429 | TDX 額度已滿 |
| HTTP 401（沒有錯誤代碼） | TDX 認證失敗，請檢查 Client ID 與 Client Secret（沿用停車查詢原本的訊息） |
| HTTP 403（沒有錯誤代碼） | 查詢失敗／IP鎖定：請確認 IP 或帳戶權限（403 不一定代表 IP 已鎖定）（同上） |
| 其他 | TDX 金鑰錯誤或未授權（HTTP 狀態碼） |

---

## 測試

| 位置 | 測試 | 狀態 |
|---|---|---|
| comma dp | `dragonpilot/dashy/tests/test_experimental_mode.py`（403 / 409、`reason`） | stub 環境 4 passed |
| comma dp | `serve()` 雙協定（沙箱沒有 IPv6 → 驗證到「IPv6 綁不上只聽 IPv4」與 SIGTERM 會跑 `on_cleanup`） | 手動跑過 |
| comma sp | `openpilot/sunnypilot/opview/tests/test_opviewd.py`（403 / 409、`reason`、雙協定） | stub 環境 11 passed；雙協定測試在沒有 IPv6 的環境會 skip |
| App | `test/comma_experimental_api_test.dart`、`test/comma_host_test.dart`、`test/tdx_auth_test.dart` | **沒有 Flutter SDK，尚未執行** |

請在 Windows 執行：

```powershell
flutter analyze
flutter test
flutter build apk
```

comma 上確認：

```bash
ss -ltnp | grep 5088          # dp：0.0.0.0:5088 與 [::]:5088；sp：[::]:5088
curl -g "http://[<comma IPv6>]:5088/api/experimental_mode"
```
