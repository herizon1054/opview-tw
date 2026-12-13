# opview 介面配色（客製化介面顏色）

2026-11-16 新增。只改 opview，comma 端不需要更新。

## 使用方式

主畫面右上角「版面設定」按鈕（2026-11-16 從顯示設定移到主畫面，原名「介面配色」，2026-12-13 改名），點選色塊立即套用並記住（`SharedPreferences` 鍵 `viewer_palette`）。

「版面設定」裡另外可以選樣式（`viewer_ui_style`，見 `lib/selfdrive/ui/op_look.dart` 的 `OpStyle`）：
- 質感樣式（預設）：設計稿版面，夜間道路主視覺、毛玻璃面板、Outfit 字型（主畫面 `home_page.dart` 的 `QualityHomePage`）
- 簡約樣式：newset 分支的版面，方塊按鈕、純色底（主畫面 `home_page_simple.dart`）
- 樣式會一起換：主畫面、顯示設定、opview 行車畫面的側欄 / 操作列與左上 opview 標誌；儀表卡片、停車區域等資訊面板兩種樣式相同
- 配色兩種樣式共用
主畫面與 opview 畫面都會即時換色，不需要重新連線。

| id | 名稱 | 主色 | 深色底 |
|---|---|---|---|
| `teal` | 青綠（預設） | `#61E3D4` | `#0D151B` |
| `blue` | 海洋藍 | `#6CB8FF` | `#0C1420` |
| `purple` | 星空紫 | `#B79CFF` | `#120F1D` |
| `pink` | 櫻花粉 | `#FF9EC4` | `#1A0F15` |
| `gold` | 香檳金 | `#F2CC7A` | `#17130B` |
| `silver` | 極簡銀 | `#DCE3E8` | `#111416` |
| `black` | 簡約黑 | `#FFFFFF` | `#000000` |
| `candy` | 糖果色（多彩） | `#FF7AB8` 桃紅＋橘 / 薰衣草 / 粉紅 / 奶油 | `#1C1222` 深梅紫 |

「青綠（預設）」的每個值都等於改版前寫死的色碼（`test/ui_palette_test.dart` 逐項檢查），選預設時畫面與改版前相同，golden 截圖不受影響。

## 會跟著換的部分

| 項目 | 位置 | 欄位 |
|---|---|---|
| 車速錶 ENGAGED 色、LIVE、側欄 / 操作列圖示、退出全螢幕鈕 | dashboard_hud、augmented_road_view | `accent` |
| 前車鎖定框（遠 / 近；**20 m 內固定亮紅 `#FF2D2D`，不跟配色**）、彩虹路徑邊線 | model_renderer | `accent` |
| 側欄、直向操作列、LINE 標籤底 | augmented_road_view、portrait_panel | `card` |
| 側欄 / 操作列按鈕、退出全螢幕鈕底 | augmented_road_view | `raised` |
| 儀表卡片、路況卡、停車、車輛資訊、TDX 跑馬燈面板 | `opviewPanel()`、tdx_marquee | `panelFill` / `panelBorder` |
| 狀態徽章、連線資訊、前車標籤底、子母畫面小字底 | dashboard_hud、augmented_road_view、model_renderer、compact_hud | `panel`（各自透明度） |
| 國道資訊分隔線 | freeway_info | `divider`（`panelBorder` 透明度 0x24） |
| 車速錶背景弧 | dashboard_hud `_GaugePainter` | `gaugeTrack` |
| 主畫面標題、車型、按鈕圖示 / 卡片底 | home_page | `home` / `card` |
| 設定頁分組標題、開關、預設按鈕（Material 主題 primary） | app.dart `_theme()` | `accent` |

## 刻意不換的部分（顏色本身有意義）

警示列（紅 / 黃 / 藍）、方向燈、盲點、近距離警示、AUTO HOLD 紅綠、LINE 綠、TDX 壅塞分級（含順暢色 `tdxSmoothColor` 固定為原本的 `#61E3D4`）、
紅綠燈與起步提示、實驗模式琥珀色與實驗模式路徑、openpilot 啟用狀態邊框（綠 / 灰 / 藍）、彩虹模式、原版介面（`hud_renderer` 的 openpilot 原色）、停車「有空位」的 tealAccent。

