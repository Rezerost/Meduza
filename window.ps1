# Meduza control window (autocompress.ps1 does the work in the background).
$one = New-Object Threading.Mutex($false, 'Local\MeduzaWindow')
if (-not $one.WaitOne(0)) { [void](New-Object -ComObject WScript.Shell).AppActivate('Meduza - Outplayed clip compressor'); exit }   # already open: bring it forward
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Idle {
  [StructLayout(LayoutKind.Sequential)] struct LII { public uint cbSize; public uint dwTime; }
  [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LII p);
  public static double Seconds() { var l = new LII(); l.cbSize = (uint)Marshal.SizeOf(l); GetLastInputInfo(ref l); return unchecked((uint)Environment.TickCount - l.dwTime) / 1000.0; }
}
'@

$dir   = $PSScriptRoot
$log   = "$dir\log.csv"; $stop = "$dir\STOP"; $now = "$dir\NOW"; $task = 'Meduza'; $qFile = "$dir\quality.txt"
function Roots {
  $r = @(if (Test-Path "$dir\folders.txt") { Get-Content "$dir\folders.txt" -Encoding UTF8 | ForEach-Object Trim | Where-Object { $_ -and -not $_.StartsWith('#') } })
  if ($r) { $r } else { "$([Environment]::GetFolderPath('MyVideos'))\Overwolf\Outplayed" }
}
$idleMin = 10; if ((Get-Content "$dir\autocompress.ps1" -Raw) -match '\$IdleMinutes\s*=\s*(\d+)') { $idleMin = [int]$Matches[1] }
$names = @{ 'done' = 'Compressed'; 'skip-not-smaller' = "Skipped - wouldn't shrink"; 'skip-already-converted' = 'Already compressed'
            'reject-mismatch' = 'Skipped - check failed'; 'skip-no-video' = 'Skipped - no video'; 'skip-odd-fps' = 'Skipped - odd frame rate'
            'error' = 'Error'; 'error-no-output' = 'Error'; 'crash' = 'Program error' }
$font = 'Segoe UI'; $gray = [Drawing.Color]::FromArgb(110, 110, 110)

