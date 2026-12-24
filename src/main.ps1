param([switch]$Auto, [switch]$SelfTest, [string]$Snapshot)
# ZiClean v1.0
# 掃描 → 預覽 → 勾選 → 清理。不常駐、不裝背景服務。
# 你的檔案（照片、下載、捷徑、殘留資料夾）一律丟資源回收筒；暫存檔與快取直接刪除。

$ErrorActionPreference = 'Continue'
$AppName = 'ZiClean'
$AppVersion = '1.0'
$TaskName = 'PCSweeper-WeeklyClean'
$ScriptPath = $PSCommandPath

$LogDir = Join-Path $env:LOCALAPPDATA 'PCSweeper'
New-Item -ItemType Directory -Path $LogDir -Force -ErrorAction SilentlyContinue | Out-Null
$LogFile = Join-Path $LogDir 'clean-log.txt'

$SettingsFile = Join-Path $LogDir 'settings.json'
$Settings = [pscustomobject]@{ Lang = 'zh'; Day = 'Sunday'; Time = '12:00' }
try {
    if (Test-Path -LiteralPath $SettingsFile) {
        $j = Get-Content -LiteralPath $SettingsFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($k in 'Lang', 'Day', 'Time') { if ($j.$k) { $Settings.$k = [string]$j.$k } }
    }
} catch { }
function Save-Settings { try { $Settings | ConvertTo-Json | Set-Content -LiteralPath $SettingsFile -Encoding UTF8 } catch { } }
$Lang = $Settings.Lang

# 英文介面用的對照表（中文原文 → 英文）
$EnDict = @{
#__EN_DICT__
}
function T([string]$s) {
    if ($Lang -eq 'en' -and $EnDict.ContainsKey($s)) { return $EnDict[$s] }
    return $s
}
$DayOrder = @('Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday')
$DayNamesZh = @{ Sunday = '星期日'; Monday = '星期一'; Tuesday = '星期二'; Wednesday = '星期三'; Thursday = '星期四'; Friday = '星期五'; Saturday = '星期六' }
function Get-DayName([string]$d) { if ($Lang -eq 'en') { return $d }; return $DayNamesZh[$d] }

function Write-Log([string]$msg) {
    $line = '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $msg
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 } catch { }
}

Add-Type -AssemblyName System.Drawing
if (-not ('SweepHelper' -as [type])) {
    $helperSource = @'
#__HELPER_CS__
'@
    Add-Type -TypeDefinition $helperSource -ReferencedAssemblies System.Drawing, System.Windows.Forms
}

$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

function Format-Size([double]$b) {
    if ($b -ge 1GB) { return ('{0:N2} GB' -f ($b / 1GB)) }
    if ($b -ge 1MB) { return ('{0:N1} MB' -f ($b / 1MB)) }
    if ($b -ge 1KB) { return ('{0:N0} KB' -f ($b / 1KB)) }
    return ('{0:N0} B' -f $b)
}

# ---------------------------------------------------------------- 一般清理項目

function New-Target([string]$Path, [string]$Pattern = '*', [bool]$Recurse = $true, [double]$Age = 0) {
    [pscustomobject]@{ Path = $Path; Pattern = $Pattern; Recurse = $Recurse; Age = $Age }
}

function New-Cat {
    param([string]$Name, [string]$Desc, [object[]]$Targets, [bool]$Admin = $false, [string[]]$Procs = @(),
          [bool]$Default = $true, [bool]$AutoClean = $false, [string]$Kind = 'files')
    [pscustomobject]@{ Name = $Name; Desc = $Desc; Targets = @($Targets); Admin = $Admin; Procs = $Procs;
                       Default = $Default; AutoClean = $AutoClean; Kind = $Kind; Size = 0; Count = 0 }
}

function Get-ChromiumCacheTargets([string]$userData) {
    $list = @()
    if (-not (Test-Path -LiteralPath $userData)) { return $list }
    $profiles = Get-ChildItem -LiteralPath $userData -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' -or $_.Name -eq 'Guest Profile' }
    foreach ($p in $profiles) {
        foreach ($sub in 'Cache', 'Code Cache', 'GPUCache', 'Service Worker\CacheStorage') {
            $list += New-Target (Join-Path $p.FullName $sub)
        }
    }
    foreach ($sub in 'ShaderCache', 'GrShaderCache') { $list += New-Target (Join-Path $userData $sub) }
    return $list
}

