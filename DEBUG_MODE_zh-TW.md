# opview 專業除錯模式（2026-11-27）

用途：實車確認頻寬與延遲。另外開一條除錯通道，在道路畫面疊加端到端延遲、各 service 頻寬、0–120 m 雷達點雲。

## 設定位置（2026-11-27 起）

顯示設定新增一個大項「**專業模式**」，放在「關於」上面，不再藏在開發者選項。總開關打開後，下面每個區塊都可以各自開關，預設全部開啟：

| 開關 | 內容 |
|---|---|
| 雷達點 | 道路畫面上的雷達點雲。子項「雷達點顯示」可選：全部 / 只顯示動態 / 只顯示靜態 |
| 前車目標 | leadsV3 信心度 |
| 方向燈 / 盲點 | 關掉時，恢復成 opview 原本的盲點邊緣光暈 |
| 轉向角 / 橫向加速度 | 道路畫面右上 |
| onroadEvents 警示 | 道路畫面中央 |
| 加速度趨勢圖 | 道路畫面下方 |
| 裝置狀態 | CPU 溫度、RAM、風扇、磁碟剩餘 |
| 除錯區塊 | 延遲、頻寬、錯誤、分享 |

- **動態 / 靜態的判斷**：絕對速度 |vEgo + vRel| ≥ 1 m/s（3.6 km/h）算動態，其餘算靜態，包括停住的車和路邊護欄。本車停住時，前面停住的車也算靜態。道路畫面和除錯區塊的俯視圖用的是同一個過濾。
- **橫向不顯示任何專業模式的畫面**（原本的可拖曳除錯面板已經移除）；只有「不使用 3D 道路畫面」照樣生效，除錯通道照常連線，所以轉回直向時資料還在。
- 區塊關掉只是不顯示，comma 端照樣送資料，頻寬不變；之後可以再改成關掉的區塊 comma 端就不送。

## 0. 畫面（2026-11-27 依使用者調整）

| | 直向 | 橫向 |
|---|---|---|
| 道路畫面 | 照舊 | 照舊 |
| 裝置狀態（橫條圖） | 下方面板、除錯區塊上方：CPU 溫度（cpuTempC 最高的一顆，上限 110 °C）、RAM 使用量 %、風扇轉速比例 %（fanSpeedPercentDesired）、磁碟剩餘 %（freeSpacePercent） | — |
| 加速度趨勢圖 | **道路畫面正下方**（同 Candy0707 sunnypilot `onroad/trend_ui/trend.py`：最近 10 秒、−3～+3 m/s²；綠 aEgo、黃 carControl.actuators.accel、藍 carOutput.actuatorsOutput.accel） | 不顯示 |
| 儀表卡片 | **不顯示** | 照舊 |
| Auto Hold、AI 語音按鈕 | 照舊 | 照舊 |
| TDX 路況 / 事件卡 | 照舊 | 照舊 |
| LINE 通知 | **關閉**（不讀、不顯示） | 關閉 |
| 停車查詢面板 | **不顯示** | — |
| 除錯區塊 | 下方面板剩餘空間全部給它 | 不顯示 |

- 除錯區塊右上角有**分享**鈕：會把完整報告（連線摘要、全部錯誤和程序事件、traceback）存成文字檔，再用系統分享送出。檔案存在「下載/opview」，跟分享 log 用的是同一個機制，3 天前的舊檔會自動清掉。
- **錯誤和程序事件只有 App 關閉才會清空**，重新連線或關掉除錯模式都不會清（最多保留 300 筆）。延遲和頻寬這些即時統計，每次重新連線會重新計算。
- 每筆事件點一下展開完整內容（traceback），長按可以複製。

### 0.1 道路畫面（只在直向、專業除錯模式）

照 Candy0707/openpilot master 的 `selfdrive/ui/sunnypilot/onroad` 重新設計（2026-11-28 加上 HUD：車速、MAX、實驗模式鈕）。橫向、TDX UI、系統監控都不做；實作在 `lib/selfdrive/ui/onroad/sp_onroad.dart`。

