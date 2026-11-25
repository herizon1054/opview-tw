# opview × Gemini 語音助理：構想與規格草案

> 狀態：**第一版已實作：語音截圖 / 錄影道路畫面 + 車況查詢（做法 B），尚未實機驗證**（2026-11-24，opview v2.0.15 起）
> 第 1–10 節是原本的構想；實作內容、與構想不同的地方、測試方式見 **第 11 節**。
> 外部服務資訊（Gemini API 免費方案、模型名稱、限制）是 2026-11-24 查到的，實作前要再到官方文件確認。

---

## 1. 目標

在 opview 裡加一個開車可用的 **語音助理**，按一下就能說話：

- 查 opview 已經有的資訊：車況、前車、TDX 路況、openpilot 警示的意思。
- 操作 opview 本身：切換畫面、記錄時間點、分享 log。
- 一般聊天、查資料（Google 搜尋）。

**不做**：任何會影響車輛控制的操作，例如接管 / 解除、設定巡航速度、改 openpilot 參數。語言模型可能聽錯或判斷錯，後果會直接發生在車上。

---

## 2. 技術選擇（目前結論）

| 項目 | 結論 | 理由 |
|---|---|---|
| 模型位置 | **雲端 Gemini API** | 手機上跑的 Gemini Nano（ML Kit GenAI / AICore）只支援 Pixel 9 / 10、各家旗艦機；Redmi Note 17（SM6225）不支援 |
| 語音對話 | **Gemini Live API**（即時雙向語音串流，WebSocket） | 低延遲、可以打斷、支援函式呼叫（function calling）讓模型操作 App |
| 模型 | `gemini-3.1-flash-live-preview`（候選） | 官方價目表列為免費方案可用：文字、語音、影像的輸入輸出都免費，支援 Google 搜尋。預覽版，名稱可能會變 |
| 金鑰 | **使用者自己在 Google AI Studio 申請 API 金鑰，填進 opview 設定** | 免費方案不用綁信用卡；個人自用 App 不需要後端 |
| 不走 Firebase | 不用 Firebase AI Logic | 2026-07 起 Firebase AI Logic 會強制 App Check，側載 APK 很麻煩；直接連 Gemini API 比較單純 |
| 金鑰儲存 | `flutter_secure_storage`（專案已經有） | 不放進 SharedPreferences、不寫進 log |

### 2.1 免費方案（不綁信用卡）

- AI Studio 新帳號預設就是免費方案，**只要不按「Set up billing」就不會產生費用**。額度用完只會回 `RESOURCE_EXHAUSTED`，不會被收費。
- 限制：
  - 每分鐘請求數、每分鐘 token 數、每日請求數都有上限，依模型不同，要到 AI Studio 的使用量限制頁面看。
  - 每日額度在**太平洋時間午夜重置**（台灣時間下午 3–4 點）。
  - 額度是**算在專案上**，同一個專案多開金鑰不會增加額度。
  - 有些模型的免費額度是 0，要先確認選用的模型有額度。
- **隱私**：免費方案的內容會被 Google 用來改進產品（付費方案不會）。語音和送出去的畫面都適用 → 見第 7 節。

---

## 3. 功能清單（函式呼叫）

Gemini Live API 的函式呼叫：App 先宣告有哪些函式（名稱、說明、參數），模型判斷要用時會回傳呼叫請求，App 執行後把結果送回去，模型再用語音回答。

### 3.1 第一版建議（唯讀 + 低風險）

| 函式 | 說明 | opview 資料來源 |
|---|---|---|
| `get_vehicle_status` | 車速、檔位、openpilot 啟用 / 實驗模式 / 跟車個性、目前警示 | `UIState`：`vEgo`、`gearShifter`、`enabled`、`experimentalMode`、`personality`、`alertText1/2` |
| `get_lead_info` | 前車距離、相對速度、跟車秒數 | `UIState.leadDistance`、`leadHeadway`、`leadOne['vRel']` |
| `get_traffic_info` | 前方路況事件、國道車速 / 回堵 | `UIState` 的 TDX 欄位（`tdxCongestion`、`tdxNextSpeedDisplay`、TDX 事件、`tdxQueueKph`） |
| `explain_alert` | 解釋目前或剛剛的 openpilot 警示 | `alertText1/2`（模型自己解釋，可在系統提示加常見警示說明） |
| `mark_moment` | 「記一下，剛剛誤煞」：寫一筆時間點標記 + 當時狀態 + 使用者說的原因 | 新增：寫進 AppLog，並另存標記檔，之後轉 opreplay 時能直接跳到那裡 |

`mark_moment` 對除錯 openpilot 特別有用：開車時遇到誤煞、亂打方向就講一句，回家拿 rlog 轉 `.opreplay` 時直接找到那一刻。

### 3.2 之後可以加

| 函式 | 說明 | 風險 / 備註 |
|---|---|---|
| `set_view` | 切換介面樣式、子母畫面、車型 3D 辨識開關 | 只改手機畫面，低風險 |
| `share_log` | 分享 log | 會開系統分享畫面，開車時不適合，建議停車才允許 |
| `look_ahead` | 擷取一張前鏡頭畫面送給 Gemini（「前面那個牌子寫什麼」） | 隱私：畫面會上傳 Google；預設關閉 |
| `nearby_parking` | 附近停車場空位（opview 已有停車功能） | 讀現有資料 |
| 一般聊天 / Google 搜尋 | 模型內建 | 免費方案支援搜尋 |

### 3.3 明確排除

- 接管 / 解除、設定巡航速度、切換實驗模式（雖然 :5088 有端點，也不開放給語音）、Auto Hold 暫停。
- 任何寫入 comma 參數的動作。

---

## 4. 使用流程與開車安全

