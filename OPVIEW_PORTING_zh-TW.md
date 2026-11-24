# opview comma 端移植指南（給後續 AI / 其他 fork 開發者）

> 對應 opview **v2.0.14**（2026-11-24）。
> 目的：把「讓 opview 可以連上並完整顯示」所需的 comma 端修改，移植到任何 openpilot / sunnypilot / dragonpilot 分支。
> 本文件是**檢查清單 + 規格**：每一項都寫出「opview 期待什麼」「參考實作在哪」「缺少時 opview 會怎樣」。
> 已有可直接對照的參考實作，放在 `docs/comma_reference/`（見第 1 節）。

---

## 0. 給 AI 的工作方式（先讀）

1. **先判斷目標分支屬於哪一系**（第 9 節）：
   - dragonpilot 系：aiortc webrtcd，有 dashy serverd
   - sunnypilot / upstream 新版：libdatachannel webrtcd，沒有 dashy
   - 兩系的 webrtcd 寫法不同，**不能整檔覆蓋**，要照本文件逐項移植。
2. **以目標分支自己的原始碼為準**。本文的欄位名稱、service 名稱要逐一對照目標分支的 `cereal/log.capnp`、`cereal/services.py`、`common/params_keys.h`。
3. **每一項都有「必要 / 建議 / 選用」分級**（第 2 節）。至少要完成「必要」opview 才連得上。
4. 刻意和上游不同的地方，請在程式註解寫「與上游不同（刻意）」並說明原因（參考實作都有這樣寫）。
5. 移植完照第 10 節驗證，再交付。

---

## 1. 參考實作（v2.0.14 時點）

| 檔案 | 系列 | 說明 |
|---|---|---|
| `docs/comma_reference/sunnypilot/webrtcd.py` | sunnypilot（Candy0707/openpilot `test` 分支，`openpilot/system/webrtc/webrtcd.py`） | libdatachannel 版。opview 相容層全部在這一個檔：區網開放、請求轉換、精簡資料、雷達點、eGPU、Auto Hold、記憶體回收 |
| `docs/comma_reference/sunnypilot/opviewd.py` | sunnypilot（`openpilot/sunnypilot/opview/opviewd.py`） | :5088 服務（車型讀寫、實驗模式、Auto Hold）。sunnypilot 沒有 dashy，所以自己寫一個 |
| `docs/comma_reference/dragonpilot/webrtcd.py` | dragonpilot（herizon1054/openpilot `dp0111pre` 分支，`system/webrtc/webrtcd.py`） | aiortc 版，dp 原生已支援 opview 請求格式，加上精簡資料、雷達點等 |
| （不附檔）dragonpilot `dragonpilot/dashy/serverd.py` | dragonpilot | dp 原生的 :5088 服務，opview 用到的端點見第 7 節 |

其他相關文件：
- `AUTO_HOLD_BUTTON_zh-TW.md`：Auto Hold 按鈕完整規格（card.py 部分）
- `COMMA_EXPERIMENTAL_ENDPOINT_zh-TW.md`：實驗模式端點規格

---

## 2. 移植項目總表

