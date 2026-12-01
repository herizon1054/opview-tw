# 橫向 HUD：吉米 / BMW 經典 / 賓士經典（2026-11-19）

opview 橫向畫面新增三種車用儀表風格。中央一律是相機影像，**不畫 3D 視圖、不畫行駛路徑**，
車輛用「投影」方式標記在影像上。直向畫面、子母畫面不受影響。

## 切換方式

| 位置 | 操作 |
|---|---|
| 顯示設定 →「橫向 HUD」 | 下拉選單：關閉 / 吉米 / BMW 經典 / 賓士經典（記住設定，`SharedPreferences` 鍵 `viewer_landscape_hud`） |
| 橫向側欄「HUD」按鈕 | 依序切換：關 → 吉米 → BMW → 賓士 → 關 |
| 雙擊 HUD 畫面 | 同側欄按鈕（全螢幕、側欄收起時用） |
| 退出全螢幕 | 吉米在右下角（右上角是「GEAR」標題）；BMW 經典、賓士經典在右上角；藍寶堅尼在右上角、縮小成 38 dp 並貼近角落（右下角是路況事件卡，稍內是方向燈） |

預設「關閉」＝改版前的畫面（儀表介面 / 原版介面照「介面樣式」）。

## 三種樣式

| 樣式 | 左 | 中央 | 右 | 其他 |
|---|---|---|---|---|
| 吉米（GIF 參考 carrot 9.2 吋 cluster） | SPEED 斜切面板：車速、MEM / CPU | 上方狀態列：巡航設定、前車距離（啟用無前車 `na.`）、方向盤角度（圖示隨角度旋轉）、跟車個性（`aggr.` / `std.` / `relax.`）、GPU（`eGPU` / `stock`）；下方相機 | GEAR 面板：擋位、TEMP | 圖示：未啟用灰、啟用綠、AUTO HOLD 保持中橘；方向燈在狀態列兩側 |
| BMW 經典（Live Cockpit） | 六角錶框，車速刻度 0–330 沿外框、數位車速、SET 巡航 | 相機 | 六角錶框：力道（加速 0–100%，回收 / 煞車改藍色 `CHARGE`）、擋位、前車距離、個性 | 主題色：啟用 BMW 藍、實驗模式啟用運動紅、未啟用白、介入灰；下方時間、方向燈、HOLD / EXP、eGPU、溫度；盲點在外框下角 |
| 賓士經典 | 圓錶車速 0–260 km/h（英制 0–160 mph）、紅指針尾光、綠色巡航設定標記 | 上方資訊框：巡航（綠圈數字）、前車、車速、方向盤角度、時間；下方狀態列：HOLD、eGPU、OP / EXP、溫度 | 圓錶力道（CHARGE −50 … 0 … 100%）、擋位直列 P R N D | 方向燈、盲點在錶下方 |

### 長條螢幕（寬高比超過 2:1）

三種樣式都會自動拉開：左右錶框依「螢幕高度」維持原本比例並貼齊左右兩側，多出來的寬度全部給中間的相機與狀態列。
- 吉米 / BMW：版面以「高度 × 2」為基準寬度 `u`（`clusterUnit()`）；左錶框位置 = `u × 比例`、右錶框 = `螢幕寬 − u × 比例`、中央元件以螢幕中心為準。2:1 以內 `u` = 螢幕寬，與原本相同。
- 賓士：圓錶半徑 = min(高 × 0.44, 寬 × 0.155)，錶貼齊兩側，中間相機與資訊框跟著變寬。
- 例：1280 × 368（GIF 的 9.2 吋 cluster 比例 3.5:1）時，吉米的相機區約 904 × 274。

### 標籤避讓

目標標籤由 L1 → L2 → 視覺目標依序擺放，與已擺放的標籤重疊時往上讓（最多 4 次），L1 位置固定在框上方。

### 錶內細節（2026-11-19 第 3 版，對照參考影片 / 圖片補上）

原車錶內的油量、胎壓、水溫、G 值等 opview 收不到，改用已收到的資料顯示在相同位置（comma 端不需要再更新）：

