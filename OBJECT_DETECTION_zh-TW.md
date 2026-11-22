# 「車型 3D 辨識」：三線道 3D 模型＋車型辨識（opview v2.0.9）

> 狀態：程式完成、單元測試已寫；**尚未在實機編譯與測試**（開發環境無法下載 Flutter / Gradle 相依套件）。
> 第一次建置請跑 `flutter analyze`、`flutter test`、`flutter build apk`，並看 App 記錄裡的「車種辨識」行。

## 1. 功能

| 項目 | 說明 |
|---|---|
| 設定 | 顯示設定 →「畫面」→「車型 3D 辨識」（預設關閉）＋「辨識硬體」（自動 / NPU / GPU / CPU）＋「辨識性能」（v2.0.11 起從「性能模式」分組搬到「畫面」） |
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
| 執行環境 | `com.google.ai.edge.litert:litert` / `litert-gpu` / `litert-gpu-api` 1.4.0（NNAPI delegate `org.tensorflow.lite.nnapi.NnApiDelegate` 已包含在 `litert` 裡，不用另外加套件；= TensorFlow Lite 改名，套件 `org.tensorflow.lite` 不變；1.4.x minSdk 21。不用 2.x：2.x 的 Interpreter API 只剩 CPU、GPU 要改 CompiledModel API，且需要 minSdk 23） |

### 3.1.1 推論硬體（顯示設定「辨識硬體」；v2.0.11 加入 NPU 與自動最佳配置）

| 選項 | 行為 |
|---|---|
| 自動（預設） | 候選全部建立後比速，選最佳配置並記住（見下表） |
| NPU | `NnApiDelegate`（Android NNAPI，交給晶片廠驅動：Qualcomm Hexagon、MediaTek APU、Samsung NPU、Unisoc 等）：`setUseNnapiCpu(false)`、`setAllowFp16(true)`、`EXECUTION_PREFERENCE_SUSTAINED_SPEED`；Android 8.1（API 27）以前、建立失敗或 `hasErrors()` → CPU |
| GPU | `GpuDelegate`（`bestOptionsForThisDevice` + 允許量化模型 + FP16）；不支援或建立失敗 → CPU |
| CPU | 2 執行緒 |

自動模式的選法：

| 步驟 | 內容 |
|---|---|
| 時機 | 沒有快取時延到**第一張真實畫面**（第一塊切塊）才比速（第一張會多等約 3–10 秒，Flutter 端第一張逾時 30 秒）；比速時間不算進那張的推論毫秒 |
| 候選 | CPU 2 執行緒、CPU 4 執行緒（`availableProcessors() ≥ 6`）、GPU、NPU |
| 結果比對 | 同一張真實畫面先由 CPU 跑出基準；GPU、NPU 的 6 個車道類別分數和基準比：高分框（任一方 ≥ 0.3，也就是會變成辨識結果的框）要 90% 以上分數差 < 0.15，且全部分數平均差 < 0.02，否則視為驅動算錯淘汰（開發中曾用合成測試圖，幾乎沒有高分框，比對太寬鬆，已改） |
| 比速 | 每個候選用同一張畫面暖機 2 次（第一次含 delegate 編譯 / 配置，單獨記在 log）＋逐次計時 7 次，取**中位數**；log 另記最小、最大 |
| 選擇 | ① NPU：≤ 最快 × 1.1，且 < 最快 CPU × 0.9 → NPU ② GPU：≤ 最快 × 1.1 → GPU ③ 否則 CPU 2 / 4 執行緒中較快的 |
| 記住 | SharedPreferences `opview_detector` / `auto` = `versionCode|Build.FINGERPRINT` + 選擇 + 比速文字；App 或系統更新才重測；設定從其他選項切回「自動」清除快取與失敗紀錄重測；快取的配置建立失敗或已記為失敗 → 當場重測 |
| 執行中降級 | 推論丟例外（非 CPU）→ `failed` 記下這個硬體（同版本不再試，並清除 `auto` 快取）→ 自動：NPU → GPU（沒失敗過）→ CPU；指定 NPU / GPU → CPU。這一塊立刻用新硬體重跑，不回報辨識錯誤；狀態顯示「NPU 執行失敗，改用 GPU」。比速時丟例外的候選同樣記為失敗。native crash（驅動讓 App 閃退）抓不到 |

