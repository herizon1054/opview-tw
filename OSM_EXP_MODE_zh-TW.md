# 動態E2E模式-OSM判定（opview，2026-12-08）

> **2026-12-29 更新：手機控制 E2E 已移除。** E2E 改由 comma 端自己判斷（dp1.0_crazy「動態 E2E（OSM）」，`dragonpilot/selfdrive/osm_mapd/`），
> opview 不再呼叫 `/api/opview/exp_command`，comma 端也沒有這個端點。opview 只留前方號誌／測速的距離與語音提示。以下保留作歷史紀錄。

手機（opview）用 GPS＋OSM 道路資料判斷「在哪一條路、前方多遠有路口或號誌」，依車速在路口前要求 comma 用 E2E，
通過路口 10 m 後交回 comma 自己的判斷（sunnypilot `long_blend.py`、dragonpilot AEM）；comma 只照指令切換。2026-12-08 第三版起實際送指令給 comma，並一律記錄（含沒標號誌的路口）；早期的「只收集資料」開關（`OsmExpService.collectOnly`）2026-12-17 已移除。
設定頁：主開關「動態E2E模式-OSM判定」，子項「路口號誌 E2E 切換距離」（短 / 中 / 長）與「OSM 資料」（檢查更新、更新來源）。

本版從原始 opview-main 重新套用，**沒有**手機 YOLO 紅綠燈燈色判讀（已移除）。相機只用原本「3D 道路畫面」的
EfficientDet 號誌框（COCO traffic light），而且不需要開 3D 道路畫面。

---

## 1. 架構

```
GitHub opview-osm（Actions 每月）
  └ Release：tw_signals.bin、tw_roads.bin.gz、tw_signals.json（更新資訊）
        │ 手機自動下載（osm_update.dart：功能開著時打開 App / 回到前景檢查，至少隔 6 小時；沒有道路資料時每次都檢查）
        ▼
opview（手機）
  GPS 1 Hz ─┐
  TDX 路段 ─┼→ 道路比對（osm_roads.dart match）→ 沿路找號誌（ahead）→ 里程推算（0.1 s）
  車速 vEgo ┘                                          │
  相機號誌框（object_detection.dart，背景只偵測號誌）────┤
                                                       ▼
                                   ExpDecider → 指令 blended / acc / null
                                                       │（只收集資料：只記錄）
                                                       ▼ POST :5088/api/opview/exp_command（0.5 s、改變時立即）
comma（serverd）→ /dev/shm/opview_exp_cmd.json → longitudinal_planner：有效時間 1.5 s 內照做
```

## 2. 資料檔

### tw_signals.bin（原有）
號誌點清單（直線投影備用法用）。格式見 `tools/osm_signals/build_tw_signals.py` 的 `write_bin`。

### tw_roads.bin.gz（新）
`tools/osm_signals/build_tw_roads.py` 產生，整個檔 gzip。little-endian：

| 區段 | 大小 | 內容 |
|---|---|---|
| header | 44 B | `'TWRD'`、version u16=1、pad u16、ways、points、strings、string_bytes、grid、centers、links、產生時間、OSM 時間（u32） |
| ways | 20 B × N | first_point u32、n_points u16、class u8、flags u8（bit0 單行順向、bit1 單行逆向、bit2 橋、bit3 隧道）、layer i8、maxspeed u8、pad u16、name u32、ref u32 |
| points | 9 B × N | lat×1e7 i32、lon×1e7 i32、flag u8（bit0-1：1 路口號誌 / 2 行人穿越號誌 / 3 無號誌路口；bit2 號誌只管順向、bit3 只管逆向） |
| strings | (n+1)×4 B + bytes | offset 表＋UTF-8 |
| grid | 8 B × N | cell u32、segment u32（100 m 格子；cell = cy×8192+cx），依 cell 排序 |
| centers | 12 B × N | 路口中心 lat/lon e7、合併節點數、flags（bit0 有號誌、bit1 有行人穿越號誌）、路臂數 |
| links | 8 B × N | point → center（號誌 40 m 內、路口 25 m 內最近的中心），依 point 排序 |

- 收錄道路：motorway、trunk、primary、secondary、tertiary、unclassified、residential、living_street 與各級 *_link。
- 路口：兩條以上不同道路（路名 → 編號 → 等級）交會且路臂 ≥ 3。路口中心：路口節點 25 m 內合併（雙向分隔道路 2–4 個節點）。

## 3. 道路比對（osm_roads.dart，Python 參考 tools/osm_signals/roads_ref.py）

- 候選：35 m 內、航向差 50° 內的線段（雙向道兩個方向都試，單行道只試允許方向）。
- 分數（越低越好）：`距離/10 + 航向差/25`
  - 車速 > 80 km/h 卻不是 motorway/trunk/其 link：+1.5
  - 和上一次同一條路同方向：−1.2；接在上一條路端點：−0.5
  - TDX 對到國道：快速等級 −1.0、其他 +1.0；TDX 對到非國道：motorway +1.0；TDX 路名相同：−0.8
- **上下重疊**（30 m 內、行進方向差 < 30°、高度層不同；高度層 = layer，沒標時橋 1 / 隧道 −1 / 平面 0）：
  - 上一次比對可信且候選是同一條或端點相連 → 選那條（高架與底下的路只在匝道相連）。
  - 否則標記 ambiguous，各層候選放在 `alts`。可信比對保留 6 秒（GPS 短暫中斷）。
- TDX 也是平面比對，分不出上下層，只當路名 / 類別提示。

## 4. 往前找號誌

沿行進方向走，遇到號誌點（有方向的只認同方向）回傳 `d`（到號誌點）與 `centerD`（到路口中心 = d + 號誌點→中心在行進方向的投影）。
道路端點接下一條：同名且轉角 < 60° 優先，否則轉角最小且 < 45°；最多接 4 次、300 m。
沒有道路資料時改用直線投影（前方 250 m、左右 20 m）。

## 5. 判斷（ExpDecider，第三版）

| 項目 | 規則 |
|---|---|
| 目標 | 前方路口號誌、行人穿越號誌、平交道；沒標號誌的路口要相機確認看到號誌才算（2026-12-09；國道 motorway / motorway_link 上不算無號誌路口） |
| 進入距離 | 車速直線插值 40 km/h ～ 90 km/h，設定「路口號誌 E2E 切換距離」三段：短 30～150 m、中 40～160 m（預設）、長 50～170 m；40 以下 / 90 以上夾住（2026-12-09） |
| 進入 | 距離 ≤ 進入距離 |
| 維持 | 進入後一直維持到通過路口 / 號誌 10 m（2026-12-09，原本 50 m；中途減速、進入距離變短不解除） |
| 解除 | 通過 10 m、或前方目標消失 |
| 車速 | ≥ 80 km/h 不要求；省道上的號誌 / 行人穿越號誌 / 平交道放寬到 90 km/h（TDX Highway，TDX 沒在跑時用 OSM trunk / primary） |
| 防彈跳 | 進入 / 解除都要連續 0.5 s |
| 上下重疊分不出哪一層、或有相鄰平行道路 | 照 OSM 距離（最近的候選路口 / 號誌）＋車速插值進入距離；≥ 70 km/h 要相機確認過前方路口（兩次看到號誌）才切；相機沒看到、< 70 km/h 一樣視為前方有路口；相機不單獨決定（2026-12-09） |

刻意分歧：第一、二版的「方向盤 > 20° 取消」拿掉——維持到通過路口 50 m（路口轉彎時正需要 E2E）。

通過路口：換目標時若新目標是同一個路口中心就延續；否則舊目標保留到通過 50 m（里程推算）。

指令：
- `blended`：路口 / 號誌前 → E2E
- `null`：其他時候（遠離路口、通過 50 m 後、手機不確定）→ comma 照自己的判斷
- 第二版的 `acc`（手機強制 ACC）不再送；comma 端仍接受這個值，sunnypilot 版不做事

## 6. 相機（背景號誌偵測，object_detection.dart `signalOnly`＋ObjectDetector.kt `detectSignals`）

**什麼時候開**（2026-12-08 第二版）：只在比對可能選錯的地方——
- 上下重疊分不出哪一層（ambiguous），或
- 相鄰平行道路：30 m 內、行進方向差 < 30°、同高度層、和比對結果不相連的其他道路（側車道、平行道路；osm_roads.dart `adjacent`）

而且任一條候選道路前方 200 m 內有路口或號誌（路口號誌、行人穿越號誌、沒標號誌的路口；國道上沒標號誌的路口不算；2026-12-09 起含沒標號誌的路口）。離開後保留 30 秒。車速 >= 80 km/h 不偵測（暫停掃描、不延長；2026-12-09）。

或者（2026-12-09）：一般道路前方 200 m 內有沒標號誌的路口，而且比有號誌的近（國道上不算）。相機兩次看到號誌 → 這個路口當成有號誌，照 OSM 距離切換。

**怎麼偵測**（3D 道路畫面沒開時；開著時共用它的辨識，行為不變）：
- 只擷取畫面上方：地平線（校正算出的消失點高度）往下 1°，限制在畫面 45%–66.7%（2026-12-09；原本 +3°）。
  flutter_webrtc（third_party）`captureFrame(cropBottom:)` 在壓 JPEG 時就裁切，壓縮 / 寫檔 / 傳送 / 解碼都變少。
- 全解析度解碼（3D 模式會降到 640 寬）。
- 中央兩塊（2026-12-09）：貼著擷取下緣，以消失點為中心左右兩塊、重疊 12%；每塊在感光元件上是正方形，
  高 = 720p 的模型輸入列數（Lite1 384、Lite0 320；720p 不縮放，更高解析度串流同視角縮小）。720p Lite1 約 ±12° 水平視角。
- 只解 traffic light 類別；接縫：框被切塊內側邊緣截斷且有別塊完整涵蓋 → 丟掉；同類別 NMS。
- 每張做完只等 150 ms（停車 < 0.5 m/s 時 3 秒）。
- 模型先用 EfficientDet-Lite1（384×384 int8），最近 5 張中位數 > 900 ms、載入失敗或連續逾時 → Lite0（320×320）；
  Lite0 也不行 → 停止背景偵測（不改任何設定、不通知；重新開啟功能才再試）。
- 號誌框判定（IntersectionCue）：分數 ≥ 0.4、框中心在畫面上 65%、離消失點水平 ≤ 0.3、高 ≥ 0.7%（背景；3D 為 1.2%）、
  框下緣在地平線 +0.5° 以上（背景偵測；排除高架上看到的平面號誌）；
  連續兩張看到才算，兩張的時間窗口 = 實際間隔 × 2.5（至少 1.5 秒）。重疊 / 相鄰道路：看到兩次 → 確認前方路口、
  暫停掃描（模型不釋放），過路口 50 m 或 90 秒後恢復。

**為什麼這樣改**（2026-12-08 實車記錄 3 次、約 2 小時）：
- 號誌框 72% 分數 < 0.4；框高中位數 39 px（720p）——3D 模式把 720 列縮到 384，號誌太小。
- 兩張間隔 1.45–1.67 秒（每張 480–680 ms ＋ 固定等 900 ms），超過固定的 1.5 秒窗口 → 兩次記錄的路口判定都是 0。
- 504 個號誌框的下緣最低在畫面 43.7%：上方 55% 以上就涵蓋。

模型格式：TFLite（LiteRT 1.4.0），輸入 uint8 [1,N,N,3]（scale 0.0078125、zero point 127），
輸出原始框 [1,A,4] 與分數 [1,A,90]（已 sigmoid），anchors 另存，Kotlin 端解碼＋NMS。

## 7. 記錄（osm_exp_log.dart）

`Android/data/org.dragonpilot.opview/files/osm_logs/<時間>/<時間>.jsonl`（2026-12-16 前叫 exp.jsonl），只保留 3 天（2026-12-16 前是 30 次）；功能開著就一律記錄（設定頁不提供開關與匯出，用檔案管理員或 USB 取出）。

| type | 內容 |
|---|---|
| session | 道路 / 號誌筆數、OSM 日期、設定 |
| exp | 每 0.5 s：gps、heading、v（vEgo 或 GPS）、steer、odo、match（way、name、cls、dir、d、score、margin、n、level、stacked、ambiguous）、tdx、target（id、d、center、kind、road、src、hold）、known / unknown、stacked、adjacent、cam_target、cam_want、cam_seen、cam_bg、cam_model、cam_ms、enter_m、cmd、why、active、speed_ok、steer_cancel、http（只收集資料時 `collect`） |
| exp_cmd | 指令改變（mode、prev、d、v、why） |
| cam | 每張辨識：boxes [分數, x0, y0, x1, y1, 前方]、ahead、active、capture_at、capture_ms / native_ms / decode_ms / infer_ms / post_ms / cycle_ms、model、backend、w / h / crop_h / tile_w / tiles / crop、jpeg_kb、window_ms、bg、d（擷取當下到決策目標）、target、kind、src、center、cam_d / cam_target / cam_src（觸發相機的號誌）、back_m（擷取到結果車子開的距離）、v、odo、stacked、adjacent、road、lat、lon |

