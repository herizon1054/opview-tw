# R8 地方政府介接與查證

本版新增新北市與新竹市地方政府路外資料，其他縣市維持既有 TDX 介面，沒有宣稱已串接全臺各地方政府。

| 縣市 | 地方路外位置 | 地方剩餘汽車位 | 本次實網驗證 |
|---|---|---|---|
| 新北市 | 已加入；TWD97 轉經緯度 | 已實作公有場站空位，按原始 ID 配對 | 位置成功解析 1,291 個有效汽車場地；空位端點回傳 HTML Request Rejected，未完成實網空位成功驗證 |
| 新竹市 | 已加入，與 TDX 清單合併 | 已加入，使用來源 UPDATETIME | 回應 55 筆；51 筆符合汽車場地及座標條件，動態解析 55 個 ID |

資料筆數是本次回應快照，可能增減。可解析位置不等於全部都有空位資訊；新北靜態清單包含公私有場地，動態只涵蓋來源提供的場站。

## 正式來源

新北靜態說明：
https://data.ntpc.gov.tw/datasets/B1464EF0-9C7C-4A6F-ABF7-6BDF32847E68

新北完整靜態 CSV：
https://data.ntpc.gov.tw/api/datasets/B1464EF0-9C7C-4A6F-ABF7-6BDF32847E68/csv/file

新北動態說明：
https://data.ntpc.gov.tw/datasets/e09b35a5-a738-48cc-b0f5-570b67ad9c78

新北完整動態 CSV：
https://data.ntpc.gov.tw/api/datasets/e09b35a5-a738-48cc-b0f5-570b67ad9c78/csv/file

官方開發指引：
https://data.ntpc.gov.tw/applications

新竹說明及實際連結：
https://data.gov.tw/dataset/129136
https://hispark.hccg.gov.tw/OpenData/GetParkInfo

授權：政府資料開放授權條款第 1 版 https://data.gov.tw/license 。App 顯示每個場地的資料來源；資料合併、座標轉換與篩選不表示政府機關背書。

## 時間與例外值

- 新北官方說明每 3 分鐘更新，但 CSV 只有 ID 與 AVAILABLECAR，沒有逐場來源時間。因此顯示「回報 N 位*」、取得時間及「未附來源時間」提醒，不把下載時間偽裝成來源更新時間。取得後超過 5 分鐘不再顯示該數字。
- 新北 -9 及其他負值是無資料，不是 0。0 才顯示回報 0 位。
- 新竹使用 FREEQUANTITY 汽車位，不混入機車或特殊格位；不帶時區的 UPDATETIME 按臺灣 UTC+8 解讀，超過 5 分鐘顯示資料過期。原始負值或大於總車位的數字不視為確定空位。
- 實際新北靜態清單含重複 ID：名稱與座標相同者合併，衝突 ID 排除，避免串錯車位；動態重複 ID 但數字衝突也排除。
- TWD97 座標以 EPSG:3826 反算；混用經緯度與平面座標、缺座標、純機車場地均排除。
- 地方與 TDX 重複場地採「同縣市、名稱相同（僅空白及台／臺正規化）、相距 80 公尺內」保守去重，保留地方 ID。名稱不同的不強行合併，因此仍可能有少量重複。

## 其他縣市

本次搜尋也檢視嘉義市、新竹縣及其他未有 TDX 動態資料的縣市。嘉義市有公開停車查詢服務的線索，但未確認可穩定使用且能可靠按 ID、座標配對的官方資料介面，因此沒有臆造 API 或以第三方空位代替官方資料。其他未查證的地方來源也不列為已接入，仍沿用先前 TDX 支援清單。

## 測試範圍

44 項純 Dart 核心檢查通過。增加地方資料解析、重複 ID、負值、時間、座標轉換、HTTP 200 拒絕頁、來源失敗互不抹除結果、取消、快取遷移與金鑰隔離檢查。TWD97 測試點與獨立 PROJ EPSG:3826 → EPSG:4326 結果相符。實際新北靜態與新竹回應另完成解析驗證。

未用真實 TDX 帳戶端到端驗證，未完成 Flutter Widget 測試及 APK/iOS 編譯；新北動態受來源拒絕仍需實機網路驗證，程式不繞過來源限制。

## 2026-11-17 補充：臺中市政府路外資料

TDX 臺中「路外位置」回空資料，但「路外空位」有資料，因此加入臺中市政府來源補位置。

| 項目 | 內容 |
|---|---|
| 資料集 | data.gov.tw 83931「臺中市路外剩餘車位」 https://data.gov.tw/dataset/83931 |
| 端點 | https://motoretag.taichung.gov.tw/DataAPI/api/ParkingAPIV2/Opendata （送 `Accept: application/json`） |
| 端點性質 | 市府 API 說明頁標示為「取得停車場靜態資訊(Opendata)」 |
| 欄位 | ID、SeqNo、Position、Lng、Lat、AvailableCarRGB（汽車滿車率燈號）、TotalCar 等；**沒有剩餘格數與來源時間** |
| 場地 ID | `local:tcg:<ID>`；ID 空白時改用 SeqNo |

查詢流程（每次手動查詢最多多 1 筆 TDX 請求，已計入每分鐘 5 筆節流）：

1. 位置：市府 Opendata，與 TDX 清單以既有規則合併（同名且 80 公尺內才去重）。
2. 空位：先抓市府燈號；再用原始 ID 向 TDX `OffStreet/ParkingAvailability/City/Taichung` 查 `CarParkID`。對得上而且 TDX 資料未過期的場地改顯示 TDX 格數（有來源時間）；對不上、過期或 TDX 失敗時顯示市府燈號。
3. 燈號顯示「燈號 有位*／將滿*／已滿*」，以取得時間判斷 5 分鐘內有效；無法辨識的顏色（灰、黑、白、純數字代碼）一律顯示「無空位資料」，不猜測。
4. 純機車場（TotalCar = 0）排除；欄位缺 TotalCar 時保留。經緯度對調或改提供 TWD97 時會自動修正，超出臺灣範圍的點排除。

**未驗證事項（需實機確認）**：本機環境無法連線市府網站，以下依官方說明撰寫、未實際取得回應：

- 回應外層是陣列或包一層物件（兩者都已支援）。
- AvailableCarRGB 的實際格式（已支援 #RRGGBB、#RGB、rgb(r,g,b)、r,g,b、green/red/yellow 及中文顏色名稱）。到「設定 → 停車端點測試」看「臺中市 地方空位」一列，會顯示可辨識燈號筆數與一個樣本值；若可辨識 0 筆，請把樣本值回報以調整解析。
- 市府 ID 是否等於 TDX CarParkID。若不相同，空位只會顯示燈號，不會出錯。

市府另有 `api/ParkingListAPIV2?id={id}`（說明頁標示「取得多個停車場動態剩餘格位數」），但回應格式查不到公開文件，本版沒有使用。