## 與改版前的差異（刻意）

- Material 主題的 `primary` 原本是 Material 3 深色預設（Material 預設的淡紫色系），現在改為介面主色。
  因此設定頁的分組標題、開關、對話框按鈕在預設配色下會從淡紫變成青綠。這是唯一一處預設外觀有變的地方。

## 實作

- `lib/selfdrive/ui/ui_palette.dart`（新檔）：`OpPalette`、`opPalettes`、`opPaletteById()`、`UiPalette.current` / `version` / `apply()`
- 原本的常數改為 getter，名稱不變：`dashboardTeal`、`opviewPanelFill`、`opviewPanelBorder`（dashboard_hud）、`_teal`、`_card`（home_page）。
  `opviewPanel({Color? border})` 預設邊框改為執行時取用。用到這些顏色的 `const` 運算式都已拿掉 `const`。
- 換色後的重畫：
  - `app.dart`：`_settingsChanged()` 看到 `UiPalette.version` 改變就 `setState`，MaterialApp 重建主題與主畫面。
  - `ThrottledHud`：`UiPalette.version` 改變就丟掉快取重畫（直向資訊區、儀表卡片）。
  - `_GaugePainter`：`shouldRepaint` 加比對背景弧顏色。
  - `ModelRendererPainter`：模型資料每幀更新時重畫，自然套用新色。

## 修改檔案

- `lib/selfdrive/ui/ui_palette.dart`（新）
- `lib/services/viewer_settings.dart`：`palette`、`setPalette()`、載入時套用
- `lib/app.dart`：`_theme()`、換色重建
- `lib/selfdrive/ui/settings/palette_picker.dart`（新）：`showPalettePicker()`、`PaletteChip`、說明文字
- `lib/selfdrive/ui/home/home_page.dart`、`home_page_simple.dart`：標題列右側「版面設定」按鈕（`palette_picker.dart` 的 `showLayoutPicker`）
- `lib/selfdrive/ui/settings/viewer_settings_dialog.dart`：移除「介面配色」（已移到主畫面）
- `lib/selfdrive/ui/onroad/throttled_hud.dart`
- `lib/selfdrive/ui/onroad/dashboard_hud.dart`
- `lib/selfdrive/ui/onroad/augmented_road_view.dart`
- `lib/selfdrive/ui/onroad/model_renderer.dart`
- `lib/selfdrive/ui/onroad/portrait_panel.dart`
- `lib/selfdrive/ui/onroad/tdx_marquee.dart`
- `lib/selfdrive/ui/onroad/compact_hud.dart`
- `lib/selfdrive/ui/onroad/freeway_info.dart`
- `test/ui_palette_test.dart`（新）

## 新增配色

在 `opPalettes` 加一筆 `OpPalette` 即可，設定頁自動列出。建議：
- `accent` 在黑底上要夠亮（車速、圖示要看得清楚），避免接近警示紅 / 黃與 AUTO HOLD 綠。
- `card` / `raised` / `panel` 用同色系的深色（亮度約 5–15%），`panelFill` 透明度維持 `0xDC`、`panelBorder` 維持 `0x33`。

## 前車鎖定框 20 m 亮紅

`model_renderer.dart`：`ModelRendererPainter.leadBoxColor(distance)` — 前車距離（leadOne dRel）低於 `leadBoxRedDistance`（20 m）時
遠距離括號框、十字線、近距離方框（邊框、半透明底、四角）都改用 `leadBoxRed`（`#FF2D2D`），否則用介面主色。
標籤底色規則不變（本車比前車快 20 km/h 以上時系統紅）。

## 變更紀錄

- 2026-11-16：新增介面配色（6 種）。
- 2026-11-16 b：配色選擇從顯示設定移到主畫面按鈕；前車鎖定框 20 m 內亮紅色。
- 2026-11-16 c：新增「簡約黑」（純黑底、白色主色）。
- 2026-11-16 e：新增「糖果色」多彩配色（參考 jelly bean 配色）。

## 多彩配色（糖果色）

`OpPalette` 兩個可選欄位，單色配色不用填（`null`），行為與之前相同：

