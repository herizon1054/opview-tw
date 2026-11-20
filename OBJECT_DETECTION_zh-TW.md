# 「車型 3D 辨識」：三線道 3D 模型＋車型辨識（opview v2.0.9）

> 狀態：程式完成、單元測試已寫；**尚未在實機編譯與測試**（開發環境無法下載 Flutter / Gradle 相依套件）。
> 第一次建置請跑 `flutter analyze`、`flutter test`、`flutter build apk`，並看 App 記錄裡的「車種辨識」行。

## 1. 功能

| 項目 | 說明 |
|---|---|
| 設定 | 顯示設定 →「畫面」→「車型 3D 辨識」（預設關閉）＋「辨識硬體」（自動 / GPU / CPU）＋「辨識性能」（v2.0.10 起從「性能模式」分組搬到「畫面」） |
| 3D 模型 | 開啟後**所有道路畫面**改為追車視角三線道模型：一般畫面（直向 / 橫向，取代相機影像與行駛預測線）、橫向 HUD 吉米 / BMW 經典 / 賓士經典的中央 |
| 車型辨識 | 手機上跑 EfficientDet-Lite0，辨識 person / bicycle / car / motorcycle / bus / truck，3D 模型畫對應車型 |
| 平台 | 車型辨識只有 Android（其他平台會自動關閉車型 3D 辨識、切回道路畫面） |
| 畫中畫 | 維持相機畫面 |

## 2. 來源：carrot 的作法（sunnypilot-carrot-wip）

carrot 不是用雷達分辨車種（Toyota TSS2 雷達、radarState、liveTracks 都沒有類別欄位），而是**在 viewer 裝置（瀏覽器）上跑相機物件辨識**：

1. 從 webrtc 影像擷取一張（寬 ≤ 640）
2. MediaPipe ObjectDetector + EfficientDet-Lite0，分數 ≥ 0.5
3. 框底中心用校正 + 相機內參投影到地面（groundPoint），範圍 1–75 m、橫向 ±20 m
4. 追蹤（匈牙利配對、類別需相同、TTL 1.2 s）
5. 與 liveTracks 雷達點融合：|dx| ≤ min(2, 0.6+0.03x)、|dy| ≤ 0.65、Δt ≤ 350 ms、|Δvx| ≤ 4、一對一 → 用相機類別畫在雷達位置；沒配到的雷達點不分類
6. 尺寸：bus 8×2.2×2.7、truck 6×2.2×2.3、car 4.3×1.8×1.3
7. 辨識性能四種（carrot 只有一種：整張、3 × 推論時間、上限 1200 ms、存活 1.2 秒）：

   | 辨識性能 | 切塊（推論次數） | 間隔 | 間隔上限 = 太慢門檻 | 存活時間 | 太慢時 |
   |---|---|---|---|---|---|
   | 最高 ultra | 左右兩塊（2） | 1.5 × 每張時間 | 450 ms | max(0.9 秒, 2.5 × 間隔) | 降到高 |
   | 高 high | 左右兩塊（2） | 2 × | 900 ms | max(1.2 秒, 2.5 × 間隔) | 降到中 |
   | 中 mid（預設） | 正中央一塊（1） | 2 × | 900 ms | max(1.2 秒, 2.5 × 間隔) | 降到低 |
   | 低 low | 正中央一塊（1） | 2 × | 1500 ms | max(1.5 秒, 2.5 × 間隔) | 關閉 |

   間隔下限 250 ms；存活時間至少是間隔的 2.5 倍，漏抓一張不會消失
8. 追蹤存活時間見上表（carrot 固定 1.2 秒；間隔 0.6–0.9 秒時漏抓一張就會被移除，車輛很少顯示）；配對橫向門檻 max(1.5 m, 0.05 × 距離)（carrot 固定 1.5 m）
9. 切塊在相機感光元件座標是正方形：串流 1280×720（16:9）時切塊寬 = 影像寬 ÷ 感光元件寬高比（1928 / 1208），縮成 320×320 比例才正確
10. 第一張（載入模型＋比速）逾時 30 秒，之後每張 8 秒