| 元件 | 來源 | 資料 |
|---|---|---|
| HUD（2026-11-28） | `hud_renderer.py`（HudRendererSP）、`speed_renderer.py`、原版 `onroad/hud_renderer.py`、`exp_button.py`：上方漸層（高 300）、左上 MAX 框（x 60、y 45、200 × 204、圓角 0.35、黑 166 底 / 白 75 框線 6；「MAX」40 半粗、設定車速 90 粗；MAX 顏色依啟用狀態）、中央目前車速（176 粗，中心 y 180；單位 66，中心 y 290；vEgoCluster 有值後用它）、右上實驗模式鈕（直徑 192 黑圓，圖示 144：方向盤 / 實驗模式，不能啟用時半透明） | 主通道 carState、controlsState、selfdriveState |
| 前車指示 | 原版 `model_renderer.py`：紅色三角 chevron + 光暈；路徑也用原版顏色（不用 opview 新介面的鎖定框與彩虹路徑） | 主通道 radarState |
| 雷達點 | `radar_ui/__init__.py`、`radar_ui/elements.py`（只畫點，不畫 ID / d / y / v 文字） | 除錯通道 0–120 m 點雲 |
| 前車目標 | `visual_ui.py`：信心度紅 → 黃 → 綠、1×1 m 去重、多重軌道避讓文字「lead[i]NN%」、指向車輛的箭頭 | 主通道 modelV2.leadsV3 |
| 方向燈 / 盲點 | `turn_signal.py`：盲點優先（常亮），方向燈每 0.75 s 閃一次 | 主通道 carState |
| comma onroadEvents | 照 `selfdrive/ui/onroad/alert_renderer.py` 和 sunnypilot `AlertRendererSP` 的警示框畫法，畫在道路畫面**垂直置中**的位置：圓角 30 px；底色依 AlertStatus：normal #151515、userPrompt #DA6F25、critical #C92231；mid 樣式是第一行粗體 88 px、行距 15 px、第二行 66 px，內距 60 px，左右邊距 40 px，會自動換行並動態算高度。同時有多個事件時只畫最嚴重的一個，第二行附上其餘事件。超過 3 秒沒更新會變淡 | **新增**除錯通道 `opviewDebugEvents` |
| 轉向角 / 橫向加速度 | `developer_ui/__init__.py` `_draw_right_dev_ui`：REAL STEER → DESIRED（torque：DESIRED L.A.；angle / pid：DESIRED STEER）→ ACTUAL L.A.。位置同 sunnypilot：x = 右緣 − 224，第一欄 y = 260（實驗模式鈕下方）、每欄 +130；沒有底框；標籤 28 → 數值 60（+45）→ 單位 28 轉 90° 貼右緣 | **新增**除錯通道 `opviewDebugLat`（10 Hz） |

- **尺寸：** sunnypilot 以 2160 px 寬設計，這裡依道路畫面寬度等比縮放。
- **投影：** 沿用 opview 的 carSpaceTransform，z 用校正高度，跟 Candy 的 `_path_offset_z` 相同。
- **圖示：** 用 openpilot 的 `icons_mici/onroad/turn_signal_left.png`、`blind_spot_left.png`（MIT），放在 `assets/icons/`。
- **專業除錯模式一律不使用「3D 道路畫面」**（直向、橫向都是）：道路畫面一定是相機影像，手機端的車型辨識也停止。顯示設定裡的開關保留原本的值，關掉專業除錯模式後恢復；開關旁會顯示「專業除錯模式中不使用」。

