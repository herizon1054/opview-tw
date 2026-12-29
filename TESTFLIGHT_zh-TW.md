# opview 上 TestFlight：風險與步驟

日期：2026-12-29　適用分支：`newmain`

全部步驟用 **Windows、手機、瀏覽器** 就能做，不需要 Mac。編譯、簽章、上傳都在 GitHub 上跑。

先看第 1 節再決定要不要付費。

---

## 1. 付費前先看：哪些地方可能被退件

依據是 Apple 的 App Review Guidelines（2026-12-29 查閱）。TestFlight 對外測試也要符合同一份規則（2.2）。以下是照條文對照程式的判斷，實際結果由 Apple 審核人員決定。

### 1.1 風險高，要你決定

| 項目 | Apple 規則 | 現況 |
|---|---|---|
| **動態E2E模式-OSM判定** | 5.1.5：不可用定位功能自動控制車輛 | 手機用 GPS 判斷路口、彎道、測速照相，再送指令給 comma 切換 E2E，幾乎就是條文寫的情況 |
| **名稱、圖示、原作者授權** | 4.1(c)、5.2.1：不可未經同意使用別人的品牌、名稱、圖示 | 「opview」這個名稱、龍頭圖示、大部分程式都來自原作者 Rick Lan |

**OSM 判定的兩種做法：**

| 做法 | 保留 | 失去 |
|---|---|---|
| **A. TestFlight 版只提示（目前設定）** | 前方號誌、平交道、彎道、測速照相的距離顯示，測速語音 | 自動切 E2E：路口、彎道、測速照相提前減速都不會動作 |
| **B. 保留送指令** | 全部 | 送審很可能因 5.1.5 被退；就算這次通過，之後也可能被下架 |

- 只影響 TestFlight 版。Android 版和自己用 Sideloadly 裝的 IPA 都照舊會送指令。
- 要改成 B：在 GitHub 的 Variables 新增 `IOS_OSM_CONTROL`，值填 `true`。

**原作者授權：** LICENSE 允許非商業的修改與散布，要保留版權聲明，所以免費給人用沒有問題；不能收費。但授權沒有提到名稱與圖示。建議付費前先問 Rick Lan 兩件事，並留下文字回覆：
1. 可不可以用「opview」的名稱與圖示上 TestFlight。
2. 他自己有沒有要上 iOS。

如果不行，換名稱和圖示就能解決，程式不用重寫。

### 1.2 已經改好的

| 項目 | Apple 規則 | 改法 |
|---|---|---|
| 背景播放無聲音訊來保持連線 | 2.5.4：背景服務只能用在原本的用途 | 改成背景持續定位（路況提醒、打 P 檔記錄停車位置）。沒給位置權限時，離開 App 就會斷線 |
| 語音助理把資料送給 Gemini | 5.1.2：送給第三方 AI 前要說明並取得同意 | 第一次開啟會先列出送給誰、送什麼，同意才開 |
| App 裡看不到隱私說明 | 5.1.1 | 「帳號與工具 → 關於 → 隱私說明」 |
| 審核人員沒有 comma，只看得到「尋找 comma」 | 2.1：要能完整審核 | 「帳號與工具 → 關於 → 示範畫面」，用內建資料循環播放 |
| 要求「永遠」定位 | 5.1.1：只要求需要的權限 | 只要求「使用 App 期間」 |
| 缺少上傳必要的宣告 | 上傳檢查 | 補上隱私資訊檔、相機說明文字、iPad 方向 |

### 1.3 還有一些風險

