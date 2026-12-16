# Meduza control window (autocompress.ps1 does the work in the background).
$one = New-Object Threading.Mutex($false, 'Local\MeduzaWindow')
if (-not $one.WaitOne(0)) { [void](New-Object -ComObject WScript.Shell).AppActivate('Meduza - Outplayed clip compressor'); exit }   # already open: bring it forward
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System; using System.Drawing; using System.Runtime.InteropServices; using System.Windows.Forms;
public static class Idle {
  [StructLayout(LayoutKind.Sequential)] struct LII { public uint cbSize; public uint dwTime; }
  [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LII p);
  public static double Seconds() { var l = new LII(); l.cbSize = (uint)Marshal.SizeOf(l); GetLastInputInfo(ref l); return unchecked((uint)Environment.TickCount - l.dwTime) / 1000.0; }
}
public static class Dark {
  [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int a, ref int v, int s);
  [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)] static extern int SetWindowTheme(IntPtr h, string app, string id);
  [DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);   // own taskbar button + icon, not PowerShell's
  public static void TitleBar(IntPtr h) { int on = 1; DwmSetWindowAttribute(h, 20, ref on, 4); }   // dark title bar (Windows 10 2004+ / 11)
  public static void Scrollbars(IntPtr h, string theme = "DarkMode_Explorer") { SetWindowTheme(h, theme, null); }
}
public class HeaderPaint : NativeWindow {   // paints the list header's empty part past the last column (owner-draw only covers columns)
  [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
  [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, ref RECT r);
  [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
  Color back;
  public HeaderPaint(IntPtr listView, Color back) { this.back = back; AssignHandle(SendMessage(listView, 0x101F, IntPtr.Zero, IntPtr.Zero)); }   // LVM_GETHEADER
  protected override void WndProc(ref Message m) {
    base.WndProc(ref m);
    if (m.Msg != 0x0F) return;   // WM_PAINT
    int n = (int)SendMessage(Handle, 0x1200, IntPtr.Zero, IntPtr.Zero); RECT last = new RECT(), c;   // HDM_GETITEMCOUNT
    if (n > 0) SendMessage(Handle, 0x1207, (IntPtr)(n - 1), ref last);   // HDM_GETITEMRECT
    GetClientRect(Handle, out c);
    if (c.R > last.R) using (Graphics g = Graphics.FromHwnd(Handle)) using (var b = new SolidBrush(back)) g.FillRectangle(b, last.R, 0, c.R - last.R, c.B);
  }
}
public class MPanel : Panel { public MPanel() { DoubleBuffered = true; ResizeRedraw = true; } }   // flicker-free painted panel
public class DarkMenu : ProfessionalColorTable {
  static Color C(int r, int g, int b) { return Color.FromArgb(r, g, b); }
  public override Color MenuItemSelected { get { return C(52, 58, 68); } }
  public override Color MenuItemBorder { get { return C(52, 58, 68); } }
  public override Color MenuBorder { get { return C(62, 66, 74); } }
  public override Color ToolStripDropDownBackground { get { return C(35, 38, 44); } }
  public override Color ImageMarginGradientBegin { get { return C(35, 38, 44); } }
  public override Color ImageMarginGradientMiddle { get { return C(35, 38, 44); } }
  public override Color ImageMarginGradientEnd { get { return C(35, 38, 44); } }
}
'@

[void][Dark]::SetCurrentProcessExplicitAppUserModelID('Rezerost.Meduza')
$version = '1.3.2'
$dir  = $PSScriptRoot
$log  = "$dir\log.csv"; $stop = "$dir\STOP"; $now = "$dir\NOW"; $task = 'Meduza'
function Roots {
  $r = @(if (Test-Path "$dir\folders.txt") { Get-Content "$dir\folders.txt" -Encoding UTF8 | ForEach-Object Trim | Where-Object { $_ -and -not $_.StartsWith('#') } })
  if ($r) { $r } else { "$([Environment]::GetFolderPath('MyVideos'))\Overwolf\Outplayed" }
}
function Setting($name, $default) { try { $v = "$(Get-Content "$dir\$name" -Raw -ErrorAction Stop)".Trim(); if ($v) { return $v } } catch {}; $default }
$idleDefault = 10; if ((Get-Content "$dir\autocompress.ps1" -Raw) -match '\$IdleMinutes\s*=\s*(\d+)') { $idleDefault = [int]$Matches[1] }
function IdleMin { $m = Setting 'idle.txt' $idleDefault; if ("$m" -match '^\d+$') { [int]$m } else { $idleDefault } }
$names = @{ 'done' = 'Compressed'; 'skip-not-smaller' = "Skipped - wouldn't shrink"; 'skip-already-converted' = 'Already compressed'
            'reject-mismatch' = 'Skipped - check failed'; 'skip-no-video' = 'Skipped - no video'; 'skip-odd-fps' = 'Skipped - odd frame rate'
            'error' = 'Error'; 'error-no-output' = 'Error'; 'crash' = 'Program error' }

# --- look -----------------------------------------------------------------------------------
function RGB($r, $g, $b) { [Drawing.Color]::FromArgb($r, $g, $b) }
function Lift($c, $d = 22) { RGB ([math]::Min(255, $c.R + $d)) ([math]::Min(255, $c.G + $d)) ([math]::Min(255, $c.B + $d)) }
$bgC = RGB 27 29 34; $sideC = RGB 21 23 27; $cardC = RGB 35 38 44; $hdrC = RGB 30 33 38; $selC = RGB 52 58 68; $lineC = RGB 48 52 59
$textC = RGB 230 231 233; $whiteC = [Drawing.Color]::White; $mutedC = RGB 145 150 158; $dimC = RGB 110 115 123; $offC = RGB 62 66 74
$green = RGB 46 180 80; $greenBg = RGB 36 54 42; $red = RGB 214 69 69; $amber = RGB 224 160 30; $blue = RGB 70 145 235; $gray = RGB 125 130 138
function F($size, $style = 'Regular', $family = 'Segoe UI') { New-Object Drawing.Font($family, $size, [Drawing.FontStyle]$style) }
$iconFamily = if ((New-Object Drawing.Text.InstalledFontCollection).Families.Name -contains 'Segoe Fluent Icons') { 'Segoe Fluent Icons' } else { 'Segoe MDL2 Assets' }
$iconFont = F 11.5 'Regular' $iconFamily
$fLeft = [Windows.Forms.TextFormatFlags]'Left, VerticalCenter, EndEllipsis, NoPrefix, SingleLine'
$fRight = [Windows.Forms.TextFormatFlags]'Right, VerticalCenter, NoPrefix, SingleLine'
$cardBrush = New-Object Drawing.SolidBrush $cardC; $selBrush = New-Object Drawing.SolidBrush $selC; $hdrBrush = New-Object Drawing.SolidBrush $hdrC
$lineBrush = New-Object Drawing.SolidBrush $lineC; $hdrFont = F 9

function L($text, $x, $y, $font, $color) { New-Object Windows.Forms.Label -Property @{ Text = $text; AutoSize = $true; Location = "$x,$y"; Font = $font; ForeColor = $color; BackColor = 'Transparent' } }
function Title($text) { New-Object Windows.Forms.Label -Property @{ Text = $text; Dock = 'Top'; Height = 38; Font = (F 17 'Regular' 'Segoe UI Semibold'); ForeColor = $whiteC } }
function Sub($text) { New-Object Windows.Forms.Label -Property @{ Text = $text; Dock = 'Top'; Height = 30; Font = (F 9.75); ForeColor = $mutedC } }
function Gap($h) { New-Object Windows.Forms.Panel -Property @{ Dock = 'Top'; Height = $h } }
function Stack($parent, $items) { for ($i = $items.Count - 1; $i -ge 0; $i--) { $parent.Controls.Add($items[$i]) } }   # docked: last added sits on top, so add bottom-up
function New-Btn($text, $w) {
  $b = New-Object Windows.Forms.Button -Property @{ Text = $text; Size = "$w,38"; FlatStyle = 'Flat'; Cursor = 'Hand'; Font = (F 9.75 'Regular' 'Segoe UI Semibold'); UseVisualStyleBackColor = $false }
  Style-Btn $b $cardC $textC $lineC; $b }
function Style-Btn($b, $back, $fore, $border) { $b.BackColor = $back; $b.ForeColor = $fore; $b.FlatAppearance.BorderColor = $border; $b.FlatAppearance.MouseOverBackColor = Lift $back; $b.FlatAppearance.MouseDownBackColor = Lift $back 34 }
function Link($text) { New-Object Windows.Forms.LinkLabel -Property @{ Text = $text; AutoSize = $true; LinkColor = $green; ActiveLinkColor = $whiteC; LinkBehavior = 'HoverUnderline'; BackColor = 'Transparent'; Cursor = 'Hand' } }

function Show-InFolder($p) { if ($p -and (Test-Path -LiteralPath $p)) { Start-Process explorer.exe "/select,`"$p`"" } }
function MB($b) { if ([double]$b -gt 0) { '{0:N1}' -f ([double]$b / 1MB) } else { '' } }
function Size($bytes) { if ($bytes -ge 1TB) { '{0:N2} TB' -f ($bytes / 1TB) } elseif ($bytes -ge 1GB) { '{0:N1} GB' -f ($bytes / 1GB) } else { '{0:N0} MB' -f ($bytes / 1MB) } }
function Frozen($id) {   # the worker freezes HandBrake while you use the PC (keyboard, mouse, controller, full-screen game)
  try { $th = (Get-Process -Id $id -ErrorAction Stop).Threads; @($th | Where-Object WaitReason -eq 'Suspended').Count -eq $th.Count } catch { $false } }
function Mmss($s) { '{0}:{1:00}' -f [math]::Floor($s / 60), [math]::Floor($s % 60) }

# --- window -------------------------------------------------------------------------------
$form = New-Object Windows.Forms.Form -Property @{ Text = 'Meduza - Outplayed clip compressor'; Size = '1000,680'; MinimumSize = '880,600'
          StartPosition = 'CenterScreen'; Font = (F 9.75); BackColor = $bgC; ForeColor = $textC }
try { $form.Icon = New-Object Drawing.Icon "$dir\meduza.ico" } catch {}
$form.Add_HandleCreated({ [Dark]::TitleBar($form.Handle) })
$tt = New-Object Windows.Forms.ToolTip; $script:hp = @()   # header painters, kept referenced

# clip lists (Overview shows the latest few, History all): dark, owner-drawn
$menu = New-Object Windows.Forms.ContextMenuStrip -Property @{ ShowImageMargin = $false; ForeColor = $textC }
$menu.Renderer = New-Object Windows.Forms.ToolStripProfessionalRenderer (New-Object DarkMenu)
function Selected { $lv = $menu.SourceControl; if ($lv -and $lv.SelectedItems.Count) { $lv.SelectedItems[0].Tag } }
[void]$menu.Items.Add('Show in folder', $null, { Show-InFolder (Selected) })
[void]$menu.Items.Add('Play clip', $null, { $p = Selected; if ($p -and (Test-Path -LiteralPath $p)) { Invoke-Item -LiteralPath $p } })
[void]$menu.Items.Add('Copy path', $null, { $p = Selected; if ($p) { Set-Clipboard -Value $p } })
function New-List {
  $lv = New-Object Windows.Forms.ListView -Property @{ View = 'Details'; FullRowSelect = $true; Dock = 'Fill'; HideSelection = $false; OwnerDraw = $true
          ShowItemToolTips = $true; BorderStyle = 'None'; BackColor = $cardC; ForeColor = $textC; HeaderStyle = 'Nonclickable'; ContextMenuStrip = $menu }
  $lv.GetType().GetProperty('DoubleBuffered', [Reflection.BindingFlags]'NonPublic,Instance').SetValue($lv, $true, $null)
  $il = New-Object Windows.Forms.ImageList; $il.ImageSize = New-Object Drawing.Size(1, 32); $lv.SmallImageList = $il   # row height
  foreach ($c in @(('Time', 115), ('Result', 170), ('Clip', 300), ('Before (MB)', 90), ('After (MB)', 90), ('Saved', 70))) { [void]$lv.Columns.Add($c[0], $c[1]) }
  $lv.Add_Resize({ Fit-Cols $this })
  $lv.Add_HandleCreated({ [Dark]::Scrollbars($this.Handle, "DarkMode_ItemsView"); $script:hp += New-Object HeaderPaint($this.Handle, $hdrC) })
  $lv.Add_DoubleClick({ if ($this.SelectedItems.Count) { Show-InFolder $this.SelectedItems[0].Tag } })
  $lv.Add_DrawColumnHeader({ $e = $_; $b = $e.Bounds
    $e.Graphics.FillRectangle($hdrBrush, $b); $e.Graphics.FillRectangle($lineBrush, $b.X, $b.Bottom - 1, $b.Width, 1)
    $r = New-Object Drawing.Rectangle(($b.X + 12), $b.Y, ($b.Width - 24), $b.Height)
    [Windows.Forms.TextRenderer]::DrawText($e.Graphics, $e.Header.Text, $hdrFont, $r, $mutedC, $(if ($e.ColumnIndex -ge 3) { $fRight } else { $fLeft })) })
  $lv.Add_DrawItem({ })
  $lv.Add_DrawSubItem({ $e = $_; $b = $e.Bounds
    $e.Graphics.FillRectangle($(if ($e.Item.Selected) { $selBrush } else { $cardBrush }), $b)
    $c = if ($e.ColumnIndex -eq 5 -and $e.Item.ForeColor -eq $textC) { $green } else { $e.Item.ForeColor }
    $r = New-Object Drawing.Rectangle(($b.X + 12), $b.Y, ($b.Width - 24), $b.Height)
    [Windows.Forms.TextRenderer]::DrawText($e.Graphics, $e.SubItem.Text, $this.Font, $r, $c, $(if ($e.ColumnIndex -ge 3) { $fRight } else { $fLeft })) })
  $lv }
function Fit-Cols($lv) {   # Clip column takes the room, a little short of the edge so no sideways scrollbar appears
  $fixed = 535 * $lv.Columns[0].Width / 115   # the other columns' widths, scaled the way Windows scaled them for display zoom
  $w = [int]($lv.ClientSize.Width - $fixed - 24); if ($w -gt 120 -and $lv.Columns[2].Width -ne $w) { $lv.Columns[2].Width = $w }
}
function Fill-List($lv, $rows) {
  $lv.BeginUpdate(); $lv.Items.Clear()
  foreach ($r in ($rows | Sort-Object Time -Descending)) {
    $st = if ($names[$r.Status]) { $names[$r.Status] } else { $r.Status }
    $pct = if ($r.Status -eq 'done' -and [double]$r.OldBytes -gt 0) { '{0:N0}%' -f (100 - 100 * [double]$r.NewBytes / [double]$r.OldBytes) } else { '' }
    $it = New-Object Windows.Forms.ListViewItem(([datetime]$r.Time).ToString('MMM d, HH:mm'))
    [void]$it.SubItems.AddRange([string[]]@($st, $(if ($r.Path) { Split-Path $r.Path -Leaf } else { '(Meduza itself)' }), (MB $r.OldBytes), (MB $r.NewBytes), $pct))
    $it.Tag = $r.Path; $it.ToolTipText = $r.Path + $(if ($r.Note) { "`n" + $r.Note } else { '' })
    $it.ForeColor = if ($r.Status -like 'error*' -or $r.Status -eq 'crash') { $red } elseif ($r.Status -ne 'done') { $dimC } else { $textC }
    [void]$lv.Items.Add($it) }
  $lv.EndUpdate(); Size-List $lv   # sizing may scroll, so bring the newest clip into view after it
  if ($lv.Items.Count) { $lv.EnsureVisible(0) } }
function Size-List($lv) {   # list height = whole rows that fit (the dark theme draws column lines in any empty space below rows)
  if (-not $lv.Parent.Visible) { return }   # hidden pages are not laid out; Show-Page calls this again
  $avail = $lv.Parent.ClientSize.Height - $lv.Top
  $need = 34
  if ($lv.TopItem) { $r = $lv.GetItemRect($lv.TopItem.Index)   # the top visible row sits right under the header
    $fit = [math]::Max(1, [math]::Min($lv.Items.Count, [math]::Floor(($avail - $r.Top - 2) / $r.Height)))
    $need = $r.Top + $r.Height * $fit + 2 }   # whole rows only: no partial-row gap at the bottom
  if ($lv.Dock -ne 'Top' -or $lv.Height -ne $need) { $lv.Dock = 'Top'; $lv.Height = $need }
  Fit-Cols $lv }

# --- sidebar --------------------------------------------------------------------------------
$side = New-Object Windows.Forms.Panel -Property @{ Dock = 'Left'; Width = 200; BackColor = $sideC }
$side.Height = $form.ClientSize.Height
$logo = New-Object Windows.Forms.PictureBox -Property @{ Location = '22,22'; Size = '30,30'; SizeMode = 'Zoom'; BackColor = 'Transparent' }
function Logo-Image($ico) {   # largest image in the .ico; PNG entries (most modern icons) need reading by hand
  try { $b = [IO.File]::ReadAllBytes($ico); $best = 0; $off = 0; $len = 0
    for ($i = 0; $i -lt [BitConverter]::ToUInt16($b, 4); $i++) { $e = 6 + 16 * $i; $w = if ($b[$e]) { $b[$e] } else { 256 }
      if ($w -gt $best) { $best = $w; $len = [BitConverter]::ToInt32($b, $e + 8); $off = [BitConverter]::ToInt32($b, $e + 12) } }
    [Drawing.Image]::FromStream((New-Object IO.MemoryStream($b, $off, $len))) }
  catch { try { (New-Object Drawing.Icon($ico, 48, 48)).ToBitmap() } catch { $null } } }
$logo.Image = Logo-Image "$dir\meduza.ico"
$side.Controls.AddRange(@($logo, (L 'meduza' 58 22 (F 15 'Regular' 'Segoe UI Semibold') $whiteC), (L 'GENERAL' 24 84 (F 8.25 'Bold') $dimC)))
$script:page = 'overview'; $navItems = @()
function Nav-Item($key, $glyph, $text, $y) {
  $n = New-Object MPanel -Property @{ Location = "0,$y"; Size = '200,42'; Cursor = 'Hand'; BackColor = $sideC }
  $n.Tag = @{ key = $key; glyph = [string][char]$glyph; text = $text; hover = $false }
  $n.Add_Paint({ $d = $this.Tag; $g = $_.Graphics; $h = $this.Height; $sel = $d.key -eq $script:page
    if ($sel) { $g.FillRectangle($selBrush, 0, 0, $this.Width, $h); $g.FillRectangle((New-Object Drawing.SolidBrush $green), 0, 0, 3, $h) }
    elseif ($d.hover) { $g.FillRectangle($hdrBrush, 0, 0, $this.Width, $h) }
    $c = if ($sel) { $whiteC } else { RGB 175 180 188 }
    [Windows.Forms.TextRenderer]::DrawText($g, $d.glyph, $iconFont, (New-Object Drawing.Rectangle(24, 0, 24, $h)), $c, $fLeft)
    [Windows.Forms.TextRenderer]::DrawText($g, $d.text, (F 10.5), (New-Object Drawing.Rectangle(56, 0, ($this.Width - 56), $h)), $c, $fLeft) })
  $n.Add_MouseEnter({ $this.Tag.hover = $true; $this.Invalidate() }); $n.Add_MouseLeave({ $this.Tag.hover = $false; $this.Invalidate() })
  $n.Add_Click({ Show-Page $this.Tag.key })
  $side.Controls.Add($n); $n }
$navItems += Nav-Item 'overview' 0xE80F 'Overview' 104
$navItems += Nav-Item 'history' 0xE81C 'History' 146
$navItems += Nav-Item 'folders' 0xE8B7 'Folders' 188
$navItems += Nav-Item 'settings' 0xE713 'Settings' 230
$ver = L "v$version" 24 ($side.Height - 40) (F 8.75) $dimC; $ver.Anchor = 'Bottom,Left'
$gh = Link 'GitHub'; $gh.Location = "120,$($side.Height - 40)"; $gh.Anchor = 'Bottom,Left'; $gh.LinkColor = $dimC; $gh.Font = F 8.75
$gh.Add_LinkClicked({ Start-Process 'https://github.com/Rezerost/Meduza' })
$side.Controls.AddRange(@($ver, $gh))

$content = New-Object Windows.Forms.Panel -Property @{ Dock = 'Fill'; Padding = '32,22,32,24'; BackColor = $bgC }
function New-Page { New-Object Windows.Forms.Panel -Property @{ Dock = 'Fill'; Visible = $false; BackColor = $bgC } }

# --- Overview -------------------------------------------------------------------------------
$pOver = New-Page; $pOver.Visible = $true
$status = New-Object MPanel -Property @{ Dock = 'Top'; Height = 100; BackColor = $cardC }
$script:stateColor = $gray
$status.Add_Paint({ $_.Graphics.FillRectangle((New-Object Drawing.SolidBrush $script:stateColor), 0, 0, 4, $this.Height) })
$lblState = L '' 26 20 (F 13.5 'Regular' 'Segoe UI Semibold') $whiteC
$lblDetail = New-Object Windows.Forms.LinkLabel -Property @{ AutoSize = $false; AutoEllipsis = $true; Location = '28,58'; Size = '400,22'; ForeColor = $mutedC
               LinkColor = $textC; ActiveLinkColor = $green; LinkBehavior = 'HoverUnderline'; BackColor = 'Transparent' }
$lblDetail.Add_LinkClicked({ Show-InFolder $lblDetail.Tag })
$toggle = New-Btn 'Start' 112; $toggle.Top = 31; $toggle.FlatAppearance.BorderSize = 0
$toggle.Add_Click({
  if ($toggle.Text -eq 'Stop') { New-Item $stop -ItemType File -Force | Out-Null; Remove-Item $now -ErrorAction SilentlyContinue }
  else { Remove-Item $stop -ErrorAction SilentlyContinue
         $off = -not (Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue).Settings.Enabled   # "Start with Windows" off: start it once, keep that setting
         Enable-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue | Out-Null; Start-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
         if ($off) { Disable-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue | Out-Null } }
  Update-View })
# manual override: compress even while the PC is in use (NOW file, read by the worker every 2 s)
$nowBtn = New-Btn 'Compress now' 150; $nowBtn.Top = 31; $nowBtn.Visible = $false
$tt.SetToolTip($nowBtn, 'Keep compressing even while you use the PC. Press again to go back to idle-only.')
$nowBtn.Add_Click({ if (Test-Path $now) { Remove-Item $now -ErrorAction SilentlyContinue } else { New-Item $now -ItemType File -Force | Out-Null }; Update-View })
function Place-Status { $w = $status.ClientSize.Width; $toggle.Left = $w - $toggle.Width - 24; $nowBtn.Left = $toggle.Left - $nowBtn.Width - 10
  $right = if ($nowBtn.Visible) { $nowBtn.Left } else { $toggle.Left }; $lblDetail.Width = [math]::Max(120, $right - 24 - $lblDetail.Left) }
$status.Controls.AddRange(@($lblState, $lblDetail, $toggle, $nowBtn)); $status.Add_Resize({ Place-Status })

$stats = New-Object Windows.Forms.TableLayoutPanel -Property @{ Dock = 'Top'; Height = 104; ColumnCount = 3; RowCount = 1 }
foreach ($i in 1..3) { [void]$stats.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 33.33))) }
function Stat-Card($caption, $color, $margin) {
  $c = New-Object MPanel -Property @{ Dock = 'Fill'; BackColor = $cardC; Margin = $margin }
  $v = L '-' 16 30 (F 19 'Regular' 'Segoe UI Semibold') $color; $s = L '' 19 72 (F 8.75) $dimC
  $c.Controls.AddRange(@((L $caption 19 12 (F 9) $mutedC), $v, $s)); @{ card = $c; value = $v; sub = $s } }