**與 Candy 刻意不同：**
- HUD：
  - ICBM（非 PCM 巡航的車在 MAX 位置顯示車上巡航速度）需要 `CarParamsSP.pcmCruiseSpeed`，opview 收不到，一律當作 PCM 車（Toyota 都是 PCM）。
  - 速限輔助（SLA）啟用時的綠色 MAX / 設定車速需要 `longitudinalPlanSP`，dp 分支沒有，不畫。
  - 實驗模式鈕只顯示、不能按；（opview 的實驗模式切換按鈕已於 2026-12-10 拿掉）。專業模式不顯示 opview 自己的實驗模式圖示。
  - 字型：sunnypilot 用 Inter，opview 用系統字型（粗細相同），寬度會有些微差異。
- 沒有做的 sunnypilot HUD 元件：速限標誌（speed_limit）、路名（road_name）、SCC 圖示（smart_cruise_control）都要 sp 專用的 `longitudinalPlanSP` / `liveMapDataSP`；
  circular_alerts、rocket_fuel、torque_bar、底部開發者列、chevron 距離 / 速度文字在 sunnypilot 是另外的開關；TDX UI、系統監控依使用者先前指示不做。
- 雷達點用的是除錯通道的點雲（10 Hz），不是每一筆 radarTracks（20 Hz）。
- DESIRED STEER（angle）：Candy 讀的是 `angleState.steeringAngleDeg`，那是實際角度；這裡改用 `steeringAngleDesiredDeg`。
- 右側欄位不放 REL DIST / REL SPEED，因為只要求轉向角和橫向加速度。
- 專業除錯模式下不顯示 opview 原本的盲點邊緣光暈，改用 sunnypilot 的盲點圖示，避免重複。
- onroadEvents 警示框：
  - **內容**：onroadEvents 沒有文字（文字是 selfdrived 依事件和狀態產生的 alertText），所以第一行顯示事件名稱，第二行顯示類型（立即解除 / 警告 …）。
  - **狀態對應**：immediateDisable / softDisable 用 critical；userDisable / noEntry / warning 用 userPrompt；其他用 normal。
  - **位置**：comma 畫在下緣，但 opview 下緣已經是 comma 本身的警示（selfdriveState），所以改放在畫面中央。
  - **字級**：道路畫面很小，等比縮放後字太小，所以字級設了下限：第一行至少 13、第二行至少 10。

## 1. 設計

| | 主通道 `data`（不變） | 除錯通道 `opviewDebug`（新增） |
|---|---|---|
| 建立者 | 手機 | 手機（只在除錯模式開啟時） |
| 可靠性 | 可靠、有序 | 可靠、有序（2026-11-28 起；原本 `ordered = false`、`maxRetransmits = 0`，見下方說明） |
| 雷達點雲 | radarState 的 `opviewTracks`：0–45 m、`[id, d, y, v]`，給相機融合用 | `opviewDebug`：0–120 m、全部點、`[id, d, y, v]`（舊版 RadarPoint 才多 aRel / yvRel / measured） |
| 其他內容 | cereal 訊息 | 1 Hz 統計、ping / pong 對時 |

- **0–45 m 會重複送一次，這是刻意的。** 照距離拆成兩條通道的話，同一幀雷達的近、遠兩段到達時間不同，畫面會在 45 m 處撕裂。而且相機融合不能依賴會掉封包的通道。重複的代價約 15 kbps，只有開除錯模式時才有。
- **除錯通道不會拖慢 HUD。** 主通道的隊頭阻塞（一個封包重傳，後面全部等）不會因為除錯資料而變嚴重。
- **2026-11-28 改成可靠、有序。** 實車（dplcc，aiortc 1.14）只收到開頭約 1 秒的除錯資料就停（pong 1 次、裝置狀態一直等待資料），
  主通道正常。aiortc 1.16 的更新說明提到修正了 SCTP 部分可靠（partial reliability）「會掉訊息或卡住 stream」的問題，
  所以不再用不可靠模式。除錯通道是獨立的 SCTP stream，重傳只影響自己，不會卡住主通道；comma 端送出佇列超過 64 KB 會自己丟點雲。
  （根本原因沒有在實車確認，見下面的 opviewDebugHealth。）
