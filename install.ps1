# Meduza installer. Easiest way, paste into PowerShell:
#   irm https://raw.githubusercontent.com/Rezerost/Meduza/main/install.ps1 | iex
# or double-click "Install Meduza.cmd". Running it again updates Meduza in place.
#   -Dir <folder>   install somewhere else (default: %LOCALAPPDATA%\Meduza, or the current install's folder)
#   -Uninstall      remove the task and shortcuts (clips, log and settings stay)
param([switch]$Uninstall, [string]$Dir)
& {
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is very slow with the progress bar on in Windows PowerShell
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$repo = 'https://raw.githubusercontent.com/Rezerost/Meduza/main'
$task = 'Meduza'
$links = @([Environment]::GetFolderPath('Desktop'), "$env:APPDATA\Microsoft\Windows\Start Menu\Programs") | ForEach-Object { "$_\Meduza.lnk" }
function Say($text, $color = 'Gray') { Write-Host $text -ForegroundColor $color }

function Get-Workers { Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object CommandLine -match 'autocompress\.ps1' }
function Stop-Workers {   # ask every running worker to quit via its STOP file, wait up to 30 s
  $dirs = Get-Workers | ForEach-Object { if ($_.CommandLine -match '-File\s+"?(.+?autocompress\.ps1)') { Split-Path $Matches[1] } } | Select-Object -Unique
  foreach ($d in $dirs) { New-Item "$d\STOP" -ItemType File -Force | Out-Null }
  for ($i = 0; $i -lt 30 -and (Get-Workers); $i++) { Start-Sleep 1 }
  # still running (stuck)? end it, or the new one can't start; the clip being worked on is left untouched
  Get-Workers | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  Get-Process HandBrakeCLI -ErrorAction SilentlyContinue | Where-Object { $_.Path -like '*\HandBrakeCLI\HandBrakeCLI.exe' } | Stop-Process -Force -ErrorAction SilentlyContinue
  foreach ($d in $dirs) { Remove-Item "$d\STOP" -ErrorAction SilentlyContinue }
}

if ($Uninstall) {
  Stop-Workers
  Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
  $links | ForEach-Object { Remove-Item $_ -ErrorAction SilentlyContinue }
  Say 'Meduza removed (task and shortcuts). Your clips, log.csv and settings were not touched.' Green
  return
}

# where to install: -Dir, else the folder of an existing install (update), else %LOCALAPPDATA%\Meduza
if (-not $Dir) {
  $old = (Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue).Actions | Select-Object -First 1
  if ($old.Arguments -match '-File "([^"]+)\\autocompress\.ps1"') { $Dir = $Matches[1] } else { $Dir = "$env:LOCALAPPDATA\Meduza" }
}
New-Item -ItemType Directory -Force $Dir | Out-Null
$Dir = (Resolve-Path -LiteralPath $Dir).Path
Say "Installing Meduza to $Dir" Cyan

# 1. Meduza's own scripts: copied from next to this installer (ZIP download), else fetched from GitHub (one-liner)
foreach ($f in 'autocompress.ps1', 'window.ps1', 'install.ps1', 'Meduza.cs', 'meduza.ico') {
  $src = if ($PSScriptRoot) { Join-Path $PSScriptRoot $f }
  if ($src -and (Test-Path -LiteralPath $src)) {
    if ((Resolve-Path -LiteralPath $src).Path -ne (Join-Path $Dir $f)) { Copy-Item -LiteralPath $src (Join-Path $Dir $f) -Force }
  } else { Invoke-WebRequest "$repo/$f" -OutFile (Join-Path $Dir $f) -UseBasicParsing }
}
Get-ChildItem -LiteralPath $Dir -Filter *.ps1 | Unblock-File

# 2. ffprobe (part of ffmpeg) checks every clip before and after
function Find-FFprobe {
  $p = (Get-Command ffprobe -ErrorAction SilentlyContinue).Source
  if (-not $p) { $p = (Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages\Gyan.FFmpeg*\*\bin\ffprobe.exe" -ErrorAction SilentlyContinue | Select-Object -First 1).FullName }
  $p
}
if (-not (Find-FFprobe)) {
  $winget = (Get-Command winget -ErrorAction SilentlyContinue).Source
  if (-not $winget -and (Test-Path "$env:LOCALAPPDATA\Microsoft\WindowsApps\winget.exe")) { $winget = "$env:LOCALAPPDATA\Microsoft\WindowsApps\winget.exe" }
  if (-not $winget) { throw 'ffmpeg is needed but winget is missing. Install "App Installer" from the Microsoft Store, then run this again.' }
  Say 'Installing ffmpeg with winget (one time, about 100 MB)...'
  & $winget install --id Gyan.FFmpeg --exact --silent --accept-source-agreements --accept-package-agreements | Out-Null
  if (-not (Find-FFprobe)) { throw 'ffmpeg install did not finish. Run:  winget install Gyan.FFmpeg   then run this installer again.' }
}

# 3. HandBrakeCLI from HandBrake's official GitHub release
if (-not (Test-Path "$Dir\HandBrakeCLI\HandBrakeCLI.exe")) {
  $rel = Invoke-RestMethod 'https://api.github.com/repos/HandBrake/HandBrake/releases/latest' -Headers @{ 'User-Agent' = 'Meduza-installer' }
  $asset = $rel.assets | Where-Object name -match '^HandBrakeCLI-.*-win-x86_64\.zip$' | Select-Object -First 1
  if (-not $asset) { throw 'Could not find the HandBrakeCLI Windows download in the latest HandBrake release.' }
  Say "Downloading $($asset.name) ($([math]::Round($asset.size / 1MB)) MB) from github.com/HandBrake..."
  $zip = Join-Path $env:TEMP $asset.name
  Invoke-WebRequest $asset.browser_download_url -OutFile $zip -UseBasicParsing
  Expand-Archive $zip "$Dir\HandBrakeCLI" -Force; Remove-Item $zip
  if (-not (Test-Path "$Dir\HandBrakeCLI\HandBrakeCLI.exe")) { throw 'HandBrakeCLI.exe not found after unzipping.' }
}

# 4. which folders to watch: where Outplayed's own library says the clips are
if (-not (Test-Path "$Dir\folders.txt")) {
  $roots = @()
  $db = Get-ChildItem "$env:APPDATA\Overwolf\cghphpbjeabdkomiphingnegihoigeggcfphdofo\media-db-backup" -Filter 'library-*.json' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
  if ($db) {
    $raw = [regex]::Replace((Get-Content -LiteralPath $db.FullName -Raw -Encoding UTF8), '\\+u([0-9a-fA-F]{4})', { param($m) [string][char][Convert]::ToInt32($m.Groups[1].Value, 16) })   # JSON escapes like & (&)
    $paths = [regex]::Matches($raw, '[A-Za-z]:\\\\[^"]*?\.mp4') | ForEach-Object { $_.Value -replace '\\+', '\' } | Select-Object -Unique
    $roots = foreach ($p in $paths) {
      if (-not (Test-Path -LiteralPath $p)) { continue }
      $up = Split-Path $p; $top = $null
      while ($up -and (Split-Path $up)) { if ((Split-Path $up -Leaf) -match 'Outplayed') { $top = $up }; $up = Split-Path $up }   # highest folder named *Outplayed*
      $top   # clips outside an *Outplayed* folder are left out: never guess a folder that may hold personal videos
    }
    $roots = @($roots | Where-Object { $_ } | Sort-Object -Unique)
    $roots = @($roots | Where-Object { $r = $_; -not ($roots | Where-Object { $r -ne $_ -and $r.StartsWith("$_\") }) })   # drop folders inside another
  }
  if (-not $roots) { $roots = @("$([Environment]::GetFolderPath('MyVideos'))\Overwolf\Outplayed") }   # follows a moved/OneDrive Videos folder
  @('# Folders Meduza compresses, one per line (subfolders included).') + $roots | Set-Content "$Dir\folders.txt" -Encoding utf8
  Say 'Watching:'; $roots | ForEach-Object { Say "  $_" }
  Say '  (edit folders.txt in the Meduza folder to change this)'
}

# 5. background task: starts hidden at every logon, no console window
Stop-Workers
$act = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\conhost.exe" -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$Dir\autocompress.ps1`"" -WorkingDirectory $Dir
$me = "$env:USERDOMAIN\$env:USERNAME"
$set = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 5) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $task -Description "Compresses Outplayed clips only while the PC is idle. Folder: $Dir" -Action $act `
  -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $me) -Settings $set -Principal (New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited) -Force | Out-Null

# 6. Meduza.exe (opens the window) built with the C# compiler that ships with Windows; shortcuts fall back to conhost if that fails
$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$exe = "$Dir\Meduza.exe"
if ((Test-Path $csc) -and -not (Get-Process -Name Meduza -ErrorAction SilentlyContinue | Where-Object Path -eq $exe)) {
  & $csc /nologo /target:winexe /optimize+ /reference:System.Windows.Forms.dll "/win32icon:$Dir\meduza.ico" "/out:$exe" "$Dir\Meduza.cs" | Out-Null
}

# 7. desktop + Start menu shortcuts to the control window
$ws = New-Object -ComObject WScript.Shell
foreach ($l in $links) {
  $s = $ws.CreateShortcut($l); $s.WorkingDirectory = $Dir
  if (Test-Path $exe) { $s.TargetPath = $exe; $s.Arguments = ''; $s.IconLocation = "$exe,0" }
  else { $s.TargetPath = "$env:WINDIR\System32\conhost.exe"; $s.IconLocation = "$Dir\meduza.ico,0"
         $s.Arguments = "--headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File `"$Dir\window.ps1`"" }
  $s.Description = 'Meduza - Outplayed clip compressor'; $s.Save()
}

Remove-Item "$Dir\STOP" -ErrorAction SilentlyContinue
Start-ScheduledTask -TaskName $task
Start-Process $links[0]
Say 'Meduza is installed and running. It compresses clips only after 10 minutes without mouse/keyboard.' Green
Say 'Open it any time from the "Meduza" shortcut on your desktop or in the Start menu.' Green
}