## 8. comma 端（共用 docs/comma_reference/shared/system/opview/common.py）

- `handle_exp_command(payload)`：驗證 `mode ∈ {null, "blended", "acc"}`、`ttl_ms`（預設 1500，限 200–5000），
  記下 `time.monotonic()`，原子寫入 `/dev/shm/opview_exp_cmd.json`。
- `ExpCommandReader.mode()`：最多每 0.1 s 讀檔，有效時間內回傳指令，否則 None。

### sunnypilot 系（openpilot-update 等；新版縱向架構：候選加速度取最小）
- opviewd（:5088）：`POST /api/opview/exp_command` → `handle_exp_command`
- `sunnypilot/selfdrive/controls/lib/longitudinal_planner.py` 的 `get_long_blend()`：
  ```python
  if self.opview_exp.mode() == 'blended':
    return None          # 不混合 → 呼叫端放 e2e 候選（模型 E2E 加速度）
  if self.longblend.is_enabled():
    return self.longblend.get_blend(...)
  ```
  通過路口 50 m 後（None / 過期）照 `long_blend.py` 的車速混合（36 km/h 以下 E2E、50 km/h 以上 cruise / MPC）。
  LongBlend 關閉時本來就是 E2E 候選，手機指令沒有影響。

### dragonpilot 系（dplcc 等）
- dashy serverd：`app.router.add_post("/api/opview/exp_command", set_exp_command_api)`
- longitudinal_planner（AEM 之後）：`if opview_mode is not None: mode = opview_mode`

## 9. GitHub opview-osm

workflow `build.yml`：每月 2 日 19:17 UTC 下載 Geofabrik taiwan-latest → `build_tw_signals.py`（內含 `build_tw_roads.py`）→ 發佈 Release。
防呆：號誌 < 1000、道路 < 10 萬條、號誌點 < 1000、路口中心 < 1 萬 → 不發佈；只保留最近 12 個 Release。

## 10. 測試

- Python：`cd tools/osm_signals && python gen_test_osm.py && python build_tw_signals.py --pbf t.osm --out out && python test_roads.py out/tw_roads.bin.gz`（32 項）
- Dart：`flutter test test/osm_roads_test.dart`（嵌入同一份合成地圖，預期值與 Python 相同）

## 11. 修正紀錄

- 2026-12-08：Android 定位沒指定間隔時預設 5 秒一次 → 指定 1 秒（實車記錄：「定位太舊」占 43%、指令一直跳）。
- 2026-12-09：裝了 1 秒定位版本後，實車記錄定位仍約 5 秒一次。原因：geolocator_android 的定位串流只建立一次，第一個呼叫的人決定間隔；TDX 先啟動且用預設設定（Android 5 秒）。改為 TDX 與 OSM 判定共用 `phoneLocationSettings()`（1 秒、bestForNavigation）。另外定位舊了先保留目前目標、用 comma 車速推算距離，8 秒沒有新定位才放掉；文字 log 每 30 秒一行 GPS 統計（收到筆數、精度捨棄、到達間隔、定位延遲），osm_logs 也記 gps_stats。
- 2026-12-09：背景號誌偵測延遲寫進文字 log：每 30 秒一行（停止時把不滿 30 秒的也寫出），中位數 / 最長：擷取→結果、推論、原生整張、擷取畫面、兩張結果間隔；osm_logs 也記 cam_stats。只算背景偵測（3D 道路畫面開著時不算）。
- 2026-12-09：背景號誌偵測改成「中央地平線以上兩塊」：擷取到地平線下 1°（原本 3°），以消失點為中心左右兩塊（重疊 12%），每塊高 = 720p 的模型輸入列數（Lite1 384、Lite0 320，720p 不縮放；720p Lite1 約 ±12° 水平視角）。一張的原生時間中位數 > 900 ms（原本 3 塊 1300 ms）→ Lite1 退 Lite0。「前方號誌」框下緣要在地平線 +0.5° 以上、最小高度 0.007（720p 約 5 列）。
- 2026-12-09：上下重疊 / 相鄰平行道路的切換規則：一律照 OSM 距離（依車速插值的進入距離）；車速 >= 70 km/h 時要相機確認過前方路口（兩次看到號誌）才切；相機沒看到、車速 < 70 km/h 一樣視為前方有路口；相機不再單獨決定（OSM 沒有路口就不切）；>= 80 km/h 不介入。相機確認後暫停掃描（模型不釋放），過路口 50 m 或 90 秒後解除、恢復掃描；文字 log 與 osm_logs（cam_conf）都有記錄。相鄰平行道路原本照一般規則，現在 >= 70 km/h 也要相機確認。
- 2026-12-09：車速 >= 80 km/h 不偵測也不切換：背景掃描暫停（模型不釋放），也不延長相機需求（持續 30 秒後停止背景偵測）；降回 80 km/h 以下、前方 200 m 內有候選號誌時恢復。
- 2026-12-09：車速上限依目標與道路：號誌 / 行人穿越號誌 / 平交道，而且在省道上 → 90 km/h（進入距離 90 km/h 200 m）；其他（沒標號誌的路口、非省道）維持 80 km/h。省道判斷：TDX 有在跑（開了 TDX、定位新鮮）就看 TDX 目前路段是不是 Highway（國道 Freeway 沒號誌、不放寬；TDX 說不在省道就 80）；TDX 沒在跑才用 OSM 道路等級 trunk / primary（含 _link）。log 的 exp 記錄多 limit、limit_by（tdx / osm）。
- 2026-12-09：鐵路平交道（railway=level_crossing）納入目標（種類 4，rail）：道路資料點旗標 bit4（build_tw_roads.py；舊版 App 讀新檔會忽略），不需要「含路口」也算；優先順序：號誌（方向符合）> 平交道 > 沒標號誌的路口；沒有路口中心；不開相機（相機只看路口與號誌）；切換規則同號誌（含省道 90 km/h）。下個月 opview-osm 重新產生道路資料後才有平交道。
- 2026-12-09：E2E 只對有號誌的目標（路口號誌、行人穿越號誌、平交道）。沒標號誌的路口不直接切 E2E，改成開號誌偵測：一般道路前方 200 m 內有沒標號誌的路口（而且比有號誌的近；國道上的不算）→ 背景號誌偵測；相機兩次看到號誌 → 這個路口當成有號誌，照 OSM 距離與車速插值切換（車速上限 80 km/h），過路口 50 m 或 90 秒後解除。重疊 / 相鄰道路的相機條件不變。沒有道路資料時的直線投影法也不再算沒標號誌的路口。
- 2026-12-09：通過路口 / 號誌 10 m 就交回 comma（原本 50 m；相機確認的路口同樣 10 m 解除）。進入距離最遠 90 km/h 175 m、往下插值（40 km/h 50 m、50 km/h 80 m、70 km/h 150 m 不變；80 km/h 約 163 m；取消 90 km/h 200 m）。設定頁說明文字同步改成目前規則。
- 2026-12-09：40 km/h 的進入距離改為 30 m（40 以下 30 m），插值重算：45 km/h 55 m、50 km/h 80 m、60 km/h 115 m、70 km/h 150 m、80 km/h 163 m、90 km/h 175 m。
- 2026-12-09：90 km/h 的進入距離改為 150 m → 70～90 km/h 都是 150 m（最遠 150 m）。
- 2026-12-09：進入距離改成只有兩點直線插值：40 km/h 30 m ～ 90 km/h 150 m（取消 50 km/h 80 m、70 km/h 150 m 這兩點）。
- 2026-12-09（17:24 實車記錄後）：(1) 相機的車速上限改看「相機目標」：沒標號誌的路口 80 km/h（原本看 E2E 目標，在台76 上 E2E 目標是省道號誌、上限 90，相機在 80–87 km/h 還在掃、還確認了交流道匯入點）；超過就暫停掃描、不確認。(2) 相機確認時目標最遠 130 m（原本 200 m；實車在 200 m 外就確認，看到的是別的號誌）。(3) 辨識硬體自動選擇：GPU 要比 CPU 快 20% 以上才用（原本 10%；SM6115 GPU 235 / CPU 262 ms 選了 GPU，背景偵測時畫面每 2 秒 4–9 格超過 80 ms）。
- 2026-12-09：新增設定「路口號誌 E2E 切換距離」（動態E2E模式-OSM判定 底下，pref viewer_osm_enter_dist）：短（40 km/h 30 m ～ 90 km/h 150 m）、中（40 m ～ 160 m，預設）、長（50 m ～ 170 m）。例：60 km/h 短 78 m／中 88 m／長 98 m。osm_logs 的 tick 多記 enter_profile。
- 2026-12-10：設定頁說明全部改短、重新排版；按鈕「立即檢查更新」改為「檢查更新」。

## 12. 已知限制

- 上下重疊在剛啟動 / GPS 中斷時只能靠「任一層號誌＋車速 < 80」或相機；高架塞車時底下有號誌會進實驗模式。
- OSM 號誌標記不完整的路口會漏；「也包含沒有號誌標記的路口」可補，但會更常進實驗模式。
- 手機 GPS 在高樓間可能飄 20–30 m，平行側車道可能比錯；請用收集的記錄評估。

## 背景執行（2026-12-10）

切到其他 App（例如導航）或關閉螢幕時，OSM 判定與號誌辨識照常執行、照常切換 comma 的 E2E。

- **保持連線**：`app.dart` 的 `_wantBackground` 納入 `osmExp`；開啟時離開 App 一律啟動 `OpviewKeepAliveService`（connectedDevice＋location，GPS 在背景照常更新），不受「背景執行」開關與聲音提醒影響。log：`背景執行：保持連線（…、動態E2E模式-OSM判定）`。
- **背景驅動辨識**：`_syncDetection` 原本只在 `build` 呼叫；背景不會 build，OSM 需要相機（`wantsCamera`）時沒有人啟動背景號誌偵測。`augmented_road_view.dart` 新增 `_bgSyncTimer`（500 ms），App 不在前景（`lifecycleState` 為 paused / hidden / detached）時改由計時器呼叫 `_syncDetection`。
- **背景一律小模型**：背景看不到畫面，`model3d = _model3d && _appVisible`；開了 3D 道路畫面時，背景改走 signalOnly（Lite1 太慢退 Lite0、只偵測號誌），不需要相機時停止辨識；回前景下一次 build 自動切回 3D。
- `inactive`（通知欄拉下、系統對話框）仍算看得到畫面，不切換。

## 分享記錄（2026-12-10）

顯示設定 → 帳號與工具 →「OSM 判定記錄」→「分享 OSM 記錄」：列出 `osm_logs/` 所有記錄（新的在前、顯示時間與大小、記錄中標示），勾選後打包成一個 zip（2026-12-16 起內含 `<開始時間>.jsonl`，不分資料夾、每趟檔名不同；舊的 exp.jsonl 也會改名放進去）。

- Android 10 以上：存到「下載/opview/opview-osm-<時間>.zip」再開分享選單（MediaStore，不需權限；`opview-osm-*` 只留 3 天內）。
- Android 9 以下：存到 App 外部資料夾，畫面顯示路徑。
- 記錄中的那一次先 flush，分享到按下為止的內容。
- 打包在原生背景執行緒（`MainActivity.shareZip`），不會卡畫面。

---

## GPS 融合（EKF）— 第一步：影子模式（2026-12-12）

依《APK_GPS_與_openpilot_感測器融合開發規格》第一步實作：**只算、只記錄，不影響動態 E2E 的判斷**（距離、目標、切換實驗模式都還是用原本的手機 GPS 加上 vEgo 里程）。

### 做了什麼
- `lib/services/osm/vehicle_ekf.dart`：2D EKF，狀態 [東 x, 北 y, 航向 θ（北 = 0，順時針）]，用平面近似座標（2026-12-13 起多一個車速比例 s，見下方修正）
  - **推算**（每 0.1 秒）：comma `vEgo` 和 `UIState.egoYawRate`（模型 orientationRate，0.5 秒內沒有就用方向盤推算；右轉為正）
  - **GPS 更新**（每筆）：位置 R = max(精度, 3 m)²（2026-12-13 改 max(精度 ÷ 1.5, 3 m)²）；車速 > 3 m/s 才用 GPS 航向（2026-12-13 改 5 m/s，轉彎時航向權重降低，見下方轉彎修正）
  - **延遲補償**：保留 2.5 秒推算歷史，GPS 依「收到時間 − 定位時間」（上限 2 秒）＋ `extraLagSec` 回到當時更新後再往前重播
  - **停車鎖定（ZUPT）**：車速 < 0.3 m/s 不推算；位置已收斂時也不讓 GPS 飄移拉走
  - **異常值**：離推算 > 30 m 且精度 > 10 m 就略過；連續 3 筆略過就重設到 GPS
  - **P 上限**：位置標準差最多 100 m、航向最多 180°（長時間沒 GPS 也不會爆）
  - 離原點 10 km 自動換原點（平面近似誤差）
- `estimateGpsLag()`：比對 comma vEgo 和 GPS 車速的時間曲線，找 GPS 落後幾秒（正規化互相關，車速比例差不影響；等速時估不出來）
- `osm_exp_service.dart`：接上 EKF，記錄影子結果
- `test/vehicle_ekf_test.dart`：單元測試