- **comma 端回報除錯通道狀態（2026-11-28）。** 開過除錯通道之後，comma 每 2 秒在**主通道**送 `opviewDebugHealth`
  （`attached`、`state`、`buf`、`sent`、`idle`、`err`），除錯通道斷掉或卡住時手機仍看得到原因，面板標題與「連線」區塊會顯示。
  comma 說已中斷時手機自動重開除錯通道（每 15 秒最多一次、每段連線最多 5 次）。
- **comma 端單項失敗不再拆掉整條除錯通道（2026-11-28）。** 原本任何一項（錯誤訊息、程序、加速度、onroadEvents、裝置狀態、統計、點雲）丟例外，
  整條除錯通道就 detach。現在每項各自處理，失敗的那項把 traceback 當成錯誤（來源 webrtcd / opview 除錯通道）送到手機，其他照常。
- **連線中可以隨時開關。** SDP 已經有 application m-line，之後再開新的 data channel 不需要重新協商。
- **comma 端沒更新時：** 手機照常開除錯通道，comma 端 teleoprtc 會忽略它（只接受 label `data`）。面板會顯示「comma 未回應」，其他功能不受影響。

## 2. 訊息格式（JSON，緊湊、無空白）

**comma → 手機 `opviewDebug`（10 Hz）**
```json
{"type":"opviewDebug","t":<comma 單調時鐘 ns>,"seq":123,"src":"radarTracks","n":16,"age":12,"cut":0,
 "pts":[[7,30.5,1.2,-3.0], ...]}
```
- `pts` 依 dRel 由近到遠，只送 0 < dRel ≤ 120 m。yRel 是 radarTracks 原值（**左正**），手機端轉成右正。
- **每點幾個值，依 RadarPoint 的版本決定：**
  - **新版 openpilot / opendbc**（Candy0707/openpilot `test` 釘的 opendbc 91e7a70）：RadarPoint 只剩 trackId / dRel / yRel / vRel。aRel / yvRel / measured 移進 `deprecated` 群組，雷達程式不再設定，**所有點都是真實點** → 每點只送 4 個值。
  - **舊版**（dplcc、dp0111pre 的 opendbc）：Toyota 的 measured = `VALID`，分數 > 50 而保留的點是 false。這一筆只要有任何點讀得到這三個欄位，就送 7 個值 `[id, d, y, v, aRel, yvRel, measured]`。aRel / yvRel 不是有限值時送 `null`（Toyota 是 NaN；直接 `json.dumps` 會輸出 `NaN`，手機的 `jsonDecode` 會整筆失敗）。
- 單筆上限 1000 bytes，不超過一個 SCTP 封包，不拆片。超過的遠處點捨棄，數量記在 `cut`。
  - 實測舊版 7 值格式：16 點約 550 B（≈ 44 kbps），上限約 28 點（≈ 80 kbps）。
  - 新版 4 值格式：每點約 22 B，上限約 40 點。

**comma → 手機 `opviewDebugStats`（1 Hz）**
```json
{"type":"opviewDebugStats","t":...,"dt":1.002,"svc":{"modelV2":[20,61234],...},
 "dbg":[11,6400,0],"cong":[0,0],"loop":14.2,"buf":0,"trk":{"src":"radarTracks","n":16,"meas":9,"rx":20}}
```
- `svc`：主通道**實際送出**的每個 service 的訊息數與 bytes（JSON 長度）。
- `cong`：[壅塞次數, 略過的訊息數]。
- `loop`：送出迴圈的最大間隔 ms，正常約 10 ms；變大代表 comma CPU 忙。
- `trk.meas`：measured 的點數；新版 RadarPoint 沒有 measured 時為 `null`（面板顯示「全部真實點」）。
- `buf`：主通道送出佇列的 bytes，只有 aiortc 版有；libdatachannel 版是 `null`（刻意不呼叫 `buffered_amount()`，見第 4 節）。

