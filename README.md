# TVCA 知識庫安裝包

TVCA 同事（秘書處、公關組、活動組、專案組）用的工作環境安裝程式。打開後是一個視窗：勾好要做的事 → 按「開始」，不用打指令。

| 項目 | 內容 |
|---|---|
| 基本軟體 | Google 雲端硬碟、Obsidian、VS Code、Claude Code（裝過的會略過） |
| 連接知識庫 | 找到「TVCA知識庫」資料夾，讓 Claude 和 Obsidian 讀得到（每次都會做） |
| 團隊 skills | 查資料順序、雲端硬碟查找機、會議記錄機器（從知識庫複製最新版） |
| 會議錄音轉文字 | 要轉會議錄音的人才勾（Mac 下載約 3 GB、Windows 約 1.7 GB）。Windows 一般筆電很慢，建議改用外部服務轉逐字稿 |

第一次約 15–30 分鐘，請接電源、連網路。

---

## Mac

**第一次下載**：打開「終端機」（在「應用程式 → 工具程式」裡），貼上這行，按 Enter：

```
git clone https://github.com/d26426611/tvca-kb-installer.git ~/Desktop/TVCA-Setup
```

- 如果跳出「需要安裝命令列開發者工具」：按「安裝」，裝完再貼一次上面那行
- 下載好之後，桌面會多一個 `TVCA-Setup` 資料夾

**打開**：`TVCA-Setup` → `Mac` → 雙擊「TVCA知識庫安裝」。詳細說明看同一個資料夾的 `先看我.txt`。

## Windows

**第一次下載**：

1. 先裝 Git：在開始選單搜尋「PowerShell」打開，貼上這行，按 Enter（只裝給自己用，不需要管理員權限）：
   ```
   winget install --id Git.Git -e --scope user
   ```
   如果顯示失敗，改貼 `winget install --id Git.Git -e`，跳出「是否允許變更」要按「是」

   如果看到「嘗試更新來源失敗」或 404，是 winget 的軟體清單太舊：在開始選單的 PowerShell 上按右鍵 →「以系統管理員身分執行」，貼這行更新清單，再回原本的視窗裝一次 Git
   ```
   Add-AppxPackage https://cdn.winget.microsoft.com/cache/source2.msix
   ```
2. **關掉 PowerShell 再重新打開**，貼上這行，按 Enter：
   ```
   git clone https://github.com/d26426611/tvca-kb-installer.git "$([Environment]::GetFolderPath('Desktop'))\TVCA-Setup"
   ```

**打開**：桌面的 `TVCA-Setup` → `Windows` → 雙擊 `Start-TVCA-Setup.bat`。詳細說明看同一個資料夾的 `README.txt`。

---

## 之後

**要更新：在 VS Code 的 Claude 面板輸入「更新 TVCA 工具」。** Claude 會下載新版安裝程式、更新團隊 skills，知識庫資料夾換了位置也會重新連上，最後告訴你更新了什麼。中途問要不要執行指令時按同意。

這些情況還是要打開安裝程式按「開始」：

- **換 Google 帳號**：先在 Google 雲端硬碟登入新帳號
- **要開始轉會議錄音**：多勾「會議錄音轉文字」
- **Claude 說更新失敗，或 VS Code、Claude 打不開**
- **2026-12-24 以前裝的（含知識庫還叫「tvca公關組」的）**：Claude 還不認得「更新 TVCA 工具」，先手動更新最後一次。在終端機（Mac）或 PowerShell（Windows）貼上這行，再打開安裝程式按「開始」

  Mac：
  ```
  cd ~/Desktop/TVCA-Setup && git pull
  ```
  之前把 App 拖到「應用程式」的，pull 完把 `TVCA-Setup/Mac` 裡的新 App 再拖過去取代一次。
  Windows：
  ```
  $d = "$([Environment]::GetFolderPath('Desktop'))\TVCA-Setup"; if (!(Test-Path $d)) { $d = "$env:USERPROFILE\Desktop\TVCA-Setup" }; cd $d; git pull
  ```

卡住了：安裝視窗會寫「卡住了」和原因。按「打開紀錄檔」，把視窗和紀錄檔一起截圖傳給公關組。

---

<sub>維護：原始碼與測試在公關組電腦，這裡只放建好的檔案。Mac App 是 ad-hoc 簽章；請不要在這裡直接改檔，改了簽章會失效。</sub>