- **觸發**：畫面上一顆大按鈕（直向、橫向都有），按一下開始講。之後可以考慮用耳機 / 方向盤媒體鍵觸發。
- **不要一直開著麥克風**：持續收音耗流量、耗額度，也有隱私問題。
- **畫面**：
  - 只顯示「聆聽中 / 思考中 / 說話中」的小圖示，**不顯示聊天文字**，避免分心。
  - 行車中不顯示需要閱讀的內容。
- **回答要短**：系統提示要求一兩句話內講完，車速、距離直接講數字。
- **聲音優先順序**：
  - openpilot 警示、近距離警示、巡航解除 > 起步提醒 > Gemini 回答 > TDX 語音播報。
  - Gemini 說話中遇到更高優先的聲音時要中斷。
  - 可以沿用 `app.dart` 的 `_markOtherSound()` 機制。
- **音訊焦點**：沿用現有語音的做法（壓低音樂音量）。

---

## 5. 和 opview 現有程式的對接點

| 項目 | 現況 | 要改的地方 |
|---|---|---|
| 麥克風權限 | `AndroidManifest.xml` 目前**刻意移除** `RECORD_AUDIO`（`tools:node="remove"`，因為 flutter_webrtc 會帶進來而 opview 原本不需要） | 改成真的申請 `RECORD_AUDIO`，第一次按語音按鈕時才要求權限 |
| 背景使用 | `OpviewKeepAliveService`（v2.0.14：connectedDevice + location） | 背景也要能說話的話：前景服務加 `microphone` 類型 + `FOREGROUND_SERVICE_MICROPHONE` 權限。Android 14 規定要在 App 前景時啟動服務才能拿麥克風（現在是 `onPause` 啟動，符合）。**第一版可以先只支援前景** |
| 播放 | `MainActivity` 的 TTS / MediaPlayer（`USAGE_MEDIA`、`CONTENT_TYPE_SPEECH`） | Live API 回的是 PCM 音訊串流，要新增 `AudioTrack` 播放（或改成只要文字、用現有 TTS 念） |
| 收音 | 無 | 新增 `AudioRecord`（Kotlin）或 Flutter 套件，送 16 kHz 單聲道 PCM（Live API 的輸入格式，實作前再確認） |
| 連線 | `http` 套件 | Live API 是 WebSocket，可以用 `dart:io` 的 `WebSocket`，不用加套件 |
| 狀態資料 | `UIState`（webrtcd 資料）、TDX、停車 | 函式呼叫直接讀，不用新增 comma 端東西 |
| 設定 | 顯示設定 | 新增「Gemini 語音助理」區：開關、API 金鑰、模型、是否允許看畫面、測試按鈕 |
| log | `AppLog` | 記錄每次呼叫（函式名稱、耗時、錯誤），**不記金鑰、不記語音內容** |
| comma 端 | — | **不需要改**，全部在手機端 |

---

## 6. 兩種做法比較（待決定）

| | A. Live API 原生語音 | B. 文字模式 + 現有 TTS |
|---|---|---|
| 流程 | 麥克風 PCM → Gemini → PCM 語音播放 | 手機語音辨識（Android SpeechRecognizer）→ 文字送 Gemini → 回文字 → Google TTS 念 |
| 延遲 | 低（串流、可打斷） | 較高（辨識完才送，回完才念） |
| 中文語音品質 | 要實測繁體中文 / 台灣口音 | 沿用 opview 現有的 Google 台灣中文語音，品質已知 |
| 額度消耗 | 語音 token 比較多 | 只有文字，省額度 |
| 實作量 | 大（AudioRecord、AudioTrack、WebSocket 串流） | 小（大部分沿用現有程式） |
| 函式呼叫 | 支援 | 一般 `generateContent` 也支援 |

建議：**先做 B 驗證功能和實用性，再決定要不要升級成 A。**

---

## 7. 隱私與風險

| 風險 | 處理 |
|---|---|
| 免費方案內容會被 Google 拿去改進產品 | 設定裡寫清楚；「看畫面」預設關閉；不送位置座標（除非使用者問附近的東西） |
| 金鑰外流 | `flutter_secure_storage` 存放；log、錯誤訊息、分享的 log 都不出現金鑰 |
| 語言模型亂回答（幻覺） | 車況、距離一律從函式結果回答，系統提示要求「不知道就說不知道」 |
| 開車分心 | 只用語音、回答簡短、不顯示文字 |
| 額度用完 | 收到 `RESOURCE_EXHAUSTED` 時改用 Google 語音說「今天的 AI 額度用完了」，其他功能不受影響 |
| 沒有網路 | 直接說「目前沒有網路」，不卡住 |
| 誤觸發控制 | 第 3.3 節的操作不宣告成函式，模型根本叫不到 |

---

## 8. 待討論的問題

1. 第一版要做 A（Live API 語音）還是 B（文字 + 現有 TTS）？
2. 觸發方式：螢幕按鈕就好，還是要支援耳機 / 方向盤媒體鍵？要不要喚醒詞（耗電、隱私）？
3. 第一版要放哪些函式？`mark_moment` 的標記檔格式要不要直接對應 `.opreplay` 的時間軸？
4. 背景（切到導航 App、關螢幕）也要能說話嗎？要的話要加麥克風類型的前景服務。
5. 「看畫面」要不要做？要的話畫面解析度、多久能送一次？
6. 回答用什麼語氣、多長？要不要固定稱呼？
7. 要不要做成獨立分支（例如 `opview-gemini`），還是放進主線、預設關閉？
8. 額度：要不要在畫面上顯示今天大約用了多少？

---

## 9. 建議分階段

| 階段 | 內容 |
|---|---|
| 0 | 用 AI Studio 測試頁試 `gemini-3.1-flash-live-preview` 的繁體中文語音品質、延遲、免費額度 |
| 1 | 設定頁（金鑰、開關、測試）+ 做法 B + `get_vehicle_status` / `get_lead_info` / `get_traffic_info` / `mark_moment`，只在前景 |
| 2 | 聲音優先順序整合、額度用完 / 沒網路的處理、log |
| 3 | 依實測決定：升級成 Live API 原生語音、背景使用、看畫面 |