- 「NPU 比 CPU 快 10%」是必要條件：`setUseNnapiCpu(false)` 時，NNAPI 找不到加速器的運算會留在 LiteRT CPU 上，速度跟 CPU 差不多，不能當成 NPU
- NPU / GPU 在「不慢於最快 10%」時優先（依序 NPU → GPU），是刻意把 CPU 留給 webrtc 影像解碼與畫面；v2.0.9 的自動只在 GPU 比 CPU 快時才用 GPU
- int8 模型在 GPU 上由 delegate 反量化成 float 運算；NPU 直接跑 int8。delegate 不支援的運算自動留在 CPU（分割執行）
- GPU / NNAPI delegate 必須在建立它的執行緒使用：載入、推論、釋放都在同一個背景執行緒
- 設定改變 → 下一張辨識時重新載入；結果回傳 `backend`（NPU / GPU / CPU / CPU×4）、`gpuNote`（沒用上 NPU / GPU 的原因，欄位名沿用）、`bench`（比速結果）
- 入門車機（UIS7862：Mali-G52 MC2）的 GPU 不保證比 2 顆 A75 快，所以預設用自動比速
- 不用 LiteRT 2.x 的 `CompiledModel` NPU 路徑：需要 minSdk 31，廠商 runtime 要透過 Google Play AI Pack / Feature Delivery 發佈，側載 APK 與舊車機無法使用
- NNAPI 在 Android 15 起標示為 deprecated，但仍可使用；若日後失效，自動模式會在比速時淘汰它
- （v2.0.13）NPU 指定加速器：Redmi Note 17（Snapdragon 6s 4G Gen 2）實測 NPU 96 ms = CPU 96 ms（NNAPI 不指定裝置時運算全留在 CPU）。
  改成先用 `setAcceleratorName` 探測常見 NNAPI 裝置名稱（qti-dsp / qti-hta / qti-npu / qti-default、MediaTek、Samsung、Google 等；不存在時建立失敗），
  每個找到的專用加速器各當一個候選（`NPU(qti-dsp)` 等）和「NPU（不指定）」一起比速；SoC 型號與探測結果寫進比速文字（log 看得到）；
  指定「NPU」時用自動比速選出的加速器（`npuName`）；快取鍵加 `npu2`，舊比速結果作廢
- 不加 Qualcomm QNN delegate：它走 HTP（Hexagon Tensor Processor），Google 文件列的是 8 Gen 1 以上旗艦；入門晶片沒有 HTP，runtime 函式庫又大

（夜間路口 rlog 截圖）

| 方式 | 小車分數 | 框（x,y,w,h px） |
|---|---|---|
| MediaPipe 官方 | 0.387 / 0.344 | (338,83,128,54) / (50,103,89,33) |
| opview（拉伸 320×320、雙線性、只取 6 類） | 0.477 | (337,81,139,58) |
| 加黑邊（letterbox） | 0.57–0.64 | 位置相同，但多一個長椅誤判 |

框位置與 MediaPipe 一致，分數因縮放方式略有差異；採用拉伸（無誤判）。夜間車輛分數只有 0.34–0.48 → v2.0.9 門檻用 0.35；v2.0.10 實車夜間仍常常 0 個框 → 依使用者需求改成依日夜動態：白天（太陽仰角 ≥ 6°）0.3（v2.0.10 為 0.5，v2.0.11 改 0.3）、晚上（≤ −6°）0.2，清晨黃昏依仰角線性過渡（誤判靠連續 2 次確認與高度修正過濾；原生端只取分數最高的 100 個候選框再合併）。

### 3.1.2 辨識模型（顯示設定「辨識模型」；v2.0.13）

