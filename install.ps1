# Meduza installer: gets HandBrakeCLI (official release) if missing, sets up the background task and the shortcuts.
#   powershell -ExecutionPolicy Bypass -File install.ps1              install or update
#   powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall   remove the task and shortcuts (clips, log and settings stay)
param([switch]$Uninstall)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot; $task = 'Meduza'
$links = @([Environment]::GetFolderPath('Desktop'), "$env:APPDATA\Microsoft\Windows\Start Menu\Programs") | ForEach-Object { "$_\Meduza.lnk" }

function Get-Workers { Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object CommandLine -match 'autocompress\.ps1' }
function Stop-Workers {   # ask every running worker to quit via its STOP file, wait up to 30 s
  $dirs = Get-Workers | ForEach-Object { if ($_.CommandLine -match '-File "([^"]+)"') { Split-Path $Matches[1] } } | Select-Object -Unique
  foreach ($d in $dirs) { New-Item "$d\STOP" -ItemType File -Force | Out-Null }
  for ($i = 0; $i -lt 30 -and (Get-Workers); $i++) { Start-Sleep 1 }
  foreach ($d in $dirs) { Remove-Item "$d\STOP" -ErrorAction SilentlyContinue }
}

if ($Uninstall) {
  Stop-Workers
  Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
  $links | ForEach-Object { Remove-Item $_ -ErrorAction SilentlyContinue }
  Write-Host 'Meduza removed (task and shortcuts). Your clips, log.csv and settings were not touched.'
  return
}

# 1. ffprobe (part of ffmpeg) is used to check every clip before and after
$ffprobe = (Get-Command ffprobe -ErrorAction SilentlyContinue).Source
if (-not $ffprobe) { $ffprobe = (Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages\Gyan.FFmpeg*\*\bin\ffprobe.exe" -ErrorAction SilentlyContinue | Select-Object -First 1).FullName }
if (-not $ffprobe) { Write-Host 'ffmpeg is missing. Install it with:  winget install Gyan.FFmpeg   then run install.ps1 again.' -ForegroundColor Yellow; exit 1 }

# 2. HandBrakeCLI from HandBrake's official GitHub release
if (-not (Test-Path "$here\HandBrakeCLI\HandBrakeCLI.exe")) {
  $rel = Invoke-RestMethod 'https://api.github.com/repos/HandBrake/HandBrake/releases/latest' -Headers @{ 'User-Agent' = 'Meduza-installer' }
  $asset = $rel.assets | Where-Object name -match '^HandBrakeCLI-.*-win-x86_64\.zip$' | Select-Object -First 1
  if (-not $asset) { throw 'Could not find the HandBrakeCLI Windows download in the latest HandBrake release.' }
  Write-Host "Downloading $($asset.name) ($([math]::Round($asset.size / 1MB)) MB) from github.com/HandBrake ..."
  $zip = Join-Path $env:TEMP $asset.name
  Invoke-WebRequest $asset.browser_download_url -OutFile $zip -UseBasicParsing
  Expand-Archive $zip "$here\HandBrakeCLI" -Force; Remove-Item $zip
  if (-not (Test-Path "$here\HandBrakeCLI\HandBrakeCLI.exe")) { throw 'HandBrakeCLI.exe not found after unzipping.' }
}

# 3. which folders to watch
if (-not (Test-Path "$here\folders.txt")) {
  @('# Folders Meduza compresses, one per line (subfolders included).', "$env:USERPROFILE\Videos\Overwolf\Outplayed") | Set-Content "$here\folders.txt" -Encoding utf8
  Write-Host "Watching $env:USERPROFILE\Videos\Overwolf\Outplayed - edit folders.txt if your Outplayed clips are somewhere else."
}

# 4. background task: starts hidden at every logon, no console window
Stop-Workers
$act = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\conhost.exe" -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$here\autocompress.ps1`"" -WorkingDirectory $here
$me = "$env:USERDOMAIN\$env:USERNAME"
$set = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 5) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $task -Description "Compresses Outplayed clips only while the PC is idle. Folder: $here" -Action $act `
  -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $me) -Settings $set -Principal (New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited) -Force | Out-Null

# 5. desktop + Start menu shortcuts to the control window
$ws = New-Object -ComObject WScript.Shell
foreach ($l in $links) {
  $s = $ws.CreateShortcut($l); $s.TargetPath = "$env:WINDIR\System32\conhost.exe"; $s.WorkingDirectory = $here
  $s.Arguments = "--headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File `"$here\window.ps1`""
  $s.IconLocation = "$here\HandBrakeCLI\HandBrakeCLI.exe,0"; $s.Description = 'Meduza - Outplayed clip compressor'; $s.Save()
}

Remove-Item "$here\STOP" -ErrorAction SilentlyContinue
Start-ScheduledTask -TaskName $task
Write-Host 'Meduza is installed and running. Open it from the "Meduza" shortcut on your desktop or in the Start menu.' -ForegroundColor Green