## 3. opview 實作

> 3.5 的畫面參數分橫向 / 直向兩組（高 > 寬 × 1.2 用直向）。

```
RTCVideoRenderer.srcObject 的 video track
  └ captureFrame()（flutter_webrtc Android FrameCapturer：I420 → JPEG，不需要畫面上有 RTCVideoView）
     └ MethodChannel org.dragonpilot.opview/detector "detect" {jpeg, minScore}
        └ ObjectDetector.kt（背景執行緒、LiteRT Interpreter 2 執行緒）
           解碼（inSampleSize 降到 ~640 寬）→ 切正方形（高×高；性能中：正中央一塊對準消失點，性能高：左右各一、中間重疊）各縮成 320×320 RGB uint8 → 各推論一次 → anchor 解碼 → 合併（車輛類跨類別、截斷框交給另一塊）→ 去掉機車 / 單車上的騎士
     └ projectDetections()：框底中心 → groundPoint → d = x − 1.52（radarState.dRel 基準）
     └ ObjectTracker：貪婪最近鄰、同一組類別、連續 2 次確認、TTL 1.2 s、位置 EMA 0.5、車種用累積分數（衰減 0.85、多 20% 才換）
  └ buildLaneScene()：clusterTargets（leadOne 一律、leadTwo / leadsV3 信心度 ≥ 0.4）＋相機目標融合
  └ LaneModelPainter：三線道＋車種模型
```

### 3.1 模型

| 項目 | 值 |
|---|---|
| 檔案 | `android/app/src/main/assets/detector/efficientdet_lite0.tflite`（MediaPipe 版 int8，4.6 MB，Apache-2.0，sha256 `0720bf247bd76e6594ea28fa9c6f7c5242be774818997dbbeffc4da460c723bb`） |
| 輸入 | uint8 [1,320,320,3]，直接放 RGB 0–255（量化 scale 0.0078125 / zp 127，等同 (x−127.5)/127.5） |
| 輸出 | `StatefulPartitionedCall:0` 原始框 [1,19206,4]（ty,tx,th,tw）；`StatefulPartitionedCall:1` 分數 [1,19206,90]（已是機率） |
| 後處理 | 模型**沒有**內建 NMS；anchors 從 metadata 取出存成 `anchors.f32`（19206×4，yc,xc,h,w，little-endian float） |
| 解碼 | yc = ty·ah + ay、xc = tx·aw + ax、h = exp(th)·ah、w = exp(tw)·aw；換回整張畫面座標後合併：同一組類別（小車 / 貨車 / 大客車；機車 / 單車；行人）IoU > 0.5 或交集 / 小框 > 0.7 只留分數高的；行人框 50% 以上疊在機車 / 單車框上視為騎士、不顯示；最多 24 個 |
| 類別索引 | 0 person、1 bicycle、2 car、3 motorcycle、5 bus、7 truck（labels.txt，90 類含空位） |
| 執行環境 | `com.google.ai.edge.litert:litert` / `litert-gpu` / `litert-gpu-api` 1.4.0（= TensorFlow Lite 改名，套件 `org.tensorflow.lite` 不變；1.4.x minSdk 21。不用 2.x：2.x 的 Interpreter API 只剩 CPU、GPU 要改 CompiledModel API，且需要 minSdk 23） |

### 3.1.1 推論硬體（顯示設定「車種辨識硬體」）

| 選項 | 行為 |
|---|---|
| 自動（預設） | 載入時 `CompatibilityList` 判斷 GPU 可用 → GPU、CPU 各跑 1 次暖機 + 3 次計時（全 0 輸入），用快的；慢的那個關掉 |
| GPU | `GpuDelegate`（`bestOptionsForThisDevice` + 允許量化模型 + FP16）；不支援或建立失敗 → CPU |
| CPU | 2 執行緒 |

