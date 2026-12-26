# Meduza worker: re-encodes finished Outplayed clips to H.264 (HandBrake x264) ONLY while the PC is idle.
# Same name, folder and dates are kept, so Outplayed keeps markers, favorites and thumbnails.
# Pauses the encode the moment you touch the mouse/keyboard or Outplayed starts recording.
# To quit: create an empty file named STOP in this folder. History: log.csv in this folder.
param([string]$File)   # -File <path>: convert just that clip now, ignoring idle (for testing)

$IdleMinutes   = 10    # how long the PC must be untouched before work starts
$Quality       = 23    # x264 RF default; lower = bigger/better. The window's Quality box overrides it via quality.txt
$MinAgeMinutes = 60    # never touch clips newer than this (Outplayed may still be writing them)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
# folders to watch: one per line in folders.txt (written by install.ps1), else Outplayed's default folder
# re-read every time, so folders changed in the window apply without a restart
function Roots {
  $r = @(if (Test-Path "$here\folders.txt") { Get-Content "$here\folders.txt" -Encoding UTF8 | ForEach-Object Trim | Where-Object { $_ -and -not $_.StartsWith('#') } })
  if ($r) { $r } else { "$([Environment]::GetFolderPath('MyVideos'))\Overwolf\Outplayed" }
}
$cli = "$here\HandBrakeCLI\HandBrakeCLI.exe"; $log = "$here\log.csv"; $stop = "$here\STOP"; $work = "$here\_work"
$now = "$here\NOW"   # "Compress now" in the window: work even while the PC is in use, until switched off or the next start
$ffprobe = (Get-Command ffprobe -ErrorAction SilentlyContinue).Source
if (-not $ffprobe) { $ffprobe = (Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages\Gyan.FFmpeg*\*\bin\ffprobe.exe" -ErrorAction SilentlyContinue | Select-Object -First 1).FullName }

$mutex = New-Object Threading.Mutex($false, 'Local\Meduza')
if (-not $mutex.WaitOne(0)) { exit }   # already running
[Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'BelowNormal'

Add-Type @'
using System; using System.Runtime.InteropServices;
public static class W {
  [StructLayout(LayoutKind.Sequential)] struct LII { public uint cbSize; public uint dwTime; }
  [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LII p);
  // mouse/keyboard via GetLastInputInfo; game controllers don't count there, so XInput packet numbers are watched too
  [StructLayout(LayoutKind.Sequential)] struct XS { public uint pkt; public ushort b; public byte lt, rt; public short lx, ly, rx, ry; }
  [DllImport("xinput1_4.dll")] static extern int XInputGetState(int i, out XS s);
  static uint[] pads = new uint[4]; static int padTick = Environment.TickCount;
  public static double IdleSeconds() {
    var l = new LII(); l.cbSize = (uint)Marshal.SizeOf(l); GetLastInputInfo(ref l);
    double kb = unchecked((uint)Environment.TickCount - l.dwTime) / 1000.0;
    for (int i = 0; i < 4; i++) { XS s; try { if (XInputGetState(i, out s) == 0 && s.pkt != pads[i]) { pads[i] = s.pkt; padTick = Environment.TickCount; } } catch { } }
    return Math.Min(kb, unchecked((uint)(Environment.TickCount - padTick)) / 1000.0);
  }
  // keep the PC from sleeping while a clip is being compressed (the screen may still turn off); never on battery
  [DllImport("kernel32.dll")] static extern uint SetThreadExecutionState(uint f);
  [StructLayout(LayoutKind.Sequential)] struct SPS { public byte ac, bat, pct, r; public int life, full; }
  [DllImport("kernel32.dll")] static extern bool GetSystemPowerStatus(out SPS s);
  public static void Awake(bool on) {
    SPS s; bool battery = GetSystemPowerStatus(out s) && s.ac == 0;
    SetThreadExecutionState(on && !battery ? 0x80000001u : 0x80000000u);   // ES_CONTINUOUS | ES_SYSTEM_REQUIRED, or clear
  }
  [DllImport("shell32.dll")] static extern int SHQueryUserNotificationState(out int s);
  public static bool FullScreen() { int s; return SHQueryUserNotificationState(out s) == 0 && (s == 2 || s == 3); }   // busy / D3D full screen
  [DllImport("ntdll.dll")] public static extern int NtSuspendProcess(IntPtr h);
  [DllImport("ntdll.dll")] public static extern int NtResumeProcess(IntPtr h);
  [DllImport("psapi.dll")] public static extern bool EmptyWorkingSet(IntPtr h);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern bool GetDiskFreeSpaceEx(string dir, out long free, IntPtr total, IntPtr totalFree);
}
'@

function Log($path, $status, $old, $new, $note = '') {   # never throws: log.csv may be open in Excel, which locks it
  $row = [pscustomobject]@{ Time = (Get-Date -Format s); Path = $path; Status = $status; OldBytes = $old; NewBytes = $new; Note = $note }
  for ($i = 0; $i -lt 30; $i++) {
    try { $row | Export-Csv $log -Append -NoTypeInformation -Encoding utf8; return } catch { Start-Sleep 2 }
  }
}
function Probe($f) { (& $ffprobe -v error -show_streams -show_format -of json $f 2>$null) -join '' | ConvertFrom-Json }
function Clips { foreach ($r in (Roots)) { Get-ChildItem -LiteralPath $r -Recurse -File -Filter *.mp4 -Force -ErrorAction SilentlyContinue } }
function Recording {   # Outplayed writes into these folders while a game is being recorded
  $cut = (Get-Date).AddMinutes(-3)
  [bool](Clips | Where-Object { $_.LastWriteTime -gt $cut } | Select-Object -First 1)
}
function Setting($name, $default) {   # the window may be rewriting the file right now (briefly empty)
  try { $v = "$(Get-Content "$here\$name" -Raw -ErrorAction Stop)".Trim(); if ($v) { return $v } } catch {}
  $default
}
function IdleNeed { $m = Setting 'idle.txt' $IdleMinutes; if ("$m" -notmatch '^\d+$') { $m = $IdleMinutes }; [int]$m * 60 }   # window: "Start after I've been away for"
function Stay-Awake { [W]::Awake((Setting 'awake.txt' 'on') -ne 'off') }   # window: "Keep PC awake while compressing"
function Busy { -not (Test-Path $now) -and (([W]::IdleSeconds() -lt (IdleNeed)) -or [W]::FullScreen() -or (Recording)) }
$script:later = @{}   # clips that were in use or changed: skipped until the next start
function Nap($sec, [switch]$WakeOnNow) {   # sleep, but wake on STOP (and on "Compress now" when waiting for idle)
  for ($i = 0; $i -lt $sec -and -not (Test-Path $stop) -and -not ($WakeOnNow -and (Test-Path $now)); $i += 2) { Start-Sleep 2 } }
function Cpu-Mask {   # cpu.txt (set by the window): full / half / light -> which cores HandBrake may use
  $n = [math]::Min([Environment]::ProcessorCount, 62)
  $mode = Setting 'cpu.txt' 'full'
  $use = switch ($mode) { 'half' { [math]::Max(1, [math]::Floor($n / 2)) } 'light' { [math]::Max(1, [math]::Floor($n / 4)) } default { $n } }
  [IntPtr](([long]1 -shl $use) - 1)
}
function Free-Space($path) { $b = [long]0; [void][W]::GetDiskFreeSpaceEx((Split-Path $path), [ref]$b, [IntPtr]::Zero, [IntPtr]::Zero); $b }   # follows junctions

function Next-Clip {
  # a clip is finished once it has a result; errors (often temporary) are retried up to 3 times
  $seen = @{}; $errs = @{}
  if (Test-Path $log) { Import-Csv $log | Where-Object Path | ForEach-Object { $k = $_.Path.ToLower()
    if ($_.Status -like 'error*') { $errs[$k] = 1 + $errs[$k]; if ($errs[$k] -ge 3) { $seen[$k] = 1 } } else { $seen[$k] = 1 } } }
  $cut = (Get-Date).AddMinutes(-$MinAgeMinutes)
  $cand = Clips | Where-Object { $_.FullName -notmatch '\\(Recently Deleted|temp-capture)\\' -and $_.Length -gt 0 -and
                                 $_.LastWriteTime -lt $cut -and -not $seen.ContainsKey($_.FullName.ToLower()) -and -not $script:later[$_.FullName] -and
                                 $_.Length + 1GB -lt (Free-Space $_.FullName) } |   # the new file is written next to the clip
          Sort-Object Length -Descending
  foreach ($c in $cand) {
    $enc = (Probe $c.FullName).format.tags.encoder
    if ($enc -match 'HandBrake') { Log $c.FullName 'skip-already-converted' $c.Length 0; continue }
    return $c
  }
}

function Convert-Clip($it, [bool]$ignoreIdle) {
  $f = $it.FullName; $old = $it.Length; $ct = $it.CreationTime; $mt = $it.LastWriteTime
  New-Item -ItemType Directory -Force $work | Out-Null
  Get-ChildItem -LiteralPath $work -Force | Remove-Item -Force -ErrorAction SilentlyContinue
  $out = "$f.meduza-tmp"   # next to the clip: the swap must stay on one drive, and Outplayed ignores non-.mp4 files
  $p = $null
  try {
    $pi = Probe $f; $v = $pi.streams | Where-Object codec_type -eq 'video' | Select-Object -First 1
    $aN = @($pi.streams | Where-Object codec_type -eq 'audio').Count
    if (-not $v) { Log $f 'skip-no-video' $old 0; return }
    $a, $b = $v.r_frame_rate -split '/'
    $fps = if ([double]$b -gt 0) { [math]::Round([double]$a / [double]$b, 3) } else { 0 }
    if ($fps -lt 5 -or $fps -gt 144) { Log $f 'skip-odd-fps' $old 0 $v.r_frame_rate; return }

    $q = $Quality   # read per clip, so a change in the window applies from the next clip
    $qv = Setting 'quality.txt' ''
    if ($qv -match '^\d+$' -and [int]$qv -ge 14 -and [int]$qv -le 30) { $q = [int]$qv }

    $hbArgs = "-i `"$f`" -o `"$out`" --all-audio --aencoder copy --audio-fallback av_aac --markers --format av_mp4 --optimize " +
              "--crop-mode none --non-anamorphic -e x264 -q $q --encoder-preset slow --encoder-profile high --rate $fps --cfr"
    $p = Start-Process -FilePath $cli -ArgumentList $hbArgs -WindowStyle Hidden -PassThru -RedirectStandardError "$work\hb.log" -RedirectStandardOutput "$work\hb.out"
    $null = $p.Handle   # keeps ExitCode readable after exit
    $p.PriorityClass = 'Idle'
    $mask = Cpu-Mask; try { $p.ProcessorAffinity = $mask } catch {}
    Stay-Awake
    $tick = 0
    while (-not $p.HasExited) {
      Start-Sleep 2; $tick++
      $m = Cpu-Mask; if ($m -ne $mask) { try { $p.ProcessorAffinity = $m; $mask = $m } catch {} }   # CPU setting changed mid-clip
      if ($tick % 30 -eq 0) { Stay-Awake }   # re-check about once a minute: a laptop may have been unplugged
      if (Test-Path $stop) { $p.Kill(); $p.WaitForExit(); throw 'STOP' }
      # mouse/keyboard checked every 2 s; the folder scan for an active recording every ~60 s
      $back = -not $ignoreIdle -and -not (Test-Path $now) -and (([W]::IdleSeconds() -lt (IdleNeed)) -or [W]::FullScreen() -or ($tick % 30 -eq 0 -and (Recording)))
      if ($back) {          # you came back: freeze the encode, keep its progress
        [void][W]::NtSuspendProcess($p.Handle); [W]::Awake($false)
        [void][W]::EmptyWorkingSet($p.Handle)   # hand its ~1 GB of RAM back while you play; Windows pages it back in on resume
        while (Busy) { if (Test-Path $stop) { [void][W]::NtResumeProcess($p.Handle); $p.Kill(); $p.WaitForExit(); throw 'STOP' }; Nap 30 -WakeOnNow }
        [void][W]::NtResumeProcess($p.Handle); Stay-Awake
      }
    }
    [W]::Awake($false)
    if (-not (Test-Path -LiteralPath $out) -or (Get-Item -LiteralPath $out).Length -lt 1000) { Log $f 'error-no-output' $old 0 "exit $($p.ExitCode)"; return }

    $po = Probe $out; $vo = $po.streams | Where-Object codec_type -eq 'video' | Select-Object -First 1
    $aO = @($po.streams | Where-Object codec_type -eq 'audio').Count
    $dI = [double]$pi.format.duration; $dO = [double]$po.format.duration; $new = (Get-Item -LiteralPath $out).Length
    if ($aO -ne $aN -or $vo.width -ne $v.width -or $vo.height -ne $v.height -or [math]::Abs($dI - $dO) -gt [math]::Max(0.25, 0.005 * $dI)) {
      Log $f 'reject-mismatch' $old $new "audio $aN/$aO dur $dI/$dO"; return }
    if ($new -gt 0.9 * $old) { Log $f 'skip-not-smaller' $old $new; return }

    # clip deleted, trimmed or re-saved while we worked? never overwrite that with the old version; retry later
    $now = Get-Item -LiteralPath $f -ErrorAction SilentlyContinue
    if (-not $now -or $now.Length -ne $old -or $now.LastWriteTime -ne $mt) { $script:later[$f] = 1; return }
    # open in Outplayed's player or another program? wait up to ~5 min for it to be closed, else try again next start
    for ($i = 0; ; $i++) {
      try { $h = [IO.File]::Open($f, 'Open', 'ReadWrite', 'None'); $h.Close(); break }
      catch { if ($i -ge 10 -or (Test-Path $stop)) { $script:later[$f] = 1; return }; Nap 30 }
    }
    [IO.File]::Replace($out, $f, [NullString]::Value)   # same path never disappears
    $n = Get-Item -LiteralPath $f; $n.CreationTime = $ct; $n.LastWriteTime = $mt
    Log $f 'done' $old $new "quality $q"
  } catch {
    if ($_.Exception.Message -eq 'STOP') { throw }
    Log $f 'error' $old 0 $_.Exception.Message
  } finally {
    [W]::Awake($false)
    if ($p -and -not $p.HasExited) { [void][W]::NtResumeProcess($p.Handle); $p.Kill(); $p.WaitForExit() }   # never leave HandBrake running
    Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue
  }
}

# leftovers from a run that was cut off (shutdown, crash): its HandBrake and half-written files
Get-Process HandBrakeCLI -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $cli } | Stop-Process -Force -ErrorAction SilentlyContinue
foreach ($r in (Roots)) { Get-ChildItem -LiteralPath $r -Recurse -File -Filter *.meduza-tmp -Force -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue }
try {
  if ($File) { Convert-Clip (Get-Item -LiteralPath $File) $true; return }
  Remove-Item $now -ErrorAction SilentlyContinue   # an override never carries over a restart: no surprise encodes mid-game after logon
  Remove-Item $stop -ErrorAction SilentlyContinue  # nor does Stop: it ends this run; staying off at logon is the "Start with Windows" setting
  while (-not (Test-Path $stop)) {
    if (Busy) { Nap 60 -WakeOnNow; continue }
    $c = Next-Clip
    if (-not $c) { Nap 900; continue }   # nothing left: check for new recordings every 15 min
    Convert-Clip $c $false
  }
} catch { if ($_.Exception.Message -ne 'STOP') { Log '' 'crash' 0 0 $_.Exception.Message } }
finally { $mutex.ReleaseMutex() }