### 和規格不同的地方（刻意）
| 規格 | 實作 | 原因 |
|---|---|---|
| Kotlin 原生 | Dart | OSM E2E 全在 Dart，同一個 isolate 直接用，免 MethodChannel |
| 20 Hz 推算 | 10 Hz | 跟著 OSM E2E 原本的 0.1 秒 tick，vEgo 本身也只有約 20 Hz |
| 加鎖 | 不加 | Dart 單一 isolate，不會同時進入 |
| liveLocationKalman 角速度 | `egoYawRate` | opview 沒有訂閱 liveLocationKalman，用已有的模型/方向盤角速度 |
| （無） | 延遲補償＋延遲估計 | 依延遲報告加上 |

### 延遲報告（你提供的 log：20261210-210610）怎麼用
- 72 筆 30 秒統計：每 30 秒收到 26～31 筆、精度太差 0 筆、間隔中位數 1.0 秒（最長 1.9 秒）
- **定位延遲中位數 0.0～0.1 秒**：這是「收到時間 − Android 定位時間戳」，只算到 Android 回報之後的部分；GNSS 晶片本身的濾波延遲（一般 0.3～1 秒）看不到，所以**報告對真正延遲不夠詳細**
- 因此：每筆照報告的 age 補償（預設 `extraLagSec = 0`），另外用 `estimateGpsLag()` 從實際開車資料反推真正延遲；估出來穩定後再把差值填進 `extraLagSec`
- （小模型背景辨識約 650 ms 是另一條路徑，和 GPS 延遲無關）

### 怎麼看結果
debug log 每 30 秒（和 GPS 統計同時）多一行：
```
[opview] 動態E2E-OSM EKF（30 秒）：更新 29 筆、略過 0 筆、重設 0 次；車速 > 8 m/s 時 GPS 比推算位置落後 2.1 m（約 0.1 秒，20 筆），
橫向差中位數 1.3 m；位置標準差 2.4 m、航向標準差 1.8°；GPS 延遲估計 0.65 秒（相關 0.97、29 筆）
```
- **GPS 延遲估計**：最重要的數字。要有加減速（車速標準差 ≥ 1 m/s）才估得出來；相關 < 0.8 不可信。市區走走停停最準
- 「落後 X m」：已補償後剩下的沿航向偏差（含 vEgo 比例誤差、GPS 偏移，不完全等於延遲）
- 位置標準差長期 > 10 m、或常常「重設」→ 參數需要調

OSM 記錄（osm_logs/…/exp.jsonl）新增：
- `ekf_upd`（每筆 GPS）：acc、age、lag（實際補償秒數）、v、gps_spd、along、cross、dist、ok、reset、hd_used
- `ekf_stats`（每 30 秒）：上面那行的數字，加 `lag_est`、`lag_corr`、`lag_n`、`lag_ego_std`
- 原本每筆紀錄多 `ekf` 欄位：EKF 位置/航向/標準差、角速度來源、用 EKF 位置比對到的道路（`way`、`same_way` 是否和 GPS 比對到的同一條、`sig_d` 前方號誌/路口距離）

### 驗證重點
1. **角速度方向**：右轉時 `ekf.hd` 應該變大。若轉彎後航向越來越歪（`hd_std` 小但 `cross` 大），就是 egoYawRate 正負號相反
2. **延遲**：多跑幾趟看 `lag_est` 是否穩定（例如都在 0.5～0.8 秒）
3. **same_way**：大部分時間應為 true；false 時看是在高架/平面並行或路口
4. 隧道/地下道：`ekf_upd` 斷掉期間 `ekf` 位置應連續、`pos_std` 慢慢變大，出隧道後第一筆 GPS `dist` 應該不大

### 可調參數（`EkfParams`）
| 參數 | 預設 | 調整時機 |
|---|---|---|
| `extraLagSec` | 0 | 填 `lag_est` − 報告的 age（例如 0.6） |
| `speedScaleStd` | 0.005 | 比例已由狀態 s 估計，這裡只剩短時間變化（`estimateScale: false` 時自動用 0.03） |
| `estimateScale` | true | false = 不估 s（修正前的 3 狀態） |
| `scaleInitStd` / `scaleWalk` | 0.03 / 0.003 | s 的初始不確定度 / 每 √秒 可變化量 |
| `gpsSpeedSigma` / `gpsSpeedMinV` | 0.3 m/s / 5 m/s | GPS 車速量測雜訊 / 低於這個車速不估 s |
| `gpsSpeedSteadySec` / `gpsSpeedSteadyDv` | 2 s / 0.5 m/s | 等速判斷（加減速時不用 GPS 車速） |
| `gpsAccToSigma` | 1.5 | GPS 位置標準差 = accuracy ÷ 這個 |
| `lateralNoise` | 0.3 | 轉彎後橫向偏差大時加大 |
| `yawRateStd` / `yawRateRelStd` | 0.02 / 0.1 | 航向常被 GPS 拉動時加大 |
| `gpsMinSigma` | 3 m | GPS 精度回報太樂觀時加大 |
| `outlierDistM` / `outlierAccM` | 30 / 10 | 常被誤判為異常值時放寬 |
| `headingMinSpeed` | 5 m/s | 低於這個車速不用 GPS 航向（原本 3） |
| `turnYawRate` / `turnLookbackSec` / `turnSigmaMult` | 0.1 rad/s / 1 s / 3 | 定位前 1 秒內 \|角速度\| 超過 0.1 → GPS 航向標準差 × 3；`turnSigmaMult: 1` = 關掉轉彎修正 |
| `headingAccBaseDeg` / `headingAccPerM` | 0 / 0（關） | GPS 航向標準差 ≥ 基本值 + 每公尺精度；要試可填 5.7 / 1.15（accuracy 9.9 m 時 ≈ 17°） |

### 2026-12-13 修正：EKF 固定落後 GPS（車速比例）
實車 12/12 三趟 exp.jsonl（16:27、17:55、18:46 出發，約 1.5 小時）：
- 手機 GPS 本身正常：每秒 1 筆、捨棄 0、定位延遲 0.1 秒；偶爾斷 5～7 秒（18:50、18:54），各造成約 3 秒「定位太舊」
- **EKF 位置固定落後 GPS**：車速 > 8 m/s 時沿航向差中位數 3.4 / 4.2 / 8.4 m（國道那趟 12～19 m），一直是正的（GPS 在前）；
  EKF 自己回報的位置標準差卻只有 2～3 m（過度自信）
- 用 EKF 位置往前找號誌，距離比 GPS 版**多 4～8 m**（p90 11 m）→ 第二步若直接改用 EKF，進 E2E 會晚約 0.3～0.7 秒
- 原因：vEgo 比 GPS 車速低約 1%（p90 3%）；原本沒有估車速比例，推算雜訊又設得很小，GPS 位置的 R 用 accuracy²
  （Android 幾乎都回報 9.9 m → R ≈ 100 m²），GPS 每秒只拉回約 1.5% 的差距 → 固定車速偏差變成固定位置落後
  （≈ 偏差 0.15 m/s ÷ 增益 0.015 ≈ 10 m），收斂時間常數約 1 分鐘

修正（`vehicle_ekf.dart`）：
- 狀態加第 4 個 **s = 車速比例**（實際車速 = s × vEgo，初始 1、標準差 3%，限制 0.85～1.15），由 GPS 位置一起估
- **GPS 車速量測**：vEgo > 5 m/s、定位前 2 秒內 vEgo 變化 < 0.5 m/s（等速，GPS 車速延遲不影響）→ GPS 車速 = s × vEgo
- 低速（vEgo ≤ 5 m/s）時 GPS 位置 / 航向更新**不改 s**（停車場 GPS 飄移會把 s 拉到 0.85）
- GPS 位置 R 改用 max(accuracy ÷ 1.5, 3 m)²（Android accuracy 是 68% 圓半徑，不是每軸標準差）
- 異常值重設時保留已估的 s；更新改用 Joseph 形式（低速凍結 s 時 P 仍正確）

用三趟紀錄離線重播（vEgo / 角速度取自 exp 每 0.5 秒的值，GPS 取自 exp.gps）：
| 趟次 | 修正前 沿航向差 p50 / p90 | 修正後 p50 / p90 | s |
|---|---|---|---|
| 16:27 | 2.7 / 4.7 m | 1.3 / 2.9 m | 1.02 |
| 17:55 | 3.7 / 8.8 m | 0.5 / 2.4 m | 1.00 |
| 18:46 | 7.6 / 10.6 m | 0.6 / 3.3 m | 1.01～1.02（行駛中） |
只做位置 R 的修改、不估 s：18:46 那趟仍有 9.2 m → 主要是 s 的效果。

新記錄欄位：`ekf_stats.scale` / `scale_std` / `spd_n`（GPS 車速採用筆數）、`exp.ekf.scale`、`ekf_upd.spd_used`；
debug log 的 EKF 行多「車速比例 1.012（GPS 車速採用 N 筆）」。
**還是影子模式，不影響 E2E 判斷。** 下一趟看：沿航向差中位數應該在 ±2 m 內、s 穩定在 1.00～1.03。
`extraLagSec` 先維持 0：修正後剩下的沿航向差仍是正的（GPS 稍微在前），再加延遲補償只會更偏。

### 2026-12-13 轉彎修正：轉彎時少信 GPS 航向
三趟紀錄：直線時 EKF 與 GPS 航向只差約 1°（平均偏差 0.1～0.3°），轉彎時差到 5～8°、最多十幾度。
用 GPS 前後兩筆位置的弦線方向（沒有 bearing 的延遲）當參考，EKF 航向誤差在轉彎約 4°、直線約 1.6～2°
→ 大部分是手機 GPS bearing 在轉彎時延遲、跳動，原本 5～10° 的標準差讓它把航向往錯的方向拉。

修正（`vehicle_ekf.dart`，參考 openpilot 端 OSM 用 GPS 融合的做法，獨立實作）：
- 轉彎（定位前 1 秒內 |角速度| > 0.1 rad/s）時 GPS 航向標準差 × 3（預設 10° → 30°），主要靠角速度推算
- 車速 5 m/s 以下不用 GPS 航向（原本 3 m/s）
- 航向標準差跟位置精度連動（5.7° + 1.15° × accuracy）也實作了但**預設關**：
  三趟重播直線橫向偏移 p90 6.5 → 9.3 m、轉彎航向誤差也變大；不過那批紀錄的角速度只記到小數 1 位
  （0.1 rad/s 以下都變 0），重播時推算的航向本來就偏差，對「少信 GPS」不公平，等新紀錄再評估

模擬（測試）：一直以 0.15 rad/s 右轉、GPS 航向延遲 1 秒 → 航向最大誤差 3.5° → 0.6°。
三趟重播（車速 > 8 m/s，橫向偏移 |cross| p50 / p90）：
| 趟次 | 修正前 | 修正後 | 轉彎時 修正前 → 後 |
|---|---|---|---|
| 16:27 | 0.8 / 2.1 m | 0.8 / 2.3 m | 1.9 → 2.2 m（只有 3 筆） |
| 17:55 | 1.6 / 4.5 m | 1.6 / 4.9 m | 1.1 → 0.9 m（16 筆） |
| 18:46 | 1.6 / 6.6 m | 1.5 / 6.6 m | 3.5 → 3.5 m（76 筆） |
重播看不出明顯差別：舊紀錄角速度解析度太粗、轉彎樣本也少。這次的主要目的是讓下一趟紀錄能評估：
- `exp.ekf.yaw` 改記到小數 3 位
- `ekf_upd` 多 `turn`（轉彎中）、`hd_sig`（這筆 GPS 航向用的標準差，度）、`yaw`（rad/s）
下一趟看：轉彎時 `ekf_upd.cross` 有沒有比直線大很多、`turn = true` 的筆數；有新紀錄後再重播決定 `headingAccPerM` 要不要開。

可能的下一步（未做）：已比對到道路、而且路段不模糊時，用道路幾何方向當航向參考（openpilot mapsd.py 是把位置吸附到路線上、
地圖以路線方向為準）。轉彎時道路方向比 GPS bearing 準得多，但比對錯路時會把航向拉錯，要先有比對信心的判斷。

### 第二步：道路比對改用 EKF，自動退回 GPS（2026-12-13，v2.1.0）
紀錄 2e87d12c（26 分鐘）確認：車速 > 8 m/s 時 EKF 與 GPS 沿航向差 p50 1.1 / p90 3.2 m、橫向 p50 0.7 / p90 2.2 m，
直線航向差 p50 0.7°；車速比例 1.00～1.02；位置標準差最大約 2.4 m；異常值 2 筆、重設 1 次。依使用者決定直接改用，不加開關。

- 每筆精度合格的 GPS 定位（時機不變）先問 EKF 可不可靠（`EkfSourceSelector`，`vehicle_ekf.dart`）：
  - 用 EKF：初始化 / 重設後滿 **3 秒**、航向已用 GPS 校正、位置標準差 **≤ 5 m**、航向標準差 **≤ 8°**
  - 已經在用 EKF：位置標準差 **> 8 m** 或航向標準差 **> 12°**（或重設、航向失效）才退回 GPS；退回後要再符合上一行才切回（遲滯，不會來回跳）
