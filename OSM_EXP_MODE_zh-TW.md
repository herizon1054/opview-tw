# OSM 號誌 → 動態實驗模式（opview，2026-12-08）

手機（opview）用 GPS＋OSM 道路資料判斷「在哪一條路、前方多遠有號誌」，依車速決定要不要讓 comma 進實驗模式（E2E），
把指令送給 comma；comma 只照指令切換。目前預設 **只收集資料**：照常判斷與記錄，但不送指令。

本版從原始 opview-main 重新套用，**沒有**手機 YOLO 紅綠燈燈色判讀（已移除）。相機只用原本「3D 道路畫面」的
EfficientDet 號誌框（COCO traffic light），而且不需要開 3D 道路畫面。

---

## 1. 架構

```
GitHub opview-osm（Actions 每月）
  └ Release：tw_signals.bin、tw_roads.bin.gz、tw_signals.json（更新資訊）
        │ 手機自動下載（osm_update.dart）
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

## 5. 判斷（ExpDecider）

| 項目 | 一般 | 上下重疊分不出哪一層 |
|---|---|---|
| 進入 | 距離 ≤ clamp(v × 8 s, 60, 160) m | 任一層前方號誌在進入距離內，或相機看到前方號誌 |
| 解除 | 距離 > 進入距離 + 30 m 或通過 15 m | 同左；相機判定失效（看到後開 50 m） |
| 車速閘門 | ≤ 60 km/h 開、≥ 70 km/h 關（中間維持） | < 80 km/h |
| 方向盤 | \|角度\| > 20° 取消，回到 ≤ 20° 1 秒後恢復 | 同左 |
| 防彈跳 | 連續 0.5 s | 同左 |

通過路口：換目標時若新目標是同一個路口中心就延續；否則舊目標保留到通過 15 m（里程推算）。

指令：
- `blended`：判斷要實驗模式（含通過路口中保留的目標）
- `acc`：確定在哪一條路、前方沒有要處理的號誌
- `null`：不確定（沒有定位 / 航向、比對不到道路、定位超過 3 秒）→ comma 照自己的設定

## 6. 相機（背景號誌偵測，object_detection.dart `signalOnly`）

- 前方 200 m 內有路口號誌 / 行人穿越號誌（不含無號誌路口），或上下重疊時啟動；離開後保留 30 秒。
- 3D 道路畫面沒開：背景只偵測號誌框，不做車輛追蹤、不畫 3D。
  - 固定「高」寬畫幅：左右兩塊涵蓋整個畫面，每張推論 2 次。
  - 模型先用 EfficientDet-Lite1（384×384 int8），最近 5 張中位數 > 900 ms、載入失敗或連續逾時 → Lite0（320×320）；
    Lite0 也不行 → 停止背景偵測（不改任何設定、不通知；重新開啟功能才再試）。
- 3D 道路畫面開著：共用它的辨識（使用者的模型與辨識性能）。
- 號誌框判定（IntersectionCue）：分數 ≥ 0.4、框中心在畫面上 65%、離消失點水平 ≤ 0.3、高 ≥ 1.2%；1.5 秒內連續兩張；看到後開 50 m 內有效。

模型格式：TFLite（LiteRT 1.4.0），輸入 uint8 [1,N,N,3]（scale 0.0078125、zero point 127），
輸出原始框 [1,A,4] 與分數 [1,A,90]（已 sigmoid），anchors 另存，Kotlin 端解碼＋同類別 NMS。

## 7. 記錄（osm_exp_log.dart）

`Android/data/org.dragonpilot.opview/files/osm_logs/<時間>/exp.jsonl`，保留 30 次；設定「記錄檔 → 匯出」打包到「下載/opview」。

| type | 內容 |
|---|---|
| session | 道路 / 號誌筆數、OSM 日期、設定 |
| exp | 每 0.5 s：gps、heading、v（vEgo 或 GPS）、steer、odo、match（way、name、cls、dir、d、score、margin、n、level、stacked、ambiguous）、tdx、target（id、d、center、kind、road、src、hold）、known / unknown、stacked、cam_want、cam_seen、cam_bg、cam_model、cam_ms、enter_m、cmd、why、active、speed_ok、steer_cancel、http（只收集資料時 `collect`） |
| exp_cmd | 指令改變（mode、prev、d、v、why） |
| cam | 每張辨識：boxes [分數, x0, y0, x1, y1, 前方]、ahead、active、ms、model、bg、d、target、kind、src、center、v、odo、stacked、road、lat、lon |

## 8. comma 端（參考 docs/comma_reference/shared/system/opview/common.py）

- `handle_exp_command(payload)`：驗證 `mode ∈ {null, "blended", "acc"}`、`ttl_ms`（預設 1500，限 200–5000），
  記下 `time.monotonic()`，原子寫入 `/dev/shm/opview_exp_cmd.json`。
- `ExpCommandReader.mode()`：最多每 0.1 s 讀檔，有效時間內回傳指令，否則 None。
- serverd：`app.router.add_post("/api/opview/exp_command", set_exp_command_api)`。
- longitudinal_planner（AEM 之後）：
  ```python
  opview_mode = self.opview_exp.mode()
  if opview_mode is not None:
    mode = opview_mode
  ```
- **刻意分歧**：指令有效時蓋過實驗模式開關與 AEM 的判斷；null / 過期才回到原本的結果。

## 9. GitHub opview-osm

workflow `build.yml`：每月 2 日 19:17 UTC 下載 Geofabrik taiwan-latest → `build_tw_signals.py`（內含 `build_tw_roads.py`）→ 發佈 Release。
防呆：號誌 < 1000、道路 < 10 萬條、號誌點 < 1000、路口中心 < 1 萬 → 不發佈；只保留最近 12 個 Release。

## 10. 測試

- Python：`cd tools/osm_signals && python gen_test_osm.py && python build_tw_signals.py --pbf t.osm --out out && python test_roads.py out/tw_roads.bin.gz`（30 項）
- Dart：`flutter test test/osm_roads_test.dart`（嵌入同一份合成地圖，預期值與 Python 相同）

## 11. 已知限制

- 上下重疊在剛啟動 / GPS 中斷時只能靠「任一層號誌＋車速 < 80」或相機；高架塞車時底下有號誌會進實驗模式。
- OSM 號誌標記不完整的路口會漏；「也包含沒有號誌標記的路口」可補，但會更常進實驗模式。
- 手機 GPS 在高樓間可能飄 20–30 m，平行側車道可能比錯；請用收集的記錄評估。