- `multiColors`：側欄、直向操作列、主畫面三顆按鈕的圖示依序輪流用這些顏色（`multi(i)`；實驗模式按鈕開啟時仍為琥珀色）。
  配色選擇與主畫面「介面配色」按鈕上的色點會把全部顏色排出來（`swatch`）。
- `homeBg`：主畫面背景（沒填 = 純黑）。多彩配色的主畫面卡片 / 按鈕底色另用 `homeTile(i)`：該糖果色約 30% 染在 `card` 上；標題 opview 每個字母輪流用糖果色。
- `pathColors`：行駛路徑近 → 中 → 遠三色漸層（`pathGradient`）；沒填就用單色 `path`（預設 `0x2CD4C3`）。透明度近 50% → 遠 5%（一般、彩虹相同）。

糖果色：主色桃紅 `#FF7AB8`（車速、LIVE、鎖定框、ENGAGED）、主畫面標題橘 `#FFB23F`、
按鈕圖示輪流 粉 `#FA7AC3` / 珊瑚 `#F37181` / 薰衣草 `#B491FA` / 青 `#90E8EC` / 鵝黃 `#FAF28C`（2026-12-13 依主畫面設計稿）、
路徑 桃紅 → 薰衣草 → 橘、深梅紫底 `#1C1222`、薰衣草面板邊框。
主畫面較淡：背景 `#2A1D33`，車型卡片染薰衣草，四顆按鈕依序染桃紅 / 橘 / 粉紅 / 奶油，標題 o-p-v-i-e-w 每字一色。行車畫面維持深底（夜間不刺眼）。原圖的顏色都調亮一階，在黑底與陽光下比較清楚。
- 2026-11-16 f：糖果色主畫面改淡、更繽紛（淡梅紫底、卡片 / 按鈕各染一色、彩色標題）。
- 2026-11-17：預測線（一般 / 彩虹）填色透明度統一為近 50% → 遠 5%；外框只畫左右邊線（不畫尾端封口橫線），邊線近 67% → 尾端 10%。
- 2026-11-17 b：行駛預測線改為與 openpilot 原版相同，不跟介面配色；彩虹只在 openpilot 啟用時顯示。

## 行駛預測線（與 openpilot 原版相同）

依 openpilot `selfdrive/ui/onroad/model_renderer.py` 的 `_draw_path`（已對照 dplcc 分支原始碼），opview 原版介面原本就是這套，現在儀表介面也一樣：

| 狀態 | 顏色 | 透明度（近 → 中 → 遠） |
|---|---|---|
| 允許油門（`longitudinalPlan.allowThrottle`） | `THROTTLE_COLORS` 綠 rgb(13,248,122) → rgb(114,255,92) | 40% → 35% → 0% |
| 不允許油門（收油門） | `NO_THROTTLE_COLORS` 白灰 rgb(242,242,242) | 40% → 35% → 0% |
| 兩者切換 | 一階濾波 τ = 0.25 s 漸變 | |
| 實驗模式 | 依模型 `acceleration.x`：色相 = clip(60 + a×35, 0, 120)（綠加速 → 黃 → 紅減速）、飽和度 = min(\|a\|×1.5, 1) | 0.4 → 0（畫面高度 37.5%～75%） |

- 原版沒有外框線，所以非彩虹時不畫邊線。
- 彩虹模式只在 openpilot 啟用（`UIStatus.engaged`）時畫；駕駛介入（overriding / preEnabled）或未啟用立即回到原版顏色。彩虹透明度維持近 50% → 遠 5%、邊線 67% → 10%。
- 與 dp 原版的差異（刻意）：dp 的彩虹模式不管啟用與否都畫彩虹；opview 依你的需求只在啟用時畫。
- `OpPalette.path` / `pathColors` / `pathGradient` 保留但不再用於畫面。
- 2026-12-13：主畫面「介面配色」改名「版面設定」，裡面新增樣式選擇：質感樣式（newmain 版面）/ 簡約樣式（newset 版面）。
- 2026-12-13：版面設定視窗的樣式卡只顯示「質感」「簡約」兩個字（系統字體放大時不再被截成「質感…」）；說明文字收進標題列最右側的說明按鈕，視窗內不再直接列出。