---

## 10. 參考

- Gemini Live API（Android）：https://developer.android.com/ai/gemini/live
- Gemini API 價目與免費方案：https://ai.google.dev/gemini-api/docs/pricing
- 帳單與免費方案說明：https://ai.google.dev/gemini-api/docs/billing
- 使用量限制：https://ai.google.dev/gemini-api/docs/rate-limits
- ML Kit GenAI（Gemini Nano，支援機型）：https://developers.google.com/ml-kit/genai
- opview 相關文件：
  - `TDX_VOICE_zh-TW.md`：現有語音播報、預先合成
  - `OPVIEW_PORTING_zh-TW.md`：comma 端資料（這個功能不需要改 comma 端）
  - `README.md`「背景執行」

---

## 11. 第一版實作（2026-11-24）

依使用者需求「用 Gemini 語音控制錄影或截圖道路畫面」，先做 **做法 B（手機語音辨識 → 文字送 Gemini → Google 語音念回答）**，只在前景使用。

### 11.1 使用方式

| 說法（例） | 動作 | 經過 Gemini？ |
|---|---|---|
| 「截圖」「拍一張」「拍照」 | 擷取道路畫面 → 相簿 `Pictures/opview/opview_YYYYMMDD_HHMMSS.jpg` | 否（本機判斷） |
| 「開始錄影」「錄影」 | 開始錄道路畫面，到「錄影上限」（預設 5 分鐘）自動停止 | 否 |
| 「錄 30 秒」「錄兩分鐘」「錄一分半」 | 錄指定秒數（最長 10 分鐘） | 否 |
| 「停止錄影」「不要錄了」「停止」 | 停止並存到相簿 `Movies/opview/opview_YYYYMMDD_HHMMSS.mp4` | 否 |
| 「有在錄影嗎」 | 回答錄影狀態與秒數 | 否 |
| 「幫我把前面那台亂切的車拍下來」 | 長句（超過 12 字）交給 Gemini → 呼叫 `take_screenshot` | 是 |
| 「現在車速多少」「前車多遠」「剛剛那個警示什麼意思」 | Gemini 呼叫 `get_vehicle_status` → 第二輪組成一句回答 | 是（沒金鑰 / 失敗時本機回答車速與前車） |
| 「前方路況」「前面塞不塞」「前面有沒有事故」「前方車速」 | Gemini 呼叫 `get_traffic_ahead`（11.9 節） | 是（沒金鑰 / 失敗時本機回答） |
| 「今天天氣」「等一下會下雨嗎」「台中天氣」 | Gemini 呼叫 `get_weather`（11.10 節） | 是（沒金鑰 / 失敗時本機回答目前位置天氣） |
| 「我在哪條路」「這是什麼路」 | Gemini 呼叫 `get_current_road`（11.12 節） | 是（沒金鑰 / 失敗時本機回答） |
| 「附近停車場」「哪裡可以停車」→「帶我去第一個」 | `find_nearby_parking` → `navigate_to_parking`（11.13 節） | 是（沒金鑰 / 失敗時本機回答最近兩個；導航要 Gemini） |

- **觸發（2026-11-24 依使用者調整）**：
  - 直向：下方資訊區 **Auto Hold 按鈕正下方、停車查詢上方** 的整列「AI 語音助理」按鈕（`VoiceAssistantButton`，高 56，排版優先級次於 Auto Hold）。
  - 橫向全螢幕（側欄收起）：道路畫面左側中間的圓形麥克風鈕。
  - **側欄與直向操作列不放語音按鈕**。橫向未全螢幕時沒有語音按鈕（只顯示 REC 計時與處理狀態標籤）。
- **按鈕顯示處理狀態**（不顯示 Gemini 回答全文）：

  | 狀態 | 直向按鈕 | 橫向圓鈕 | 動畫 |
  |---|---|---|---|
  | 待命 | 「點一下說話」 | 麥克風 | — |
  | 聆聽中 | 藍底「聆聽中…請說話」 | 藍底 | 麥克風外圈擴散 + 脈動 |
  | 處理中 | 琥珀底「處理中…」 | 琥珀底 | 外圈轉動 |
  | 說話中 | 綠底，顯示短結果（「已截圖」「開始錄影」、錯誤原因）；Gemini 一般回答只顯示「回答中」 | 綠底 + 旁邊標籤 | 三條聲波跳動 |
  | 錄影中 | 暗紅底紅框「● 錄影中 mm:ss」+「停止錄影」鈕 | 影像左側「● REC mm:ss」 | 紅點閃爍 |

- **點按動畫**：按下縮小到 0.94 倍、放開彈回（elasticOut）、水波紋、輕震動。
- **再按一次**：聆聽中 → 取消；處理中 → 取消；說話中 → 停止說話並重新聆聽。
- **沒有金鑰也能用**：簡單指令在手機判斷，不用網路、不耗額度。沒有金鑰時長句也盡量用本機判斷（例如長句中有「截圖」）。

### 11.2 和構想不同的地方（刻意）