$stSaved = Stat-Card 'Space saved' $green '0,0,8,0'; $stDone = Stat-Card 'Clips compressed' $whiteC '4,0,4,0'; $stLeft = Stat-Card 'Still to check' $whiteC '8,0,0,0'
$script:pct = 0
$stLeft.card.Add_Paint({ $g = $_.Graphics; $y = $this.Height - 4
  $g.FillRectangle((New-Object Drawing.SolidBrush $offC), 0, $y, $this.Width, 4)
  $g.FillRectangle((New-Object Drawing.SolidBrush $green), 0, $y, [int]($this.Width * $script:pct), 4) })
$stats.Controls.Add($stSaved.card, 0, 0); $stats.Controls.Add($stDone.card, 1, 0); $stats.Controls.Add($stLeft.card, 2, 0)

$recentHead = New-Object Windows.Forms.Panel -Property @{ Dock = 'Top'; Height = 34 }
$seeAll = Link 'See all'; $seeAll.AutoSize = $false; $seeAll.Dock = 'Right'; $seeAll.Width = 70; $seeAll.TextAlign = 'BottomRight'
$seeAll.Add_LinkClicked({ Show-Page 'history' })
$recentTitle = New-Object Windows.Forms.Label -Property @{ Text = 'Latest clips'; Dock = 'Fill'; TextAlign = 'BottomLeft'; Font = (F 11.5 'Regular' 'Segoe UI Semibold'); ForeColor = $whiteC }
$recentHead.Controls.AddRange(@($recentTitle, $seeAll))
$recent = New-List
$overSub = Sub "Meduza compresses your Outplayed clips while you're away from the PC."
Stack $pOver @((Title 'Overview'), $overSub, $status, (Gap 14), $stats, (Gap 20), $recentHead, (Gap 8), $recent)