| # | 項目 | 分級 | 缺少時 opview 的表現 | 章節 |
|---|---|---|---|---|
| A1 | webrtcd 聽 `0.0.0.0:5001`，區網可連（受開關保護） | **必要** | 找不到 comma / 連線逾時 | 3.1 |
| A2 | `GET /schema?services=carState` 區網可用 | **必要** | 熱點 / 掃描找不到 comma（mDNS 失效時） | 3.2 |
| A3 | `POST /stream` 接受 opview 請求格式（`initCamera`） | **必要** | 500，顯示「comma 端 webrtcd 可能未更新」 | 3.3 |
| A4 | 開關參數 + manager 啟動 webrtcd / stream_encoderd | **必要** | 行車中沒有影像、沒有資料 | 3.4 |
| A5 | opview session 不套用 300 秒逾時 | **必要**（sp 系） | 每 5 分鐘斷線一次 | 3.5 |
| A6 | 新連線踢掉舊連線時送 `connectionReplaced` | 建議 | 兩台手機互搶、一直重連 | 3.5 |
| A7 | 不綁定預設路由介面（ICE） | **必要**（sp 系、comma 有 LTE 時） | comma 有 LTE 時連不上 | 3.5 |
| A8 | selfdrived 忽略 webrtcd / stream_encoderd 當掉 | 建議 | 這些程序當掉時無法啟用 openpilot（processNotRunning） | 3.4 |
| B1 | 串流影像縮到 720p | **必要**（comma 3 / 3X） | 手機硬體解碼器跟不上：掉幀、卡頓、發熱 | 4.1 |
| B2 | 動態位元率（丟包自動降 5 M → 1.5 M → 0.5 M） | 建議 | 網路差時延遲越積越多 | 4.2 |
| B3 | 換鏡頭（road ↔ wideRoad）在同一連線 | 建議 | 實驗模式低速不切廣角 | 4.3 |
| B4 | 串流不編碼車內鏡頭（只為 opview 時） | 選用（sp 已做） | 多佔一個硬體編碼器與 CPU | 4.4 |
| C1 | 精簡 modelV2（31 KB → 5.6 KB） | **必要** | 資料鏈 ≈ 5 Mbps，熱點下嚴重延遲 | 5.1 |
| C2 | 其他 service 只送 opview 讀的欄位 | 建議 | 多耗 comma CPU 與頻寬 | 5.2 |
| C3 | 每個 service 最多約 33 Hz | 建議 | 100 Hz service 白白送 3 倍 | 5.3 |
| C4 | 資料通道壅塞時丟舊資料 | **必要** | 「車停了還顯示 98 km/h」落後幾秒到幾十秒 | 5.4 |
| D1 | `radarState.opviewTracks` 精簡雷達點 | 建議 | 3D 畫面周圍車距離 / 橫向只靠相機估 | 6.1 |
| D2 | `modelV2.orientationRate.z[0]` | 建議 | 本車轉向改用方向盤推算（較不準） | 5.1 |
| D3 | `deviceState` MEM / CPU / TEMP、`opviewEgpu` | 選用 | 橫向 HUD 裝置狀態顯示「--」 | 6.2 |
| D4 | `selfdriveState.personality` | 選用 | 橫向 HUD 跟車個性不顯示 | 5.2 |
| D5 | `carState.opviewAutoHold` | 選用（豐田 Auto Hold） | 沒有 Auto Hold 按鈕 / 提示 | 6.3 |
| E1 | :5088 `/api/init`、`/api/models`、`/api/models/select` | 建議 | 主畫面不能讀寫車型 | 7 |
| E2 | :5088 `/api/experimental_mode` | 建議 | 實驗模式按鈕顯示「請更新 comma 分支」 | 7 |
| E3 | :5088 `/api/auto_hold` | 選用 | Auto Hold 按鈕不能用 | 7 |
| F1 | 舊 service 名稱別名（liveCalibration 等） | **必要**（新版 upstream） | 500 unknown service | 3.3 |
| F2 | 請求帶 `tdx` 時拿掉 | 建議 | 舊版 App 帶 tdx → 500 | 3.3 |
| F3 | 區網禁止 `bridge_services_in` | **必要**（安全） | 區網任何人可往 comma 發 cereal 訊息 | 3.3 |
| G1 | webrtcd 記憶體回收（malloc arena） | 選用（sp 系） | 長時間後 webrtcd RSS 只增不減 | 8.1 |
| G2 | 隱私模式拒絕車內鏡頭 | 選用 | — | 8.2 |

---

## 3. 連線與探索

### 3.1 webrtcd 對區網開放（A1）

- opview 直接連 `http://<comma IP>:5001`。上游 sunnypilot / openpilot 新版 webrtcd 預設只聽 `127.0.0.1`，要改成 `0.0.0.0`。
- **一定要有開關保護**。開關關閉時，非 localhost 的請求一律回 403；sunnylink / athena 從 127.0.0.1 來，行為和上游相同。
  ```python
  # sunnypilot 參考：WebrtcdHandler._dispatch_request
  if not remote_is_local and not self.server.params.get_bool(OPVIEW_PARAM):
    result = _json_response({"error": "forbidden", "message": "LAN access requires opview to be enabled"}, status=403)
  ```
- dragonpilot 系的 webrtcd 原本就聽 `0.0.0.0`（dashy 用），而且只有開關打開時 manager 才啟動它（3.4）。

### 3.2 探索（A2）

opview 找 comma 的順序：
1. 上次連過的 IP
2. mDNS `_ssh._tcp`（comma 原本就有，不用改）
3. 3 秒後同時掃描手機各網路介面的 /24 網段，看 port 5001。手機開熱點時 mDNS 常失效，靠的是這一步。

掃到的 IP 會再打 `GET http://<ip>:5001/schema?services=carState` 確認：要回 200，而且 body 含 `carState`。所以 `/schema` 也必須對區網開放（受同一個開關保護）。

### 3.3 `POST /stream` 請求格式（A3、F1、F2、F3）

opview 送出的 JSON（`lib/system/webrtc/webrtcd_api.dart`）：
```json
{
  "sdp": "<offer SDP>",
  "initCamera": "road",              // 或 "wideRoad"
  "bridge_services_in": [],
  "bridge_services_out": ["carState", "selfdriveState", "controlsState", "modelV2", "liveCalibration",
                          "radarState", "longitudinalPlan", "deviceState", "roadCameraState"]
}
```
回應：`{"sdp": "<answer SDP>", "type": "answer"}`。

