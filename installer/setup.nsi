Unicode true
ManifestDPIAware true
!include "MUI2.nsh"

!define APPNAME "ZiClean"
!define APPVER "1.0"
!define REGKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\PCSweeper"
!define PSEXE "$SYSDIR\WindowsPowerShell\v1.0\powershell.exe"
!define PSARGS '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "$INSTDIR\CleanerApp.ps1"'

Name "${APPNAME} ${APPVER}"
OutFile "PCSweeper-Setup.exe"
InstallDir "$LOCALAPPDATA\Programs\PCSweeper"

RequestExecutionLevel user
SetCompressor /SOLID lzma
Icon "app.ico"
UninstallIcon "app.ico"
VIProductVersion "1.0.0.0"
VIAddVersionKey /LANG=1028 "ProductName" "${APPNAME}"
VIAddVersionKey /LANG=1028 "FileDescription" "${APPNAME} 安裝程式"
VIAddVersionKey /LANG=1028 "FileVersion" "${APPVER}"
VIAddVersionKey /LANG=1028 "ProductVersion" "${APPVER}"
VIAddVersionKey /LANG=1028 "LegalCopyright" ""

!define MUI_ICON "app.ico"
!define MUI_UNICON "app.ico"
!define MUI_ABORTWARNING
!define MUI_WELCOMEPAGE_TEXT "$(WelcomeText)"
!define MUI_LANGDLL_ALLLANGUAGES
!define MUI_FINISHPAGE_RUN
!define MUI_FINISHPAGE_RUN_TEXT "$(RunText)"
!define MUI_FINISHPAGE_RUN_FUNCTION LaunchApp

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "TradChinese"
!insertmacro MUI_LANGUAGE "English"
LangString WelcomeText ${LANG_TRADCHINESE} "這會把 ${APPNAME} 安裝到你的電腦。$\r$\n$\r$\n${APPNAME} 可以清理暫存檔和快取、找出重複的照片和檔案、列出很久沒用的程式和解除安裝後的殘留檔案，也能管理開機啟動項目和優化硬碟。$\r$\n$\r$\n刪除你的檔案時一律丟到資源回收筒，可以還原。"
LangString WelcomeText ${LANG_ENGLISH} "This installs ${APPNAME} on your PC.$\r$\n$\r$\n${APPNAME} cleans temp files and caches, finds duplicate photos and files, lists programs you have not used for a while and folders left after uninstalling, manages startup items and optimizes drives.$\r$\n$\r$\nYour own files are always moved to the Recycle Bin, so they can be restored."
LangString RunText ${LANG_TRADCHINESE} "立即開啟 ${APPNAME}"
LangString RunText ${LANG_ENGLISH} "Open ${APPNAME} now"
LangString UninstName ${LANG_TRADCHINESE} "解除安裝 ${APPNAME}"
LangString UninstName ${LANG_ENGLISH} "Uninstall ${APPNAME}"

Function .onInit
  !insertmacro MUI_LANGDLL_DISPLAY
  ; 預設裝到 D 槽（有 D 槽的話），可以在安裝畫面改
  IfFileExists "D:\*.*" 0 +2
    StrCpy $INSTDIR "D:\ZiClean"
FunctionEnd

Function LaunchApp
  Exec '"${PSEXE}" ${PSARGS}'
FunctionEnd

Section "Install"
  SetOutPath "$INSTDIR"
  File "CleanerApp.ps1"
  File "/oname=使用說明.txt" "readme.txt"
  File "app.ico"
  File "LICENSE.txt"
  SetOutPath "$INSTDIR\fonts"
  File "fonts/NotoSansTC-Regular.ttf"
  File "fonts/NotoSansTC-Bold.ttf"
  File "fonts/NotoSansTC-Black.ttf"
  File "fonts/OFL.txt"
  SetOutPath "$INSTDIR"
  WriteUninstaller "$INSTDIR\uninstall.exe"

  CreateDirectory "$SMPROGRAMS\${APPNAME}"
  CreateShortcut "$SMPROGRAMS\${APPNAME}\${APPNAME}.lnk" "${PSEXE}" '${PSARGS}' "$INSTDIR\app.ico" 0 SW_SHOWMINIMIZED
  CreateShortcut "$SMPROGRAMS\${APPNAME}\$(UninstName).lnk" "$INSTDIR\uninstall.exe"

  ; 第一次安裝時，介面語言跟安裝時選的一樣
  CreateDirectory "$LOCALAPPDATA\PCSweeper"
  IfFileExists "$LOCALAPPDATA\PCSweeper\settings.json" +7 0
    StrCpy $0 "zh"
    StrCmp $LANGUAGE ${LANG_ENGLISH} 0 +2
      StrCpy $0 "en"
    FileOpen $1 "$LOCALAPPDATA\PCSweeper\settings.json" w
    FileWrite $1 '{"Lang":"$0","Day":"Sunday","Time":"12:00"}'
    FileClose $1
  CreateShortcut "$DESKTOP\${APPNAME}.lnk" "${PSEXE}" '${PSARGS}' "$INSTDIR\app.ico" 0 SW_SHOWMINIMIZED

  WriteRegStr HKCU "${REGKEY}" "DisplayName" "${APPNAME}"
  WriteRegStr HKCU "${REGKEY}" "DisplayVersion" "${APPVER}"
  WriteRegStr HKCU "${REGKEY}" "DisplayIcon" "$INSTDIR\app.ico"
  WriteRegStr HKCU "${REGKEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${REGKEY}" "UninstallString" '"$INSTDIR\uninstall.exe"'
  WriteRegDWORD HKCU "${REGKEY}" "NoModify" 1
  WriteRegDWORD HKCU "${REGKEY}" "NoRepair" 1
  WriteRegDWORD HKCU "${REGKEY}" "EstimatedSize" 200
SectionEnd

Section "Uninstall"
  nsExec::Exec 'schtasks.exe /Delete /TN "PCSweeper-WeeklyClean" /F'
  Delete "$INSTDIR\CleanerApp.ps1"
  Delete "$INSTDIR\使用說明.txt"
  Delete "$INSTDIR\app.ico"
  Delete "$INSTDIR\LICENSE.txt"
  Delete "$INSTDIR\fonts\NotoSansTC-Regular.ttf"
  Delete "$INSTDIR\fonts\NotoSansTC-Bold.ttf"
  Delete "$INSTDIR\fonts\NotoSansTC-Black.ttf"
  Delete "$INSTDIR\fonts\OFL.txt"
  RMDir "$INSTDIR\fonts"
  Delete "$INSTDIR\uninstall.exe"
  RMDir "$INSTDIR"
  Delete "$SMPROGRAMS\${APPNAME}\${APPNAME}.lnk"
  Delete "$SMPROGRAMS\${APPNAME}\*.lnk"
  RMDir "$SMPROGRAMS\${APPNAME}"
  Delete "$DESKTOP\${APPNAME}.lnk"
  DeleteRegKey HKCU "${REGKEY}"
SectionEnd