- 用 EKF 時：道路比對、往前找號誌都用 EKF 的位置與航向；EKF 已補 GPS 延遲，是「現在」的位置，所以距離的里程基準用現在的里程
- 用 GPS 時：和 v2.0.17 一樣（GPS 位置、車速 > 2 m/s 時的 GPS 航向，里程扣掉定位到現在走的距離）
- 沒有 GPS 時仍照原本的逾時處理（EKF 推算不會單獨觸發比對）
- 紀錄：`exp.pos_src` = `ekf` / `gps`；`exp.pos_why` = `ok`（用 EKF）/ `none`（EKF 還沒輸出）/ `init`（剛初始化或重設）/
  `hd`（航向未校正）/ `pos_std` / `hd_std`（標準差太大）；`ekf_stats` 多 `src_ekf` / `src_gps`（30 秒內各用幾次），debug log 的 EKF 行也會寫
- 門檻在 `EkfSourceSelector` 的建構參數，之後看紀錄 `pos_why` 的分布再調

### 2026-12-14 修正（v2.1.1，外部審查後）
審查指出五點，對照原始碼查證後全部修：
1. **只看 EKF 自報的標準差**：EKF 過度自信（標準差小但位置偏）時擋不住。現在也看這筆 GPS 和 EKF 預測的差距
   （`EkfGpsResult.dist`）：切到 EKF 要 ≤ max(15 m, 3σ)；在用 EKF 時 > max(25 m, 3σ) 或 GPS 被 EKF 當成異常值 → 不可靠（`gps_diff` / `gps_rej`）。
   2e87d12c 的差距 p50 2.5 / p90 5.3 / p99 10 m，超過 15 m 的只有重設那幾筆，正常行駛不會擋到
2. **斷訊時不評估**：斷訊時本來就不比對（沒有定位），決策沒有誤用 EKF；但狀態與紀錄會停在最後的值。
   現在計時器每 0.1 秒檢查，定位超過 3 秒沒更新 → 來源標成 gps、原因 `stale`，恢復後重新連續 2 筆可靠才切回
3. **精度 ≤ 10 m 的跳點全盤接受**：EKF 另加馬氏距離把關 ix²/(Pxx+R) + iy²/(Pyy+R) > 4²，且差 > 15 m → 不採用（不管回報精度）；
   靜止時不把關（GPS 位置本來就不採用，停等時慢慢飄不該累積成重設）。真的是推算漂掉了的話，連續 3 筆一樣重設到 GPS
4. **沒有連續筆數**：切到 EKF 要連續 2 筆可靠；標準差或差距超標要連續 2 筆才退回。沒輸出、剛重設、航向失效、逾時立刻退回
5. **時間倒退**：時間戳沒有比上一筆新的定位整筆跳過；定位延遲 > 2 秒不套用到 EKF（原本當成 2 秒）

測試缺口：選來源與里程基準抽到 `exp_position.dart`（`ExpPositionPicker`，不碰 GPS 串流 / 計時器），
`test/exp_position_test.dart` 測正常行駛、GPS 跳點時的切換、切換瞬間的跳動上限、斷訊、時間戳、里程基準。

重播（只重播來源選擇；EKF 本身用紀錄裡的值）：2e87d12c 97.6% 用 EKF、切換 1 次；2b957b35 98.0%、1 次；
90132255 62.4%（開頭一段航向還沒校正）、1 次。

紀錄：`pos_why` 多 `gps_diff` / `gps_rej` / `stale`；`ekf_upd` 多 `gated`；`ekf_stats` 多 `gated`（馬氏距離擋下）、
`stale_fix`（太舊沒套用）、`old_fix`（時間戳沒更新跳過）。

### 2026-12-14 隧道內斷訊推算（v2.1.2）
原本定位超過 3 秒沒更新就不比對，目前目標照里程倒數 8 秒後放掉，隧道裡的號誌找不到。現在（`tunnel_dr.dart`，`TunnelDeadReckoner`）：
- **判斷是不是隧道**：最後一次可信比對（不是上下重疊分不出層）在 10 秒內，而且
  - OSM：從那個位置沿道路往前「斷訊後已走距離 + 200 m」內有 `tunnel=*` 的路（定位常在隧道口前就斷）→ 來源 `osm`
  - 或 TDX：最近 60 秒的路段報告，目前路段或前方路段名稱有「隧道」→ 來源 `tdx`（`TdxTrafficService.tunnelHint`）
- **吸附與前進**：每 0.5 秒從上一次推算位置沿道路往前（這段時間 comma vEgo 積分的里程 × EKF 車速比例），
  岔路照 `OsmRoads.ahead` 的接路規則（同名道路、轉角小的優先）；推算位置照常往前找號誌，目標來源標 `tunnel`，`known` = true
- **結束**：收到精度合格的定位（`gps`，接著用推算位置當上一次比對繼續）、道路走到盡頭（`road_end`）、
  出隧道 300 m 還沒有定位（`left_tunnel`；只靠 TDX 判斷的最多推算 2 km）、推算超過 20 km（`max`）→ 回到原本的「定位太舊」，
  這次斷訊不再重新開始，等下一筆定位
- `OsmRoads` 多了 `isTunnel`、`advance`（沿路往前 N 公尺）、`tunnelAhead`（前方第一條隧道的距離）、`positionOf`
- 紀錄：`exp.tunnel` = `{src, d, way, in, lat, lon}`（`in` = 推算位置在不在隧道路段上）；`tunnel` 事件 `{on, src, tdx, d, way, name, in}` /
  `{on: false, why, src, d}`

#### 補強（同日，依使用者）
- **岔路看轉向**：每一步把 EKF 航向和吸附道路方向比（先扣掉方向吻合時記下的航向差與位置差，只看最近一段的變化）。
  差 > 25° 連續 50 m → 判定走錯岔路，在「EKF 位置＋位置差」用 EKF 航向重新比對道路，找到方向合的路就改接（`reanchors`），
  找不到就停止（`heading`）。沒有 EKF 航向時照原本的接路規則
- **一般斷訊用 EKF 推算**：不是隧道（或隧道推算結束）時，定位超過 3 秒沒更新就用 EKF 的位置與航向（GPS 斷了 EKF 仍照角速度＋車速推算）
  每 0.5 秒比對道路、往前找號誌（不更新「最後一次可信比對」）。停止：收到定位、EKF 位置標準差 > 15 m（`std`）、斷訊 > 40 秒（`time`）、
  EKF 航向失效（`no_ekf`）、改用隧道推算（`tunnel`）。停止後這次斷訊不再開始。
  用 6 份紀錄模擬斷訊（中途拿掉 GPS，和之後的定位比）：沒斷訊時 EKF 和 GPS 本來就差 5～9 m，
  斷 10 / 20 / 40 / 60 秒的中位數誤差 10～20 / 14～26 / 16～36 / 20～42 m，p90 18～34 / 27～54 / 44～105 / 62～152 m（各份紀錄的範圍）；
  20 秒時 EKF 回報的位置標準差中位數 8～12 m，所以上限設 15 m（約 25～30 秒；再久 p90 誤差超過比對半徑 35 m 太多）
- **GPS 回來先確認**（`DrExitGate`）：推算中收到的定位離推算位置 > 30 m（加上兩者里程差）先不採用（`dr_wait`），
  下一筆和它一致（兩筆距離和里程差相差 ≤ 15 m、間隔 ≤ 5 秒）才採用；離推算位置 30 m 內直接採用
- 紀錄：`exp.pos_src` = `tunnel` / `ekf_dr`；`ekf_dr` 事件 `{on, pos_std, hd_std}` / `{on: false, why, pos_std, gate}`；
  `tunnel` 結束事件多 `reanchors`、`gate`（`agree` / `pair`）；`exp.tunnel` 多 `hd_diff`、`reanchors`



## 測速照相提前 E2E ＋ 地面高程判斷上下重疊（2026-12-16）

依你的指示：「動態 E2E 號誌外，再加上高速上遇到測速照相，如果車速超過測速照相值，根據車速 110 公里提前 300 公尺、中間插值、50 公里 50 公尺處切換到實驗模式；將高度 DTM 判定融入重疊道路的條件判斷」。

### 一、測速照相提前 E2E

**資料**（osm_update.dart）
- 來源：opview-osm 固定 Release「cameras」（每天更新）。先抓 `tw_cameras_summary.json`，SHA-256 和手機上的一樣就不下載；不同才下載 `tw_cameras.json.gz`，驗證大小、SHA-256、內容格式才替換（先寫 .download 再改名）。
- 跟著原本的「檢查更新」一起跑（打開 App 至少隔 6 小時、或手動按「檢查更新」）。設定關閉時不下載。
- 設定頁「OSM 資料」多兩行狀態：地面高程點數、測速照相筆數。

**找前方測速點**（osm_cameras.dart `OsmCameras.ahead`）
- 比對到的道路沿行進方向往前 700 m，每段線段找 30 m 內的測速點。
- 有方向的測速點：和行進方向差 45° 以內才算（對向車道的不算）；雙向 / 未知方向的都算。
- 速限未知（limit_kph = 0）不算。
- 測速點標「國道 / 快速道路」但目前這段不是 motorway / trunk（含匝道）→ 不算（高架上的測速不讓底下平面道路觸發）。
- 目前這段是高架 / 橋（高度層 > 0）但測速點沒標「國道 / 快速道路」→ 不算（底下平面道路的測速不讓高架觸發）。
- 上下重疊分不出哪一層時：每一層都找，取最近的。

**判斷**（osm_cameras.dart `CameraDecider`）— 同日第二版依你的指示：「測速照片提前切換的距離請依照台灣駕駛習慣以及 opview 延遲重新計算動態距離，離開的距離也請重新計算，應該要用秒判定，比如 2 秒或 3 秒車速距離」
- 進入：車速 > 測速點速限（等於不算），而且距離 ≤ 提前距離（下面的動態公式）。
- 維持：進入後一直維持到通過測速點「車速 × 3 秒」（至少 10 m）。**通過測速點之前一律不交回**（第四版依你：「交回是過測速點才交回」）：減速到速限以下、甚至停下來、比對暫時找不到這支測速點、定位逾時（照 comma 里程繼續推算距離）都維持。只有把設定關掉或 opview 停止時才會立刻交回。
- 區間測速：起點前照定點判斷；通過起點後，區間內超速就切、降到「速限 ＋ 容許值 − 3 km/h」以下交回，區間終點後「車速 × 3 秒」解除（第四版曾改成切了就維持到終點，第五版依你改回降速交回）。
**第五版**（依你：「區間測試改回降速交回」、「追加語音提示前方測速照相限速（看參數是多少）您已超速，請調整巡航車速」、「超速超過 40km 不播報語音」）
- 區間測速改回：區間內降到「速限 ＋ 容許值 − 3 km/h」以下交回，之後再超速可以再切；區間終點後車速 × 3 秒解除。定點測速維持第四版（通過測速點才交回）。
- 語音：為某支測速點切到 E2E 的那一刻播「前方測速照相，限速 X 公里，您已超速，請調整巡航車速」，X 是那支測速點資料裡的速限（不含容許值）。
  - 播放沿用「注意碰撞」同一條路徑（MainActivity 的 alertSound voice，起步提醒同一個 Google 語音引擎，即時合成），不看起步提醒的聲音設定，openpilot 警示中也會播。
  - 同一支測速點只播一次（區間內降速交回後再切不重播）；播完 TDX 語音播報會等 4 秒以上再播。
  - 我的解讀：「切的那一刻」車速（comma vEgo）比該測速點速限高超過 40 km/h 時，這支不播語音，E2E 照切；之後減速也不補播。
  - 記錄 exp.jsonl 多一行 `spdcam_voice {id, limit, d, v, over_kph, skip}`。
  - 第六版：設定新增「測速照相超速語音」開關（預設開；只在「測速照相提前 E2E」沒關時顯示）。關掉 = 靜音，E2E 照樣提前切，只是不播；記錄的 spdcam_voice 多 `muted`。

- 進入、解除都要連續 0.5 秒（和號誌相同）。車速用 comma 的 vEgo。

**提前距離怎麼算**

提前距離 = 車速 × 2.0 秒 ＋（車速² − 速限²）÷（2 × 0.8 m/s²）＋ 速限車速 × 1.0 秒，上限國道 / 快速道路 600 m、一般道路 300 m。

1. 延遲 2.0 秒（opview 從「該切」到 comma 開始減速）：
   - GPS 位置還沒補償的延遲約 0.6 秒（本文件前面的實測：GPS 延遲估計約 0.65 秒，設定的額外補償預設 0）。
   - 判斷週期 0.1 秒 ＋ 防彈跳 0.5 秒。
   - 送出指令 / HTTP 約 0.1 秒（指令改變時立刻送）。
   - comma 切到實驗模式到真的開始減速，估計約 0.7 秒（**沒有實測**，是我的估計）。
   - 合計約 2.0 秒。
