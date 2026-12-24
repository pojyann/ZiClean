# ZiClean

Windows 電腦清理工具，PowerShell 5.1 + WinForms 單檔程式，不常駐、不裝背景服務。
© 2026 子覺 Zi Visual Studio — https://zi-visual.com/

**下載：[最新版安裝檔](https://github.com/pojyann/ZiClean/releases/latest)**　｜　[介紹網頁](https://pojyann.github.io/ZiClean/)

## 畫面
![一般清理](docs/1-clean.png)
開啟後先掃描，勾選要清的項目，左邊是各功能分頁。

![掃描結果](docs/2-scanned.png)
掃描後列出每一項可清出的空間；需要系統管理員的項目會變灰。

![設定](docs/3-settings.png)
設定頁可切換中文／English，並設定每週自動清理的星期與時間。

## 功能
- 一般清理：暫存檔、瀏覽器快取（Chrome、Edge、IE）、縮圖快取、當機記錄、安裝殘留、資源回收筒
- 程式清單：程式、位置（C 槽或 D 槽）、最後使用時間；不會自動移除任何程式
- 殘留檔案、重複照片（同一張的不同畫質）、重複檔案、大型與舊檔案、失效捷徑
- 開機啟動管理、空間分析、硬碟優化（TRIM／重組）
- 每週自動清理暫存檔（可設定星期與時間，一般權限執行）
- 中文／English 介面

## 安全
- 你的檔案（照片、重複檔、殘留資料夾、捷徑）一律丟資源回收筒；只有暫存檔與快取直接刪除
- 不連網、不上傳任何資料
- 未簽章，第一次執行時 Windows SmartScreen 可能會警告

## 授權
MIT 授權，可使用、分享、修改，請保留版權與授權聲明（子覺 Zi Visual Studio）。詳見 [LICENSE.txt](LICENSE.txt)。內附字型 Noto Sans TC 為 SIL OFL 1.1。

## 建置（製作者用）
需要 Python 3 與 `makensis`。把 Noto Sans TC（SIL OFL 1.1）的 Regular／Bold／Black 靜態 TTF 放到 `installer/fonts/`，執行 `python3 build.py`，再把 `build/CleanerApp.ps1`、`USAGE.txt`（改名 `readme.txt`）、`LICENSE.txt` 複製到 `installer/`，執行 `makensis installer/setup.nsi`。