| 項目 | 構想 | 第一版 | 理由 |
|---|---|---|---|
| 簡單指令 | 全部交給 Gemini | 截圖 / 錄影 / 停止 / 錄影狀態先在手機判斷（`local_commands.dart`），12 字以上才交給 Gemini | 少一次網路來回（約 1–2 秒）、不耗額度、沒網路也能用 |
| 動作類函式的回答 | 第二輪讓 Gemini 組回答 | 截圖 / 錄影類直接念本機的固定句（「已截圖」「開始錄影」）；只有 `get_vehicle_status` 才跑第二輪 | 省一次請求與延遲 |
| 函式 | `get_vehicle_status` / `get_lead_info` / `get_traffic_info` / `explain_alert` / `mark_moment` | `take_screenshot` / `start_recording` / `stop_recording` / `get_vehicle_status`（車況、前車、TDX、警示、錄影狀態合在一起） | 使用者這次要的是截圖 / 錄影；車況合成一個函式少一輪呼叫。`mark_moment` 以截圖 / 錄影的 `note` 參數代替（備註寫進 log） |
| 預設模型 | `gemini-3.1-flash-live-preview` | `gemini-3.1-flash-lite`（設定頁可選 / 自行輸入） | 做法 B 走一般 `generateContent`，Live 模型是給即時語音串流的 |
| Google 搜尋 | 第一版就有 | 未開 | 搜尋工具和函式宣告能不能同時用要依模型確認；先專注截圖 / 錄影 |
| 設定位置 | 顯示設定裡一個區 | 顯示設定的「語音助理」分組，開關、金鑰、模型、錄影上限、測試直接列出（`_GeminiSection`，關閉時只顯示開關） | 2026-11-24 依使用者：不另開子視窗 |

### 11.3 截圖 / 錄影的內容

- 來源：comma 傳到手機的 WebRTC 影像軌（目前顯示的 road 或 wideRoad 相機），**不含 opview 介面、沒有聲音**，解析度同串流（comma 端 `max_frame_width = 1440`）。
- 截圖：flutter_webrtc 原生 `captureFrame`（取下一張畫面存 JPEG）。**自己指定暫存檔名**：flutter_webrtc 的 `captureFrame()` 固定寫 `captureFrame.png`，車型 3D 辨識也在用，同時截會搶同一個檔。
- 錄影：flutter_webrtc `MediaRecorder`（原生 `VideoFileRenderer`：H.264 MP4，依串流解析度、最高 6 Mbps，約每分鐘 45 MB）。錄在 App 快取，停止後搬到相簿再刪暫存檔。
- 自動停止並存檔：到時間、影像軌消失或換了（斷線重連、回主畫面、App 進背景暫停串流），會念「錄影已停止，存到相簿」/「畫面中斷，錄影已存到相簿」。
- App 被系統關掉時沒收尾的暫存檔（沒有 MP4 索引，播不了）在下次啟動刪除。
- Android 9 以下：沒有 MediaStore 相對路徑，改存 App 專屬目錄（`Android/data/org.dragonpilot.opview/files/Pictures|Movies/opview`），相簿看不到。

### 11.4 程式位置

| 檔案 | 內容 |
|---|---|
| `lib/services/assistant/gemini_config.dart` | 開關、模型、錄影上限（SharedPreferences）；API 金鑰（flutter_secure_storage） |
| `lib/services/assistant/gemini_client.dart` | REST `generateContent`、函式宣告、系統提示、錯誤分類（額度 / 金鑰 / 模型 / 網路 / 逾時） |
| `lib/services/assistant/local_commands.dart` | 本機簡單指令判斷、中文數字與秒數 |
| `lib/services/assistant/road_capture.dart` | 道路截圖、錄影、自動停止 |
| `lib/services/assistant/weather_service.dart` | 天氣（Open-Meteo、手機定位 / 地名查詢、10 分鐘快取、本機摘要） |
| `lib/services/assistant/parking_voice.dart` | 語音查附近停車場（沿用停車查詢與冷卻時間）、Google 地圖導航 |
| `lib/services/assistant/voice_assistant.dart` | 流程（聆聽 → 本機 / Gemini → 執行 → 念出）、車況 / 路況內容、本機摘要 |
| `lib/selfdrive/ui/onroad/assistant_overlay.dart` | 直向語音按鈕（`VoiceAssistantButton`）、橫向全螢幕圓形麥克風鈕、REC 計時、狀態動畫 |
| `lib/selfdrive/ui/onroad/portrait_panel.dart` | 直向語音按鈕放在 Auto Hold 下方（`voiceEnabled`） |
| `lib/services/tdx/tdx_traffic_core.dart` / `tdx_traffic_service.dart` / `lib/selfdrive/ui/ui_state.dart` | 所在道路：`roadBase`、`tdxRoadName` / `tdxSectionName`、TDX 服務唯讀 getter |
| `lib/selfdrive/ui/settings/gemini_settings_dialog.dart` | 語音助理的 ⓘ 說明文字（設定選項在 `viewer_settings_dialog.dart` 的 `_GeminiSection`） |
| `android/.../VoiceAssistant.kt` | `org.dragonpilot.opview/assistant`：SpeechRecognizer（zh-TW）、麥克風權限、存相簿 |
| `android/.../MainActivity.kt` | 註冊 VoiceAssistant、權限結果轉發、`assistantSpeak` / `assistantStopSpeak`（同一個 Google TTS 引擎，utterance `opview-assistant`） |
| `AndroidManifest.xml` | 不再移除 `RECORD_AUDIO`；`<queries>` 加 `android.speech.RecognitionService`（Android 11+ 必須，否則找不到辨識服務） |
| `app.dart` / `augmented_road_view.dart` / `viewer_settings_dialog.dart` | 接線：影像軌、PortraitPanel 參數、橫向覆蓋層、顯示設定「語音助理」分組；TDX 語音在助理聆聽 / 處理 / 說話時先不播 |
| `test/assistant_test.dart` | 本機指令、Gemini 回應解析、函式宣告檢查 |

### 11.5 聲音優先順序

- 助理回答用 `QUEUE_FLUSH`（蓋掉正在念的 TDX 播報）；之後的起步提醒 / 警示語音也是 `QUEUE_FLUSH`，會蓋掉助理（警示優先）。
- 助理聆聽 / 思考 / 說話中，TDX 語音播報先不播；助理說完後 4 秒內也不播（沿用 `_markOtherSound()`）。
- 語音失敗只記 log，不改播嗶嗶聲（嗶嗶聲是起步提醒的備援）。

### 11.6 log