2. 減到速限的距離，用 0.8 m/s²：放油門加輕踩煞車的舒適減速。台灣駕駛的習慣是看到測速告示牌就開始慢慢降，不會在測速點前急煞；0.8 m/s² 大約是 110 降到 100 用 3.5 秒、120 降到 100 用 7 秒。
3. 緩衝 1.0 秒：到測速點前 1 秒已經在速限（用速限車速算距離）。
4. 上限依道路交通管理處罰條例第 7 條之 2：測速告示牌要放在測速點前「高速公路、快速公路 300～1000 m，一般道路 100～300 m」。一般道路超過 300 m 時駕駛也還看不到告示牌，所以封頂 300 m；國道取 600 m（約 130～140 km/h 才會碰到），避免太早切。
5. 搜尋距離跟著從 400 m 改成 700 m，比 600 m 上限再多一點，才不會晚發現。

**距離表**（定速開過去、固定測速；實際「切換」會再晚約 0.5 秒防彈跳的距離）

| 速限 | 車速 | 提前距離 | 約幾秒前 | 離開距離（通過後） |
|---|---|---|---|---|
| 國道 100 | 105 | 136 m | 4.6 秒 | 88 m |
| 國道 100 | 110 | 190 m | 6.2 秒 | 92 m |
| 國道 100 | 120 | 307 m | 9.2 秒 | 100 m |
| 國道 100 | 130 | 433 m | 12.0 秒 | 108 m |
| 國道 100 | 140 | 569 m | 14.6 秒 | 117 m |
| 國道 90 | 100 | 172 m | 6.2 秒 | 83 m |
| 國道 90 | 110 | 279 m | 9.1 秒 | 92 m |
| 國道 110 | 120 | 208 m | 6.2 秒 | 100 m |
| 國道 110 | 130 | 334 m | 9.3 秒 | 108 m |
| 一般道路 60 | 70 | 118 m | 6.1 秒 | 58 m |
| 一般道路 60 | 80 | 196 m | 8.8 秒 | 67 m |
| 一般道路 60 | 90 | 284 m | 11.3 秒 | 75 m |
| 一般道路 50 | 60 | 100 m | 6.0 秒 | 50 m |
| 一般道路 50 | 70 | 169 m | 8.7 秒 | 58 m |

和第一版（110 km/h 一律 300 m、50 km/h 50 m）比：只超速一點點時切得比較晚（不必要的 E2E 時間變短），超很多時切得比較早（減速的空間夠）。

**離開距離**：通過測速點後「車速 × 3 秒」（至少 10 m）。取 3 秒不取 2 秒：部分測速照相是車子通過後才拍車尾，加上 GPS 位置誤差，多留 1 秒比較保險（100 km/h 時 3 秒約 83 m、2 秒約 56 m）。

**和號誌 E2E 共存**（osm_exp_service.dart）
- 號誌或測速照相任一個要 E2E 就送 `blended`；兩個都不要才交回 comma。各自判斷、各自解除。
- 測速照相沒有車速上限（號誌在 80 / 90 km/h 以上不介入，測速照相照常）。
- 只有測速照相要 E2E 時，送給 comma 的 `reason` 是 `spdcam`；payload 多 `cam_m`（到測速點距離）、`cam_limit`（速限）。comma 端不認得的欄位會略過。

**設定**（動態 E2E 底下）：「測速照相提前 E2E」
- 關
- 國道 / 快速道路（預設）：只在 motorway / trunk（含匝道）上找。依你寫的「高速上」選這個當預設
- 所有道路：一般道路也找

**設定**（第三版新增）：「測速照相超速容許值」−10 / −5 / 0（預設）/ +5 / +10 km/h。依你的指示：「測速照相設定加入車速超速誤差值 +10～−10，以 5 為單位，+5 就是可以容許車速高於測速 +5 km」。
- **2026-12-26 起選項改為**：關閉（僅語音通知）/ 0（預設）/ +5 / +10 / +15。「關閉（僅語音通知）」就是原本的測試模式：不切 E2E，不管車速多少，到提前距離語音提示一次；沒超速時只說「前方測速照相，限速 X 公里」。以前存 −5、−10 的讀成 0，存測試模式的變成關閉。下面的表是舊選項。
- 觸發速度 = 測速點速限 ＋ 容許值。車速 > 觸發速度才會提前切 E2E（等於不算）。
- 提前距離公式裡「減到速限」也改成「減到觸發速度」：容許值越大，切得越晚、越靠近測速點。
- 區間測速：區間內超過觸發速度就切，降到「觸發速度 − 3 km/h」以下交回。
- 預設 0：和第二版完全一樣。設定在「測速照相提前 E2E」不是「關」時才顯示。
- 送給 comma 的 payload 和記錄多 `cam_tol`；`cam_limit` 仍然是測速點原本的速限。

| 速限 100、車速 | 容許 −10 | −5 | 0 | +5 | +10 |
|---|---|---|---|---|---|
| 95 | 122 m | 不切 | 不切 | 不切 | 不切 |
| 105 | 224 m | 181 m | 136 m | 不切 | 不切 |
| 110 | 279 m | 236 m | 190 m | 142 m | 不切 |
| 115 | 336 m | 293 m | 247 m | 199 m | 149 m |
| 120 | 395 m | 352 m | 307 m | 259 m | 208 m |

### 二、地面高程（DTM）加進上下重疊判斷

**資料**：opview-osm 每月 Release 的 `tw_roads_ground.bin.gz`（tw_signals.json 的 `ground` 欄位）。
- 下載條件：`ground.roads_sha32` 要等於同一版道路資料 SHA-256 的前 8 碼；手機上沒有或 SHA-256 不同才下載；驗證大小、SHA-256、檔頭。
- 載入時再和手機上的 `tw_roads.bin.gz` 比一次（點數＋SHA-256 前 4 bytes）。**沒有檔案、或版本不合 → 完全照原本的邏輯**（記錄 `height.ground` 會寫原因：no_file / roads_sha / points…）。

**做法**（osm_ground.dart `StackHeightResolver`）
1. 偏差：在可信的平面路段（比對可信、旁邊沒有重疊道路、高度層 0、不是橋 / 隧道）累積「GPS 高度 − 地面高」，最近 10 分鐘至少 10 筆、離散度 ≤ 4 m 才用中位數。這會吸收 Android GPS 橢球高和 DTM 正高之間的大地起伏（台灣約 +18～+25 m）。
2. 投票：上下重疊分不出哪一層時，「GPS 高度 − 地面高 − 偏差」> 5 m 投高架、< 2.5 m 投平面，中間不投；GPS 垂直精度 > 12 m 不投。同一種票連續 3 票才採用。
3. 採用後：這一層照一般道路處理（不算上下重疊，所以 70 km/h 以上不用相機確認、也不會為了重疊開相機），但**不當成可信比對**，下一筆定位照樣重新投票，避免一次選錯被連續性鎖住。
4. 只處理「分不出來」的情況；已經靠連續性選定的比對不動。

### 三、實車怎麼驗證（看記錄 osm_logs/<時間>/exp.jsonl）

開始那一行（session）：
- `cameras`（筆數）、`cam_mode`（off / fast / all）、`ground`（ok 或沒用的原因）、`ground_known` / `ground_points`、`enter_cam`（提前 / 離開距離的參數）、`cam_tol`（超速容許值）。

每 0.5 秒的 `exp`：
- `spdcam`：`id`、`d`（到測速點）、`limit`、`type`（1 定點 / 2 區間）、`sec`、`fw`、`cam_fast`（國道 / 快速道路：上限 600 m）、`brg`、`off`（離道路幾公尺）、`enter_m`（這個車速和速限的提前距離）、`exit_m`（這個車速的離開距離）、`tol`（超速容許值）、`active`、`why`（over 超速進入 / under 沒超速 / far 還沒到 / hold 維持中 / section 區間內 / passed 已通過 / none 前方沒有 / off 設定關）。
- `cmd_src`：signal（號誌要的）/ spdcam（測速照相要的）/ null。
- `height`：`gnd`（地面高）、`alt`（GPS 高度）、`vacc`、`bias`、`bias_n`、`above`（比地面高多少）、`vote`（up / down）、`streak`、`pick`、`why`（ok / bias 偏差還不夠 / mid 中間不投 / streak 票數還不夠 / vacc / no_alt / no_ground / no_layer）。
- `match.h_pick: true`：這筆的道路是靠高度選出來的；`target.src = height`。

`exp_cmd`（指令改變時）多了 `src`、`cam_d`、`cam_limit`、`cam_tol`、`cam_why`。

建議驗證：
1. 國道開過一支已知的測速照相，車速比速限高：`spdcam.why` 應該從 far → over，`active` 變 true 時 `d` 大約等於 `enter_m` 減 0.5 秒的距離；通過後約 `exit_m` ＋ 0.5 秒的距離解除。
   另外看切換後到車子真的開始減速差幾秒，就能校正「延遲 2.0 秒」這個估計。
2. 同一支照相用速限以下的車速開過：`why` 一直是 under，不應切換。
3. 走市民大道高架 / 底下平面各一趟：重疊路段 `height.why` 先是 bias / streak，然後 ok；`pick` 是你實際走的那一層；`above` 高架應該大約 6～15 m、平面約 −2～+2 m。
4. 狀態列會顯示「｜測速 90 前方 230 m（E2E）」與「｜高度判斷高架 / 平面」。

### 四、我的預設和理由

| 項目 | 預設 | 理由 |
|---|---|---|
| 提前距離 | 車速 × 2 秒 ＋ 減到速限（0.8 m/s²）＋ 速限車速 × 1 秒；國道 600 m、一般道路 300 m 封頂 | 你要求依台灣駕駛習慣和 opview 延遲動態計算（推算見上面） |
| 道路範圍 | 國道 / 快速道路（可改成所有道路） | 你寫「高速上」 |
| 超速判斷 | vEgo > 速限 ＋ 容許值（預設 0，可選 −10～+10，每格 5） | 預設照字面；儀表通常高 2～5%，實際切換會比儀表看到的晚一點點 |
| 解除 | 通過後車速 × 3 秒（至少 10 m，＋0.5 秒） | 你建議 2 或 3 秒；取 3 秒涵蓋拍車尾的測速和 GPS 誤差 |
| 與號誌優先順序 | 任一個要就 E2E，各自解除 | 兩者都是要 E2E，不衝突 |
| 高度門檻 | 高架 > 5 m、平面 < 2.5 m、連續 3 票 | 一般高架橋面離地 6 m 以上；中間留空不投 |

### 五、沒有驗證到的地方

- 沒有實車跑過；也沒有真的 cameras / ground Release 檔可以下載測試，下載流程只做了程式審查（驗證邏輯和既有的道路資料下載相同）。
- E2E 不會照測速照相的速限減速，切到 E2E 之後怎麼減速取決於模型；0.8 m/s² 是「留給減速的空間」，不是 comma 真的會用的減速度。
- 延遲 2.0 秒裡「comma 切到實驗模式到開始減速約 0.7 秒」是估計，沒有實測。
- 測速告示牌實際放的位置每支不同；國道 600 m 上限是我取的中間值。
- 區間測速的座標我假設是起點；如果警政署資料的座標是終點或中點，區間的解除時間會不對（看記錄 `spdcam.sec` 與 `d` 可以確認）。
- 我沒有確認 comma 端怎麼使用 `reason` 欄位；新的值 `spdcam` 如果 comma 有白名單，可能只會影響顯示或記錄。
- OSM 來源的測速點（沒有 freeway 標記）在橋上 / 高架上不會觸發。
- 地面高程門檻（5 m / 2.5 m / 3 票）是依一般高架高度定的，沒有用實車記錄調過。

## 記錄檔改名、只保留 3 天（2026-12-16，依使用者）

- **檔名**：`osm_logs/<開始時間>/exp.jsonl` 改成 `osm_logs/<開始時間>/<開始時間>.jsonl`（例 `20261216-113000/20261216-113000.jsonl`），每趟檔名不同，直接貼給 AI 才分得出來。舊的 exp.jsonl 照樣列在分享清單、照樣能分享。
- **分享 zip**：裡面不再分資料夾，每趟一個 `<開始時間>.jsonl`；舊的 exp.jsonl 打包時也改成這個名字。
- **保留**：原本保留最近 30 次，改成只保留 3 天：資料夾名稱（開始時間）比現在早超過 72 小時就整個刪掉；名稱不是時間格式的看資料夾修改時間；正在記錄的那一次不刪。
- **何時清**：開 App 時、每次開始記錄時、打開「分享 OSM 記錄」清單時。「下載/opview/」裡分享過的 zip 原本就只留 3 天（不變）。

## 用 opview-osm 實際發佈的資料驗證（2026-12-16）