| 位置 | 原車 | opview 顯示 | 資料來源 |
|---|---|---|---|
| BMW 左錶內上方 | G-FORCE 條 | 縱向 G 分段條（上黃橘加速、下藍減速，滿格 0.3 g）＋ G 力球（外圈 0.5 g） | `aEgo`；橫向 = 模型路徑曲率 × v²（`clusterLatAccel`） |
| BMW 右錶內上方 | 胎壓車身圖 | 「OP 裝置狀態」卡：玻璃質感底，標題列右側 eGPU / stock 膠囊，MEM / CPU / TEMP 三條狀態條（MEM、CPU ≥ 75% 琥珀、≥ 90% 紅；TEMP 30–100 °C，≥ 70 琥珀、≥ 85 紅） | deviceState、opviewEgpu |
| BMW 右錶 | 擋位旁駕駛模式 | 擋位右側跟車個性；前車距離右側跟車時距（秒） | personality、`leadHeadway` |
| BMW 外框下角 | 油量 / 機油溫度小錶 | 左 comma 溫度（40–100 °C，80 °C 以上轉紅）、右 CPU 負載 | deviceState |
| BMW 相機下方 | 紅藍扭力條 | 左紅加速、右藍減速 / 回收（同力道錶換算） | `aEgo` |
| 賓士左錶下方 | 油量錶＋續航 | 加速度小錶（-3 … 0 … +2 m/s²，紅加速 / 藍減速）＋綠色三角 = 模型預測約 1 秒後的加速度；下方 `ACCEL G 縱向 / 橫向` | `aEgo`、`modelV2.acceleration.x[10]`、路徑曲率 |
| 賓士右錶下方 | 水溫錶 | comma 溫度小錶（40–100 °C） | deviceState |
| 賓士上方資訊框 | Distronic 距離 | 跟車距離格（時距 ≥ 2.2 s 四格、≥ 1.6 三格、≥ 1.1 兩格、其餘一格）＋秒數 | `leadHeadway` |

- 橫向 G 取約 1 秒後（8–30 m）的路徑點：κ ≈ 2y / x²，a = v² κ（右轉為正，低於 3 m/s 視為 0）。opview 收不到 yawRate 與轉向比，這是模型預測的轉彎量，不是實測側向加速度。
- BMW 盲點改由畫面邊緣光暈顯示（外框下角讓給小錶）；賓士仍在錶下方缺口顯示。

opview 收不到引擎轉速，原本轉速錶的位置改顯示力道：`aEgo ≥ 0` 時 2 m/s² = 100%，`aEgo < 0` 時 −3 m/s² = 最大回收。

## 投影標記（中央相機）

| 目標 | 來源 | 條件 | 顏色 |
|---|---|---|---|
| L1 | `radarState.leadOne` | **一律標記**（openpilot 實際跟車目標，視覺信心度低也標） | 介面主色；20 m 內亮紅（同儀表介面鎖定框） |
| L2 | `radarState.leadTwo` | 與 L1 不同目標，且 `modelProb ≥ 0.4` | 琥珀 |
| 視覺 | `modelV2.leadsV3[0..2]`（t=0 位置） | `prob ≥ 0.4`，與已標記目標 3 m / 1.5 m 內不重複 | 淡藍、細線框 |

- 畫法：地面足跡（寬 1.8 m × 長 4 m）＋車身四角框（地面 → 1.5 m）＋標籤。投影用 comma 的 `liveCalibration`（rpyCalib、height）與相機內參，
  與儀表介面的前車鎖定框同一套矩陣（`_getTransform`，依相機區大小計算）。
- 標籤：`L1  32 m  58`（距離、前車車速，目前單位）；不是雷達確認時加 `V`；視覺目標顯示距離與信心度 `20 m  55%`。
- 視覺目標距離 = `x − 1.52 m`（RADAR_TO_CAMERA，同 radard 的 dRel）。
- 資料超過 2 秒沒更新的來源不標記。

### 與 CP（carrot cluster）的差異（刻意）