各系要處理的事：

| 情況 | 處理方式 |
|---|---|
| 上游新版只認 `cameras` + `enabled` | 有 `initCamera`、沒有 `cameras`（或帶 `"client": "opview"`）時視為 opview 請求：`cameras = [initCamera]`、`enabled` 預設 True，丟掉不認得的欄位（sp `parse_stream_request`） |
| dp 系舊格式 | dp 原生用 `initCamera`；另外相容舊工具的 `cameras: ["road"]` |
| service 改名（F1） | 新版 upstream：`liveCalibration` → `extrinsicsCalibration`、`roadCameraState` → `narrowRoadCameraState`、`driverCameraState` → `cabinCameraState`（capnp ordinal 與結構相同）。訂閱時換新名稱，送出時 `type` 換回舊名稱，opview 不用改。只在舊名稱不存在、新名稱存在時才轉換（sp `OPVIEW_SERVICE_ALIASES`） |
| 請求帶 `tdx`（F2） | 舊版 opview 會訂閱 comma 的 tdx，現在 opview 內建 TDX，直接從 `bridge_services_out` 拿掉（`OPVIEW_DROPPED_SERVICES`） |
| 不認得的 service | 回 **500**（opview 依 500 顯示「comma 端 webrtcd 可能未更新」） |
| 區網請求帶 `bridge_services_in`（F3） | 回 **403**。只允許 localhost 帶 `bridge_services_in`，不能讓區網任何人往 comma 發 `testJoystick`、`can` 等訊息 |
| `initCamera` 不是 road / wideRoad / driver | 400 |

### 3.4 開關參數與程序（A4、A8）

| 系列 | 參數 | 說明 |
|---|---|---|
| sunnypilot | `OpviewEnabled`（`PERSISTENT \| BACKUP, BOOL, "0"`） | 開發人員設定的「Enable opview」；sunnylink settings UI 也要加 |
| dragonpilot | `dp_dev_opview` | `dragonpilot/settings/min-feat.dev.opview.*` |

`system/manager/process_config.py`（sp 參考）：
```python
def opview(started, params, CP):          # 行車中：影像 + cereal 資料
  return started and params.get_bool("OpviewEnabled")

def opview_enabled(started, params, CP):  # opviewd（:5088）：offroad 也要能讀寫車型
  return params.get_bool("OpviewEnabled")

NativeProcess("stream_encoderd", "openpilot/system/loggerd", ["./encoderd", "--stream"], or_(livestream, or_(notcar, opview))),
PythonProcess("webrtcd", "openpilot.system.webrtc.webrtcd", or_(livestream, or_(notcar, opview))),
PythonProcess("opviewd", "openpilot.sunnypilot.opview.opviewd", opview_enabled),
```

`selfdrive/selfdrived/selfdrived.py`（A8）：這些程序只提供手機畫面，當掉不應該擋住啟用：
```python
self.ignored_processes = {..., 'webrtcd', 'stream_encoderd', 'opviewd'}
```

### 3.5 連線生命週期（A5、A6、A7）

- **不逾時**（A5）：上游 sp webrtcd 的 session 300 秒逾時，是給 sunnylink 臨時看影像用的。opview 是整趟都開著的儀表，opview session 改用 `run_body_session()`（只等斷線）。
- **踢掉舊連線**（A6）：新連線進來時，舊 session 若是 opview，送 `{"type": "connectionReplaced", "data": "..."}`，其他 client 維持上游的 `disconnect`。opview 收到 `connectionReplaced` 會停止自動重連，避免兩台手機互搶。
- **ICE 綁定**（A7）：上游 sp 用 `_default_route_ip()` 綁定預設路由介面。comma 同時有 LTE 與 Wi-Fi 時預設路由可能是 LTE，ICE 只產生 LTE 位址，熱點上的手機就連不到。opview session 一律 `bind_address=None`。
- **控制訊息**：opview 會解析開頭為 `{"type": "connectionReplaced" | "clockSync" | "disconnect"` 的資料通道訊息，這些不算 cereal 資料。

---

## 4. 影像

### 4.1 串流解析度 720p（B1）

`system/loggerd/loggerd.h` 的 livestream 編碼器（`stream_road_encoder_info`、`stream_wide_road_encoder_info`、`stream_driver_encoder_info`／cabin）：