# --- History --------------------------------------------------------------------------------
$pHist = New-Page
$histHead = New-Object Windows.Forms.Panel -Property @{ Dock = 'Top'; Height = 40 }
$openLog = New-Btn 'Open log' 110; $openLog.Dock = 'Right'
$openLog.Add_Click({ if (Test-Path $log) {   # open a copy: Excel locks the file it opens, and Meduza must keep writing the real one
  $copy = "$env:TEMP\Meduza log.csv"; Copy-Item $log $copy -Force
  try { Invoke-Item -LiteralPath $copy -ErrorAction Stop } catch { Start-Process notepad.exe "`"$copy`"" } } })
$histTitle = Title 'History'; $histTitle.Dock = 'Fill'; $histHead.Controls.AddRange(@($histTitle, $openLog))
$hist = New-List
Stack $pHist @($histHead, (Sub 'Every clip Meduza has looked at. Double-click to show it in its folder, right-click to play it or copy its path.'), (Gap 4), $hist)

# --- Folders --------------------------------------------------------------------------------
$pFold = New-Page
function Save-Folders($items) {
  @('# Folders Meduza compresses, one per line (subfolders included).') + @($items) | Set-Content "$dir\folders.txt" -Encoding UTF8
  $script:tick = 0 }   # recount "still to check" right away
$foldHead = New-Object Windows.Forms.Panel -Property @{ Dock = 'Top'; Height = 40 }
$addF = New-Btn '+  Add folder' 130; $addF.Dock = 'Right'; Style-Btn $addF $cardC $green $green
$addF.Add_Click({
  $fb = New-Object Windows.Forms.FolderBrowserDialog -Property @{ Description = 'Pick a folder with Outplayed clips'; ShowNewFolderButton = $false }
  if ($fb.ShowDialog($form) -eq 'OK') {
    $p = $fb.SelectedPath.TrimEnd('\')
    if ($p.Length -le 3) { [void][Windows.Forms.MessageBox]::Show($form, 'Pick a folder, not a whole drive.', 'Meduza') }
    elseif (-not (@(Roots) | Where-Object { $_ -eq $p })) { Save-Folders (@(Roots) + $p); Build-Folders } } })
$foldTitle = Title 'Folders'; $foldTitle.Dock = 'Fill'; $foldHead.Controls.AddRange(@($foldTitle, $addF))
$fList = New-Object Windows.Forms.Panel -Property @{ Dock = 'Top'; Height = 52; BackColor = $cardC }
function Build-Folders {
  $fList.SuspendLayout(); $fList.Controls.Clear(); $roots = @(Roots); $fList.Height = $roots.Count * 56
  for ($i = $roots.Count - 1; $i -ge 0; $i--) {
    $r = $roots[$i]; $w = $fList.ClientSize.Width
    $row = New-Object MPanel -Property @{ Dock = 'Top'; Height = 56; Width = $w; BackColor = $cardC }
    if ($i -lt $roots.Count - 1) { $row.Add_Paint({ $_.Graphics.FillRectangle($lineBrush, 16, $this.Height - 1, $this.Width - 32, 1) }) }
    $ok = Test-Path -LiteralPath $r
    $n = if ($ok) { @(Get-ChildItem -LiteralPath $r -Recurse -File -Filter *.mp4 -Force -ErrorAction SilentlyContinue).Count }
    $ico = L ([string][char]0xE8B7) 18 19 $iconFont $mutedC
    $path = New-Object Windows.Forms.Label -Property @{ Text = $r; UseMnemonic = $false; AutoSize = $false; AutoEllipsis = $true; Location = '52,17'; Size = "$([math]::Max(100, $w - 330)),24"
              Anchor = 'Top,Left,Right'; ForeColor = $textC; BackColor = 'Transparent' }
    $tt.SetToolTip($path, $r)
    $cnt = New-Object Windows.Forms.Label -Property @{ Text = $(if ($ok) { "$n clips" } else { 'folder not found' }); AutoSize = $false; TextAlign = 'MiddleRight'
              Location = "$($w - 270),17"; Size = '120,24'; Anchor = 'Top,Right'; ForeColor = $(if ($ok) { $mutedC } else { $red }); BackColor = 'Transparent' }
    $open = Link 'Open'; $open.Location = "$($w - 132),20"; $open.Anchor = 'Top,Right'; $open.Tag = $r
    $open.Add_LinkClicked({ if (Test-Path -LiteralPath $this.Tag) { Start-Process explorer.exe "`"$($this.Tag)`"" } })
    $rm = Link 'Remove'; $rm.Location = "$($w - 78),20"; $rm.Anchor = 'Top,Right'; $rm.Tag = $r; $rm.LinkColor = $mutedC
    $rm.Add_LinkClicked({ $p = $this.Tag; $rest = @(Roots | Where-Object { $_ -ne $p })
      if (-not $rest) { [void][Windows.Forms.MessageBox]::Show($form, 'Keep at least one folder.', 'Meduza'); return }
      Save-Folders $rest; Build-Folders })
    $row.Controls.AddRange(@($ico, $path, $cnt, $open, $rm)); $fList.Controls.Add($row) }
  $fList.ResumeLayout() }
$foldNote = Sub 'Changes apply within a minute. Clips that are already compressed stay as they are.'
Stack $pFold @($foldHead, (Sub 'Every .mp4 in these folders and their subfolders gets compressed. Only add folders with game clips, not personal videos.'), (Gap 6), $fList, (Gap 10), $foldNote)

# --- Settings (absolute layout inside a scrollable page) -------------------------------------
$pSet = New-Page; $pSet.AutoScroll = $true; $pSet.Add_HandleCreated({ [Dark]::Scrollbars($this.Handle) }); $pSet.Size = '720,620'; $W = 700
function Head($text, $sub, $y) { $pSet.Controls.Add((L $text 0 $y (F 12.5 'Regular' 'Segoe UI Semibold') $whiteC)); if ($sub) { $pSet.Controls.Add((L $sub 1 ($y + 28) (F 9.25) $mutedC)) } }
function Row($text, $sub, $y) { $pSet.Controls.Add((L $text 0 $y (F 10.25) $textC)); if ($sub) { $l = L $sub 1 ($y + 22) (F 8.75) $dimC; $l.MaximumSize = "$($W - 330),0"; $pSet.Controls.Add($l) } }
function Line($y) { $pSet.Controls.Add((New-Object Windows.Forms.Panel -Property @{ Location = "0,$y"; Size = "$W,1"; BackColor = $lineC; Anchor = 'Top,Left,Right' })) }
function New-Toggle($on, $y) {
  $t = New-Object MPanel -Property @{ Size = '44,24'; Location = "$($W - 44),$y"; Anchor = 'Top,Right'; Cursor = 'Hand'; BackColor = $bgC; Tag = [bool]$on }
  $t.Add_Paint({ $g = $_.Graphics; $g.SmoothingMode = 'AntiAlias'; $on = [bool]$this.Tag; $w = $this.Width - 1; $h = $this.Height - 1
    $p = New-Object Drawing.Drawing2D.GraphicsPath; $p.AddArc(0, 0, $h, $h, 90, 180); $p.AddArc($w - $h, 0, $h, $h, 270, 180); $p.CloseFigure()
    $g.FillPath((New-Object Drawing.SolidBrush $(if ($on) { $green } else { $offC })), $p)
    $d = $h - 8; $x = if ($on) { $w - $h + 4 } else { 4 }
    $g.FillEllipse((New-Object Drawing.SolidBrush $(if ($on) { $whiteC } else { RGB 175 180 188 })), $x, 4, $d, $d) })
  $t.Add_Click({ $this.Tag = -not [bool]$this.Tag; $this.Invalidate() })
  $pSet.Controls.Add($t); $t }
function Seg-Paint($seg) { foreach ($l in $seg.Controls) { $on = $l.Tag -eq $seg.Tag; $l.BackColor = $(if ($on) { $green } else { $cardC }); $l.ForeColor = $(if ($on) { $whiteC } else { $mutedC }) } }
function New-Seg($items, $cur, $width, $y, $action) {
  $s = New-Object Windows.Forms.Panel -Property @{ Size = "$width,34"; Location = "$($W - $width),$y"; Anchor = 'Top,Right'; BackColor = $cardC; Tag = "$cur" }
  $i = 0; $lw = [int]($width / $items.Count)
  foreach ($k in $items.Keys) {
    $l = New-Object Windows.Forms.Label -Property @{ Text = $items[$k]; Tag = "$k"; AutoSize = $false; TextAlign = 'MiddleCenter'; Cursor = 'Hand'; Location = "$($i * $lw),0"; Size = "$lw,34" }
    $l.Add_Click({ $this.Parent.Tag = $this.Tag; Seg-Paint $this.Parent }); $l.Add_Click($action); $s.Controls.Add($l); $i++ }
  Seg-Paint $s; $pSet.Controls.Add($s); $s }

$pSet.Controls.Add((New-Object Windows.Forms.Label -Property @{ Text = 'Settings'; Location = '0,0'; AutoSize = $true; Font = (F 17 'Regular' 'Segoe UI Semibold'); ForeColor = $whiteC }))
$pSet.Controls.Add((L 'Changes are saved right away.' 1 40 (F 9.75) $mutedC))
Head 'Quality' 'How small the clips get. Applies from the next clip; clips already compressed stay as they are.' 86
$script:q = Setting 'quality.txt' '23'
$qGrid = New-Object Windows.Forms.TableLayoutPanel -Property @{ Location = '0,150'; Size = "$W,132"; Anchor = 'Top,Left,Right'; ColumnCount = 2; RowCount = 2 }
foreach ($i in 1..2) { [void]$qGrid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 50))); [void]$qGrid.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 50))) }
$qCards = @()
function Pick-Quality($k) { Set-Content -Path "$dir\quality.txt" -Value $k; $script:q = $k
  foreach ($c in $qCards) { $c.BackColor = $(if ($c.Tag -eq $k) { $greenBg } else { $cardC }); $c.Invalidate() } }
