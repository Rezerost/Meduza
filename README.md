# Meduza

Shrinks your [Outplayed](https://outplayed.tv/) game clips in the background, **only while you're away from the PC**, without breaking Outplayed.

Outplayed records with a hardware encoder at a high bitrate, so clips are big. Meduza re-encodes each finished clip with HandBrake's x264 encoder and puts it back **under the same name, in the same folder, with the same dates**. Outplayed finds clips by their path, so kill/death markers, favorites and thumbnails keep working.

In tests on 1080p and 936p clips, files came out **35-80% smaller** at VMAF 95-98 (100 = identical to the original).

## What it does

- Waits until the mouse and keyboard have been untouched for 10 minutes, and Outplayed isn't recording.
- Compresses the biggest clips first; new recordings are picked up automatically.
- The moment you touch the PC (mouse, keyboard, controller, or a full-screen game), the encode is **frozen** (not restarted) and continues when you leave again.
- While a clip is being compressed, the PC is kept from going to sleep (the screen still turns off). Never on laptop battery, never while paused.
- Audio tracks (game, mic, ...) are copied untouched, never mixed together.
- A clip is only replaced when the new file has the same length, resolution and audio tracks **and** is at least 10% smaller. Anything else is skipped and logged.
- Never touches clips newer than 1 hour, clips Outplayed has open, or clips it already compressed (HandBrake tags them).

## The window

Open **Meduza** from the desktop or Start menu. It has a dark sidebar with four pages:

- **Overview**: what Meduza is doing right now (compressing, paused because you're using the PC, waiting for you to step away, stopped), with **Start / Stop** and **Compress now** (keep compressing even while you use the PC, games included; press it again to go back to idle-only; it turns itself off when Meduza restarts). Below: space saved, clips compressed, clips still to check, and the latest clips.
- **History**: every clip Meduza has looked at. Double-click to show it in its folder; right-click to play it or copy its path. **Open log** opens the full CSV.
- **Folders**: which folders get compressed. Add or remove them; changes apply within a minute.
- **Settings**: quality (Smallest / Balanced / High / Best), CPU use (Full / Half / Light, applies within seconds even mid-clip), how long you must be away before it starts (5 to 30 min), keep the PC awake while compressing, and start with Windows.

## Install

Needs Windows 10/11 and Outplayed. Takes about a minute.

**Option A: one line.** Press Start, type `PowerShell`, open it, paste this and press Enter:

```powershell
irm https://raw.githubusercontent.com/Rezerost/Meduza/main/install.ps1 | iex
```

**Option B: double-click.** Download **Meduza.zip** from the [latest release](https://github.com/Rezerost/Meduza/releases/latest), unzip it, and double-click **Install Meduza.cmd**.
Windows will warn you because the file isn't code-signed: click **More info → Run anyway**.

Either way the installer:
- puts Meduza in `%LOCALAPPDATA%\Meduza`
- installs ffmpeg with winget if you don't have it, and downloads HandBrakeCLI from HandBrake's official GitHub release
- finds your clip folders from Outplayed's own library (change them any time with **Folders...** in the window)
- starts Meduza in the background (and at every logon), adds **Meduza** shortcuts and opens the window

Update: run the same line or `.cmd` again. Your settings and history are kept.

Uninstall:
```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Meduza\install.ps1" -Uninstall
```
Your clips, log and settings are not touched.

## Good to know

- **Replacing a clip is permanent.** The quality loss is small, but it is not lossless. Try it on a few clips first: `powershell -File autocompress.ps1 -File "C:\path\to\clip.mp4"` converts one clip right away.
- Close Outplayed's player before leaving the PC; a clip that's open is skipped and retried later.
- Files: `autocompress.ps1` (worker), `window.ps1` (window), `log.csv` (history), `folders.txt`, `quality.txt`, `cpu.txt`, `idle.txt`, `awake.txt` (settings). Create an empty `STOP` file to stop the worker.

Built on [HandBrake](https://handbrake.fr/) (GPL, downloaded at install, not bundled) and [FFmpeg](https://ffmpeg.org/).