```cpp
// comma 3X（tizi，AR0231 / OX03C10 1928x1208）→ 1152x720
// comma 4（mici，OS04C10 1344x760）         → 1280x720
inline int livestream_width() {
  switch (Hardware::get_device_type()) {
    case cereal::InitData::DeviceType::TIZI: return 1152;
    case cereal::InitData::DeviceType::MICI: return 1280;
    default: return -1;
  }
}
inline int livestream_height() {
  switch (Hardware::get_device_type()) {
    case cereal::InitData::DeviceType::TIZI:
    case cereal::InitData::DeviceType::MICI: return 720;
    default: return -1;
  }
}
...
  .frame_width = livestream_width(),
  .frame_height = livestream_height(),
```
- sunnypilot 新版原本就有。dragonpilot dp0111pre 已改成比照 sp。
- **刻意和 sp 不同（dp）**：其他裝置（comma 3 / tici）sp 送原尺寸 1928×1208，多數手機的硬體 H.264 解碼器撐不住。dp 保留 `.max_frame_width = 1440`，等比例縮成 1440×902。移植到會跑在 comma 3 的分支時建議照 dp 做。
- v4l 編碼器縮小不耗 CPU。
- opview 依 `deviceState.deviceType` + `roadCameraState.sensor` 選相機內參，影像縮放比例由 App 自己換算，comma 端不用送縮放資訊。

### 4.2 動態位元率（B2）

兩段：

1. **encoderd 依參數改位元率**（`system/loggerd/encoderd.cc`）：live 編碼器每一幀讀 `LivestreamEncoderBitrate`、`LivestreamRequestKeyframe`：
   ```cpp
   void encoder_set_bitrate(std::unique_ptr<Encoder> &e) {
     static Params params;
     std::string val = params.get("LivestreamEncoderBitrate");
     if (val.empty()) return;
     e->set_bitrate(std::stoi(val));
   }
   // encoder_thread 內：if (cam_info.encoder_infos[i].is_live) { encoder_set_bitrate(...); encoder_request_keyframe(...); }
   ```
   - dp 系用 `EncoderInfo.adaptive_bitrate = true` 標記。
   - `params_keys.h`：`{"LivestreamEncoderBitrate", {CLEAR_ON_MANAGER_START | DONT_LOG, INT}}`，`LivestreamRequestKeyframe` 為 BOOL。
2. **webrtcd 依丟包率調整**（`LivestreamBitrateController`）：
   - 三級 `[500_000, 1_500_000, STREAM_BITRATE(預設 5_000_000)]`，每 0.2 秒取樣一次。
   - 丟包率 ≥ 10% 立刻降一級；≥ 5% 連續 5 次才降。
   - 丟包 0 連續 `up_samples` 次升一級。每降一次，`up_samples` 加倍（指數退避）。
   - 丟包率來源：
     - sp（libdatachannel）：receiver report 的 `fraction_lost / 256`。
     - dp（aiortc）：`getStats()` 的 `remote-inbound-rtp.packetsLost` / `outbound-rtp.packetsSent` 差值。
   - 資料通道訊息 `livestreamSettings {"quality": "high"|"med"|"low"|"auto"}` 可手動固定（opview 目前不送，預設自動）。
   - 連線開始時寫 `LivestreamRequestKeyframe = True`，讓手機馬上拿到關鍵幀；結束時寫回 False。

### 4.3 換鏡頭（B3）

opview 在實驗模式低速時，送 `{"type": "livestreamCameraSwitch", "data": {"camera": "wideRoad"}}`，高速再換回 `road`，同一條連線不重連。webrtcd 要處理這個訊息（只有 1 個 video track 時 `track.switch_camera()`），`device/video.py` 的 `camera_to_sock_mapping` 要有 `road` / `wideRoad`：

| 系列 | road | wideRoad |
|---|---|---|
| sunnypilot 新版 | `livestreamNarrowRoadEncodeData` | `livestreamWideRoadEncodeData` |
| dragonpilot | `livestreamRoadEncodeData` | `livestreamWideRoadEncodeData` |

### 4.4 只為 opview 串流時不編碼車內鏡頭（B4，選用）

- sp `encoderd.cc`：`--stream` 時若 `OpviewEnabled && !IsLiveStreaming`，車內鏡頭的編碼執行緒延後啟動，等 `IsLiveStreaming`（sunnylink 開始看）才開。
- 原因：manager 不會重啟已在跑的 stream_encoderd，所以要在 encoderd 裡自己補開。
- 目的：省一個硬體編碼器的緩衝區與 CPU。這是與上游不同的刻意修改。

---

## 5. 精簡資料鏈

所有精簡**只套用在 opview session**，sunnylink / athena 的資料照上游整筆 `to_dict()`。

### 5.1 modelV2 精簡（C1、D2）