| 項目 | 說明 |
|---|---|
| **背景定位** | 審核人員會看用途是否合理。送審說明要寫清楚，第 6 節有範本 |
| **從手機操作車子** | 自動煞車維持的暫停按鈕、車型設定仍會送指令給 comma。這些是使用者自己按的，不是定位觸發，風險比 OSM 判定低，但 1.4（人身安全）仍可能被問到 |
| **測速照相的超速容許值** | 1.4.4 提到不可鼓勵超速。目前的選項到 +15 km/h，被問到時可以改成只有 0 |
| **審核看不到實車畫面** | 建議錄一段實車影片放在網路上，連結寫進送審說明 |
| **第三方資料** | 5.2.2：TDX、Open-Meteo、OpenStreetMap 都要照各自條款使用。Open-Meteo 免費版只限非商業 |
| **音效來源** | 貓叫聲、提示音的來源沒有記錄在專案裡，請自己確認可以散布 |

Android 版懸浮窗的卡通人物圖片**沒有**包進 iOS 版。

### 1.4 我的看法

用做法 A，並先取得原作者同意，再付費比較合理。最後能不能過仍要看 Apple，99 美元沒有保證。

**付費之前，先找一位有 iPhone 的朋友，用 Sideloadly 裝一次免費簽章的版本。** 到現在還沒有在真的 iPhone 上跑過；連不上 comma 的話，付費也用不到。

---

## 2. 申請 Apple 開發者帳號（你自己辦）

需要：成年、真實姓名、可以刷美元的**本人**信用卡、有效證件。

1. 到 **account.apple.com** 建立 Apple 帳號。姓名要填真實姓名，不能用暱稱，否則申請會延誤。
2. 登入後在「登入與安全性」確認已經開啟**雙重認證**，信任的電話號碼填你的手機。用簡訊收驗證碼，不需要 iPhone。
3. 到 **developer.apple.com/programs/enroll** 按 **Start your enrollment**，選 **Individual（個人）**。
4. 填真實姓名、電話、地址（不能用郵政信箱）。Apple 有時會要求上傳證件照片。
5. 閱讀並同意合約，付 **99 美元（一年）**。
6. 收到會員確認信才算完成。付款後 24 小時沒收到，就到 Apple 開發者網站聯絡客服。

**先知道：**
- 個人帳號的開發者名稱會顯示你的**真實姓名**，下載的人看得到。想顯示別的名稱，要用公司或組織申請。
- Apple 的說明寫個人可以在網頁上申請。如果頁面要求改用 iPhone 的 Apple Developer App 驗證身分，請聯絡客服，不要重複送出。
- 會費每年都要續。

---

## 3. 在 Apple 網站建立 App（你自己辦）

### 3.1 登記 Bundle ID

Bundle ID 是 App 的永久編號，**建立後不能改**。不能用原本的 `org.dragonpilot.opview`，`dragonpilot.org` 是原作者的網域。

建議：`io.github.herizon1054.opview`

1. 到 **developer.apple.com/account** → **Certificates, Identifiers & Profiles** → **Identifiers**，按 **＋**。
2. 選 **App IDs** → **Continue** → 確認是 **App** → **Continue**。
3. Description 填 `opview tw`，Bundle ID 選 **Explicit**，填上面的編號。
4. Capabilities 都不用勾，按 **Continue** → **Register**。

同一個網站的 **Membership details** 頁有 **Team ID**（10 碼），先抄下來。

### 3.2 建立 App

1. 到 **appstoreconnect.apple.com** → **Apps** → **＋** → **New App**。如果要求先同意合約，到 **Business** 頁處理。
2. 填寫：

| 欄位 | 填什麼 |
|---|---|
| Platforms | iOS |
| Name | 例如 `opview TW`。名稱不能和別人重複，也要先取得原作者同意 |
| Primary Language | Traditional Chinese |
| Bundle ID | 選剛才登記的 |
| SKU | 自己看的編號，例如 `opview-tw` |
| User Access | Full Access |

### 3.3 建立上傳用的金鑰

1. App Store Connect → **Users and Access** → **Integrations** → **App Store Connect API**。
2. 第一次要按 **Request Access** 並同意條款。Apple 的說明寫這項申請會個別審核。
3. 選 **Team Keys** → **Generate API Key**，名稱填 `github`，Access 選 **Admin**。權限較低的金鑰不能用雲端憑證簽章。
4. 抄下 **Issuer ID** 和 **Key ID**，下載 `AuthKey_….p8`。**只能下載一次**，請妥善保管。