| 選項 | 檔案 | 輸入 | anchors | 大小 | 官方 COCO AP | 官方延遲（Pixel 4、CPU 4 執行緒） |
|---|---|---|---|---|---|---|
| Lite0（預設） | `efficientdet_lite0.tflite`（原本的 MediaPipe int8，不變） | 320×320 | `anchors.f32`（19206） | 4.6 MB | 25.69% | 37 ms |
| Lite1 | `efficientdet_lite1.tflite` | 384×384 | `anchors_lite1.f32`（27621） | 6.1 MB | 30.55% | 49 ms |

- 來源：MediaPipe 只提供 Lite0 / Lite2，沒有 Lite1 → Lite1 用 Google Coral `google-coral/test_data`（Apache-2.0）的
  `efficientdet_lite1_384_ptq.tflite`（int8 PTQ，COCO 90 類，輸入 uint8、scale 0.0078125 / zp 127，與 MediaPipe Lite0 相同）
- 原檔最後一個運算是 `TFLite_Detection_PostProcess`（只輸出 25 個框、每框只留最高分類別，無法做行人打折、跨類別合併）→
  用 `scripts/strip_detector_postprocess.py` 移除，輸出改成與 MediaPipe Lite0 相同的原始框 [1,N,4] 與分數 [1,N,90]（後處理的輸入：Sigmoid 後的機率、反量化後的框）
- anchors 直接取自後處理的 anchors 常數（yc,xc,h,w float32）；Coral Lite0 取出來和原本的 `anchors.f32` 逐位元組相同 → 格式確認一致
- 後處理參數 `x/y/h/w_scale` 皆為 1.0，與 ObjectDetector 的解碼公式一致
- 驗證（離線，`assets/perf_test/frames` 12 張）：Lite0 / Lite1 分數 ≥ 0.1 的框各 43 / 39 個（當時一併驗證的 Lite2 為 34 個），App 解碼結果與原後處理 100% 一致（同類別、分數差 < 0.01、IoU > 0.95）
- Coral Lite0 與 MediaPipe Lite0 分數平均差約 0.0002（同一模型的不同量化匯出）；預設仍用原本的 MediaPipe Lite0，行為不變
- 原生端：輸入邊長由輸入張量讀取（320 / 384）；換模型 → 下一張重新載入；比速快取 `auto`、失敗紀錄 `failed`、指定 NPU 的加速器 `npuName` 的鍵加上模型（不同模型分開記）
- Flutter：`viewer_detector_model`（lite0 / lite1，預設 lite0；舊的 lite2 設定值退回 lite0）→ `detect` 的 `model` 參數；log「車型 3D 辨識硬體」與效能測試報告會寫出模型
- 實測（2026-11-22，Redmi Note 17 / QTI SM6225，CPU，離線效能測試）：

  | 模型 | 每次推論 | 最高（2 次） | 高（2 次） | 中（1 次） | 平均框數（最高 / 中） |
  |---|---|---|---|---|---|
  | Lite0 | 97–99 ms | 214 ms、1.9 次/秒 ✓ | 214 ms、1.5 次/秒 ✓ | 110 ms、2.7 次/秒 ✓ | 0.8 / 0.8–0.9 |
  | Lite1 | 213–214 ms | 451 ms ✗（> 315） | 451 ms、0.7 次/秒 ✓ | 228 ms、1.5 次/秒 ✓ | 1.8 / 1.1 |

  Lite1 實際慢約 2.1 倍（官方 Pixel 4 數字只有 1.3 倍）；x86 上 MediaPipe Lite0 與 Coral Lite0 同速（6.6 / 6.7 ms），Lite1 13.3、Lite2 18.8 ms → 慢是模型本身，不是 Coral 匯出的問題；Lite2 在這支手機推估約 280 ms／次 → 同日取消 Lite2（APK 少 8.2 MB）。
  框數是合成畫面的結果，只能看出 Lite1 在同門檻下框比較多，不代表實車辨識率