- 記：走本機或 Gemini、指令種類、呼叫的函式名稱、耗時、錯誤種類、存檔位置與大小。
- 不記：辨識到的文字、Gemini 的回答內容、金鑰（金鑰放在 `x-goog-api-key` 標頭，不在網址裡）。

### 11.7 驗證狀態

- 已做：所有新增 / 修改的 Dart、Kotlin 檔以 tree-sitter 解析無語法錯誤；flutter_webrtc 1.3.0 原生碼對照（`captureFrame` / `startRecordToFile` 用 `getTrackForId` 找遠端影像軌，`peerConnectionId` 為 null 時會搜尋所有連線）。
- **未做**（這個環境沒有 Flutter SDK）：`flutter analyze`、`flutter test`、編譯 APK、實機測試。請先執行：
  ```
  flutter analyze
  flutter test test/assistant_test.dart
  flutter build apk --release
  ```
- 實機要確認：
  1. 第一次按「語音」會跳麥克風權限；允許後說「截圖」→ 相簿 `Pictures/opview` 有圖。
  2. 「錄 10 秒」→ 10 秒後念「錄影已停止，存到相簿」，`Movies/opview` 的 MP4 能播放、解析度正確。
  3. 錄影中回主畫面 / 拔網路 → 自動存檔。
  4. 錄影與車型 3D 辨識同時開，畫面是否掉格（SM6225 同時解碼 + 編碼）。
  5. 有金鑰時「現在車速多少」能正確回答；額度用完 / 金鑰錯 / 模型名錯各念對應的一句話。
  6. Google 語音辨識對台灣口音「截圖」「錄影」的辨識率（若常聽錯，可在 `local_commands.dart` 加同音詞）。

### 11.9 前方路況 `get_traffic_ahead`（2026-11-24 追加）

- 資料：opview 手機端 TDX 已經每秒抓好的資料（`UIState`），**不另外呼叫 TDX**，不多耗 TDX 額度。
- 內容：前方路段車速與壅塞程度（順暢 / 車多 / 壅塞）、事件列表（`tdxEventRows`：種類＋內容＋距離）、國道回堵（起點距離、長度、均速、最慢）、各車道車速（內→外）、車速驟降警告、本車車速。
- 沒資料時回 `available: false` 和原因（TDX 路況顯示沒開 / 目前沒有資料＋TDX 服務狀態，例如「等待手機定位」「請在停車設定填入 TDX 金鑰」），Gemini 照實說，不會亂編。
- 本機摘要（沒金鑰或 Gemini 失敗）：事件 > 回堵 > 前方車速，例如「前方1.5公里事故 內側車道。800公尺後開始回堵3.5公里，均速 28。前方車速 35 公里，壅塞」。

### 11.10 天氣 `get_weather`（2026-11-24 追加）

- 資料來源：Open-Meteo（`https://api.open-meteo.com/v1/forecast`，免金鑰，個人非商業使用）。
- 參數 `place`（選填）：使用者說了地名就用手機系統的地名查詢（`geocoding` 套件 `locationFromAddress`）；沒說就用手機定位（2 分鐘內的定位直接用，否則重新定位最多 8 秒，失敗用較舊的定位）。不主動跳位置權限（TDX 已經要過）。
- 送給 Gemini 的內容：鄉鎮名稱、現在天氣（WMO 代碼轉中文）、氣溫、體感、濕度、雨量、風速、未來 3 小時最高降雨機率與雨的種類、今天 / 明天天氣與最高最低溫、降雨機率。**座標不送 Gemini**。
- 快取 10 分鐘（3 公里內同一份），避免一直查。
- 本機摘要：「台中市西屯區現在陰，22度，今天18到24度，未來三小時降雨機率60%」。
- 要不要改用中央氣象署（CWA）資料：CWA 需要另外申請授權碼，鄉鎮預報較準；目前先用免金鑰的 Open-Meteo，之後可以換。

### 11.11 沒有 Gemini 時的本機回答

`parseQueryIntent()`（`local_commands.dart`）判斷問題種類：天氣 > 停車（「停車場在哪」）> 路況（「哪裡塞車」「前方車速」）> 所在道路 > 本車車速。
- 沒有金鑰：直接本機回答。
- 有金鑰但 Gemini 失敗（額度用完、沒網路、逾時、金鑰錯、模型名錯、伺服器錯誤）：先念原因，再念本機摘要，例如「今天的 AI 額度用完了。前方車速 35 公里，壅塞」。
- 其他問題（聊天等）沒有 Gemini 就沒辦法回答。

### 11.12 所在道路 `get_current_road`（2026-11-24 追加）

- 來源一：opview 手機端 TDX 已經算好的所在路段。`tdxReport()` 新增 `roadBase`（TDX `RoadName`，例如「國道1號」），
  `UIState.applyTdx` 存成 `tdxRoadName`，原本的 `road`（`SectionName`，例如「五股交流道-林口交流道」）存成 `tdxSectionName`；
  道路種類用原本的 `tdxAuth`（Freeway / Highway / City → 國道 / 省道 / 市區道路）。
- 來源二：TDX 服務原本就有的手機地理編碼路名（`Placemark.thoroughfare`）與縣市，`TdxTrafficService` 新增唯讀 getter
  `geocodedRoad` / `cityName` / `heading` / `hasFreshFix`。
- TDX 沒在跑（沒開 TDX 路況顯示、沒金鑰、不在 opview 畫面）或兩者都沒有路名時，自己定位一次再地理編碼（`WeatherService.locate()`）。
- 行駛方向：TDX 服務的 GPS 方向（車速 11 km/h 以上才有），轉成「往北 / 往東南…」。
- **沒有國道里程（公里數）**：TDX 路段資料沒有里程，要另外接里程牌資料，之後再做。
- 本機摘要：「目前在國道1號，五股交流道-林口交流道，往南」/「目前在臺中市台灣大道」。

### 11.13 附近停車場 `find_nearby_parking` / `navigate_to_parking`（2026-11-24 追加）