- **已發佈**：號誌 / 道路 `osm-20261214-1856`（tw_signals.json、tw_roads.bin.gz）、測速照相 `cameras`（tw_cameras.json.gz 2483 筆、summary）、DTM 原始檔 `dtm-2026`（21 個縣市 zip）。
- **沒發佈**：地面高程 `tw_roads_ground.bin.gz`（tw_signals.json 沒有 ground 欄位）。2026-12-15 的建置在第二個檔就失敗：內政部 zip 每幅有 .grd（E N H）＋ .hdr（圖幅說明），.hdr 的數字被當成坐標。已在 opview-osm 修好（見 opview-osm 的修改說明），本機用 21 個 DTM 檔跑出來 99.1% 道路點有地面高（武嶺 3267.7 m、台北 101 旁 8.4 m、金門 9.7 m），opview 的下載檢查（大小、SHA-256、roads_sha32、點數）和 OsmGround.parse 都通過。
- **測速照相**：格式、欄位、SHA-256 都和 opview 相容。模擬每支測速點從所在線段起點往前找：原本 1714 支找得到；放寬三條過嚴的條件後約 1960 支（見 osm_cameras.dart 檔頭）：
  - 沒速限（394 支，全是 OSM 來源）改用道路 maxspeed，約 230 支補得到
  - 標 freeway 但 OSM 是 primary 的路段（台 61 / 68 / 82 線，42 支）：附近 30 m 沒有 motorway / trunk 才算
  - 一般橋上的（73 支）：附近 30 m 沒有平面道路才算
  - 區間長度超過 20 km 當資料錯誤（台 61 線一支被算成 148.1 km，opview-osm 也修了）
- **沒改的**：離道路 30～50 m 的有 52 支（座標偏），沒放寬 [OsmCameras.nearM]，避免平行側車道誤觸發。
- opview-osm 的 `dtm_penghu.zip` 裝的是中部山區的圖幅，不是澎湖，建置時會跳過；澎湖要重新上傳正確的檔才會有地面高。

## DTM × 測速照相第二輪修正（2026-12-16，依使用者「評估實際台灣環境使用狀況去修 全部都改」）

審查文件「opview-DTM測速邏輯審查-20261216.md」列的 8 個問題全部改，加上記錄欄位。門檻依台灣實際道路決定。

| # | 問題 | 修法 | 依據 |
|---|---|---|---|
| 1 | 分不出哪一層時每層都找，別層的測速點也會觸發 | 每一層都要找得到測速點才當目標，取速限最高的（同速限取最近）；只有一層有 → 不切，記錄 `spdcam.stk_skip` | 台灣上下層的測速點多半只裝一層（五楊 / 國 1、台 61 高架 / 平面、市區高架 / 底下）；每層都有時前方一定真的有測速點，取最寬鬆的只會少切、不會多切 |
| 2 | 一票不確定（中間值、垂直精度差）就回到每層都找 | 選定一層後保持 30 秒：中間值、精度差、沒高度、反向票不到 3 票都不放掉；同一種票延長保持；那條路換成接續的同層道路也跟著 | 手機定位 1～5 秒一筆，30 秒在 100 km/h 約 830 m，夠涵蓋一般重疊段；反向連續 3 票照樣換層 |
| 3 | 地面高只取第一個候選（318 支重疊點有 19% 兩層差 > 2.5 m） | 平面：高度層 0 的候選各自比自己的地面高，取最接近的，落在 −4～+2.5 m 才投；高架：比每條平面候選都高 2.5 m 以上，而且（比平面都高 5 m 以上，或比高架自己底下的地面高 5 m 以上） | 台 72 24K、台 78 13K、台 13 24.2K、觀音隧道一帶兩層投影點差 6～7 m（山坡、河谷） |
| 4 | 偏差 10 分鐘就過期，長高架整段沒偏差 | 樣本留 1 小時，用最新一筆往前 10 分鐘的算中位數；最新一筆超過 10 分鐘 → stale，門檻放寬為高架 > 8 m、平面 < 2 m | 五楊約 40 km、汐五 21 km、台 61 長段高架，100 km/h 要 13～24 分鐘；GPS 高度偏差 10 分鐘以上可能漂 2～3 m |
| 5 | 國道 / 快速道路的點在 OSM 標 primary、secondary 的高架上（東大高架、左營高架橋、國 8 0K），底下平面路會觸發 | 標 freeway 或地址寫高架的點，走在平面一般道路、30 m 內有不相連的高架 → 不收 | 新竹東大高架 OSM 是 secondary、左營高架橋是 primary |
| 6 | 地下層永遠選不到 | 有高度層 < 0 或隧道的候選，比平面基準低 4 m 以上 → 投地下 | 市區地下道多半 5～7 m 深；隧道候選的地面高是山頂，不拿來當基準 |
| 7 | 區間測速離開道路後還一直保留到區間終點 | 進區間後連續 3 次確定比對（不是重疊分不出、不是高度選的）都已不在區間道路上（名稱 / ref 不同、不是匝道、40 m 內沒有區間道路）→ 不再保留，記錄 `spdcam_left` | 51 支區間多在台 9、台 2、台 61、台 64 這類省道，中間有路口或交流道（最長台 9 線 12 km、台 61 線 8.9 km）；40 m 涵蓋側車道和 GPS 偏移；匝道上還不算離開 |
| 8 | 警政署方向只有 8 方位、南北向是路線方向：145 支永遠不觸發（國道 57 支） | 30 m 內沒有任何道路和方向差 ≤ 45° → 方向不可信，當雙向（`brg_loose`）；對得上的照舊 45° | 汐五高架南向 29.5K 道路實際 285°、五楊南向 44.6K 49° |
| — | 地址寫高架 / 快速道路但沒標 freeway（水源快道路、OSM 信義快速道路） | 地址含「高架、快速道路、快速公路、快道路」→ 當成高架 / 快速道路上的點；含「橋下、高架下方、底下」不算；「快速路」是桃園、台中平面路名，不算 | — |
| — | 國道疊國道（五楊 / 汐五疊在國 1 上） | 地址寫「高架」的只給高架那層；標 freeway 沒寫高架的只給平面那層；只看同方向、不相連的 motorway | 警政署五楊、汐五的點地址都有寫「高架」 |

**模擬**（實際發佈的 2483 支、每支 30 m 內每條路兩個方向，從線段起點往前找）：找得到的 2111 → 2254 支；只找國道 / 快速道路 307 → 367 支。少掉 1 支（東大高架民族路上方：高架線形離點超過 30 m，原本只會讓底下平面路觸發）。

**記錄新欄位**：`spdcam.layer_src`（road / height / stacked / tunnel）、`spdcam.brg_loose`、`spdcam.sec_left`、`spdcam.stk_skip {layers, miss, near_id, near_d}`、`spdcam_left`（一行）、`height.stale`、`height.held`、`height.vote` 多 `under`、`height.why` 多 `hold`。

**每筆高度記錄（量雜訊用，只記錄、不影響判斷）**：每 0.5 秒一行的 `exp` 記錄多了下面這些欄位，用來量手機 GPS 高度的逐筆跳動和 15 秒變化，之後再訂「15 秒高度變化」輔助判斷的門檻。

| 欄位 | 內容 |
|---|---|
| `gps.alt` | 手機 GPS 高度（m，橢球高，台灣比海拔高約 18～25 m），沒有就 null |
| `gps.vacc` | 手機回報的垂直精度（m），沒有就 null |
| `elev.gnd` | 目前比對到那條路、那個位置的地面高（m，DTM 海拔） |
| `elev.lv` | 那條路的層（0 平面、1 以上高架、負數地下） |
| `elev.bt` | `bridge` / `tunnel` / null |
| `elev.bias` / `elev.bias_n` | 目前的高度偏差（GPS 高度 − 地面高的中位數）與樣本數，樣本不夠就 null |
| `elev.bias_stale` | 偏差超過 10 分鐘沒有新樣本 |
| `elev.h` | `gps.alt − gnd − bias`：扣掉偏差後離地面多高，平面路應接近 0，高架應有 5～15 m |

同一筆定位在兩次記錄之間不會變，看 `gps.age_ms` 就知道是不是新的定位。沒有地面高程資料（`height.ground` 有原因）或還沒比對到道路時不會有 `elev`。

建議錄的路段：平面路連續開約 10 分鐘、紅燈靜止 1～2 分鐘、上下高架匝道各一次、高架正下方的平面路。

## 氣壓計 ＋ GPS 自動學習補償（2026-12-16 第三輪，依使用者）

基準：herizon1054/opview `newmain` @ e6e3aeb（第二輪 DTM × 測速照相＋高度記錄）

依 Merlin：
- 「先確認讀不讀的到資料 讀的到就拿來用在高度跟導航判定 也一併紀錄」
- 「可以加入gps自動學習補償嗎?」→ 選 2（三項都做）
- 「改完直接推送」

### 一、氣壓計

#### 讀不讀得到：App 自己確認並記錄
- 新增 `android/.../OpviewBarometer.kt`（EventChannel `org.dragonpilot.opview/baro`），讀 Android `Sensor.TYPE_PRESSURE`，**不需要任何權限**。
- 開始動態E2E-OSM 時先回報感測器資訊，記錄檔多一行 `baro_info {has, name, vendor, res}`：
  - `has: true` = 讀得到（型號 / 廠商 / 解析度一起記）
  - `has: false` = 這支手機沒有氣壓計 → 全部照原本的 GPS 高度邏輯，什麼都不變
- 我這邊沒有實機可測，**讀不讀得到要看第一趟記錄的 `baro_info`**。

#### 處理（`lib/services/osm/baro.dart`）
| 步驟 | 內容 |
|---|---|
| 換算 | 氣壓 → 標準大氣高度 h = 44330 × (1 − (p/1013.25)^0.190263)（每 hPa 約 8.3 m） |
| 1 秒中位數 | 單筆雜訊約 ±1 m，開關車窗 / 冷氣尖峰被濾掉 |
| 擾動扣除 | 相鄰兩秒差 > 3 m/s（國道匝道爬升約 1.5 m/s）→ 當車內氣壓擾動，跳動扣掉，曲線保持連續 |
| 斷訊 | 超過 5 秒沒資料 → 沒有高度，之後換一段重新累積 |
| 15 秒變化 | d15 = 現在 − 15 秒前（同一段才算） |

#### 用在高度與導航判定（`osm_ground.dart`）
上下重疊分不出哪一層時，每筆定位依序投一票（前面投不出來才換下一個）：

1. **氣壓絕對高度**：比地面高 > 4 m → 高架、< 2 m → 平面、< −4 m → 地下
2. **GPS 高度**（原本的做法）：> 5 m 高架、< 2.5 m 平面（偏差過期或用學習值時 8 / 2 m）
3. **氣壓 15 秒變化**：前兩種都在灰色地帶時，15 秒內爬升 > 3.5 m → 高架、下降 > 3.5 m → 平面（要同時有平面與高架候選）

一樣要連續 3 票、選定後保持 30 秒。選出來的那一層決定往哪一層找號誌與測速照相（＝導航判定），和第二輪相同。

#### 氣壓漂移用 DTM 自動校正
- 可信平面路段（和 GPS 偏差同樣條件）累積「氣壓高度 − DTM 地面高」＝氣壓偏差（吸收天氣、海平面氣壓差、感測器偏差）。
- 取最新一筆往前 10 分鐘的中位數，至少 5 筆、MAD ≤ 1.5 m 才用。
- **漂移速度**：最近 30 分鐘樣本跨 5 分鐘以上時，用「新的一半 − 舊的一半」中位數差 ÷ 時間差估漂移（上限 ±0.002 m/s ≈ ±7 m/h）。長高架上沒有新樣本時，偏差照漂移速度往後推。
- 最新一筆超過 20 分鐘 → 不用氣壓絕對高度（只剩 GPS 與 15 秒變化）。

### 二、GPS 自動學習補償（跨行程保存）

存在手機 `SharedPreferences`（`osm_learn_v1`），每次開始動態E2E-OSM 讀回來，執行中每 60 秒、停止時寫回。新檔 `lib/services/osm/osm_learn.dart`。

| 項目 | 怎麼學 | 怎麼用 | 安全條件 |
|---|---|---|---|
| 高度偏差（GPS 高度 − DTM） | 這趟偏差可用（≥10 筆、MAD ≤ 4、沒過期）時，每 60 秒寫入目前所在 0.1° 格子（約 11 × 10 km），和舊值加權平均（權重 1/(n+1)，至少 0.2） | 這趟平面樣本還不夠時，用這格（沒有就用相鄰 8 格平均）的值當偏差 | 門檻放寬為 8 / 2 m，這趟樣本夠了就改用這趟的；鄰格差 > 4 m 不平均；180 天沒更新不用 |
| 車速比例 s（實際車速 ≈ s × vEgo） | EKF 收斂（標準差 < 0.01）時保存 | 下一趟 EKF 從這個值開始，初始標準差 0.015（原本 1.0 / 0.03），一樣繼續估 | 只收 0.90～1.10；60 天沒更新從 1.0 開始 |
| GPS 延遲（EKF 額外延遲） | 每 30 秒 estimateGpsLag（vEgo 與 GPS 車速曲線比對）；額外延遲 = 估到的延遲 − 定位時間戳已補的延遲 | 套用到 EKF（`extraLagSec`），保存後下一趟一開始就用 | **連續 3 次可信**（相關 ≥ 0.9、≥ 15 筆、車速有變化）且三次差 ≤ 0.3 秒才套用（取中位數）；中間一次不可信就重新數；估不出來不算中斷；**上限 1 秒**；差 < 0.05 秒不改 |