carrot 的 GIF 看起來像在辨識周圍車輛，實際上**沒有 YOLO**：`cluster_route_replay.py` 的 `_detected_vehicles_from_current_state`
合併 `modelV2.leadsV3`、`radarState`、`liveTracks`、現代角雷達 CAN（0x162 / 0x1EA / 0x235…）。
opview 只收得到 `radarState.leadOne / leadTwo` 與精簡 `leadsV3`（沒有 liveTracks、沒有角雷達），所以只標記這些來源；
carrot 畫的是 3D 場景，opview 依需求改為相機畫面＋投影。

## comma 端（webrtcd）需要更新的部分

| 欄位 | 附在 | 用途 | 舊版 comma |
|---|---|---|---|
| `opviewEgpu {present, active, loading, compiled}` | deviceState | eGPU 狀態 | 顯示 `--` |
| `memoryUsagePercent`、`cpuUsagePercent`（各核心，opview 取平均）、`maxTempC` | deviceState | MEM / CPU / TEMP | 顯示 `--` |
| `personality` | selfdriveState | 跟車個性 | 顯示 `--` |

eGPU 狀態來源（共用模組 `system/opview/stream.py` 的 `OpviewEgpuReader`，每秒最多讀一次 Params；2026-12-01 起依參數存不存在自動判斷，三個分支同一份程式）：

| 類型（有哪個參數） | present | active | loading | compiled |
|---|---|---|---|---|
| sunnypilot chestnut（`ChestnutActive`；Candy0707 test 等） | `modeld.helpers.chestnut_present()`（USB 偵測）或 active / loading | `ChestnutActive` | `ChestnutLoading`（且未 active） | 固定 true |
| dragonpilot（`UsbGpuPresent`；dplcc、dp0111pre） | `UsbGpuPresent` | `UsbGpuPresent and UsbGpuCompiled`（同 modeld 的 `USBGPU`） | 固定 false | `UsbGpuCompiled` |

opview 顯示：`eGPU`（綠，大模型在 eGPU 上跑）/ `載入中`（橘）/ `stock`（白，comma 本機 GPU；偵測到 eGPU 但沒在用時為淡紅）/ `--`（comma 未更新）。

## 保留的提示

橫向 HUD 的相機區內仍顯示：碰撞注意 / 巡航解除警示列、comma 警示（AlertRenderer compact）、起步提醒圈；
畫面外層有盲點光暈、Connecting 遮罩、重新連線、退出全螢幕。起步、近距離、巡航解除的聲音照常（app.dart）。
不顯示：路況卡、TDX 事件跑馬燈（儀表介面時）、車輛資訊框、近距離警示箭頭（只顯示「碰撞注意」警示列）、實驗模式圖示（改由各樣式自己的主題色 / EXP 標籤表示）。

## 修改檔案

opview：
- `lib/selfdrive/ui/onroad/cluster_hud.dart`（新檔）：`ClusterHudView`、三種樣式 painter、`ClusterObjectsPainter`、`clusterTargets()`
- `lib/selfdrive/ui/onroad/augmented_road_view.dart`：橫向 HUD 分支、側欄「HUD」按鈕、Connecting 遮罩抽成 `_connectingLayers()`（兩種畫面共用）
- `lib/selfdrive/ui/ui_state.dart`：`VisionLead` / `visionLeads`（全部 leadsV3）、`personality`、MEM / CPU / TEMP、eGPU 欄位
- `lib/services/viewer_settings.dart`：`LandscapeHud`、`landscapeHud`、`setLandscapeHud()`、`cycleLandscapeHud()`
- `lib/selfdrive/ui/settings/viewer_settings_dialog.dart`：顯示設定「橫向 HUD」
- `test/cluster_hud_test.dart`（新檔）

comma（當時）：
- openpilot-test `openpilot/system/webrtc/webrtcd.py`
- openpilot-dp0111pre `system/webrtc/webrtcd.py`
- 2026-12-01 起：共用模組 `system/opview/stream.py`（dplcc、dp0111pre、Candy0707 test）