- int8 模型在 GPU 上由 delegate 反量化成 float 運算；delegate 不支援的運算（輸入量化等）自動留在 CPU
- GPU delegate 必須在建立它的執行緒使用：載入、推論、釋放都在同一個背景執行緒
- 設定改變 → 下一張辨識時重新載入（約 1–2 秒）；結果回傳 `backend`（GPU / CPU）、`gpuNote`（沒用上 GPU 的原因）、`bench`（比速結果）
- 入門車機（UIS7862：Mali-G52 MC2）的 GPU 不保證比 2 顆 A75 快，所以預設用自動比速

（夜間路口 rlog 截圖）

| 方式 | 小車分數 | 框（x,y,w,h px） |
|---|---|---|
| MediaPipe 官方 | 0.387 / 0.344 | (338,83,128,54) / (50,103,89,33) |
| opview（拉伸 320×320、雙線性、只取 6 類） | 0.477 | (337,81,139,58) |
| 加黑邊（letterbox） | 0.57–0.64 | 位置相同，但多一個長椅誤判 |

框位置與 MediaPipe 一致，分數因縮放方式略有差異；採用拉伸（無誤判）。夜間車輛分數只有 0.34–0.48 → v2.0.9 門檻用 0.35；v2.0.10 實車夜間仍常常 0 個框 → 依使用者需求改成依日夜動態：白天（太陽仰角 ≥ 6°）0.5、晚上（≤ −6°）0.2，清晨黃昏依仰角線性過渡（誤判靠連續 2 次確認與高度修正過濾；原生端只取分數最高的 100 個候選框再合併）。

### 3.3 地面投影

```
ray_view  = ((u·W − W/2)/f, (v·H − H/2)/f, 1)      // u,v = 框底中心（0–1）
ray_calib = view_from_calibᵀ · ray_view            // 旋轉矩陣的反矩陣 = 轉置
point     = ray_calib · (height / ray_calib.z)     // z 向下；height = liveCalibration.height（預設 1.22）
```

- 道路相機：fcam 內參、`view_from_calib = VIEW_FRAME_FROM_DEVICE @ rot(rpyCalib)`
- 廣角（實驗模式低速）：ecam 內參、`view_from_wide_calib`；ecam 是魚眼，和 openpilot UI 一樣用針孔近似（邊緣誤差較大）
- 擷取影像若被 webrtcd 縮小，正規化座標仍適用（假設長寬比不變）

### 3.4 融合（buildLaneScene）

**雷達點雲（comma 端 webrtcd 更新後）**
- webrtcd 把 `radarTracks`（openpilot 新版）或 `liveTracks`（dragonpilot 舊 cereal）精簡後，附在 `radarState` 訊息的 `opviewTracks` 欄位：
  `[[trackId, dRel, yRel, vRel], ...]`，只有 measured、0 < dRel ≤ 45 m 的點，小數 1 位，10 Hz（radarState 隔一筆附一次）
- 不新增訊息、不新增 service（opview 不用請求新的 service，舊版 webrtcd 不會因為 KeyError 連不上）
- 實測 TSS2 市區 rlog：45 m 內平均 4 點、最多 9 點，每次平均 117 B、最大 243 B → **平均 9.4 kbps、最大 19.4 kbps，約影像串流 5 Mbps 的 0.2–0.4%**
- 手機端：資料 0.6 秒內才使用；yRel 取負號成右正