**comma → 手機 `opviewDebugErr`（有錯誤時）**：來源是 `errorLogMessage`。`logmessaged` 會把任何程序（Python、C++）`cloudlog` ERROR 以上的訊息發成這個 service；Python 程序崩潰時，launcher 呼叫 `cloudlog.exception("crash")` 也會出現在這裡。dplcc、dp0111pre、Candy test 三個分支的 logmessaged、SwagFormatter（`exc_info`）都相同。
```json
{"type":"opviewDebugErr","t":...,"wall":1764200000.5,"lvl":"ERROR","d":"controlsd","src":"process.py:41",
 "msg":"crash","exc":"Traceback ...","drop":0}
```
- comma 端用獨立的 socket 把每一筆都讀出來（不是 SubMaster 只留最新一筆）。
- 每秒最多送 10 筆，超過的數量記在下一筆的 `drop`。
- 單筆上限 4000 bytes；traceback 太長時保留結尾，因為最後幾層呼叫和例外本身最有用。
- **除錯通道不重傳，錯誤訊息也可能遺失**（區網上很少發生），完整紀錄仍以 comma 端的 swaglog 為準。
- **跟分支自己的「最後錯誤訊息」不同：這裡只收得到 opview 連線期間發生的。** 連線前的錯誤要看各分支自己保留的那份：dp 是 `dp_dev_last_log`，開機和發動時會清空；sp 是 `/data/community/crashes/error.log`，但目前的 sp 程式碼已經不會再寫入這個檔案。

**comma → 手機 `opviewDebugProc`（程序狀態改變時）**：來源是 `managerState`。C++ 程序 segfault（`exitCode -11`）沒有 traceback，只有這裡看得到。
```json
{"type":"opviewDebugProc","t":...,"name":"modeld","running":false,"should":true,"exit":-11}
```
剛連上時只送異常的程序（應該在跑卻沒在跑）；之後 running、shouldBeRunning、exitCode 任何一個改變都會送。

**comma → 手機 `opviewDebugAccel`（20 Hz）**：`{"type":"opviewDebugAccel","t":...,"e":aEgo,"c":actuators.accel,"o":actuatorsOutput.accel}`，單位 m/s²，讀不到時為 `null`，約 11 kbps。

**comma → 手機 `opviewDebugLat`（10 Hz）**：
```json
{"type":"opviewDebugLat","t":...,"sa":-12.3,"sp":0,"la":1,"mode":"angle","dsa":-15.0,"lat":0.30,"dlat":0.38}
```
- `sa`：carState.steeringAngleDeg；`sp`：steeringPressed；`la`：carControl.latActive。
- `mode`：controlsState.lateralControlState 的類型（torque / angle / pid / other）。
- `dsa`：目標轉向角；`lat` / `dlat`：實際 / 目標橫向加速度 = (desired)curvature·v² − roll·9.81。
- roll 來自 `liveParameters`（dp）或 `vehicleParameters`（新版 sp），讀不到用 0。
- 欄位不齊時只略過那一筆，不影響除錯通道。
- 約 130 B × 10 Hz ≈ 10 kbps。

**comma → 手機 `opviewDebugEvents`**：selfdrived 每秒，或事件有變化時，會發一次 onroadEvents；comma 端收到就轉送，最多 4 Hz。
```json
{"type":"opviewDebugEvents","t":...,"ev":[["steerOverride","L"],["preDriverDistracted","w"]],"sp":null}
```
- 每個事件是 `[名稱, 類型旗標]`。旗標：e enable、n noEntry、w warning、u userDisable、s softDisable、i immediateDisable、p preEnable、P permanent、L overrideLateral、G overrideLongitudinal。只列有設定的。
- `sp` 是 onroadEventsSP：新版 sunnypilot（Candy test）才有；dp 為 `null`。
- 除錯通道不重傳，掉了一筆，下一秒還會再送。
- 分享報告會附上目前的 onroadEvents。