- 同次測試：NNAPI 加速器全部找不到（NPU 209 ≈ CPU 208 ms）；CPU×4 與 CPU 2 執行緒同為 208 ms → v2.0.13 改成 CPU×4 要快 10% 以上才選；
  指定「NPU」但沒有加速器 → 改用 CPU 並在狀態說明（原本仍顯示「NPU」但實際在 CPU 上跑）
- APK 增加約 13.7 MB（兩個模型＋anchors）

### 3.1.3 3D 畫面：前車顯示、車頭方向、路口（v2.0.13，2026-11-23）

**前車 L1 顯示規則**（`buildLaneScene`）

| 條件 | 原本 | v2.0.13 |
|---|---|---|
| 相機辨識出車種（配對成功） | 畫 | 畫 |
| 沒配到、視覺信心度 ≥ 0.5 | 畫（未分類） | 畫（未分類） |
| 沒配到、信心度 < 0.5、50 m 內 | 不畫 | 不畫（雷達雜訊、路面物；使用者指定 50 m，同日原本 20 m） |
| 沒配到、信心度 < 0.5、50 m 外、雷達確認 | 不畫（遠處前車整台消失） | **畫（未分類）** |

**車頭方向**（`estimateHeading`，`object_detection.dart`）：`same` / `oncoming` / `crossLeft` / `crossRight`

1. 對向：絕對速度 < −4 m/s（雷達點 vRel 或雷達前車 vLead；沒有雷達時用相機距離變化率 + 本車車速，需量到 2 次以上）
2. 橫向移動：橫向速度 > 3 m/s 且大於前後速度（本車轉彎時不用：方向盤 > 40° 或低速打方向燈）
3. 框寬：地面寬度 = 框寬 ÷ 焦距 × 前方距離；超過「同向車車尾寬 + 斜看到的側面 + 0.6 車寬」且至少「車寬 + 0.45 車長」→ 橫放；方向看橫向速度，看不出來當往右開（右側通行，橫向道路近側車道往右）
4. 雷達前車：vLead < −4 → 對向；相機判斷對向但 vLead > 1 → 改回同向
- 追蹤器每個目標記錄地面寬度（框碰到畫面左右邊緣不更新）、距離 / 橫向變化率（時間平滑）；同一個新方向持續 0.8 秒才換
- 畫法：車身各部分以「沿車身位置」描述，依方向換成長方體；對向近端畫頭燈、車頭在近端（貨車車頭與車斗對調）；橫放近端是側面，看得到的一端畫尾燈 / 頭燈

**路口 / 轉彎**（`updateJunction`、`_junction`，`lane_model_view.dart`）

- 觸發：車速 < 43 km/h、打方向燈（雙黃燈不算），且本車道兩條線都看不到或模型路徑 35 m 內往方向燈那邊轉 30° 以上 → 路口；沒打方向燈但路徑 30 m 內急轉 45° 以上 → 只畫轉彎車道
- 路口位置：模型路徑轉 30° 的位置 + 偏移（右轉切進橫向道路近側：+ 寬/2 − 3 m；左轉切進遠側：+ 1 m），時間平滑 0.6 秒；看不到轉彎點時照車速往前移
- 橫向道路寬 = 4 × 車道寬（10–16 m）；停止線在路口前 4.5 m（中間畫斑馬線）；本車道線畫到停止線，之後 0.5 秒淡出
- T 字 / 十字（依使用者建議用路緣判定）：在路口範圍取 5 點，另一側模型路緣（標準差夠小才有）有 4 點以上離本車道線不到「車道寬 + 1 m」→ 連續路緣，沒有路（T 字）；否則十字。持續 0.8 秒才改
- 路口後的直行道路模型看不出來，一律畫（較淡）；之後可用 OSM 路口資料取代
- 模型路徑用折線（`pathPolyline`），轉彎車道沿路徑法線展開；原本 y = f(x) 的二次曲線急轉時會變成一條橫躺的細帶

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
- 沒配到相機車種的雷達 / 模型目標（v2.0.11 起，依使用者需求）：看 openpilot 視覺信心度——leadOne / leadTwo 的 `modelProb`、leadsV3 的 `prob`
  - ≥ 0.5（`unclassifiedMinProb`）→ 「未分類」，一律畫成**灰白色小客車**（`unclassifiedColor` #B4BAC2，不再半透明），標籤「未分類 N m」
  - < 0.5 → 當作沒有、不畫
  - 和辨識性能無關：「中 / 低」只辨識正中央一塊時，兩側的 leadTwo、leadsV3（切入預測）照樣顯示成未分類小客車
  - 兩側車道一般的車 openpilot 沒有視覺信心度（模型只輸出本車道前車），只有雷達點；依使用者選擇不用雷達點補（避免護欄、招牌誤報），兩側一般車輛仍要靠「最高 / 高」辨識
  - v2.0.9：雷達目標沒配到一律不畫、leadsV3 沒配到一律畫灰藍未分類（信心度 ≥ 0.4）
