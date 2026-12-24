# ============================================================
#  TVCA 知識庫工作環境：安裝／重新連接（Windows）
#  同事雙擊 Start-TVCA-Setup.bat 會打開這個視窗。
#
#  這份檔案必須維持「UTF-8 有 BOM＋CRLF」：沒有 BOM 的話 Windows PowerShell 5.1 會用 Big5 讀，
#  中文全變亂碼。打包與發布腳本也會再檢查／轉一次。
#
#  base    winget 裝 Google 雲端硬碟、Obsidian、VS Code、node、Git、uv；Claude Code、
#          VS Code 的 Claude 外掛、知識庫連接器（mcpvault）
#  connect 找知識庫「TVCA知識庫」（舊名 tvca公關組），把 Claude（MCP）和 Obsidian 連過去（一定會做）
#  skills  從知識庫隱藏資料夾 .團隊skills\ 複製最新版到 %USERPROFILE%\.claude\skills\
#  whisper ffmpeg、whisper-cli（GitHub 官方 Windows 版）、語音模型 turbo（約 1.6 GB）
#
#  更新（不開視窗、不問問題）：同事跟 Claude 說「更新 TVCA 工具」時，由 tvca-update skill 呼叫（先 git pull）
#    powershell -NoProfile -ExecutionPolicy Bypass -File tvca-setup.ps1 -Update
#
#  維護用（不開視窗、不裝軟體、不碰 claude mcp，可以在 Mac 的 pwsh 跑）：
#    pwsh -File tvca-setup.ps1 -Test -TestHome <假家目錄> -TestRoots <假雲端硬碟根目錄>,… -Steps connect,skills
# ============================================================
param(
  [switch]$Test,
  [switch]$Update,
  [string]$TestHome = '',
  [string[]]$TestRoots = @(),
  [string]$Steps = 'connect,skills'
)

$ErrorActionPreference = 'Stop'
$VaultName = 'TVCA知識庫'
$VaultOldName = 'tvca公關組'   # 2026-12 改名前的舊名：還沒改名、或同事雲端硬碟裡的捷徑仍是舊名時找得到
$SkillsDirName = '.團隊skills'
$McpPkg = '@bitbonsai/mcpvault@0.12'   # 不能寫 ^0.12.1：經過 cmd 時 ^ 會被吃掉
$HF = 'https://huggingface.co'
# Windows 多半沒有獨立顯卡，large-v3 太慢，用 turbo
$ModelName = 'ggml-large-v3-turbo.bin'; $ModelSize = [long]1624555275
$ModelUrl = "$HF/ggerganov/whisper.cpp/resolve/main/$ModelName"
$VadName = 'ggml-silero-v5.1.2.bin'; $VadSize = [long]885098
$VadUrl = "$HF/ggml-org/whisper-vad/resolve/main/$VadName"
if ($env:TVCA_MODEL_URL) { $ModelUrl = $env:TVCA_MODEL_URL; $ModelName = $env:TVCA_MODEL_NAME; $ModelSize = [long]$env:TVCA_MODEL_SIZE }

# 組路徑（Windows PowerShell 5.1 的 Join-Path 一次只能接一段）；任何一段是空的就回傳空字串
function Join-Parts {
  if ($args.Count -eq 0 -or -not $args[0]) { return '' }
  $r = [string]$args[0]
  for ($i = 1; $i -lt $args.Count; $i++) {
    if (-not $args[$i]) { return '' }
    $r = [IO.Path]::Combine($r, [string]$args[$i])
  }
  return $r
}

if ($Test) {
  # 用 -File 呼叫時陣列參數會變成一整串字，所以多個根目錄用 | 隔開
  $TestRoots = @($TestRoots | ForEach-Object { $_ -split '\|' } | Where-Object { $_ })
  $HomeDir = $TestHome
  $AppDataDir = Join-Parts $TestHome 'AppData' 'Roaming'
  $LocalDir = Join-Parts $TestHome 'AppData' 'Local'
  $DesktopDir = Join-Parts $TestHome 'Desktop'
} else {
  $HomeDir = $env:USERPROFILE
  $AppDataDir = $env:APPDATA
  $LocalDir = $env:LOCALAPPDATA
  $DesktopDir = [Environment]::GetFolderPath('Desktop')   # 桌面被 OneDrive 接管時也找得到
}
$Workspace = Join-Parts $DesktopDir 'TVCA工作區'
$SkillsDst = Join-Parts $HomeDir '.claude' 'skills'
$ModelDir = Join-Parts $HomeDir '.models' 'whisper'
$LogFile = Join-Parts $LocalDir 'TVCA知識庫安裝.log'

$script:Vault = ''
$script:Abort = $false
$script:CloseAfter = $false
$script:Running = $false
$script:UI = $null
$script:Winget = ''
$script:McpName = 'obsidian'   # 公會知識庫的連接器名稱；原本有別的 obsidian 連接器且使用者選保留時是 tvca-kb
$script:DownloadLabel = ''
$script:SkillsResult = ''
$script:ToolLines = @()     # 上一個外部程式的輸出（winget 失敗時要從裡面找安裝檔自己的結束代碼）
$script:NeedReboot = @()    # 已經裝好、但要重新開機才能用的軟體
$script:SourceChecked = $false   # 這次執行檢查過 winget 的軟體清單了

# ---------- 紀錄與畫面更新（測試模式印到主控台）----------
function Pump {
  if ($script:UI) {
    [System.Windows.Forms.Application]::DoEvents()
    if ($script:Abort) { throw 'TVCA_ABORT' }
  }
}

function Fail([string]$m) { throw ('TVCA_FAIL:' + $m) }

function Write-Log([string]$line) {
  try { [IO.File]::AppendAllText($LogFile, $line + "`r`n", (New-Object Text.UTF8Encoding $false)) } catch { }
  if ($script:UI) {
    $tb = $script:UI.Log
    if ($tb.TextLength -gt 300000) { $tb.Text = $tb.Text.Substring(150000) }
    $tb.AppendText($line + "`r`n")
  } else {
    Write-Host $line
  }
}
function Step([string]$t) { Write-Log ''; Write-Log ('==> ' + $t) }
function Info([string]$t) { Write-Log ('    ' + $t) }
function Msg([string]$t) {
  Info $t
  if ($script:UI) { $script:UI.Status.Text = $t; Pump }
}

function Set-StepState([string]$id, [string]$state, [string]$text = '') {
  if ($Update) { return }
  if (-not $script:UI) { Write-Host ('@@ITEM ' + $id + ' ' + $state + ' ' + $text); return }
  $r = $script:UI.Rows[$id]
  if ($state -eq 'running') {
    $r.Status.Text = '進行中…'; $r.Status.ForeColor = [System.Drawing.Color]::DimGray
    $script:UI.Status.Text = $r.Title + '…'
  } elseif ($state -eq 'done') {
    if (-not $text) { $text = '完成' }
    $r.Status.Text = '✓ ' + $text; $r.Status.ForeColor = [System.Drawing.Color]::ForestGreen
  } elseif ($state -eq 'skip') {
    $r.Status.Text = '這次不做'; $r.Status.ForeColor = [System.Drawing.Color]::Gray
  } elseif ($state -eq 'fail') {
    $r.Status.Text = '✗ 卡住了'; $r.Status.ForeColor = [System.Drawing.Color]::Firebrick
  } elseif ($state -eq 'reboot') {
    $r.Status.Text = '等重新開機'; $r.Status.ForeColor = [System.Drawing.Color]::DarkOrange
  }
  Pump
}

# ---------- 問使用者（測試模式自動選第一個）----------
function New-Font([float]$size, [bool]$bold = $false) {
  $style = [System.Drawing.FontStyle]::Regular
  if ($bold) { $style = [System.Drawing.FontStyle]::Bold }
  return (New-Object System.Drawing.Font('Microsoft JhengHei UI', $size, $style))
}

function Px([double]$v) { return [int]($v * $script:Scale) }

function New-Dialog([string]$message) {
  $f = New-Object System.Windows.Forms.Form
  $f.Text = 'TVCA 知識庫安裝'
  $f.FormBorderStyle = 'FixedDialog'; $f.MaximizeBox = $false; $f.MinimizeBox = $false
  $f.StartPosition = 'CenterParent'; $f.ShowInTaskbar = $false
  $f.AutoSize = $true; $f.AutoSizeMode = 'GrowAndShrink'; $f.Font = New-Font 10
  $f.Tag = ''
  $flow = New-Object System.Windows.Forms.FlowLayoutPanel
  $flow.FlowDirection = 'TopDown'; $flow.WrapContents = $false; $flow.AutoSize = $true
  $flow.Padding = New-Object System.Windows.Forms.Padding((Px 18))
  $l = New-Object System.Windows.Forms.Label
  $l.Text = $message; $l.AutoSize = $true; $l.MaximumSize = New-Object System.Drawing.Size((Px 520), 0)
  $l.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, (Px 14))
  [void]$flow.Controls.Add($l)
  [void]$f.Controls.Add($flow)
  return @{ Form = $f; Flow = $flow }
}

function New-ButtonRow([string[]]$buttons) {
  $row = New-Object System.Windows.Forms.FlowLayoutPanel
  $row.FlowDirection = 'RightToLeft'; $row.AutoSize = $true; $row.WrapContents = $false
  $row.MinimumSize = New-Object System.Drawing.Size((Px 520), 0)
  $first = $null
  for ($i = $buttons.Count - 1; $i -ge 0; $i--) {   # 最後一個（預設）放最右邊
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $buttons[$i]; $b.AutoSize = $true; $b.Padding = New-Object System.Windows.Forms.Padding((Px 8), (Px 2), (Px 8), (Px 2))
    $b.Add_Click({ $fm = $this.FindForm(); $fm.Tag = $this.Text; $fm.Close() })
    [void]$row.Controls.Add($b)
    if (-not $first) { $first = $b }
  }
  return @{ Row = $row; Default = $first }
}