**comma → 手機 `opviewDebugDev`（1 Hz）**：`{"type":"opviewDebugDev","t":...,"cpu":61.4,"max":63.0,"mem":47,"fan":35,"free":72.3}`。來源是 deviceState，dp 和 sp 欄位相同。
- 橫條圖的顏色：
  - CPU：≥ 95 °C 紅、≥ 80 °C 黃。
  - RAM：≥ 90% 紅、≥ 75% 黃。
  - 磁碟剩餘：≤ 10% 紅、≤ 20% 黃。
  - 風扇：固定藍色。
- 超過 5 秒沒更新會變淡並標「過期」。

**對時**
```
手機 → comma {"type":"opviewDebugPing","t0":<手機 µs>}
comma → 手機 {"type":"opviewDebugPong","t0":<原值>,"tc":<comma time.monotonic_ns()>}
```

## 3. 延遲怎麼算

- 對時採類 NTP 方式：RTT = t1 − t0；時鐘差 offset = tc − (t0 + t1) / 2。取最近 20 次中 RTT 最小的那次，誤差上限 = 該次 RTT / 2。
- **端到端延遲** = 手機收到時間 − (logMonoTime − offset)。包含 comma 端 webrtcd 排隊、網路、手機收到前的處理，不含畫面繪製。依 service 分開算最近 10 秒的 p50 / p95 / 最大。
- **除錯通道延遲**（面板上藍色那一列）：opviewDebug 的 `t` 是送出時間，所以只含網路和手機端。
  - 主通道延遲 ≫ 除錯通道延遲 → 主通道在排隊（隊頭阻塞或 comma 送出佇列堆積）。
  - 兩者一起變大 → 網路本身（熱點）的問題。
- **時鐘：** `tc` 用 `time.monotonic_ns()`，與 Python 發佈的 logMonoTime 同一個時鐘（cereal `new_message` 用 `time.monotonic()`）。C++ 發佈的用 `CLOCK_BOOTTIME`，comma 行車中不休眠，兩者相同。
- 原本 log 裡的 `latency 10s`（LatencyTracker，60 秒內最小差值當基準）保留不變。除錯模式多一行 `debug 10s:`，是絕對值。

## 4. comma 端實作（三個分支）

| 分支 | webrtcd 類型 | 掛除錯通道的方式 | 其他 |
|---|---|---|---|
| openpilot-dplcc | aiortc | `peer_connection.on("datachannel", ...)` 另外監聽（pyee 允許多個監聽者） | 與 dp0111pre 檔案完全相同 |
| openpilot-dp0111pre | aiortc | 同上 | 同上 |
| Candy0707/openpilot `test`（5894d9e） | libdatachannel | `on_data_channel` 只能設一個回呼 → 包一層：`opviewDebug` 交給 OpviewDebugLink，其他照舊交給 teleoprtc 的 `_on_incoming_datachannel` | **原本沒有 opviewTracks**，這次一起補上（移植自 `docs/comma_reference/sunnypilot/webrtcd.py`） |

共同部分：
- `OpviewTracksReader` 改成 `poll()` 讀進 cache，主通道 `get()` 和除錯通道共用同一個 conflate socket，不會互搶訊息。**主通道輸出與改版前相同**（dp 分支只送 measured；Candy 分支照參考檔的規則：整筆都沒有 measured 時全部送）。
- 除錯通道的例外全部攔在 OpviewDebugLink 內，不會傳到主通道的送出迴圈。aiortc 的 `InvalidStateError` 原本會讓送出迴圈 `break`。
- libdatachannel 版：
  - 通道回呼在 libdatachannel 執行緒上，一律用 `call_soon_threadsafe` 轉到 asyncio 迴圈。
  - 壅塞只看 `send()` 的回傳值，刻意不呼叫 `buffered_amount()`（實車會讓事件迴圈卡死，見 CerealOutgoingMessageProxy 註解）。
  - 除錯通道物件與 teleoprtc 做法相同，保留不釋放，避免關閉時銷毀造成卡死。每次連線一個，很小。
