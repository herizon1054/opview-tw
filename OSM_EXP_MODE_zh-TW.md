# 動態E2E模式-OSM判定（opview，2026-12-08）

手機（opview）用 GPS＋OSM 道路資料判斷「在哪一條路、前方多遠有路口或號誌」，依車速在路口前要求 comma 用 E2E，
通過路口 10 m 後交回 comma 自己的判斷（sunnypilot `long_blend.py`、dragonpilot AEM）；comma 只照指令切換。目前 **只收集資料**（`OsmExpService.collectOnly`，設定頁沒有開關）：照常判斷與記錄（含沒標號誌的路口），但不送指令。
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

`Android/data/org.dragonpilot.opview/files/osm_logs/<時間>/exp.jsonl`，保留 30 次；功能開著就一律記錄（設定頁不提供開關與匯出，用檔案管理員或 USB 取出）。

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

顯示設定 → 帳號與工具 →「OSM 判定記錄」→「分享 OSM 記錄」：列出 `osm_logs/` 所有記錄（新的在前、顯示時間與大小、記錄中標示），勾選後打包成一個 zip（內含 `<開始時間>/exp.jsonl`）。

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