完整 `to_dict()` 約 31 KB／筆（20 Hz ≈ 5 Mbps）。精簡後約 5.6 KB（≈ 0.9 Mbps），數值四捨五入到小數 3 位：

```python
def compact_model_v2(model) -> dict:
  return {
    "frameId": model.frameId,
    "position": _xyz(model.position),                         # x / y / z
    "laneLines": [_xyz(line) for line in model.laneLines],
    "laneLineProbs": _r3(model.laneLineProbs),
    "roadEdges": [_xyz(e) for e in model.roadEdges],
    "roadEdgeStds": _r3(model.roadEdgeStds),
    "acceleration": {"x": _r3(model.acceleration.x)},
    # v2.0.13：本車轉向角速度，只送 t = 0 那一點（opview 3D 畫面：扣掉本車轉向、連續車頭角度）
    "orientationRate": {"z": _r3([model.orientationRate.z[0]] if len(model.orientationRate.z) else [])},
    # 純視覺前車（近距離警示、3D 畫面）：opview 讀 leadsV3[i] 的 prob / x[0] / y[0]
    "leadsV3": [{"prob": round(lead.prob, 3), "x": _r3(lead.x), "y": _r3(lead.y)} for lead in model.leadsV3],
  }
```
- **opview 之後若要用 modelV2 其他欄位，comma 端要一起加**。這是最常漏的地方。
- 舊 comma 沒有 `orientationRate` 時，opview 改用方向盤角度推算本車轉向，功能照常、只是較不準。

### 5.2 其他 service 只送需要的欄位（C2、D4）

opview 讀的欄位（對照 `lib/selfdrive/ui/ui_state.dart` 的 `apply*`）。webrtcd 用表格 + `compact_fields()` 取欄位，欄位不存在的分支自動略過：

| service（opview 端名稱） | 欄位 | opview 用途 |
|---|---|---|
| carState | `vEgo` `aEgo` `steeringAngleDeg` `leftBlinker` `rightBlinker` `leftBlindspot` `rightBlindspot` `gearShifter` `standstill` `gasPressed` `vEgoCluster` `vCruiseCluster` `cruiseState.enabled` | 車速、方向燈、盲點、P 檔判斷、起步提醒、Auto Hold 按鈕 |
| selfdriveState | `enabled` `experimentalMode` `alertText1` `alertText2` `alertSize` `alertStatus` `state` `personality` | 啟用狀態、警示、實驗模式、跟車個性 |
| controlsState | `vCruiseDEPRECATED` | 舊分支的設定速度（沒有 vCruiseCluster 時） |
| radarState | `leadOne`、`leadTwo` 各取 `status` `present` `dRel` `yRel` `vRel` `vLead` `aLeadK` `modelProb` `radar` | 前車框、車距、3D 畫面前車、起步提醒 |
| longitudinalPlan | `allowThrottle` | 油門允許狀態 |
| deviceState | `deviceType` `started` `memoryUsagePercent` `cpuUsagePercent` `maxTempC` | 相機內參選擇、橫向 HUD 裝置狀態 |
| liveCalibration | `calStatus` `rpyCalib` `wideFromDeviceEuler` `height` | 投影校正 |
| roadCameraState | `sensor` | 相機內參（ar0231 / ox03c10 / os04c10） |
| modelV2 | 見 5.1 | — |

注意事項：
- **前車有沒有**：dragonpilot 舊 cereal 叫 `status`，openpilot / sunnypilot 新版改名 `present`（同 @11）。兩個都要列；只列 `status` 時，新版分支 opview 會判定「沒有前車」，鎖定框與車距都不見（2026-11-13 踩過）。
- enum 一律送名稱字串（`'drive'`、`'calibrated'`），與 `to_dict()` 相同。
- 實測 JSON 大小：
  - longitudinalPlan 2.0 KB → 約 0.05 KB
  - carState 1.6 KB → 約 0.3 KB
  - controlsState 1.6 KB → 約 0.05 KB
  - radarState 1.0 KB → 約 0.3 KB

### 5.3 每個 service 最多約 33 Hz（C3）

opview 只在 modelV2（20 Hz）到達時重畫，carState、controlsState 這類 100 Hz 的 service 多送也看不到。每個 service 送出間隔至少 30 ms（`OPVIEW_MIN_SEND_INTERVAL = 0.03`）。20 Hz 以下的 service 不受影響。

### 5.4 資料通道壅塞處理（C4）

data channel 是可靠、有序的，送出佇列沒有上限。網路（例如 iPhone 熱點）或 comma CPU 跟不上時，舊訊息越積越多、照順序晚到。處理方式是壅塞時這一輪不送；SubMaster 只留最新值，恢復後送的就是最新資料。