- 沒開除錯模式時：`OpviewDebugLink.channel is None`，所有統計呼叫立即 return，comma 端不多送任何東西。

## 5. 刻意的差異與注意事項

- **Candy test 只補了 opviewTracks 與除錯通道。** opview 參考檔還有一些差異，這次沒有移植：`selfdriveState.personality`、`deviceState` 的 memoryUsagePercent / cpuUsagePercent / maxTempC、`opviewEgpu`。吉米 HUD 的 MEM / CPU / TEMP、個性顯示在這個分支會缺資料。要補的話另外說。
- **dp 分支的 measured 規則不變**（讀不到 measured 就不送），沒有改成參考檔的退路。dplcc、dp0111pre 的 cereal 有 measured 欄位，不受影響。
- 俯視圖顏色：綠 = 真實點（新版全部是綠色；舊版 measured = true），灰 = 舊版 measured = false。
- 除錯點雲上限：舊版約 28 點，新版約 40 點。多軌跡雷達（ARS510、角雷達）超過時，遠處的點會被捨棄並顯示「未送 N 點」。
- `opviewDebug` 不經過主通道的合併處理（`_pendingMsgs`），手機端每筆都會 `jsonDecode`，10 Hz 的負擔很小。

## 6. 使用

1. 顯示設定 → 「關於 opview」連點三下（1.5 秒內）→「開發者選項」出現 → 依序是「測試模式」（開啟後下面多「TDX 測試模式」「重播測試」）、「專業模式」→ 直接開啟專業模式（不必先開測試模式）。
   （2026-11-30 起收進開發者選項；專業模式開著時開發者選項一律顯示，方便關閉。）
2. 直向畫面：道路畫面正下方是加速度趨勢圖，下方面板依序是裝置狀態、除錯區塊（橫向不顯示）。
   三個區塊的外框、底色都用介面共用面板（與儀表卡片、停車、路況卡相同，跟著介面配色變），
   標題、分享鈕、Accel 標題、雷達圖 45 m 線用介面主色；狀態顏色（紅 / 黃 / 綠、三條加速度線）不變（2026-11-28）。
3. 判讀：
   - e2e p95 偏高的 service 會標黃（> 100 ms）或紅（> 200 ms）。
   - 壅塞次數 > 0 → comma 端主通道送不出去。
   - 點雲遺失 % → comma 端因佇列過大而略過的比例（2026-11-28 起通道可靠，不會因網路掉包遺失）。
4. log 每 10 秒一行 `[opview] debug 10s: ...`，可以直接從 log 檔分析。

## 7. 檔案清單

opview：
- 新增：`lib/services/debug_link.dart`、`lib/selfdrive/ui/onroad/debug_overlay.dart`、`test/debug_link_test.dart`、`DEBUG_MODE_zh-TW.md`
- 修改：`lib/system/webrtc/webrtc_client.dart`、`lib/services/transport.dart`、`lib/services/impl/webrtc_transport.dart`、`lib/services/connection_manager.dart`、`lib/services/viewer_settings.dart`、`lib/app.dart`、`lib/selfdrive/ui/settings/viewer_settings_dialog.dart`、`lib/selfdrive/ui/onroad/portrait_panel.dart`（除錯區塊、不顯示卡片 / LINE / 停車）、`lib/selfdrive/ui/onroad/augmented_road_view.dart`（加速度趨勢圖）
- 參考檔同步：`docs/comma_reference/dragonpilot/webrtcd.py`、`docs/comma_reference/sunnypilot/webrtcd.py`

comma：
- dplcc / dp0111pre：`system/webrtc/webrtcd.py`
- Candy test：`openpilot/system/webrtc/webrtcd.py`
