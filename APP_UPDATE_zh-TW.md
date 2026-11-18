# opview App 自動更新（GitHub）設定說明

日期：2026-11-19

## 架構

```
herizon1054/opview（私人，原始碼）
   └─ 推送標籤 vX.Y.Z → GitHub Actions（release.yml）
        ├─ 建置、固定金鑰簽章 APK
        ├─ 私人 repo 的 Release（原本就有）
        └─ 公開 repo herizon1054/opview-releases 的 Release
              ├─ opview-X.Y.Z.apk
              └─ opview-update.json（版本、versionCode、下載網址、SHA256、更新說明）

手機 opview → 設定 → 工具 → App 更新
   ├─ 檢查更新：讀 releases/latest/download/opview-update.json（不用 token、不受 API 次數限制）
   ├─ 下載並安裝：下載 APK → 核對 SHA256 → 開啟系統安裝畫面
   └─ 使用者按「安裝」→ 完成（設定與資料保留）
```

**為什麼要兩個 repo**：私人 repo 的 Release 附件要登入才能下載。如果把 GitHub token 放進 App，拿到 APK 的人都能取出 token、讀你的原始碼，所以不建議。公開的 `opview-releases` 只放安裝檔，不放原始碼。

---

## 一次性設定

### 1. 原始碼 repo 改成私人
GitHub → `herizon1054/opview` → Settings → General → 最下方 Danger Zone → **Change repository visibility** → Private

> 私人 repo 的 GitHub Actions 每月有免費分鐘數限制（Free 方案 2,000 分鐘）。CI 每次推送都會跑，若不夠用，可以把 `ci.yml` 改成只在 PR 或手動時跑。

### 2. 建立公開的更新 repo
GitHub → New repository
- 名稱：`opview-releases`
- **Public**
- 勾選 **Add a README file**（一定要有至少一個 commit，Release 才建得起來）

### 3. 固定簽章金鑰（已有就跳過）
所有版本必須用**同一把金鑰**簽章，手機才能覆蓋安裝。

Windows（PowerShell，需安裝 JDK）：
```powershell
keytool -genkeypair -v -keystore opview-release.jks -alias opview -keyalg RSA -keysize 2048 -validity 36500
[Convert]::ToBase64String([IO.File]::ReadAllBytes("opview-release.jks")) | Set-Clipboard
```

**`opview-release.jks` 和密碼請備份**。遺失的話就無法再發佈可以覆蓋安裝的版本。不要把它 commit 進 repo。

私人 repo → Settings → Secrets and variables → Actions → New repository secret：

| Secret | 內容 |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | 剛剛複製的 base64 |
| `ANDROID_KEYSTORE_PASSWORD` | keystore 密碼 |
| `ANDROID_KEY_ALIAS` | `opview` |
| `ANDROID_KEY_PASSWORD` | key 密碼（與 keystore 相同可不設） |

> 手機上目前裝的 opview 如果不是用這把金鑰簽的（例如 CI 的 debug 簽章），**第一次要先移除舊版，再裝用新金鑰簽的版本**。之後就能一直用 App 內更新。

### 4. 發佈用 token（RELEASES_TOKEN）
GitHub → 右上頭像 → Settings → Developer settings → Personal access tokens → **Fine-grained tokens** → Generate new token
- Resource owner：`herizon1054`
- Repository access：**Only select repositories** → `opview-releases`
- Permissions → Repository permissions → **Contents: Read and write**
- 到期日：自訂（到期後要更新 secret）

把 token 存成私人 repo 的 secret：`RELEASES_TOKEN`

---

## 發佈新版

在 `main` 分支（工作目錄要乾淨）：
```bash
./scripts/release.sh          # 2.0.6 → 2.0.7，versionCode +1，建立標籤並推送
```

GitHub Actions 會：
1. 跑 analyze ＋ test
2. 建置並簽章 APK
3. 建立私人 repo 的 Release
4. 只有在 main 的標籤（`vX.Y.Z`，不含 `-分支名`）、固定簽章、`RELEASES_TOKEN` 都具備時，才發佈到 `opview-releases`，並標成 Latest

其他分支的標籤（例如 `v2.0.7-stopcar`）不會發佈到更新 repo，手機也不會收到。

---

## App 端

手機顯示設定 → 工具 → **App 更新**
- **檢查更新**：顯示目前版本與最新版本；有新版會顯示更新說明
- **下載並安裝 vX**：顯示下載進度，可以取消；下載完核對 SHA256，不符就刪除、不安裝
- 第一次更新時：Android 會開啟「安裝未知應用程式」設定頁，允許 opview 後返回，再按一次「下載並安裝」
- 系統安裝畫面按「安裝」→ 完成

### 安全檢查
- 只接受 `https://github.com/herizon1054/opview-releases/releases/download/…/*.apk` 的下載網址
- SHA256 必須是 64 位十六進位，下載後要完全相符
- APK 簽章不同時，Android 會拒絕安裝（系統層的保護）

### 修改的檔案
| 檔案 | 說明 |
|---|---|
| `lib/services/app_update.dart`（新增） | 檢查、下載、SHA256 核對、呼叫安裝 |
| `lib/selfdrive/ui/settings/viewer_settings_dialog.dart` | 工具 →「App 更新」 |
| `android/.../MainActivity.kt` | `installApk`（FileProvider ＋ 未知來源權限） |
| `android/app/src/main/AndroidManifest.xml` | `REQUEST_INSTALL_PACKAGES`、FileProvider |
| `android/app/src/main/res/xml/update_paths.xml`（新增） | 只分享 `cache/updates/` |
| `android/app/build.gradle` | `androidx.core:core:1.13.1`（FileProvider） |
| `.github/workflows/release.yml` | 產生 `opview-update.json`、發佈到 opview-releases |
| `test/app_update_test.dart`（新增） | 更新資訊驗證、版本比對 |

---

## 注意

- `opview-releases` 是公開的，任何人都能下載 APK。APK 裡的所有內容（音檔、圖片等）等於公開散布，發佈前請確認都有使用授權。
- TDX 金鑰等個人設定存在手機上，不在 APK 裡，不會外流。
- 換手機或重灌時，直接到 `github.com/herizon1054/opview-releases/releases` 下載最新 APK 安裝即可。
