# 右上角實驗模式符號跟著 OSM 判定（2026-12-18）

> **2026-12-29 更新：手機控制 E2E 已移除。** E2E 改由 comma 端自己判斷（dp1.0_crazy「動態 E2E（OSM）」，`dragonpilot/selfdrive/osm_mapd/`），
> opview 不再呼叫 `/api/opview/exp_command`，comma 端也沒有這個端點。opview 只留前方號誌／測速的距離與語音提示。以下保留作歷史紀錄。

## 需求
動態E2E模式-OSM判定要 comma 切實驗模式（E2E）時，opview 道路畫面右上角出現實驗模式符號；交回 comma 判斷就消失。
不改 comma 分支。

## 判斷方式
- 只看 opview 自己的判定：`OsmExpService` 目前送給 comma 的指令是 `'blended'`（E2E），而且 comma 沒有拒收
  （`OsmExpState.wantsE2E` = 判定執行中 && mode == 'blended' && commaOk != false）。
  - comma 拒收（分支不支援 `/api/opview/exp_command`、連不到 comma）時 comma 不會切，符號不亮。
  - 還沒收到 comma 回應的第一次送出就先亮（指令每 0.5 秒送一次，失敗下一次就會熄）。
- `AugmentedRoadView` 監聽 `OsmExpService.state`，寫入 `UIState.osmE2E`；離開 opview 畫面時清成 false。
- 符號條件 `UIState.e2eBadge = osmE2E`：只看 OSM 判定。實驗模式開關已取消，不再依 `selfdriveState.experimentalMode` 顯示。
- 注意：這是「opview 要求切」，不是 comma 回報「已經切了」；comma 端還有 AEM 等自己的判斷，opview 看不到。

## 修改內容
- `UIState`：新增 `osmE2E`、`e2eBadge`。
- `OsmExpState`：新增 `wantsE2E`。
- 實驗模式圖示（`ExperimentalBadge`）、儀表介面（cluster_hud）、專業除錯模式 sunnypilot HUD 的實驗模式鈕改看 `e2eBadge`。
- 直向圖示由「道路畫面左側中上」移到**右上角**，和上方跑馬燈警示列同一列（垂直置中對齊）。
  符號亮著時警示列畫到符號左邊就停（右側讓出符號寬 + 8 dp），不覆蓋符號，符號也不往下排；符號沒亮時警示列照舊全寬。
  車輛資訊框、起步提醒圈排在符號下方；橫向位置不變（右上角，橫向警示列置中且最寬 70%，碰不到符號）。
- 順手修正 `tdx_marquee.dart`：醒目樣式（碰撞、巡航解除、Auto Hold、車速驟降）邊框 2 dp，原本寬度只扣 2 dp，
  文字捲動時會溢出 2 dp；改成扣左右兩邊實際邊框寬。
- 「號誌 85 m」（OSM 判定標籤）直向維持原本左側中上位置，橫向仍在圖示下方。
- 語音助理回報的 `experimental_mode` 改看 `e2eBadge`（和右上角符號一致）。

## 其他仍看 comma `selfdriveState.experimentalMode` 的地方（刻意不改）
這兩處照 openpilot 原版、反映 comma 自己的參數，comma 沒有這個欄位或為 false 時就是一般畫法：
- `model_renderer.dart`：舊版 comma（還有 experimentalMode 欄位）在實驗模式時，預測線依模型加速度著色。新版 upstream 沒有這個欄位，走另一套畫法。
- `connection_manager.dart`：實驗模式時低速切廣角鏡頭（同 openpilot augmented_road_view.py）。OSM 判定切 E2E 時不會切廣角。

## 測試
`flutter analyze` 無問題；`flutter test --exclude-tags golden` 757 項全過（原 751 + 新增 6：直向警示列停在符號左邊 / 沒亮時全寬、直向右上角位置、
OSM 判定出現 / 消失（直向、橫向，開關開著也不亮）、UIState.e2eBadge、OsmExpState.wantsE2E）。golden 截圖沒有開實驗模式，不受影響。