- 前車 L1 鎖定（v2.0.10）：狙擊鏡標示套在車尾中央（圓框、十字線中央留空、每 30° 刻度、外圈四段弧線 4 秒轉一圈），加上車尾地面鎖定條；20 公尺內紅色、其他主色；距離標籤移到狙擊鏡上方。carrot 只有地面鎖定條
3. 沒配到的相機目標：行人一律畫；車輛若和已畫目標同位置就不重畫（配到雷達點的用雷達位置）
4. 只有雷達看到的點（沒有相機目標配到）：不畫

### 3.5 三線道模型畫面

| 參數 | 值 |
|---|---|
| 攝影機（橫向 / 一般比例） | 本車車頭後 24 m、高 7 m、俯角 0.27 rad；地平線 17% 高、本車車尾 90% 高 |
| 攝影機（直向：高 > 寬 × 1.2） | 本車車頭後 18 m、高 8 m、俯角 0.36 rad；地平線 18% 高、本車車尾約 85–88% 高（橫向參數在直向時本車只到約 60%） |
| 焦距上限 | 2.4 × 寬（很窄的畫面避免車道太寬） |
| 距離壓縮 | d − 0.4 × softplus((d − 20) / 4) × 4：約 15 m 內不變、平滑過渡到 0.6 倍（v2.0.10；原本 18 m 處直接折成 0.6 倍，車道線有折角）；車道只畫到 50 m（原本 90 m）；目標顯示距離：前車 L1 150 m（v2.0.11；原本 80 m，曾改 90 m；150 m 壓縮後畫在約 98 m 處，橫向 HUD 車寬約 34 px、直向約 19 px）、其他周圍目標 50 m。車型辨識只到 75 m，75–150 m 的前車沒有車型，openpilot 視覺信心度 ≥ 0.5 時畫成灰白「未分類」 |
| 車道線形狀 | 模型車道線 / 路緣在相機座標 60 m 內的點做二次曲線最小平方擬合，係數時間平滑 0.35（相差 2.5 m 以上視為換線、不平滑）（v2.0.10；原本直接連模型的點） |
| 車道數與路緣防跳動（v2.0.11，2026-11-22） | 使用者回報（影片）：停在路口時右側每半秒在白色車道線和紅色路緣之間切換、三線兩線來回跳。原因：opview 每幀做二選一（外線機率 ≥ 0.3 才畫、路緣離本車道線 < 2.6 m 才換成路緣），停車時模型輸出抖動最大（路口機車、行人、斑馬線），一跨門檻整條就換。openpilot 不跳，是因為它不做二選一：車道線透明度 = 機率、路緣透明度 = 1 − 標準差，抖動只是變淡變濃。opview 的 3D 畫面一定要決定畫幾條車道，所以改成（只在畫面，`_LaneStability`）：① 機率、路緣標準差先做時間平滑（0.5 秒）再判斷，進出門檻分開（車道線 0.35 / 0.25、路緣標準差 0.9 / 1.1）；② 「旁邊沒車道」要連續 1.5 秒才切換；③ 停車（< 0.5 m/s）時不切換；④ 外側線白 ↔ 紅、內側線虛 ↔ 實 0.4 秒漸變。模擬（外線機率在 0.3、路緣距離在 2.6–3.0 附近抖動，20 秒）：停車中路緣切換 61 → 0 次、車道數切換 125 → 0 次；行駛中車道數切換 125 → 5 次 |
| 車道線柔化（v2.0.11） | 原因與修正：① 本車後方原本固定成車頭處的值（水平），彎道時在車尾折角 → 改沿車頭切線延伸；② 量到的線和補的線原本逐點切換（同一條線前段模型、後段補線），接縫折角 → 改在 0 / 15 / 30 / 45 m 都合理才整條用量到的線；③ 路緣「至少離本車道線 0.3 m」原本用 min / max，交會處折角 → 平滑取小 / 取大（相差 0.3 m 內二次混合，超過時和 min / max 相同）；④ 最終畫的 4 條線在 0–50 m 取樣重新擬合成二次曲線，再依時間平滑（時間常數 0.3 秒，和更新頻率無關），機率跨門檻、路緣判定切換時約 0.5 秒滑過去，不會一幀跳過去（差 2.5 m 以上的換線仍直接跳）。模擬（彎道＋雜訊＋外線機率在 0.3 附近抖動＋近路緣）：相鄰 0.5 m 線段轉角最大 84.7° → 0.16°，每幀最大跳動 1.40 → 0.23 m |
| 車道 | 4 條車道線照 modelV2 laneLines[0]–[3] 實際位置（機率 ≥ 0.3；和目標同一個座標，右正）；看不到的線用相鄰線 ± 車道寬補，量到的相鄰間距 < 2.5 或 > 5 m 也改用車道寬；4 條都看不到才用 modelV2 position ± 半個車道寬。旁邊沒有車道：模型路緣 roadEdges（標準差 < 1）在 10 m 處離本車道線不到 2.6 m（離開門檻 3.0 m，防閃爍）→ 那一側不畫相鄰車道，外側畫紅色路緣（至少離本車道線 0.3 m），本車道那條線改實線，盲點染紅與方向燈箭頭也不畫在那一側。車道寬 = laneLines[1]、[2] 在 10 m 的間距（兩條機率 ≥ 0.4，限制 2.8–4.2 m，否則 3.6 m，平滑 0.15）。2026-11-20 修正：原本以規劃路徑為中心硬畫，變換車道、彎道或偏離車道中央時旁邊車輛會落在錯的車道 |
| 車道線 | 外側實線、內側虛線 4 m / 空 6 m，依 vEgo 捲動；55 m 以外淡出、90 m 截止 |
| 車種模型 | 小車 4.4×1.8（車身＋車艙）、貨車 6×2.2×2.45（貨斗＋車頭）、大客車 8×2.2×2.75（車窗帶）、機車、單車、行人；畫家演算法由遠到近，只畫看得到的面（車尾、頂、靠近攝影機的側面） |
| 本車車頭方向（v2.0.11） | 依方向盤角度轉向：前輪轉角 = −steeringAngleDeg ÷ 15（opview 沒有 carParams，用一般轉向比；openpilot 左正 → 畫面右正），限制 ±35°，繞後軸（車尾前 1 m）旋轉；每一面依外法線是否朝攝影機決定畫不畫，轉彎時看得到側面。方向盤 90° ≈ 車頭 6°；高速路小幅修正（±5°）幾乎看不出來 |
| 顏色 | 小車白、貨車橘、大客車黃、機車藍、單車綠、行人粉紅、未分類灰白（v2.0.11；原本灰藍）；本車＝主色（未啟用灰白） |
| 標籤 | 距離＋車種（未分類顯示「未分類」）；L1 優先、有底框；其他重疊時上移一格，仍重疊就不畫 |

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