| 系列 | 判斷方式 |
|---|---|
| dragonpilot（aiortc） | `ch.bufferedAmount > 256 KB` 時這一輪不送 |
| sunnypilot（libdatachannel） | **只能看 `send()` 的回傳值**：False = 進了緩衝佇列，之後暫停 0.2 秒（`OPVIEW_BACKOFF_S`） |

> ⚠️ **libdatachannel 版絕對不要呼叫 `buffered_amount()`**：實車 rlog 顯示呼叫後 webrtcd 事件迴圈卡死（連線後 CPU 不再增加、資料 0 筆、影像只有 1 張），約 12 秒後 SIGSEGV（exitCode -11）。上游 webrtcd / teleoprtc 也只用 `is_open()` 與 `send()`。

壅塞開始與恢復各記一行 warning（恢復時寫出丟了幾筆），方便從 log 判斷網路問題。

---

## 6. 附加欄位（comma 端自己組，不是 cereal 原有）

舊版 opview 會忽略不認得的欄位；comma 端沒附時，opview 有各自的退路（見第 2 節表）。

### 6.1 `radarState.opviewTracks`：精簡雷達點（D1）

- **用途**：讓手機的相機車種辨識目標對到雷達點，40 m 內的位置改用雷達量到的距離 / 橫向。
- **格式**：`"opviewTracks": [[trackId, dRel, yRel, vRel], ...]`
  - 小數 1 位，`yRel` 左正（opview 自己取負號）
  - 只送前方 `0 < dRel ≤ 45 m` 的點（opview 要求 40 m 內準確，多 5 m 給配對容錯）
- **頻率**：10 Hz。radarState 20 Hz，隔一筆附一次；沒附的那筆 opview 保留上一次的點。超過 0.5 秒沒收到新軌跡就送空陣列。
- **來源 service**：`radarTracks`（openpilot 新版）或 `liveTracks`（dragonpilot 舊 cereal），哪個在 `SERVICE_LIST` 就用哪個，`conflate=True`。兩個都沒有的分支不附。
- **measured 過濾的坑**：
  - 只送 `measured` 的點，**但整筆沒有任何 measured 時不要過濾**。
  - 原因：Candy0707/opendbc 的 Toyota 雷達程式不設 measured，新版 opendbc 還把 measured 移進 deprecated 群組，直接讀會 AttributeError。這些點本身已經用 VALID / 分數 > 50 篩過。
  - 只用 measured 過濾的話一個點都送不出去（v2.0.10 修正）。sp 參考版有這個退路，**dp 參考版目前沒有（`if p.measured`），移植時請用 sp 的寫法**：
  ```python
  flags = [_opview_measured(p) for p in pts]   # 讀不到 → None
  use_meas = sum(1 for f in flags if f) > 0
  points = [[int(p.trackId), round(p.dRel, 1), round(p.yRel, 1), round(p.vRel, 1)]
            for p, f in zip(pts, flags) if (f or not use_meas) and 0.0 < p.dRel <= 45.0]
  ```
- **診斷**：每秒附一次 `"opviewTracksSrc": {"src", "rx", "raw", "meas", "age", "err"?}`。opview log 每 60 秒列出「雷達點（60 秒）：收到 N 次，平均 x 點…｜comma 端：來源 radarTracks、每秒收到 n 筆…」，看得出 comma 端有沒有收到軌跡。
- **頻寬**：實測 TSS2 每筆約 7 點、≤ 0.25 KB，≤ 20 kbps（影像的 0.4%）。

### 6.2 `deviceState.opviewEgpu`（D3）

- **格式**：`{"present", "active", "loading", "compiled"}`，全部是 bool；Params 每 1 秒最多讀一次。
- **sunnypilot（chestnut）**：
  - `present` = `selfdrive.modeld.helpers.chestnut_present()`
  - `loading` = `ChestnutLoading`
  - `active` = `ChestnutActive`
  - `compiled` 固定 True
- **dragonpilot**：依 dp 的大模型參數，見 dp 參考檔 `OpviewEgpuReader`。
- **參數不存在**：一律視為 False，不能丟例外。
- `memoryUsagePercent` / `cpuUsagePercent` / `maxTempC` 是 deviceState 原有欄位，加進 5.2 的欄位表就好。

### 6.3 `carState.opviewAutoHold`（D5，豐田 Auto Hold）

- **格式**：`{"available", "paused", "holding"}`，從 Params `OpviewAutoHoldState` 讀（bit0 可用、bit1 已暫停、bit2 保持中），每 0.2 秒最多讀一次。
- **card.py 端**：
  - 寫入 `OpviewAutoHoldState`，只在變化時寫。
  - 讀 `OpviewAutoHoldPaused`，在每次 `CI.apply` 前把 carcontroller 的 brake hold 狀態機歸零，不修改 opendbc。
  - 暫停中車速超過 30 km/h 自動恢復。
  - 完整規格見 `AUTO_HOLD_BUTTON_zh-TW.md`。
