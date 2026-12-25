# 懸浮窗（狙擊鏡）— 2026-12-10

切到導航等其他 App 時，在畫面最上層顯示一顆可拖曳的狙擊鏡，不用切回 opview 也看得到前車、停等與 TDX 路況。

## 畫面

| 狀態 | 狙擊鏡 | 車距（狙擊鏡正下方） |
|---|---|---|
| 未鎖定前車 | 白色，中心一點，沒有小車 | 灰字 `-- m` |
| 已鎖定前車 | 介面主色（跟著「介面配色」）＋白色小車 | 主色字 |
| 車距 < 20 m（寫死） | 紅色 `#E24B4A` | 紅字＋紅框 |

- 小車放大到約狙擊鏡內圈的 75%，十字刻度從外圈延伸到離中心 12/56，**畫在小車上層，會切過車身**。
- TDX 事件標題在車距下方（琥珀色小標籤＋警告三角形），只顯示前方最近一則，最多 4 個字。
- 狙擊鏡旁邊同尺寸的圓（停等 / 起步）：
  - 停車：琥珀「停等中」＋白色 `m:ss`（`formatStandstill`）
  - 前車起步 / 綠燈起步：圖示＋文字顯示 3 秒，外框與文字白綠交替閃爍（每秒前 40% 白）
  - 畫法與道路畫面右上角的起步提醒（`stop_go_overlay.dart` 的 `_circle`、`GreenLightIconPainter`、`LeadDepartIconPainter`）相同，Kotlin 端逐行移植
  - 圓放在狙擊鏡靠螢幕內側那邊（貼右邊時在左、貼左邊時在右）；出現 / 消失時狙擊鏡、車距位置不動

## TDX 標題對照

依序比對（`lib/services/float_window.dart` 的 `tdxFloatTitle`）：

1. 危險物、天候、事故關鍵字（標題或說明含有）：散落物 / 掉落物 → **掉落物**；落石 / 坍方 → **落石**；濃霧 / 強風 / 豪雨 / 颱風 / 天候 / 能見度… → **天氣異常**；淹水 / 積水 → **道路積水**；事故 / 車禍 → **事故**
2. EventType 2 → **施工**；EventType 5 → **道路管制**（施工說明常寫「車道封閉」，要先認成施工）
3. 其他關鍵字：施工 / 工程 → **施工**；管制 → **道路管制**；封閉 / 封路 → **道路封閉**；故障 → **故障車**
4. EventType 1 事故、3 壅塞、4 特殊事件、6 災變；都沒有用 TDX 標題前 4 個字，再沒有為「路況」

資料來源是 `UIState.tdxFloatItems`（= TDX 語音播報用的 `tdxVoiceItems`，路徑前方、近的在前；TDX 關閉或超過 10 秒沒更新為空）。

## 顯示設定 → 當啟動或離開APP時 → 懸浮窗

| 項目 | 預設 | 說明 |
|---|---|---|
| 啟用懸浮窗 | 關 | 開啟時若沒有權限，直接跳到系統「顯示在其他應用程式上層」設定頁 |
| 顯示在其他應用程式上層 | — | 沒有權限時才出現，按一下開系統設定 |
| 大小 | 中 | 小 56 / 中 68 / 大 84 dp（狙擊鏡直徑，旁邊的圓一樣大） |
| 不透明度 | 90% | 30% ～ 100% |
| 停等計時與起步圖示 | 開 | 停等計時**不受**「車輛停等計時」開關影響；起步圖示需開「前車起步偵測」或「綠燈起步偵測」 |
| 顯示 TDX 事件標題 | 開 | 需「TDX 路況顯示」開啟 |

## 運作方式

- **顯示時機**：`MainActivity.onStop`（opview 不在畫面上）且 Dart 端要求（設定開啟、在 opview 畫面，不含主畫面）時顯示；`onStart` 收起。
- **保持連線**：懸浮窗開啟時 `app.dart` 的 `_wantBackground` 一律成立，離開 App 會啟動既有的 `OpviewKeepAliveService`（通知列「opview 背景執行中」），不受「背景執行」開關與聲音提醒影響。
- **資料**：`FloatWindow`（Dart）每 100 ms 從 `UIState` / `StopGoAlerts` 算一次 `FloatState`，有變化才經 `org.dragonpilot.opview/system` 送 `floatState`；閃爍動畫由 Kotlin 自己跑（100 ms）。
- **操作**：拖曳移動、放開貼最近的左右邊（位置存在 `opview_float` SharedPreferences）；點一下回 opview。
- **未連線**：一律白色、`-- m`，不顯示計時、起步與 TDX。

## 修改檔案

| 檔案 | 內容 |
|---|---|
| `android/app/src/main/kotlin/org/dragonpilot/opview/OpviewFloatWindow.kt` | 新增：懸浮窗 View、繪製、拖曳、權限 |
| `android/app/src/main/kotlin/org/dragonpilot/opview/MainActivity.kt` | `onStop` / `onStart` 顯示收起；`floatConfig` / `floatState` / `floatCanDraw` / `floatOpenPermission` |
| `android/app/src/main/AndroidManifest.xml` | `SYSTEM_ALERT_WINDOW` |
| `lib/services/float_window.dart` | 新增：狀態計算、TDX 標題、設定 / 狀態推送、權限 |
| `lib/services/viewer_settings.dart` | `floatWindow` / `floatSize` / `floatOpacity` / `floatStopGo` / `floatTdx` |
| `lib/services/stop_go_alerts.dart` | `standstillSecondsAny`（不看停等計時開關） |
| `lib/selfdrive/ui/ui_state.dart` | `tdxFloatItems` |
| `lib/app.dart` | `_wantBackground` 納入懸浮窗、`_syncFloat`、回前景更新權限 |
| `lib/selfdrive/ui/settings/viewer_settings_dialog.dart` | 「懸浮窗」設定與說明（2026-12-10 設定改版後在「當離開 App 時」子頁）；「背景執行」說明補一行 |
| `test/float_window_test.dart` | 新增：分級、車距、TDX 標題、狀態 |

## 驗證

- 這次在雲端環境沒有 Flutter / Kotlin 編譯器，**未實際編譯**；請先 `flutter analyze` 與 `flutter test test/float_window_test.dart test/viewer_settings_dialog_test.dart test/stop_go_alerts_test.dart`，再 `flutter build apk`。
- 實車檢查：切到 Google Maps → 狙擊鏡出現；前車進 20 m 內轉紅；停車出現計時；前車起步 / 綠燈換圖示 3 秒；拖曳貼邊後旁邊的圓換邊；點一下回 opview 後懸浮窗收起。