## v2.0.9：性能模式「3D 道路畫面」

性能模式「3D 道路畫面」開啟時，三種樣式的中央（以及一般畫面）都改成三線道 3D 模型，並在手機上辨識車型。
規格、與 carrot 的差異、驗證方式見 [OBJECT_DETECTION_zh-TW.md](OBJECT_DETECTION_zh-TW.md)。

## v2.0.9：藍寶堅尼

參考使用者提供的車用數位儀表照片（中央大圓錶、左右小圓錶、六角網紋、〈 〉框線），依需求調整（配色後來依 Gemini 版面改成紅橘雙線，見下方 v2.0.9 段落）：

| 位置 | 內容 |
|---|---|
| 中央 | 道路畫面（相機或 3D 道路畫面的 3D 模型）：一律裁成兩側尖角的寶石形（2:1 以內是短寶石，更寬的長條螢幕拉長；最早的版本是圓形 / 膠囊）。外圈 0–10 刻度沿輪廓走 = 力道（加速主色、8–10 紅區、回收 / 煞車藍色），下方 90° 缺口放狀態標籤 |
| 框線 | 上緣橫線從螢幕邊到中央，兩側〈 〉往外凸包住中央，尖端在中線、緊貼兩側錶 |
| 左 | 車速錶（0–200 km/h，160 以上紅區）＋中央大數字、擋位（紅框）、巡航設定（綠色標記與 SET）、前車距離 |
| 右 | G 力錶：外圈上 / 下 / 左 / 右四段弧（加速、減速、左、右，0.5 g 滿格），數值標在上、下、左上、右上；中間是雷達點 |
| 上 | 溫度、時間（兩側錶正上方，框線上方） |
| 下 | 膠囊標籤：跟車個性、OP、HOLD、eGPU |

版面尺寸（螢幕寬 w、高 h，u = min(w, 2h)）：

- 中央半徑 R = min(0.37h, 0.185u)，圓心在畫面正中
- 每側可用寬度 = u / 2 − 1.45R；長條螢幕多出的寬度先分給兩側（每側最多再分到 60%，直到可用寬度 0.70h），剩下的拉長中央寶石
- 兩側錶半徑 = min(0.28h, 可用寬度 × 0.48)，圓心在 43% 高（上下數值落在約 11%–75% 高）
- 78.5% 高以下是 TDX 卡片（左路況資訊、右事件）

雷達點：本車在下方，前方 80 公尺到頂、橫向 ±9 公尺到邊（橫向放大約 4 倍，看得出車道）；
L1 主色實心（20 公尺內紅）、L2 琥珀實心、leadsV3 三個時間點藍色空心圈（透明度 = 信心度，**不設 0.4 門檻**，三個都畫）、
雷達點雲白點（comma 端 webrtcd 更新後）、3D 道路畫面的相機目標車型色小方塊。

不畫品牌標誌、文字商標（例如照片中央的字樣）；名稱只用來說明風格。

## v2.0.9：TDX 路況

路況卡（儀表介面左上角的 TdxRouteCard）在橫向 HUD 拆成兩塊（`lib/selfdrive/ui/onroad/cluster_tdx.dart`）：

| 樣式 | 路況資訊（前方車速＋壅塞、回堵 / 車速驟降、車道車速） | 事件列（TDX 事件，過長捲動） |
|---|---|---|
| 吉米 | 左側 SPEED 面板下方（81.5% 高起，字級 0.85 倍） | 中央畫面下緣 |
| BMW 經典 | 中央畫面左上角（最寬 58% 畫面寬） | 中央畫面下緣 |
| 賓士經典 | 中央畫面左上角 | 中央畫面下緣 |
| 藍寶堅尼 | 左側車速錶下方（78.5% 高起，寬 = 每側可用寬度 × 0.92） | 右側 G 力錶下方，兩行版（標籤＋件數＋距離／事件內容捲動）；不遮中央，comma 警示時也不隱藏 |

