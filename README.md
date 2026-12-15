# Meduza

Shrinks your [Outplayed](https://outplayed.tv/) game clips in the background, **only while you're away from the PC**, without breaking Outplayed.

Outplayed records with a hardware encoder at a high bitrate, so clips are big. Meduza re-encodes each finished clip with HandBrake's x264 encoder and puts it back **under the same name, in the same folder, with the same dates**. Outplayed finds clips by their path, so kill/death markers, favorites and thumbnails keep working.

In tests on 1080p and 936p clips, files came out **35-80% smaller** at VMAF 95-98 (100 = identical to the original).

## What it does

- Waits until the mouse and keyboard have been untouched for 10 minutes, and Outplayed isn't recording.
- Compresses the biggest clips first; new recordings are picked up automatically.
- The moment you touch the PC, the encode is **frozen** (not restarted) and continues when you leave again.
- Audio tracks (game, mic, ...) are copied untouched, never mixed together.
- A clip is only replaced when the new file has the same length, resolution and audio tracks **and** is at least 10% smaller. Anything else is skipped and logged.
- Never touches clips newer than 1 hour, clips Outplayed has open, or clips it already compressed (HandBrake tags them).

## The window

Open **Meduza** from the desktop or Start menu:

- Status: waiting for idle / compressing / paused because you're using the PC / stopped
- Start / Stop button
- Progress: clips compressed, GB saved, clips left
- **Quality**: 18 (best) to 25 (smallest). Applies from the next clip.
- **CPU use**: Full / Half / Light. Applies within seconds, even mid-clip.
- List of every handled clip. Double-click to show it in its folder; right-click to play it or copy its path.

## Install

Needs Windows 10/11 and Outplayed.

1. Install ffmpeg (used to check every clip):
   ```powershell
   winget install Gyan.FFmpeg
   ```
2. Download this repo (Code → Download ZIP) and unzip it where it should live, e.g. `D:\Meduza`.
3. In that folder run:
   ```powershell
   powershell -ExecutionPolicy Bypass -File install.ps1
   ```
   This downloads HandBrakeCLI from HandBrake's official GitHub release, creates a background task that starts at logon, and adds the **Meduza** shortcuts.
4. If your Outplayed clips aren't in `%USERPROFILE%\Videos\Overwolf\Outplayed`, put the right folder(s) in `folders.txt`, one per line.

Uninstall: `powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall` (your clips, log and settings stay).

## Good to know

- **Replacing a clip is permanent.** The quality loss is small, but it is not lossless. Try it on a few clips first: `powershell -File autocompress.ps1 -File "C:\path\to\clip.mp4"` converts one clip right away.
- Close Outplayed's player before leaving the PC; a clip that's open is skipped and retried later.
- Files: `autocompress.ps1` (worker), `window.ps1` (window), `log.csv` (history), `folders.txt`, `quality.txt`, `cpu.txt` (settings). Create an empty `STOP` file to stop the worker.

Built on [HandBrake](https://handbrake.fr/) (GPL, downloaded at install, not bundled) and [FFmpeg](https://ffmpeg.org/).