這把金鑰等於你開發者帳號的管理權限。不要貼在對話、程式碼或 LINE 裡。外流時到同一頁按 **Revoke** 撤銷。

---

## 4. 把設定放進 GitHub（你自己辦）

到 `opview-tw` → **Settings** → **Secrets and variables** → **Actions**。

**Secrets 分頁**，按 **New repository secret**，新增 4 個：

| 名稱 | 內容 |
|---|---|
| `ASC_KEY_ID` | Key ID |
| `ASC_ISSUER_ID` | Issuer ID |
| `ASC_KEY_P8` | 用記事本打開 `.p8`，**全部**複製貼上，包含 BEGIN 和 END 那兩行 |
| `APPLE_TEAM_ID` | Team ID |

**Variables 分頁**，按 **New repository variable**，新增 1 個：

| 名稱 | 內容 |
|---|---|
| `IOS_BUNDLE_ID` | `io.github.herizon1054.opview`（和 3.1 填的一樣） |

不需要自己做憑證或描述檔，Apple 的雲端憑證會處理。

---

## 5. 編譯並上傳

1. GitHub → **Actions** → **CI** → **Run workflow**，分支選 `newmain`。
2. 只勾 **上傳到 TestFlight**，按 **Run workflow**。
3. 會先檢查設定。缺少項目、金鑰錯誤、還沒建立 App，都會在這一步停下來並寫明原因，不會花到 macOS 時間。
4. 通過後才開始編譯、簽章、上傳。

- 檔案直接傳給 Apple，**不經過 GitHub 的 Artifacts，不受目前額度用完影響**。
- 封裝實測約 5 分鐘 macOS 時間，簽章與上傳另計（還沒實測）。GitHub 免費額度每月 12 美元，macOS 每分鐘 0.062 美元，額度和測試、APK 共用。
- build 編號會自動增加，不用自己改。

---

## 6. 測試與送審（你自己辦）

### 6.1 等 Apple 處理

App Store Connect → 你的 App → **TestFlight**。剛上傳的版本會先顯示處理中，完成後 Apple 會寄信。

如果顯示 **Missing Compliance**，要回答加密問題。這是你的聲明，以下是程式的實際情況，供你對照：
- 影像連線（WebRTC）用的是業界標準加密（DTLS、SRTP），由套件自己提供，不是 iOS 內建的。
- 網路連線用標準 HTTPS，沒有自己發明的加密方法。
- Apple 的文件寫：使用業界標準、但不是 iOS 內建的加密時，只有在**法國 App Store** 上架才要上傳法國的加密申報。

### 6.2 先內部測試

1. **Internal Testing** 按 **＋** 建立群組。Apple 規定要先有內部群組，才能建立對外群組。
2. 內部測試者必須是你帳號裡的使用者（**Users and Access** 新增）。內部測試不用審核。
3. 請有 iPhone 的人裝 **TestFlight** App 試用。確認能連上 comma、聲音正常，再送對外審核。

### 6.3 對外測試與公開連結

1. **Test Information** 填寫：Beta App Description（必填）、Feedback Email、審核聯絡人的姓名、電話、信箱。電話要加國碼，例如 `+886…`。
2. **External Testing** 按 **＋** 建立群組，按 **Add Builds** 選版本，填 **What to Test**。
3. 按 **Submit Review**。第一版一定要審核，之後同一個版本號的更新可能不用完整審核。
4. 通過後，在群組的 **Testers** 分頁按 **Create Public Link**，選 **Open to Anyone**，複製連結給使用者。

使用者只要先裝 TestFlight，再點連結就能安裝，不需要電腦或開發者帳號。

- 對外測試最多 10,000 人，每版可用 **90 天**，到期前要再上傳新版。
- 不能因為有人付錢或贊助才給測試資格（規則 2.2）。