function Show-InFolder($p) { if ($p -and (Test-Path -LiteralPath $p)) { Start-Process explorer.exe "/select,`"$p`"" } }
function MB($b) { if ([double]$b -gt 0) { '{0:N1}' -f ([double]$b / 1MB) } else { '' } }
function Frozen($id) {   # the worker freezes HandBrake while you use the PC (keyboard, mouse, controller, full-screen game)
  try { $th = (Get-Process -Id $id -ErrorAction Stop).Threads; @($th | Where-Object WaitReason -eq 'Suspended').Count -eq $th.Count } catch { $false } }
function Mmss($s) { '{0}:{1:00}' -f [math]::Floor($s / 60), [math]::Floor($s % 60) }

# --- window -------------------------------------------------------------------------------
$form = New-Object Windows.Forms.Form -Property @{ Text = 'Meduza - Outplayed clip compressor'; Size = '920,600'; MinimumSize = '760,440'
          StartPosition = 'CenterScreen'; Font = New-Object Drawing.Font($font, 9.5); BackColor = [Drawing.Color]::FromArgb(245, 246, 248) }
try { $form.Icon = New-Object Drawing.Icon "$dir\meduza.ico" } catch { try { $form.Icon = [Drawing.Icon]::ExtractAssociatedIcon("$dir\HandBrakeCLI\HandBrakeCLI.exe") } catch {} }

# clip list (fills the rest of the window)
$list = New-Object Windows.Forms.ListView -Property @{ View = 'Details'; FullRowSelect = $true; Dock = 'Fill'; HideSelection = $false
          ShowItemToolTips = $true; BorderStyle = 'None' }
foreach ($c in @(('Time', 125, 'Left'), ('Result', 175, 'Left'), ('Clip', 340, 'Left'), ('Before (MB)', 85, 'Right'), ('After (MB)', 85, 'Right'), ('Saved', 65, 'Right'))) {
  $h = $list.Columns.Add($c[0], $c[1]); $h.TextAlign = $c[2] }
function Selected { if ($list.SelectedItems.Count) { $list.SelectedItems[0].Tag } }
$list.Add_DoubleClick({ Show-InFolder (Selected) })
$menu = New-Object Windows.Forms.ContextMenuStrip
[void]$menu.Items.Add('Show in folder', $null, { Show-InFolder (Selected) })
[void]$menu.Items.Add('Play clip', $null, { $p = Selected; if ($p -and (Test-Path -LiteralPath $p)) { Invoke-Item -LiteralPath $p } })
[void]$menu.Items.Add('Copy path', $null, { $p = Selected; if ($p) { Set-Clipboard -Value $p } })
$list.ContextMenuStrip = $menu
$form.Controls.Add($list)

# tip line at the bottom
$tip = New-Object Windows.Forms.Label -Property @{ Dock = 'Bottom'; Height = 26; Padding = '12,5,0,0'; ForeColor = $gray
         Text = 'Double-click a clip to show it in its folder. Right-click for Play / Copy path.' }
$form.Controls.Add($tip)

# toolbar: folders, log, quality
$bar = New-Object Windows.Forms.FlowLayoutPanel -Property @{ Dock = 'Top'; AutoSize = $true; AutoSizeMode = 'GrowAndShrink'; Padding = '10,8,10,8' }
function Btn($text, $action) { $b = New-Object Windows.Forms.Button -Property @{ Text = $text; AutoSize = $true; Height = 30; FlatStyle = 'System' }
  $b.Add_Click($action); [void]$bar.Controls.Add($b); $b }
Btn 'Open clips folder' { Start-Process explorer.exe "`"$(@(Roots)[0])`"" } | Out-Null

function Edit-Folders {   # choose which folders get compressed; written to folders.txt, the worker picks it up within a minute
  $dlg = New-Object Windows.Forms.Form -Property @{ Text = 'Folders Meduza compresses'; ClientSize = '640,330'; StartPosition = 'CenterParent'
           FormBorderStyle = 'FixedDialog'; MaximizeBox = $false; MinimizeBox = $false; ShowInTaskbar = $false; Font = $form.Font }
  $info = New-Object Windows.Forms.Label -Property @{ Location = '12,10'; Size = '616,40'
           Text = "Every .mp4 in these folders (and their subfolders) gets compressed. Only add folders with game clips, not personal videos." }
  $lb = New-Object Windows.Forms.ListBox -Property @{ Location = '12,54'; Size = '616,210'; HorizontalScrollbar = $true; IntegralHeight = $false }
  foreach ($r in (Roots)) { [void]$lb.Items.Add($r) }
  function DBtn($text, $x, $w, $action) { $b = New-Object Windows.Forms.Button -Property @{ Text = $text; Location = "$x,280"; Size = "$w,34"; FlatStyle = 'System' }
    $b.Add_Click($action); $dlg.Controls.Add($b); $b }
  DBtn 'Add folder...' 12 120 {
    $fb = New-Object Windows.Forms.FolderBrowserDialog -Property @{ Description = 'Pick a folder with Outplayed clips'; ShowNewFolderButton = $false }
    if ($fb.ShowDialog($dlg) -eq 'OK') {
      $p = $fb.SelectedPath.TrimEnd('\')
      if ($p.Length -le 3) { [void][Windows.Forms.MessageBox]::Show($dlg, 'Pick a folder, not a whole drive.', 'Meduza') }
      elseif (-not ($lb.Items | Where-Object { $_ -eq $p })) { [void]$lb.Items.Add($p) } } } | Out-Null
  $rm = DBtn 'Remove' 140 90 { if ($lb.SelectedIndex -ge 0) { $lb.Items.RemoveAt($lb.SelectedIndex) } }
  DBtn 'Cancel' 528 100 { $dlg.Close() } | Out-Null
  DBtn 'Save' 420 100 {
    if (-not $lb.Items.Count) { [void][Windows.Forms.MessageBox]::Show($dlg, 'Add at least one folder.', 'Meduza'); return }
    @('# Folders Meduza compresses, one per line (subfolders included).') + @($lb.Items) | Set-Content "$dir\folders.txt" -Encoding UTF8
    $script:tick = 0   # recount "still to check" right away
    $dlg.Close() } | Out-Null
  $dlg.Controls.AddRange(@($info, $lb))
  [void]$dlg.ShowDialog($form)
}
Btn 'Folders...' { Edit-Folders } | Out-Null
Btn 'Open log' { if (Test-Path $log) {   # open a copy: Excel locks the file it opens, and Meduza must keep writing the real one
  $copy = "$env:TEMP\Meduza log.csv"; Copy-Item $log $copy -Force
  try { Invoke-Item -LiteralPath $copy -ErrorAction Stop } catch { Start-Process notepad.exe "`"$copy`"" } } } | Out-Null
$qChoices = [ordered]@{ '18' = '18 - best'; '20' = '20 - very high'; '21' = '21 - high'; '23' = '23 - balanced'; '25' = '25 - smaller files' }
$lblQ = New-Object Windows.Forms.Label -Property @{ Text = 'Quality:'; AutoSize = $true; Margin = '18,8,0,0' }
$cboQ = New-Object Windows.Forms.ComboBox -Property @{ DropDownStyle = 'DropDownList'; Width = 150; Margin = '4,4,0,0' }
foreach ($v in $qChoices.Values) { [void]$cboQ.Items.Add($v) }
$cur = '23'; if (Test-Path $qFile) { $t = (Get-Content $qFile -Raw).Trim(); if ($t -match '^\d+$') { $cur = $t } }
if (-not $qChoices.Contains($cur)) { [void]$cboQ.Items.Add("$cur - custom") }
$cboQ.SelectedItem = $(if ($qChoices.Contains($cur)) { $qChoices[$cur] } else { "$cur - custom" })
$cboQ.Add_SelectedIndexChanged({ Set-Content -Path $qFile -Value ([int](($cboQ.SelectedItem -split ' ')[0])) })
$tt = New-Object Windows.Forms.ToolTip
$tt.SetToolTip($cboQ, 'Lower number = better quality, bigger files. Applies from the next clip; clips already compressed stay as they are.')
$bar.Controls.AddRange(@($lblQ, $cboQ))

# CPU use: written to cpu.txt, the worker applies it to HandBrake within ~2 s (even mid-clip)
$cpuFile = "$dir\cpu.txt"; $cores = [Environment]::ProcessorCount
$cpuChoices = [ordered]@{ 'full' = "Full ($cores threads)"; 'half' = "Half ($([math]::Max(1,[math]::Floor($cores/2))) threads)"; 'light' = "Light ($([math]::Max(1,[math]::Floor($cores/4))) threads)" }
$lblC = New-Object Windows.Forms.Label -Property @{ Text = 'CPU use:'; AutoSize = $true; Margin = '14,8,0,0' }
$cboC = New-Object Windows.Forms.ComboBox -Property @{ DropDownStyle = 'DropDownList'; Width = 145; Margin = '4,4,0,0' }
foreach ($v in $cpuChoices.Values) { [void]$cboC.Items.Add($v) }
$curC = 'full'; if (Test-Path $cpuFile) { $t = (Get-Content $cpuFile -Raw).Trim(); if ($cpuChoices.Contains($t)) { $curC = $t } }
$cboC.SelectedItem = $cpuChoices[$curC]
$cboC.Add_SelectedIndexChanged({ Set-Content -Path $cpuFile -Value (@($cpuChoices.Keys)[$cboC.SelectedIndex]) })
$tt.SetToolTip($cboC, 'How much of the processor compression may use. Lower = quieter and cooler, but slower. Applies within seconds, even mid-clip.')
$bar.Controls.AddRange(@($lblC, $cboC))
Btn 'Advanced settings' { Start-Process notepad.exe "`"$dir\autocompress.ps1`"" } | Out-Null
$form.Controls.Add($bar)

# progress: numbers + bar
$prog = New-Object Windows.Forms.Panel -Property @{ Dock = 'Top'; Height = 62; BackColor = 'White'; Padding = '16,0,16,0' }
$lblStats = New-Object Windows.Forms.Label -Property @{ AutoSize = $true; Location = '16,8'; Font = New-Object Drawing.Font($font, 10.5) }
$pbar = New-Object Windows.Forms.ProgressBar -Property @{ Location = '18,36'; Height = 12; Width = 860; Anchor = 'Left,Top,Right'; Maximum = 1000 }
$prog.Controls.AddRange(@($lblStats, $pbar)); $form.Controls.Add($prog)

# status header: dot + state + detail, big Start/Stop button on the right
$head = New-Object Windows.Forms.Panel -Property @{ Dock = 'Top'; Height = 76; BackColor = 'White' }
$dot = New-Object Windows.Forms.Label -Property @{ Text = [char]0x25CF; AutoSize = $true; Location = '14,10'; Font = New-Object Drawing.Font($font, 18) }
$lblState = New-Object Windows.Forms.Label -Property @{ AutoSize = $true; Location = '44,14'; Font = New-Object Drawing.Font($font, 13, [Drawing.FontStyle]::Bold) }
$lblDetail = New-Object Windows.Forms.LinkLabel -Property @{ AutoSize = $false; AutoEllipsis = $true; Location = '46,46'; Size = '400,20'; ForeColor = $gray; LinkBehavior = 'HoverUnderline' }
$lblDetail.Add_LinkClicked({ Show-InFolder $lblDetail.Tag })
$toggle = New-Object Windows.Forms.Button -Property @{ Size = '120,40'; Anchor = 'Top,Right'; FlatStyle = 'Flat'; ForeColor = 'White'
            Font = New-Object Drawing.Font($font, 10.5, [Drawing.FontStyle]::Bold) }
$toggle.FlatAppearance.BorderSize = 0
$toggle.Location = New-Object Drawing.Point(($head.ClientSize.Width - 136), 18)
$toggle.Add_Click({
  if ($toggle.Text -eq 'Stop') { New-Item $stop -ItemType File -Force | Out-Null; Remove-Item $now -ErrorAction SilentlyContinue }
  else { Remove-Item $stop -ErrorAction SilentlyContinue; Enable-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue | Out-Null
         Start-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue }
  Update-View })
# manual override: compress even while the PC is in use (NOW file, read by the worker every 2 s)
$nowBtn = New-Object Windows.Forms.Button -Property @{ Size = '130,40'; Anchor = 'Top,Right'; FlatStyle = 'Flat'; Top = 18; Visible = $false
            Font = New-Object Drawing.Font($font, 9.5, [Drawing.FontStyle]::Bold) }
$nowBtn.FlatAppearance.BorderColor = [Drawing.Color]::FromArgb(46, 160, 67)
$nowBtn.Add_Click({
  if (Test-Path $now) { Remove-Item $now -ErrorAction SilentlyContinue } else { New-Item $now -ItemType File -Force | Out-Null }
  Update-View })
# space saved: big number left of the Start/Stop button
$savedBig = New-Object Windows.Forms.Label -Property @{ AutoSize = $true; Top = 8; ForeColor = [Drawing.Color]::FromArgb(46, 160, 67)
              Font = New-Object Drawing.Font($font, 18, [Drawing.FontStyle]::Bold) }
$savedSub = New-Object Windows.Forms.Label -Property @{ AutoSize = $true; Top = 46; ForeColor = $gray }
function Place-Saved { $nowBtn.Left = $toggle.Left - $nowBtn.Width - 10
  $x = $(if ($nowBtn.Visible) { $nowBtn.Left } else { $toggle.Left }) - 28; $savedBig.Left = $x - $savedBig.Width; $savedSub.Left = $x - $savedSub.Width
  $lblDetail.Width = [math]::Max(150, $savedSub.Left - 24 - $lblDetail.Left) }   # long status text gets "..." instead of running under the numbers
$head.Controls.AddRange(@($dot, $lblState, $lblDetail, $toggle, $nowBtn, $savedBig, $savedSub)); $form.Controls.Add($head)
$form.Add_Shown({ $toggle.Left = $head.ClientSize.Width - $toggle.Width - 16; $pbar.Width = $prog.ClientSize.Width - 36; Place-Saved })
$head.Add_Resize({ Place-Saved })
function Size($bytes) { if ($bytes -ge 1TB) { '{0:N2} TB' -f ($bytes / 1TB) } elseif ($bytes -ge 1GB) { '{0:N1} GB' -f ($bytes / 1GB) } else { '{0:N0} MB' -f ($bytes / 1MB) } }

function Set-State($color, $state, $detail, $file) {
  $dot.ForeColor = $color; $lblState.Text = $state; $lblDetail.Text = $detail; $lblDetail.Tag = $file
  if ($file) { $name = Split-Path $file -Leaf; $i = $detail.IndexOf($name)
               $lblDetail.LinkArea = New-Object Windows.Forms.LinkArea($i, $name.Length) }
  else { $lblDetail.LinkArea = New-Object Windows.Forms.LinkArea(0, 0) }
}

# --- refresh every 2 s --------------------------------------------------------------------
$script:logStamp = 'none'; $script:left = 0; $script:tick = 0
function Update-View {
  $t = Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
  $worker = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object CommandLine -match 'autocompress\.ps1'
  $hb = Get-CimInstance Win32_Process -Filter "Name='HandBrakeCLI.exe'" | Select-Object -First 1
  $file = if ($hb -and $hb.CommandLine -match '-i "([^"]+)"') { $Matches[1] }
  $stopping = Test-Path $stop; $forced = Test-Path $now; $idle = [Idle]::Seconds(); $need = $idleMin * 60
  $green = [Drawing.Color]::FromArgb(46, 160, 67); $amber = [Drawing.Color]::FromArgb(219, 150, 0)
  $blue = [Drawing.Color]::FromArgb(45, 120, 210); $red = [Drawing.Color]::FromArgb(200, 55, 55)

  $logRows = @(); if (Test-Path $log) { try { $logRows = @(Import-Csv $log) } catch {} }
  $rows = @($logRows | Where-Object Path); $last = $logRows | Select-Object -Last 1

  if (-not $t)          { Set-State $red 'Not installed' 'The scheduled task "Meduza" is missing. Run install.ps1.' }
  elseif (-not $worker -and -not $stopping -and $last.Status -eq 'crash') { Set-State $red 'Stopped by an error' ($last.Note + '  -  press Start to try again') }
  elseif ($stopping)    { if ($worker) { Set-State $amber 'Stopping...' 'Finishing up, the current clip is left untouched.' }
                          else { Set-State $gray 'Stopped' 'Press Start to compress clips again while the PC is idle.' } }
  elseif ($file -and -not (Frozen $hb.ProcessId)) { Set-State $green $(if ($forced) { 'Compressing (manual)' } else { 'Compressing' }) ("Now: " + (Split-Path $file -Leaf)) $file }
  elseif ($forced -and $worker) { Set-State $green 'Compressing (manual)' 'Picking the next clip...' }
  elseif ($file)        { Set-State $amber "Paused - you're using the PC" ("Continues " + (Split-Path $file -Leaf) + " after $idleMin min without mouse/keyboard") $file }
  elseif ($worker)      { Set-State $blue 'Waiting for idle' ("Starts after $idleMin min without mouse/keyboard  -  idle now " + (Mmss $idle)) }
  else                  { Set-State $gray 'Off' 'Press Start to turn it on.' }

  $running = $worker -and -not $stopping
  $toggle.Text = if ($running) { 'Stop' } else { 'Start' }
  $toggle.BackColor = if ($running) { $red } else { $green }
  $toggle.Enabled = [bool]$t -and -not ($stopping -and $worker)
  $nowBtn.Text = if ($forced) { 'Back to idle only' } else { 'Compress now' }
  $nowBtn.BackColor = if ($forced) { [Drawing.Color]::FromArgb(46, 160, 67) } else { 'White' }
  $nowBtn.ForeColor = if ($forced) { 'White' } else { [Drawing.Color]::FromArgb(46, 160, 67) }
  if ($nowBtn.Visible -ne [bool]$running) { $nowBtn.Visible = [bool]$running; Place-Saved }

  if ($script:tick++ % 30 -eq 0) {   # recount clips still to check about once a minute
    $seen = @{}; $rows | ForEach-Object { $seen[$_.Path.ToLower()] = 1 }
    $all = foreach ($r in (Roots)) { Get-ChildItem -LiteralPath $r -Recurse -File -Filter *.mp4 -Force -ErrorAction SilentlyContinue }
    $script:left = @($all | Where-Object { $_.FullName -notmatch '\\(Recently Deleted|temp-capture)\\' -and -not $seen.ContainsKey($_.FullName.ToLower()) }).Count }
  $done = @($rows | Where-Object Status -eq 'done')
  $before = [double](($done | ForEach-Object { [double]$_.OldBytes } | Measure-Object -Sum).Sum)
  $after = [double](($done | ForEach-Object { [double]$_.NewBytes } | Measure-Object -Sum).Sum)
  $saved = $before - $after
  $savedBig.Text = (Size $saved) + ' saved'
  $savedSub.Text = if ($before) { '{0} -> {1}  ({2:N0}% smaller)' -f (Size $before), (Size $after), (100 * $saved / $before) } else { 'nothing compressed yet' }
  Place-Saved
  $checked = @($rows | ForEach-Object { $_.Path.ToLower() } | Select-Object -Unique).Count
  $total = $checked + $script:left
  $lblStats.Text = '{0} compressed   |   {1} skipped   |   {2} still to check' -f $done.Count, ($checked - $done.Count), $script:left
  $pbar.Value = if ($total) { [math]::Min(1000, [int](1000 * $checked / $total)) } else { 0 }
  $tt.SetToolTip($pbar, ('{0:N1}% of your clips checked' -f $(if ($total) { 100 * $checked / $total } else { 0 })))

  $stamp = if (Test-Path $log) { (Get-Item $log).LastWriteTime.Ticks } else { 0 }
  if ($stamp -ne $script:logStamp) {
    $script:logStamp = $stamp; $list.BeginUpdate(); $list.Items.Clear()
    foreach ($r in ($logRows | Select-Object -Last 300 | Sort-Object Time -Descending)) {
      $st = if ($names[$r.Status]) { $names[$r.Status] } else { $r.Status }
      $pct = if ($r.Status -eq 'done' -and [double]$r.OldBytes -gt 0) { '{0:N0}%' -f (100 - 100 * [double]$r.NewBytes / [double]$r.OldBytes) } else { '' }
      $it = New-Object Windows.Forms.ListViewItem(([datetime]$r.Time).ToString('MMM d, HH:mm'))
      [void]$it.SubItems.AddRange([string[]]@($st, $(if ($r.Path) { Split-Path $r.Path -Leaf } else { '(Meduza itself)' }), (MB $r.OldBytes), (MB $r.NewBytes), $pct))
      $it.Tag = $r.Path; $it.ToolTipText = $r.Path + $(if ($r.Note) { "`n" + $r.Note } else { '' })
      if ($r.Status -like 'error*' -or $r.Status -eq 'crash') { $it.ForeColor = $red } elseif ($r.Status -ne 'done') { $it.ForeColor = $gray }
      [void]$list.Items.Add($it) }
    $list.EndUpdate()
    if (-not $rows.Count) { $tip.Text = "Nothing compressed yet - it starts once the PC has been idle for $idleMin minutes." }
    else { $tip.Text = 'Double-click a clip to show it in its folder. Right-click for Play / Copy path.' } }
}

$timer = New-Object Windows.Forms.Timer -Property @{ Interval = 2000 }; $timer.Add_Tick({ Update-View }); $timer.Start()
$form.Add_Shown({ Update-View })
[void]$form.ShowDialog()