### 3.7 效能測試（v2.0.11，`lib/services/detector_perf.dart`）

顯示設定 → 畫面 → 車型 3D 辨識 → 效能測試 →「開始離線測試」：關閉設定、開新畫面 `OfflinePerfTestPage` 測四種辨識性能，結束後顯示報告（可複製、一鍵套用建議）。**只有離線測試**：開發中曾有「連線實測」（連著 comma 的實際串流），因為要在車上操作、行駛中危險，依使用者需求移除。

| 項目 | 作法 | 理由 |
|---|---|---|
| 畫面資料 | `assets/perf_test/replay.json.gz`：rlog 抽出 30 秒（高速公路約 100 km/h）、20 Hz 的 modelV2 車道線 / 路緣 / leadsV3、radarState L1 / L2、雷達點 opviewTracks、carState、selfdriveState、校準、感光元件；**不含 GPS**；322 KB。以 20 Hz 重播（順序同 comma：carState、selfdriveState、radarState，最後 modelV2 觸發重繪） | 3D 畫面的繪製量和實車相同（真實車道線形狀、前車、雷達點） |
| 辨識影像 | `assets/perf_test/frames/` 12 張合成的 1280×720 道路畫面（JPEG 約 137 KB／張），輪流使用 | rlog 沒有影像；推論耗時和畫面內容幾乎無關，JPEG 解碼量和實際串流接近。框數不代表實際辨識率 |
| 隔離 | 重播用獨立 UIState（`replay = true`：不觸發停等提醒、近距離警示）；期間偵測服務忽略道路畫面的 ensure / monitor3d，離開畫面 `endOffline` 交還；自動關閉條件成立只中止測試、不關使用者設定，也不自動降級 | 不影響正在用的設定與提醒 |
| 硬體 | 目前選定的辨識硬體（自動 = 比速選出的 NPU / GPU / CPU）；第一張載入模型、比速，有 2 張結果後才開始輪測 | 測「這台裝置現在會用的配置」 |
| 順序 | ABBA：最高 → 高 → 中 → 低 → 低 → 中 → 高 → 最高，每段 15 秒（共約 2 分鐘） | 手機越測越熱會降頻；每個模式兩段的平均位置都在正中間，溫度漂移抵銷 |
| 暖機 | 每段前 3 秒不記錄；換段當下還在跑的那一張不記錄 | 切換模式後排程還沒穩定 |
| 錯誤 | 錯誤、逾時記入該模式（該模式不建議） | |
| 中止 | 離開測試畫面 | |
| 溫度 | 原生 `thermal`：`PowerManager.currentThermalStatus`（Android 10+，0 正常 … 6 關機）、電池溫度（`ACTION_BATTERY_CHANGED`），測試前、每段結束、結束後 | 過熱（熱狀態 ≥ 3 或電池升溫 ≥ 5 °C）時報告提示數據偏慢 |

