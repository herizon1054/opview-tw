# flutter_webrtc 1.3.0 — opview 修改說明

## 來源
- flutter-webrtc/flutter-webrtc GitHub tag `v1.3.0`（commit `ce76f49 release: 1.3.0 (#1988)`），
  與 opview `pubspec.lock` 鎖定的 `flutter_webrtc 1.3.0` 同版號。
- 未含 `example/`、`test/`、`Documentation/`、`.github/`。
- 未能從 pub.dev 下載發布檔比對 sha256（環境無法連線 pub.dev），以 GitHub release tag 為準。
- 依賴的 libwebrtc：`io.github.webrtc-sdk:android:137.7151.04`（M137，見 `android/build.gradle`）。

## 修改內容

共兩個檔：
1. `android/src/main/java/com/cloudwebrtc/webrtc/MethodCallHandlerImpl.java`：停用 network monitor（本節與下面「為什麼要改」）。
2. `android/src/main/java/com/cloudwebrtc/webrtc/record/VideoFileRenderer.java`：錄影（見最後的「2. 錄影」）。

### 1. 停用 network monitor
`android/src/main/java/com/cloudwebrtc/webrtc/MethodCallHandlerImpl.java`
1. `initialize(...)` 新增參數 `disableNetworkMonitor`，設定 `PeerConnectionFactory.Options.disableNetworkMonitor`。
2. `"initialize"` method call 讀取 `options["disableNetworkMonitor"]`（Boolean），**預設 true**。
   flutter_webrtc 會在第一次呼叫任何 API 時自動 initialize（只帶 `logSeverity`），
   所以預設值必須是 true 才保證生效；需要原行為可傳 `false`。

## 為什麼要改（libwebrtc M137 原始碼依據）
1. `sdk/android/api/org/webrtc/NetworkMonitorAutoDetect.java`：Android 網路清單來自
   `ConnectivityManager.getAllNetworks()`（另可選 WifiDirect）。手機「開熱點」時的熱點介面
   （swlan0 / ap0 / wlan1 等，依廠牌而異）**不是** ConnectivityManager 的 Network。
2. `sdk/android/src/jni/android_network_monitor.cc` `GetInterfaceInfo()`：找不到 Network handle 的介面
   回傳 `available = false`（除非 field trial `WebRTC-AndroidNetworkMonitor-IsAdapterAvailable/Disabled/`）。
3. 同檔 `BindSocketToNetwork()`：就算介面可用，綁定時找不到 Network handle 回傳 `ADDRESS_NOT_FOUND`；
   `rtc_base/physical_socket_server.cc` 對此直接 `return -1` 放棄該 socket。
   → 只開 field trial 不夠，熱點介面仍無法建立 socket。
4. `sdk/android/src/jni/pc/peer_connection_factory.cc`：`options->disable_network_monitor` 為 true 時
   不建立 `AndroidNetworkMonitorFactory` → 無 network binder，BasicNetworkManager 以 getifaddrs 列舉所有介面、
   直接 bind IP → 熱點介面可產生 host candidate。

症狀對照：手機當熱點時 `POST /stream`（Dart 一般 socket）成功，但 WebRTC 只能用行動網路位址，
comma 回不來 → 影像/資料不通（黑畫面），ICE 逾時或 disconnected → 斷線重連。

## 影響與取捨
- 失去 Android 網路切換偵測（WiFi ↔ 行動網路自動切換、依網路類型綁定）。opview 只在區域網路連 comma，
  連線中斷時本來就會重連，影響可忽略。
- 介面類型改由名稱推斷（rmnet → cellular、wlan → wifi，其餘 unknown），`networkIgnoreMask` 預設不忽略任何類型。
- iOS 的修改見文末「iOS」一節；其他平台未修改。

## 驗證狀態
- 已做：Java 檔 tree-sitter 語法解析；以上 libwebrtc M137 / flutter_webrtc 1.3.0 原始碼行為逐一對照。
- 未做：Gradle 編譯、實機熱點測試。實機判斷方式：opview log 的 `ice local` 應出現熱點介面位址
  （例如 `host 192.168.x.1:xxxxx/udp`），`webrtc stats` 的 pair 應為熱點位址 → comma 位址，且 `frames dec` 持續增加。


---

## 2. 錄影（v2.0.16，`record/VideoFileRenderer.java`）

### 症狀（使用者 log，小米手機）
- 開始錄影的瞬間，App 凍結 3～4 秒：log 有 `Probable deadlock … Java_org_webrtc_VideoTrack_nativeAddSink`，以及 `Elapsed time … longer than expected`。
- 停止錄影後暫存 MP4 是 **0 位元組**，也就是 muxer 從來沒有啟動，編碼器沒有任何輸出。
- 同一段時間 WebRTC 影像正常（20 fps、沒有掉包）。