- **params_keys.h**：
  ```
  {"OpviewAutoHoldPaused", {CLEAR_ON_MANAGER_START | CLEAR_ON_ONROAD_TRANSITION, BOOL, "0"}},
  {"OpviewAutoHoldState",  {CLEAR_ON_MANAGER_START | CLEAR_ON_ONROAD_TRANSITION | CLEAR_ON_OFFROAD_TRANSITION, INT, "0"}},
  ```

---

## 7. :5088 設定服務（E1–E3）

opview 的車型讀寫、實驗模式按鈕、Auto Hold 按鈕走 `http://<comma>:5088`。dp 是 dashy `serverd`（原生就有前三個端點）；sp 沒有 dashy，用 `opviewd.py`（manager 在 `OpviewEnabled` 時啟動，offroad 也跑）。

| 方法 | 路徑 | 請求 | 回應 |
|---|---|---|---|
| GET | `/api/init` | — | sp：`{"branch": "sp", "opview": true, "isOffroad": bool}`；dp：dashy 原生（含 `dp_dev_dashy` 等） |
| GET | `/api/models` | — | `{"model_list": {品牌: [車型, …]}, "selected_model": "<車型>" \| "", "apply_hint"?: "..."}` |
| POST | `/api/models/select` | `{"selected_model": "<車型>" \| "[AUTO]" \| ""}` | 200；`[AUTO]` 或空字串 = 清除（自動偵測） |
| GET | `/api/experimental_mode` | — | `{"experimental_mode": bool, "available": bool, "confirmed": bool}` |
| POST | `/api/experimental_mode` | `{"enabled": bool}` | 200 `{"experimental_mode": bool}`（寫入後實際值）；400 / 403 / 409 `{"error": "<原因>"}` |
| GET | `/api/auto_hold` | — | `{"paused": bool, "available": bool, "holding": bool}` |
| POST | `/api/auto_hold` | `{"paused": bool}` | 200 同上；400 / 409 `{"error": "<原因>"}` |

- **分支判斷**：opview 以 `/api/init` 的 `branch == "sp"` 判斷是 sunnypilot，「OP 設定」按鈕就改開 sunnylink 網頁，而不是 :5088 網頁。所以 sp 的 `/api/init` **刻意不帶** `dp_dev_dashy`。
- **sp 車型寫入**：寫 `CarPlatformBundle`（`{**car_list[name], "name": name}`），與設定 → 車輛 → 車型選擇相同，下次發動生效。
- **實驗模式寫入條件**：要對照目標分支的 toggles / ui_state / selfdrived，確認實驗模式可用。細節見 `COMMA_EXPERIMENTAL_ENDPOINT_zh-TW.md`。
- **錯誤訊息**：回應的 `error` 字串 opview 會直接顯示給使用者，請寫中文。

---

## 8. 其他

### 8.1 webrtcd 記憶體回收（G1，sp 系選用）

webrtcd 有多條執行緒（HTTP、asyncio、libdatachannel），glibc 預設最多開「CPU 核心數 × 8」個 malloc arena，RSS 只增不減。mici 空閒記憶體常態約 20 MB 時，曾因此引起 commIssue。做法：
1. `main()` 最前面（建立其他執行緒之前）`mallopt(M_ARENA_MAX, 2)`。
2. 沒有任何 session 後 1 秒，`gc.collect()` + `malloc_trim(0)`，並記錄 RSS 前後。

非 glibc 時兩者都不做事。

### 8.2 隱私模式（G2，sp 系選用）

`PrivacyMode` 開啟時，webrtcd 拒絕 `driver` 鏡頭（403）。opview 只看道路鏡頭，不受影響。

### 8.3 不要做的事

- 不要改模型推論、radard、MPC、控制、CAN 來配合 opview。opview 只讀資料；寫入只有 :5088 的三個端點。
- 不要讓 opview 相容層影響 sunnylink / athena 的 livestream（localhost 來的請求一律走上游路徑）。
- 不要用 `to_dict()` 整筆送 modelV2 給 opview。
- libdatachannel 版不要呼叫 `buffered_amount()`（5.4）。

---

## 9. 兩系差異速查