- 完全沿用 opview 現有停車查詢（`parkingPosition` → `parkingCity` → `parkingApi.cached` → `parkingApi.nearby`）：
  同一組 TDX 金鑰、顯示設定的開關 / 縣市 / 搜尋半徑、**同一個冷卻時間與額度**（`parkingGate`，和直向停車面板的「查詢」共用）。
- 冷卻中（剛查過）：不送即時空位請求，只用本地場地資料依距離排序路外停車場，並說明幾秒後才能查空位。
- 路邊停車格只留有空位的（同停車面板）；回傳最近 3 個（`count` 1–5）：名稱、種類、直線距離、地址、空位（同面板的「剩餘 N 格 / 無空位 / 無空位資料」）。
- 「帶我去第一個」：`navigate_to_parking(index)` 開 Google 地圖導航（同停車面板的導航按鈕）；opview 會切到背景（開背景執行才保留連線）。
- 語音查詢的結果**不會顯示在直向停車面板上**（面板有自己的查詢狀態，之後可以改成共用）。
- 本機摘要：「最近的是市府停車場，直線230公尺，剩餘 12 格。其次是文心停車場，480公尺」。

### 11.14 實車回報修正（2026-11-24）

**問題 1：「請幫我導航到最近的停車場」無法導航**
- 原因：Gemini 直接呼叫 `navigate_to_parking`（或和 `find_nearby_parking` 同時呼叫、順序在前），這時還沒有查詢結果 → 「請先查附近停車場」。
- 修正：
  - `navigate_to_parking` 沒有查詢結果（或超過 5 分鐘）時先自動查一次再導航。
  - 「停車場」＋「導航 / 帶我去 / 怎麼去」這種一句話直接在手機處理（查最近的 → 導航），不經 Gemini（`wantsNavigation()`）。

**問題 2：問附近停車場 → 助理問「要導航嗎」→ 回答「好」沒有導航**
- 原因：每次按語音都是全新的 Gemini 請求，**沒有前一輪對話**，Gemini 不知道「好」是在回答什麼。
- 修正：
  - **停車導航回覆直接在手機判斷**：查到停車場後 90 秒內，回答「好 / 要 / 可以 / 帶我去」→ 導航第 1 個；「第二個」→ 第 2 個；「不用 / 不要 / 算了」→ 不導航（`parseFollowUp()`）。問別的（天氣、路況）不算回答。
  - **對話記憶**：2 分鐘內最多 3 輪一起送給 Gemini（使用者的話、函式呼叫與結果、回答），其他追問也接得上。
  - **回答是問句時自動接著聽**：回答以「嗎 / 呢 / ？」結尾，念完（TTS `onDone` → `assistantSpeakDone` → Dart）自動開始聆聽一次，不用再按按鈕。被警示語音蓋掉、或沒收到念完通知時不會自動聽。
  - 沒有 Gemini 時的本機停車摘要最後也會問「要導航嗎？」。

**問題 3：說話太快 → 語速統一由設定決定**
- 原因：語音助理、起步提醒、TDX 播報共用同一個語音引擎，語速固定 1.4 倍。
- 修正（依使用者：起步提醒和 TDX 播報也同步）：
  - 顯示設定「語音助理 → 說話速度」可選 0.9 / 1.0 / 1.1 / 1.25 / 1.4，**預設 1.25**（原本先設 1.1，依使用者改 1.25）；助理關閉時這一項也會顯示。選了會試念一句。
  - 語速**三者共用**：Dart `GeminiConfig.setSpeechRate` → `setSpeechRate`（system channel）→ `MainActivity.applySpeechRate`。
  - Android 端把語速存在 `opview_native` 偏好（`speech_rate`），App 啟動時（`configureFlutterEngine`）就讀回來，語音引擎初始化、預先合成一開始就是設定的語速。
  - 換語速時：清掉合成佇列、`tts.stop()`、套用新語速，刪掉舊語速的起步提醒 / Auto Hold WAV（檔名不含語速）與 TDX 片段、清掉 TDX 印記，重新預先合成（TDX 約 100 段，畫面上方會顯示合成進度）。
  - **更新後第一次打開會自動重新合成一次 TDX 片段**：舊版印記是 1.4 倍，新預設 1.25 倍，印記不同。

### 11.15 免費額度與「模型失敗」（2026-11-24）

**免費方案限制**（官方：https://ai.google.dev/gemini-api/docs/rate-limits）
- 每分鐘請求數（RPM）、每分鐘 token 數（TPM）、每天請求數（RPD）三種上限，任一個超過就回 429；數字依模型不同，官方文件沒有列免費方案的數字，要到 AI Studio 的 Rate limit 頁面看。
- 算在專案上，不是金鑰上；每日額度在太平洋時間午夜重置（台灣下午 3–4 點）。
- 免費方案尖峰時段常回 503（伺服器忙碌），跟額度無關。

**原本的問題**
- 429 一律念「今天的 AI 額度用完了」：其實多數是**每分鐘限制**，等幾十秒就好。
- 503 只念「Gemini 暫時無法使用」，也沒有重試。
- 查資料的問題一次用 2 個請求（決定查什麼 → 組回答），連續問幾次很容易碰到每分鐘限制。

**修正**
- 429 分開：回應的 `QuotaFailure.violations[].quotaId` 含 `PerDay` → `quota`（「今天的 AI 額度用完了」），否則 → `rate`（「問得太頻繁，請等 N 秒再問」，N 取 `RetryInfo.retryDelay`）。log 會記 quotaId。
- 503 / 5xx → `server`（「Gemini 伺服器忙碌，請再說一次」）。
- 自動重試（`VoiceAssistant._generate`）：伺服器忙碌 / 逾時 0.8 秒後重試一次；每分鐘限制建議等 5 秒內就等完再試一次。
- **失敗時自動換模型**（顯示設定可關，預設開）：額度 / 每分鐘限制 / 忙碌 / 找不到模型時，依序改用模型清單裡另外 2 個模型（每個模型的免費額度分開算）。剛失敗的模型一段時間排到後面（每日額度 1 小時、找不到模型 6 小時、其他 30–300 秒），少等一輪失敗。第二輪（組回答）用第一輪成功的同一個模型（thoughtSignature 只認同一個模型），只重試不換。
- ~~顯示設定「今天的用量」~~：2026-11-24 依使用者移除顯示（手機仍在內部計數，不顯示），用量以 AI Studio 為準。