### 6.4 可以直接貼的文字

**Beta App Description**

```
opview 在手機上即時顯示車上 comma 裝置（openpilot）的行車畫面：道路影像、預測路徑、前車與警示，並加上台灣的路況、停車場與測速照相提示。

需要自己的 comma 裝置，並和手機連到同一個網路。沒有裝置也可以在「顯示設定 → 帳號與工具 → 示範畫面」看示範。

畫面資訊僅供參考，駕駛責任仍在駕駛人。本 App 不是 comma.ai 的官方產品。
```

**給審核人員的說明（Review Notes，做法 A 適用）**

```
opview is a companion display for comma devices running openpilot. It shows live road video and driving data from the user's own device over the local network.

HOW TO REVIEW WITHOUT THE HARDWARE
Settings (顯示設定) > 帳號與工具 > 示範畫面 plays built-in sample driving data.

BACKGROUND LOCATION
Used only while a driving session is on screen and the user switches to another app. It provides spoken traffic alerts for the road ahead and saves the parking position when the car is put in Park. iOS shows the location indicator. Only "While Using" permission is requested.

BACKGROUND AUDIO
Plays spoken driving alerts, such as traffic events and green light reminders.

LOCATION AND THE VEHICLE
This build does not send any location-based command to the vehicle. Upcoming traffic lights and speed cameras are shown as information only.
The user can manually tap a few settings for their own comma device, such as pausing auto brake hold or choosing the car model.

THIRD-PARTY AI
The voice assistant is off by default. A consent screen lists what is sent to Apple speech recognition and Google Gemini before it can be turned on. Gemini needs the user's own API key.

OPTIONAL KEYS
Traffic and parking data need the user's own free key from the Taiwan Ministry of Transportation TDX service.
```

說明內容要和實際版本一致。如果改用做法 B，「LOCATION AND THE VEHICLE」那段必須改寫，不能照貼。

**隱私權政策：** 內容已寫在 `PRIVACY_zh-TW.md`，和 App 裡的相同。App Store 上架一定要有公開網址；TestFlight 頁面如果有要求，就把這份放上網頁（例如 GitHub Pages），並補上聯絡信箱。這個 repo 是私人的，網址不能直接用。

---

## 7. 測試到哪裡

| 項目 | 狀態 |
|---|---|
| 程式分析、單元測試（含 TestFlight 版的參數） | 已通過 |
| 在 GitHub 封裝成可上傳的格式 | 已成功（2.1.3，Xcode 26.6，arm64） |
| Bundle ID 替換、build 編號、隱私資訊檔、套件編號不重複 | 已檢查封裝內容 |
| TestFlight 版不含送 OSM 指令的程式 | 已檢查編譯結果，找不到該指令的網址 |
| 缺少設定時停止並說明 | 已在 GitHub 上確認 |
| 金鑰簽章計算、401 / 403 / 找不到 App 的訊息 | 已用假資料測試 |
| 用真的金鑰連 Apple、雲端憑證簽章、實際上傳 | **還沒測**，要有付費帳號 |
| 在真的 iPhone 上執行，包含背景定位保持連線 | **還沒測** |
| Apple 審核 | **還沒送** |

---

## 8. 查詢來源（2026-12-29）

- App Review Guidelines：https://developer.apple.com/app-store/review/guidelines/
- 申請：https://developer.apple.com/support/enrollment/
- 對外測試與公開連結：https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers/
- 測試資訊：https://developer.apple.com/help/app-store-connect/test-a-beta-version/provide-test-information/
- 建立 App：https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app/
- 登記 Bundle ID：https://developer.apple.com/help/account/identifiers/register-an-app-id/
- API 金鑰：https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/
- 加密申報：https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/
- SDK 要求（2026-04-28 起要用 Xcode 26 以上）：https://developer.apple.com/news/upcoming-requirements/?id=04282026a