| 項目 | dragonpilot（dp0111pre 等） | sunnypilot / upstream 新版（openpilot-test 等） |
|---|---|---|
| webrtcd 底層 | aiortc + aiohttp | libdatachannel + ThreadingHTTPServer |
| 監聽 | 原生 `0.0.0.0:5001` | 上游 `127.0.0.1` → 改 `0.0.0.0` + `OpviewEnabled` 擋區網 |
| 請求格式 | 原生 `initCamera` | 上游 `cameras` + `enabled` → 轉換層 |
| session 逾時 | 無 | 上游 300 秒 → opview 不逾時 |
| 開關參數 | `dp_dev_opview` | `OpviewEnabled` |
| :5088 | dashy `serverd`（always_run） | 自寫 `opviewd`（OpviewEnabled 時） |
| 道路鏡頭 encode service | `livestreamRoadEncodeData` | `livestreamNarrowRoadEncodeData` |
| service 名稱 | 舊名稱（liveCalibration…） | 可能已改名 → 別名轉換 |
| 前車欄位 | `status` | `present` |
| 雷達軌跡 service | `liveTracks` 或 `radarTracks` | `radarTracks` |
| 壅塞判斷 | `bufferedAmount` | `send()` 回傳值（禁止 `buffered_amount()`） |
| 丟包率 | `getStats()` | receiver report `fraction_lost` |
| comma 3（tici）串流尺寸 | 上限 1440 寬 | 原尺寸（建議改成 dp 做法） |

---

## 10. 驗證清單

comma 端（SSH）：
```bash
# 1. 開關
cat /data/params/d/OpviewEnabled        # 或 dp_dev_opview，要是 1
# 2. 程序（行車中 / 或 notcar）
ps aux | grep -E "webrtcd|encoderd --stream|opviewd|serverd" | grep -v grep
# 3. 區網探索（從手機同網段的電腦）
curl -s "http://<comma IP>:5001/schema?services=carState" | head -c 200     # 200，含 carState
# 4. 開關關閉時區網要被擋
curl -s -o /dev/null -w "%{http_code}\n" "http://<comma IP>:5001/schema?services=carState"   # 403
# 5. :5088
curl -s http://<comma IP>:5088/api/init
curl -s http://<comma IP>:5088/api/experimental_mode
# 6. 語法
python -m py_compile system/webrtc/webrtcd.py
```
- sp 參考分支有 `openpilot/system/webrtc/tests/test_opview.py`（請求轉換、別名、tdx、bridge_services_in 403 等）。移植後一併移植測試並執行。

opview 端（App → 分享 log）：

| log 內容 | 代表 |
|---|---|
| `camera switch → wideRoad (same connection)` | B3 正常 |
| `前車資料（60 秒）：radarState N 筆，有 leadOne …，欄位 present/status` | 欄位 `無（看不出有沒有前車）` = 5.2 前車欄位漏了 |
| `雷達點（60 秒）：沒收到（comma 端 webrtcd 未更新）` | 6.1 沒做 |
| `雷達點（60 秒）：…來源 無（找不到 radarTracks / liveTracks）` | 分支沒有雷達軌跡 service |
| `雷達點 … measured 0`、平均 0 點 | measured 退路沒做（6.1） |
| `data lag …ms` 一直出現 | 5.4 壅塞處理或 5.1 精簡沒做，或網路太差 |
| 「comma 端 webrtcd 可能未更新」 | 3.3 請求格式 / service 名稱不認得 |
| 橫向 HUD MEM / CPU / TEMP 顯示「--」 | 6.2 沒做 |

實車：
- 熱點下開 10 分鐘以上，影像不卡、車速不落後。
- 停車時 opview 車速歸零的延遲要在 1 秒內。
- 實驗模式低速切廣角正常。

---

## 11. 頻寬與負載參考（實測 / 估算）

| 項目 | 數值 |
|---|---|
| 影像 | 動態 0.5 / 1.5 / 5 Mbps（720p H.264） |
| modelV2 | 31 KB → 5.6 KB／筆，20 Hz：5 → 0.9 Mbps |
| 雷達點 | ≤ 0.25 KB／筆，10 Hz：≤ 20 kbps |
| 其他 service 精簡後 | 合計約 0.1 Mbps 以下 |
| comma 端額外 CPU | 精簡後主要是 json.dumps；縮放由 v4l 硬體做 |

---

## 12. 版本紀錄

- v2.0.14（2026-11-24）：首版。內容整理自：
  - opview v2.0.9–v2.0.13 期間的 comma 端修改：openpilot-test、openpilot-sptest、openpilot-dp0111pre 的 webrtcd，以及 openpilot-test 的 encoderd、loggerd.h、process_config、selfdrived、opviewd、card.py。
  - opview 端的讀取程式（`ui_state.dart` `apply*`、`webrtcd_api.dart`、`connection_manager.dart`）。
- opview 之後若新增 comma 端需要的欄位或端點，**請同步更新本文件第 2、5、6、7 節與 `docs/comma_reference/`**。