# 跳出視窗，回傳按下的按鈕文字。最後一個按鈕是預設。
# 更新模式沒有視窗可以問：回傳空字串，呼叫的地方會用最保守的答案（保留原本的）
function Ask-Buttons([string]$message, [string[]]$buttons) {
  if ($Update) { return '' }
  if (-not $script:UI) { return $buttons[0] }
  $d = New-Dialog $message
  $r = New-ButtonRow $buttons
  [void]$d.Flow.Controls.Add($r.Row)
  $d.Form.AcceptButton = $r.Default
  [void]$d.Form.ShowDialog($script:UI.Form)
  return [string]$d.Form.Tag
}

function Ask-List([string]$message, [string[]]$options) {
  if ($Update) { return '' }
  if (-not $script:UI) { return $options[0] }
  $d = New-Dialog $message
  $cb = New-Object System.Windows.Forms.ComboBox
  $cb.DropDownStyle = 'DropDownList'; $cb.Width = Px 520
  foreach ($o in $options) { [void]$cb.Items.Add($o) }
  $cb.SelectedIndex = 0
  [void]$d.Flow.Controls.Add($cb)
  $r = New-ButtonRow @('取消', '使用這個')
  [void]$d.Flow.Controls.Add($r.Row)
  $d.Form.AcceptButton = $r.Default
  [void]$d.Form.ShowDialog($script:UI.Form)
  if ([string]$d.Form.Tag -eq '使用這個') { return [string]$cb.SelectedItem }
  return ''
}