**配對順序**
1. 相機車輛目標（d ≤ 45 m）對雷達點：|Δd| ≤ max(2, 0.12·d)、|Δy| ≤ 1.0，分數高的先配、一對一 → 位置改用雷達點（40 m 內準確）
2. 雷達 / 模型目標（clusterTargets）逐一找相機車輛目標：|Δd| ≤ max(2.5, 0.25·d)、|Δy| ≤ 1.2，取成本最低、一對一
- 配到：用雷達 / 模型的位置，相機的車種（標籤顯示車種）；leadOne / leadTwo 的 aLeadK < −1.5 → 尾燈亮
- 沒配到的雷達目標（leadOne / leadTwo 是雷達量到的）：不畫——相機沒辨識出來（或分數未達門檻）就當作沒有（v2.0.9 依使用者需求）
- 沒配到的模型目標（leadsV3、沒有雷達的視覺前車）：「未分類」（灰藍小車）
- 前車 L1 鎖定（v2.0.10）：狙擊鏡標示套在車尾中央（圓框、十字線中央留空、每 30° 刻度、外圈四段弧線 4 秒轉一圈），加上車尾地面鎖定條；20 公尺內紅色、其他主色；距離標籤移到狙擊鏡上方。carrot 只有地面鎖定條
3. 沒配到的相機目標：行人一律畫；車輛若和已畫目標同位置就不重畫（配到雷達點的用雷達位置）
4. 只有雷達看到的點（沒有相機目標配到）：不畫

### 3.5 三線道模型畫面

| 參數 | 值 |
|---|---|
| 攝影機（橫向 / 一般比例） | 本車車頭後 24 m、高 7 m、俯角 0.27 rad；地平線 17% 高、本車車尾 90% 高 |
| 攝影機（直向：高 > 寬 × 1.2） | 本車車頭後 18 m、高 8 m、俯角 0.36 rad；地平線 18% 高、本車車尾約 85–88% 高（橫向參數在直向時本車只到約 60%） |
| 焦距上限 | 2.4 × 寬（很窄的畫面避免車道太寬） |
| 距離壓縮 | d − 0.4 × softplus((d − 20) / 4) × 4：約 15 m 內不變、平滑過渡到 0.6 倍（v2.0.10；原本 18 m 處直接折成 0.6 倍，車道線有折角）；只畫到 50 m（前車 L1 80 m；原本 90 m） |
| 車道線形狀 | 模型車道線 / 路緣在相機座標 60 m 內的點做二次曲線最小平方擬合，係數時間平滑 0.25（相差 2.5 m 以上視為換線、不平滑）（v2.0.10；原本直接連模型的點） |
| 車道 | 4 條車道線照 modelV2 laneLines[0]–[3] 實際位置（機率 ≥ 0.3；和目標同一個座標，右正）；看不到的線用相鄰線 ± 車道寬補，量到的相鄰間距 < 2.5 或 > 5 m 也改用車道寬；4 條都看不到才用 modelV2 position ± 半個車道寬。旁邊沒有車道：模型路緣 roadEdges（標準差 < 1）在 10 m 處離本車道線不到 2.6 m（離開門檻 3.0 m，防閃爍）→ 那一側不畫相鄰車道，外側畫紅色路緣（至少離本車道線 0.3 m），本車道那條線改實線，盲點染紅與方向燈箭頭也不畫在那一側。車道寬 = laneLines[1]、[2] 在 10 m 的間距（兩條機率 ≥ 0.4，限制 2.8–4.2 m，否則 3.6 m，平滑 0.15）。2026-11-20 修正：原本以規劃路徑為中心硬畫，變換車道、彎道或偏離車道中央時旁邊車輛會落在錯的車道 |
| 車道線 | 外側實線、內側虛線 4 m / 空 6 m，依 vEgo 捲動；55 m 以外淡出、90 m 截止 |
| 車種模型 | 小車 4.4×1.8（車身＋車艙）、貨車 6×2.2×2.45（貨斗＋車頭）、大客車 8×2.2×2.75（車窗帶）、機車、單車、行人；畫家演算法由遠到近，只畫看得到的面（車尾、頂、靠近攝影機的側面） |
| 顏色 | 小車白、貨車橘、大客車黃、機車藍、單車綠、行人粉紅、未分類灰藍；本車＝主色（未啟用灰白） |
| 標籤 | 距離（相機辨識到才加車種）；L1 優先、有底框；其他重疊時上移一格，仍重疊就不畫 |