EKF 推算紀錄保留 2.5 → 3.5 秒（定位延遲上限 2 秒 ＋ 額外延遲 1 秒）。

### 三、記錄（`osm_logs/<時間>/<時間>.jsonl`）
| 位置 | 新欄位 |
|---|---|
| session 開始 | `learn {scale, lag, cells}` |
| `baro_info` | `has, name, vendor, res`（讀不讀得到） |
| 每筆 `exp.baro` | `has, p（hPa）, h, d15, n, jumps, fresh` |
| `exp.elev` | `b_h`（氣壓比地面高多少）、`b_bias_n` |
| `exp.height` | `src`（baro / gps / gps_learn / d15）、`learn`、`baro, b_bias, b_n, b_above, b_drift_mh, b_stale, d15` |
| `ekf_stats` | `lag_applied, lag_why（none/untrusted/trusted/spread/same/applied）, lag_extra, lag_chain, age_med` |
| `learn_upd` | `{kind: lag, v}`、`{kind: elev, cell, bias, n, v}` |

### 四、改動檔案
- 新增：`android/app/src/main/kotlin/org/dragonpilot/opview/OpviewBarometer.kt`
- 修改：`android/app/src/main/kotlin/org/dragonpilot/opview/MainActivity.kt`（註冊一行通道）
- 新增：`lib/services/osm/baro.dart`、`lib/services/osm/osm_learn.dart`
- 修改：`lib/services/osm/osm_ground.dart`、`lib/services/osm/osm_exp_service.dart`、`lib/services/osm/vehicle_ekf.dart`
- 測試：新增 `test/baro_test.dart`、`test/osm_learn_test.dart`；`test/osm_ground_test.dart` 加 8 個
- 文件：`OSM_EXP_MODE_zh-TW.md` 加一節

### 五、驗證
- `flutter analyze --no-fatal-infos`：無問題
- `flutter test --exclude-tags golden`：703 全過（第二輪 681 ＋ 22）
- 氣壓計原生碼只能在 CI 的 Android 建置與實機驗證；這裡沒有實機。

### 六、刻意的取捨（和你原本的描述不同或要注意的地方）
- 氣壓絕對高度門檻 4 / 2 m 比 GPS 的 5 / 2.5 m 窄：氣壓相對精度約 0.3 m，誤差主要在 DTM 與偏差。若實車記錄顯示誤判，先看 `b_above` 分布再調。
- 學習資料只有一組，不分車；換車後車速比例幾分鐘內會重新學到。沒有做「清除學習資料」的設定，需要的話再加。
- 15 秒變化只在前兩種都投不出來時用，而且要同時有平面與高架候選；爬山路段不在上下重疊時不會用到。

---

## 2026-12-17 comma 姿態（pitch）追加訂閱（只記錄，不參與選層）

依使用者「pitch 能用嗎」→「先確認這兩個分支livePose的狀況 可行的話追加訂閱」、「訂閱的時候注意一下延遲問題」。

### 一、兩個 comma 分支的狀況（2026-12-17 查）
| 分支 | 姿態 service | 結構 | webrtcd |
|---|---|---|---|
| herizon1054/openpilot `dplcc`（1cd2a94） | `livePose`（20 Hz） | orientationNED / velocityDevice / accelerationDevice / angularVelocityDevice（x, y, z, xStd…, valid）、inputsOK / posenetOK / sensorsOK、timestamp | aiortc；不認得的 service → SubMaster KeyError → 500 |
| Candy0707/openpilot `update`（93203ca） | 改名 `deviceMotion`（20 Hz，同 @129，欄位相同） | 同左 | libdatachannel；不認得的 service → 500 unknown_service |

- 兩邊的 opview 共用模組 `system/opview/stream.py` 相同（OPVIEW_STREAM_VERSION 2026-12-01c）：姿態沒有精簡表 → 整筆 `to_dict()` 送出；別名表沒有 livePose ↔ deviceMotion。
- locationd 只在 DEBUG 時才填 debugFilterState，平常是空的。
- 姿態來自 IMU + 相機，不用 GPS（comma 的 GPS 壞了不影響）。

### 二、opview 的做法
- `webrtcd_api.dart`：依序試 `livePose` → `deviceMotion` → 不訂（= 原本的請求）；只在 500 時換下一個，400 照舊直接回報。成功的那個每台 comma 記住，之後直接用。三個都 500 才回報「comma 端 webrtcd 可能未更新」。
- `cereal_adapter.dart`：收到 livePose / deviceMotion 交給 `PoseService`（帶 logMonoTime）。
- `pose.dart`（新）：
  - 往上速度 `v_up = sinθ·vx − sinφ·cosθ·vy − cosφ·cosθ·vz`（θ 俯仰、φ 滾轉、裝置座標速度；裝歪的角度已含在姿態裡，不需要校準角）
  - 只有 inputsOK、sensorsOK、orientationNED.valid、velocityDevice.valid 都成立才積分；comma 時間間隔 > 1 秒或倒退 → 換一段、高度從 0 重來
  - 15 秒高度變化 d15（同氣壓計）
  - 延遲：手機單調時鐘 − logMonoTime，取這段連線最小值當基準，每筆比基準多出來的 = 額外延遲（同 latency_tracker.dart）
- 只記錄，**不參與選層判斷**。

### 三、延遲 / 頻寬評估
- 整筆 livePose JSON 約 1.1 KB／筆 × 20 Hz ≈ 21 KB/s（≈ 0.17 Mbps）。主通道原本以 modelV2 精簡版為主（約 5.6 KB × 20 Hz ≈ 112 KB/s），加訂後資料通道約多 15%；含影像（0.5–5 Mbps）的整體只多 3–10%。
- comma 端多一個 SubMaster、每秒 20 次 to_dict + json.dumps（約 1 KB），CPU 影響很小。
- 主通道壅塞（佇列 > 256 KB）時 comma 端本來就會整輪略過、只送最新值；姿態不會讓舊資料排隊，但會讓壅塞稍早出現。
- 手機端無法降頻（comma 送多少收多少）。要再省，得改 comma 端共用模組（見五）。
- 記錄裡有 `lag / lag_max / gap_max`（姿態本身）和 `data_lag`（全部 service），下次實車可比較加訂前後。

### 四、記錄（每筆 `exp.pose`）
| 欄位 | 說明 |
|---|---|
| `src` | 收到的 service：livePose / deviceMotion；null = 沒收到（分支不支援或沒訂到） |
| `ok`, `fresh` | 最近一筆可用、2 秒內有可用資料 |
| `p`, `r` | 裝置俯仰、滾轉（deg） |
| `pc`, `rp` | 校準俯仰（rpyCalib[1]，deg）、`p + pc`（車身俯仰 ≈ 道路坡度；同 openpilot 的換算，小角度時相加） |
| `vup` | 往上速度（m/s） |
| `h`, `d15` | 這一段積分出的相對高度、15 秒高度變化（m） |
| `n`, `n_ok`, `ep` | 收到筆數、可用筆數、第幾段 |
| `in_bad`, `sens_bad`, `posenet_bad` | inputsOK / sensorsOK / posenetOK 為 false 時才出現 |
| `lag`, `lag_max`, `gap_max`, `data_lag` | 延遲（ms，見三） |

### 五、沒有做、需要決定的（comma 端）
- 在共用模組 `system/opview/stream.py` 加：
  1. 別名 `livePose ↔ deviceMotion`（opview 一律訂 livePose，不用試兩次）
  2. 精簡欄位（只送 orientationNED、velocityDevice、angularVelocityDevice、inputsOK / sensorsOK / posenetOK）→ 約 0.4 KB／筆
  3. 姿態降到 10 Hz（慣導用 20 Hz 最好；10 Hz 積分精度仍足夠）
  這三項是 comma 分支的改動，這次沒有動。
- 2026-12-17 更新（依使用者「分支替換檔案也給我」）：共用模組 `docs/comma_reference/shared/system/opview/stream.py` 改為 `OPVIEW_STREAM_VERSION = "2026-12-17a"`，做了 1、2（另把浮點數取到小數 5 位，約 0.3 KB／筆）；3 沒做（慣導用 20 Hz）。dplcc 與 Candy0707 update 的替換檔另外打包，分支不換也能用（opview 會自己試 deviceMotion）。

### 六、排序（依使用者「訂閱livepose注意頻寬延遲以及處理排序問題」，`pose.dart` MonoGate）
- data channel 是可靠、照順序送的，正常不會亂序；但重連、comma 端重送、comma 重開機時 logMonoTime 會重複或倒退。
- 每筆姿態先看 logMonoTime：
  - 和上一筆一樣 → 重複，丟掉；比上一筆舊（5 秒內）→ 亂序，丟掉（都不算延遲、不積分、不給慣導）
  - 倒退超過 5 秒 → comma 重開機：接受，延遲基準、積分、慣導全部重來
  - 往前跳超過 1 秒 → 中斷：接受，積分換一段，慣導清掉歷史、放大位置不確定度
  - 20 Hz 的間隔估算掉了幾筆（drop）
- carState（慣導的車速）同樣處理；姿態時間點的車速取前後兩筆 carState 內插（兩個 service 到達順序不一定，最多沿用 1 秒前的）。
- 記錄：`exp.pose.ord`、`exp.ins.car_ord`：`{ok, dup, ooo, drop, gap, jump}`（0 的不寫）。

### 七、慣性導航（依使用者「訂閱後加入candy的慣性導航」「注意延遲補正」；只記錄、顯示，不參與選層）

**Candy 的實作在哪**：Candy0707/openpilot 的 `Candy-OSM`（ea0e6c1）、`master-dev-osm`、`master-dev` 分支，
`openpilot/selfdrive/locationd/gps_ins_fuser.py`（1401 行，三個分支同一份）。`update` 分支沒有這支，只有 sunnypilot 的 `gps_fuser.py`（2D、發 gpsLocationSP、沒有高度）。
Candy 的程式在 comma 上跑，發 `gpsLocationIns`（20 Hz）給 Candy0707/osm_mapd，osm_mapd 用 deltaAlt15s、roadGradePct、pitchDeg、gpsDropoutSec 判斷高架 / 平面。

**Candy 的輸入 / 輸出 / 做法**
| | 內容 |
|---|---|
| 輸入 | deviceMotion（角速度、姿態）、carState（四輪輪速 / vEgo、aEgo、standstill、檔位、方向盤角）、extrinsicsCalibration（rpyCalib）、vehicleParameters（steerRatio）、cameraOdometry（視覺垂直速度）、comma 的 GPS |
| 濾波器 | 9 狀態 ESKF，局部 ENU（WGS84↔ECEF↔ENU 精確換算）：位置 E/N/U、航向、俯仰、偏航 / 俯仰角速度零偏、輪速比例、輪速偏移 |
| 預測（20 Hz） | 角速度換到車身座標積分航向、俯仰；位置 = 輪速 × 航向 × 俯仰（中點積分）；靜止時只校零偏 |
| 輔助觀測 | 姿態俯仰（1.2°）、視覺坡度（1.5°）、低速轉向角模型 |
| GPS 更新 | 位置（馬氏距離把關）、高度、航向、直線等速時輪速比例；偏差 > 100 m 或連續拒收 5 次重設 |
| 延遲 | 每個 GPS 來源自學延遲（加減速時車速曲線對齊、轉彎時航向對齊），GPS 套在「量測時間」的歷史狀態再重播到現在 |
| 輸出 | 經緯度、高度、俯仰、坡度 %、15 秒高度變化、GPS 斷訊秒數、定位殘差、學到的延遲 |

**opview 的移植**（`ins_fuser.dart` 濾波器本體，`ins_service.dart` 接線）
- 濾波器、雜訊參數、把關門檻照 Candy。
- 手機拿不到的：四輪輪速（opview 的 carState 只有 vEgo → 等同 Candy 的「退回 vEgo」）、cameraOdometry（不多訂，省頻寬）、vehicleParameters（低速轉向角觀測不做）。
- GPS 用手機的（每筆時間戳有前進的定位）。
- 凍住偵測（12/16 實車 log：手機 GPS 高度常 20～120 秒不變）：高度和上一筆完全一樣 → 不用高度；行進中（> 2 m/s）經緯度完全一樣 → 不用位置；兩個都凍住 → 整筆不用。凍住期間高度靠俯仰 × 車速推算。