$qi = 0
foreach ($o in @(('25', 'Smallest', 'RF 25 - most space saved'), ('23', 'Balanced', 'RF 23 - recommended'), ('21', 'High', 'RF 21 - close to the original'), ('18', 'Best', 'RF 18 - least space saved'))) {
  $c = New-Object MPanel -Property @{ Dock = 'Fill'; Tag = $o[0]; Cursor = 'Hand'; Margin = $(if ($qi % 2) { '5,0,0,10' } else { '0,0,5,10' }) }
  $c.BackColor = if ($o[0] -eq $script:q) { $greenBg } else { $cardC }
  $c.Add_Paint({ $g = $_.Graphics; $g.SmoothingMode = 'AntiAlias'; $sel = $this.Tag -eq $script:q
    if ($sel) { $g.DrawRectangle((New-Object Drawing.Pen($green, 1.5)), 1, 1, $this.Width - 3, $this.Height - 3) }
    $g.DrawEllipse((New-Object Drawing.Pen($(if ($sel) { $green } else { $mutedC }), 1.5)), 16, 19, 14, 14)
    if ($sel) { $g.FillEllipse((New-Object Drawing.SolidBrush $green), 19.5, 22.5, 7, 7) } })
  $t1 = L $o[1] 40 10 (F 10.5) $whiteC; $t2 = L $o[2] 40 32 (F 8.75) $mutedC
  foreach ($x in $c, $t1, $t2) { $x.Add_Click({ $k = if ($this.Tag) { $this.Tag } else { $this.Parent.Tag }; Pick-Quality $k }) }
  $t1.Cursor = 'Hand'; $t2.Cursor = 'Hand'; $c.Controls.AddRange(@($t1, $t2)); $qCards += $c
  $qGrid.Controls.Add($c, ($qi % 2), [math]::Floor($qi / 2)); $qi++ }