### 3.6 性能不足自動關閉

任一條件成立 → 停止辨識、設定「車型 3D 辨識」自動關閉、恢復相機道路畫面，跳出提示「<原因>，已關閉車型 3D 辨識並切回道路畫面」，設定頁狀態顯示「已自動關閉：<原因>」：

| 條件 | 判定 | 提示 |
|---|---|---|
| 模型無法載入 | 原生端回傳 `load` 錯誤（記憶體不足、指令集不支援等） | 裝置性能不足或不支援，模型無法載入 |
| 辨識逾時 | 連續 2 次超過 8 秒 | 裝置性能不足（辨識逾時） |
| 辨識太慢 | 第 2 張起最近 5 張中位數 > 該辨識性能的門檻（最高 450、高 / 中 900、低 1500 ms）。先自動降一級（最高 → 高 → 中 → 低）並提示「辨識每張約 N 毫秒，車型 3D 辨識已改用辨識性能「X」」，重新取樣；「低」仍超過才關閉 | 裝置性能不足（辨識每張約 N 毫秒） |
| 3D 畫面太重 | `SchedulerBinding.addTimingsCallback`：每 90 格平均 build + raster > 50 ms（< 20 fps），連續 3 次（約 15 秒） | 裝置性能不足（3D 畫面每格約 N ms） |
| 非 Android | 無法執行模型 | 此裝置不支援車型 3D 辨識（只支援 Android） |

- 第 1 張不算速度（含載入模型與 GPU / CPU 比速）
- 使用者重新開啟就重新判定；同一次判定只提示一次

## 4. 與 carrot 的差異（刻意）

| 項目 | carrot | opview | 原因 |
|---|---|---|---|
| 推論位置 | 瀏覽器 MediaPipe Web | Android LiteRT（同一個模型檔） | Flutter App 沒有 MediaPipe Web |
| 前處理 | MediaPipe 內部（整張拉伸） | 正方形切塊（比例不變）縮成 320×320 雙線性。「辨識性能」中：正中央一塊，中心對準消失點（依校正），推論 1 次，被左右邊緣截斷的框不用；高：左右兩塊，推論 2 次 | 拉伸會把車橫向壓扁 1.6 倍，小車常被認成貨車 / 大客車（2026-11-20 修正；3.2 的比對是修正前的拉伸版本） |
| 車種 | 單次結果 | 追蹤累積分數決定（多 20% 才換）＋估計實際高度修正（貨車 / 大客車 < 2.0 m → 小車、大客車 < 2.4 m → 貨車、小車 > 2.8 m → 貨車） | COCO 的 truck / bus 常包含休旅車、皮卡、廂型車 |
| 追蹤配對 | 類別完全相同 | 同一組類別即可 | 類別偶爾認錯時不會拆成兩個目標 |
| 分數門檻 | 固定 0.5 | 依太陽仰角：≥ 6° 0.5、≤ −6° 0.2、中間線性過渡（v2.0.9 固定 0.35） | 夜間車輛分數 0.34–0.48，實車夜間常常 0 個框；白天用 0.5 減少誤判。太陽仰角用 NOAA 簡化公式（台北 11/20 算出日出 06:14、日落 17:05），位置用手機最後已知定位（已有權限才讀），沒有時用台灣中部 23.7°N 121.0°E |
| 融合對象 | liveTracks 全部雷達點 | 45 m 內 measured 雷達點（opviewTracks）＋leadOne / leadTwo＋leadsV3 | 只要求 40 m 內準確；控制傳輸量 |
| 相機↔雷達點門檻 | min(2, 0.6+0.03x)、0.65 m、Δt ≤ 350 ms、Δv ≤ 4 | max(2, 0.12x)、1.0 m，不比速度 | 單相機平地投影 30 m 誤差可達 2–4 m；相機追蹤速度太抖 |
| 前車↔相機門檻 | （同上） | max(2.5, 0.25x)、1.2 m | 前車距離是雷達，誤差在相機那邊 |
| 只有雷達的目標 | 全部畫成未分類 | 不畫（雷達前車 L1 / L2 也一樣，相機要辨識出車型才畫） | 使用者需求：沒辨識出來就當作沒有 |
| 追蹤配對 | 匈牙利 | 貪婪最近鄰 | 目標 ≤ 24，結果幾乎相同 |
| 畫面 | 3D 場景 | Canvas 低多邊形＋距離壓縮 | 不引入 3D 引擎 |