### 11.16 查詢類問題本機優先（2026-11-24，預設、不設開關）

依使用者：路況、車速、天氣、所在道路、停車場這五種問題**有金鑰也先用手機直接回答**（不耗額度、少 1–3 秒）。
- 判斷問題種類：`parseQueryIntent()`（11.11 節）。
- 交給 Gemini 的情況（`localQueryFirst()` 為 false，且有金鑰）：
  - 要解釋或判斷：為什麼、為何、什麼意思、解釋、建議、應該、怎麼辦、比較、適合、要不要帶…
  - 一句問好幾件事：然後、還有、順便、另外、並且、同時、再幫我…
  - 句子超過 16 字（去掉空白標點）
- 天氣本機回答也支援地名與明天：`weatherPlace()` 去掉時間 / 天氣用語後剩下 2 字以上就當地名（「墾丁明天會下雨嗎」→ 墾丁），用手機系統的地名查詢；有「明天 / 明早」就念明天的天氣、溫度、降雨機率。
- 本機回答也存進對話記憶（11.14 節），之後追問 Gemini（「為什麼這麼塞」）接得上。
- 因此 11.1 表格的「經過 Gemini？」：這五種的一般問法改為「否」。

### 11.17 台灣口語與台語（2026-11-24）

**限制**：語音辨識是 Android 的 Google 語音辨識（`zh-TW`，華語模型）。台語會被轉成台語漢字或華語諧音，
**台灣國語（華語夾台語詞）辨識得比較準，整句純台語不穩定**。opview 沒辦法換成台語辨識引擎（教育部「臺灣台語輸入法」是輸入法 App，沒有提供給其他 App 呼叫的辨識服務）。

**手機端關鍵字（`local_commands.dart`）擴充**

| 類別 | 新增（華語口語） | 新增（台語漢字 / 諧音） |
|---|---|---|
| 截圖 | 擷圖、擷取畫面、抓圖、拍一下、幫我拍、照相、照一張、存一張 | 翕相、翕一張、翕起來、吸相（諧音） |
| 開始錄影 | 開錄、錄一下、錄起來、錄個…；「可以開始錄影嗎」算開始錄（不是問狀態） | — |
| 停止錄影 | 不用錄、錄完了、錄夠了、停掉、停下來、關掉、收工 | 免錄、毋免錄、莫錄、錄好矣、錄煞、停落來 |
| 錄影狀態 | 錄多久、錄了沒、有在錄 | 有咧錄無、敢有咧錄 |
| 天氣 | 出太陽、晴天、陰天、起霧、打雷、雨傘、豪雨、會冷 / 會熱 | 落雨、風颱、好天、歹天、會寒、天氣按怎 |
| 路況 | 有沒有塞、很塞、卡住、車多不多、順不順、好不好走、擦撞、追撞、修路、封路、管制、前面怎麼了 | 窒車、真窒、車真濟、好行、歹行、出代誌、挵車、頭前按怎 |
| 車速 / 前車 | 跑多快、前面那台、離前車 | 偌緊、駛偌緊、頭前彼台 |
| 所在道路 | 到哪、國道幾號、哪條國道、交流道、哪個縣市 / 區 | 佗位、佇佗、啥物路、這是佗 |
| 停車 | 找車位、停哪、好不好停、路邊停 | 通停、停佗、欲停 |
| 導航 | 報路、指路、怎麼走、我要去、前往 | 欲去、按怎去、按怎行、𤆬我去（諧音娶我去 / 導我去） |
| 回答「要導航嗎」：要 | 嗯、就這個、出發、歐給、讚、當然 | 嘿、嘿啦、著、欲、好啦、好勢、來去 |
| 回答「要導航嗎」：不要 | 不行、不對、不是、先不、晚點、再說、沒關係 | 毋免、免啦、毋愛、毋通、母湯、袂使、莫 |
| 第幾個 | — | 頭一個、上近、上倚（最近） |
| 天氣時間 / 地名 | — | 今仔日、明仔載 / 明仔再（明天）；地名判斷會去掉這些詞 |

**刻意不收的詞**
- 單一個「拍」：「拍謝」＝不好意思。
- 「好了」當停止錄影：會和「要導航嗎 →（好了）」衝突。
- 「存證」當截圖：「錄影存證」會被當成截圖。
- 加油站、充電站、餐廳、廁所、休息站、超商、醫院…：「附近哪裡有加油站」不當成問所在道路，交給 Gemini。
- 「不行 / 不好 / 不對 / 不是」先比對成「不要」，才不會被「行 / 好 / 對 / 是」當成要。
- 地名判斷：去掉的詞改成長的先去（「落雨」要在「雨」之前），否則「台南明仔載會落雨無」會剩下「台南落」。

**Gemini 系統提示**：加一條「使用者可能說台灣國語或台語，辨識會寫成台語漢字或諧音」並附常見對照（落雨、窒車、佗位、偌緊、毋免、嘿、欲、明仔載…），回答一律用台灣華語。

### 11.18 本機報時與設定頁下拉選單（2026-11-24）

**報時（`QueryIntent.time`、`spokenTime()`，一律在手機回答，不用網路）**
- 問法：幾點、幾分、現在時間、報時、幾號、幾月幾號、星期幾 / 禮拜幾 / 週幾、日期、今天是…；
  台語：幾點矣、這馬幾點、今仔日幾號、今仔日是、拜幾、初幾（回國曆）。
