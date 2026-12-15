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
$Roots = @(if (Test-Path "$here\folders.txt") { Get-Content "$here\folders.txt" | ForEach-Object Trim | Where-Object { $_ -and -not $_.StartsWith('#') } })
if (-not $Roots) { $Roots = @("$env:USERPROFILE\Videos\Overwolf\Outplayed") }
$cli = "$here\HandBrakeCLI\HandBrakeCLI.exe"; $log = "$here\log.csv"; $stop = "$here\STOP"; $work = "$here\_work"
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
  public static double IdleSeconds() { var l = new LII(); l.cbSize = (uint)Marshal.SizeOf(l); GetLastInputInfo(ref l); return unchecked((uint)Environment.TickCount - l.dwTime) / 1000.0; }
  [DllImport("ntdll.dll")] public static extern int NtSuspendProcess(IntPtr h);
  [DllImport("ntdll.dll")] public static extern int NtResumeProcess(IntPtr h);
}
'@

function Log($path, $status, $old, $new, $note = '') {
  [pscustomobject]@{ Time = (Get-Date -Format s); Path = $path; Status = $status; OldBytes = $old; NewBytes = $new; Note = $note } |
    Export-Csv $log -Append -NoTypeInformation -Encoding utf8
}
function Probe($f) { (& $ffprobe -v error -show_streams -show_format -of json $f 2>$null) -join '' | ConvertFrom-Json }
function Clips { foreach ($r in $Roots) { Get-ChildItem -LiteralPath $r -Recurse -File -Filter *.mp4 -Force -ErrorAction SilentlyContinue } }
function Recording {   # Outplayed writes into these folders while a game is being recorded
  $cut = (Get-Date).AddMinutes(-3)
  [bool](Clips | Where-Object { $_.LastWriteTime -gt $cut } | Select-Object -First 1)
}
function Busy { ([W]::IdleSeconds() -lt $IdleMinutes * 60) -or (Recording) }
function Nap($sec) { for ($i = 0; $i -lt $sec -and -not (Test-Path $stop); $i += 2) { Start-Sleep 2 } }   # sleep, but wake on STOP
function Cpu-Mask {   # cpu.txt (set by the window): full / half / light -> which cores HandBrake may use
  $n = [math]::Min([Environment]::ProcessorCount, 62)
  $mode = if (Test-Path "$here\cpu.txt") { (Get-Content "$here\cpu.txt" -Raw).Trim() } else { 'full' }
  $use = switch ($mode) { 'half' { [math]::Max(1, [math]::Floor($n / 2)) } 'light' { [math]::Max(1, [math]::Floor($n / 4)) } default { $n } }
  [IntPtr](([long]1 -shl $use) - 1)
}