## 5. 檔案

| 檔案 | 內容 |
|---|---|
| `android/app/src/main/kotlin/org/dragonpilot/opview/ObjectDetector.kt` | 新增：LiteRT 推論、解碼、NMS、MethodChannel |
| `android/app/src/main/kotlin/org/dragonpilot/opview/MainActivity.kt` | 註冊 / 釋放 ObjectDetector |
| `android/app/build.gradle` | litert 1.4.2、`noCompress "tflite","f32"`、proguard |
| `android/app/proguard-rules.pro` | 新增：保留 `org.tensorflow.lite.**` |
| `android/app/src/main/assets/detector/` | 新增：模型、anchors.f32、labels.txt、LICENSE |
| `lib/services/object_detection.dart` | 新增：擷取、投影、追蹤、服務 |
| `lib/selfdrive/ui/onroad/lane_model_view.dart` | 新增：融合、三線道模型 |
| `lib/selfdrive/ui/onroad/cluster_hud.dart` | ClusterHudView 新增 laneModel / cameraObjects（三種樣式都套用） |
| `lib/selfdrive/ui/onroad/augmented_road_view.dart` | 一般畫面改 3D、啟停辨識（車型 3D 辨識開啟且有畫面時） |
| `lib/services/viewer_settings.dart` | `viewer_object_detection`（車型 3D 辨識，預設關）、`viewer_detector_accel` |
| `lib/selfdrive/ui/settings/viewer_settings_dialog.dart` | 「畫面」分組：車型 3D 辨識、辨識硬體、辨識性能與說明（v2.0.9 原為「性能模式」分組） |
| `test/lane_model_test.dart` | 新增：投影反算、追蹤、融合、攝影機、畫面 |
| `openpilot-test/openpilot/system/webrtc/webrtcd.py` | comma 端：OpviewTracksReader（radarTracks） |
| `openpilot-dp0111pre/system/webrtc/webrtcd.py` | comma 端：OpviewTracksReader（liveTracks） |
| `lib/selfdrive/ui/ui_state.dart` | 解析 radarState.opviewTracks（RadarPoint） |

comma 端沒更新也能用：三線道模型與車種辨識照常，只是沒有雷達點雲（只和前車融合）。

## 6. 驗證清單

1. `flutter test test/lane_model_test.dart test/cluster_hud_test.dart`
2. 實車：記錄出現「車型 3D 辨識：第 1 張，推論 N ms … 雷達點 N 個」；顯示「無（comma 端 webrtcd 未更新）」表示 comma 端沒更新
3. 記錄出現「車型 3D 辨識失敗」且 10 秒重試 → 多半是模型被壓縮（檢查 noCompress）或 R8 移除類別（檢查 proguard）
4. 前車距離與 L1 標籤一致；大客車 / 貨車在前方時 L1 改畫對應車種
5. 手機發熱：關掉「車種辨識」比較耗電

## 7. 已知限制

- 平地假設：坡道、顛簸時相機目標距離誤差大（雷達前車不受影響）
- 夜間、逆光、遮擋會漏認；機車、行人在遠處框很小，分數低
- 廣角魚眼用針孔近似
- 被擋住的目標只靠 TTL 1.2 s 保留，不預測位置