**指標（每個模式，兩段合併）**：原生每張（中位數、P90；自動降級看的就是這個）、推論、擷取、一輪（取畫面到拿到結果）、更新間隔（同一段內相鄰兩張結果，跨段不算）與每秒更新、目標存活（`detectorTiming`）、3D 畫面每格（build + raster 平均）、平均框數、張數。

**建議**：通過條件 = 原生中位數 ≤ 門檻 × 0.7、P90 ≤ 門檻（最高 450、高 / 中 900、低 1500 ms）、3D 畫面每格 ≤ 40 ms、至少 4 張、沒有錯誤；通過的模式裡選最高的。都沒通過 → 建議關閉車型 3D 辨識或改用其他辨識硬體。30% 餘裕：離線沒有影像串流的解碼與網路負載，實際行車會比較慢，也讓開車時偶爾變慢不會被自動降級。

## 4. 與 carrot 的差異（刻意）

| 項目 | carrot | opview | 原因 |
|---|---|---|---|
| 推論位置 | 瀏覽器 MediaPipe Web | Android LiteRT（同一個模型檔） | Flutter App 沒有 MediaPipe Web |
| 前處理 | MediaPipe 內部（整張拉伸） | 正方形切塊（比例不變）縮成 320×320 雙線性。「辨識性能」中：正中央一塊，中心對準消失點（依校正），推論 1 次，被左右邊緣截斷的框不用；高：左右兩塊，推論 2 次 | 拉伸會把車橫向壓扁 1.6 倍，小車常被認成貨車 / 大客車（2026-11-20 修正；3.2 的比對是修正前的拉伸版本） |
| 車種 | 單次結果 | 追蹤累積分數決定（多 20% 才換）＋估計實際高度修正（貨車 / 大客車 < 2.0 m → 小車、大客車 < 2.4 m → 貨車、小車 > 2.8 m → 貨車） | COCO 的 truck / bus 常包含休旅車、皮卡、廂型車 |
| 追蹤配對 | 類別完全相同 | 同一組類別即可 | 類別偶爾認錯時不會拆成兩個目標 |
| 行人權重（v2.0.11） | 無 | 行人分數 × 0.5 再和其他類別比、再過門檻（`PERSON_WEIGHT`，ObjectDetector.kt decodeTile） | 使用者回報機車太容易被認成行人：同一框機車 0.35、行人 0.5 → 行人算 0.25，改判機車；真正的行人原始分數要到門檻的 2 倍才顯示（白天 0.6、晚上 0.4）。騎士（行人框 50% 以上疊在機車 / 單車上）仍另外排除 |
| 分數門檻 | 固定 0.5 | 依太陽仰角：≥ 6° 0.3、≤ −6° 0.2、中間線性過渡（v2.0.9 固定 0.35；v2.0.10 白天 0.5，v2.0.11 改 0.3） | 夜間車輛分數 0.34–0.48，實車夜間常常 0 個框；白天原本 0.5 減少誤判，實車白天也常認不出來 → 改 0.3。太陽仰角用 NOAA 簡化公式（台北 11/20 算出日出 06:14、日落 17:05），位置用手機最後已知定位（已有權限才讀），沒有時用台灣中部 23.7°N 121.0°E |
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
| `android/app/src/main/assets/detector/efficientdet_lite1.tflite`、`anchors_lite1.f32`、`LICENSE-efficientdet_lite1.txt` | 新增（v2.0.13）：可選辨識模型（見 3.1.2） |
| `scripts/strip_detector_postprocess.py` | 新增（v2.0.13）：移除 Coral 模型的後處理、取出 anchors（重現 Lite1 檔案用；Lite2 也能用同一支腳本轉） |
| `lib/services/object_detection.dart` | 新增：擷取、投影、追蹤、服務；效能測試排程與量測（v2.0.11） |
| `lib/services/detector_perf.dart` | 新增（v2.0.11）：效能測試的計畫、統計、判定、建議、報告 |
| `test/detector_perf_test.dart` | 新增（v2.0.11）：ABBA 計畫、判定門檻（70%）、建議、報告 |
| `lib/selfdrive/ui/settings/offline_perf_test_page.dart` | 新增（v2.0.11）：離線測試畫面（重播＋合成畫面） |
| `lib/selfdrive/ui/settings/perf_report_dialog.dart` | 新增（v2.0.11）：報告對話框（複製、套用建議） |
| `assets/perf_test/` | 新增（v2.0.11）：replay.json.gz（rlog 30 秒畫面資料，不含 GPS）、frames/f00–f11.jpg（合成 1280×720 道路畫面）；pubspec.yaml 加入 assets |
| `lib/selfdrive/ui/onroad/lane_model_view.dart` | 新增：融合、三線道模型 |
| `lib/selfdrive/ui/onroad/cluster_hud.dart` | ClusterHudView 新增 laneModel / cameraObjects（三種樣式都套用） |
| `lib/selfdrive/ui/onroad/augmented_road_view.dart` | 一般畫面改 3D、啟停辨識（車型 3D 辨識開啟且有畫面時） |
| `lib/services/viewer_settings.dart` | `viewer_object_detection`（車型 3D 辨識，預設關）、`viewer_detector_accel`、`viewer_detector_model`（v2.0.13） |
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