### 原因（1.3.0 原檔）
1. **在解碼執行緒同步初始化編碼器**：`onFrame()` 第一張畫面就同步 `initVideoEncoder()`，最多嘗試「6 解析度 × 4 位元率 × 3 profile」組合，而且每組都 `createEncoderByType`。這段時間卡住 WebRTC 解碼執行緒，主執行緒的 `addSink` 也在等同一把鎖。
2. **只會試一個編碼器**：`createEncoderByType("video/avc")` 永遠回傳同一個。
3. **失敗沒有清乾淨**：configure / start 成功、但 EGL surface 失敗時，沒有釋放 encoder 就接著試下一組，殘留佔住硬體編碼器。
4. **錯誤看不到**：失敗原因只寫 `android.util.Log`，不會進 App 的 log。
5. 編碼器還沒好時，每張畫面仍然 `retain` 後排進佇列。
6. muxer 沒有啟動時，`release()` 不會釋放它。

### 修改
1. **初始化改到 render thread 非同步執行**：`onFrame()` 不再阻塞。編碼器狀態分成 IDLE → INIT → READY / FAILED；不是 READY 時直接丟掉畫面，render thread 落後超過 3 張也丟掉。
2. **逐一嘗試編碼器**：`MediaCodecList(REGULAR_CODECS)` 列出所有支援 `COLOR_FormatSurface` 的 H.264 編碼器，硬體在前、軟體在後，用 `createByCodecName()` 逐一嘗試。
3. **每個編碼器少量嘗試**：
   - 解析度依序是原始、1280x720、848x480、640x360（只用不大於原始的）。
   - 每個解析度先試 Baseline + `KEY_PRIORITY`，再試精簡設定。
   - 位元率用 `getBitrateRange().clamp()` 夾在編碼器範圍內。
   - 軟體編碼器最大 720p、2 Mbps。
4. **每次失敗都完整清理**：依序釋放 EGL surface → input surface → `encoder.stop()` / `release()`。`EglBase.create(…, CONFIG_RECORDABLE)` 只建立一次，失敗就判定這支手機不能錄。
5. **log 改用 `org.webrtc.Logging`**：會經 injectable logger 進到 opview log（`lib/services/webrtc_native_log.dart` 已放行 `encoder|record|muxer|VideoFileRenderer`）：
   - 成功：`recording encoder ready: <名稱> <寬>x<高> <kbps>, N tries, M ms`
   - muxer 啟動：`recording muxer started`
   - 單次失敗：`recording encoder <名稱> <設定> failed at <create|configure|input surface|start|EGL surface>: <例外>`
   - 全部失敗：`recording failed: …`
6. **寫入 muxer**：略過 `BUFFER_FLAG_CODEC_CONFIG`（SPS/PPS 已經在 output format 裡），輸出 buffer 改用 `getOutputBuffer(index)`。
7. **`release()`**：依序 drain 最後的輸出 → 釋放 GL drawer → 釋放編碼器和 EGL → muxer 有啟動才 `stop()` → **一定 `release()` muxer**。
8. 音訊部分沒有修改（opview 不錄音）。

### App 端（`lib/services/assistant/road_capture.dart`）
- 開始錄影 8 秒後檢查暫存檔，仍是 0 位元組就提早停止，告訴使用者「錄影沒有啟動成功，已經停止，沒有存檔」。
- 停止時如果是空檔，告訴使用者「沒有錄到畫面，所以沒有存檔」，不會再只說「存檔失敗」，讓使用者去相簿找資料夾。

### 驗證狀態
- **已做**：用 Android / WebRTC 介面的替身類別做 `javac` 編譯，語法和型別都正確。
- **還沒做**：實機驗證。請在出問題的手機上錄一次，log 應該出現 `recording encoder ready` 和 `recording muxer started`，而且開始錄影時畫面不會凍結。
- 如果所有 Surface 編碼器都失敗，下一步是改用 ByteBuffer 輸入的備援做法：`VideoFrame.getBuffer().toI420()` → NV12 → `queueInputBuffer`，不經過 EGL。

## iOS（2026-12-29，opview iOS 版）

| 檔案（`ios/Classes/`） | 修改 | 原因 |
|---|---|---|
| `FlutterWebRTCPlugin.m` | 建立 factory 之前，讓 `RTCNetworkMonitor initWithObserver:` 回傳 nil | 和 Android 的 `disableNetworkMonitor` 相同：iPhone 自己開個人熱點給 comma 時，熱點介面不在系統的網路清單裡，WebRTC 會略過它而連不上。回傳 nil 後 WebRTC 使用全部介面，並每 2 秒重新列舉 |
| `FlutterRTCFrameCapturer.h/.m`、`FlutterRTCMediaStream.h/.m`、`FlutterWebRTCPlugin.m` | `captureFrame` 支援 `cropBottom`，一律輸出 JPEG（品質 0.92），共用 CIContext | 和 Android 的 `FrameCapturer.java` 相同；3D 道路畫面與背景號誌偵測每秒要擷取多張 |
| `FlutterRTCFrameCapturer.m` | 擷取完成前自己保留自己 | 同時有兩個擷取（截圖＋辨識）時，先來的會被釋放，Dart 端等到逾時 |

這幾項都還沒有實機驗證。