function Ask-Folder([string]$message) {
  if (-not $script:UI) { return '' }
  $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
  $dlg.Description = $message
  $dlg.ShowNewFolderButton = $false
  if ($dlg.ShowDialog($script:UI.Form) -eq 'OK') { return $dlg.SelectedPath.TrimEnd('\') }
  return ''
}

# ---------- 執行外部程式（輸出寫進紀錄，視窗不會卡住）----------
function Quote-Arg([string]$a) {
  if ($a -eq '') { return '""' }
  if ($a -notmatch '[\s"]') { return $a }
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append('"')
  $bs = 0
  foreach ($ch in $a.ToCharArray()) {
    if ($ch -eq '\') { $bs++; continue }
    if ($ch -eq '"') { [void]$sb.Append('\' * ($bs * 2 + 1)); [void]$sb.Append('"'); $bs = 0; continue }
    if ($bs -gt 0) { [void]$sb.Append('\' * $bs); $bs = 0 }
    [void]$sb.Append($ch)
  }
  [void]$sb.Append('\' * ($bs * 2))
  [void]$sb.Append('"')
  return $sb.ToString()
}

function Join-ArgString([string[]]$list) {
  if (-not $list) { return '' }
  return (($list | ForEach-Object { Quote-Arg $_ }) -join ' ')
}

function Show-Download([string]$file, [long]$total) {
  if (-not $script:UI) { return }
  $size = Get-Size $file
  $pct = [int][Math]::Min(100, [Math]::Floor($size * 100.0 / $total))
  $bar = $script:UI.Bar
  if ($bar.Style -ne 'Continuous') { $bar.Style = 'Continuous' }
  $bar.Value = $pct
  $script:UI.Status.Text = ('{0}  {1:N2} / {2:N2} GB' -f $script:DownloadLabel, ($size / 1e9), ($total / 1e9))
}

function Reset-Bar { if ($script:UI) { $script:UI.Bar.Style = 'Marquee' } }

function New-Psi([string]$File, [string[]]$ArgList) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  if ($File -match '\.(cmd|bat)$') {
    $psi.FileName = $env:ComSpec
    $psi.Arguments = '/d /s /c "' + (Join-ArgString (@($File) + $ArgList)) + '"'
  } else {
    $psi.FileName = $File
    $psi.Arguments = Join-ArgString $ArgList
  }
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.RedirectStandardInput = $true
  $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
  $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
  return $psi
}

function Write-ToolLine([string]$l, [bool]$quiet) {
  $l = $l -replace '[\x00-\x08\x0B-\x1F]', ''
  if ($l.Trim()) { $script:ToolLines += $l }
  # winget／curl 的進度條、轉圈圈不要寫進紀錄
  if (-not $quiet -and $l.Trim() -and $l -notmatch '[█▒]|^\s*[-\\|/]\s*$') { Info $l }
}

function Stop-Tree($proc) {
  try {
    if ($proc.HasExited) { return }
    if ($env:SystemRoot) {
      Start-Process -FilePath (Join-Parts $env:SystemRoot 'System32' 'taskkill.exe') -ArgumentList ('/T /F /PID ' + $proc.Id) -WindowStyle Hidden -Wait
    } else { $proc.Kill() }
  } catch { }
}

# 跑外部程式：輸出逐行寫進紀錄，等待時讓視窗保持可以操作。回傳結束代碼
function Invoke-Tool {
  param([string]$File, [string[]]$ArgList = @(), [switch]$Quiet, [string]$WatchFile = '', [long]$WatchTotal = 0)
  $script:ToolLines = @()
  if (-not $File) { return 9009 }
  try { $p = [System.Diagnostics.Process]::Start((New-Psi $File $ArgList)) } catch { Info ('（啟動失敗：' + $File + '）'); return 9009 }
  $p.StandardInput.Close()
  $out = $p.StandardOutput.ReadLineAsync()
  $err = $p.StandardError.ReadLineAsync()
  $tick = 0
  try {
    while ($out -or $err) {
      $got = $false
      if ($out -and $out.IsCompleted) {
        $got = $true
        $l = $out.Result
        if ($null -eq $l) { $out = $null } else { Write-ToolLine $l $Quiet; $out = $p.StandardOutput.ReadLineAsync() }
      }
      if ($err -and $err.IsCompleted) {
        $got = $true
        $l = $err.Result
        if ($null -eq $l) { $err = $null } else { Write-ToolLine $l $Quiet; $err = $p.StandardError.ReadLineAsync() }
      }
      if (-not $got) {
        Start-Sleep -Milliseconds 50
        $tick++
        if ($WatchFile -and ($tick % 10 -eq 0)) { Show-Download $WatchFile $WatchTotal }
        Pump
      }
    }
    $p.WaitForExit()
  } catch {
    Stop-Tree $p
    throw
  }
  return $p.ExitCode
}

# 跑很快就結束的程式，回傳它的標準輸出（不寫紀錄）
function Invoke-Capture([string]$File, [string[]]$ArgList = @()) {
  if (-not $File) { return '' }
  try { $p = [System.Diagnostics.Process]::Start((New-Psi $File $ArgList)) } catch { return '' }
  $p.StandardInput.Close()
  $errTask = $p.StandardError.ReadToEndAsync()
  $o = $p.StandardOutput.ReadToEnd()
  $p.WaitForExit()
  return $o
}

# ---------- 找工具 ----------
function Find-Exe([string[]]$names, [string[]]$paths) {
  foreach ($x in $paths) { if ($x -and (Test-Path -LiteralPath $x)) { return $x } }
  foreach ($n in $names) {
    $c = Get-Command $n -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { return $c.Source }
  }
  return ''
}
function Get-Claude { Find-Exe @('claude.exe') @((Join-Parts $HomeDir '.local' 'bin' 'claude.exe')) }
function Get-Code { Find-Exe @('code.cmd') @((Join-Parts $LocalDir 'Programs' 'Microsoft VS Code' 'bin' 'code.cmd'), (Join-Parts $env:ProgramFiles 'Microsoft VS Code' 'bin' 'code.cmd')) }
function Get-Node { Find-Exe @('node.exe') @((Join-Parts $env:ProgramFiles 'nodejs' 'node.exe')) }
function Get-Npm { Find-Exe @('npm.cmd') @((Join-Parts $env:ProgramFiles 'nodejs' 'npm.cmd')) }
function Get-Uv { Find-Exe @('uv.exe') @((Join-Parts $HomeDir '.local' 'bin' 'uv.exe'), (Join-Parts $LocalDir 'Microsoft' 'WinGet' 'Links' 'uv.exe')) }
function Get-Git { Find-Exe @('git.exe') @((Join-Parts $env:ProgramFiles 'Git' 'cmd' 'git.exe'), (Join-Parts $LocalDir 'Programs' 'Git' 'cmd' 'git.exe')) }
function Get-McpServer { Join-Parts $AppDataDir 'npm' 'node_modules' '@bitbonsai' 'mcpvault' 'dist' 'server.js' }
function Get-ObsidianExe { Find-Exe @() @((Join-Parts $LocalDir 'Programs' 'Obsidian' 'Obsidian.exe'), (Join-Parts $LocalDir 'Obsidian' 'Obsidian.exe'), (Join-Parts $env:ProgramFiles 'Obsidian' 'Obsidian.exe')) }
function Get-Curl { if ($Test) { return 'curl' } else { return (Join-Parts $env:SystemRoot 'System32' 'curl.exe') } }
function Test-P([string]$x) { return [bool]($x -and (Test-Path -LiteralPath $x)) }
function Get-Size([string]$f) { if ($f -and (Test-Path -LiteralPath $f)) { return [long](Get-Item -LiteralPath $f -Force).Length } else { return [long]0 } }

function Update-PathEnv {
  $parts = @([Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User'),
             (Join-Parts $HomeDir '.local' 'bin'), (Join-Parts $LocalDir 'Microsoft' 'WinGet' 'Links'))
  $env:Path = (($parts | Where-Object { $_ }) -join ';')
}
function Add-UserPath([string]$dir) {
  if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { return }
  $u = [Environment]::GetEnvironmentVariable('Path', 'User')
  if (-not $u) { $u = '' }
  if (($u -split ';') -notcontains $dir) {
    [Environment]::SetEnvironmentVariable('Path', ($u.TrimEnd(';') + ';' + $dir).TrimStart(';'), 'User')
  }
  Update-PathEnv
}

# ---------- 1. 基本軟體 ----------
function Test-Winget([string]$id) {
  return ((Invoke-Tool $script:Winget @('list', '--id', $id, '-e', '--accept-source-agreements') -Quiet) -eq 0)
}
# winget 的軟體清單是一個 Appx 套件，版本號開頭就是日期（2026.1224.… ＝ 12/24；1/3 會是 2027.103.…）
# 回傳最新的日期，查不到回傳 $null
function Get-SourceDate {
  $o = Invoke-Capture 'powershell.exe' @('-NoProfile', '-Command', "(Get-AppxPackage -Name 'Microsoft.Winget.Source*').Version")
  $best = $null
  foreach ($m in [regex]::Matches([string]$o, '(?m)^\s*(\d{4})\.(\d{3,4})\.')) {
    $d = $null
    try { $d = [datetime]::ParseExact(($m.Groups[1].Value + $m.Groups[2].Value.PadLeft(4, '0')), 'yyyyMMdd', [Globalization.CultureInfo]::InvariantCulture) } catch { }
    if ($null -ne $d -and ($null -eq $best -or $d -gt $best)) { $best = $d }
  }
  return $best
}
# 微軟每天都會更新清單，兩天內的算新
function Test-SourceFresh {
  $d = Get-SourceDate
  return ($null -ne $d -and ([datetime]::UtcNow.Date - $d).TotalDays -le 2)
}
# 用系統管理員身分跑一行 PowerShell（會跳「是否允許變更」），等它跑完。按「否」或跑不起來回傳 -1
function Invoke-Elevated([string]$cmd) {
  try {
    $p = Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -Command ' + (Quote-Arg $cmd)) -Verb RunAs -WindowStyle Hidden -PassThru
    while (-not $p.WaitForExit(200)) { Pump }
    return $p.ExitCode
  } catch {
    if ([string]$_.Exception.Message -eq 'TVCA_ABORT') { throw }
    return -1
  }
}
# 裝第一個軟體前檢查一次。清單過期時會去抓已經不存在的檔案而 404（2026-12-24 同事電腦：清單舊了 8 天以上，winget 自己更新不了）
# 「winget source update」失敗也會回 0，所以用清單日期判斷，不看結束代碼。修不好不停下來，照舊清單裝裝看
function Update-WingetSource {
  if ($script:SourceChecked) { return }
  $script:SourceChecked = $true
  if (Test-SourceFresh) { return }
  Msg '更新 winget 的軟體清單…'
  [void](Invoke-Tool $script:Winget @('source', 'update', '--name', 'winget'))
  if (Test-SourceFresh) { Info 'winget 的軟體清單：已更新'; return }

  Info '（winget 自己更新不了，改成直接安裝微軟的清單檔）'
  # 官方說明：1.10 以上用 source2.msix，舊版用 source.msix
  $name = 'source.msix'
  if ([string](Invoke-Capture $script:Winget @('-v')) -match '(\d+)\.(\d+)' -and [version]($Matches[1] + '.' + $Matches[2]) -ge [version]'1.10') { $name = 'source2.msix' }
  $file = [IO.Path]::Combine([IO.Path]::GetTempPath(), ('tvca-winget-' + $name))
  $rc = Invoke-Tool (Get-Curl) @('-L', '--fail', '--retry', '3', '-sS', '-o', $file, ('https://cdn.winget.microsoft.com/cache/' + $name))
  if ($rc -eq 0) {
    $cmd = "[Console]::OutputEncoding=[Text.Encoding]::UTF8; `$ProgressPreference='SilentlyContinue'; Add-AppxPackage -Path '" + $file.Replace("'", "''") + "' -ErrorAction Stop"
    [void](Invoke-Tool 'powershell.exe' @('-NoProfile', '-Command', $cmd))
    # 有的電腦不准一般使用者裝這種套件（0x80070005 存取被拒，2026-12-24 同事電腦），改用系統管理員身分再裝一次
    if (-not (Test-SourceFresh)) {
      Msg '更新軟體清單需要系統管理員權限…（跳出「是否允許變更」請按「是」）'
      $rc = Invoke-Elevated $cmd
      if ($rc -ne 0) { Info ('（用系統管理員身分也沒裝成功，代碼 ' + $rc + '）') }
    }
  }
  Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
  if (Test-SourceFresh) { Info 'winget 的軟體清單：已更新' } else { Info '（軟體清單還是舊的，先用舊清單裝裝看）' }
}

# winget 的 -1978335226（0x8A150006）只代表「安裝檔回報失敗」，真正的原因在它輸出的
# 「安裝程式失敗，結束代碼為: N」那一行（英文版是 Installer failed with exit code: N）。找不到就回傳空字串
function Get-InstallerCode($lines) {
  $n = ''
  foreach ($l in @($lines)) { if ([string]$l -match '(?i)(?:結束代碼|结束代码|退出代碼|退出代码|exit code)[^\d-]{0,6}(-?\d+)') { $n = $Matches[1] } }
  return $n
}
# 安裝檔結束代碼的白話說明與處理方式（2026-12-24 從 winget 原始碼與 Google 的 setup.exe 對出來，見 CLAUDE.md）
function Get-InstallerAdvice([string]$id, [string]$n) {
  $restart = '請選「重新啟動」（不是「關機」），開機後再打開這個視窗按「開始」。'
  if ($n -eq '1610' -and $id -eq 'Google.GoogleDrive') { return ('這台電腦可能有更新在等重新開機，現在不能裝。' + $restart) }
  if ($n -eq '1618') { return ('有另一個安裝程式正在跑。等它跑完再按一次「開始」；等不到的話，' + $restart) }
  if ($n -eq '1633') { return '這台電腦的 Windows 版本或處理器不支援。請先把 Windows 更新到最新版再試。' }
  if ($id -eq 'Google.GoogleDrive') { return ('先重新開機再試：' + $restart + '還是不行，就到 google.com/drive/download 自己下載安裝，裝好再按「開始」。') }
  return '可以再按一次「開始」重試。'
}
# -UserScope：先試「只裝給自己用」（不需要管理員、不會跳「是否允許變更」），不行才改一般安裝
# （2026-12 同事實測：Git 一般安裝會跳 UAC，沒按到就失敗；--scope user 才成功）
function Install-Winget([string]$id, [string]$label, [switch]$UserScope) {
  if (Test-Winget $id) { Info ($label + '：已安裝'); return }
  Update-WingetSource
  $args0 = @('install', '--id', $id, '-e', '--silent', '--accept-package-agreements', '--accept-source-agreements')
  if ($UserScope) {
    Msg ('安裝 ' + $label + '…')
    $rc = Invoke-Tool $script:Winget ($args0 + @('--scope', 'user'))
    if ($rc -eq 0 -or $rc -eq -1978335189 -or $rc -eq -1978335135) { Update-PathEnv; return }
    Info ('（只裝給自己用沒成功，代碼 ' + $rc + '，改成一般安裝）')
  }
  Msg ('安裝 ' + $label + '…（跳出「是否允許變更」請按「是」）')
  $rc = Invoke-Tool $script:Winget $args0
  # -1978335189：沒有可用的更新；-1978335135、-1978334963：已經裝過
  if ($rc -ne 0 -and $rc -ne -1978335189 -and $rc -ne -1978335135 -and $rc -ne -1978334963) {
    # -2145844844＝HTTP 404：清單過期，或軟體商把檔案移走了
    if ($rc -eq -2145844844) { Fail ($label + ' 的下載檔找不到（winget 代碼 ' + $rc + '，404）。多半是 winget 的軟體清單太舊：請打開 Microsoft Store，更新「應用程式安裝程式」（App Installer），再按「開始」。還是不行，就自己下載安裝 ' + $label + '，裝好再按「開始」。') }
    $n = Get-InstallerCode $script:ToolLines
    if ($n -eq '3010') {
      # 3010＝裝好了，要重新開機。winget 的清單沒列這個代碼時會誤報成失敗
      Info ($label + '：裝好了，要重新開機才能用')
      $script:NeedReboot += $label
    } else {
      $codes = 'winget 代碼 ' + $rc
      if ($n) { $codes += '，安裝檔代碼 ' + $n }
      Fail ($label + ' 安裝失敗（' + $codes + '）。' + (Get-InstallerAdvice $id $n))
    }
  }
  Update-PathEnv
}

function Install-Base {
  Step '基本軟體（已經裝過的會略過）'
  $script:NeedReboot = @()
  $script:SourceChecked = $false
  if ($Test) { Info '（測試模式：不裝軟體）'; return }
  $script:Winget = Find-Exe @('winget.exe') @((Join-Parts $LocalDir 'Microsoft' 'WindowsApps' 'winget.exe'))
  if (-not $script:Winget) { Fail '這台電腦沒有 winget。請打開 Microsoft Store，搜尋「應用程式安裝程式」（App Installer）安裝或更新，再按一次「開始」。' }

  Install-Winget 'Google.GoogleDrive' 'Google 雲端硬碟'
  Install-Winget 'Obsidian.Obsidian' 'Obsidian'
  Install-Winget 'Microsoft.VisualStudioCode' 'VS Code'
  Install-Winget 'OpenJS.NodeJS.LTS' 'node'
  Install-Winget 'Git.Git' 'Git（Claude Code 需要）' -UserScope
  Install-Winget 'astral-sh.uv' 'uv'

  if (Get-Claude) {
    Info 'Claude Code：已安裝'
  } else {
    Msg '安裝 Claude Code…'
    $rc = Invoke-Tool 'powershell.exe' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', 'irm https://claude.ai/install.ps1 | iex')
    if (-not (Get-Claude)) { Fail ('Claude Code 安裝失敗（代碼 ' + $rc + '）') }
  }
  Add-UserPath (Join-Parts $HomeDir '.local' 'bin')

  $code = Get-Code
  if (-not $code) { Fail '找不到 VS Code 的 code 指令。請重新開機後再按一次「開始」。' }
  $ext = Invoke-Capture $code @('--list-extensions')
  if ($ext -match '(?im)^anthropic\.claude-code$') {
    Info 'VS Code 的 Claude 外掛：已安裝'
  } else {
    Msg '安裝 VS Code 的 Claude 外掛…'
    $rc = Invoke-Tool $code @('--install-extension', 'anthropic.claude-code')
    if ($rc -ne 0) { Fail ('VS Code 的 Claude 外掛安裝失敗（代碼 ' + $rc + '）') }
  }

  if (Test-Path -LiteralPath (Get-McpServer)) {
    Info '知識庫連接器：已安裝'
  } else {
    Msg '安裝知識庫連接器（讓 Claude 讀寫 Obsidian 筆記）…'
    $rc = Invoke-Tool (Get-Npm) @('install', '-g', $McpPkg)
    if ($rc -ne 0 -or -not (Test-Path -LiteralPath (Get-McpServer))) { Fail ('知識庫連接器安裝失敗（代碼 ' + $rc + '）') }
  }

  # 其他軟體都裝完才停：Google 雲端硬碟沒重新開機可能打不開，下一步會找不到知識庫
  if ($script:NeedReboot.Count -gt 0) {
    throw ('TVCA_REBOOT:' + ($script:NeedReboot -join '、') + ' 裝好了，要重新開機才能用。請選「重新啟動」（不是「關機」），開機後再打開這個視窗按「開始」，會從還沒做完的地方繼續。')
  }
}

# ---------- 2. 找知識庫、連接 Claude 與 Obsidian ----------
function Test-Vault([string]$d) {
  if (-not $d) { return $false }
  return ((Test-Path -LiteralPath (Join-Parts $d 'CLAUDE.md') -PathType Leaf) -and (Test-Path -LiteralPath (Join-Parts $d '知識庫') -PathType Container))
}

function Find-Vaults {  # 每個候選輸出一個字串
  $roots = @()
  if ($Test) {
    $roots = $TestRoots
  } else {
    # Google 雲端硬碟通常是 G: 磁碟；多個帳號會各佔一個磁碟代號。系統碟（C:）不掃
    foreach ($d in (Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue)) {
      if ($d.Root -and ($d.Root.TrimEnd('\') -ne $env:SystemDrive)) { $roots += $d.Root }
    }
    # 「鏡像」模式：雲端硬碟在家目錄底下
    foreach ($n in @('My Drive', '我的雲端硬碟', 'Google Drive')) { $roots += (Join-Parts $HomeDir $n) }
  }
  # 先找新名，一個都沒有才找舊名
  foreach ($vn in @($VaultName, $VaultOldName)) {
    $seen = @{}
    foreach ($r in $roots) {
      if (-not $r -or -not (Test-Path -LiteralPath $r)) { continue }
      $cands = @((Join-Parts $r $vn))
      foreach ($l1 in @(Get-ChildItem -LiteralPath $r -Directory -Force -ErrorAction SilentlyContinue)) {
        $cands += (Join-Parts $l1.FullName $vn)
        foreach ($l2 in @(Get-ChildItem -LiteralPath $l1.FullName -Directory -Force -ErrorAction SilentlyContinue)) {
          $cands += (Join-Parts $l2.FullName $vn)
        }
      }
      foreach ($c in $cands) {
        if (-not $seen.ContainsKey($c) -and (Test-Vault $c)) { $seen[$c] = $true; Write-Output $c }
      }
    }
    if ($seen.Count -gt 0) { return }
  }
}

function Start-GoogleDrive {
  if (Get-Process -Name GoogleDriveFS -ErrorAction SilentlyContinue) { return }
  $l = Join-Parts $env:ProgramFiles 'Google' 'Drive File Stream' 'launch.bat'
  if ($l -and (Test-Path -LiteralPath $l)) { Start-Process -FilePath $l -WindowStyle Hidden }
}

function Find-VaultInteractive {
  Step ('尋找知識庫資料夾「' + $VaultName + '」')
  Msg '尋找知識庫資料夾…'
  if (-not $Test) { Start-GoogleDrive }
  for ($attempt = 1; $attempt -le 10; $attempt++) {
    $found = @(Find-Vaults)
    if ($found.Count -eq 1) { return $found[0] }
    if ($found.Count -gt 1) { return (Ask-List '找到不只一個知識庫資料夾（不同的 Google 帳號）。請選這次要用的：' $found) }

    if ($attempt -eq 1) {
      $m = "還沒找到知識庫資料夾。`r`n`r`n1. 打開 Google 雲端硬碟（右下角工作列的雲朵圖示），登入要用的 Google 帳號`r`n2. 等檔案總管左側出現「Google Drive」（通常是 G: 磁碟）`r`n3. 回來按「好了，再找一次」"
    } else {
      $m = "還是找不到「" + $VaultName + "」資料夾（舊名「" + $VaultOldName + "」）。可能的原因：`r`n`r`n• 雲端硬碟還在同步：等一兩分鐘再找`r`n• 知識庫是別人「共用」給這個帳號的：到 drive.google.com →「與我共用」→ 在 " + $VaultName + " 按右鍵 →「整理」→「新增捷徑」→ 放到「我的雲端硬碟」，再回來找`r`n`r`n也可以按「我自己選資料夾」直接指給我。"
    }
    $choice = Ask-Buttons $m @('先結束', '我自己選資料夾', '好了，再找一次')
    if ($choice -eq '好了，再找一次') { continue }
    if ($choice -eq '我自己選資料夾') {
      $v = Ask-Folder ('請選 Google 雲端硬碟裡的「' + $VaultName + '」資料夾（舊名「' + $VaultOldName + '」）')
      if ($v -and (Test-Vault $v)) { return $v }
      if ($v) { [void](Ask-Buttons '這個資料夾不是知識庫（裡面沒有 CLAUDE.md 和「知識庫」資料夾），請再選一次。' @('好')) }
      continue
    }
    return ''
  }
  return ''
}

function Read-Json([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { return $null }
  $t = [IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
  if (-not $t.Trim()) { return $null }
  try { return ($t | ConvertFrom-Json) } catch { return $null }
}
function Write-Utf8([string]$path, [string]$text) {
  $dir = Split-Path -Parent $path
  if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  [IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding $false))
}
function Set-Prop($obj, [string]$name, $value) {
  if ($obj.PSObject.Properties[$name]) { $obj.$name = $value }
  else { $obj | Add-Member -NotePropertyName $name -NotePropertyValue $value }
}
function Test-IsVaultPath([string]$p) {
  if (-not $p) { return $false }
  $t = $p.TrimEnd('\', '/')
  foreach ($vn in @($VaultName, $VaultOldName)) {
    if ($t.EndsWith('\' + $vn) -or $t.EndsWith('/' + $vn)) { return $true }
  }
  return $false
}

# 工作資料夾：允許 Claude 讀寫知識庫資料夾
function Write-WorkspaceSettings([string]$vault) {
  $p = Join-Parts $Workspace '.claude' 'settings.json'
  $d = Read-Json $p
  if (-not $d) { $d = New-Object PSObject }
  if (-not $d.PSObject.Properties['permissions']) { Set-Prop $d 'permissions' (New-Object PSObject) }
  $old = @()
  if ($d.permissions.PSObject.Properties['additionalDirectories']) { $old = @($d.permissions.additionalDirectories) }
  $keep = @($old | Where-Object { $_ -and -not (Test-IsVaultPath ([string]$_)) })
  Set-Prop $d.permissions 'additionalDirectories' ([object[]]($keep + @($vault)))
  Write-Utf8 $p ($d | ConvertTo-Json -Depth 20)
}

# Obsidian 的 vault 清單：登記這個知識庫，拿掉已經不存在的舊位置（換帳號後）
function Register-Obsidian([string]$vault) {
  $p = Join-Parts $AppDataDir 'obsidian' 'obsidian.json'
  $d = Read-Json $p
  if (-not $d -and (Get-Size $p) -gt 0) { Info '（Obsidian 設定檔讀不懂，略過登記；請在 Obsidian 手動 Open folder as vault）'; return }
  if (-not $d) { $d = New-Object PSObject }
  if (-not $d.PSObject.Properties['vaults']) { Set-Prop $d 'vaults' (New-Object PSObject) }
  $vs = $d.vaults
  foreach ($prop in @($vs.PSObject.Properties)) {
    $pth = [string]$prop.Value.path
    if ((Test-IsVaultPath $pth) -and $pth -ne $vault -and -not (Test-Path -LiteralPath $pth)) { $vs.PSObject.Properties.Remove($prop.Name) }
  }
  $key = ''
  foreach ($prop in @($vs.PSObject.Properties)) { if ([string]$prop.Value.path -eq $vault) { $key = $prop.Name } }
  if (-not $key) {
    $key = -join (1..16 | ForEach-Object { '{0:x}' -f (Get-Random -Maximum 16) })
    Set-Prop $vs $key (New-Object PSObject)
  }
  $v = $vs.$key
  Set-Prop $v 'path' $vault
  Set-Prop $v 'ts' ([long]([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()))
  Set-Prop $v 'open' $true
  Write-Utf8 $p ($d | ConvertTo-Json -Depth 20 -Compress)
}

function Close-Obsidian {
  if (-not (Get-Process -Name Obsidian -ErrorAction SilentlyContinue)) { return $true }
  if ($Update) { return $false }   # 更新時不主動關掉使用者的 Obsidian
  [void](Ask-Buttons '要把知識庫登記到 Obsidian，需要先關掉 Obsidian（筆記會自動存好，不會遺失）。' @('好'))
  Get-Process -Name Obsidian -ErrorAction SilentlyContinue | ForEach-Object { [void]$_.CloseMainWindow() }
  for ($i = 0; $i -lt 40; $i++) {
    Start-Sleep -Milliseconds 250; Pump
    if (-not (Get-Process -Name Obsidian -ErrorAction SilentlyContinue)) { return $true }
  }
  return $false
}

# 使用者層的 MCP 連接器現況：'none' 沒有、'ours' 安裝包裝的（mcpvault）、其他＝別的連接器（給人看的簡短說明）
function Get-UserMcp([string]$claude, [string]$name) {
  $p = Join-Parts $HomeDir '.claude.json'
  $d = Read-Json $p
  $txt = ''
  if ($d) {
    if (-not $d.PSObject.Properties['mcpServers'] -or -not $d.mcpServers.PSObject.Properties[$name]) { return 'none' }
    $c = $d.mcpServers.$name
    $all = @([string]$c.command) + @(@($c.args) | ForEach-Object { [string]$_ })
    if (($all -join ' ') -match 'mcpvault') { return 'ours' }
    # 只秀程式名和第一個參數：環境變數、後面的參數可能有 API Key
    $txt = ([IO.Path]::GetFileName([string]$c.command) + ' ' + (@(@($c.args) | Select-Object -First 1) -join '')).Trim()
  } else {
    if ((Get-Size $p) -eq 0 -or -not $claude) { return 'none' }
    # 設定檔太大，PowerShell 5.1 的 JSON 讀不動：改問 claude
    $o = [string](Invoke-Capture $claude @('mcp', 'get', $name))
    if (-not $o.Trim() -or $o -match 'No MCP server') { return 'none' }
    if ($o -match 'mcpvault') { return 'ours' }
    $txt = ((($o -split "`n") | Where-Object { $_ -match '^\s*Command:' } | ForEach-Object { $_.Trim() }) -join ' ')
  }
  if (-not $txt) { $txt = '（看不到內容）' }
  if ($txt.Length -gt 100) { $txt = $txt.Substring(0, 100) + '…' }
  return $txt
}

# 決定公會知識庫的連接器名稱：原本沒有或是安裝包裝的 → obsidian；原本是別的 → 先問（2026-12 同事回報被直接換掉）
function Get-McpName([string]$claude) {
  $cur = Get-UserMcp $claude 'obsidian'
  if ($cur -eq 'none' -or $cur -eq 'ours') { return 'obsidian' }
  if ((Get-UserMcp $claude 'tvca-kb') -eq 'ours') {
    Info ('保留原本的 obsidian 連接器（之前選過）：' + $cur)
    return 'tvca-kb'
  }
  $m = '這台電腦的 Claude 已經有一個叫「obsidian」的連接器：' + "`n" + $cur + "`n`n" +
       '• 它是舊版 TVCA 安裝包裝的，或已經不用了 → 選「換成公會知識庫」' + "`n" +
       '• 它連的是你自己另一個 Obsidian 筆記庫（或 Local REST API 版）→ 選「保留」：另外加一個「tvca-kb」連到公會知識庫，兩個都能用'
  $ans = Ask-Buttons $m @('換成公會知識庫', '保留，另外加一個')
  if ($ans -eq '換成公會知識庫') { return 'obsidian' }
  Info ('保留原本的 obsidian 連接器：' + $cur)
  return 'tvca-kb'
}

# 桌面工作區的說明檔（2026-12 同事回報看不出這個資料夾的用途）
function Write-WorkspaceReadme {
  $lines = @(
    '這是「TVCA 知識庫安裝」建立的 Claude 工作資料夾。',
    '',
    '怎麼用：在 VS Code 選「檔案 → 開啟資料夾」打開這裡，再點右上角的 Claude 圖示開始對話。',
    '裡面的設定（.claude\settings.json）讓 Claude 可以直接讀寫公會知識庫（TVCA知識庫），不用一直問權限。',
    '要交給 Claude 處理的檔案（會議逐字稿、錄音、要整理的資料）也可以先放在這裡。',
    '',
    '可以刪嗎：可以，刪了不會壞任何東西；只是在別的資料夾用 Claude 時，讀寫知識庫會多問幾次權限。',
    '再按一次安裝程式的「開始」會重新建立。'
  )
  Write-Utf8 (Join-Parts $Workspace '先看我.txt') (($lines -join "`r`n") + "`r`n")
}

function Connect-Everything([string]$vault) {
  Step '把 Claude 和 Obsidian 連到知識庫'
  Msg '把 Claude 和 Obsidian 連到知識庫…'
  Info ('知識庫位置：' + $vault)
  if ($Test) {
    Info '（測試模式：略過 claude mcp add）'
  } else {
    $claude = Get-Claude; $node = Get-Node; $server = Get-McpServer
    if (-not $claude) { Fail '找不到 Claude Code：請勾「基本軟體」再按開始。' }
    if (-not $node) { Fail '找不到 node：請勾「基本軟體」再按開始。' }
    if (-not (Test-Path -LiteralPath $server)) { Fail '找不到知識庫連接器：請勾「基本軟體」再按開始。' }
    $script:McpName = Get-McpName $claude
    [void](Invoke-Tool $claude @('mcp', 'remove', 'tvca-kb', '-s', 'user') -Quiet)
    if ($script:McpName -eq 'obsidian') { [void](Invoke-Tool $claude @('mcp', 'remove', 'obsidian', '-s', 'user') -Quiet) }
    $rc = Invoke-Tool $claude @('mcp', 'add', '-s', 'user', $script:McpName, '--', $node, $server, $vault)
    if ($rc -ne 0) { Fail ('Claude 連接知識庫失敗（代碼 ' + $rc + '）') }
    Info ('Claude 的知識庫連接器：' + $script:McpName)
  }

  $reg = $true
  if (-not $Test) { $reg = Close-Obsidian }
  New-Item -ItemType Directory -Force -Path $Workspace | Out-Null
  Write-WorkspaceSettings $vault
  Write-WorkspaceReadme
  if ($reg) { Register-Obsidian $vault }
  else { Info 'Obsidian 沒關掉，略過登記：等一下請在 Obsidian 選「Open folder as vault」，指向上面的知識庫位置' }
}

# %USERPROFILE%\.claude\CLAUDE.md：只換掉安裝包管的那一段，其他內容不動（跟 Mac 版同一段文字）
function Write-ClaudeMd([string]$vault) {
  $p = Join-Parts $HomeDir '.claude' 'CLAUDE.md'
  $start = '<!-- TVCA知識庫 開始'
  $end = '<!-- TVCA知識庫 結束 -->'
  $lines = @(
    ($start + '：安裝包自動寫入，重跑安裝包會更新這一段，請勿手動修改 -->'),
    '## TVCA 知識庫',
    '',
    '- 回覆用繁體中文',
    '- 使用者說「資料庫」「知識庫」「vault」時，指這個 Obsidian vault：',
    ('  `' + $vault + '`'),
    '- 動手前先讀該資料夾裡的 `CLAUDE.md`（工作規則、標記格式），照它做。',
    ('  可以用 ' + $script:McpName + ' 連接器' + $(if ($script:McpName -ne 'obsidian') { '（這台的 obsidian 連接器連的是別的筆記庫，查公會資料不要用它）' } else { '' }) + '，也可以直接讀寫這個路徑；不要重新搜尋硬碟'),
    '- 這個 vault 多人共用（Google 雲端硬碟同步）：不要改 `.obsidian/` 設定資料夾，也不要改 `.團隊skills/`（安裝 App 用的副本）',
    '- vault 的 `CLAUDE.md` 裡指向其他電腦的路徑（例如社群資料同步腳本）',
    '  在這台電腦上不存在；遇到需要它們的步驟就跳過，並告訴使用者'
  )
  if (Test-Path -LiteralPath (Join-Parts $SkillsDst 'tvca-lookup' 'SKILL.md')) {
    $lines += @(
      '',
      '### 查資料順序',
      '',
      '- 回答創投公會、私募公會、公關組相關的問題，先查資料：**知識庫 → 雲端硬碟 → 網路**，前一層夠用就停，每個事實附出處；查不到就說查不到，不要猜',
      '- 細節照 `tvca-lookup` skill；找雲端檔案用 `tvca-drive-search`，整理會議錄音用 `tvca-meeting-notes`'
    )
  }
  $lines += $end
  $block = $lines -join "`n"
  $old = ''
  if (Test-Path -LiteralPath $p) { $old = [IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) }
  $i = $old.IndexOf($start, [StringComparison]::Ordinal)
  $j = $old.IndexOf($end, [StringComparison]::Ordinal)
  if ($i -ge 0 -and $j -gt $i) { $new = $old.Substring(0, $i) + $block + $old.Substring($j + $end.Length) }
  elseif ($old.Trim()) { $new = $old.TrimEnd("`r", "`n") + "`n`n" + $block + "`n" }
  else { $new = $block + "`n" }
  Write-Utf8 $p $new
}

# ---------- 3. 團隊 skills ----------
function Test-IsLink([string]$p) {
  if (-not (Test-Path -LiteralPath $p)) { return $false }
  return [bool]((Get-Item -LiteralPath $p -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)
}

function Install-Skills([string]$vault) {
  Step '團隊 skills'
  Msg '從知識庫複製團隊 skills…'
  $src = Join-Parts $vault $SkillsDirName
  $verFile = Join-Parts $src '版本.txt'
  if (-not (Test-Path -LiteralPath $verFile)) { Fail ('知識庫裡還沒有團隊 skills（找不到 ' + $SkillsDirName + '\版本.txt）。請跟公關組說一聲。') }
  $ver = [string](Get-Content -LiteralPath $verFile -Encoding UTF8 -TotalCount 1)
  New-Item -ItemType Directory -Force -Path $SkillsDst | Out-Null
  $names = @(); $n = 0; $kept = 0; $removed = 0

  foreach ($d in @(Get-ChildItem -LiteralPath $src -Directory -Force | Sort-Object Name)) {
    if (-not (Test-Path -LiteralPath (Join-Parts $d.FullName 'SKILL.md'))) { continue }
    $names += $d.Name
    $dst = Join-Parts $SkillsDst $d.Name
    if (Test-IsLink $dst) { Info ($d.Name + '：這台是用連結指到原始檔（維護者電腦），不覆蓋'); $kept++; continue }
    $tmp = Join-Parts $SkillsDst ('.tmp-' + $d.Name)
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    try {
      Copy-Item -LiteralPath $d.FullName -Destination $tmp -Recurse -Force
    } catch {
      Fail ('複製 ' + $d.Name + ' 失敗（雲端硬碟可能還在同步，等一下再按一次開始）')
    }
    Get-ChildItem -LiteralPath $tmp -Recurse -Force -Directory -Filter '__pycache__' -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    Get-ChildItem -LiteralPath $tmp -Recurse -Force -File -Filter '.DS_Store' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Recurse -Force }
    Rename-Item -LiteralPath $tmp -NewName $d.Name
    Info ($d.Name + '：已更新')
    $n++
  }
  if ($names.Count -eq 0) { Fail ('知識庫的 ' + $SkillsDirName + ' 裡沒有任何 skill。請跟公關組說一聲。') }

  # 雲端已經拿掉的 skill：只移除之前由安裝包裝的
  $listFile = Join-Parts $SkillsDst '.tvca-skills-list'
  if (Test-Path -LiteralPath $listFile) {
    foreach ($old in @(Get-Content -LiteralPath $listFile -Encoding UTF8)) {
      $old = $old.Trim()
      if (-not $old -or $names -contains $old) { continue }
      $od = Join-Parts $SkillsDst $old
      if ((Test-Path -LiteralPath $od) -and -not (Test-IsLink $od)) {
        Remove-Item -LiteralPath $od -Recurse -Force
        Info ($old + '：雲端已移除，這台也移除'); $removed++
      }
    }
  }
  Write-Utf8 $listFile (($names -join "`n") + "`n")
  Write-Utf8 (Join-Parts $SkillsDst '.tvca-skills-version') ($ver + "`n")

  # 先把 skills 要用的 Python 和套件下載好，第一次用才不會等很久
  $uv = Get-Uv
  if (-not $Test -and $uv) {
    Msg '準備 skills 要用的 Python…'
    [void](Invoke-Tool $uv @('python', 'install', '3.11') -Quiet)
    [void](Invoke-Tool $uv @('run', '-q', '--python', '3.11', '--with', 'opencc-python-reimplemented', '--with', 'pyyaml', 'python', '-c', 'import opencc, yaml') -Quiet)
  }
  Info ('團隊 skills 版本：' + $ver)
  $script:SkillsResult = '已更新 ' + $n + ' 個'
  if ($kept -gt 0) { $script:SkillsResult += '，' + $kept + ' 個連結沒動' }
  if ($removed -gt 0) { $script:SkillsResult += '，移除 ' + $removed + ' 個' }
}

# ---------- 4. 會議錄音轉文字 ----------
function Get-Download([string]$url, [string]$dest, [long]$size, [string]$label) {
  if ((Get-Size $dest) -eq $size) { Info ($label + '：已下載'); return }
  Msg ('下載' + $label + '（' + [long]($size / 1e6) + ' MB）…')
  $part = $dest + '.part'
  if ((Get-Size $part) -ne $size) {
    $script:DownloadLabel = '下載' + $label
    $rc = Invoke-Tool (Get-Curl) @('-L', '--fail', '--retry', '3', '--retry-delay', '3', '-sS', '-C', '-', '-o', $part, $url) -WatchFile $part -WatchTotal $size
    Reset-Bar
    if ($rc -ne 0) { Fail ($label + '下載中斷（curl 代碼 ' + $rc + '）。再按一次「開始」會從斷掉的地方接著下載。') }
  }
  if ((Get-Size $part) -ne $size) {
    Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
    Fail ($label + '下載的檔案大小不對，已刪掉，請再按一次「開始」重新下載。')
  }
  Move-Item -LiteralPath $part -Destination $dest -Force
}

function Install-WhisperCli {
  Msg '下載 whisper-cli（語音辨識程式）…'
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  $want = 'whisper-bin-x64.zip'
  if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { $want = 'whisper-bin-win-cpu-arm64.zip' }
  # 官方的 Windows 版放在編號發行（bNNNN）裡，名稱偶爾會變，往回找最近有這個檔的
  try {
    $rels = Invoke-RestMethod -Uri 'https://api.github.com/repos/ggml-org/whisper.cpp/releases?per_page=20' -UserAgent 'tvca-setup' -UseBasicParsing
  } catch { Fail '連不到 GitHub 查 whisper 的下載位置，請確認網路後再按一次「開始」。' }
  $url = ''
  foreach ($r in $rels) {
    foreach ($a in $r.assets) { if ($a.name -eq $want) { $url = $a.browser_download_url; break } }
    if ($url) { break }
  }
  if (-not $url) { Fail ('找不到 whisper 的 Windows 版下載檔（' + $want + '）。請截圖給公關組。') }
  $zip = Join-Parts $env:TEMP $want
  $rc = Invoke-Tool (Get-Curl) @('-L', '--fail', '--retry', '3', '-sS', '-o', $zip, $url)
  if ($rc -ne 0) { Fail ('whisper-cli 下載失敗（curl 代碼 ' + $rc + '）') }
  $dest = Join-Parts $LocalDir 'Programs' 'whisper-cpp'
  if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
  Expand-Archive -LiteralPath $zip -DestinationPath $dest -Force
  Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
  $exe = Get-ChildItem -LiteralPath $dest -Recurse -Filter 'whisper-cli.exe' | Select-Object -First 1
  if (-not $exe) { Fail '解壓縮後找不到 whisper-cli.exe。請截圖給公關組。' }
  Add-UserPath $exe.DirectoryName
  Info ('whisper-cli：' + $exe.FullName)
}

function Install-Whisper {
  Step '會議錄音轉文字（whisper）'
  if (-not $Test) {
    if (-not $script:Winget) { $script:Winget = Find-Exe @('winget.exe') @((Join-Parts $LocalDir 'Microsoft' 'WindowsApps' 'winget.exe')) }
    if (-not $script:Winget) { Fail '這台電腦沒有 winget，裝不了 ffmpeg。請先到 Microsoft Store 安裝「應用程式安裝程式」。' }
    Install-Winget 'Gyan.FFmpeg' 'ffmpeg'
    if (Find-Exe @('whisper-cli.exe') @()) { Info 'whisper-cli：已安裝' } else { Install-WhisperCli }
  }
  New-Item -ItemType Directory -Force -Path $ModelDir | Out-Null
  $need = $ModelSize - (Get-Size (Join-Parts $ModelDir ($ModelName + '.part'))) + 500MB
  $free = (New-Object System.IO.DriveInfo([IO.Path]::GetPathRoot($ModelDir))).AvailableFreeSpace
  if ((Get-Size (Join-Parts $ModelDir $ModelName)) -ne $ModelSize -and $free -lt $need) {
    Fail ('硬碟空間不夠：語音模型要 ' + [Math]::Ceiling($need / 1e9) + ' GB，現在只剩 ' + [Math]::Floor($free / 1e9) + ' GB。清出空間後再按一次開始。')
  }
  Get-Download $ModelUrl (Join-Parts $ModelDir $ModelName) $ModelSize '語音模型'
  Get-Download $VadUrl (Join-Parts $ModelDir $VadName) $VadSize '靜音偵測模型'
}

# ---------- 主流程 ----------
function Invoke-Steps([string[]]$chosen) {
  if ($chosen -contains 'base') {
    Set-StepState 'base' 'running'; Install-Base; Set-StepState 'base' 'done' '都裝好了'
  } else { Set-StepState 'base' 'skip' }

  Set-StepState 'connect' 'running'
  $vault = Find-VaultInteractive
  if (-not $vault) { Fail '沒有找到知識庫資料夾，先結束。準備好之後再按一次「開始」就好。' }
  $script:Vault = $vault
  Connect-Everything $vault
  Set-StepState 'connect' 'done' '已連接'

  if ($chosen -contains 'skills') {
    Set-StepState 'skills' 'running'; Install-Skills $vault; Set-StepState 'skills' 'done' $script:SkillsResult
  } else { Set-StepState 'skills' 'skip' }

  if ($chosen -contains 'whisper') {
    Set-StepState 'whisper' 'running'; Install-Whisper; Set-StepState 'whisper' 'done' '已安裝'
  } else { Set-StepState 'whisper' 'skip' }

  Write-ClaudeMd $vault
  Step '完成'
  Info ('知識庫位置：' + $vault)
  Info ('Claude 工作資料夾：' + $Workspace)
}

# 連接器設定裡現在指的是哪一個知識庫（JSON 裡 \ 會寫成 \\）；沒有就回傳空字串
function Get-ConnectedVault([string[]]$found) {
  $cj = Join-Parts $HomeDir '.claude.json'
  if (-not (Test-Path -LiteralPath $cj)) { return '' }
  # 先只看連接器那一段：整份設定檔還有「開過的資料夾」紀錄，直接打開過知識庫資料夾的會被誤認成已連接
  $d = Read-Json $cj
  if ($d) {
    if (-not $d.PSObject.Properties['mcpServers']) { return '' }
    $vals = @()
    foreach ($prop in @($d.mcpServers.PSObject.Properties)) { $vals += @(@($prop.Value.args) | ForEach-Object { [string]$_ }) }
    foreach ($fv in $found) { if ($fv -and $vals -contains $fv) { return $fv } }
    return ''
  }
  # 設定檔太大、PowerShell 5.1 讀不動時，退回整份找字
  $cjText = [IO.File]::ReadAllText($cj, [System.Text.Encoding]::UTF8)
  foreach ($fv in $found) { if ($fv -and ($cjText.Contains($fv.Replace('\', '\\')) -or $cjText.Contains($fv))) { return $fv } }
  return ''
}

# 更新（不開視窗）：連接位置沒變就不重連，只更新 skills、CLAUDE.md 那一段和說明檔（跟 Mac 版 update_all 同一套規則）
function Invoke-Update {
  Step '更新 TVCA 工具'
  $found = @(Find-Vaults)
  if ($found.Count -eq 0) { Fail ('找不到知識庫資料夾「' + $VaultName + '」。請確認 Google 雲端硬碟有打開、已登入；還是不行就打開安裝程式按「開始」，會一步步帶你。') }
  $vault = [string](Get-ConnectedVault $found)
  if ($vault) {
    Info ('知識庫連接：沒有變動（' + $vault + '）')
    $script:McpName = Get-McpName (Get-Claude)
    if (Test-Path -LiteralPath $Workspace) { Write-WorkspaceReadme }
  } else {
    if ($found.Count -gt 1) { Fail '找到不只一個知識庫資料夾，沒辦法自己決定要用哪一個。請打開安裝程式按「開始」選一次。' }
    $vault = [string]$found[0]
    Connect-Everything $vault
  }
  $script:Vault = $vault

  $verFile = Join-Parts $SkillsDst '.tvca-skills-version'
  $oldVer = ''
  if (Test-Path -LiteralPath $verFile) { $oldVer = [string](Get-Content -LiteralPath $verFile -Encoding UTF8 -TotalCount 1) }
  Install-Skills $vault
  $newVer = [string](Get-Content -LiteralPath $verFile -Encoding UTF8 -TotalCount 1)
  Write-ClaudeMd $vault

  Step '更新完成'
  if ($oldVer -eq $newVer) { Info ('團隊 skills：本來就是最新版（' + $newVer + '）') }
  else {
    if (-not $oldVer) { $oldVer = '還沒裝過' }
    Info ('團隊 skills：' + $oldVer + ' → ' + $newVer)
  }
  Info '開一個新對話就會用到新版。'
}

function Get-ErrorText($err) {
  $m = [string]$err.Exception.Message
  if ($m.StartsWith('TVCA_FAIL:')) { return $m.Substring(10) }
  if ($m.StartsWith('TVCA_REBOOT:')) { return $m.Substring(12) }
  if ($m -eq 'TVCA_ABORT') { return '已中止。' }
  return ('發生沒預期的錯誤：' + $m + '（第 ' + $err.InvocationInfo.ScriptLineNumber + ' 行）')
}

# 打開視窗時檢查現況（不改任何東西）：回傳 @{ 項目 = @(是否OK, 說明) }
function Get-ScanInfo {
  $s = @{}
  $miss = @()
  if (-not (Test-P (Join-Parts $env:ProgramFiles 'Google' 'Drive File Stream'))) { $miss += 'Google 雲端硬碟' }
  if (-not (Get-ObsidianExe)) { $miss += 'Obsidian' }
  if (-not (Get-Code)) { $miss += 'VS Code' }
  if (-not (Get-Node)) { $miss += 'node' }
  if (-not (Get-Git)) { $miss += 'Git' }
  if (-not (Get-Uv)) { $miss += 'uv' }
  if (-not (Get-Claude)) { $miss += 'Claude Code' }
  if (-not (Test-P (Get-McpServer))) { $miss += '知識庫連接器' }
  if ($miss.Count -eq 0) { $s.base = @($true, '都裝好了') } else { $s.base = @($false, ('還沒裝：' + ($miss -join '、'))) }

  $found = @(Find-Vaults)
  # 已連接＝連接器設定裡有這次找到的位置；根資料夾改名後還指著舊位置的，算還沒連接
  $connected = [bool](Get-ConnectedVault $found)
  if ($found.Count -eq 0) { $s.connect = @($false, '還沒找到知識庫（安裝時會帶你）') }
  elseif ($connected) { $s.connect = @($true, '已連接；重跑會重新檢查') }
  else { $s.connect = @($false, '找到知識庫，還沒連接') }

  $localVer = ''; $cloudVer = ''
  $lv = Join-Parts $SkillsDst '.tvca-skills-version'
  if (Test-Path -LiteralPath $lv) { $localVer = [string](Get-Content -LiteralPath $lv -Encoding UTF8 -TotalCount 1) }
  if ($found.Count -gt 0) {
    $cv = Join-Parts $found[0] $SkillsDirName '版本.txt'
    if (Test-Path -LiteralPath $cv) { $cloudVer = [string](Get-Content -LiteralPath $cv -Encoding UTF8 -TotalCount 1) }
  }
  if (-not $localVer) { $s.skills = @($false, '還沒裝') }
  elseif ($cloudVer -and $cloudVer -ne $localVer) { $s.skills = @($false, ('有新版（' + $cloudVer + '）')) }
  else { $s.skills = @($true, ('已是最新版（' + $localVer + '）')) }

  if ((Find-Exe @('whisper-cli.exe') @()) -and (Get-Size (Join-Parts $ModelDir $ModelName)) -eq $ModelSize) { $s.whisper = @($true, '已安裝') }
  else { $s.whisper = @($false, '沒裝') }
  return $s
}

# ---------- 更新模式：不開視窗 ----------
if ($Update) {
  # 輸出是給 Claude 讀的：不設 UTF-8 的話，中文版 Windows 會用 Big5 輸出，中文變亂碼
  try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch { }
  New-Item -ItemType Directory -Force -Path $LocalDir | Out-Null
  if (-not $Test) { Update-PathEnv }
  try { Invoke-Update; exit 0 } catch { Write-Log ('[卡住了] ' + (Get-ErrorText $_)); exit 1 }
}

# ---------- 測試模式：不開視窗 ----------
if ($Test) {
  New-Item -ItemType Directory -Force -Path $LocalDir | Out-Null
  if ($Steps -eq 'scan') {
    $s = Get-ScanInfo
    foreach ($k in @('base', 'connect', 'skills', 'whisper')) { Write-Host ('@@SCAN ' + $k + ' ' + $(if ($s[$k][0]) { 'ok' } else { 'todo' }) + ' ' + $s[$k][1]) }
    exit 0
  }
  try {
    Invoke-Steps ($Steps -split ',')
    Write-Host ('@@DONE ' + $script:Vault)
    exit 0
  } catch {
    Write-Host ('@@FAIL ' + (Get-ErrorText $_))
    exit 1
  }
}

# ---------- 視窗 ----------
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class TvcaWin { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow(); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int n); }'
[void][TvcaWin]::SetProcessDPIAware()
[System.Windows.Forms.Application]::EnableVisualStyles()
$g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
$script:Scale = $g.DpiX / 96.0
$g.Dispose()
Update-PathEnv

$W = Px 640
$Order = @('base', 'connect', 'skills', 'whisper')
$Defs = @{
  base    = @('基本軟體', 'Google 雲端硬碟、Obsidian、VS Code、Git、Claude Code。已經裝過的會略過', $true, $false)
  connect = @('連接知識庫', '找到「TVCA知識庫」資料夾，讓 Claude 和 Obsidian 讀得到（每次都會做）', $true, $true)
  skills  = @('團隊 skills', '查資料順序、雲端硬碟查找機、會議記錄機器。從知識庫複製最新版', $true, $false)
  whisper = @('會議錄音轉文字', '本機轉會議錄音，要下載約 1.7 GB。一般筆電很慢（45 分鐘錄音要 1 小時以上），建議改用外部服務轉逐字稿；不轉錄音的人不用勾', $false, $false)
}

function New-Label([string]$text, [float]$size = 9.5, [bool]$bold = $false, $color = $null, [int]$maxWidth = 0) {
  $l = New-Object System.Windows.Forms.Label
  $l.Text = $text; $l.AutoSize = $true; $l.Font = New-Font $size $bold
  if ($color) { $l.ForeColor = $color }
  if ($maxWidth -gt 0) { $l.MaximumSize = New-Object System.Drawing.Size($maxWidth, 0) }
  $l.Margin = New-Object System.Windows.Forms.Padding(0, (Px 2), 0, (Px 2))
  return $l
}
function New-Button([string]$text) {
  $b = New-Object System.Windows.Forms.Button
  $b.Text = $text; $b.AutoSize = $true; $b.Font = New-Font 10
  $b.Padding = New-Object System.Windows.Forms.Padding((Px 10), (Px 3), (Px 10), (Px 3))
  return $b
}

$form = New-Object System.Windows.Forms.Form
$form.Text = 'TVCA 知識庫安裝'
$form.FormBorderStyle = 'FixedSingle'; $form.MaximizeBox = $false
$form.StartPosition = 'CenterScreen'
$form.AutoSize = $true; $form.AutoSizeMode = 'GrowAndShrink'
$form.AutoScaleMode = 'None'
$form.Font = New-Font 9.5
$form.BackColor = [System.Drawing.Color]::White

$main = New-Object System.Windows.Forms.FlowLayoutPanel
$main.FlowDirection = 'TopDown'; $main.WrapContents = $false
$main.AutoSize = $true; $main.AutoSizeMode = 'GrowAndShrink'
$main.Padding = New-Object System.Windows.Forms.Padding((Px 22))
[void]$form.Controls.Add($main)

[void]$main.Controls.Add((New-Label 'TVCA 知識庫工作環境' 16 $true))
$sub = New-Label '第一次安裝、換 Google 帳號、更新團隊 skills，都是打開這個視窗按「開始」。' 9.5 $false ([System.Drawing.Color]::DimGray) $W
$sub.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, (Px 12))
[void]$main.Controls.Add($sub)

# 完成／卡住的說明框（平常隱藏）
$result = New-Object System.Windows.Forms.FlowLayoutPanel
$result.FlowDirection = 'TopDown'; $result.WrapContents = $false; $result.AutoSize = $true
$result.Padding = New-Object System.Windows.Forms.Padding((Px 12)); $result.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, (Px 12))
$result.MinimumSize = New-Object System.Drawing.Size($W, 0); $result.Visible = $false
$resultTitle = New-Label '' 12 $true
$resultText = New-Label '' 9.5 $false $null ($W - (Px 26))
$resultBtns = New-Object System.Windows.Forms.FlowLayoutPanel
$resultBtns.AutoSize = $true; $resultBtns.WrapContents = $false
$btnReveal = New-Button '在檔案總管顯示知識庫'
$btnCode = New-Button '打開 VS Code'
[void]$resultBtns.Controls.Add($btnReveal); [void]$resultBtns.Controls.Add($btnCode)
[void]$result.Controls.Add($resultTitle); [void]$result.Controls.Add($resultText); [void]$result.Controls.Add($resultBtns)
[void]$main.Controls.Add($result)

# 勾選清單
$box = New-Object System.Windows.Forms.FlowLayoutPanel
$box.FlowDirection = 'TopDown'; $box.WrapContents = $false; $box.AutoSize = $true
$box.BorderStyle = 'FixedSingle'; $box.BackColor = [System.Drawing.Color]::FromArgb(250, 250, 250)
$box.Padding = New-Object System.Windows.Forms.Padding((Px 10), (Px 4), (Px 10), (Px 4))
$rows = @{}
foreach ($id in $Order) {
  $def = $Defs[$id]
  $t = New-Object System.Windows.Forms.TableLayoutPanel
  $t.ColumnCount = 2; $t.RowCount = 2; $t.AutoSize = $true; $t.AutoSizeMode = 'GrowAndShrink'
  [void]$t.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, ($W - (Px 200)))))
  [void]$t.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, (Px 170))))
  $t.Margin = New-Object System.Windows.Forms.Padding(0, (Px 6), 0, (Px 6))
  $cb = New-Object System.Windows.Forms.CheckBox
  $cb.Text = $def[0]; $cb.Font = New-Font 10.5 $true; $cb.AutoSize = $true
  $cb.Checked = $def[2]; $cb.Enabled = -not $def[3]
  $st = New-Label '' 9.5 $false ([System.Drawing.Color]::DimGray) (Px 170)
  $st.Anchor = 'Right'; $st.TextAlign = 'MiddleRight'
  $sl = New-Label $def[1] 9 $false ([System.Drawing.Color]::DimGray) ($W - (Px 210))
  $sl.Margin = New-Object System.Windows.Forms.Padding((Px 20), 0, 0, 0)
  [void]$t.Controls.Add($cb, 0, 0); [void]$t.Controls.Add($st, 1, 0); [void]$t.Controls.Add($sl, 0, 1)
  [void]$box.Controls.Add($t)
  $rows[$id] = @{ Check = $cb; Status = $st; Title = $def[0]; Locked = $def[3] }
}
[void]$main.Controls.Add($box)

$bar = New-Object System.Windows.Forms.ProgressBar
$bar.Width = $W; $bar.Height = Px 14; $bar.Style = 'Marquee'; $bar.MarqueeAnimationSpeed = 30; $bar.Visible = $false
$bar.Margin = New-Object System.Windows.Forms.Padding(0, (Px 14), 0, (Px 4))
[void]$main.Controls.Add($bar)
$status = New-Label '正在檢查這台電腦…' 9.5 $false $null $W
[void]$main.Controls.Add($status)

$logToggle = New-Object System.Windows.Forms.CheckBox
$logToggle.Text = '顯示詳細紀錄'; $logToggle.AutoSize = $true
$logToggle.Margin = New-Object System.Windows.Forms.Padding(0, (Px 8), 0, (Px 4))
[void]$main.Controls.Add($logToggle)
$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Multiline = $true; $logBox.ReadOnly = $true; $logBox.ScrollBars = 'Vertical'; $logBox.WordWrap = $false
$logBox.Width = $W; $logBox.Height = Px 170; $logBox.Visible = $false; $logBox.Font = New-Font 9
$logBox.BackColor = [System.Drawing.Color]::White
[void]$main.Controls.Add($logBox)
$logToggle.Add_CheckedChanged({ $logBox.Visible = $logToggle.Checked })

$btnRow = New-Object System.Windows.Forms.FlowLayoutPanel
$btnRow.FlowDirection = 'RightToLeft'; $btnRow.WrapContents = $false
$btnRow.AutoSize = $true; $btnRow.MinimumSize = New-Object System.Drawing.Size($W, 0)
$btnRow.Margin = New-Object System.Windows.Forms.Padding(0, (Px 12), 0, 0)
$btnStart = New-Button '開始'
$btnQuit = New-Button '結束'
$btnStop = New-Button '中止'
$btnLog = New-Button '打開紀錄檔'
foreach ($b in @($btnStart, $btnQuit, $btnStop, $btnLog)) { [void]$btnRow.Controls.Add($b) }
[void]$main.Controls.Add($btnRow)

$script:UI = @{ Form = $form; Rows = $rows; Bar = $bar; Status = $status; Log = $logBox
                Result = $result; ResultTitle = $resultTitle; ResultText = $resultText; ResultBtns = $resultBtns }

function Set-Phase([string]$phase) {
  $u = $script:UI
  $editable = ($phase -eq 'ready' -or $phase -eq 'done' -or $phase -eq 'failed')
  foreach ($id in $Order) { $u.Rows[$id].Check.Enabled = $editable -and -not $u.Rows[$id].Locked }
  $btnStart.Visible = $editable
  $btnStart.Enabled = ($phase -ne 'scanning')
  $btnQuit.Visible = ($phase -ne 'running')
  $btnStop.Visible = ($phase -eq 'running')
  $btnLog.Visible = ($phase -eq 'done' -or $phase -eq 'failed')
  if ($phase -eq 'failed') { $btnStart.Text = '再試一次' } elseif ($phase -eq 'done') { $btnStart.Text = '再跑一次'; $btnQuit.Text = '關閉' } else { $btnStart.Text = '開始' }
  $u.Bar.Visible = ($phase -eq 'running' -or $phase -eq 'scanning')
  $u.Status.Visible = ($phase -ne 'done' -and $phase -ne 'failed')
  if ($phase -eq 'running' -or $phase -eq 'scanning') { $u.Bar.Style = 'Marquee' }
  $form.AcceptButton = $(if ($phase -eq 'done') { $btnQuit } else { $btnStart })
}

function Show-Result([bool]$ok, [string]$text, [string]$title = '⚠ 卡住了') {
  $u = $script:UI
  if ($ok) {
    $u.ResultTitle.Text = '✓ 完成了！'; $u.ResultTitle.ForeColor = [System.Drawing.Color]::ForestGreen
    $u.Result.BackColor = [System.Drawing.Color]::FromArgb(236, 248, 238)
  } else {
    $u.ResultTitle.Text = $title; $u.ResultTitle.ForeColor = [System.Drawing.Color]::DarkOrange
    $u.Result.BackColor = [System.Drawing.Color]::FromArgb(253, 243, 230)
  }
  $u.ResultBtns.Visible = $ok
  $u.ResultText.Text = $text
  $u.Result.Visible = $true
}

function Start-Run {
  $chosen = @()
  foreach ($id in $Order) {
    $r = $script:UI.Rows[$id]
    if ($r.Check.Checked) { $chosen += $id; $r.Status.Text = '' } else { $r.Status.Text = '這次不做'; $r.Status.ForeColor = [System.Drawing.Color]::Gray }
  }
  $script:Abort = $false; $script:Running = $true; $script:Vault = ''
  $script:UI.Result.Visible = $false
  $script:UI.Log.Clear()
  Set-Phase 'running'
  Write-Log ''
  Write-Log ('========== ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '　' + ($chosen -join ',') + '　' + [Environment]::OSVersion.VersionString)
  try {
    Invoke-Steps $chosen
    Show-Result $true ("知識庫位置：" + $script:Vault + "`r`n`r`n第一次安裝還剩兩件事：`r`n1. 按「在檔案總管顯示知識庫」，在「" + (Split-Path -Leaf $script:Vault) + "」上按右鍵 → 找 Google 雲端硬碟的「離線存取」→「可離線使用」（約 1.5 GB），Claude 讀檔才會快。Windows 11 要先點「顯示其他選項」。`r`n2. 按「打開 VS Code」，點右上角的 Claude 圖示（星芒）用公司帳號登入，問它「知識庫的索引有哪些分類？」能回答就完成了。`r`n`r`n之後要用 Claude，打開桌面的「TVCA工作區」資料夾就好。Obsidian 會自己出現知識庫。")
    Set-Phase 'done'
  } catch {
    $script:Abort = $false
    $reboot = ([string]$_.Exception.Message).StartsWith('TVCA_REBOOT:')
    $m = Get-ErrorText $_
    $state = 'fail'; if ($reboot) { $state = 'reboot' }
    foreach ($id in $Order) { if ($script:UI.Rows[$id].Status.Text -eq '進行中…') { Set-StepState $id $state } }
    if ($reboot) {
      Info ('[要重新開機] ' + $m)
      Show-Result $false $m '重新開機後再繼續'
    } else {
      Info ('[卡住了] ' + $m)
      Show-Result $false ($m + "`r`n`r`n可以按「再試一次」。還是不行，請把這個視窗截圖，傳給幫你安裝的人。")
    }
    Set-Phase 'failed'
  } finally {
    $script:Running = $false
  }
  if ($script:CloseAfter) { $form.Close() }
}

$btnStart.Add_Click({ Start-Run })
$btnQuit.Add_Click({ $form.Close() })
$btnStop.Add_Click({ $script:Abort = $true })
$btnLog.Add_Click({ if (Test-Path -LiteralPath $LogFile) { Start-Process -FilePath 'notepad.exe' -ArgumentList (Quote-Arg $LogFile) } })
$btnReveal.Add_Click({ if ($script:Vault) { Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,' + (Quote-Arg $script:Vault)) } })
$btnCode.Add_Click({ $c = Get-Code; if ($c) { Start-Process -FilePath $c -ArgumentList (Quote-Arg $Workspace) -WindowStyle Hidden } })

$form.Add_FormClosing({
  param($sender, $e)
  if ($script:Running) {
    $e.Cancel = $true
    $ans = [System.Windows.Forms.MessageBox]::Show($form, "安裝還在進行中。現在關掉會中止安裝，之後再打開按「開始」會從還沒做完的地方繼續。`r`n`r`n確定要中止並關閉嗎？", 'TVCA 知識庫安裝', 'YesNo', 'Warning')
    if ($ans -eq 'Yes') { $script:Abort = $true; $script:CloseAfter = $true }
  }
})

$form.Add_Shown({
  Set-Phase 'scanning'
  [System.Windows.Forms.Application]::DoEvents()
  try {
    $s = Get-ScanInfo
    foreach ($id in $Order) {
      $r = $script:UI.Rows[$id]
      $r.Status.Text = $s[$id][1]
      if ($s[$id][0]) { $r.Status.ForeColor = [System.Drawing.Color]::ForestGreen } else { $r.Status.ForeColor = [System.Drawing.Color]::DarkOrange }
    }
    $script:UI.Rows['base'].Check.Checked = -not $s['base'][0]
  } catch {
    Info ('（檢查現況時出錯：' + $_.Exception.Message + '）')
  }
  $script:UI.Status.Text = '勾好要做的事，按「開始」。'
  Set-Phase 'ready'
})

try {
  [void][TvcaWin]::ShowWindow([TvcaWin]::GetConsoleWindow(), 0)   # 藏起黑色主控台視窗
  [void]$form.ShowDialog()
} catch {
  [void][TvcaWin]::ShowWindow([TvcaWin]::GetConsoleWindow(), 5)
  Write-Host ('出錯了：' + $_.Exception.Message + '（第 ' + $_.InvocationInfo.ScriptLineNumber + ' 行）') -ForegroundColor Red
  Write-Host '請把這個視窗截圖，傳給幫你安裝的人。'
  exit 1
}
exit 0