$pSet.Controls.Add($qGrid)
if ($script:q -notin '25', '23', '21', '18') { $pSet.Controls.Add((L "Now using a custom value (RF $($script:q)); pick a card to change it." 1 284 (F 8.75) $amber)) }

$cores = [Environment]::ProcessorCount
$cpuItems = [ordered]@{ 'full' = "Full ($cores)"; 'half' = "Half ($([math]::Max(1, [math]::Floor($cores / 2))))"; 'light' = "Light ($([math]::Max(1, [math]::Floor($cores / 4))))" }
$curC = Setting 'cpu.txt' 'full'; if (-not $cpuItems.Contains($curC)) { $curC = 'full' }
Row 'CPU use' 'Lower is quieter and cooler, but slower. Applies within seconds.' 306
[void](New-Seg $cpuItems $curC 300 308 { Set-Content -Path "$dir\cpu.txt" -Value $this.Tag })
Line 368
Head 'Behavior' 'When Meduza works.' 388
Row "Start after you've been away for" 'No mouse, keyboard or controller input.' 450
[void](New-Seg ([ordered]@{ '5' = '5 min'; '10' = '10 min'; '15' = '15 min'; '30' = '30 min' }) (IdleMin) 300 452 { Set-Content -Path "$dir\idle.txt" -Value $this.Tag })
Row 'Keep the PC awake while compressing' 'Only while a clip is encoding, never on battery.' 506
$tgAwake = New-Toggle ((Setting 'awake.txt' 'on') -ne 'off') 510
$tgAwake.Add_Click({ Set-Content -Path "$dir\awake.txt" -Value $(if ($this.Tag) { 'on' } else { 'off' }) })
Row 'Start Meduza when Windows starts' 'Off: Meduza only runs after you press Start.' 556
$tgStart = New-Toggle $true 560
$tgStart.Add_Click({ if ($this.Tag) { Enable-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue | Out-Null } else { Disable-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue | Out-Null } })
Line 608
$adv = Link 'Edit advanced settings (opens the script in Notepad)'; $adv.Location = '0,624'
$adv.Add_LinkClicked({ Start-Process notepad.exe "`"$dir\autocompress.ps1`"" }); $pSet.Controls.Add($adv)
$pSet.Controls.Add((New-Object Windows.Forms.Panel -Property @{ Location = '0,650'; Size = '1,16' }))   # bottom breathing room when scrolled

$pOver.Add_Resize({ Size-List $recent }); $pHist.Add_Resize({ Size-List $hist })
$pages = @{ overview = $pOver; history = $pHist; folders = $pFold; settings = $pSet }
foreach ($p in $pSet, $pFold, $pHist, $pOver) { $content.Controls.Add($p) }
$form.Controls.Add($content); $form.Controls.Add($side)
function Show-Page($key) {
  $script:page = $key; foreach ($k in $pages.Keys) { $pages[$k].Visible = ($k -eq $key) }
  foreach ($n in $navItems) { $n.Invalidate() }
  if ($key -eq 'folders') { Build-Folders }
  if ($key -eq 'overview') { Size-List $recent }; if ($key -eq 'history') { Size-List $hist } }

function Set-State($color, $state, $detail, $file) {
  if ($script:stateColor -ne $color) { $script:stateColor = $color; $status.Invalidate() }
  $lblState.Text = $state; $lblDetail.Text = $detail; $lblDetail.Tag = $file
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
  $stopping = Test-Path $stop; $forced = Test-Path $now; $idle = [Idle]::Seconds(); $idleMin = IdleMin

  $logRows = @(); if (Test-Path $log) { try { $logRows = @(Import-Csv $log) } catch {} }
  $rows = @($logRows | Where-Object Path); $last = $logRows | Select-Object -Last 1

  if (-not $t)          { Set-State $red 'Not installed' 'The scheduled task "Meduza" is missing. Run install.ps1.' }
  elseif (-not $worker -and -not $stopping -and $last.Status -eq 'crash') { Set-State $red 'Stopped by an error' ($last.Note + '  -  press Start to try again') }
  elseif ($stopping)    { if ($worker) { Set-State $amber 'Stopping...' 'Finishing up, the current clip is left untouched.' }
                          else { Set-State $gray 'Stopped' 'Press Start to compress clips again while the PC is idle.' } }
  elseif ($file -and -not (Frozen $hb.ProcessId)) { Set-State $green $(if ($forced) { 'Compressing (manual)' } else { 'Compressing' }) ('Now: ' + (Split-Path $file -Leaf)) $file }
  elseif ($file)        { Set-State $amber "Paused - you're using the PC" ('Continues ' + (Split-Path $file -Leaf) + " after $idleMin min away, or press Compress now") $file }
  elseif ($forced -and $worker) { Set-State $green 'Compressing (manual)' 'Picking the next clip...' }
  elseif ($worker)      { Set-State $blue 'Waiting for you to step away' ("Starts after $idleMin min without input  -  idle now " + (Mmss $idle)) }
  else                  { Set-State $gray 'Off' 'Press Start to turn it on.' }

  if ($forced -and $worker -and $file -and (Frozen $hb.ProcessId) -and (Get-Process -Id @($worker)[0].ProcessId -ErrorAction SilentlyContinue).StartTime -lt (Get-Item "$dir\autocompress.ps1").LastWriteTime) {
    Set-State $amber 'Restart Meduza to use Compress now' 'Meduza is running an older version. Press Stop, then Start (the current clip starts over).' }
  $running = $worker -and -not $stopping
  $toggle.Text = if ($running) { 'Stop' } else { 'Start' }
  if ($running) { Style-Btn $toggle $red $whiteC $red } else { Style-Btn $toggle $green $whiteC $green }
  $toggle.Enabled = [bool]$t -and -not ($stopping -and $worker)
  $nowBtn.Text = if ($forced) { 'Back to idle only' } else { 'Compress now' }
  if ($forced) { Style-Btn $nowBtn $green $whiteC $green } else { Style-Btn $nowBtn $cardC $green $green }
  if ($nowBtn.Visible -ne [bool]$running) { $nowBtn.Visible = [bool]$running; Place-Status }
  $autostart = [bool]$t -and $t.Settings.Enabled   # not .State: a running task reads 'Running' even when switched off
  if ($tgStart.Tag -ne $autostart) { $tgStart.Tag = $autostart; $tgStart.Invalidate() }

  if ($script:tick++ % 30 -eq 0) {   # recount clips still to check about once a minute
    $seen = @{}; $rows | ForEach-Object { $seen[$_.Path.ToLower()] = 1 }
    $all = foreach ($r in (Roots)) { Get-ChildItem -LiteralPath $r -Recurse -File -Filter *.mp4 -Force -ErrorAction SilentlyContinue }
    $script:left = @($all | Where-Object { $_.FullName -notmatch '\\(Recently Deleted|temp-capture)\\' -and -not $seen.ContainsKey($_.FullName.ToLower()) }).Count }
  $done = @($rows | Where-Object Status -eq 'done')
  $before = [double](($done | ForEach-Object { [double]$_.OldBytes } | Measure-Object -Sum).Sum)
  $after = [double](($done | ForEach-Object { [double]$_.NewBytes } | Measure-Object -Sum).Sum)
  $saved = $before - $after
  $checked = @($rows | ForEach-Object { $_.Path.ToLower() } | Select-Object -Unique).Count
  $total = $checked + $script:left
  $stSaved.value.Text = Size $saved
  $stSaved.sub.Text = if ($before) { '{0} -> {1}  ({2:N0}% smaller)' -f (Size $before), (Size $after), (100 * $saved / $before) } else { 'nothing compressed yet' }
  $stDone.value.Text = '{0:N0}' -f $done.Count
  $stDone.sub.Text = '{0:N0} skipped' -f ($checked - $done.Count)
  $stLeft.value.Text = '{0:N0}' -f $script:left
  $p = if ($total) { $checked / $total } else { 0 }
  $stLeft.sub.Text = '{0:N0}% of your clips checked' -f (100 * $p)
  if ([math]::Abs($p - $script:pct) -gt 0.0001) { $script:pct = $p; $stLeft.card.Invalidate() }

  $stamp = if (Test-Path $log) { (Get-Item $log).LastWriteTime.Ticks } else { 0 }
  if ($stamp -ne $script:logStamp) {
    $script:logStamp = $stamp
    Fill-List $hist @($logRows | Select-Object -Last 300); Fill-List $recent @($logRows | Select-Object -Last 12)
    $overSub.Text = if ($rows.Count) { "Meduza compresses your Outplayed clips while you're away from the PC." }
                    else { "Nothing compressed yet. Meduza starts once you've been away for $idleMin minutes." } }
}

$timer = New-Object Windows.Forms.Timer -Property @{ Interval = 2000 }; $timer.Add_Tick({ Update-View }); $timer.Start()
$form.Add_Shown({ Place-Status; Update-View })
[void]$form.ShowDialog()