- 面板配色跟樣式：吉米深藍＋淡藍框、BMW 黑底＋藍框、賓士深藍＋藍框、藍寶堅尼黑底＋亮藍框、紅色「事件」標籤
- 上方警示列（碰撞注意、巡航解除）出現時，畫面內的路況資訊往下讓 40 dp
- comma 警示（AlertRenderer，在中央畫面下方）出現時事件列暫時隱藏
- 字級依螢幕高度縮放（高 385 dp = 1.0，限制 0.85–1.25）
- 沒有 TDX 資料、斷線或畫面資料過期時不顯示

## v2.0.9：依 Gemini 版面調整配色、藍寶堅尼寶石形、Auto Hold 警示

- 藍寶堅尼框線：兩側〈 〉紅（#FF3B1F）→ 橘（#FF8A2A）漸層外線＋內側細橘線（雙線），外線有紅色光暈；
  上緣橫線從框線頂端往螢幕邊，橘 → 綠（#3DDC84）；框線底端往螢幕邊斜下一條細橘線
- 藍寶堅尼中央一律是兩側尖角的寶石形（六邊形，尖角水平長 0.55 R；手機 2:1 以內是短寶石、長條螢幕拉長），
  畫面裁切、外框、六角網紋避讓、力道刻度都沿寶石輪廓（下緣不畫刻度）
- TDX 卡片配色：BMW 深灰藍底＋淡藍灰框、賓士深藍底＋藍框、藍寶堅尼深灰藍底＋淡藍灰框＋紅色事件標籤
- Auto Hold 煞車保持中：上方警示列顯示橘色「AUTO HOLD 維持中」（橫向；直向是「AUTO HOLD 自動煞車維持中」；UIState.eventBannerFor，hold 欄位），
  四種橫向 HUD 與一般畫面共用；藍寶堅尼的警示列移到中央 14% 高置中，寬度不超過那裡的弦長

### TDX 卡片設計（v2.0.9 第二版）

- 共通：左側 3.5 dp 強調色條（路況資訊 = 壅塞分級色、事件 = 第一則事件的類型色）、上亮下暗漸層底、細邊框＋同色淡光暈＋陰影
- 路況資訊（寬版，卡片寬 ≥ 260 × k，例如長條螢幕的 BMW / 賓士；BMW / 賓士卡片寬 = min(道路畫面寬 × 0.58, 300 × k)）：左欄「前方車速」小標＋大字車速（壅塞色、淡光暈）＋壅塞分級膠囊；細分隔線；右欄回堵（圖示＋長度＋均速＋距離，或黃底驟降列）與車道車速色塊（內→外，上亮下暗）
- 路況資訊（直排，藍寶堅尼左側、吉米 SPEED 面板、手機上的 BMW / 賓士）：上列「前方 38 km/h」＋壅塞膠囊，分隔線下回堵、車道；內容最多時（前方車速＋驟降＋車道）高約 76 × k
- 字級倍率 k = 螢幕高 / 385（0.85–1.25）；藍寶堅尼另取 min(k, 卡片寬 / 175, 卡片高 / 78)，吉米取 min(0.85 k, (0.185 × 螢幕高 − 4) / 78)，確保最高內容不超出卡片區；吉米卡片寬 0.19 u（收在 SPEED 面板斜邊 0.215 u 以內）
- 藍寶堅尼左右兩張卡片都從 78.5% 高開始、上緣對齊（事件卡用 top 定位，事件只有一則時不會往下掉）
- 事件列（吉米 / BMW / 賓士，畫面下緣）：類型圖示圓圈｜事件內容（捲動）｜「+N」件數膠囊｜距離膠囊
- 路況事件卡（藍寶堅尼右側）：標題列（類型圖示＋「路況事件」＋件數膠囊），分隔線下最多兩則事件，各有類型圖示、內容（捲動）、距離
- 類型圖示（依描述關鍵字）：事故（紅）、施工（橘）、封閉 / 管制（橘紅）、壅塞 / 回堵（黃）、雨 / 霧 / 天候（淡藍）、障礙 / 掉落（橘紅），其他為警示三角