function Next-Clip {
  $seen = @{}; if (Test-Path $log) { Import-Csv $log | ForEach-Object { $seen[$_.Path.ToLower()] = 1 } }
  $cut = (Get-Date).AddMinutes(-$MinAgeMinutes)
  $cand = Clips | Where-Object { $_.FullName -notmatch '\\(Recently Deleted|temp-capture)\\' -and $_.Length -gt 0 -and
                                 $_.LastWriteTime -lt $cut -and -not $seen.ContainsKey($_.FullName.ToLower()) } |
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
  $out = "$work\out.mp4"
  try {
    $pi = Probe $f; $v = $pi.streams | Where-Object codec_type -eq 'video' | Select-Object -First 1
    $aN = @($pi.streams | Where-Object codec_type -eq 'audio').Count
    if (-not $v) { Log $f 'skip-no-video' $old 0; return }
    $a, $b = $v.r_frame_rate -split '/'
    $fps = if ([double]$b -gt 0) { [math]::Round([double]$a / [double]$b, 3) } else { 0 }
    if ($fps -lt 5 -or $fps -gt 144) { Log $f 'skip-odd-fps' $old 0 $v.r_frame_rate; return }

    $q = $Quality   # read per clip, so a change in the window applies from the next clip
    $qv = if (Test-Path "$here\quality.txt") { (Get-Content "$here\quality.txt" -Raw).Trim() } else { '' }
    if ($qv -match '^\d+$' -and [int]$qv -ge 14 -and [int]$qv -le 30) { $q = [int]$qv }

    $hbArgs = "-i `"$f`" -o `"$out`" --all-audio --aencoder copy --audio-fallback av_aac --markers --format av_mp4 --optimize " +
              "--crop-mode none --non-anamorphic -e x264 -q $q --encoder-preset slow --encoder-profile high --rate $fps --cfr"
    $p = Start-Process -FilePath $cli -ArgumentList $hbArgs -WindowStyle Hidden -PassThru -RedirectStandardError "$work\hb.log" -RedirectStandardOutput "$work\hb.out"
    $null = $p.Handle   # keeps ExitCode readable after exit
    $p.PriorityClass = 'Idle'
    $mask = Cpu-Mask; try { $p.ProcessorAffinity = $mask } catch {}
    $tick = 0
    while (-not $p.HasExited) {
      Start-Sleep 2; $tick++
      $m = Cpu-Mask; if ($m -ne $mask) { try { $p.ProcessorAffinity = $m; $mask = $m } catch {} }   # CPU setting changed mid-clip
      if (Test-Path $stop) { $p.Kill(); $p.WaitForExit(); throw 'STOP' }
      # mouse/keyboard checked every 2 s; the folder scan for an active recording every ~60 s
      $back = -not $ignoreIdle -and (([W]::IdleSeconds() -lt $IdleMinutes * 60) -or ($tick % 30 -eq 0 -and (Recording)))
      if ($back) {          # you came back: freeze the encode, keep its progress
        [void][W]::NtSuspendProcess($p.Handle)
        while (Busy) { if (Test-Path $stop) { [void][W]::NtResumeProcess($p.Handle); $p.Kill(); $p.WaitForExit(); throw 'STOP' }; Nap 30 }
        [void][W]::NtResumeProcess($p.Handle)
      }
    }
    if (-not (Test-Path $out) -or (Get-Item $out).Length -lt 1000) { Log $f 'error-no-output' $old 0 "exit $($p.ExitCode)"; return }

    $po = Probe $out; $vo = $po.streams | Where-Object codec_type -eq 'video' | Select-Object -First 1
    $aO = @($po.streams | Where-Object codec_type -eq 'audio').Count
    $dI = [double]$pi.format.duration; $dO = [double]$po.format.duration; $new = (Get-Item $out).Length
    if ($aO -ne $aN -or $vo.width -ne $v.width -or $vo.height -ne $v.height -or [math]::Abs($dI - $dO) -gt [math]::Max(0.25, 0.005 * $dI)) {
      Log $f 'reject-mismatch' $old $new "audio $aN/$aO dur $dI/$dO"; return }
    if ($new -gt 0.9 * $old) { Log $f 'skip-not-smaller' $old $new; return }

    # Outplayed playing this clip right now? leave it for a later pass
    try { $h = [IO.File]::Open($f, 'Open', 'ReadWrite', 'None'); $h.Close() } catch { return }
    [IO.File]::Replace($out, $f, [NullString]::Value)   # same path never disappears
    $n = Get-Item -LiteralPath $f; $n.CreationTime = $ct; $n.LastWriteTime = $mt
    Log $f 'done' $old $new "quality $q"
  } catch {
    if ($_.Exception.Message -eq 'STOP') { throw }
    Log $f 'error' $old 0 $_.Exception.Message
  } finally { Remove-Item $out -Force -ErrorAction SilentlyContinue }
}

try {
  if ($File) { Convert-Clip (Get-Item -LiteralPath $File) $true; return }
  while (-not (Test-Path $stop)) {
    if (Busy) { Nap 60; continue }
    $c = Next-Clip
    if (-not $c) { Nap 900; continue }   # nothing left: check for new recordings every 15 min
    Convert-Clip $c $false
  }
} catch { if ($_.Exception.Message -ne 'STOP') { Log '' 'crash' 0 0 $_.Exception.Message } }
finally { $mutex.ReleaseMutex() }