function Get-CleanCategories {
    $L = $env:LOCALAPPDATA; $R = $env:APPDATA; $W = $env:SystemRoot; $PD = $env:ProgramData
    $cats = @()
    $cats += New-Cat -Name (T '使用者暫存檔') -Desc (T '程式執行時留下的暫存檔（只清 24 小時以前的）') `
        -Targets @(New-Target $env:TEMP '*' $true 24) -AutoClean $true
    $cats += New-Cat -Name (T 'Windows 暫存檔') -Desc (T 'Windows 和安裝程式留下的暫存檔（只清 24 小時以前的）') `
        -Targets @(New-Target (Join-Path $W 'Temp') '*' $true 24) -Admin $true -AutoClean $true
    $cats += New-Cat -Name (T '當機記錄與錯誤報告') -Desc (T '程式當掉時產生的傾印檔和錯誤報告') -AutoClean $true -Targets @(
        (New-Target (Join-Path $L 'CrashDumps')),
        (New-Target (Join-Path $L 'Microsoft\Windows\WER')),
        (New-Target (Join-Path $PD 'Microsoft\Windows\WER\ReportArchive')),
        (New-Target (Join-Path $PD 'Microsoft\Windows\WER\ReportQueue')),
        (New-Target (Join-Path $W 'Minidump')),
        (New-Target $W 'MEMORY.DMP' $false 0))
    $cats += New-Cat -Name (T 'Windows Update 下載暫存') -Desc (T '已經裝完的更新安裝檔（只清 24 小時以前的）') `
        -Targets @(New-Target (Join-Path $W 'SoftwareDistribution\Download') '*' $true 24) -Admin $true -AutoClean $true
    $cats += New-Cat -Name (T '傳遞最佳化快取') -Desc (T 'Windows 用來分享更新給其他電腦的快取') -Admin $true -AutoClean $true `
        -Targets @(New-Target (Join-Path $W 'ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache'))
    $cats += New-Cat -Name (T '解除安裝／安裝程式殘留暫存') -Desc (T '安裝或解除安裝軟體後留下的暫存資料夾和記錄檔') -AutoClean $true -Targets @(
        (New-Target (Join-Path $L 'SquirrelTemp')),
        (New-Target (Join-Path $L 'Downloaded Installations')),
        (New-Target (Join-Path $W 'Downloaded Program Files')),
        (New-Target (Join-Path $PD 'Package Cache') '*.log' $true 0),
        (New-Target (Join-Path $W 'Logs\CBS') '*.log' $false 72),
        (New-Target (Join-Path $W 'Panther') '*.log' $false 72),
        (New-Target $W 'setupapi*.log' $false 72),
        (New-Target (Join-Path $W 'INF') 'setupapi*.log' $false 72))
    $cats += New-Cat -Name (T '縮圖快取') -Desc (T '檔案總管的縮圖快取，清掉後會自動重建') -Default $false `
        -Targets @(New-Target (Join-Path $L 'Microsoft\Windows\Explorer') 'thumbcache_*.db' $false 0)

    $chrome = Get-ChromiumCacheTargets (Join-Path $L 'Google\Chrome\User Data')
    if ($chrome.Count -gt 0) {
        $cats += New-Cat -Name (T 'Chrome 快取') -Desc (T '網頁快取（不會動到密碼、書籤、Cookie 和登入狀態）') -Targets $chrome -Procs @('chrome')
    }
    $cats += New-Cat -Name (T 'IE 快取') -Desc (T 'Internet Explorer 的網頁暫存檔（不動 Cookie 和密碼）') -Procs @('iexplore') -Targets @(
        (New-Target (Join-Path $L 'Microsoft\Windows\INetCache\IE')),
        (New-Target (Join-Path $L 'Microsoft\Windows\INetCache\Low')),
        (New-Target (Join-Path $L 'Microsoft\Windows\INetCache\Content.IE5')))
    $edge = Get-ChromiumCacheTargets (Join-Path $L 'Microsoft\Edge\User Data')
    if ($edge.Count -gt 0) {
        $cats += New-Cat -Name (T 'Edge 快取') -Desc (T 'Windows 內建 Edge 的網頁快取（不動密碼和登入狀態）') -Targets $edge -Procs @('msedge') -Default $false
    }
    $cats += New-Cat -Name (T '開發工具下載快取') -Desc (T 'pip、npm、Yarn、NuGet 下載過的套件快取（不動已安裝的套件、環境和模型）') -Targets @(
        (New-Target (Join-Path $L 'pip\Cache')),
        (New-Target (Join-Path $L 'npm-cache\_cacache')),
        (New-Target (Join-Path $L 'Yarn\Cache')),
        (New-Target (Join-Path $L 'NuGet\v3-cache')),
        (New-Target (Join-Path $L 'NuGet\plugins-cache')))
    $cats += New-Cat -Name (T 'VS Code 快取') -Desc (T 'VS Code 的快取（不動設定和擴充功能）') -Procs @('Code') -Targets @(
        (New-Target (Join-Path $R 'Code\Cache')),
        (New-Target (Join-Path $R 'Code\CachedData')),
        (New-Target (Join-Path $R 'Code\Code Cache')),
        (New-Target (Join-Path $R 'Code\GPUCache')),
        (New-Target (Join-Path $R 'Code\CachedExtensionVSIXs')))
    $cats += New-Cat -Name (T '資源回收筒') -Desc (T '清空資源回收筒（清掉就不能還原，請先確認裡面沒有要的東西）') -Targets @() -Kind 'recycle' -Default $false

    # 沒有任何資料夾存在的項目就不列出來
    return @($cats | Where-Object { $_.Kind -eq 'recycle' -or ($_.Admin -and -not $IsAdmin) -or @($_.Targets | Where-Object { Test-Path -LiteralPath $_.Path -ErrorAction SilentlyContinue }).Count -gt 0 })
}

function Get-RecycleBinInfo {
    $size = 0.0; $count = 0
    try {
        $sh = New-Object -ComObject Shell.Application
        foreach ($it in $sh.Namespace(10).Items()) {
            $count++
            try { $size += [double]$it.ExtendedProperty('Size') } catch { }
        }
    } catch { }
    return @($size, $count)
}

function Measure-Cat($c) {
    if ($c.Kind -eq 'recycle') {
        $info = Get-RecycleBinInfo
        $c.Size = $info[0]; $c.Count = $info[1]; return
    }
    $size = 0; $count = 0
    foreach ($t in $c.Targets) {
        $r = [SweepHelper]::Measure($t.Path, $t.Pattern, $t.Recurse, $t.Age)
        $size += $r[0]; $count += $r[1]
    }
    $c.Size = $size; $c.Count = $count
}

function Clear-Cat($c) {
    if ($c.Kind -eq 'recycle') {
        $before = (Get-RecycleBinInfo)[0]
        try { Clear-RecycleBin -Force -ErrorAction Stop } catch { }
        Write-Log ((T '清空資源回收筒：{0}') -f (Format-Size $before))
        return @($before, 0, 0)
    }
    $freed = 0; $deleted = 0; $failed = 0
    foreach ($t in $c.Targets) {
        $r = [SweepHelper]::Clean($t.Path, $t.Pattern, $t.Recurse, $t.Age)
        $freed += $r[0]; $deleted += $r[1]; $failed += $r[2]
    }
    Write-Log ((T '清理「{0}」：釋放 {1}，刪除 {2} 個檔案，{3} 個正在使用中略過') -f $c.Name, (Format-Size $freed), $deleted, $failed)
    return @($freed, $deleted, $failed)
}

# ---------------------------------------------------------------- 每週自動清理（排程工作呼叫 -Auto）

if ($Auto) {
    Write-Log (T '=== 每週自動清理開始 ===')
    $total = 0
    foreach ($c in (Get-CleanCategories | Where-Object { $_.AutoClean })) {
        if ($c.Admin -and -not $IsAdmin) { continue }
        $r = Clear-Cat $c
        $total += $r[0]
    }
    Write-Log ((T '=== 每週自動清理結束，共釋放 {0} ===') -f (Format-Size $total))
    exit 0
}

# ---------------------------------------------------------------- 以下是視窗介面

Add-Type -AssemblyName System.Windows.Forms
[System.Windows.Forms.Application]::EnableVisualStyles()
try {
    Add-Type -Namespace PCSweeper -Name Dpi -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
    [void][PCSweeper.Dpi]::SetProcessDPIAware()
} catch { }
$S = 1.0
try { $gfx = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $S = $gfx.DpiX / 96.0; $gfx.Dispose() } catch { }
function Px([double]$v) { return [int]($v * $S) }

$script:Busy = $false
# 內附字型 Noto Sans TC（一般、粗體、Black 三種字重，和設計稿一樣）；找不到或載入失敗才用微軟正黑體
$UiFamily = 'Microsoft JhengHei UI'
$BlackFamily = $null
$FontNote = 'Microsoft JhengHei UI'
try {
    $fontDir = Join-Path (Split-Path $ScriptPath) 'fonts'
    $fontFiles = @('NotoSansTC-Regular.ttf', 'NotoSansTC-Bold.ttf', 'NotoSansTC-Black.ttf') | ForEach-Object { Join-Path $fontDir $_ } | Where-Object { Test-Path -LiteralPath $_ }
    if (@($fontFiles).Count -gt 0) {
        Add-Type -Namespace PCSweeper -Name FontRes -MemberDefinition '[DllImport("gdi32.dll", CharSet = CharSet.Unicode)] public static extern int AddFontResourceEx(string name, uint fl, IntPtr res);'
        $script:FontCollection = New-Object System.Drawing.Text.PrivateFontCollection
        foreach ($ff in $fontFiles) {
            [void][PCSweeper.FontRes]::AddFontResourceEx($ff, 0x10, [IntPtr]::Zero)
            $script:FontCollection.AddFontFile($ff)
        }
        foreach ($fam in $script:FontCollection.Families) {
            if ($fam.Name -eq 'Noto Sans TC') { $UiFamily = $fam }
            elseif ($fam.Name -like 'Noto Sans TC Black*') { $BlackFamily = $fam }
        }
        if ($UiFamily -is [System.Drawing.FontFamily]) { $FontNote = $UiFamily.Name; if ($BlackFamily) { $FontNote += ' + Black' } }
    }
} catch { $UiFamily = 'Microsoft JhengHei UI'; $BlackFamily = $null; $FontNote = 'Microsoft JhengHei UI (' + $_.Exception.Message + ')' }
# 設計稿用 px，這裡換成 pt（1px = 0.75pt），Windows 會依 DPI 放大
function New-UiFont([double]$px, [string]$weight = 'Regular') {
    $pt = [single]($px * 0.75)
    if ($weight -eq 'Black') {
        if ($BlackFamily) { return New-Object System.Drawing.Font($BlackFamily, $pt, [System.Drawing.FontStyle]::Regular) }
        return New-Object System.Drawing.Font($UiFamily, $pt, [System.Drawing.FontStyle]::Bold)
    }
    if ($weight -eq 'Bold') { return New-Object System.Drawing.Font($UiFamily, $pt, [System.Drawing.FontStyle]::Bold) }
    return New-Object System.Drawing.Font($UiFamily, $pt)
}
$UiFont = New-UiFont 14
$KeepColor = [System.Drawing.Color]::FromArgb(222, 245, 222)
$WarnColor = [System.Drawing.Color]::FromArgb(255, 244, 214)

# 介面配色（湖水綠，取自 zi-visual.com 的 Concept Design / UI 2D Design 色塊）
function C([string]$hex) { return [System.Drawing.ColorTranslator]::FromHtml($hex) }
$Pal = @{
    Side = (C '#4f9e78'); SideSel = (C '#2f7556'); SideHover = (C '#468f6c'); SideSub = (C '#e3f4ea'); SideLine = (C '#7cbc9a'); SideHi = (C '#fff1a8')
    Hero = (C '#bfe3cf'); HeroText = (C '#13241b'); HeroSub = (C '#3b5a49'); HeroLine = (C '#7fb79a')
    Primary = (C '#3d8a66'); Page = (C '#f3f8f5'); Muted = (C '#5a6b62')
    Clean = (C '#ffc94d'); CleanText = (C '#2a2410'); Disk = (C '#ff9a3c'); DiskDone = (C '#ffc94d'); DiskTrack = (C '#e3ece7')
}
$FontNav = New-UiFont 15
$FontNavSel = New-UiFont 15 'Bold'
$FontBold = New-UiFont 15 'Bold'
$FontSmall = New-UiFont 13
$FontAppName = New-UiFont 19 'Black'
$FontHeroSub = New-UiFont 15
$FontBig = New-UiFont 56 'Black'
$FontMid = New-UiFont 30 'Black'
$FontBtn = New-UiFont 17 'Bold'
$FontBtn2 = New-UiFont 15
$FontH1 = New-UiFont 20 'Black'
$FontH1Page = New-UiFont 28 'Black'
$FontRowName = New-UiFont 16 'Bold'
$FontRowDesc = New-UiFont 13
$FontInput = New-UiFont 16
$FontNote14 = New-UiFont 14
$Pal.CardLine = C '#dbe8e0'
$Pal.RowLine = C '#e8f0eb'
$Pal.InputLine = C '#c9d9cf'
$Pal.Action = C '#167a70'

function PtF([double]$x, [double]$y) { return New-Object System.Drawing.PointF([single]$x, [single]$y) }
function New-RoundPen([System.Drawing.Color]$c, [double]$w) {
    $pen = New-Object System.Drawing.Pen($c, [single]$w)
    $pen.StartCap = 'Round'; $pen.EndCap = 'Round'; $pen.LineJoin = 'Round'
    return $pen
}
# 左上角的掃把 logo（和設計稿同一個圖：咖啡色柄、黃色掃把頭、黑框）
function New-LogoBitmap([int]$size) {
    $bmp = New-Object System.Drawing.Bitmap($size, $size)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.ScaleTransform([single]($size / 40.0), [single]($size / 40.0))
    $bg = New-Object System.Drawing.Drawing2D.GraphicsPath
    $bg.AddArc(0, 0, 20, 20, 180, 90); $bg.AddArc(20, 0, 20, 20, 270, 90); $bg.AddArc(20, 20, 20, 20, 0, 90); $bg.AddArc(0, 20, 20, 20, 90, 90); $bg.CloseFigure()
    $g.FillPath((New-Object System.Drawing.SolidBrush($Pal.Hero)), $bg)
    $dark = C '#2a1c10'
    $g.DrawLine((New-RoundPen $dark 5.5), (PtF 29 6), (PtF 18.5 23))
    $g.DrawLine((New-RoundPen (C '#9a5b2c') 3), (PtF 29 6), (PtF 18.5 23))
    $head = [System.Drawing.PointF[]]@((PtF 13 21), (PtF 23 26.5), (PtF 19.5 35), (PtF 6.5 30))
    $g.FillPolygon((New-Object System.Drawing.SolidBrush((C '#ffc846'))), $head)
    $g.DrawPolygon((New-RoundPen $dark 1.8), $head)
    $bp = New-RoundPen $dark 1.3
    $g.DrawLine($bp, (PtF 10.5 30.5), (PtF 13.5 25)); $g.DrawLine($bp, (PtF 14.5 32), (PtF 17 26.5)); $g.DrawLine($bp, (PtF 18 33.5), (PtF 20 28))
    $star = [System.Drawing.PointF[]]@((PtF 31.5 20), (PtF 33 23.5), (PtF 36.5 25), (PtF 33 26.5), (PtF 31.5 30), (PtF 30 26.5), (PtF 26.5 25), (PtF 30 23.5))
    $g.FillPolygon([System.Drawing.Brushes]::White, $star)
    $g.DrawPolygon((New-RoundPen $dark 1.2), $star)
    $g.Dispose()
    return $bmp
}
# 齒輪圖示（設定按鈕用）
function New-GearBitmap([int]$size, [System.Drawing.Color]$color) {
    $bmp = New-Object System.Drawing.Bitmap($size, $size)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.ScaleTransform([single]($size / 24.0), [single]($size / 24.0))
    $pts = New-Object 'System.Collections.Generic.List[System.Drawing.PointF]'
    for ($j = 0; $j -lt 32; $j++) {
        $a = ($j * 11.25 - 5.625) * [Math]::PI / 180
        $r = 8.2; if (($j % 4) -eq 1 -or ($j % 4) -eq 2) { $r = 11 }
        $pts.Add((PtF (12 + $r * [Math]::Cos($a)) (12 + $r * [Math]::Sin($a))))
    }
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath([System.Drawing.Drawing2D.FillMode]::Alternate)
    $path.AddPolygon($pts.ToArray())
    $path.AddEllipse([single]8.3, [single]8.3, [single]7.4, [single]7.4)
    $g.FillPath((New-Object System.Drawing.SolidBrush($color)), $path)
    $g.Dispose()
    return $bmp
}
function Set-FlatButton($b, [System.Drawing.Color]$back, [System.Drawing.Color]$fore, $border) {
    $b.BackColor = $back; $b.ForeColor = $fore
    $b.UseVisualStyleBackColor = $false
    if ($b -is [ZiUi.RoundButton]) {
        if ($border) { $b.BorderColor = $border } else { $b.BorderColor = [System.Drawing.Color]::Empty }
        $b.HoverColor = [System.Drawing.Color]::Empty
        $b.Radius = Px 10
    } else {
        $b.FlatStyle = 'Flat'
        if ($border) { $b.FlatAppearance.BorderColor = $border; $b.FlatAppearance.BorderSize = 1 } else { $b.FlatAppearance.BorderSize = 0 }
    }
    $b.Cursor = 'Hand'
}

function Pump { [System.Windows.Forms.Application]::DoEvents() }

function Confirm-Ask([string]$text) {
    return ([System.Windows.Forms.MessageBox]::Show($form, $text, $AppName, 'YesNo', 'Question') -eq 'Yes')
}
function Show-Info([string]$text) {
    [void][System.Windows.Forms.MessageBox]::Show($form, $text, $AppName, 'OK', 'Information')
}

function Set-Status([string]$text) { $StatusLabel.Text = $text; Pump }
function Set-Progress([int]$i, [int]$n) {
    if ($n -le 0) { $ProgressBar.Value = 0; return }
    $ProgressBar.Value = [Math]::Min(100, [int](100 * $i / $n))
}

function Start-Busy([string]$msg) {
    if ($script:Busy) { return $false }
    $script:Busy = $true
    $form.UseWaitCursor = $true
    $Tabs.Enabled = $false
    Set-Status $msg
    return $true
}
function Stop-Busy([string]$msg) {
    $script:Busy = $false
    $form.UseWaitCursor = $false
    $Tabs.Enabled = $true
    $ProgressBar.Value = 0
    if ($msg) { Set-Status $msg }
}

function Remove-ToRecycleBin([string]$path) {
    $ok = $false
    try { $ok = [SweepHelper]::Recycle($path, $form.Handle) } catch { $ok = $false }
    if ($ok) { Write-Log ((T '丟到資源回收筒：{0}') -f $path) }
    else { Write-Log ((T '沒有丟到資源回收筒（取消或沒有權限）：{0}') -f $path) }
    return $ok
}

function Open-InExplorer([string]$path) {
    if (-not $path) { return }
    if (Test-Path -LiteralPath $path -PathType Container) { Start-Process explorer.exe -ArgumentList ('"{0}"' -f $path) }
    elseif (Test-Path -LiteralPath $path) { Start-Process explorer.exe -ArgumentList ('/select,"{0}"' -f $path) }
}

function Get-ShellFolder([string]$name, [string]$fallback) {
    try {
        $p = (New-Object -ComObject Shell.Application).NameSpace("shell:$name").Self.Path
        if ($p -and (Test-Path -LiteralPath $p)) { return $p }
    } catch { }
    return $fallback
}

# 多個資料夾用「;」分隔；包含在其他資料夾裡的子資料夾會自動略過，避免重複計算
function Get-ScanRoots([string]$text) {
    $roots = @()
    foreach ($p in ($text -split ';')) {
        $p = $p.Trim().Trim('"').TrimEnd('\')
        if ($p -match '^[A-Za-z]:$') { $p += '\' }
        if ($p -and (Test-Path -LiteralPath $p -PathType Container)) { $roots += $p }
    }
    $roots = @($roots | Sort-Object -Unique | Sort-Object Length)
    $final = @()
    foreach ($r in $roots) {
        $inside = $false
        foreach ($f in $final) { if ($r.ToLowerInvariant().StartsWith($f.TrimEnd('\').ToLowerInvariant() + '\')) { $inside = $true } }
        if (-not $inside) { $final += $r }
    }
    return $final
}
function Get-FilesFromRoots([string[]]$roots) {
    $all = @()
    foreach ($r in $roots) { $all += @([SweepHelper]::ListFiles($r, '*', $true)) }
    return $all
}
function Add-Folder([System.Windows.Forms.TextBox]$box) {
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = (T '加入一個要一起比對的資料夾')
    if ($dlg.ShowDialog($form) -eq 'OK') {
        if ($box.Text.Trim()) { $box.Text = $box.Text.Trim().TrimEnd(';') + '; ' + $dlg.SelectedPath } else { $box.Text = $dlg.SelectedPath }
    }
}

function Select-Folder([System.Windows.Forms.TextBox]$box) {
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = (T '選擇要掃描的資料夾')
    if ($box.Text -and (Test-Path -LiteralPath $box.Text)) { $dlg.SelectedPath = $box.Text }
    if ($dlg.ShowDialog($form) -eq 'OK') { $box.Text = $dlg.SelectedPath }
}

function New-Button([string]$text, [scriptblock]$onClick) {
    $b = New-Object ZiUi.RoundButton
    $b.Text = $text
    $b.Font = $UiFont
    $b.AutoSize = $true
    $b.AutoSizeMode = 'GrowAndShrink'
    $b.Padding = New-Object System.Windows.Forms.Padding((Px 6), 0, (Px 6), 0)
    $b.MinimumSize = New-Object System.Drawing.Size(0, (Px 40))
    $b.Margin = New-Object System.Windows.Forms.Padding(0, (Px 4), (Px 10), (Px 4))
    Set-FlatButton $b ([System.Drawing.Color]::White) $Pal.HeroText $Pal.HeroLine
    $b.Add_Click($onClick)
    return $b
}
function New-Label([string]$text) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $text
    $l.AutoSize = $true
    $l.Margin = New-Object System.Windows.Forms.Padding(3, 9, 3, 3)
    return $l
}
function New-PathBox([string]$text, [int]$width = 360) {
    $t = New-Object System.Windows.Forms.TextBox
    $t.Text = $text
    $t.Width = Px $width
    $t.Margin = New-Object System.Windows.Forms.Padding(3, 6, 3, 3)
    return $t
}
function New-Number([int]$value, [int]$min, [int]$max) {
    $n = New-Object System.Windows.Forms.NumericUpDown
    $n.Minimum = $min; $n.Maximum = $max; $n.Value = $value
    $n.Width = Px 80
    $n.Margin = New-Object System.Windows.Forms.Padding(3, 6, 3, 3)
    return $n
}
function New-ListView([string[]]$cols, [int[]]$widths, [bool]$checks) {
    $lv = New-Object System.Windows.Forms.ListView
    $lv.View = 'Details'
    $lv.FullRowSelect = $true
    $lv.CheckBoxes = $checks
    $lv.HideSelection = $false
    $lv.Dock = 'Fill'
    for ($i = 0; $i -lt $cols.Count; $i++) { [void]$lv.Columns.Add($cols[$i], (Px $widths[$i])) }
    return $lv
}
function New-Item-LV([string[]]$texts) {
    $it = New-Object System.Windows.Forms.ListViewItem($texts[0])
    for ($i = 1; $i -lt $texts.Count; $i++) { [void]$it.SubItems.Add([string]$texts[$i]) }
    return $it
}
function New-Flow([object[]]$controls) {
    $f = New-Object System.Windows.Forms.FlowLayoutPanel
    $f.AutoSize = $true
    $f.AutoSizeMode = 'GrowAndShrink'
    $f.Dock = 'Fill'
    $f.WrapContents = $true
    foreach ($c in $controls) { $f.Controls.Add($c) }
    return $f
}
# 其他分頁的清單：表頭改成淡綠底，列高加大
function Set-ListStyle([System.Windows.Forms.ListView]$lv) {
    $lv.BorderStyle = 'None'
    $lv.Font = $UiFont
    $lv.OwnerDraw = $true
    $lv.Add_DrawColumnHeader({
        param($sd, $e)
        $br = New-Object System.Drawing.SolidBrush($Pal.Page); $e.Graphics.FillRectangle($br, $e.Bounds); $br.Dispose()
        $pn = New-Object System.Drawing.Pen($Pal.RowLine); $e.Graphics.DrawLine($pn, $e.Bounds.Left, $e.Bounds.Bottom - 1, $e.Bounds.Right, $e.Bounds.Bottom - 1); $pn.Dispose()
        $r = New-Object System.Drawing.Rectangle(($e.Bounds.X + (Px 4)), $e.Bounds.Y, [Math]::Max(1, $e.Bounds.Width - (Px 6)), $e.Bounds.Height)
        [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, $e.Header.Text, $FontSmall, $r, $Pal.Muted, [System.Windows.Forms.TextFormatFlags]'Left, VerticalCenter, SingleLine, EndEllipsis, NoPrefix')
    })
    $lv.Add_DrawItem({ param($sd, $e) $e.DrawDefault = $true })
    # 欄寬依清單寬度等比例縮放，所有欄位都看得到，不需要橫向捲動
    $lv.Add_Resize({
        param($sd, $e)
        if ($sd.Columns.Count -lt 1 -or $sd.ClientSize.Width -lt 100) { return }
        if (-not $script:ColBase) { $script:ColBase = @{} }
        $id = $sd.GetHashCode()
        if (-not $script:ColBase.ContainsKey($id) -or $script:ColBase[$id].Count -ne $sd.Columns.Count) {
            $script:ColBase[$id] = @($sd.Columns | ForEach-Object { [int]$_.Width })
        }
        $base = $script:ColBase[$id]
        $sum = 0; foreach ($b in $base) { $sum += $b }
        $avail = $sd.ClientSize.Width - 2 - [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth
        if ($sum -le 0) { return }
        $used = 0
        for ($ci = 0; $ci -lt $sd.Columns.Count; $ci++) {
            if ($ci -eq $sd.Columns.Count - 1) { $w = $avail - $used } else { $w = [int]($base[$ci] * $avail / $sum) }
            $sd.Columns[$ci].Width = [Math]::Max((Px 40), $w); $used += $w
        }
    })
    $lv.Add_DrawSubItem({ param($sd, $e) $e.DrawDefault = $true })
}
function New-Card($inner, [int]$pad) {
    $card = New-Object ZiUi.RoundPanel
    $card.BackColor = [System.Drawing.Color]::White
    $card.BorderColor = $Pal.CardLine
    $card.Radius = Px 16
    $card.Dock = 'Fill'
    $card.Padding = New-Object System.Windows.Forms.Padding((Px $pad))
    $card.Margin = New-Object System.Windows.Forms.Padding(0)
    if ($inner) { $inner.Dock = 'Fill'; $card.Controls.Add($inner) }
    return $card
}
function Add-Page([string]$title, [object[]]$topRows, $main, [string]$hint, [switch]$NoTitle) {
    $page = New-Object System.Windows.Forms.Panel
    $page.Text = $title
    $page.BackColor = $Pal.Page
    $tl = New-Object System.Windows.Forms.TableLayoutPanel
    $tl.Dock = 'Fill'
    $tl.BackColor = $Pal.Page
    $tl.ColumnCount = 1
    [void]$tl.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)))
    $row = 0
    if (-not $NoTitle) {
        $h1 = New-Object System.Windows.Forms.Label
        $h1.Text = $title; $h1.AutoSize = $true; $h1.Font = $FontH1Page; $h1.ForeColor = $Pal.HeroText
        $h1.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, (Px 10))
        [void]$tl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
        $tl.Controls.Add($h1, 0, $row); $row++
    }
    foreach ($r in $topRows) {
        $r.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, (Px 14))
        [void]$tl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
        $tl.Controls.Add($r, 0, $row); $row++
    }
    if ($main -is [System.Windows.Forms.ListView] -and -not ($main -is [ZiUi.CheckList])) {
        Set-ListStyle $main
        $main = New-Card $main 10
    } elseif ($main -is [System.Windows.Forms.SplitContainer]) {
        $main.BackColor = $Pal.Page
        foreach ($pn in @($main.Panel1, $main.Panel2)) {
            foreach ($c in @($pn.Controls)) { if ($c -is [System.Windows.Forms.ListView]) { Set-ListStyle $c } }
        }
    }
    $main.Margin = New-Object System.Windows.Forms.Padding(0)
    [void]$tl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
    $tl.Controls.Add($main, 0, $row); $row++
    if ($hint) {
        $h = New-Label $hint
        $h.ForeColor = $Pal.Muted
        $h.Font = $FontSmall
        $h.Margin = New-Object System.Windows.Forms.Padding(0, (Px 10), 0, 0)
        $h.MaximumSize = New-Object System.Drawing.Size((Px 1000), 0)
        [void]$tl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
        $tl.Controls.Add($h, 0, $row); $row++
    }
    $tl.RowCount = $row
    $page.Controls.Add($tl)
    $Tabs.AddPage($page)
}

# 每組至少要留一個沒勾的；回傳要丟回收筒的項目，組內全勾的整組略過
function Get-SafeDupSelection([System.Windows.Forms.ListView]$lv) {
    $toDelete = @(); $skipped = 0
    foreach ($g in $lv.Groups) {
        $items = @($g.Items)
        $checked = @($items | Where-Object { $_.Checked })
        if ($checked.Count -eq 0) { continue }
        if ($checked.Count -ge $items.Count) { $skipped++; continue }
        $toDelete += $checked
    }
    return @{ Items = $toDelete; Skipped = $skipped }
}

function Remove-CheckedDups([System.Windows.Forms.ListView]$lv, [string]$what) {
    $sel = Get-SafeDupSelection $lv
    if ($sel.Items.Count -eq 0) {
        if ($sel.Skipped -gt 0) { Show-Info (T '有群組被你全部勾選了。每組至少要留一個，請取消其中一個的勾選。') }
        else { Show-Info (T '沒有勾選任何項目。') }
        return
    }
    $bytes = 0; foreach ($it in $sel.Items) { $bytes += $it.Tag.Size }
    $msg = (T '要把 {0} 個重複的{1}（{2}）丟到資源回收筒嗎？') -f $sel.Items.Count, $what, (Format-Size $bytes)
    if ($sel.Skipped -gt 0) { $msg += "`n`n" + ((T '另外有 {0} 組全部被勾選，為了安全會略過。') -f $sel.Skipped) }
    if (-not (Confirm-Ask $msg)) { return }
    if (-not (Start-Busy (T '正在丟到資源回收筒…'))) { return }
    try {
        $ok = 0; $i = 0
        foreach ($it in $sel.Items) {
            $i++; Set-Progress $i $sel.Items.Count
            if (Remove-ToRecycleBin $it.Tag.Path) { $ok++; $lv.Items.Remove($it) }
            Pump
        }
    } finally { Stop-Busy ((T '已把 {0} 個{1}丟到資源回收筒，需要的話可以從資源回收筒還原。') -f $ok, $what) }
}

# ---------------------------------------------------------------- 主視窗

$form = New-Object System.Windows.Forms.Form
$form.Text = "$AppName $AppVersion"
$form.Font = $UiFont
$form.AutoScaleMode = 'None'
$form.StartPosition = 'CenterScreen'
$form.Size = New-Object System.Drawing.Size((Px 1150), (Px 760))
$form.MinimumSize = New-Object System.Drawing.Size((Px 900), (Px 600))
$AppIcon = Join-Path (Split-Path $ScriptPath) 'app.ico'
try {
    if (Test-Path -LiteralPath $AppIcon) { $form.Icon = New-Object System.Drawing.Icon($AppIcon) }
    else { $form.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon((Join-Path $env:SystemRoot 'System32\cleanmgr.exe')) }
} catch { }

$form.BackColor = $Pal.Page
$form.Size = New-Object System.Drawing.Size((Px 1240), (Px 860))
$form.MinimumSize = New-Object System.Drawing.Size((Px 1000), (Px 680))

$Tabs = New-Object ZiUi.PageHost
$Tabs.Dock = 'Fill'
$Tabs.BackColor = $Pal.Page

$Side = New-Object System.Windows.Forms.Panel
$Side.Dock = 'Left'
$Side.Width = Px 230
$Side.BackColor = $Pal.Side
$Side.ForeColor = [System.Drawing.Color]::White
$Side.Padding = New-Object System.Windows.Forms.Padding((Px 14), (Px 22), (Px 14), (Px 22))
$lblAutoSide = New-Object System.Windows.Forms.Label
$lblAutoSide.AutoSize = $false

# 底部：狀態文字、進度條、清理紀錄等連結（設計稿的 footer）
$Footer = New-Object System.Windows.Forms.TableLayoutPanel
$Footer.Dock = 'Bottom'
$Footer.Height = Px 36
$Footer.BackColor = $Pal.Page
$Footer.ColumnCount = 3; $Footer.RowCount = 1
[void]$Footer.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)))
[void]$Footer.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Absolute', (Px 180))))
[void]$Footer.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
[void]$Footer.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
$StatusLabel = New-Object System.Windows.Forms.Label
$StatusLabel.Dock = 'Fill'; $StatusLabel.TextAlign = 'MiddleLeft'; $StatusLabel.AutoEllipsis = $true
$StatusLabel.Font = $FontSmall; $StatusLabel.ForeColor = $Pal.Muted
$StatusLabel.Text = (T '準備好了。')
$ProgressBar = New-Object ZiUi.SlimBar
$ProgressBar.Height = Px 6; $ProgressBar.Anchor = 'Left, Right'
$ProgressBar.Margin = New-Object System.Windows.Forms.Padding((Px 10), 0, (Px 10), 0)
$ProgressBar.TrackColor = $Pal.DiskTrack; $ProgressBar.FillColor = $Pal.Primary
$FooterLinks = New-Object System.Windows.Forms.FlowLayoutPanel
$FooterLinks.AutoSize = $true; $FooterLinks.AutoSizeMode = 'GrowAndShrink'; $FooterLinks.WrapContents = $false
$FooterLinks.Anchor = 'Right'; $FooterLinks.Margin = New-Object System.Windows.Forms.Padding(0)
function New-FooterLink([string]$text, [scriptblock]$onClick) {
    $l = New-Object System.Windows.Forms.LinkLabel
    $l.Text = $text; $l.AutoSize = $true; $l.Font = $FontSmall
    $l.LinkColor = $Pal.Muted; $l.ActiveLinkColor = $Pal.Primary; $l.VisitedLinkColor = $Pal.Muted
    $l.LinkBehavior = 'HoverUnderline'
    $l.Margin = New-Object System.Windows.Forms.Padding((Px 4), (Px 2), (Px 4), 0)
    $l.Add_LinkClicked($onClick)
    return $l
}
$Footer.Controls.Add($StatusLabel, 0, 0); $Footer.Controls.Add($ProgressBar, 1, 0); $Footer.Controls.Add($FooterLinks, 2, 0)

$MainWrap = New-Object System.Windows.Forms.Panel
$MainWrap.Dock = 'Fill'
$MainWrap.BackColor = $Pal.Page
$MainWrap.Padding = New-Object System.Windows.Forms.Padding((Px 40), (Px 28), (Px 40), (Px 10))
$MainWrap.Controls.Add($Tabs)
$MainWrap.Controls.Add($Footer)

$form.Controls.Add($MainWrap)
$form.Controls.Add($Side)

# ================================================================ 分頁 1：一般清理

$lvClean = New-Object ZiUi.CheckList
$lvClean.Dock = 'Fill'
$lvClean.Font = $UiFont
$lvClean.NameFont = $FontRowName; $lvClean.DescFont = $FontRowDesc; $lvClean.SizeFont = $FontRowName
$lvClean.TextColor = $Pal.HeroText; $lvClean.MutedColor = $Pal.Muted; $lvClean.BoxColor = $Pal.Primary
$lvClean.BarOn = C '#6fbf97'; $lvClean.BarOff = C '#d3e9dc'; $lvClean.RowLine = $Pal.RowLine
function Update-CleanRatios {
    $max = 0
    foreach ($it in $lvClean.Items) { if ($it.Tag -and $it.Tag.Size -gt $max -and -not ($it.Tag.Admin -and -not $IsAdmin)) { $max = $it.Tag.Size } }
    foreach ($it in $lvClean.Items) {
        $r = 0; if ($max -gt 0 -and $it.Tag) { $r = $it.Tag.Size / $max }
        $it.Name = ([double]$r).ToString([System.Globalization.CultureInfo]::InvariantCulture)
    }
    $lvClean.Invalidate()
}

$lblDisk = New-Label ''
$lblAdmin = New-Label ''
$lblTask = New-Label ''

function Update-DiskInfo {
    try {
        $d = New-Object System.IO.DriveInfo($env:SystemDrive)
        $lblDisk.Text = (T '{0} 槽：剩 {1}，共 {2}（已用 {3:N0}%）') -f $env:SystemDrive.TrimEnd(':'), (Format-Size $d.AvailableFreeSpace), (Format-Size $d.TotalSize), (100 - 100.0 * $d.AvailableFreeSpace / $d.TotalSize)
        if ($d.AvailableFreeSpace / $d.TotalSize -lt 0.1) { $lblDisk.ForeColor = [System.Drawing.Color]::Firebrick } else { $lblDisk.ForeColor = [System.Drawing.Color]::Black }
        $lblCardTitle.Text = (T '{0} 槽空間') -f $env:SystemDrive.TrimEnd(':')
        $lblFreeBig.Text = (T '剩 {0}') -f (Format-Size $d.AvailableFreeSpace)
        $script:UsedPct = 100 - 100.0 * $d.AvailableFreeSpace / $d.TotalSize
        $lblDiskNote.Text = (T '共 {0}，已用 {1:N0}%') -f (Format-Size $d.TotalSize), $script:UsedPct
        Update-DiskBar
    } catch { $lblDisk.Text = '' }
}
function Update-AdminInfo {
    if ($IsAdmin) { $lblAdmin.Text = (T '｜目前權限：系統管理員') }
    else { $lblAdmin.Text = (T '｜目前權限：一般使用者（Windows 暫存、更新快取需要系統管理員）') }
}
function Update-TaskInfo {
    $t = $null
    try { $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop } catch { }
    if ($t) {
        $lblTask.Text = ((T '｜每週自動清理：{0} {1}') -f (Get-DayName $Settings.Day), $Settings.Time)
        if ($Lang -eq 'en') { $lblAutoSide.Text = 'Every ' + $Settings.Day.Substring(0, 3) + ' ' + $Settings.Time }
        else { $lblAutoSide.Text = '每' + ([string]$DayNamesZh[$Settings.Day]).Replace('星期', '週') + ' ' + $Settings.Time }
    } else {
        $lblTask.Text = (T '｜每週自動清理：未開啟（按「設定」開啟）')
        $lblAutoSide.Text = (T '未開啟')
    }
}

$btnScanClean = New-Button (T '掃描') {
    if (-not (Start-Busy (T '正在掃描暫存檔和快取…'))) { return }
    try {
        $lvClean.BeginUpdate(); $lvClean.Items.Clear(); $lvClean.EndUpdate()
        $lblEmpty.Visible = $false
        $cats = Get-CleanCategories
        $i = 0; $total = 0
        foreach ($c in $cats) {
            $i++; Set-Progress $i $cats.Count
            Set-Status ((T '正在掃描：{0}') -f $c.Name)
            $it = $null
            if ($c.Admin -and -not $IsAdmin) {
                $it = New-Item-LV @($c.Name, (T '需要系統管理員'), '', $c.Desc)
                $it.ForeColor = [System.Drawing.Color]::Gray
            } else {
                Measure-Cat $c
                $total += $c.Size
                $it = New-Item-LV @($c.Name, (Format-Size $c.Size), ('{0:N0}' -f $c.Count), $c.Desc)
                $it.Checked = $c.Default -and $c.Size -gt 0
            }
            $it.Tag = $c
            [void]$lvClean.Items.Add($it)
            Pump
        }
        $script:Scanned = $true; $script:Cleaned = $false
        Update-CleanRatios
        Update-CleanListLayout
        $btnScanClean.Text = (T '重新掃描')
        if ($NavButtons) { $NavButtons[0].Badge = Format-Size $total }
        Update-SelTotal
        Update-DiskInfo
        $msg = (T '掃描完成，可清出約 {0}。勾選要清的項目後按「清理勾選項目」。') -f (Format-Size $total)
    } finally { Stop-Busy $msg }
}

$btnDoClean = New-Button (T '清理勾選項目') {
    $items = @($lvClean.CheckedItems)
    if ($items.Count -eq 0) { Show-Info (T '請先按「掃描」，再勾選要清的項目。'); return }
    $items = @($items | Where-Object { -not ($_.Tag.Admin -and -not $IsAdmin) })
    $sum = 0; foreach ($it in $items) { $sum += $it.Tag.Size }
    if (-not (Confirm-Ask ((T '要清理 {0} 個項目（約 {1}）嗎？暫存檔和快取會直接刪除，程式需要時會自己重建。') -f $items.Count, (Format-Size $sum)))) { return }
    foreach ($it in $items) {
        $running = @()
        foreach ($p in $it.Tag.Procs) { if (Get-Process -Name $p -ErrorAction SilentlyContinue) { $running += $p } }
        if ($running.Count -gt 0) {
            if (-not (Confirm-Ask ((T '「{0}」的程式還開著，建議先關掉再清，不然有些檔案會清不掉。要繼續嗎？') -f $it.Tag.Name))) {
                $it.Checked = $false
            }
        }
    }
    $items = @($items | Where-Object { $_.Checked })
    if ($items.Count -eq 0) { return }
    if (-not (Start-Busy (T '正在清理…'))) { return }
    try {
        $freed = 0; $failed = 0; $i = 0
        foreach ($it in $items) {
            $i++; Set-Progress $i $items.Count
            Set-Status ((T '正在清理：{0}') -f $it.Tag.Name)
            $r = Clear-Cat $it.Tag
            $freed += $r[0]; $failed += $r[2]
            Measure-Cat $it.Tag
            $it.SubItems[1].Text = Format-Size $it.Tag.Size
            $it.SubItems[2].Text = '{0:N0}' -f $it.Tag.Count
            $it.Checked = $false
            Pump
        }
        $script:Cleaned = $true
        Update-CleanRatios
        Update-SelTotal
        Update-DiskInfo
        $msg = (T '清理完成，釋放了 {0}。') -f (Format-Size $freed)
        if ($failed -gt 0) { $msg += (T '有 {0} 個檔案正在使用中，已略過。') -f $failed }
    } finally { Stop-Busy $msg }
}

$DoElevate = {
    try {
        Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "{0}"' -f $ScriptPath)
        $form.Close()
    } catch { }
}

function Register-WeeklyClean([string]$day, [string]$time) {
    $action = New-ScheduledTaskAction -Execute (Join-Path $PSHOME 'powershell.exe') -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Auto' -f $ScriptPath)
    $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $day -At $time
    $ts = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 1)
    # 為了安全，排程一律用一般權限執行（只清你自己的暫存檔）。
    # 用最高權限執行放在使用者可修改資料夾裡的程式，等於讓任何能改這個檔案的程式取得系統管理員權限。
    $level = 'Limited'
    try { $pf = ([string]$env:ProgramFiles).TrimEnd('\') + '\'; if ($IsAdmin -and $ScriptPath.StartsWith($pf, 'OrdinalIgnoreCase')) { $level = 'Highest' } } catch { }
    $principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel $level
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $ts -Principal $principal -Description 'ZiClean weekly temp cleanup' -Force -ErrorAction Stop | Out-Null
    Write-Log ((T '開啟每週自動清理：{0} {1}') -f $day, $time)
}

function Show-SettingsDialog {
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = (T '設定') + ' - ' + $AppName
    $dlg.Font = $UiFont
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false
    $dlg.StartPosition = 'CenterParent'
    $dlg.AutoSize = $true; $dlg.AutoSizeMode = 'GrowAndShrink'
    $dlg.Padding = New-Object System.Windows.Forms.Padding((Px 16))

    $tl = New-Object System.Windows.Forms.TableLayoutPanel
    $tl.AutoSize = $true; $tl.ColumnCount = 2; $tl.Dock = 'Fill'

    $cmbLang = New-Object System.Windows.Forms.ComboBox
    $cmbLang.DropDownStyle = 'DropDownList'; $cmbLang.Width = Px 220
    [void]$cmbLang.Items.Add('中文（繁體）'); [void]$cmbLang.Items.Add('English')
    if ($Lang -eq 'en') { $cmbLang.SelectedIndex = 1 } else { $cmbLang.SelectedIndex = 0 }

    $exists = $null
    try { $exists = Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop } catch { }
    $chkAuto = New-Object System.Windows.Forms.CheckBox
    $chkAuto.Text = T '每週自動清暫存檔'
    $chkAuto.AutoSize = $true
    $chkAuto.Checked = [bool]$exists

    $cmbDay = New-Object System.Windows.Forms.ComboBox
    $cmbDay.DropDownStyle = 'DropDownList'; $cmbDay.Width = Px 220
    foreach ($d in $DayOrder) { [void]$cmbDay.Items.Add((Get-DayName $d)) }
    $cmbDay.SelectedIndex = [Math]::Max(0, [Array]::IndexOf($DayOrder, $Settings.Day))

    $dtp = New-Object System.Windows.Forms.DateTimePicker
    $dtp.Format = 'Custom'; $dtp.CustomFormat = 'HH:mm'; $dtp.ShowUpDown = $true; $dtp.Width = Px 120
    try { $dtp.Value = [DateTime]::Today.Add([TimeSpan]::Parse($Settings.Time)) } catch { $dtp.Value = [DateTime]::Today.AddHours(12) }

    $toggle = { $cmbDay.Enabled = $chkAuto.Checked; $dtp.Enabled = $chkAuto.Checked }
    $chkAuto.Add_CheckedChanged($toggle); & $toggle

    $note = New-Label (T '會清：使用者暫存、Windows 暫存、當機記錄、更新暫存、安裝殘留暫存。電腦那時沒開的話，下次開機後會補做。設定後請不要搬動程式的資料夾。')
    $note.MaximumSize = New-Object System.Drawing.Size((Px 420), 0)
    $note.ForeColor = [System.Drawing.Color]::DimGray
    $noteAdmin = New-Label ''
    if (-not $IsAdmin) { $noteAdmin.Text = T '目前不是系統管理員，自動清理只會清你自己的暫存檔。要連 Windows 暫存一起清，請以系統管理員開啟後再儲存一次設定。' }
    $noteAdmin.MaximumSize = New-Object System.Drawing.Size((Px 420), 0)
    $noteAdmin.ForeColor = [System.Drawing.Color]::Firebrick

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text = T '儲存'; $btnOk.AutoSize = $true; $btnOk.DialogResult = 'OK'
    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = T '取消'; $btnCancel.AutoSize = $true; $btnCancel.DialogResult = 'Cancel'
    $dlg.AcceptButton = $btnOk; $dlg.CancelButton = $btnCancel

    $tl.Controls.Add((New-Label (T '介面語言')), 0, 0); $tl.Controls.Add($cmbLang, 1, 0)
    $tl.Controls.Add($chkAuto, 0, 1); $tl.SetColumnSpan($chkAuto, 2)
    $tl.Controls.Add((New-Label (T '星期')), 0, 2); $tl.Controls.Add($cmbDay, 1, 2)
    $tl.Controls.Add((New-Label (T '時間')), 0, 3); $tl.Controls.Add($dtp, 1, 3)
    $tl.Controls.Add($note, 0, 4); $tl.SetColumnSpan($note, 2)
    $tl.Controls.Add($noteAdmin, 0, 5); $tl.SetColumnSpan($noteAdmin, 2)
    $btnRow = New-Flow @($btnOk, $btnCancel)
    $tl.Controls.Add($btnRow, 0, 6); $tl.SetColumnSpan($btnRow, 2)
    $dlg.Controls.Add($tl)

    if ($dlg.ShowDialog($form) -ne 'OK') { return }

    $newLang = 'zh'; if ($cmbLang.SelectedIndex -eq 1) { $newLang = 'en' }
    $Settings.Day = $DayOrder[$cmbDay.SelectedIndex]
    $Settings.Time = $dtp.Value.ToString('HH:mm')
    $langChanged = ($newLang -ne $Settings.Lang)
    $Settings.Lang = $newLang
    Save-Settings
    try {
        if ($chkAuto.Checked) { Register-WeeklyClean $Settings.Day $Settings.Time }
        elseif ($exists) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop; Write-Log (T '關閉每週自動清理') }
    } catch { Show-Info ((T '自動清理設定失敗：{0}') -f $_.Exception.Message) }
    Update-TaskInfo
    if ($langChanged) {
        $verb = 'Open'; if ($IsAdmin) { $verb = 'RunAs' }
        try {
            Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -Verb $verb -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "{0}"' -f $ScriptPath)
            $form.Close()
        } catch { Show-Info (T '語言會在下次開啟時套用。') }
    } else {
        Set-Status (T '設定已儲存。')
    }
}

$btnTask = New-Button (T '設定') { Show-SettingsDialog }

$DoShortcut = {
    try {
        $desk = [Environment]::GetFolderPath('Desktop')
        $ws = New-Object -ComObject WScript.Shell
        $lnk = $ws.CreateShortcut((Join-Path $desk "$AppName.lnk"))
        $lnk.TargetPath = Join-Path $PSHOME 'powershell.exe'
        $lnk.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "{0}"' -f $ScriptPath
        $lnk.WorkingDirectory = Split-Path $ScriptPath
        if (Test-Path -LiteralPath $AppIcon) { $lnk.IconLocation = $AppIcon + ',0' } else { $lnk.IconLocation = (Join-Path $env:SystemRoot 'System32\cleanmgr.exe') + ',0' }
        $lnk.Description = $AppName
        $lnk.Save()
        Show-Info (T '桌面捷徑建好了。')
    } catch { Show-Info ((T '建立失敗：{0}') -f $_.Exception.Message) }
}

$DoLog = {
    if (Test-Path -LiteralPath $LogFile) { Start-Process notepad.exe -ArgumentList ('"{0}"' -f $LogFile) } else { Show-Info (T '還沒有清理紀錄。') }
}

$script:Scanned = $false; $script:Cleaned = $false; $script:UsedPct = 0

# 上方：可清出的大數字（淺綠）＋ C 槽空間卡片
$btnDoClean.Font = $FontBtn
$btnDoClean.Padding = New-Object System.Windows.Forms.Padding((Px 14), 0, (Px 14), 0)
$btnDoClean.MinimumSize = New-Object System.Drawing.Size(0, (Px 48))
Set-FlatButton $btnDoClean $Pal.Clean $Pal.CleanText $null
$btnScanClean.Font = $FontBtn2
$btnScanClean.Padding = New-Object System.Windows.Forms.Padding((Px 8), 0, (Px 8), 0)
$btnScanClean.MinimumSize = New-Object System.Drawing.Size(0, (Px 48))
Set-FlatButton $btnScanClean $Pal.Hero $Pal.HeroText $Pal.HeroLine
$btnScanClean.HoverColor = C '#b2d9c3'

$hero = New-Object ZiUi.RoundPanel
$hero.Dock = 'Fill'; $hero.BackColor = $Pal.Hero; $hero.Radius = Px 16
$hero.Margin = New-Object System.Windows.Forms.Padding(0, 0, (Px 10), 0)
$lblHeroSub = New-Object System.Windows.Forms.Label
$lblHeroSub.Text = (T '勾選的項目可以清出'); $lblHeroSub.AutoSize = $true; $lblHeroSub.ForeColor = $Pal.HeroSub; $lblHeroSub.Font = $FontHeroSub
$lblHeroSub.BackColor = [System.Drawing.Color]::Transparent
$lblHeroSub.Location = New-Object System.Drawing.Point((Px 26), (Px 24))
$lblSelTotal = New-Object System.Windows.Forms.Label
$lblSelTotal.AutoSize = $true; $lblSelTotal.Font = $FontBig; $lblSelTotal.ForeColor = $Pal.HeroText
$lblSelTotal.BackColor = [System.Drawing.Color]::Transparent
$lblSelTotal.Location = New-Object System.Drawing.Point((Px 20), (Px 46))
$heroBtns = New-Object System.Windows.Forms.FlowLayoutPanel
$heroBtns.AutoSize = $true; $heroBtns.AutoSizeMode = 'GrowAndShrink'; $heroBtns.WrapContents = $false
$heroBtns.BackColor = [System.Drawing.Color]::Transparent
$heroBtns.Margin = New-Object System.Windows.Forms.Padding(0); $heroBtns.Padding = New-Object System.Windows.Forms.Padding(0)
$btnDoClean.Margin = New-Object System.Windows.Forms.Padding(0, 0, (Px 12), 0)
$btnScanClean.Margin = New-Object System.Windows.Forms.Padding(0)
$heroBtns.Controls.Add($btnDoClean); $heroBtns.Controls.Add($btnScanClean)
$hero.Controls.Add($lblHeroSub); $hero.Controls.Add($lblSelTotal); $hero.Controls.Add($heroBtns)
$hero.Add_Resize({ $heroBtns.Location = New-Object System.Drawing.Point((Px 28), ($hero.ClientSize.Height - (Px 26) - $heroBtns.Height)) })

$card = New-Object ZiUi.RoundPanel
$card.Dock = 'Fill'; $card.BackColor = [System.Drawing.Color]::White; $card.BorderColor = $Pal.CardLine; $card.Radius = Px 16
$card.Margin = New-Object System.Windows.Forms.Padding((Px 10), 0, 0, 0)
$lblCardTitle = New-Object System.Windows.Forms.Label
$lblCardTitle.AutoSize = $true; $lblCardTitle.Font = $FontBold; $lblCardTitle.ForeColor = $Pal.HeroText; $lblCardTitle.BackColor = [System.Drawing.Color]::Transparent
$lblCardTitle.Location = New-Object System.Drawing.Point((Px 22), (Px 22))
$lblFreeBig = New-Object System.Windows.Forms.Label
$lblFreeBig.AutoSize = $true; $lblFreeBig.Font = $FontMid; $lblFreeBig.ForeColor = $Pal.HeroText; $lblFreeBig.BackColor = [System.Drawing.Color]::Transparent
$lblFreeBig.Location = New-Object System.Drawing.Point((Px 19), (Px 50))
$barTrack = New-Object ZiUi.RoundPanel
$barTrack.BackColor = $Pal.DiskTrack; $barTrack.Radius = Px 7
$barTrack.Size = New-Object System.Drawing.Size((Px 200), (Px 14))
$barFill = New-Object ZiUi.RoundPanel
$barFill.Dock = 'Left'; $barFill.Width = 0; $barFill.BackColor = $Pal.Disk; $barFill.Radius = Px 7
$barTrack.Controls.Add($barFill)
$lblDiskNote = New-Object System.Windows.Forms.Label
$lblDiskNote.AutoSize = $true; $lblDiskNote.Font = $FontSmall; $lblDiskNote.ForeColor = $Pal.Muted; $lblDiskNote.BackColor = [System.Drawing.Color]::Transparent
$card.Controls.Add($lblCardTitle); $card.Controls.Add($lblFreeBig); $card.Controls.Add($barTrack); $card.Controls.Add($lblDiskNote)

function Update-DiskBar {
    $w = [int]($barTrack.Width * [Math]::Min(100, [Math]::Max(0, $script:UsedPct)) / 100)
    $barFill.Width = $w
    if ($script:Cleaned) { $barFill.BackColor = $Pal.DiskDone } else { $barFill.BackColor = $Pal.Disk }
}
$card.Add_Resize({
    $barTrack.Location = New-Object System.Drawing.Point((Px 24), ($lblFreeBig.Bottom + (Px 10)))
    $barTrack.Width = [Math]::Max((Px 40), $card.ClientSize.Width - (Px 48))
    $lblDiskNote.Location = New-Object System.Drawing.Point((Px 22), ($barTrack.Bottom + (Px 10)))
    Update-DiskBar
})

function Update-SelTotal {
    if (-not $script:Scanned) { $lblSelTotal.Text = (T '尚未掃描'); return }
    $sum = 0
    foreach ($it in $lvClean.CheckedItems) { if ($it.Tag -and -not ($it.Tag.Admin -and -not $IsAdmin)) { $sum += $it.Tag.Size } }
    if ($script:Cleaned -and $sum -eq 0) { $lblSelTotal.Text = (T '完成'); return }
    $lblSelTotal.Text = Format-Size $sum
}
$lvClean.Add_ItemChecked({ Update-SelTotal; Update-CleanRatios })
Update-SelTotal

$heroRow = New-Object System.Windows.Forms.TableLayoutPanel
$heroRow.ColumnCount = 2; $heroRow.RowCount = 1
$heroRow.BackColor = $Pal.Page
[void]$heroRow.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 64)))
[void]$heroRow.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 36)))
[void]$heroRow.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
$heroRow.Dock = 'Fill'
$heroRow.Height = Px 232
$heroRow.Controls.Add($hero, 0, 0); $heroRow.Controls.Add($card, 1, 0)

# 下方：一般清理清單卡片（標題＋說明＋每列兩行）
$cleanHead = New-Object System.Windows.Forms.Panel
$cleanHead.Dock = 'Top'; $cleanHead.Height = Px 58; $cleanHead.BackColor = [System.Drawing.Color]::Transparent
$lblCleanTitle = New-Object System.Windows.Forms.Label
$lblCleanTitle.Text = (T '一般清理'); $lblCleanTitle.AutoSize = $true; $lblCleanTitle.Font = $FontH1; $lblCleanTitle.ForeColor = $Pal.HeroText
$lblCleanTitle.BackColor = [System.Drawing.Color]::Transparent
$lblCleanTitle.Location = New-Object System.Drawing.Point((Px 20), (Px 14))
$lblCleanNote = New-Object System.Windows.Forms.Label
$lblCleanNote.Text = (T '暫存檔和快取直接刪除，程式需要時會自己重建；密碼、書籤、登入狀態都不會動')
$lblCleanNote.AutoSize = $true; $lblCleanNote.Font = $FontSmall; $lblCleanNote.ForeColor = $Pal.Muted; $lblCleanNote.BackColor = [System.Drawing.Color]::Transparent
$cleanHead.Controls.Add($lblCleanTitle); $cleanHead.Controls.Add($lblCleanNote)
$cleanHead.Add_Resize({
    $lblCleanNote.Location = New-Object System.Drawing.Point(($cleanHead.ClientSize.Width - $lblCleanNote.Width - (Px 20)), (Px 22))
    $lblCleanNote.Visible = ($lblCleanNote.Left -gt $lblCleanTitle.Right + (Px 20))
})
$cleanLine = New-Object System.Windows.Forms.Panel
$cleanLine.Dock = 'Top'; $cleanLine.Height = 1; $cleanLine.BackColor = $Pal.RowLine
$cleanCard = New-Card $null 0
$cleanCard.Padding = New-Object System.Windows.Forms.Padding(1, 0, 1, (Px 6))
$cleanCard.Controls.Add($lvClean)
$cleanCard.Controls.Add($cleanLine)
$cleanCard.Controls.Add($cleanHead)

$lblEmpty = New-Object System.Windows.Forms.Label
$lblEmpty.Text = (T '還沒掃描。按上面的「掃描」，看看可以清出多少空間。')
$lblEmpty.AutoSize = $true; $lblEmpty.ForeColor = $Pal.Muted; $lblEmpty.BackColor = [System.Drawing.Color]::White; $lblEmpty.Font = $FontNote14
$lvClean.Controls.Add($lblEmpty)
function Update-CleanListLayout {
    $lblEmpty.Visible = ($lvClean.Items.Count -eq 0)
    $lblEmpty.Location = New-Object System.Drawing.Point([int](($lvClean.ClientSize.Width - $lblEmpty.Width) / 2), [int]($lvClean.ClientSize.Height / 2 - $lblEmpty.Height))
}
$lvClean.Add_Resize({ Update-CleanListLayout })
Add-Page (T '一般清理') @($heroRow) $cleanCard '' -NoTitle

# ================================================================ 分頁 2：程式清單

$lvApps = New-ListView @((T '程式名稱'), (T '位置'), (T '最後使用'), (T '安裝日期'), (T '大小'), (T '發行者'), (T '建議')) @(220, 64, 104, 104, 112, 130, 200) $false
$lvApps.ShowItemToolTips = $true

function Get-UserAssistTimes {
    # UserAssist：Windows 記錄你從開始功能表／檔案總管開過哪些程式（不需要系統管理員）
    $map = @{}
    $known = @{
        '{6D809377-6AF0-444B-8957-A3773F02200E}' = $env:ProgramFiles
        '{7C5A40EF-A0FB-4BFC-874A-C0F2E0B9FA8E}' = ${env:ProgramFiles(x86)}
        '{F38BF404-1D43-42F2-9305-67DE0B28FC23}' = $env:SystemRoot
        '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}' = (Join-Path $env:SystemRoot 'System32')
        '{D65231B0-B2F1-4857-A4CE-A8E7C6EA7D27}' = (Join-Path $env:SystemRoot 'SysWOW64')
        '{A77F5D77-2E2B-44C3-A6A2-ABA601054A51}' = [Environment]::GetFolderPath('Programs')
        '{0139D44E-6AFE-49F2-8690-3DAFCAE6FFB8}' = [Environment]::GetFolderPath('CommonPrograms')
        '{9E3995AB-1F9C-4F13-B827-48B24B6C7174}' = (Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned')
        '{B4BFCC3A-DB2C-424C-B029-7FE99A87C641}' = [Environment]::GetFolderPath('Desktop')
        '{F1B32785-6FBA-4FCF-9D55-7B8E7F157091}' = $env:LOCALAPPDATA
        '{3EB685DB-65F9-4CF6-A03A-E3EF65729F3D}' = $env:APPDATA
    }
    $ws = $null; try { $ws = New-Object -ComObject WScript.Shell } catch { }
    $base = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\UserAssist'
    foreach ($k in (Get-ChildItem -Path $base -ErrorAction SilentlyContinue)) {
        $countKey = Join-Path $k.PSPath 'Count'
        $key = Get-Item -Path $countKey -ErrorAction SilentlyContinue
        if (-not $key) { continue }
        foreach ($name in $key.GetValueNames()) {
            $data = $key.GetValue($name)
            if (-not ($data -is [byte[]]) -or $data.Length -lt 68) { continue }
            $chars = $name.ToCharArray()
            for ($i = 0; $i -lt $chars.Length; $i++) {
                $c = [int]$chars[$i]
                if ($c -ge 65 -and $c -le 90) { $chars[$i] = [char](65 + (($c - 65 + 13) % 26)) }
                elseif ($c -ge 97 -and $c -le 122) { $chars[$i] = [char](97 + (($c - 97 + 13) % 26)) }
            }
            $path = -join $chars
            foreach ($g in $known.Keys) { if ($path.StartsWith($g, 'OrdinalIgnoreCase') -and $known[$g]) { $path = $known[$g] + $path.Substring($g.Length) } }
            if ($path -notmatch '^[A-Za-z]:\\') { continue }
            $ft = [BitConverter]::ToInt64($data, 60)
            if ($ft -le 0) { continue }
            try { $t = [DateTime]::FromFileTime($ft) } catch { continue }
            # 從開始功能表、工作列、桌面的捷徑開的程式，記錄的是捷徑：換成捷徑指向的程式
            if ($path -match '\.lnk$' -and $ws) {
                try { $tg = $ws.CreateShortcut($path).TargetPath; if ($tg) { $path = $tg } } catch { }
            }
            $p = $path.ToLowerInvariant()
            if (-not $map.ContainsKey($p) -or $map[$p] -lt $t) { $map[$p] = $t }
        }
    }
    return $map
}

function Get-PrefetchTimes {
    # Prefetch：Windows 每次執行程式都會更新（需要系統管理員才讀得到）
    $map = @{}
    $dir = Join-Path $env:SystemRoot 'Prefetch'
    foreach ($f in (Get-ChildItem -LiteralPath $dir -Filter '*.pf' -ErrorAction SilentlyContinue)) {
        $idx = $f.Name.LastIndexOf('-')
        if ($idx -le 0) { continue }
        $exe = $f.Name.Substring(0, $idx).ToLowerInvariant()
        if (-not $map.ContainsKey($exe) -or $map[$exe] -lt $f.LastWriteTime) { $map[$exe] = $f.LastWriteTime }
    }
    return $map
}

function Get-BamTimes {
    # BAM：Windows 10/11 記錄每個程式最後一次執行的時間（包含開機自動啟動、工作列開啟的程式）
    $map = @{}
    try {
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        if (-not ('PCSweeper.Dos' -as [type])) {
            Add-Type -Namespace PCSweeper -Name Dos -MemberDefinition '[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern uint QueryDosDevice(string name, System.Text.StringBuilder target, int max);'
        }
        $dev = @{}
        foreach ($d in [IO.DriveInfo]::GetDrives()) {
            $sb = New-Object System.Text.StringBuilder 260
            $l = $d.Name.Substring(0, 2)
            if ([PCSweeper.Dos]::QueryDosDevice($l, $sb, 260) -gt 0) { $dev[$sb.ToString().ToLowerInvariant()] = $l.ToLowerInvariant() }
        }
        foreach ($root in @('bam\State\UserSettings', 'bam\UserSettings')) {
            $key = Get-Item -Path ('HKLM:\SYSTEM\CurrentControlSet\Services\' + $root + '\' + $sid) -ErrorAction SilentlyContinue
            if (-not $key) { continue }
            foreach ($name in $key.GetValueNames()) {
                $data = $key.GetValue($name)
                if (-not ($data -is [byte[]]) -or $data.Length -lt 8) { continue }
                $p = $name.ToLowerInvariant()
                foreach ($dv in $dev.Keys) { if ($p.StartsWith($dv + '\')) { $p = $dev[$dv] + $p.Substring($dv.Length); break } }
                if ($p -notmatch '^[a-z]:\\') { continue }
                $ft = [BitConverter]::ToInt64($data, 0)
                if ($ft -le 0) { continue }
                try { $t = [DateTime]::FromFileTime($ft) } catch { continue }
                if (-not $map.ContainsKey($p) -or $map[$p] -lt $t) { $map[$p] = $t }
            }
        }
    } catch { }
    return $map
}

function Get-PathFromCommand([string]$cmd) {
    if (-not $cmd) { return $null }
    $cmd = $cmd.Trim()
    if ($cmd.StartsWith('"')) { $end = $cmd.IndexOf('"', 1); if ($end -gt 1) { return $cmd.Substring(1, $end - 1) } }
    $m = [regex]::Match($cmd, '^(.+?\.(exe|ico|dll))', 'IgnoreCase')
    if ($m.Success) { return $m.Groups[1].Value }
    return ($cmd -split ',')[0]
}

function Get-InstalledPrograms {
    $roots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall')
    $seen = @{}
    $list = @()
    foreach ($root in $roots) {
        foreach ($k in (Get-ChildItem -Path $root -ErrorAction SilentlyContinue)) {
            $p = Get-ItemProperty -Path $k.PSPath -ErrorAction SilentlyContinue
            if (-not $p -or -not $p.DisplayName) { continue }
            if ($p.SystemComponent -eq 1 -or $p.ParentKeyName -or $p.ReleaseType -match 'Update|Hotfix') { continue }
            if (-not $p.UninstallString) { continue }
            $id = '{0}|{1}' -f $p.DisplayName, $p.DisplayVersion
            if ($seen.ContainsKey($id)) { continue }
            $seen[$id] = $true
            $loc = $null
            if ($p.InstallLocation) { $loc = $p.InstallLocation.Trim().Trim('"').TrimEnd('\') }
            if (-not $loc) {
                $icon = Get-PathFromCommand $p.DisplayIcon
                if ($icon -and $icon -notmatch '\\Installer\\|\\system32\\' ) { $loc = Split-Path $icon -Parent -ErrorAction SilentlyContinue }
            }
            $date = $null
            if ($p.InstallDate -match '^\d{8}$') { try { $date = [DateTime]::ParseExact($p.InstallDate, 'yyyyMMdd', $null) } catch { } }
            $list += [pscustomobject]@{
                Name = $p.DisplayName; Version = $p.DisplayVersion; Publisher = $p.Publisher
                Size = [double]($p.EstimatedSize) * 1KB; InstallDate = $date; Location = $loc
                Uninstall = $p.UninstallString; LastUsed = $null; Advice = ''; LocMissing = $false; Running = $false; AtStartup = $false
            }
        }
    }
    return $list
}

$btnScanApps = New-Button (T '掃描已安裝的程式') {
    if (-not (Start-Busy (T '正在讀取已安裝的程式…'))) { return }
    try {
        $lvApps.BeginUpdate(); $lvApps.Items.Clear(); $lvApps.EndUpdate()
        $apps = Get-InstalledPrograms
        Set-Status (T '正在讀取程式的使用紀錄…')
        $ua = Get-UserAssistTimes
        $bam = Get-BamTimes
        foreach ($k in @($bam.Keys)) { if (-not $ua.ContainsKey($k) -or $ua[$k] -lt $bam[$k]) { $ua[$k] = $bam[$k] } }
        $pf = Get-PrefetchTimes
        $cut = (Get-Date).AddDays(-30)
        # 正在執行的程式、開機自動執行的程式，都算最近有在用
        $runningPaths = @()
        foreach ($pr in (Get-Process -ErrorAction SilentlyContinue)) { try { if ($pr.Path) { $runningPaths += $pr.Path.ToLowerInvariant() } } catch { } }
        # 正在執行的 Windows 服務（背景程式）也算
        try {
            foreach ($sv in (Get-CimInstance Win32_Service -Filter "State='Running'" -ErrorAction Stop)) {
                if ($sv.PathName) { $sp0 = Get-PathFromCommand ([string]$sv.PathName); if ($sp0) { $runningPaths += [Environment]::ExpandEnvironmentVariables($sp0).ToLowerInvariant() } }
            }
        } catch { }
        $startPaths = @()
        $runKeys = @(
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'),
            @('HKLM:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'),
            @('HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32'))
        foreach ($rk in $runKeys) {
            $key = Get-Item -Path $rk[0] -ErrorAction SilentlyContinue
            if (-not $key) { continue }
            foreach ($vn in $key.GetValueNames()) {
                if (-not (Test-BootEnabled $rk[1] $vn)) { continue }
                $sp = Get-PathFromCommand ([string]$key.GetValue($vn))
                if ($sp) { $startPaths += [Environment]::ExpandEnvironmentVariables($sp).ToLowerInvariant() }
            }
        }
        # 多個程式共用同一個安裝資料夾（例如 Program Files\Adobe）時，要路徑裡有程式自己的名字才算
        $locCount = @{}
        foreach ($a0 in $apps) { if ($a0.Location) { $lk = $a0.Location.ToLowerInvariant().TrimEnd('\'); if ($locCount.ContainsKey($lk)) { $locCount[$lk]++ } else { $locCount[$lk] = 1 } } }
        $pfRoots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA, $env:APPDATA, (Join-Path $env:LOCALAPPDATA 'Programs')) | Where-Object { $_ } | ForEach-Object { $_.ToLowerInvariant().TrimEnd('\') }
        function Test-Belongs([string]$pathLower, [string]$prefix, $nameTokens, [bool]$shared) {
            if (-not $pathLower.StartsWith($prefix)) { return $false }
            if (-not $shared) { return $true }
            foreach ($t in $nameTokens) { if ($pathLower.Contains($t)) { return $true } }
            return $false
        }
        $bootTime = $null
        try { $bootTime = (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime } catch { }
        $i = 0
        foreach ($a in $apps) {
            $i++; Set-Progress $i $apps.Count
            if ($i % 10 -eq 0) { Pump }
            $last = $null
            # 登記的位置是 exe 檔時，改用它所在的資料夾
            if ($a.Location -and (Test-Path -LiteralPath $a.Location -PathType Leaf)) { $a.Location = Split-Path -Parent $a.Location }
            if ($a.Location) {
                if (-not (Test-Path -LiteralPath $a.Location)) { $a.LocMissing = $true }
                else {
                    $lowLoc = $a.Location.ToLowerInvariant().TrimEnd('\')
                    $prefix = $lowLoc + '\'
                    $pubTokens = Get-Tokens $a.Publisher
                    $nameTokens = @(Get-Tokens $a.Name | Where-Object { $pubTokens -notcontains $_ -and $_ -notmatch '^[0-9]+$' })
                    $shared = ($locCount[$lowLoc] -gt 1) -or ($pfRoots -contains $lowLoc) -or ($lowLoc -like '*\onedrive*')
                    if ($nameTokens.Count -eq 0) { $shared = $false }
                    foreach ($rp in $runningPaths) { if (Test-Belongs $rp $prefix $nameTokens $shared) { $a.Running = $true; break } }
                    foreach ($sp in $startPaths) { if (Test-Belongs $sp $prefix $nameTokens $shared) { $a.AtStartup = $true; break } }
                    # 登記的位置是 Utils 之類的子資料夾時，往上一層看看（同樣要路徑裡有程式的名字）
                    if (-not $a.Running -and -not $a.AtStartup -and $nameTokens.Count -gt 0) {
                        $parent = Split-Path -Parent $lowLoc
                        if ($parent -and $parent.Length -gt 12 -and -not ($pfRoots -contains $parent)) {
                            $pp = $parent.TrimEnd('\') + '\'
                            foreach ($rp in $runningPaths) { if (Test-Belongs $rp $pp $nameTokens $true) { $a.Running = $true; break } }
                            if (-not $a.Running) { foreach ($sp in $startPaths) { if (Test-Belongs $sp $pp $nameTokens $true) { $a.AtStartup = $true; break } } }
                        }
                    }
                    foreach ($k in $ua.Keys) { if ((Test-Belongs $k $prefix $nameTokens $shared) -and ($null -eq $last -or $ua[$k] -gt $last)) { $last = $ua[$k] } }
                    if ($pf.Count -gt 0) {
                        $exes = @(Get-ChildItem -LiteralPath $a.Location -Filter '*.exe' -File -ErrorAction SilentlyContinue)
                        $exes += @(Get-ChildItem -LiteralPath $a.Location -Directory -ErrorAction SilentlyContinue | ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Filter '*.exe' -File -ErrorAction SilentlyContinue })
                        foreach ($e in $exes) {
                            if ($e.Name -match '^unins|uninst|setup|update') { continue }
                            $n = $e.Name.ToLowerInvariant()
                            if ($pf.ContainsKey($n) -and ($null -eq $last -or $pf[$n] -gt $last)) { $last = $pf[$n] }
                        }
                    }
                }
            }
            if ($a.Running) { $last = Get-Date }
            elseif ($a.AtStartup -and $bootTime -and ($null -eq $last -or $bootTime -gt $last)) { $last = $bootTime }
            $a.LastUsed = $last
            if ($a.LocMissing) { $a.Advice = (T '安裝資料夾已不存在，檔案已經不在硬碟上；可以解除安裝，把這筆紀錄清掉') }
            elseif ($last -and $last -lt $cut) { $a.Advice = (T '超過一個月沒有使用紀錄（僅供參考）') }
            elseif (-not $last -and $a.Location -and $a.InstallDate -and $a.InstallDate -lt $cut) { $a.Advice = (T '沒有使用紀錄') }
        }
        $sorted = $apps | Sort-Object @{ Expression = { if ($_.Advice) { 0 } else { 1 } } }, @{ Expression = { $_.Size }; Descending = $true }
        $lvApps.BeginUpdate()
        foreach ($a in $sorted) {
            $lu = (T '無法判斷'); if ($a.Running) { $lu = (T '正在執行') } elseif ($a.LastUsed) { $lu = $a.LastUsed.ToString('yyyy-MM-dd') } elseif ($a.Location -and -not $a.LocMissing) { $lu = (T '沒有紀錄') }
            $id = ''; if ($a.InstallDate) { $id = $a.InstallDate.ToString('yyyy-MM-dd') }
            $sz = ''; if ($a.LocMissing) { $sz = (T '僅剩紀錄') } elseif ($a.Size -gt 0) { $sz = Format-Size $a.Size }
            $drv = (T '不明')
            if ($a.Location -and $a.Location -match '^([A-Za-z]):') { $drv = (T '{0} 槽') -f $Matches[1].ToUpperInvariant() }
            $it = New-Item-LV @($a.Name, $drv, $lu, $id, $sz, [string]$a.Publisher, $a.Advice)
            if ($a.Location) { $it.ToolTipText = $a.Location }
            if ($a.Advice) { $it.BackColor = $WarnColor }
            $it.Tag = $a
            [void]$lvApps.Items.Add($it)
        }
        $lvApps.EndUpdate()
        $n = @($apps | Where-Object { $_.Advice }).Count
        $msg = (T '共 {0} 個程式，其中 {1} 個建議檢查（黃色）。選一個程式後按「解除安裝」。') -f $apps.Count, $n
        if (-not $IsAdmin) { $msg += (T '以系統管理員開啟可以抓到更準的使用時間。') }
    } finally { Stop-Busy $msg }
}

$btnUninstall = New-Button (T '解除安裝選取的程式') {
    if ($lvApps.SelectedItems.Count -eq 0) { Show-Info (T '請先點選一個程式。'); return }
    $a = $lvApps.SelectedItems[0].Tag
    if (-not (Confirm-Ask ((T '要解除安裝「{0}」嗎？會打開它自己的解除安裝程式，照畫面指示操作即可。') -f $a.Name))) { return }
    try {
        $u = $a.Uninstall
        if ($u -match 'msiexec' -and $u -match '(\{[0-9A-Fa-f\-]{36}\})') {
            Start-Process msiexec.exe -ArgumentList ('/x {0}' -f $Matches[1])
        } else {
            Start-Process cmd.exe -ArgumentList ('/c "{0}"' -f $u) -WindowStyle Hidden
        }
        Write-Log ((T '開啟解除安裝程式：{0}') -f $a.Name)
        Set-Status ((T '已開啟「{0}」的解除安裝程式。裝完後可以到「殘留檔案」分頁掃一下有沒有留下的資料夾。') -f $a.Name)
    } catch { Show-Info ((T '無法開啟解除安裝程式：{0}') -f $_.Exception.Message) }
}
$btnAppFolder = New-Button (T '開啟安裝資料夾') {
    if ($lvApps.SelectedItems.Count -eq 0) { return }
    Open-InExplorer $lvApps.SelectedItems[0].Tag.Location
}
Add-Page (T '程式清單') @((New-Flow @($btnScanApps, $btnUninstall, $btnAppFolder))) $lvApps (T '「最後使用」來自 Windows 的執行紀錄；「沒有紀錄」代表 Windows 沒記到，不一定是沒用過，例如只在背景跑的程式。不會自動移除任何程式。')

# ================================================================ 分頁 3：殘留檔案

$lvLeft = New-ListView @((T '資料夾'), (T '大小'), (T '最後修改'), (T '位置')) @(260, 100, 110, 560) $true

$LeftoverSkip = @(
    'microsoft*', 'windows*', 'common files', 'internet explorer', 'modifiablewindowsapps', 'package cache', 'packages',
    'temp', 'tmp', 'reference assemblies', 'msbuild', 'uninstall information', 'packagemanagement', 'powershell',
    'comms', 'connecteddevicesplatform', 'd3dscache', 'publishers', 'crashdumps', 'programs', 'desktop', 'documents',
    'start menu', 'templates', 'regid.*', 'ssh', 'usoprivate', 'usoshared', 'softwaredistribution', 'application data',
    'pcsweeper', 'history', 'temporary internet files', 'virtualstore', 'isolatedstorage', 'groupprotectedstorage',
    'pip', 'npm', 'npm-cache', 'yarn', 'nuget', 'squirreltemp', 'downloaded installations', '.identityservice',
    'identities', 'adobe', 'intel', 'nvidia*', 'amd', 'realtek', 'dell', 'hp', 'lenovo', 'asus', 'acer', 'msi',
    'chocolatey', 'ssh', 'gnupg', 'jupyter', 'ipython', 'conda', 'anaconda*', 'miniconda*', 'python*', 'node*',
    'git', 'github*', 'docker*', 'wsl', 'ollama', 'claude*', 'anthropic*', 'code', 'cursor', 'google', 'chrome',
    'mozilla', 'opera*', 'brave*', 'onedrive', 'dropbox', 'zoom', 'teams', 'skype', 'line', 'discord', 'steam',
    'fontcache', 'gamedvr', 'diagnosis', 'device stage', 'peerdistrepub', 'placeholdertilelogofolder', 'packagestaging',
    'elevateddiagnostics', 'assembly', 'cache', 'logs', 'fonts', 'themes', 'backup', 'downloaded program files', 'ms-ad')

function Test-Skip([string]$name) {
    $n = $name.ToLowerInvariant()
    foreach ($s in $LeftoverSkip) { if ($n -like $s) { return $true } }
    return $false
}
function Get-Tokens([string]$text) {
    $generic = @('inc', 'corp', 'corporation', 'ltd', 'llc', 'gmbh', 'software', 'the', 'technologies', 'technology',
        'company', 'limited', 'version', 'update', 'tools', 'and', 'for', 'x64', 'x86', 'bit', 'edition', 'free',
        'runtime', 'redistributable', 'driver', 'drivers', 'service', 'pack', 'microsoft', 'windows', 'system')
    $out = @()
    if (-not $text) { return $out }
    foreach ($w in ($text.ToLowerInvariant() -split '[^a-z0-9\u4e00-\u9fff]+')) {
        if ($w.Length -ge 4 -and $generic -notcontains $w) { $out += $w }
    }
    return $out
}

$btnScanLeft = New-Button (T '掃描殘留檔案') {
    if (-not (Start-Busy (T '正在比對已安裝的程式…'))) { return }
    try {
        $lvLeft.BeginUpdate(); $lvLeft.Items.Clear(); $lvLeft.EndUpdate()
        $apps = Get-InstalledPrograms
        $tokens = @{}
        $ownedPaths = New-Object System.Collections.Generic.List[string]
        foreach ($a in $apps) {
            foreach ($t in (Get-Tokens $a.Name)) { $tokens[$t] = $true }
            foreach ($t in (Get-Tokens $a.Publisher)) { $tokens[$t] = $true }
            if ($a.Location) { $ownedPaths.Add($a.Location.ToLowerInvariant()) }
            $u = Get-PathFromCommand $a.Uninstall
            if ($u -and $u -notmatch 'msiexec') { $ownedPaths.Add((Split-Path $u -Parent).ToLowerInvariant()) }
        }
        Set-Status (T '正在比對執行中的程式和服務…')
        foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) { try { if ($p.Path) { $ownedPaths.Add((Split-Path $p.Path -Parent).ToLowerInvariant()) } } catch { } }
        foreach ($s in (Get-CimInstance Win32_Service -ErrorAction SilentlyContinue)) {
            $sp = Get-PathFromCommand $s.PathName
            if ($sp -and $sp -match '^[A-Za-z]:\\') { $ownedPaths.Add((Split-Path $sp -Parent).ToLowerInvariant()) }
        }
        foreach ($k in (Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths' -ErrorAction SilentlyContinue)) {
            $v = (Get-ItemProperty -Path $k.PSPath -ErrorAction SilentlyContinue).'(default)'
            $vp = Get-PathFromCommand $v
            if ($vp -and $vp -match '^[A-Za-z]:\\') { $ownedPaths.Add((Split-Path $vp -Parent).ToLowerInvariant()) }
        }

        $roots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData, $env:LOCALAPPDATA, $env:APPDATA, (Join-Path $env:LOCALAPPDATA 'Programs')) |
            Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique
        $cands = @()
        foreach ($r in $roots) {
            $cands += @(Get-ChildItem -LiteralPath $r -Directory -Force -ErrorAction SilentlyContinue |
                Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) })
        }
        $cut = (Get-Date).AddDays(-30)
        $found = 0; $i = 0
        foreach ($d in $cands) {
            $i++; Set-Progress $i $cands.Count
            if ($i % 5 -eq 0) { Pump }
            if (Test-Skip $d.Name) { continue }
            $full = $d.FullName.ToLowerInvariant()
            $owned = $false
            foreach ($op in $ownedPaths) { if ($op -eq $full -or $op.StartsWith($full + '\')) { $owned = $true; break } }
            if ($owned) { continue }
            $norm = ($d.Name.ToLowerInvariant() -replace '[^a-z0-9\u4e00-\u9fff]', '')
            if ($norm.Length -lt 2) { continue }
            foreach ($t in $tokens.Keys) {
                if ($norm -eq $t -or ($t.Length -ge 4 -and $norm.Contains($t)) -or ($norm.Length -ge 4 -and $t.Contains($norm))) { $owned = $true; break }
            }
            if ($owned) { continue }
            Set-Status ((T '正在檢查：{0}') -f $d.FullName)
            $st = [SweepHelper]::DirStats($d.FullName)
            $newest = New-Object DateTime($st[2])
            if ($newest -gt $cut) { continue }   # 最近一個月還有在寫入，代表還有程式在用
            $it = New-Item-LV @($d.Name, (Format-Size $st[0]), $newest.ToString('yyyy-MM-dd'), $d.Parent.FullName)
            $it.Tag = [pscustomobject]@{ Path = $d.FullName; Size = $st[0] }
            [void]$lvLeft.Items.Add($it)
            $found++
        }
        $msg = (T '找到 {0} 個可能是解除安裝後留下的資料夾。預設都不勾，請確認是不再使用的程式再勾選。') -f $found
    } finally { Stop-Busy $msg }
}
$btnDelLeft = New-Button (T '把勾選的丟到資源回收筒') {
    $items = @($lvLeft.CheckedItems)
    if ($items.Count -eq 0) { Show-Info (T '沒有勾選任何資料夾。'); return }
    $sum = 0; foreach ($it in $items) { $sum += $it.Tag.Size }
    if (-not (Confirm-Ask ((T '要把 {0} 個資料夾（{1}）丟到資源回收筒嗎？') -f $items.Count, (Format-Size $sum)))) { return }
    if (-not (Start-Busy (T '正在丟到資源回收筒…'))) { return }
    try {
        $ok = 0; $i = 0
        foreach ($it in $items) {
            $i++; Set-Progress $i $items.Count
            if (Remove-ToRecycleBin $it.Tag.Path) { $ok++; $lvLeft.Items.Remove($it) }
            Pump
        }
        $msg = (T '已丟 {0} 個資料夾到資源回收筒。') -f $ok
        if ($ok -lt $items.Count) { $msg += (T '有些資料夾沒權限，可以用系統管理員重新開啟再試。') }
    } finally { Stop-Busy $msg }
}
$btnOpenLeft = New-Button (T '開啟資料夾') { if ($lvLeft.SelectedItems.Count -gt 0) { Open-InExplorer $lvLeft.SelectedItems[0].Tag.Path } }
$lvLeft.Add_DoubleClick({ if ($lvLeft.SelectedItems.Count -gt 0) { Open-InExplorer $lvLeft.SelectedItems[0].Tag.Path } })
Add-Page (T '殘留檔案') @((New-Flow @($btnScanLeft, $btnDelLeft, $btnOpenLeft))) $lvLeft (T '掃描 Program Files、ProgramData、AppData 裡對不到任何已安裝程式、而且超過一個月沒變動的資料夾。這是推測，可能有誤判，雙擊可以打開資料夾看內容。安裝暫存和記錄檔在「一般清理」裡。')

# ================================================================ 分頁 4：重複照片

$PhotoExt = @('.jpg', '.jpeg', '.png', '.bmp', '.gif', '.tif', '.tiff')
$txtPhotoDir = New-PathBox ([Environment]::GetFolderPath('MyPictures')) 420
$lvPhoto = New-ListView @((T '檔名'), (T '處理'), (T '解析度'), (T '大小'), (T '位置')) @(220, 80, 110, 90, 420) $true
$lvPhoto.ShowGroups = $true
$picPreview = New-Object System.Windows.Forms.PictureBox
$picPreview.Dock = 'Fill'
$picPreview.SizeMode = 'Zoom'
$picPreview.BackColor = [System.Drawing.Color]::FromArgb(245, 245, 245)
$lblPreview = New-Label (T '點選左邊的照片可以預覽')
$lblPreview.Dock = 'Bottom'
$split = New-Object System.Windows.Forms.SplitContainer
$split.Dock = 'Fill'
$split.Panel1.Controls.Add($lvPhoto)
$split.Panel2.Controls.Add($picPreview)
$split.Panel2.Controls.Add($lblPreview)
$form.Add_Shown({ try { $split.SplitterDistance = [int]($split.Width * 0.6) } catch { } })

function Show-Preview([string]$path, [string]$info) {
    try {
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $ms = New-Object System.IO.MemoryStream(, $bytes)
        $img = [System.Drawing.Image]::FromStream($ms)
        foreach ($pi in $img.PropertyItems) {
            if ($pi.Id -eq 0x0112) {
                switch ([SweepHelper]::ReadOrientation($pi.Value)) {
                    3 { $img.RotateFlip('Rotate180FlipNone') }
                    6 { $img.RotateFlip('Rotate90FlipNone') }
                    8 { $img.RotateFlip('Rotate270FlipNone') }
                }
            }
        }
        $old = $picPreview.Image
        $picPreview.Image = $img
        if ($old) { $old.Dispose() }
        $lblPreview.Text = $info
    } catch { $lblPreview.Text = (T '無法預覽這張照片') }
}
$lvPhoto.Add_SelectedIndexChanged({
    if ($lvPhoto.SelectedItems.Count -gt 0) {
        $t = $lvPhoto.SelectedItems[0].Tag
        Show-Preview $t.Path ((T '{0}｜{1}｜{2}') -f $t.Res, (Format-Size $t.Size), $t.Path)
    }
})
$lvPhoto.Add_DoubleClick({ if ($lvPhoto.SelectedItems.Count -gt 0) { Open-InExplorer $lvPhoto.SelectedItems[0].Tag.Path } })
$lvPhoto.Add_ItemChecked({
    param($s, $e)
    if ($e.Item.Tag) { if ($e.Item.Checked) { $e.Item.SubItems[1].Text = (T '刪除'); $e.Item.BackColor = [System.Drawing.Color]::White } else { $e.Item.SubItems[1].Text = (T '保留'); $e.Item.BackColor = $KeepColor } }
})

$btnScanPhoto = New-Button (T '掃描重複照片') {
    $roots = Get-ScanRoots $txtPhotoDir.Text
    if ($roots.Count -eq 0) { Show-Info (T '找不到資料夾，請按「瀏覽…」或「加入資料夾…」選擇。'); return }
    if (-not (Start-Busy (T '正在找照片…'))) { return }
    try {
        $lvPhoto.BeginUpdate(); $lvPhoto.Items.Clear(); $lvPhoto.Groups.Clear(); $lvPhoto.EndUpdate()
        $files = @(Get-FilesFromRoots $roots | Where-Object { $PhotoExt -contains $_.Extension.ToLowerInvariant() -and $_.Length -gt 0 -and -not [SweepHelper]::IsCloudOnly($_) })
        $sigs = New-Object 'System.Collections.Generic.List[PhotoSig]'
        $i = 0; $sw = [Diagnostics.Stopwatch]::StartNew()
        foreach ($f in $files) {
            $i++
            $sigs.Add([SweepHelper]::GetPhotoSig($f.FullName))
            if ($sw.ElapsedMilliseconds -gt 150) { Set-Progress $i $files.Count; Set-Status ((T '正在分析照片 {0} / {1}') -f $i, $files.Count); $sw.Restart() }
        }
        Set-Status (T '正在比對…')
        $groupIds = [SweepHelper]::GroupPhotos($sigs.ToArray(), 12, 6)
        $groups = @{}
        for ($k = 0; $k -lt $files.Count; $k++) {
            if (-not $sigs[$k].Ok) { continue }
            $g = $groupIds[$k]
            if (-not $groups.ContainsKey($g)) { $groups[$g] = New-Object System.Collections.ArrayList }
            [void]$groups[$g].Add($k)
        }
        $lvPhoto.BeginUpdate()
        $gn = 0; $dupBytes = 0; $dupCount = 0
        foreach ($g in $groups.Keys) {
            $members = $groups[$g]
            if ($members.Count -lt 2) { continue }
            $gn++
            # 保留解析度最高的；一樣的話保留檔案最大的（畫質通常比較好）
            $ordered = $members | Sort-Object @{ Expression = { [double]$sigs[$_].Width * $sigs[$_].Height }; Descending = $true }, @{ Expression = { $files[$_].Length }; Descending = $true }
            $grp = New-Object System.Windows.Forms.ListViewGroup(((T '第 {0} 組（{1} 張）') -f $gn, $members.Count))
            [void]$lvPhoto.Groups.Add($grp)
            $first = $true
            foreach ($k in $ordered) {
                $f = $files[$k]; $sg = $sigs[$k]
                $res = '{0} × {1}' -f $sg.Width, $sg.Height
                $it = New-Item-LV @($f.Name, '', $res, (Format-Size $f.Length), $f.DirectoryName)
                $it.Group = $grp
                $it.Tag = [pscustomobject]@{ Path = $f.FullName; Size = $f.Length; Res = $res }
                [void]$lvPhoto.Items.Add($it)
                $it.Checked = -not $first
                if ($first) { $it.SubItems[1].Text = (T '保留'); $it.BackColor = $KeepColor } else { $it.SubItems[1].Text = (T '刪除'); $dupBytes += $f.Length; $dupCount++ }
                $first = $false
            }
        }
        $lvPhoto.EndUpdate()
        $msg = (T '分析了 {0} 張照片，找到 {1} 組重複，可丟掉 {2} 張（{3}）。綠色是保留的那張。') -f $files.Count, $gn, $dupCount, (Format-Size $dupBytes)
    } finally { Stop-Busy $msg }
}
$btnDelPhoto = New-Button (T '把勾選的丟到資源回收筒') { Remove-CheckedDups $lvPhoto (T '照片') }
$rowPhoto = New-Flow @((New-Label (T '資料夾')), $txtPhotoDir, (New-Button (T '瀏覽…') { Select-Folder $txtPhotoDir }), (New-Button (T '加入資料夾…') { Add-Folder $txtPhotoDir }), $btnScanPhoto, $btnDelPhoto)
Add-Page (T '重複照片') @($rowPhoto) $split (T '比對照片的畫面內容，找出同一張照片的不同版本（例如原圖和被壓縮、縮小過的副本）。可以「加入資料夾」一起比對（例如電腦圖片＋手機備份），每組自動保留解析度最高、檔案最大的那張。手機請先把照片複製到電腦再掃。請看過預覽再清理。雲端（OneDrive）上還沒下載的照片會略過。')

# ================================================================ 分頁 5：重複檔案

$txtDupDir = New-PathBox (Get-ShellFolder 'Downloads' (Join-Path $env:USERPROFILE 'Downloads')) 420
$numDupMin = New-Number 100 0 1000000
$lvDup = New-ListView @((T '檔名'), (T '處理'), (T '大小'), (T '修改日期'), (T '位置')) @(260, 80, 90, 110, 480) $true
$lvDup.ShowGroups = $true
$lvDup.Add_ItemChecked({
    param($s, $e)
    if ($e.Item.Tag) { if ($e.Item.Checked) { $e.Item.SubItems[1].Text = (T '刪除'); $e.Item.BackColor = [System.Drawing.Color]::White } else { $e.Item.SubItems[1].Text = (T '保留'); $e.Item.BackColor = $KeepColor } }
})
$lvDup.Add_DoubleClick({ if ($lvDup.SelectedItems.Count -gt 0) { Open-InExplorer $lvDup.SelectedItems[0].Tag.Path } })

$btnScanDup = New-Button (T '掃描重複檔案') {
    $roots = Get-ScanRoots $txtDupDir.Text
    if ($roots.Count -eq 0) { Show-Info (T '找不到資料夾，請按「瀏覽…」或「加入資料夾…」選擇。'); return }
    if (-not (Start-Busy (T '正在列出檔案…'))) { return }
    try {
        $lvDup.BeginUpdate(); $lvDup.Items.Clear(); $lvDup.Groups.Clear(); $lvDup.EndUpdate()
        $min = [long]$numDupMin.Value * 1KB
        $files = @(Get-FilesFromRoots $roots | Where-Object { $_.Length -ge [Math]::Max(1, $min) -and -not [SweepHelper]::IsCloudOnly($_) })
        # 先用大小分組，大小一樣的才比內容
        $sizeMap = @{}
        foreach ($f in $files) {
            if (-not $sizeMap.ContainsKey($f.Length)) { $sizeMap[$f.Length] = New-Object System.Collections.ArrayList }
            [void]$sizeMap[$f.Length].Add($f)
        }
        $bySize = @($sizeMap.Values | Where-Object { $_.Count -gt 1 })
        $candCount = 0; foreach ($g in $bySize) { $candCount += $g.Count }
        $i = 0; $sw = [Diagnostics.Stopwatch]::StartNew()
        $byHash = @{}
        foreach ($sg in $bySize) {
            $partial = @{}
            foreach ($f in $sg) {
                $i++
                if ($sw.ElapsedMilliseconds -gt 150) { Set-Progress $i $candCount; Set-Status ((T '正在比對內容 {0} / {1}') -f $i, $candCount); $sw.Restart() }
                $h = [SweepHelper]::HashFile($f.FullName, 65536)
                if (-not $h) { continue }
                if (-not $partial.ContainsKey($h)) { $partial[$h] = New-Object System.Collections.ArrayList }
                [void]$partial[$h].Add($f)
            }
            foreach ($pl in $partial.Values) {
                if ($pl.Count -lt 2) { continue }
                foreach ($f in $pl) {
                    $full = $f.FullName
                    $h = $f.Length.ToString() + ':' + [SweepHelper]::HashFile($full, 0)
                    if (-not $byHash.ContainsKey($h)) { $byHash[$h] = New-Object System.Collections.ArrayList }
                    [void]$byHash[$h].Add($f)
                    Pump
                }
            }
        }
        $lvDup.BeginUpdate()
        $gn = 0; $dupBytes = 0; $dupCount = 0
        foreach ($h in $byHash.Keys) {
            $members = $byHash[$h]
            if ($members.Count -lt 2 -or $h.EndsWith(':')) { continue }
            $gn++
            # 保留最早的那份（通常是原始檔），其他預設勾選
            $ordered = $members | Sort-Object LastWriteTime, @{ Expression = { $_.FullName.Length } }
            $grp = New-Object System.Windows.Forms.ListViewGroup(((T '第 {0} 組（{1} 個，每個 {2}）') -f $gn, $members.Count, (Format-Size $members[0].Length)))
            [void]$lvDup.Groups.Add($grp)
            $first = $true
            foreach ($f in $ordered) {
                $it = New-Item-LV @($f.Name, '', (Format-Size $f.Length), $f.LastWriteTime.ToString('yyyy-MM-dd'), $f.DirectoryName)
                $it.Group = $grp
                $it.Tag = [pscustomobject]@{ Path = $f.FullName; Size = $f.Length }
                [void]$lvDup.Items.Add($it)
                $it.Checked = -not $first
                if ($first) { $it.SubItems[1].Text = (T '保留'); $it.BackColor = $KeepColor } else { $dupBytes += $f.Length; $dupCount++ }
                $first = $false
            }
        }
        $lvDup.EndUpdate()
        $msg = (T '比對了 {0} 個檔案，找到 {1} 組內容完全一樣的檔案，可丟掉 {2} 個（{3}）。') -f $files.Count, $gn, $dupCount, (Format-Size $dupBytes)
    } finally { Stop-Busy $msg }
}
$btnDelDup = New-Button (T '把勾選的丟到資源回收筒') { Remove-CheckedDups $lvDup (T '檔案') }
$rowDup = New-Flow @((New-Label (T '資料夾')), $txtDupDir, (New-Button (T '瀏覽…') { Select-Folder $txtDupDir }), (New-Button (T '加入資料夾…') { Add-Folder $txtDupDir }), (New-Label (T '只找大於')), $numDupMin, (New-Label (T 'KB 的檔案')), $btnScanDup, $btnDelDup)
Add-Page (T '重複檔案') @($rowDup) $lvDup (T '逐位元比對內容，只有內容完全一樣才算重複（檔名不同也抓得到）。可以加入多個資料夾一起比對。每組保留最早的那份。雲端上還沒下載的檔案會略過。')

# ================================================================ 分頁 6：大型與舊檔案

$txtBigDir = New-PathBox (Get-ShellFolder 'Downloads' (Join-Path $env:USERPROFILE 'Downloads'))
$numBigMB = New-Number 100 1 1000000
$numOldDays = New-Number 365 1 10000
$lvBig = New-ListView @((T '檔名'), (T '大小'), (T '最後修改'), (T '原因'), (T '位置')) @(280, 90, 110, 160, 440) $true
$lvBig.Add_DoubleClick({ if ($lvBig.SelectedItems.Count -gt 0) { Open-InExplorer $lvBig.SelectedItems[0].Tag.Path } })
$btnScanBig = New-Button (T '掃描') {
    $root = $txtBigDir.Text
    if (-not (Test-Path -LiteralPath $root)) { Show-Info (T '資料夾不存在。'); return }
    if (-not (Start-Busy (T '正在掃描…'))) { return }
    try {
        $lvBig.BeginUpdate(); $lvBig.Items.Clear()
        $minB = [long]$numBigMB.Value * 1MB
        $cut = (Get-Date).AddDays(-[int]$numOldDays.Value)
        $hits = @([SweepHelper]::ListFiles($root, '*', $true) | Where-Object { $_.Length -ge $minB -or $_.LastWriteTime -lt $cut } | Sort-Object Length -Descending)
        $sum = 0
        foreach ($f in $hits) {
            $why = @()
            if ($f.Length -ge $minB) { $why += (T '大檔案') }
            if ($f.LastWriteTime -lt $cut) { $why += ((T '超過 {0} 天沒動') -f [int]$numOldDays.Value) }
            $it = New-Item-LV @($f.Name, (Format-Size $f.Length), $f.LastWriteTime.ToString('yyyy-MM-dd'), ($why -join (T '、')), $f.DirectoryName)
            $it.Tag = [pscustomobject]@{ Path = $f.FullName; Size = $f.Length }
            [void]$lvBig.Items.Add($it)
            $sum += $f.Length
        }
        $lvBig.EndUpdate()
        $msg = (T '找到 {0} 個檔案，共 {1}。預設都不勾，請自己決定要不要丟。') -f $hits.Count, (Format-Size $sum)
    } finally { Stop-Busy $msg }
}
$btnDelBig = New-Button (T '把勾選的丟到資源回收筒') {
    $items = @($lvBig.CheckedItems)
    if ($items.Count -eq 0) { Show-Info (T '沒有勾選任何檔案。'); return }
    $sum = 0; foreach ($it in $items) { $sum += $it.Tag.Size }
    if (-not (Confirm-Ask ((T '要把 {0} 個檔案（{1}）丟到資源回收筒嗎？') -f $items.Count, (Format-Size $sum)))) { return }
    if (-not (Start-Busy (T '正在丟到資源回收筒…'))) { return }
    try {
        $ok = 0; $i = 0
        foreach ($it in $items) { $i++; Set-Progress $i $items.Count; if (Remove-ToRecycleBin $it.Tag.Path) { $ok++; $lvBig.Items.Remove($it) }; Pump }
        $msg = (T '已丟 {0} 個檔案到資源回收筒。') -f $ok
    } finally { Stop-Busy $msg }
}
$rowBig = New-Flow @((New-Label (T '資料夾')), $txtBigDir, (New-Button (T '瀏覽…') { Select-Folder $txtBigDir }), (New-Label (T '大於')), $numBigMB, (New-Label (T 'MB，或超過')), $numOldDays, (New-Label (T '天沒修改')), $btnScanBig, $btnDelBig)
Add-Page (T '大型與舊檔案') @($rowBig) $lvBig (T '只列出來給你看，預設都不勾。雙擊可以在檔案總管打開位置。')

# ================================================================ 分頁 7：失效捷徑

$lvLnk = New-ListView @((T '捷徑'), (T '指向'), (T '狀態'), (T '位置')) @(220, 420, 130, 360) $true
$btnScanLnk = New-Button (T '掃描失效捷徑') {
    if (-not (Start-Busy (T '正在檢查捷徑…'))) { return }
    try {
        $lvLnk.BeginUpdate(); $lvLnk.Items.Clear()
        $ws = New-Object -ComObject WScript.Shell
        $dirs = @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory'),
                  [Environment]::GetFolderPath('StartMenu'), [Environment]::GetFolderPath('CommonStartMenu'),
                  (Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch')) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique
        $n = 0
        foreach ($d in $dirs) {
            foreach ($f in [SweepHelper]::ListFiles($d, '*.lnk', $true)) {
                try { $target = $ws.CreateShortcut($f.FullName).TargetPath } catch { continue }
                if (-not $target -or $target -notmatch '^[A-Za-z]:\\') { continue }
                if (Test-Path -LiteralPath $target) { continue }
                $drive = $target.Substring(0, 3)
                $state = (T '目標不存在')
                $check = $true
                if (-not (Test-Path -LiteralPath $drive)) { $state = (T '磁碟沒接上'); $check = $false }
                $it = New-Item-LV @($f.BaseName, $target, $state, $f.DirectoryName)
                $it.Tag = [pscustomobject]@{ Path = $f.FullName; Size = $f.Length }
                $it.Checked = $check
                [void]$lvLnk.Items.Add($it)
                $n++
            }
            Pump
        }
        $lvLnk.EndUpdate()
        $msg = (T '找到 {0} 個失效的捷徑。指向外接硬碟的捷徑可能只是硬碟沒接上，預設不勾。') -f $n
    } finally { Stop-Busy $msg }
}
$btnDelLnk = New-Button (T '把勾選的丟到資源回收筒') {
    $items = @($lvLnk.CheckedItems)
    if ($items.Count -eq 0) { Show-Info (T '沒有勾選任何捷徑。'); return }
    if (-not (Confirm-Ask ((T '要把 {0} 個失效捷徑丟到資源回收筒嗎？') -f $items.Count))) { return }
    $ok = 0
    foreach ($it in $items) { if (Remove-ToRecycleBin $it.Tag.Path) { $ok++; $lvLnk.Items.Remove($it) } }
    $msg = (T '已丟 {0} 個捷徑到資源回收筒。') -f $ok
    if ($ok -lt $items.Count) { $msg += (T '公用桌面和公用開始功能表的捷徑需要系統管理員。') }
    Set-Status $msg
}
Add-Page (T '失效捷徑') @((New-Flow @($btnScanLnk, $btnDelLnk))) $lvLnk (T '檢查桌面和開始功能表裡指向已經不存在的程式或檔案的捷徑，通常是解除安裝後留下的。')

# ================================================================ 分頁 8：開機啟動

$lvBoot = New-ListView @((T '名稱'), (T '狀態'), (T '指令'), (T '來源')) @(220, 80, 560, 260) $false
$BootSources = @(
    @{ Kind = 'reg'; Key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'; Label = (T '目前使用者'); Admin = $false },
    @{ Kind = 'reg'; Key = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'; Label = (T '所有使用者'); Admin = $true },
    @{ Kind = 'reg'; Key = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32'; Label = (T '所有使用者（32 位元）'); Admin = $true },
    @{ Kind = 'dir'; Key = [Environment]::GetFolderPath('Startup'); Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder'; Label = (T '啟動資料夾（目前使用者）'); Admin = $false },
    @{ Kind = 'dir'; Key = [Environment]::GetFolderPath('CommonStartup'); Approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder'; Label = (T '啟動資料夾（所有使用者）'); Admin = $true }
)
function Test-BootEnabled([string]$approvedKey, [string]$name) {
    try {
        $v = (Get-ItemProperty -Path $approvedKey -Name $name -ErrorAction Stop).$name
        if ($v -is [byte[]] -and $v.Length -gt 0) { return (($v[0] -band 1) -eq 0) }
    } catch { }
    return $true
}
function Update-BootList {
    $lvBoot.BeginUpdate(); $lvBoot.Items.Clear()
    foreach ($src in $BootSources) {
        $entries = @()
        if ($src.Kind -eq 'reg') {
            $key = Get-Item -Path $src.Key -ErrorAction SilentlyContinue
            if ($key) { foreach ($n in $key.GetValueNames()) { if ($n) { $entries += [pscustomobject]@{ Name = $n; Cmd = [string]$key.GetValue($n) } } } }
        } elseif ($src.Key -and (Test-Path -LiteralPath $src.Key)) {
            foreach ($f in (Get-ChildItem -LiteralPath $src.Key -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' })) {
                $entries += [pscustomobject]@{ Name = $f.Name; Cmd = $f.FullName }
            }
        }
        foreach ($e in $entries) {
            $on = Test-BootEnabled $src.Approved $e.Name
            $state = (T '停用'); if ($on) { $state = (T '啟用') }
            $it = New-Item-LV @($e.Name, $state, $e.Cmd, $src.Label)
            if (-not $on) { $it.ForeColor = [System.Drawing.Color]::Gray }
            $it.Tag = [pscustomobject]@{ Name = $e.Name; Approved = $src.Approved; Admin = $src.Admin }
            [void]$lvBoot.Items.Add($it)
        }
    }
    $lvBoot.EndUpdate()
}
function Set-BootEnabled($tag, [bool]$enable) {
    if ($tag.Admin -and -not $IsAdmin) { return $false }
    try {
        if (-not (Test-Path -Path $tag.Approved)) { New-Item -Path $tag.Approved -Force | Out-Null }
        $bytes = New-Object byte[] 12
        if ($enable) { $bytes[0] = 2 }
        else {
            $bytes[0] = 3
            [Array]::Copy([BitConverter]::GetBytes((Get-Date).ToFileTime()), 0, $bytes, 4, 8)
        }
        Set-ItemProperty -Path $tag.Approved -Name $tag.Name -Value $bytes -Type Binary -ErrorAction Stop
        $word = (T '啟用'); if (-not $enable) { $word = (T '停用') }
        Write-Log ((T '{0}開機啟動項目：{1}') -f $word, $tag.Name)
        return $true
    } catch { return $false }
}
$btnBootOff = New-Button (T '停用選取的項目') {
    if ($lvBoot.SelectedItems.Count -eq 0) { Show-Info (T '請先點選一個項目。'); return }
    $t = $lvBoot.SelectedItems[0].Tag
    if (-not (Set-BootEnabled $t $false)) { Show-Info (T '這個項目需要系統管理員才能修改。'); return }
    Update-BootList; Set-Status ((T '已停用「{0}」，下次開機就不會自動執行。') -f $t.Name)
}
$btnBootOn = New-Button (T '啟用選取的項目') {
    if ($lvBoot.SelectedItems.Count -eq 0) { Show-Info (T '請先點選一個項目。'); return }
    $t = $lvBoot.SelectedItems[0].Tag
    if (-not (Set-BootEnabled $t $true)) { Show-Info (T '這個項目需要系統管理員才能修改。'); return }
    Update-BootList; Set-Status ((T '已啟用「{0}」。') -f $t.Name)
}
Add-Page (T '開機啟動') @((New-Flow @((New-Button (T '重新整理') { Update-BootList }), $btnBootOff, $btnBootOn))) $lvBoot (T '開機時自動執行的程式越多，開機越慢。停用和工作管理員的「啟動應用程式」是同一個設定，隨時可以再啟用，不會刪除程式。防毒、觸控板、音效驅動這類建議保持啟用。')

# ================================================================ 分頁 9：空間分析

$txtSpaceDir = New-PathBox $env:USERPROFILE 420
$lvSpace = New-ListView @((T '資料夾'), (T '大小'), (T '檔案數'), (T '佔比')) @(380, 110, 100, 100) $false
function Invoke-SpaceScan {
    $root = $txtSpaceDir.Text
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { Show-Info (T '資料夾不存在。'); return }
    if (-not (Start-Busy (T '正在計算資料夾大小…'))) { return }
    try {
        $lvSpace.BeginUpdate(); $lvSpace.Items.Clear(); $lvSpace.EndUpdate()
        $rows = @()
        $subs = @(Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue | Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) })
        $i = 0
        foreach ($d in $subs) {
            $i++; Set-Progress $i ($subs.Count + 1)
            Set-Status ((T '正在計算：{0}') -f $d.FullName)
            $st = [SweepHelper]::DirStats($d.FullName)
            $rows += [pscustomobject]@{ Name = $d.Name; Path = $d.FullName; Size = $st[0]; Count = $st[1] }
        }
        $own = [SweepHelper]::Measure($root, '*', $false, 0)
        $rows += [pscustomobject]@{ Name = (T '（這一層的檔案）'); Path = $null; Size = $own[0]; Count = $own[1] }
        $total = ($rows | Measure-Object Size -Sum).Sum
        $lvSpace.BeginUpdate()
        foreach ($r in ($rows | Sort-Object Size -Descending)) {
            $pct = 0; if ($total -gt 0) { $pct = 100.0 * $r.Size / $total }
            $it = New-Item-LV @($r.Name, (Format-Size $r.Size), ('{0:N0}' -f $r.Count), ('{0:N1}%' -f $pct))
            $it.Tag = $r
            [void]$lvSpace.Items.Add($it)
        }
        $lvSpace.EndUpdate()
        $msg = (T '{0} 共 {1}。雙擊資料夾可以往下看。') -f $root, (Format-Size $total)
    } finally { Stop-Busy $msg }
}
$lvSpace.Add_DoubleClick({
    if ($lvSpace.SelectedItems.Count -gt 0 -and $lvSpace.SelectedItems[0].Tag.Path) {
        $txtSpaceDir.Text = $lvSpace.SelectedItems[0].Tag.Path
        Invoke-SpaceScan
    }
})
$btnUp = New-Button (T '上一層') {
    $p = Split-Path $txtSpaceDir.Text -Parent
    if ($p) { $txtSpaceDir.Text = $p; Invoke-SpaceScan }
}
$btnOpenSpace = New-Button (T '在檔案總管開啟') { Open-InExplorer $txtSpaceDir.Text }
$rowSpace = New-Flow @((New-Label (T '資料夾')), $txtSpaceDir, (New-Button (T '瀏覽…') { Select-Folder $txtSpaceDir }), (New-Button (T '分析') { Invoke-SpaceScan }), $btnUp, $btnOpenSpace)
Add-Page (T '空間分析') @($rowSpace) $lvSpace (T '看哪些資料夾最佔空間。只是計算大小，不會刪任何東西。OneDrive 上的檔案以雲端大小計算，不會觸發下載。')

# ================================================================ 分頁 10：硬碟優化

$lvDisk = New-ListView @((T '磁碟'), (T '類型'), (T '容量'), (T '剩餘'), (T '健康狀態'), (T '建議')) @(160, 90, 100, 120, 100, 520) $false
$script:OptJob = $null
$script:OptStart = $null
$OptTimer = New-Object System.Windows.Forms.Timer
$OptTimer.Interval = 1000

function Get-DiskRows {
    $rows = @()
    $phys = @{}
    try { foreach ($pd in (Get-PhysicalDisk -ErrorAction Stop)) { $phys[[string]$pd.DeviceId] = $pd } } catch { }
    foreach ($v in (Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Fixed' } | Sort-Object DriveLetter)) {
        $media = (T '不明'); $health = (T '不明')
        try {
            $part = Get-Partition -DriveLetter $v.DriveLetter -ErrorAction Stop | Select-Object -First 1
            $pd = $phys[[string]$part.DiskNumber]
            if ($pd) {
                $media = [string]$pd.MediaType
                if ($media -eq 'Unspecified') { $media = (T '不明') }
                switch ([string]$pd.HealthStatus) { 'Healthy' { $health = (T '良好') } 'Warning' { $health = (T '警告') } 'Unhealthy' { $health = (T '異常') } default { $health = [string]$pd.HealthStatus } }
            }
        } catch { }
        $freePct = 0; if ($v.Size -gt 0) { $freePct = 100.0 * $v.SizeRemaining / $v.Size }
        $advice = @()
        if ($health -eq (T '警告') -or $health -eq (T '異常')) { $advice += (T '硬碟健康有狀況，請先備份重要資料') }
        if ($freePct -lt 15) { $advice += (T '剩餘空間不到 15%，會拖慢速度，建議先清理') }
        if ($media -eq 'SSD') { $advice += (T '固態硬碟：執行 TRIM（不需要重組）') }
        elseif ($media -eq 'HDD') { $advice += (T '傳統硬碟：重組可以讓讀取變快') }
        else { $advice += (T '按「優化」會由 Windows 自動判斷要 TRIM 還是重組') }
        $rows += [pscustomobject]@{ Letter = [string]$v.DriveLetter; Label = $v.FileSystemLabel; Media = $media; Size = $v.Size; Free = $v.SizeRemaining; FreePct = $freePct; Health = $health; Advice = ($advice -join (T '；')) }
    }
    return $rows
}
function Update-DiskList {
    $lvDisk.BeginUpdate(); $lvDisk.Items.Clear()
    foreach ($r in (Get-DiskRows)) {
        $name = '{0}:' -f $r.Letter; if ($r.Label) { $name += ' ' + $r.Label }
        $it = New-Item-LV @($name, $r.Media, (Format-Size $r.Size), ((T '{0}（{1:N0}%）') -f (Format-Size $r.Free), $r.FreePct), $r.Health, $r.Advice)
        if ($r.FreePct -lt 15 -or $r.Health -ne (T '良好') -and $r.Health -ne (T '不明')) { $it.BackColor = $WarnColor }
        $it.Tag = $r
        [void]$lvDisk.Items.Add($it)
    }
    $lvDisk.EndUpdate()
}
$OptTimer.Add_Tick({
    if (-not $script:OptJob) { $OptTimer.Stop(); return }
    $sec = [int]((Get-Date) - $script:OptStart).TotalSeconds
    if ($script:OptJob.State -eq 'Running' -or $script:OptJob.State -eq 'NotStarted') {
        $StatusLabel.Text = (T '正在優化 {0}: 槽，已經過 {1} 分 {2} 秒。可以繼續用電腦，但先不要關掉這個視窗。') -f $script:OptJob.Name, [int][Math]::Floor($sec / 60), ($sec % 60)
        return
    }
    $OptTimer.Stop()
    $letter = $script:OptJob.Name
    $err = $script:OptJob.ChildJobs[0].Error
    Receive-Job $script:OptJob -ErrorAction SilentlyContinue | Out-Null
    $failed = ($script:OptJob.State -eq 'Failed' -or ($err -and $err.Count -gt 0))
    Remove-Job $script:OptJob -Force -ErrorAction SilentlyContinue
    $script:OptJob = $null
    $btnOptimize.Enabled = $true
    if ($failed) {
        $m = ''; if ($err -and $err.Count -gt 0) { $m = $err[0].ToString() }
        Write-Log ((T '優化 {0}: 槽失敗：{1}') -f $letter, $m)
        Set-Status ((T '{0}: 槽優化沒有完成：{1}') -f $letter, $m)
    } else {
        Write-Log ((T '優化 {0}: 槽完成，花了 {1} 秒') -f $letter, $sec)
        Set-Status ((T '{0}: 槽優化完成，花了 {1} 分 {2} 秒。') -f $letter, [int][Math]::Floor($sec / 60), ($sec % 60))
    }
    Update-DiskList
})
$btnOptimize = New-Button (T '優化選取的磁碟') {
    if ($script:OptJob) { Show-Info (T '已經有磁碟正在優化，請等它完成。'); return }
    if ($lvDisk.SelectedItems.Count -eq 0) { Show-Info (T '請先點選一個磁碟。'); return }
    if (-not $IsAdmin) { Show-Info (T '優化磁碟需要系統管理員。請到「一般清理」按「以系統管理員重新開啟」。'); return }
    $r = $lvDisk.SelectedItems[0].Tag
    $what = (T 'Windows 會自動選擇 TRIM 或重組')
    if ($r.Media -eq 'SSD') { $what = (T '固態硬碟會執行 TRIM，通常一分鐘內完成') }
    elseif ($r.Media -eq 'HDD') { $what = (T '傳統硬碟會執行重組，可能要幾十分鐘到一兩個小時，期間電腦會比較慢') }
    if (-not (Confirm-Ask ((T '要優化 {0}: 槽嗎？{1}。這是 Windows 內建的功能，不會刪除任何檔案。') -f $r.Letter, $what))) { return }
    $script:OptStart = Get-Date
    $script:OptJob = Start-Job -Name $r.Letter -ScriptBlock { param($l) Optimize-Volume -DriveLetter $l -ErrorAction Stop } -ArgumentList $r.Letter
    $btnOptimize.Enabled = $false
    Write-Log ((T '開始優化 {0}: 槽（{1}）') -f $r.Letter, $r.Media)
    $OptTimer.Start()
}
$btnOpenDfrgui = New-Button (T '開啟 Windows 磁碟重組工具') { try { Start-Process dfrgui.exe } catch { } }
Add-Page (T '硬碟優化') @((New-Flow @((New-Button (T '重新整理') { Update-DiskList }), $btnOptimize, $btnOpenDfrgui))) $lvDisk (T '固態硬碟（SSD）用 TRIM 維持寫入速度，傳統硬碟（HDD）用重組讓讀取變快；固態硬碟不需要也不應該重組。Windows 預設每週會自動做一次，這裡可以手動立刻做。硬碟剩餘空間低於 15% 也會變慢，先用「一般清理」騰出空間效果最明顯。')

# ---------------------------------------------------------------- 設定頁（設計稿的設定畫面，取代原本的系統對話框）

$setPage = New-Object System.Windows.Forms.Panel
$setPage.Text = (T '設定'); $setPage.BackColor = $Pal.Page; $setPage.AutoScroll = $true
$setCard = New-Object ZiUi.RoundPanel
$setCard.BackColor = [System.Drawing.Color]::White; $setCard.BorderColor = $Pal.CardLine; $setCard.Radius = Px 16
$setCard.Location = New-Object System.Drawing.Point(0, 0)
$setPage.Controls.Add($setCard)
$sx = Px 48; $sw = Px 544
function New-SetLabel([string]$text, $font, $color, [int]$x, [int]$y) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $text; $l.AutoSize = $true; $l.Font = $font; $l.ForeColor = $color; $l.BackColor = [System.Drawing.Color]::Transparent
    $l.Location = New-Object System.Drawing.Point($x, $y)
    $setCard.Controls.Add($l)
    return $l
}
function New-Drop([string[]]$options, [int]$x, [int]$y, [int]$w) {
    $d = New-Object ZiUi.DropButton
    foreach ($o in $options) { $d.Options.Add($o) }
    $d.Font = $FontInput; $d.ForeColor = $Pal.HeroText; $d.BackColor = [System.Drawing.Color]::White
    $d.BorderColor = $Pal.InputLine; $d.HoverColor = $Pal.Page; $d.Radius = Px 10
    $d.Padding = New-Object System.Windows.Forms.Padding((Px 12), 0, (Px 12), 0)
    $d.AutoSize = $false; $d.Size = New-Object System.Drawing.Size($w, (Px 44))
    $d.Location = New-Object System.Drawing.Point($x, $y)
    $setCard.Controls.Add($d)
    return $d
}
$y = Px 32
[void](New-SetLabel (T '設定') $FontH1Page $Pal.HeroText ($sx - (Px 3)) $y)
$y += Px 62
[void](New-SetLabel (T '介面語言') $FontBold $Pal.HeroText $sx $y)
$y += Px 28
$ddLang = New-Drop @('中文（繁體）', 'English') $sx $y $sw
$y += Px 66
$setLine = New-Object System.Windows.Forms.Panel
$setLine.BackColor = $Pal.RowLine; $setLine.Size = New-Object System.Drawing.Size($sw, 1); $setLine.Location = New-Object System.Drawing.Point($sx, $y)
$setCard.Controls.Add($setLine)
$y += Px 20
$chkAutoP = New-Object ZiUi.FlatCheck
$chkAutoP.Text = (T '每週自動清暫存檔'); $chkAutoP.Font = (New-UiFont 16 'Bold'); $chkAutoP.ForeColor = $Pal.HeroText
$chkAutoP.BoxColor = $Pal.Primary; $chkAutoP.BackColor = [System.Drawing.Color]::White
$chkAutoP.Size = New-Object System.Drawing.Size($sw, (Px 30)); $chkAutoP.Location = New-Object System.Drawing.Point($sx, $y)
$setCard.Controls.Add($chkAutoP)
$y += Px 46
$half = [int](($sw - (Px 14)) / 2)
[void](New-SetLabel (T '星期') $FontBold $Pal.HeroText $sx $y)
[void](New-SetLabel (T '時間') $FontBold $Pal.HeroText ($sx + $half + (Px 14)) $y)
$y += Px 28
$dayOpts = @(); foreach ($d in $DayOrder) { $dayOpts += (Get-DayName $d) }
$ddDay = New-Drop $dayOpts $sx $y $half
$hours = @(); for ($h = 0; $h -lt 24; $h++) { $hours += ('{0:00}' -f $h) }
$mins = @(); for ($m = 0; $m -lt 60; $m += 5) { $mins += ('{0:00}' -f $m) }
$tw = [int](($half - (Px 24)) / 2)
$ddHour = New-Drop $hours ($sx + $half + (Px 14)) $y $tw
$lblColon = New-SetLabel ':' $FontInput $Pal.HeroText ($sx + $half + (Px 14) + $tw + (Px 4)) ($y + (Px 9))
$ddMin = New-Drop $mins ($sx + $half + (Px 14) + $tw + (Px 24)) $y $tw
$y += Px 62
$noteSet = New-SetLabel (T '會清：使用者暫存、Windows 暫存、當機記錄、更新暫存、安裝殘留暫存。電腦那時沒開的話，下次開機後會補做。設定後請不要搬動程式的資料夾。') $FontNote14 $Pal.Muted $sx $y
$noteSet.MaximumSize = New-Object System.Drawing.Size($sw, 0)
$y += $noteSet.PreferredHeight + (Px 10)
$noteSetAdmin = New-SetLabel '' $FontNote14 $Pal.Muted $sx $y
$noteSetAdmin.MaximumSize = New-Object System.Drawing.Size($sw, 0)
$noteSetAdmin.Text = (T '為了安全，自動清理只會清你自己的暫存檔和快取，不會用系統管理員權限執行。Windows 暫存、更新快取請手動以系統管理員開啟後清理。'); $y += $noteSetAdmin.PreferredHeight + (Px 10)
$y += Px 14
$btnSaveSet = New-Button (T '儲存') { Save-SettingsPage }
$btnSaveSet.Font = New-UiFont 16 'Bold'
$btnSaveSet.Padding = New-Object System.Windows.Forms.Padding((Px 18), 0, (Px 18), 0)
$btnSaveSet.MinimumSize = New-Object System.Drawing.Size(0, (Px 48))
Set-FlatButton $btnSaveSet $Pal.Action ([System.Drawing.Color]::White) $null
$btnSaveSet.Location = New-Object System.Drawing.Point($sx, $y)
$setCard.Controls.Add($btnSaveSet)
$lblSaved = New-SetLabel '' $FontBold $Pal.Primary ($sx + (Px 140)) ($y + (Px 13))
$y += (Px 48) + (Px 32)
$setCard.Size = New-Object System.Drawing.Size(($sw + 2 * $sx), $y)

$chkAutoP.Add_CheckedChanged({ $ddDay.Enabled = $chkAutoP.Checked; $ddHour.Enabled = $chkAutoP.Checked; $ddMin.Enabled = $chkAutoP.Checked; $lblSaved.Text = '' })
foreach ($dd in @($ddLang, $ddDay, $ddHour, $ddMin)) { $dd.Add_SelectedIndexChanged({ $lblSaved.Text = '' }) }

function Init-SettingsPage {
    if ($Lang -eq 'en') { $ddLang.SelectedIndex = 1 } else { $ddLang.SelectedIndex = 0 }
    $exists = $null
    try { $exists = Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop } catch { }
    $script:SetTaskExists = [bool]$exists
    $chkAutoP.Checked = [bool]$exists
    $ddDay.SelectedIndex = [Math]::Max(0, [Array]::IndexOf($DayOrder, $Settings.Day))
    $tp = $Settings.Time -split ':'
    $hh = 12; $mm = 0
    try { $hh = [int]$tp[0]; $mm = [int]$tp[1] } catch { }
    $ddHour.SelectedIndex = [Math]::Min(23, [Math]::Max(0, $hh))
    $mtext = '{0:00}' -f $mm
    if ($ddMin.Options.IndexOf($mtext) -lt 0) { $ddMin.Options.Add($mtext) }
    $ddMin.SelectedIndex = $ddMin.Options.IndexOf($mtext)
    $ddDay.Enabled = $chkAutoP.Checked; $ddHour.Enabled = $chkAutoP.Checked; $ddMin.Enabled = $chkAutoP.Checked
    $lblSaved.Text = ''
}
function Save-SettingsPage {
    $newLang = 'zh'; if ($ddLang.SelectedIndex -eq 1) { $newLang = 'en' }
    $Settings.Day = $DayOrder[$ddDay.SelectedIndex]
    $Settings.Time = $ddHour.Options[$ddHour.SelectedIndex] + ':' + $ddMin.Options[$ddMin.SelectedIndex]
    $langChanged = ($newLang -ne $Settings.Lang)
    $Settings.Lang = $newLang
    Save-Settings
    try {
        if ($chkAutoP.Checked) { Register-WeeklyClean $Settings.Day $Settings.Time }
        elseif ($script:SetTaskExists) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop; Write-Log (T '關閉每週自動清理') }
        $script:SetTaskExists = $chkAutoP.Checked
    } catch { Show-Info ((T '自動清理設定失敗：{0}') -f $_.Exception.Message) }
    Update-TaskInfo
    $lblSaved.Text = (T '已儲存')
    if ($langChanged) {
        $verb = 'Open'; if ($IsAdmin) { $verb = 'RunAs' }
        try {
            Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -Verb $verb -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "{0}"' -f $ScriptPath)
            $form.Close()
        } catch { Show-Info (T '語言會在下次開啟時套用。') }
    } else {
        Set-Status (T '設定已儲存。')
    }
}
$Tabs.AddPage($setPage)
$SettingsIndex = $Tabs.Pages.Count - 1

# ---------------------------------------------------------------- 左側欄

$NavIcons = @(
    'M3 6h18M8 6V4h8v2M6 6l1 14h10l1-14',
    'M4 4h7v7H4zM13 4h7v7h-7zM4 13h7v7H4zM13 13h7v7h-7z',
    'M3 7h6l2 2h10v10H3z',
    'M4 5h16v14H4zM8 13l3-3 5 6M15 9h.01',
    'M8 8h12v12H8zM4 16V4h12',
    'M12 3v12M7 10l5 5 5-5M4 20h16',
    'M10 14a4 4 0 0 0 6 0l3-3a4 4 0 0 0-6-6l-1 1M14 10a4 4 0 0 0-6 0l-3 3a4 4 0 0 0 6 6l1-1',
    'M12 3v8M6.3 7a8 8 0 1 0 11.4 0',
    'M12 3a9 9 0 1 0 9 9h-9z',
    'M4 14h16v6H4zM4 14l3-9h10l3 9M16 17h.01'
)
$GearIcon = 'M15 12a3 3 0 1 1-6 0a3 3 0 1 1 6 0zM19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06A1.65 1.65 0 0 0 4.68 15a1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06A1.65 1.65 0 0 0 9 4.68a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06A1.65 1.65 0 0 0 19.4 9a1.65 1.65 0 0 0 1.51 1H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z'
$SideInner = (Px 230) - (Px 28)
function New-NavButton([string]$text, [string]$icon) {
    $b = New-Object ZiUi.RoundButton
    $b.Text = $text
    $b.Font = $FontNav; $b.BadgeFont = $FontSmall
    $b.LeftAlign = $true; $b.IconGap = Px 12; $b.Radius = Px 10
    $b.Padding = New-Object System.Windows.Forms.Padding((Px 12), 0, (Px 12), 0)
    $b.AutoSize = $false
    $b.Size = New-Object System.Drawing.Size($SideInner, (Px 44))
    $b.BackColor = $Pal.Side; $b.ForeColor = [System.Drawing.Color]::White; $b.HoverColor = $Pal.SideHover
    try { $b.Image = [ZiUi.Gfx]::Icon($icon, (Px 20), [System.Drawing.Color]::White, [single]2) } catch { }
    return $b
}

$SideHead = New-Object System.Windows.Forms.Panel
$SideHead.Dock = 'Top'; $SideHead.Height = Px 64
$picLogo = New-Object System.Windows.Forms.PictureBox
$picLogo.Size = New-Object System.Drawing.Size((Px 40), (Px 40))
$picLogo.Location = New-Object System.Drawing.Point((Px 8), 0)
$picLogo.Image = New-LogoBitmap (Px 40)
$lblAppName = New-Object System.Windows.Forms.Label
$lblAppName.Text = $AppName; $lblAppName.AutoSize = $true; $lblAppName.Font = $FontAppName
$lblAppName.Location = New-Object System.Drawing.Point((Px 58), (Px -6))
$lblAppName.BackColor = [System.Drawing.Color]::Transparent
$lblAppVer = New-Object System.Windows.Forms.Label
$lblAppVer.Text = (T '版本 {0}') -f $AppVersion; $lblAppVer.AutoSize = $true; $lblAppVer.Font = $FontSmall; $lblAppVer.ForeColor = $Pal.SideSub
$lblAppVer.Location = New-Object System.Drawing.Point((Px 60), (Px 24))
$lblAppVer.BackColor = [System.Drawing.Color]::Transparent
$SideHead.Controls.Add($picLogo); $SideHead.Controls.Add($lblAppName); $SideHead.Controls.Add($lblAppVer)
$lblAppVer.BringToFront()

$SideNav = New-Object System.Windows.Forms.FlowLayoutPanel
$SideNav.Dock = 'Fill'; $SideNav.FlowDirection = 'TopDown'; $SideNav.WrapContents = $false; $SideNav.AutoScroll = $true
$NavButtons = @()
for ($i = 0; $i -lt $SettingsIndex; $i++) {
    $b = New-NavButton $Tabs.Pages[$i].Text $NavIcons[[Math]::Min($i, $NavIcons.Count - 1)]
    $b.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, (Px 4))
    $b.Tag = $i
    $b.Add_Click({ $Tabs.SelectedIndex = [int]$this.Tag })
    $SideNav.Controls.Add($b)
    $NavButtons += $b
}

$SideFoot = New-Object System.Windows.Forms.Panel
$SideFoot.Dock = 'Bottom'; $SideFoot.Height = Px 150
$sideLine = New-Object System.Windows.Forms.Panel
$sideLine.Dock = 'Top'; $sideLine.Height = 1; $sideLine.BackColor = $Pal.SideLine
$lblAutoTitle = New-Object System.Windows.Forms.Label
$lblAutoTitle.Text = (T '自動清理'); $lblAutoTitle.AutoSize = $true; $lblAutoTitle.ForeColor = (C '#f0faf4'); $lblAutoTitle.Font = $FontSmall
$lblAutoTitle.Location = New-Object System.Drawing.Point((Px 10), (Px 18))
$lblAutoSide.Font = New-UiFont 13 'Bold'; $lblAutoSide.ForeColor = $Pal.SideHi; $lblAutoSide.TextAlign = 'MiddleRight'
$lblAutoSide.Size = New-Object System.Drawing.Size((Px 120), (Px 22))
$lblAutoSide.Location = New-Object System.Drawing.Point(($SideInner - (Px 10) - (Px 120)), (Px 16))
$btnGear = New-NavButton (T '設定') $GearIcon
$btnGear.Location = New-Object System.Drawing.Point(0, (Px 46))
$btnGear.Add_Click({ Init-SettingsPage; $Tabs.SelectedIndex = $SettingsIndex })
$lblAdminSide = New-Object System.Windows.Forms.Label
$lblAdminSide.AutoSize = $true; $lblAdminSide.Font = $FontSmall; $lblAdminSide.ForeColor = (C '#f0faf4')
$lblAdminSide.Location = New-Object System.Drawing.Point((Px 10), (Px 102))
if ($IsAdmin) { $lblAdminSide.Text = (T '權限：系統管理員') } else { $lblAdminSide.Text = (T '權限：一般使用者') }
$lnkElevate = New-Object System.Windows.Forms.LinkLabel
$lnkElevate.Text = (T '以系統管理員開啟'); $lnkElevate.AutoSize = $true; $lnkElevate.Font = $FontSmall
$lnkElevate.LinkColor = $Pal.SideHi; $lnkElevate.ActiveLinkColor = [System.Drawing.Color]::White; $lnkElevate.VisitedLinkColor = $Pal.SideHi
$lnkElevate.Location = New-Object System.Drawing.Point((Px 10), (Px 124))
$lnkElevate.Add_LinkClicked({ & $DoElevate })
$lnkElevate.Visible = -not $IsAdmin
$SideFoot.Controls.Add($sideLine); $SideFoot.Controls.Add($lblAutoTitle); $SideFoot.Controls.Add($lblAutoSide)
$SideFoot.Controls.Add($btnGear); $SideFoot.Controls.Add($lblAdminSide); $SideFoot.Controls.Add($lnkElevate)

$Side.Controls.Add($SideNav)
$Side.Controls.Add($SideFoot)
$Side.Controls.Add($SideHead)

function Update-Nav {
    foreach ($b in $NavButtons) {
        if ([int]$b.Tag -eq $Tabs.SelectedIndex) { $b.BackColor = $Pal.SideSel; $b.Font = $FontNavSel; $b.HoverColor = $Pal.SideSel }
        else { $b.BackColor = $Pal.Side; $b.Font = $FontNav; $b.HoverColor = $Pal.SideHover }
    }
    if ($Tabs.SelectedIndex -eq $SettingsIndex) { $btnGear.BackColor = $Pal.SideSel; $btnGear.Font = $FontNavSel; $btnGear.HoverColor = $Pal.SideSel }
    else { $btnGear.BackColor = $Pal.Side; $btnGear.Font = $FontNav; $btnGear.HoverColor = $Pal.SideHover }
}
$Tabs.Add_SelectedIndexChanged({ Update-Nav })
Update-Nav

$FooterLinks.Controls.Add((New-FooterLink '© 2026 子覺 Zi Visual Studio' { try { Start-Process 'https://zi-visual.com/' } catch { } }))
$FooterLinks.Controls.Add((New-FooterLink (T '清理紀錄') $DoLog))
$FooterLinks.Controls.Add((New-FooterLink (T '建立桌面捷徑') $DoShortcut))
$FooterLinks.Controls.Add((New-FooterLink (T '使用說明') {
    $rd = Join-Path (Split-Path $ScriptPath) '使用說明.txt'
    if (Test-Path -LiteralPath $rd) { Start-Process notepad.exe -ArgumentList ('"{0}"' -f $rd) }
}))

# ---------------------------------------------------------------- 啟動

$form.Add_Shown({
    $Tabs.SelectedIndex = 0
    Update-Nav
    Init-SettingsPage
    Update-CleanListLayout
    Update-DiskInfo
    Update-AdminInfo
    Update-TaskInfo
    Update-BootList
    if ($NavButtons.Count -gt 7) { $NavButtons[7].Badge = [string]$lvBoot.Items.Count }
    Update-DiskList
    Set-Status (T '準備好了。先在「一般清理」按「掃描」。')
})
$form.Add_FormClosing({
    param($s, $e)
    if ($script:OptJob -and -not (Confirm-Ask (T '磁碟還在優化中，關掉視窗會中斷優化（不會損壞資料）。確定要關閉嗎？'))) { $e.Cancel = $true }
})
$form.Add_FormClosed({ if ($picPreview.Image) { $picPreview.Image.Dispose() }; if ($script:OptJob) { Stop-Job $script:OptJob -ErrorAction SilentlyContinue } })

if ($Snapshot) {
    # 測試用：依序截下幾個畫面（只掃描、不清理），存成 PNG 後關閉
    $form.StartPosition = 'Manual'; $form.Location = New-Object System.Drawing.Point(0, 0)
    $form.TopMost = $true
    $form.Show(); $form.Activate()
    function Save-Shot([string]$suffix) {
        for ($k = 0; $k -lt 15; $k++) { Pump; Start-Sleep -Milliseconds 40 }
        $bmp = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($form.Location, [System.Drawing.Point]::Empty, $form.Size)
        $g.Dispose()
        $out = [System.IO.Path]::ChangeExtension($Snapshot, $null).TrimEnd('.') + $suffix + '.png'
        $bmp.Save($out, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
        Write-Output ('SHOT ' + $out)
    }
    Save-Shot '-1-clean'
    $btnScanClean.PerformClick()
    Save-Shot '-2-scanned'
    Init-SettingsPage; $Tabs.SelectedIndex = $SettingsIndex
    Save-Shot '-3-settings'
    $Tabs.SelectedIndex = 7
    Save-Shot '-4-boot'
    $Tabs.SelectedIndex = 1
    $btnScanApps.PerformClick()
    Save-Shot '-5-apps'
    $form.Close()
    Write-Output ('SNAPSHOT_OK font=' + $FontNote)
    exit 0
}
if ($SelfTest) {
    # 只檢查、不刪除：確認每個功能在這台電腦上能正常載入
    $out = @()
    $out += 'PowerShell ' + $PSVersionTable.PSVersion + (T '，系統管理員：') + $IsAdmin + (T '，DPI 倍率：') + $S
    $out += (T '分頁數：') + $Tabs.Pages.Count + (T '，側欄按鈕：') + $NavButtons.Count + ', font ' + $FontNote + ' bold=' + $FontBold.Bold + ', logo ' + $picLogo.Image.Width + 'px, gear ' + $btnGear.Image.Width + 'px'
    Update-DiskInfo; Update-TaskInfo
    $out += 'UI: ' + $lblCardTitle.Text + ' / ' + $lblFreeBig.Text + ' / ' + $lblDiskNote.Text + ' / bar ' + $barFill.Width + '/' + $barTrack.Width + ' / ' + $lblAutoSide.Text + ' / ' + $lblSelTotal.Text
    foreach ($c in (Get-CleanCategories)) {
        if ($c.Admin -and -not $IsAdmin) { $out += (T '  [需要管理員] ') + $c.Name; continue }
        Measure-Cat $c
        $out += (T '  {0}：{1}（{2} 個檔案）') -f $c.Name, (Format-Size $c.Size), $c.Count
    }
    $apps = Get-InstalledPrograms
    $out += (T '已安裝程式：') + $apps.Count + (T '，UserAssist 紀錄：') + (Get-UserAssistTimes).Count + ', BAM ' + (Get-BamTimes).Count + (T '，Prefetch 紀錄：') + (Get-PrefetchTimes).Count
    Update-BootList
    $out += (T '開機啟動項目：') + $lvBoot.Items.Count
    foreach ($r in (Get-DiskRows)) { $out += (T '磁碟 {0}: {1} 健康 {2} 剩 {3:N0}%') -f $r.Letter, $r.Media, $r.Health, $r.FreePct }
    $sig = $null
    $pics = @([SweepHelper]::ListFiles([Environment]::GetFolderPath('MyPictures'), '*.jpg', $true) | Select-Object -First 3)
    foreach ($p in $pics) { $sig = [SweepHelper]::GetPhotoSig($p.FullName); $out += (T '照片指紋測試：') + $p.Name + ' → ' + $sig.Ok + ' ' + $sig.Width + 'x' + $sig.Height }
    $out += (T '排程工作：') + [bool](Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)
    $out += 'SELFTEST_DONE'
    $out | ForEach-Object { Write-Output $_ }
    exit 0
}

try {
    [void]$form.ShowDialog()
} catch {
    Write-Log ((T '程式錯誤：{0}') -f $_.Exception.ToString())
    [void][System.Windows.Forms.MessageBox]::Show(((T '程式發生錯誤：{0}') -f $_.Exception.Message), $AppName)
}
