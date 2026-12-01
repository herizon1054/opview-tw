# 尋找愛車（2026-12-02）

## 功能
- 主畫面新增「尋找愛車」按鈕：直向在車型卡片下方獨立一整排；橫向和其他按鈕同一排（五顆，位於「離開程式」前）。
- 車輛**打 P 檔**時，opview 用**手機 GPS** 自動記錄停車位置（只保留最新一筆，存手機本機，App / 手機重開仍在）。
- 點「尋找愛車」→ 直接開 Google Maps，在記錄的座標**標點**（不自動導航，要導航可在 Google Maps 按「路線」）；同時跳出提示「停車位置記錄於 今天 22:05（誤差約 8 公尺）」。
- 按鈕下方小字顯示狀態：`今天 22:05 記錄` / `記錄位置中…` / `記錄失敗，沿用 12/01 22:05` / `尚未記錄（P 檔自動記錄）`。

## 觸發條件
- `carState.gearShifter` 由 **P 以外的已知檔位**（D / R / N / S …）變成 `park` 時記錄一次。
- 剛連上 comma 時檔位是 `unknown`，若一開始就在 P **不算**（避免每次開 App 都覆蓋）。
- 持續在 P 不重複記錄；記錄進行中再收到 P 事件會略過。

## 定位方式
1. `Geolocator.getCurrentPosition`（高精度，最多等 20 秒）。
2. 失敗時（例如室內停車場收不到衛星）改用系統最後已知位置，限 2 分鐘內。
3. 都拿不到 → 記錄失敗，保留上一筆。
- 權限沿用 App 原有的位置權限（停車場查詢已在用），未授權時會要求一次。
- 座標不寫進 log，log 只記成功 / 失敗與誤差。

## 限制（刻意的取捨）
- **檔位只有 opview 畫面串流中才收得到**：主畫面不建立 WebRTC，所以要在 opview 畫面（或 App 在背景、串流未斷）時打 P 檔才會記錄。
- 用的是**手機** GPS，不是 comma 的 GPS（webrtcd 目前沒有送 GPS 給 opview）。手機在車上，兩者位置一致。
- comma 端**不需要任何修改**。

## 修改檔案
| 檔案 | 內容 |
|---|---|
| `lib/services/parked_car.dart`（新增） | 停車位置記錄 / 讀取 / 開 Google Maps 標點（`/maps/search/?api=1&query=lat,lon`） |
| `lib/selfdrive/ui/ui_state.dart` | 新增 `parkEvents`（打 P 檔事件） |
| `lib/app.dart` | 訂閱 `parkEvents` → 記錄位置 |
| `lib/selfdrive/ui/home/home_page.dart` | 「尋找愛車」按鈕（直向獨立一排；橫向併入同一排五顆） |
| `test/parked_car_test.dart`（新增） | P 檔事件、座標存取、Google Maps 網址測試 |
| `test/home_page_test.dart` | 主畫面按鈕數更新 |