**延遲補正（時間軸統一用 comma 的 logMonoTime）**
1. 姿態、carState 直接用 logMonoTime。
2. 手機 GPS 的收到時間換成 comma 時間：手機單調時鐘 − 兩台最小時鐘差（姿態延遲量測同一個基準；基準含最小傳輸延遲，幾 ms，可忽略）。
3. GPS 量測時間 = 換算後收到時間 − 定位時間戳延遲（收到時間 − Position.timestamp，> 2 秒不用）− opview 學到的額外延遲（`osm_learn.dart` LagLearner，和 opview 的 GPS 融合 EKF 同一個值）。
4. 套在那一刻的歷史狀態，再用之後保存的推算步驟重播到最後一筆姿態（歷史 4 秒 = 80 筆）。
5. 輸出時從最後一筆姿態往後推算到「現在的 comma 時間」（姿態傳到手機的延遲，最多 1 秒，記在 `ext_ms`）。
6. Candy 的延遲自學照樣跑，但只記錄（`lat_learn`），可和 opview 的值比較；要不要改用它等資料再決定。

**記錄（每筆 `exp.ins`）**
| 欄位 | 說明 |
|---|---|
| `init`, `ok` | 已用 GPS 初始化、輸出可用（航向已知且位置標準差 < 50 m） |
| `lat`, `lon`, `alt`, `u` | 推算到現在的位置、高度（橢球高）、相對第一筆 GPS 的高度（m）。2026-12-17 起不用 GPS 高度：`alt` 不寫，`u` 是俯仰 × 車速累積的相對高度 |
| `hs`, `vs`, `hdg`, `hdg_s` | 水平 / 垂直標準差（m）、航向與標準差（deg） |
| `p`, `grade`, `d15`, `v` | 車身俯仰（deg）、坡度 %、15 秒高度變化（m，歷史不足 12 秒為 null）、車速 |
| `drop` | 距上一筆採用的 GPS 位置（秒） |
| `ext_ms` | 從最後一筆姿態往後推算了多久（延遲補正） |
| `d_ekf`, `d_alt` | 和 opview EKF 位置的距離（m）、和手機 GPS 高度的差（m，2026-12-17 起不寫） |
| `gps_alt` | 有沒有用 GPS 高度修正慣導（2026-12-17 起 false） |
| `pe` | 最近一筆 GPS 與慣導（延遲對齊後）的距離（m） |
| `scale`, `off`, `off_n`, `bgz`, `bgy` | 車速比例、偏移、學了幾次、角速度零偏 |
| `lat_used`, `lat_learn`, `lat_n` | 套用的 GPS 延遲、Candy 自學的延遲（只記錄）、自學次數 |
| `gps` | `{n, init, ok, rej, reset, bad, stale, no_clock, last}` 各種結果的筆數 |
| `frz` | `{alt, pos, alt_n, pos_n, both_n}` 凍住偵測 |
| `pred`, `no_car`, `car_ord` | 推算步數、沒有 carState 的次數、carState 排序統計 |

**顯示**：狀態列在 GPS 斷訊超過 2 秒時加「｜慣導補位 N 秒（±X m）」，GPS 高度凍住時加「｜慣導補高度（GPS 高度凍住）」（2026-12-17 起不用 GPS 高度，這句不再出現）。

**要不要參與選層**：這次沒有。可能的用法（等實車資料再決定）：
1. 用慣導的 `d15` / `grade` 取代或加權手機 GPS 高度變化（手機 GPS 高度凍住時特別有用）。
2. GPS 斷訊時用慣導位置做道路比對（opview 已有 EKF 推算，可比較 `d_ekf` 看哪個準）。
3. 用 `drop`、`hs` 當可信度門檻。

---

## 2026-12-17 GPS 高度不再用來選層（依使用者「Gps高度就不要拿來用了」）

基準：herizon1054/opview `newmain` @ b10cef0

### 一、改了什麼
| 地方 | 之前 | 現在 |
|---|---|---|
| 上下重疊選層（`osm_ground.dart` StackHeightResolver） | ② GPS 高度比地面高 > 5 m 投高架、< 2.5 m 投平面 | **不投票**（`useGpsAlt` 預設 false）。照樣算出來寫進記錄：`exp.height.gps_vote`、`above`，`why = gps_off` |
| GPS 高度偏差學習（這趟 / 跨行程格子） | 用來修正 GPS 那一票 | 照樣學、照樣記錄，只是沒有票會用到（以後要比對資料還有樣本） |
| 慣導（`ins_service.dart`） | 手機 GPS 高度修正慣導高度（凍住時不用） | **不用**（`useGpsAlt` 預設 false）。高度只靠 comma 俯仰 × 車速；`exp.ins` 不寫 `alt` / `d_alt`，多 `gps_alt: false` |
| 狀態列 | GPS 高度凍住時「慣導補高度」 | 不再顯示（沒有用 GPS 高度，就沒有補的問題） |

GPS 的**經緯度、車速、航向**照用（道路比對、EKF、慣導位置），只有高度不用。

### 二、現在選層靠什麼
上下重疊（高架 / 平面 / 地下）分不出來時，依序：
1. **道路連續性**：上一次比對可信，且候選和上一條是同一條或相連（共用任何一點；高架和底下的路只在匝道相連）→ 直接選它。進出匝道後照連續性一路接下去，這是最主要的依據。
2. **高度投票**：① 氣壓絕對高度（用 DTM 在平面路段自動校正）、③ 氣壓 15 秒變化（這兩個要手機有氣壓計）、④ comma 俯仰 15 秒變化（見下一節）。
3. **選定的層保持 30 秒**（投票選出來的才有）。
4. **都沒有** → 標記 ambiguous，「每一層都找」：任一層前方有號誌＋車速 < 80 km/h，或相機看到號誌才算；測速照相照「上下重疊」規則（≥ 70 km/h 要相機）。
- 定位跳動（GPS 和 EKF 差 > 25 m）時不投票（osm_mapd 移植）。
- DTM 地面高本身不會投票，它是拿來和「某個高度來源」比的基準；沒有氣壓計時 DTM 只剩記錄用途。
- TDX 是平面比對，分不出上下，不參與。

### 四、改動檔案
- `lib/services/osm/osm_ground.dart`（`StackHeightResolver({useGpsAlt = false})`、記錄 `gps_vote`、why `gps_off`）
- `lib/services/osm/ins_service.dart`（`useGpsAlt = false`）、`lib/services/osm/ins_fuser.dart`（說明）
- `lib/services/osm/osm_exp_service.dart`（檔頭說明）
- 測試：`test/osm_ground_test.dart`（原本測 GPS 投票的改成 `useGpsAlt: true`，加 2 個預設不投票的）、`test/ins_test.dart`（加 1 個）

### 五、驗證
- `flutter analyze --no-fatal-infos`：無問題
- `flutter test --exclude-tags golden`：736 全過

---

## 2026-12-17 comma 俯仰 15 秒變化補選層的高度票（依使用者「照做並推送跑 ci」）

接在「GPS 高度不再用來選層」之後。手機沒有氣壓計時原本完全沒有高度票，現在由慣導的 15 秒高度變化（comma 俯仰 × 車速）補上。

### 一、怎麼投（`osm_ground.dart` ④）
- 只在上下重疊分不出哪一層、而且前面（氣壓絕對高度、氣壓 15 秒變化）都投不出來時才用。
- 15 秒內爬升 > 3.5 m → 投高架；下降 > 3.5 m → 投平面。要同時有平面與高架候選（和氣壓 15 秒變化同一套候選規則）。
- 一樣要連續 3 票同一種才選、選定後保持 30 秒、定位跳動（GPS 和 EKF 差 > 25 m）不投。
- 只抓得到「剛上 / 下匝道」那十幾秒；之後靠保持和道路連續性。
- 設定：`StackHeightResolver(usePoseD15: true)`（預設開）。

### 二、什麼時候不投（`ins_fuser.dart` voteD15、`ins_service.dart` heightD15）
| p_why | 意思 |
|---|---|
| `ok` | 可以投（超過 3.5 m 才真的投） |
| `no_pose` | 還沒有 comma 時間（沒訂到 livePose / deviceMotion） |
| `no_init` | 慣導還沒用 GPS 初始化 |
| `stale` | 最後一筆姿態推算超過 0.5 秒（姿態斷了、中斷剛結束） |
| `short` | 歷史不到 12 秒（剛開始、姿態中斷、carState 斷、慣導重置後重新累積） |
| `pose_bad` | 15 秒窗內有姿態不可用（valid = false）的推算；值照記，不投 |
| `off` | 設定關掉 |

### 三、記錄（`exp.height`）
- `p_d15`：comma 俯仰 15 秒變化（m）、`p_why`：上表原因（呼叫選層時每筆都寫）
- 投出來時 `src = pose`、`vote = up / down`

### 四、要看的資料
- 實車上下匝道處的 `p_d15` 分布：門檻 3.5 m 是否夠早、平面路段起伏（地下道、陸橋）會不會誤投。
- 誤投時先看是哪種地形，再決定調門檻或加條件。

### 五、改動檔案
- `lib/services/osm/osm_ground.dart`（④、`_rampCands`、`HeightInfo.pD15 / pWhy`）
- `lib/services/osm/ins_fuser.dart`（`voteD15`、`lastInvalidT`）、`lib/services/osm/ins_service.dart`（`heightD15`）
- `lib/services/osm/osm_exp_service.dart`（傳給選層）
- 測試：`test/osm_ground_test.dart` 加 2 個、`test/ins_test.dart` 加 3 個

### 六、驗證
- `flutter analyze --no-fatal-infos`：無問題
- `flutter test --exclude-tags golden`：741 全過

## 2026-12-25 修正：高速中啟動時 EKF 一直重設、用不到

- 現象（台61、96 km/h 啟動）：GPS 更新 114 筆，76 筆被馬氏距離擋掉、重設 38 次；道路比對全程退回 GPS（pos_why = init）。
- 原因（`vehicle_ekf.dart`）：初始化與重設把 GPS 位置直接當成「現在」，之後的更新卻回推學到的 0.79 秒延遲比對，差約 21 m → 永遠超過門檻；重設又重複同樣的錯。
- 修正：`_initAt` 依延遲推到現在；重設時用定位之後的推算步驟（含角速度）重推，初次初始化用目前車速直線推。航向無效（低速）時不推。門檻、延遲學習都沒改。
- 驗證：`vehicle_ekf_test.dart` 加 2 個；用該趟 osm_log 重播，修正前擋 76 / 重設 37，修正後擋 0 / 重設 0。未跑 flutter analyze / 完整 flutter test，未上車。

## 2026-12-25 修正：倒車時 EKF 往前推

- 現象（17:29:45 起停車場倒車）：車往西北西退，EKF 往東南推，差到約 20 m 才重設。comma 的 vEgo 倒車時也是正值，EKF 沒看檔位（慣導 `ins_fuser` 本來就有）。
- 修正：`osm_exp_service.dart` 在 `gearShifter == 'reverse'` 時給 EKF 負車速；方向盤推算的角速度跟著變號，模型角速度不變號。`vehicle_ekf.dart` 支援負車速，倒車時不採用 GPS 航向（方向相反）。
- 航向：停車場來回挪車後航向另外偏 40～50°。倒車時航向標準差至少 `reverseHdStdDeg` = 30°，前進後由 GPS 位置拉回，收斂前來源切換先退回 GPS（hd_std）。重播比較 20 / 30 / 45 / 60°：60° 會發散並重設，取 30°。
- 記錄：`exp` 倒車時多 `rev: true`。
- 沒改：里程 `_odo` 倒車時仍累加（慣例不變，下一筆 GPS 會重算目標距離）。
- 驗證：`vehicle_ekf_test.dart` 加 3 個；重播的倒車時段是從 GPS 軌跡推定（紀錄沒有檔位）。未跑 flutter analyze / 完整 flutter test，未上車。

## 2026-12-25 修正：對向的區間測速讓本側誤切 E2E（台 61 線彰化段）

- 現象：台 61 線南下、定速 96 km/h，comma 收到 5 次 `blended / spdcam`（最長 45 秒），E2E 減速最低 −0.65 m/s²，在 87～90 km/h 之間反覆切換。
- 原因（`osm_cameras.dart`）：觸發的是「台61線177至168.1公里」區間測速（北上、限 90、方位標 0°）。該處北上車道實際 47.7°，差 48°，超過 45° → 判定方向不可信、當雙向，南下也觸發，而且整段 8.9 km 都算區間內。
- 修正：方向不可信的測速點，行進方向和它差 > `looseTolDeg`（110°）就不算。兩個方向都在 110° 內（和道路接近垂直，例如汐五高架南向 29.5K 差 105°）照舊當雙向。
- 例外照舊當雙向：地址寫「北孔 / 南孔」（過港隧道，資料端把孔名當成行進方向）；30 m 內照單行道沒有任何方向在 110° 內。
- 沒改：方向可信的 45°、提前 / 離開距離、區間降速交回（觸發速度 − 3 km/h）。
- 驗證：`test/osm_cameras_test.dart` 加 1 個，用 Dart SDK ＋ Flutter 替身跑，26 個全過（同一個新測試在修正前會失敗；設定儲存、語音字串這兩項需要完整 Flutter，沒跑）。
  用該趟 comma GPS 軌跡 ＋ 已發佈的道路 / 測速資料重播：南下找到這支 155 → 0 筆，反方向（北上）180 → 180 筆。
  全台 2237 支找得到的測速點，修正後一支都沒少；76 支的對向不再觸發。未跑 flutter analyze / 完整 flutter test，未上車。