- 不收單獨的「時間」「今天」（「今天天氣」是天氣）。判斷順序放在所在道路之後（「這是國道幾號」是問道路）；
  「超商幾點關門」這類問店家的不當成報時，交給 Gemini。
- 回答：只問時間 →「現在是晚上 6 點 32 分」（凌晨 / 上午 / 中午 / 下午 / 晚上＋12 小時制，整點說「點整」）；
  只問日期 →「今天是 11 月 24 日，星期二」；兩個都問就兩個都講。
  「明天 / 明仔載」「後天」「昨天 / 昨昏」回那一天的日期。
- 交給 Gemini 的長句（「現在幾點然後…」）：系統提示最後附上手機目前時間（`GeminiClient.nowLine`），Gemini 才答得出來。

**設定頁「說話速度」下拉選單**：實機截圖最後一項「快（1.4 倍，原本的速度）」太長會換行。
依使用者：字體維持原樣（跟設定頁其他下拉選單一樣），只把最後一項改成「快（1.4 倍）」。

### 11.19 設定頁整理（2026-11-24，依實機截圖）

顯示設定「語音助理」分組改成：

| 順序 | 選項 | 說明 |
|---|---|---|
| 1 | Gemini 語音助理（開關） | 狀態一句；開啟時下一行有「試說一句」（同 TDX 語音播報「試聽」的排法） |
| 2 | 說話速度 | 下拉選單；助理關閉時也顯示（起步提醒、TDX 共用） |
| 3 | 錄影上限 | 下拉選單 |
| 4 | Gemini 金鑰 | 已設定時只顯示「更換」；沒設定或按了更換才出現輸入框與「儲存 / 申請金鑰 / 清除 / 取消」（同一行文字按鈕） |
| 5 | Gemini 模型 | 輸入框＋下拉 |
| 6 | 失敗時自動換模型（開關） | 狀態改成一句「額度用完或伺服器忙碌時改用其他模型」 |

移除：「今天的用量」、「測試連線」（`VoiceAssistant.testConnection` 一併刪除）、獨立的「測試」列。

### 11.20 附近地點：交給 Google 地圖 App（2026-11-25，方案 B）

**為什麼不用 Gemini 或 OpenStreetMap**
- Gemini 沒有位置、沒有地圖資料，只會說不知道或編店名。Gemini API 的 Google 地圖功能（Maps grounding）只支援英文、
  規定畫面要列出地圖來源與連結（開車不適合），免費額度每月 5,000 次（Gemini 3 共用）。
- OpenStreetMap 台灣店家資料太少（使用者實測）。
- Google Places API（方案 A）資料完整但要綁信用卡，這版不做。

**做法**：判斷是問附近地點 → 打開 Google 地圖 App 搜尋，結果在地圖上看、點一下導航。不用金鑰、不耗任何額度。
- 有定位（10 分鐘內，`WeatherService.lastKnown()`，不主動定位、不跳權限）：`geo:緯度,經度?q=關鍵字`（以目前位置為中心）。
- 沒有定位：`https://www.google.com/maps/search/?api=1&query=關鍵字`（Google 地圖以目前位置搜尋）。
- 念「幫你打開 Google 地圖，找附近的加油站」；opview 切到背景（開背景執行才保留連線）。
- 一律在手機判斷（不管句子多長都不交給 Gemini）；Gemini 遇到其他說法（「附近有拉麵嗎」）會呼叫新的 `search_nearby_places(query)`，一樣打開地圖。

**種類與說法（`parsePoi()`，先比對品牌，再依序比對種類）**

| 種類（搜尋字） | 華語 | 台語 |
|---|---|---|
| 加油站 | 加油站、油站、要加油、去加油、快沒油、油快沒 | 欲加油、無油矣、加油的所在、佗位加油 |
| 電動車充電站 | 充電站、充電樁、充電的地方 | 欲充電、充電的所在 |
| 便利商店 | 便利商店、超商、超市、量販店、買東西 | 欲買物件 |
| 公共廁所 | 廁所、洗手間、化妝室、上廁所、尿急 | 便所、放尿、欲放尿、欲放屎、尿緊 |
| 休息站 | 休息站、服務區 | 歇睏 |
| 醫院 | 醫院、急診、診所、看醫生 | 病院、看先生 |
| 藥局 | 藥局、藥房、買藥 | — |
| 派出所 | 警察局、派出所（不收單獨「警察」：「前面有警察嗎」是問測速） | — |
| ATM | ATM、提款機、領錢、銀行 | 提錢 |
| 洗車場 | 洗車 | — |
| 咖啡店 | 咖啡 | 啉咖啡 |
| 餐廳 | 餐廳、吃飯、好吃、美食、小吃、夜市、早 / 午 / 晚餐、宵夜、便當、肚子餓 | 食飯、欲食、食晝、食暗、好食、腹肚枵、枵矣、呷飯 |
| 品牌（直接搜品牌） | 麥當勞、肯德基、摩斯、漢堡王、星巴克、路易莎、85度C、7-11 / 小七、全家、萊爾富、全聯、家樂福、好市多、中油、台塑、特斯拉… | — |

- 判斷順序：天氣 > 停車 > **附近地點** > 路況 > 所在道路 > 報時 > 車速（「前面有什麼好吃的」「哪裡有加油站」不再被當成路況 / 道路）。
- 不收「沒電了」當充電站（常是講手機）。

### 11.21 之後可以做

- 「剛剛那段」行車記錄：一直在背景錄 30 秒循環緩衝，說「存剛剛那段」就存前 30 秒（誤煞除錯最有用，但要一直編碼、耗電發熱，需要實測）。
- 方向盤 / 藍牙耳機媒體鍵觸發（MediaSession）。
- 截圖疊上車速、時間、openpilot 狀態浮水印。
- 背景使用（前景服務加 `microphone` 類型）。
- 升級成 Live API 原生語音（做法 A）。

