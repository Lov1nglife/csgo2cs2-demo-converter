param(
    [switch]$ValidateUi,
    [string]$NodePath = ''
)

$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') {
    throw 'This application requires Windows.'
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
try {
    [Windows.Forms.Application]::SetUnhandledExceptionMode([Windows.Forms.UnhandledExceptionMode]::ThrowException)
} catch {}
[Windows.Forms.Application]::EnableVisualStyles()
try {
    [Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)
} catch {}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace CSGO2CS2App {
    public static class DpiHelper {
        [DllImport("user32.dll")]
        private static extern bool SetProcessDPIAware();
        [DllImport("shcore.dll")]
        private static extern int SetProcessDpiAwareness(int value);
        public static void Enable() {
            try { if (SetProcessDpiAwareness(2) == 0) return; } catch {}
            try { SetProcessDPIAware(); } catch {}
        }
    }

    public static class WindowGlass {
        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);
        public static void Apply(IntPtr hwnd, bool dark) {
            if (hwnd == IntPtr.Zero) return;
            try {
                int useDark = dark ? 1 : 0;
                DwmSetWindowAttribute(hwnd, 20, ref useDark, 4);
                int corner = 2;
                DwmSetWindowAttribute(hwnd, 33, ref corner, 4);
            } catch {}
        }
    }
}
'@ -ReferencedAssemblies System.Windows.Forms

[CSGO2CS2App.DpiHelper]::Enable()

$script:Root = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$script:SettingsPath = Join-Path $script:Root 'settings.json'
$script:MapProfilesPath = Join-Path $script:Root 'tools\cs2-replay-cache\map-profiles.json'
$script:AppIcon = $null
try {
    $icoCandidate = Join-Path $script:Root 'assets\csgo2cs2.ico'
    if (Test-Path -LiteralPath $icoCandidate -PathType Leaf) {
        $script:AppIcon = New-Object System.Drawing.Icon($icoCandidate)
    }
} catch {}
$script:UiScale = [Math]::Max(1.0, ([System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero).DpiX / 96.0))
$script:ThemeMode = 'dark'
$script:Parsed = $null
$script:PlayerMap = @{}
$script:RunningProcess = $null
$script:CancelRequested = $false
$script:IsConverting = $false
$script:Cs2WorkshopVpkNameCache = @{}
$script:MapProfiles = @{}
$script:CurrentEraKey = ''
$script:CurrentEraInfo = $null
$script:ProgressPercent = 0
$script:PrimaryTextLabels = New-Object System.Collections.ArrayList
$script:MutedTextLabels = New-Object System.Collections.ArrayList
$script:AccentStepLabels = New-Object System.Collections.ArrayList
$script:CardPanels = New-Object System.Collections.ArrayList
$script:InputWrapPanels = New-Object System.Collections.ArrayList
$script:ThemedInputs = New-Object System.Collections.ArrayList
$script:ThemedComboBoxes = New-Object System.Collections.ArrayList
$script:ThemedCheckBoxes = New-Object System.Collections.ArrayList
$script:UiToolTip = New-Object Windows.Forms.ToolTip
$script:UiToolTip.AutoPopDelay = 8000
$script:UiToolTip.InitialDelay = 250
$script:UiToolTip.ShowAlways = $true

function Get-UiTheme([string]$Mode) {
    if ($Mode -eq 'dark') {
        return @{
            Mode          = 'dark'
            Background    = [Drawing.Color]::FromArgb(14, 17, 24)
            Header        = [Drawing.Color]::FromArgb(20, 25, 35)
            HeaderBorder  = [Drawing.Color]::FromArgb(35, 44, 61)
            Card          = [Drawing.Color]::FromArgb(22, 28, 39)
            Input         = [Drawing.Color]::FromArgb(16, 21, 31)
            Border        = [Drawing.Color]::FromArgb(38, 48, 67)
            GridLine      = [Drawing.Color]::FromArgb(35, 44, 62)
            Text          = [Drawing.Color]::FromArgb(238, 242, 250)
            Muted         = [Drawing.Color]::FromArgb(144, 158, 184)
            Accent        = [Drawing.Color]::FromArgb(115, 77, 255)
            AccentEnd     = [Drawing.Color]::FromArgb(139, 92, 246)
            AccentHover   = [Drawing.Color]::FromArgb(130, 96, 255)
            SuccessBg     = [Drawing.Color]::FromArgb(18, 46, 36)
            SuccessHover  = [Drawing.Color]::FromArgb(24, 62, 48)
            SuccessBorder = [Drawing.Color]::FromArgb(31, 87, 68)
            SuccessFg     = [Drawing.Color]::FromArgb(74, 222, 128)
            DangerBg      = [Drawing.Color]::FromArgb(54, 23, 34)
            DangerHoverBg = [Drawing.Color]::FromArgb(72, 29, 44)
            DangerBorder  = [Drawing.Color]::FromArgb(128, 45, 70)
            DangerFg      = [Drawing.Color]::FromArgb(251, 113, 133)
            DangerDot     = [Drawing.Color]::FromArgb(244, 63, 94)
            WarnBg        = [Drawing.Color]::FromArgb(54, 39, 14)
            WarnHover     = [Drawing.Color]::FromArgb(72, 52, 19)
            WarnBorder    = [Drawing.Color]::FromArgb(138, 96, 24)
            WarnFg        = [Drawing.Color]::FromArgb(251, 191, 36)
            WarnDot       = [Drawing.Color]::FromArgb(245, 158, 11)
            ButtonSec     = [Drawing.Color]::FromArgb(30, 38, 53)
            ButtonSecHov  = [Drawing.Color]::FromArgb(40, 50, 69)
            ButtonBorder  = [Drawing.Color]::FromArgb(50, 63, 86)
        }
    }
    return @{
        Mode          = 'light'
        Background    = [Drawing.Color]::FromArgb(243, 245, 250)
        Header        = [Drawing.Color]::FromArgb(255, 255, 255)
        HeaderBorder  = [Drawing.Color]::FromArgb(226, 232, 242)
        Card          = [Drawing.Color]::FromArgb(255, 255, 255)
        Input         = [Drawing.Color]::FromArgb(244, 246, 251)
        Border        = [Drawing.Color]::FromArgb(221, 228, 240)
        GridLine      = [Drawing.Color]::FromArgb(232, 237, 246)
        Text          = [Drawing.Color]::FromArgb(23, 30, 46)
        Muted         = [Drawing.Color]::FromArgb(100, 112, 138)
        Accent        = [Drawing.Color]::FromArgb(108, 71, 255)
        AccentEnd     = [Drawing.Color]::FromArgb(124, 92, 255)
        AccentHover   = [Drawing.Color]::FromArgb(120, 86, 255)
        SuccessBg     = [Drawing.Color]::FromArgb(232, 248, 240)
        SuccessHover  = [Drawing.Color]::FromArgb(214, 242, 227)
        SuccessBorder = [Drawing.Color]::FromArgb(166, 224, 194)
        SuccessFg     = [Drawing.Color]::FromArgb(21, 114, 72)
        DangerBg      = [Drawing.Color]::FromArgb(254, 236, 239)
        DangerHoverBg = [Drawing.Color]::FromArgb(252, 218, 224)
        DangerBorder  = [Drawing.Color]::FromArgb(242, 165, 179)
        DangerFg      = [Drawing.Color]::FromArgb(190, 34, 58)
        DangerDot     = [Drawing.Color]::FromArgb(229, 72, 93)
        WarnBg        = [Drawing.Color]::FromArgb(255, 247, 230)
        WarnHover     = [Drawing.Color]::FromArgb(253, 236, 200)
        WarnBorder    = [Drawing.Color]::FromArgb(245, 206, 120)
        WarnFg        = [Drawing.Color]::FromArgb(161, 98, 7)
        WarnDot       = [Drawing.Color]::FromArgb(217, 119, 6)
        ButtonSec     = [Drawing.Color]::FromArgb(241, 244, 250)
        ButtonSecHov  = [Drawing.Color]::FromArgb(230, 235, 245)
        ButtonBorder  = [Drawing.Color]::FromArgb(208, 216, 232)
    }
}
$script:Theme = Get-UiTheme $script:ThemeMode

Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

namespace CSGO2CS2App {
    public static class ThemePalette {
        public static bool IsDark = true;
        public static Color Background = Color.FromArgb(14, 17, 24);
        public static Color Card = Color.FromArgb(22, 28, 39);
        public static Color Input = Color.FromArgb(16, 21, 31);
        public static Color Border = Color.FromArgb(38, 48, 67);
        public static Color Text = Color.FromArgb(238, 242, 250);
        public static Color Muted = Color.FromArgb(144, 158, 184);
        public static Color Accent = Color.FromArgb(115, 77, 255);
        public static Color AccentEnd = Color.FromArgb(139, 92, 246);
        public static Color AccentHover = Color.FromArgb(130, 96, 255);
        public static Color ButtonSec = Color.FromArgb(30, 38, 53);
        public static Color ButtonSecHover = Color.FromArgb(40, 50, 69);
        public static Color ButtonBorder = Color.FromArgb(50, 63, 86);
        public static Color ButtonDisabled = Color.FromArgb(26, 32, 44);
        public static Color ButtonDisabledBorder = Color.FromArgb(40, 49, 66);
        public static Color ButtonDisabledText = Color.FromArgb(92, 104, 128);
        public static Color SuccessBg = Color.FromArgb(18, 46, 36);
        public static Color SuccessHover = Color.FromArgb(24, 62, 48);
        public static Color SuccessBorder = Color.FromArgb(31, 87, 68);
        public static Color SuccessFg = Color.FromArgb(74, 222, 128);
        public static Color DangerBg = Color.FromArgb(54, 23, 34);
        public static Color DangerHoverBg = Color.FromArgb(72, 29, 44);
        public static Color DangerBorder = Color.FromArgb(128, 45, 70);
        public static Color DangerFg = Color.FromArgb(251, 113, 133);
        public static Color WarnBg = Color.FromArgb(54, 39, 14);
        public static Color WarnHover = Color.FromArgb(72, 52, 19);
        public static Color WarnBorder = Color.FromArgb(138, 96, 24);
        public static Color WarnFg = Color.FromArgb(251, 191, 36);
        public static Color Selection = Color.FromArgb(36, 31, 66);

        public static void Sync(
            bool dark, Color bg, Color card, Color input, Color border, Color text, Color muted,
            Color accent, Color accentEnd, Color accentHover,
            Color btnSec, Color btnSecHover, Color btnBorder,
            Color successBg, Color successHover, Color successBorder, Color successFg,
            Color dangerBg, Color dangerHoverBg, Color dangerBorder, Color dangerFg,
            Color warnBg, Color warnHover, Color warnBorder, Color warnFg
        ) {
            IsDark = dark;
            Background = bg; Card = card; Input = input; Border = border; Text = text; Muted = muted;
            Accent = accent; AccentEnd = accentEnd; AccentHover = accentHover;
            ButtonSec = btnSec; ButtonSecHover = btnSecHover; ButtonBorder = btnBorder;
            SuccessBg = successBg; SuccessHover = successHover; SuccessBorder = successBorder; SuccessFg = successFg;
            DangerBg = dangerBg; DangerHoverBg = dangerHoverBg; DangerBorder = dangerBorder; DangerFg = dangerFg;
            WarnBg = warnBg; WarnHover = warnHover; WarnBorder = warnBorder; WarnFg = warnFg;
            if (dark) {
                ButtonDisabled = Color.FromArgb(26, 32, 44);
                ButtonDisabledBorder = Color.FromArgb(40, 49, 66);
                ButtonDisabledText = Color.FromArgb(92, 104, 128);
                Selection = Color.FromArgb(36, 31, 66);
            } else {
                ButtonDisabled = Color.FromArgb(241, 244, 249);
                ButtonDisabledBorder = Color.FromArgb(221, 228, 240);
                ButtonDisabledText = Color.FromArgb(155, 165, 185);
                Selection = Color.FromArgb(239, 234, 255);
            }
        }
    }

    public class ProcessLineReader {
        public readonly ConcurrentQueue<Tuple<bool, string>> Queue = new ConcurrentQueue<Tuple<bool, string>>();
        public void Attach(Process p) {
            p.OutputDataReceived += (s, e) => { if (e.Data != null) Queue.Enqueue(Tuple.Create(false, e.Data)); };
            p.ErrorDataReceived += (s, e) => { if (e.Data != null) Queue.Enqueue(Tuple.Create(true, e.Data)); };
        }
    }

    public static class DrawUtil {
        public static GraphicsPath RoundedRect(Rectangle r, int radius) {
            GraphicsPath path = new GraphicsPath();
            int d = Math.Min(Math.Max(2, radius * 2), Math.Min(r.Width, r.Height));
            Rectangle arc = new Rectangle(r.X, r.Y, d, d);
            path.AddArc(arc, 180, 90);
            arc.X = r.Right - d; path.AddArc(arc, 270, 90);
            arc.Y = r.Bottom - d; path.AddArc(arc, 0, 90);
            arc.X = r.Left; path.AddArc(arc, 90, 90);
            path.CloseFigure();
            return path;
        }
        public static Color ResolveBg(Control c) {
            for (Control p = c.Parent; p != null; p = p.Parent) {
                var rp = p as RoundPanel;
                if (rp != null) {
                    Color fc = rp.FillColor;
                    if (fc.A == 255) return fc;
                }
                if (p.BackColor != Color.Transparent && p.BackColor.A == 255) return p.BackColor;
            }
            return ThemePalette.Background;
        }
    }

    public class RoundPanel : Panel {
        private Color fillColor = Color.FromArgb(22, 28, 39);
        private Color borderColor = Color.FromArgb(38, 48, 67);
        private int cornerRadius = 10;
        public Color FillColor { get { return fillColor; } set { fillColor = value; Invalidate(); } }
        public Color BorderColor { get { return borderColor; } set { borderColor = value; Invalidate(); } }
        public int CornerRadius { get { return cornerRadius; } set { cornerRadius = Math.Max(1, value); Invalidate(); } }
        public RoundPanel() {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor, true);
            BackColor = Color.Transparent;
        }
        protected override void OnPaint(PaintEventArgs e) {
            base.OnPaint(e);
            if (Width < 3 || Height < 3) return;
            if (Width <= 6 || Height <= 6) {
                using (SolidBrush br = new SolidBrush(fillColor)) e.Graphics.FillRectangle(br, ClientRectangle);
                return;
            }
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            Rectangle r = new Rectangle(1, 1, Width - 3, Height - 3);
            using (GraphicsPath path = DrawUtil.RoundedRect(r, cornerRadius)) {
                using (SolidBrush br = new SolidBrush(fillColor)) e.Graphics.FillPath(br, path);
                using (Pen pen = new Pen(borderColor, 1f)) e.Graphics.DrawPath(pen, path);
            }
        }
    }

    public class GlassButton : Button {
        private bool primary = false;
        private bool dangerHover = false;
        private int statusTone = 0; // 0=Default, 1=Success, 2=Danger, 3=Warn
        public bool Primary { get { return primary; } set { primary = value; Invalidate(); } }
        public bool DangerHover { get { return dangerHover; } set { dangerHover = value; Invalidate(); } }
        public int StatusTone { get { return statusTone; } set { statusTone = value; Invalidate(); } }
        private bool hovering = false;
        private bool pressing = false;
        public GlassButton() {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor, true);
            FlatStyle = FlatStyle.Flat;
            FlatAppearance.BorderSize = 0;
            BackColor = Color.Transparent;
            Cursor = Cursors.Hand;
        }
        protected override void OnEnabledChanged(EventArgs e) { base.OnEnabledChanged(e); Cursor = Enabled ? Cursors.Hand : Cursors.Default; Invalidate(); }
        protected override void OnPaintBackground(PaintEventArgs e) { e.Graphics.Clear(DrawUtil.ResolveBg(this)); }
        protected override void OnMouseEnter(EventArgs e) { hovering = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hovering = false; pressing = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseDown(MouseEventArgs e) { pressing = true; Invalidate(); base.OnMouseDown(e); }
        protected override void OnMouseUp(MouseEventArgs e) { pressing = false; Invalidate(); base.OnMouseUp(e); }
        protected override void OnPaint(PaintEventArgs e) {
            e.Graphics.Clear(DrawUtil.ResolveBg(this));
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            Rectangle r = new Rectangle(1, 1, Width - 3, Height - 3);
            if (r.Width < 2 || r.Height < 2) return;
            Color fg;
            using (GraphicsPath path = DrawUtil.RoundedRect(r, 7)) {
                if (!Enabled) {
                    using (SolidBrush br = new SolidBrush(ThemePalette.ButtonDisabled)) e.Graphics.FillPath(br, path);
                    using (Pen p = new Pen(ThemePalette.ButtonDisabledBorder, 1f)) e.Graphics.DrawPath(p, path);
                    fg = ThemePalette.ButtonDisabledText;
                } else if (Primary) {
                    Color c1 = hovering ? ThemePalette.AccentHover : ThemePalette.Accent;
                    Color c2 = hovering ? ThemePalette.AccentHover : ThemePalette.AccentEnd;
                    using (LinearGradientBrush br = new LinearGradientBrush(r, c1, c2, LinearGradientMode.Horizontal)) e.Graphics.FillPath(br, path);
                    fg = Color.White;
                } else if (statusTone == 1) {
                    Color bg = hovering ? ThemePalette.SuccessHover : ThemePalette.SuccessBg;
                    using (SolidBrush br = new SolidBrush(bg)) e.Graphics.FillPath(br, path);
                    using (Pen p = new Pen(ThemePalette.SuccessBorder, 1f)) e.Graphics.DrawPath(p, path);
                    fg = ThemePalette.SuccessFg;
                } else if (statusTone == 2) {
                    Color bg = (hovering || pressing) ? ThemePalette.DangerHoverBg : ThemePalette.DangerBg;
                    using (SolidBrush br = new SolidBrush(bg)) e.Graphics.FillPath(br, path);
                    using (Pen p = new Pen(ThemePalette.DangerBorder, 1f)) e.Graphics.DrawPath(p, path);
                    fg = ThemePalette.DangerFg;
                } else if (statusTone == 3) {
                    Color bg = hovering ? ThemePalette.WarnHover : ThemePalette.WarnBg;
                    using (SolidBrush br = new SolidBrush(bg)) e.Graphics.FillPath(br, path);
                    using (Pen p = new Pen(ThemePalette.WarnBorder, 1f)) e.Graphics.DrawPath(p, path);
                    fg = ThemePalette.WarnFg;
                } else if (DangerHover && (hovering || pressing)) {
                    using (SolidBrush br = new SolidBrush(ThemePalette.DangerHoverBg)) e.Graphics.FillPath(br, path);
                    using (Pen p = new Pen(ThemePalette.DangerBorder, 1f)) e.Graphics.DrawPath(p, path);
                    fg = ThemePalette.DangerFg;
                } else {
                    Color bg = hovering ? ThemePalette.ButtonSecHover : ThemePalette.ButtonSec;
                    using (SolidBrush br = new SolidBrush(bg)) e.Graphics.FillPath(br, path);
                    using (Pen p = new Pen(ThemePalette.ButtonBorder, 1f)) e.Graphics.DrawPath(p, path);
                    fg = ThemePalette.Text;
                }
            }
            TextRenderer.DrawText(e.Graphics, Text, Font, new Rectangle(6, 0, Math.Max(1, Width - 12), Height), fg, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        }
    }

    public class ModernComboBox : ComboBox {
        public ModernComboBox() {
            DropDownStyle = ComboBoxStyle.DropDownList;
            FlatStyle = FlatStyle.Flat;
            DrawMode = DrawMode.OwnerDrawFixed;
            ItemHeight = 22;
        }
        protected override void OnDrawItem(DrawItemEventArgs e) {
            if (e.Index < 0 || e.Index >= Items.Count) return;
            bool selected = (e.State & DrawItemState.Selected) == DrawItemState.Selected;
            Color bg = selected ? ThemePalette.Selection : ThemePalette.Input;
            Color fg = ThemePalette.Text;
            using (SolidBrush b = new SolidBrush(bg)) e.Graphics.FillRectangle(b, e.Bounds);
            string txt = Items[e.Index] != null ? Items[e.Index].ToString() : string.Empty;
            Rectangle tr = new Rectangle(e.Bounds.X + 8, e.Bounds.Y, Math.Max(1, e.Bounds.Width - 12), e.Bounds.Height);
            TextRenderer.DrawText(e.Graphics, txt, Font, tr, fg, TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        }
    }
}
'@ -ReferencedAssemblies System.Windows.Forms, System.Drawing

function Sync-Palette {
    [CSGO2CS2App.ThemePalette]::Sync(
        ($script:ThemeMode -eq 'dark'),
        $script:Theme.Background, $script:Theme.Card, $script:Theme.Input,
        $script:Theme.Border, $script:Theme.Text, $script:Theme.Muted,
        $script:Theme.Accent, $script:Theme.AccentEnd, $script:Theme.AccentHover,
        $script:Theme.ButtonSec, $script:Theme.ButtonSecHov, $script:Theme.ButtonBorder,
        $script:Theme.SuccessBg, $script:Theme.SuccessHover, $script:Theme.SuccessBorder, $script:Theme.SuccessFg,
        $script:Theme.DangerBg, $script:Theme.DangerHoverBg, $script:Theme.DangerBorder, $script:Theme.DangerFg,
        $script:Theme.WarnBg, $script:Theme.WarnHover, $script:Theme.WarnBorder, $script:Theme.WarnFg
    )
}
Sync-Palette

function Dpx([double]$v) { return [int][Math]::Round($v * $script:UiScale) }

function New-Panel {
    param([Windows.Forms.Control]$Parent, [int]$X, [int]$Y, [int]$W, [int]$H, [Drawing.Color]$Fill = [Drawing.Color]::Empty, [Drawing.Color]$Border = [Drawing.Color]::Empty, [switch]$Card)
    $p = New-Object CSGO2CS2App.RoundPanel
    $p.Location = New-Object Drawing.Point($X, $Y)
    $p.Size = New-Object Drawing.Size($W, $H)
    $p.FillColor = if ($Fill.IsEmpty) { $script:Theme.Card } else { $Fill }
    $p.BorderColor = if ($Border.IsEmpty) { $script:Theme.Border } else { $Border }
    if ($W -le 6 -or $H -le 6) { $p.CornerRadius = 2 }
    $Parent.Controls.Add($p)
    if ($Card) { [void]$script:CardPanels.Add($p) }
    return $p
}

function Add-SectionHeader {
    param([Windows.Forms.Control]$Parent, [string]$Num, [string]$Title, [int]$X, [int]$Y, [int]$W)
    $nLbl = New-Label $Parent $Num $X $Y (Dpx 24) (Dpx 20) -FontSize 9.25 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.Accent
    [void]$script:AccentStepLabels.Add($nLbl)
    [void](New-Label $Parent $Title ($X + (Dpx 24)) $Y ([Math]::Max((Dpx 60), $W - (Dpx 24))) (Dpx 20) -FontSize 9.25 -Style ([Drawing.FontStyle]::Bold))
}

function New-InputBox {
    param([Windows.Forms.Control]$Parent, [int]$X, [int]$Y, [int]$W, [int]$H = 28, [single]$FontSize = 9)
    $wrap = New-Panel $Parent $X $Y $W $H $script:Theme.Input $script:Theme.Border
    $wrap.CornerRadius = 6
    [void]$script:InputWrapPanels.Add($wrap)
    $tb = New-Object Windows.Forms.TextBox
    $tb.BorderStyle = 'None'
    $tb.BackColor = $script:Theme.Input
    $tb.ForeColor = $script:Theme.Text
    $tb.Font = New-Object Drawing.Font('Microsoft YaHei UI', $FontSize)
    $tbY = [int][Math]::Max(2, [Math]::Floor(($H - $tb.PreferredHeight) / 2.0))
    $tb.Location = New-Object Drawing.Point((Dpx 8), $tbY)
    $tb.Size = New-Object Drawing.Size(([Math]::Max((Dpx 40), $W - (Dpx 16))), $tb.PreferredHeight)
    $tb.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
    $tb.Add_GotFocus({ param($s, $e) if ($s.Parent -is [CSGO2CS2App.RoundPanel]) { $s.Parent.BorderColor = [CSGO2CS2App.ThemePalette]::Accent } })
    $tb.Add_LostFocus({ param($s, $e) if ($s.Parent -is [CSGO2CS2App.RoundPanel]) { $s.Parent.BorderColor = [CSGO2CS2App.ThemePalette]::Border } })
    $wrap.Controls.Add($tb)
    [void]$script:ThemedInputs.Add($tb)
    return [pscustomobject]@{ Panel = $wrap; TextBox = $tb }
}

function New-Label {
    param(
        [Windows.Forms.Control]$Parent, [string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H = 22,
        [single]$FontSize = 9, [Drawing.FontStyle]$Style = [Drawing.FontStyle]::Regular,
        [Drawing.Color]$Color = [Drawing.Color]::Empty, [switch]$Wrap
    )
    $l = New-Object Windows.Forms.Label
    $l.Text = $Text
    $l.Location = New-Object Drawing.Point($X, $Y)
    $l.Size = New-Object Drawing.Size($W, $H)
    $l.BackColor = [Drawing.Color]::Transparent
    $l.AutoEllipsis = (-not $Wrap)
    $l.TextAlign = if ($Wrap) { [Drawing.ContentAlignment]::TopLeft } else { [Drawing.ContentAlignment]::MiddleLeft }
    $l.ForeColor = if ($Color.IsEmpty) { $script:Theme.Text } else { $Color }
    $l.Font = New-Object Drawing.Font('Microsoft YaHei UI', $FontSize, $Style)
    $Parent.Controls.Add($l)
    if ($Color.IsEmpty) { [void]$script:PrimaryTextLabels.Add($l) }
    elseif ($Color.ToArgb() -eq $script:Theme.Muted.ToArgb()) { [void]$script:MutedTextLabels.Add($l) }
    return $l
}

function New-Button {
    param([Windows.Forms.Control]$Parent, [string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H = 30, [bool]$Primary = $false)
    $b = New-Object CSGO2CS2App.GlassButton
    $b.Text = $Text
    $b.Location = New-Object Drawing.Point($X, $Y)
    $b.Size = New-Object Drawing.Size($W, $H)
    $b.Primary = $Primary
    $b.Font = New-Object Drawing.Font('Microsoft YaHei UI', 9, [Drawing.FontStyle]::Bold)
    $Parent.Controls.Add($b)
    return $b
}

function Find-Cs2ExePath {
    if ($script:Settings -and $script:Settings.PSObject.Properties['cs2ExePath'] -and
        -not [string]::IsNullOrWhiteSpace([string]$script:Settings.cs2ExePath) -and
        (Test-Path -LiteralPath ([string]$script:Settings.cs2ExePath) -PathType Leaf)) {
        return ([string]$script:Settings.cs2ExePath)
    }
    $steamPaths = New-Object System.Collections.Generic.List[string]
    foreach ($rp in @('HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam')) {
        try {
            $props = Get-ItemProperty -LiteralPath $rp -ErrorAction SilentlyContinue
            if ($null -ne $props) {
                $sp = if ($props.PSObject.Properties['SteamPath']) { [string]$props.SteamPath } elseif ($props.PSObject.Properties['InstallPath']) { [string]$props.InstallPath } else { '' }
                if (-not [string]::IsNullOrWhiteSpace($sp)) { [void]$steamPaths.Add($sp.Replace('/', '\')) }
            }
        } catch {}
    }
    $candidates = New-Object System.Collections.Generic.List[string]
    foreach ($sp in $steamPaths) {
        [void]$candidates.Add((Join-Path $sp 'steamapps\common\Counter-Strike Global Offensive\game\bin\win64\cs2.exe'))
        $vdf = Join-Path $sp 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf -PathType Leaf) {
            try {
                $txt = [IO.File]::ReadAllText($vdf, [Text.Encoding]::UTF8)
                foreach ($m in [regex]::Matches($txt, '"path"\s+"([^"]+)"')) {
                    $lib = $m.Groups[1].Value.Replace('\\', '\')
                    [void]$candidates.Add((Join-Path $lib 'steamapps\common\Counter-Strike Global Offensive\game\bin\win64\cs2.exe'))
                }
            } catch {}
        }
    }
    foreach ($drv in @('C:', 'D:', 'E:', 'F:', 'G:', 'H:')) {
        [void]$candidates.Add("$drv\Program Files (x86)\Steam\steamapps\common\Counter-Strike Global Offensive\game\bin\win64\cs2.exe")
        [void]$candidates.Add("$drv\Program Files\Steam\steamapps\common\Counter-Strike Global Offensive\game\bin\win64\cs2.exe")
        [void]$candidates.Add("$drv\Steam\steamapps\common\Counter-Strike Global Offensive\game\bin\win64\cs2.exe")
        [void]$candidates.Add("$drv\SteamLibrary\steamapps\common\Counter-Strike Global Offensive\game\bin\win64\cs2.exe")
        [void]$candidates.Add("$drv\Apps\Steam\steamapps\common\Counter-Strike Global Offensive\game\bin\win64\cs2.exe")
    }
    foreach ($c in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($c) -and (Test-Path -LiteralPath $c -PathType Leaf)) {
            return $c
        }
    }
    return ''
}

function Get-Cs2InstallRootDirectory([string]$Cs2ExePath = '') {
    $exe = if (-not [string]::IsNullOrWhiteSpace($Cs2ExePath)) { $Cs2ExePath } else { Find-Cs2ExePath }
    if ([string]::IsNullOrWhiteSpace($exe) -or -not (Test-Path -LiteralPath $exe -PathType Leaf)) {
        throw '未找到 CS2 主程序 (cs2.exe)，请先点击右上角「指定 CS2 路径…」进行选择。'
    }
    return Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $exe)))
}

function Get-Cs2GameRootDirectory([string]$Cs2ExePath = '') {
    return (Join-Path (Get-Cs2InstallRootDirectory $Cs2ExePath) 'game\csgo')
}

function Resolve-NodeExePath {
    if (-not [string]::IsNullOrWhiteSpace($NodePath) -and (Test-Path -LiteralPath $NodePath -PathType Leaf)) { return $NodePath }
    $local = Join-Path $script:Root 'node.exe'
    if (Test-Path -LiteralPath $local -PathType Leaf) { return $local }
    $cmd = Get-Command 'node.exe' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1
    if ($cmd) { return $cmd }
    return 'node'
}

function Format-CliArg([string]$Arg) {
    if ($null -eq $Arg) { return '""' }
    if ($Arg -eq '' -or $Arg -match '[\s"]') {
        $escaped = ($Arg -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1'
        return "`"$escaped`""
    }
    return $Arg
}

function Invoke-ProcessStreaming([string]$FilePath, [string[]]$ArgumentList, [int]$TimeoutSeconds = 0, [scriptblock]$OnLine = $null) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = (($ArgumentList | ForEach-Object { Format-CliArg $_ }) -join ' ')
    $psi.WorkingDirectory = $script:Root
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8

    $outLines = New-Object 'System.Collections.Generic.List[string]'
    $errLines = New-Object 'System.Collections.Generic.List[string]'
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    $reader = New-Object CSGO2CS2App.ProcessLineReader
    $reader.Attach($proc)
    $drain = {
        $item = $null
        while ($reader.Queue.TryDequeue([ref]$item)) {
            $ln = $item.Item2
            if ([string]::IsNullOrWhiteSpace($ln)) { continue }
            if ($item.Item1) {
                [void]$errLines.Add($ln)
                if ($null -ne $OnLine) { & $OnLine $ln $true }
            } else {
                [void]$outLines.Add($ln)
                if ($null -ne $OnLine) { & $OnLine $ln $false }
            }
        }
    }
    [void]$proc.Start()
    $script:RunningProcess = $proc
    $proc.BeginOutputReadLine()
    $proc.BeginErrorReadLine()
    try {
        $deadline = if ($TimeoutSeconds -gt 0) { (Get-Date).AddSeconds($TimeoutSeconds) } else { [DateTime]::MaxValue }
        while (-not $proc.WaitForExit(60)) {
            & $drain
            [Windows.Forms.Application]::DoEvents()
            if ($script:CancelRequested) {
                try { $proc.Kill() } catch {}
                throw [System.OperationCanceledException]::new('用户已取消当前转换任务。')
            }
            if ((Get-Date) -gt $deadline) {
                try { $proc.Kill() } catch {}
                throw "命令执行超时（>${TimeoutSeconds} 秒）。"
            }
        }
        $proc.WaitForExit()
        & $drain
        return [pscustomobject]@{ exitCode = $proc.ExitCode; outputLines = $outLines.ToArray(); errorLines = $errLines.ToArray() }
    } finally {
        if ($script:RunningProcess -eq $proc) { $script:RunningProcess = $null }
        $proc.Dispose()
    }
}

function Invoke-Node([string[]]$NodeArgs, [int]$TimeoutSeconds = 240, [scriptblock]$OnLine = $null) {
    $res = Invoke-ProcessStreaming (Resolve-NodeExePath) $NodeArgs $TimeoutSeconds $OnLine
    if ($res.exitCode -ne 0) {
        $msg = (@($res.errorLines) + @($res.outputLines) | Select-Object -Last 6) -join "`r`n"
        if ([string]::IsNullOrWhiteSpace($msg)) { $msg = "Node 进程失败（退出码 $($res.exitCode)）" }
        throw $msg
    }
    return ($res.outputLines -join "`r`n")
}

function Get-Cs2ReplayEnvironmentStatus([string]$Cs2ExePath = '') {
    $envScript = Join-Path $script:Root 'tools\cs2-replay-env.ps1'
    $exporter = Join-Path $script:Root 'src\export-csgo-to-dtr.js'
    $missing = New-Object System.Collections.Generic.List[string]
    if (-not (Test-Path -LiteralPath $envScript -PathType Leaf)) { [void]$missing.Add('cs2-replay-env.ps1') }
    if (-not (Test-Path -LiteralPath $exporter -PathType Leaf)) { [void]$missing.Add('export-csgo-to-dtr.js') }

    $resolvedExe = if (-not [string]::IsNullOrWhiteSpace($Cs2ExePath) -and (Test-Path -LiteralPath $Cs2ExePath -PathType Leaf)) { $Cs2ExePath } else { Find-Cs2ExePath }
    $cs2Root = ''; $cs2GameDir = ''; $gameInfoEnabled = $false
    if ([string]::IsNullOrWhiteSpace($resolvedExe) -or -not (Test-Path -LiteralPath $resolvedExe -PathType Leaf)) {
        [void]$missing.Add('CS2 主程序 (cs2.exe)')
    } else {
        $cs2Root = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $resolvedExe)))
        $cs2GameDir = Join-Path $cs2Root 'game\csgo'
        $addonsDir = Join-Path $cs2GameDir 'addons'
        if (-not (Test-Path -LiteralPath (Join-Path $addonsDir 'metamod\metaplugins.ini') -PathType Leaf)) { [void]$missing.Add('Metamod') }
        if (-not (Test-Path -LiteralPath (Join-Path $addonsDir 'counterstrikesharp\api\CounterStrikeSharp.API.dll') -PathType Leaf)) { [void]$missing.Add('CounterStrikeSharp') }
        if (-not (Test-Path -LiteralPath (Join-Path $addonsDir 'counterstrikesharp\plugins\DemoTracer\DemoTracer.dll') -PathType Leaf)) { [void]$missing.Add('DemoTracer') }
        if (-not (Test-Path -LiteralPath (Join-Path $addonsDir 'counterstrikesharp\plugins\CsgoHighlightDirector\CsgoHighlightDirector.dll') -PathType Leaf)) { [void]$missing.Add('CsgoHighlightDirector') }
        $gi = Join-Path $cs2GameDir 'gameinfo.gi'
        if (Test-Path -LiteralPath $gi -PathType Leaf) {
            try { $gameInfoEnabled = ([IO.File]::ReadAllText($gi) -match '(?im)^\s*Game\s+csgo/addons/metamod\s*$') } catch {}
        }
    }
    $cs2Running = $null -ne (Get-Process -Name 'cs2' -ErrorAction SilentlyContinue | Select-Object -First 1)
    return [pscustomobject]@{
        cs2ExePath = $resolvedExe; cs2Root = $cs2Root; cs2GameDir = $cs2GameDir
        missingComponents = @($missing.ToArray()); allReady = ($missing.Count -eq 0)
        gameInfoEnabled = $gameInfoEnabled; cs2Running = $cs2Running
    }
}

function Invoke-Cs2ReplayEnvAction([string]$Action, [hashtable]$Params = @{}, [int]$TimeoutSec = 300, [scriptblock]$OnLine = $null) {
    $envScript = Join-Path $script:Root 'tools\cs2-replay-env.ps1'
    $cs2Root = Get-Cs2InstallRootDirectory
    $psArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $envScript, '-Action', $Action, '-Cs2Root', $cs2Root)
    foreach ($k in $Params.Keys) {
        $v = $Params[$k]
        if ($v -is [switch] -or $v -is [bool]) {
            if ($v) { $psArgs += "-$k" }
        } elseif (-not [string]::IsNullOrWhiteSpace([string]$v)) {
            $psArgs += @("-$k", [string]$v)
        }
    }
    return Invoke-ProcessStreaming 'powershell.exe' $psArgs $TimeoutSec $OnLine
}

# ---- Legacy Workshop Map Catalog & Year Matching ----
function Test-Cs2MapInstalled([string]$MapName, [string]$Cs2ExePath = '') {
    $clean = if ([string]::IsNullOrWhiteSpace($MapName)) { '' } else { $MapName.Trim() }
    if ([string]::IsNullOrWhiteSpace($clean)) { return [pscustomobject]@{ mapName = ''; vpkPath = ''; exists = $false } }
    try {
        $cs2GameDir = Get-Cs2GameRootDirectory $Cs2ExePath
        if ($clean -match '^(?:workshop[:/])?(\d{6,})$') {
            $wsId = $matches[1]
            $cs2Root = Get-Cs2InstallRootDirectory $Cs2ExePath
            $steamApps = Split-Path -Parent (Split-Path -Parent $cs2Root)
            $wsDir = Join-Path $steamApps "workshop\content\730\$wsId"
            $vpk = if (Test-Path -LiteralPath $wsDir -PathType Container) {
                Get-ChildItem -LiteralPath $wsDir -Filter '*.vpk' -File -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
            } else { $null }
            return [pscustomobject]@{ mapName = "workshop:$wsId"; vpkPath = $(if ($vpk) { $vpk } else { $wsDir }); exists = [bool]$vpk }
        }
        $vpkPath = Join-Path (Join-Path $cs2GameDir 'maps') ($clean + '.vpk')
        return [pscustomobject]@{ mapName = $clean; vpkPath = $vpkPath; exists = (Test-Path -LiteralPath $vpkPath -PathType Leaf) }
    } catch {
        return [pscustomobject]@{ mapName = $clean; vpkPath = ''; exists = $false }
    }
}

function Get-Cs2WorkshopVpkMapNames([string]$WorkshopId, [string]$Cs2ExePath = '') {
    $wsId = if ($WorkshopId -match '(\d{6,})') { $matches[1] } else { '' }
    if ([string]::IsNullOrWhiteSpace($wsId)) { return @() }
    if ($script:Cs2WorkshopVpkNameCache.ContainsKey($wsId)) { return @($script:Cs2WorkshopVpkNameCache[$wsId]) }
    $names = New-Object 'System.Collections.Generic.List[string]'
    try {
        $cs2Root = Get-Cs2InstallRootDirectory $Cs2ExePath
        $steamApps = Split-Path -Parent (Split-Path -Parent $cs2Root)
        $wsDir = Join-Path $steamApps "workshop\content\730\$wsId"
        if (Test-Path -LiteralPath $wsDir -PathType Container) {
            $vpk = Get-ChildItem -LiteralPath $wsDir -Filter '*_dir.vpk' -File -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $vpk) { $vpk = Get-ChildItem -LiteralPath $wsDir -Filter '*.vpk' -File -ErrorAction SilentlyContinue | Select-Object -First 1 }
            if ($null -ne $vpk) {
                $fs = [IO.File]::OpenRead($vpk.FullName)
                try {
                    $buf = New-Object byte[] ([math]::Min(262144, [int]$fs.Length))
                    $read = $fs.Read($buf, 0, $buf.Length)
                    if ($read -ge 16 -and [BitConverter]::ToUInt32($buf, 0) -eq 0x55AA1234) {
                        $ver = [BitConverter]::ToUInt32($buf, 4); $treeSize = [BitConverter]::ToUInt32($buf, 8)
                        $pos = if ($ver -eq 2) { 28 } else { 12 }; $end = [math]::Min($read, $pos + [int]$treeSize)
                        $readCstr = { if ($pos -ge $end) { return '' }; $z = [Array]::IndexOf($buf, [byte]0, $pos, $end - $pos); if ($z -lt 0) { $pos = $end; return '' }; $s = [Text.Encoding]::UTF8.GetString($buf, $pos, $z - $pos); $pos = $z + 1; return $s }
                        while ($pos -lt $end) {
                            $ext = & $readCstr; if ([string]::IsNullOrEmpty($ext)) { break }
                            while ($pos -lt $end) {
                                $dp = & $readCstr; if ([string]::IsNullOrEmpty($dp)) { break }
                                while ($pos -lt $end) {
                                    $fn = & $readCstr; if ([string]::IsNullOrEmpty($fn)) { break }
                                    if ($ext -eq 'vpk' -and $dp -match '^maps(?:/|$)' -and $fn -notmatch '_vanity$') {
                                        if (-not $names.Contains($fn)) { [void]$names.Add($fn) }
                                    }
                                    $pos += 18
                                }
                            }
                        }
                    }
                } finally { $fs.Dispose() }
            }
        }
    } catch {}
    $script:Cs2WorkshopVpkNameCache[$wsId] = @($names.ToArray())
    return @($names.ToArray())
}

function Get-Cs2InstalledMapList([string]$Cs2ExePath = '') {
    $list = New-Object 'System.Collections.Generic.SortedSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    try {
        $cs2GameDir = Get-Cs2GameRootDirectory $Cs2ExePath
        $mapsDir = Join-Path $cs2GameDir 'maps'
        if (Test-Path -LiteralPath $mapsDir -PathType Container) {
            foreach ($f in @(Get-ChildItem -LiteralPath $mapsDir -Filter '*.vpk' -File -ErrorAction SilentlyContinue)) {
                $bn = $f.BaseName
                if ($bn -match '_vanity$|^workshop_preview_|^graphics_settings$|^lobby_mapveto$') { continue }
                [void]$list.Add($bn)
            }
        }
        $cs2Root = Get-Cs2InstallRootDirectory $Cs2ExePath
        $wsRoot = Join-Path (Split-Path -Parent (Split-Path -Parent $cs2Root)) 'workshop\content\730'
        if (Test-Path -LiteralPath $wsRoot -PathType Container) {
            foreach ($d in @(Get-ChildItem -LiteralPath $wsRoot -Directory -ErrorAction SilentlyContinue)) {
                if ($d.Name -match '^\d{6,}$' -and (Get-ChildItem -LiteralPath $d.FullName -Filter '*.vpk' -File -ErrorAction SilentlyContinue | Select-Object -First 1)) {
                    [void]$list.Add("workshop:$($d.Name)")
                }
            }
        }
    } catch {}
    return @($list)
}

function Get-CsgoDemoYearEstimate([int]$NetworkProtocol) {
    if ($NetworkProtocol -le 0) { return '' }
    if ($NetworkProtocol -lt 13400) { return '2013' }
    if ($NetworkProtocol -lt 13470) { return '2014' }
    if ($NetworkProtocol -lt 13525) { return '2015' }
    if ($NetworkProtocol -lt 13565) { return '2016' }
    if ($NetworkProtocol -lt 13625) { return '2017' }
    if ($NetworkProtocol -lt 13680) { return '2018' }
    if ($NetworkProtocol -lt 13735) { return '2019' }
    if ($NetworkProtocol -lt 13785) { return '2020' }
    if ($NetworkProtocol -lt 13830) { return '2021' }
    if ($NetworkProtocol -lt 13850) { return '2022' }
    return '2023'
}

function Get-Cs2OfficialMapYearNote([string]$OfficialMap) {
    $m = if ([string]::IsNullOrWhiteSpace($OfficialMap)) { '' } else { $OfficialMap.Trim().ToLowerInvariant() }
    switch ($m) {
        'de_dust2'    { return 'CS2 官方图 · 2021.09–现代版' }
        'de_mirage'   { return 'CS2 官方图 · 2014–现代经典版' }
        'de_nuke'     { return 'CS2 官方图 · 2018–现代改版' }
        'de_overpass' { return 'CS2 官方图 · 2015–现代布局' }
        'de_vertigo'  { return 'CS2 官方图 · 2020–现代改版' }
        'de_ancient'  { return 'CS2 官方图 · 2022.06–现代版' }
        'de_anubis'   { return 'CS2 官方图 · 2022–现代版' }
        'de_inferno'  { return 'CS2 官方重制版（与 CS:GO 差异较大）' }
        'de_train'    { return 'CS2 官方重做版（与 CS:GO 差异很大）' }
        'de_cache'    { return 'CS2 暂未实装官方 Cache' }
        'de_cbble'    { return 'CS2 暂未实装官方 Cobblestone' }
        default       { return 'CS2 官方/本地地图' }
    }
}

function New-CsgoLegacyEraEntry([string]$SourceMap, [string]$YearSpan, [string]$EraLabel, [bool]$PreferPort, [object[]]$AltSpecs) {
    $alts = New-Object System.Collections.Generic.List[object]
    foreach ($sp in @($AltSpecs)) {
        if ($null -eq $sp -or ($sp -is [string]) -or @($sp).Count -lt 3) { continue }
        [void]$alts.Add([pscustomobject]@{ target = [string]$sp[0]; year = [string]$sp[1]; title = [string]$sp[2] })
    }
    $rec = if ($alts.Count -gt 0) { $alts[0] } else { $null }
    return [pscustomobject]@{
        sourceMap = $SourceMap; yearSpan = $YearSpan; eraLabel = $EraLabel; preferPortByDefault = $PreferPort
        recommendedTarget = if ($null -ne $rec) { $rec.target } else { '' }
        recommendedYear   = if ($null -ne $rec) { $rec.year } else { '' }
        recommendedTitle  = if ($null -ne $rec) { $rec.title } else { '' }
        alternatives      = @($alts.ToArray())
    }
}

function Get-CsgoLegacyWorkshopCatalog {
    return [ordered]@{
        'de_dust2@2013-2017'    = (New-CsgoLegacyEraEntry 'de_dust2' '2013–2017' '2013–2017 老版 Dust2（旧中门/旧 B 门）' $true @(@('workshop:3152330869','2013–2017','Dust 2 (old, 2017 version)'), @('workshop:3091306033','2017','Dust 2 2017'), @('workshop:3843945811','2013','Dust 2 - 2013 (CS2 Port)')))
        'de_dust2@2018-2021'    = (New-CsgoLegacyEraEntry 'de_dust2' '2018–2021.09' '2018–2021.09 新版 Dust2（无匪家挡墙；工坊暂无此年份移植，暂用 CS2 官方图）' $false @())
        'de_dust2@2021-2023'    = (New-CsgoLegacyEraEntry 'de_dust2' '2021.09–2023' '2021.09–2023 新版 Dust2（含匪家挡墙，匹配 CS2 官方图）' $false @())
        'de_cache@2014'         = (New-CsgoLegacyEraEntry 'de_cache' '2014' '2014 早期老版 Cache' $true @(@('workshop:3374093005','2014','de cache (2014)'), @('workshop:3328271311','2015–2019','Old Cache 2017 (CS2) (port)')))
        'de_cache@2015-2019'    = (New-CsgoLegacyEraEntry 'de_cache' '2015–2019' '2015–2019 灰白经典老版 Cache' $true @(@('workshop:3328271311','2015–2019','Old Cache 2017 (CS2) (port)'), @('workshop:3374093005','2014','de cache (2014)'), @('workshop:3070596702','2019–2023','Cache (CS:GO 绿厂移植)')))
        'de_cache@2019-2023'    = (New-CsgoLegacyEraEntry 'de_cache' '2019–2023' '2019–2023 绿厂最终版 Cache' $true @(@('workshop:3070596702','2019–2023','Cache (CS:GO 绿厂移植)'), @('workshop:3418082353','2022','de_cache(2022.ver)'), @('workshop:3437809122','2025','Cache (FMPONE CS2 重制)'), @('workshop:3328271311','2015–2019','Old Cache 2017 (CS2) (port)')))
        'de_inferno@2013-2016'  = (New-CsgoLegacyEraEntry 'de_inferno' '2013–2016' '2013–2016 重制前老版 Inferno' $true @(@('workshop:3152690518','2013–2016','Inferno (old, 2016 version)'), @('workshop:3072439107','2015','Inferno 2015'), @('workshop:3277001352','2016–2023','de_inferno_go (CS:GO 末期移植)')))
        'de_inferno@2016-2023'  = (New-CsgoLegacyEraEntry 'de_inferno' '2016–2023' '2016–2023 CS:GO 新版 Inferno（与 CS2 重制版不同）' $true @(@('workshop:3277001352','2016–2023','de_inferno_go (CS:GO 末期移植)'), @('workshop:3443183369','2022','de_inferno(2022.ver)')))
        'de_cbble@2014-2015'    = (New-CsgoLegacyEraEntry 'de_cbble' '2014–2015' '2014–2015 早期比赛版 Cobblestone 古堡' $true @(@('workshop:3070212801','2015','Cobblestone 2015'), @('workshop:3329387648','2016–2018','Cobblestone 2018 (best version)'), @('workshop:3070293560','2016–2018','de_cbble (Cobblestone)')))
        'de_cbble@2016-2018'    = (New-CsgoLegacyEraEntry 'de_cbble' '2016–2018' '2016–2018 经典比赛版 Cobblestone 古堡' $true @(@('workshop:3329387648','2016–2018','Cobblestone 2018 (best version)'), @('workshop:3070293560','2016–2018','de_cbble (Cobblestone)'), @('workshop:3420944469','2018','de_cbble(2018.ver)'), @('workshop:3070212801','2015','Cobblestone 2015')))
        'de_nuke@2013-2016'     = (New-CsgoLegacyEraEntry 'de_nuke' '2013–2016.02' '2013–2016.02 重制前老版 Nuke' $true @(@('workshop:3149392523','2013–2016.02','Nuke 2016 (2016.02.17 老版)'), @('workshop:3381920316','2016–2018','de_nuke(2016.ver) 初版新核子')))
        'de_nuke@2016-2018'     = (New-CsgoLegacyEraEntry 'de_nuke' '2016.02–2018.02' '2016–2018 初版新 Nuke（外场长天桥）' $true @(@('workshop:3381920316','2016–2018','de_nuke(2016.ver) 初版新核子'), @('workshop:3149392523','2013–2016.02','Nuke 2016 (2016.02.17 老版)')))
        'de_nuke@2018-2023'     = (New-CsgoLegacyEraEntry 'de_nuke' '2018–2023' '2018–2023 后期 Nuke（匹配 CS2 官方图）' $false @())
        'de_train@2013-2014'    = (New-CsgoLegacyEraEntry 'de_train' '2013–2014' '2013–2014 初代老版 Train（默认用 2015–2023 移植版）' $true @(@('workshop:3070284539','2015–2023','de_train (CS:GO 移植版)'), @('workshop:3365528702','2015–2023','de_train_s2')))
        'de_train@2015-2023'    = (New-CsgoLegacyEraEntry 'de_train' '2015–2023' '2015–2023 CS:GO 正式版 Train（CS2 官方 Train 已重做）' $true @(@('workshop:3070284539','2015–2023','de_train (CS:GO 移植版)'), @('workshop:3365528702','2015–2023','de_train_s2')))
        'de_mirage@2013'        = (New-CsgoLegacyEraEntry 'de_mirage' '2013' '2013 早期版本 Mirage' $true @(@('workshop:3419788798','2013','de_mirage 2013 (Ported)'), @('workshop:3319687060','2014–2023','Csgo Mirage'), @('workshop:3070197052','2014–2023','de_mirage_csgo port')))
        'de_mirage@2014-2023'   = (New-CsgoLegacyEraEntry 'de_mirage' '2014–2023' '2014–2023 经典 Mirage（默认匹配 CS2 官方图）' $false @(@('workshop:3319687060','2014–2023','Csgo Mirage'), @('workshop:3070197052','2014–2023','de_mirage_csgo port'), @('workshop:3419788798','2013','de_mirage 2013 (Ported)')))
        'de_overpass@2014'      = (New-CsgoLegacyEraEntry 'de_overpass' '2014.02' '2014 初版 Overpass' $true @(@('workshop:3295162672','2014.02','de_overpass(2014.2.ver)')))
        'de_overpass@2015-2023' = (New-CsgoLegacyEraEntry 'de_overpass' '2015–2023' '2015–2023 CS:GO Overpass（暂用 CS2 官方图）' $false @())
        'de_vertigo@2013-2018'  = (New-CsgoLegacyEraEntry 'de_vertigo' '2013–2018' '2013–2018 老版 Vertigo（进比赛池前）' $true @(@('workshop:3152456438','2013–2018','Vertigo (old, 2017 version)'), @('workshop:3097916646','2017','Vertigo 2017'), @('workshop:3739627665','2019','Vertigo 2019')))
        'de_vertigo@2019'       = (New-CsgoLegacyEraEntry 'de_vertigo' '2019' '2019 初入比赛池版 Vertigo' $true @(@('workshop:3739627665','2019','Vertigo 2019'), @('workshop:3152456438','2013–2018','Vertigo (old, 2017 version)')))
        'de_vertigo@2020-2023'  = (New-CsgoLegacyEraEntry 'de_vertigo' '2020–2023' '2020–2023 后期 Vertigo（暂用 CS2 官方图）' $false @())
        'de_ancient@2021'       = (New-CsgoLegacyEraEntry 'de_ancient' '2021–2022.06' '2021 初版 Ancient（黑屋/B 点改版前）' $true @(@('workshop:3842249983','2021','Ancient - 2021 (CS2 Port)')))
        'de_ancient@2022-2023'  = (New-CsgoLegacyEraEntry 'de_ancient' '2022.06–2023' '2022.06–2023 Ancient（匹配 CS2 官方图）' $false @())
        'de_anubis@2022-2023'   = (New-CsgoLegacyEraEntry 'de_anubis' '2022–2023' '2022–2023 Anubis（匹配 CS2 官方图）' $false @())
        'de_season@2016'        = (New-CsgoLegacyEraEntry 'de_season' '2014–2016' '2014–2016 经典老图 Season' $true @(@('workshop:3073892687','2014–2016','Season (CS2) (unofficial port)'), @('workshop:3446283437','2016','de_season(2016.ver)')))
        'de_tuscan@2022'        = (New-CsgoLegacyEraEntry 'de_tuscan' '2022' '2022 经典老图 Tuscan' $true @(@('workshop:3267671493','2022','Tuscan (CS2) (unofficial port)'), @('workshop:3444952653','2022','de_tuscan(2022.ver)')))
        'de_dust@csgo'          = (New-CsgoLegacyEraEntry 'de_dust' '2012–2017' '2012–2017 老图 Dust' $true @(@('workshop:3070595459','2012–2017','Dust (CS:GO Port)')))
        'de_aztec@csgo'         = (New-CsgoLegacyEraEntry 'de_aztec' '2012–2017' '2012–2017 老图 Aztec' $true @(@('workshop:3070960099','2012–2017','Aztec (CS:GO Port)')))
        'de_canals@2022'        = (New-CsgoLegacyEraEntry 'de_canals' '2017–2022' '2017–2022 老图 Canals' $true @(@('workshop:3070598534','2017–2022','Canals (CS:GO Port)'), @('workshop:3565666226','2022','de_canals(2022.ver)')))
        'de_subzero@2019'       = (New-CsgoLegacyEraEntry 'de_subzero' '2019' '2019 大行动老图 Subzero' $true @(@('workshop:3463123190','2019','de_subzero(2019.ver)')))
    }
}

function Get-CsgoDemoMapEraInfo([string]$SourceMap, [int]$NetworkProtocol = 0) {
    $defMap = if ([string]::IsNullOrWhiteSpace($SourceMap)) { 'de_dust2' } else { $SourceMap.Trim().ToLowerInvariant() }
    if ($defMap -eq 'de_cobblestone') { $defMap = 'de_cbble' }
    $cat = Get-CsgoLegacyWorkshopCatalog
    $demoYear = Get-CsgoDemoYearEstimate $NetworkProtocol
    $officialNote = Get-Cs2OfficialMapYearNote $defMap
    $eraKey = $defMap
    $eraLabel = if ($demoYear) { "约 $demoYear 年 · CS:GO 原图 (net=$NetworkProtocol)" } elseif ($NetworkProtocol -gt 0) { "CS:GO 原图 (net=$NetworkProtocol)" } else { 'CS:GO 原图' }

    switch ($defMap) {
        'de_dust2'   { $eraKey = if ($NetworkProtocol -gt 0 -and $NetworkProtocol -lt 13610) { 'de_dust2@2013-2017' } elseif ($NetworkProtocol -ge 13610 -and $NetworkProtocol -lt 13805) { 'de_dust2@2018-2021' } else { 'de_dust2@2021-2023' } }
        'de_cache'   { $eraKey = if ($NetworkProtocol -gt 0 -and $NetworkProtocol -lt 13460) { 'de_cache@2014' } elseif ($NetworkProtocol -gt 0 -and $NetworkProtocol -lt 13720) { 'de_cache@2015-2019' } else { 'de_cache@2019-2023' } }
        'de_inferno' { $eraKey = if ($NetworkProtocol -gt 0 -and $NetworkProtocol -lt 13555) { 'de_inferno@2013-2016' } else { 'de_inferno@2016-2023' } }
        'de_cbble'   { $eraKey = if ($NetworkProtocol -gt 0 -and $NetworkProtocol -lt 13520) { 'de_cbble@2014-2015' } else { 'de_cbble@2016-2018' } }
        'de_nuke'    { $eraKey = if ($NetworkProtocol -gt 0 -and $NetworkProtocol -lt 13525) { 'de_nuke@2013-2016' } elseif ($NetworkProtocol -ge 13525 -and $NetworkProtocol -lt 13625) { 'de_nuke@2016-2018' } else { 'de_nuke@2018-2023' } }
        'de_train'   { $eraKey = if ($NetworkProtocol -gt 0 -and $NetworkProtocol -lt 13460) { 'de_train@2013-2014' } else { 'de_train@2015-2023' } }
        'de_mirage'  { $eraKey = if ($NetworkProtocol -gt 0 -and $NetworkProtocol -lt 13350) { 'de_mirage@2013' } else { 'de_mirage@2014-2023' } }
        'de_overpass'{ $eraKey = if ($NetworkProtocol -gt 0 -and $NetworkProtocol -lt 13470) { 'de_overpass@2014' } else { 'de_overpass@2015-2023' } }
        'de_vertigo' { $eraKey = if ($NetworkProtocol -gt 0 -and $NetworkProtocol -lt 13685) { 'de_vertigo@2013-2018' } elseif ($NetworkProtocol -ge 13685 -and $NetworkProtocol -lt 13740) { 'de_vertigo@2019' } else { 'de_vertigo@2020-2023' } }
        'de_ancient' { $eraKey = if ($NetworkProtocol -gt 0 -and $NetworkProtocol -lt 13835) { 'de_ancient@2021' } else { 'de_ancient@2022-2023' } }
        'de_anubis'  { $eraKey = 'de_anubis@2022-2023' }
        'de_season'  { $eraKey = 'de_season@2016' }
        'de_tuscan'  { $eraKey = 'de_tuscan@2022' }
        'de_dust'    { $eraKey = 'de_dust@csgo' }
        'de_aztec'   { $eraKey = 'de_aztec@csgo' }
        'de_canals'  { $eraKey = 'de_canals@2022' }
        'de_subzero' { $eraKey = 'de_subzero@2019' }
    }

    $allSourceAlts = New-Object System.Collections.Generic.List[object]
    $seenAltTargets = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($catEntry in $cat.Values) {
        if ([string]::Equals([string]$catEntry.sourceMap, $defMap, [StringComparison]::OrdinalIgnoreCase)) {
            foreach ($alt in @($catEntry.alternatives)) {
                if ($null -ne $alt -and -not [string]::IsNullOrWhiteSpace([string]$alt.target) -and $seenAltTargets.Add([string]$alt.target)) {
                    [void]$allSourceAlts.Add($alt)
                }
            }
        }
    }

    if ($cat.Contains($eraKey)) {
        $entry = $cat[$eraKey]
        $prefix = if ($demoYear) { "约 $demoYear 年 · " } else { '' }
        $lbl = "${prefix}$($entry.eraLabel)"
        $preferPort = [bool]$entry.preferPortByDefault
        $recTarget = [string]$entry.recommendedTarget
        $defTarget = if ($preferPort -and -not [string]::IsNullOrWhiteSpace($recTarget)) { $recTarget } else { $defMap }
        return [pscustomobject]@{
            sourceMap = $defMap; demoYear = $demoYear; eraKey = $eraKey; eraLabel = $lbl
            officialMapNote = $officialNote; preferPortByDefault = $preferPort
            defaultTarget = $defTarget; recommendedTarget = $recTarget
            recommendedTitle = [string]$entry.recommendedTitle; recommendedYear = [string]$entry.recommendedYear
            alternatives = @($entry.alternatives); allSourceMapAlternatives = @($allSourceAlts.ToArray())
        }
    }
    return [pscustomobject]@{
        sourceMap = $defMap; demoYear = $demoYear; eraKey = $eraKey; eraLabel = $eraLabel
        officialMapNote = $officialNote; preferPortByDefault = $false
        defaultTarget = $defMap; recommendedTarget = ''; recommendedTitle = ''; recommendedYear = ''
        alternatives = @(); allSourceMapAlternatives = @($allSourceAlts.ToArray())
    }
}

function Get-Cs2WorkshopCatalogEntry([string]$WorkshopTarget) {
    if ($WorkshopTarget -match '^(?:workshop[:/])?(\d{6,})$') {
        $norm = "workshop:$($matches[1])"
        foreach ($entry in (Get-CsgoLegacyWorkshopCatalog).Values) {
            foreach ($alt in @($entry.alternatives)) {
                if ([string]::Equals([string]$alt.target, $norm, [StringComparison]::OrdinalIgnoreCase)) {
                    return [pscustomobject]@{ norm = $norm; wsId = $matches[1]; year = [string]$alt.year; title = [string]$alt.title; sourceMap = [string]$entry.sourceMap }
                }
            }
        }
        return [pscustomobject]@{ norm = $norm; wsId = $matches[1]; year = ''; title = ''; sourceMap = '' }
    }
    return $null
}

function Get-Cs2MapDisplayLabel([string]$MapToken, [string]$SourceMap = '', [string]$Cs2ExePath = '') {
    $tok = if ([string]::IsNullOrWhiteSpace($MapToken)) { '' } else { $MapToken.Trim() }
    if ([string]::IsNullOrWhiteSpace($tok)) { return '' }
    $wsMeta = Get-Cs2WorkshopCatalogEntry $tok
    if ($null -ne $wsMeta) {
        $chk = Test-Cs2MapInstalled $wsMeta.norm $Cs2ExePath
        $instTag = if ($chk.exists) { '已安装' } else { '未下载' }
        if ($wsMeta.title) {
            $yr = if ($wsMeta.year) { "[$($wsMeta.year)] " } else { '' }
            return "${yr}$($wsMeta.title) ($($wsMeta.norm)) [$instTag]"
        }
        $vpkNames = @(Get-Cs2WorkshopVpkMapNames $wsMeta.wsId $Cs2ExePath)
        if ($vpkNames.Count -gt 0) { return "$($wsMeta.norm) · [$($vpkNames -join ', ')] [$instTag]" }
        return "$($wsMeta.norm) [$instTag]"
    }
    return "$tok · [$(Get-Cs2OfficialMapYearNote $tok)]"
}

function Get-Cs2MapShortLabel([string]$MapToken, [string]$SourceMap = '') {
    $tok = if ([string]::IsNullOrWhiteSpace($MapToken)) { '' } else { $MapToken.Trim() }
    if ([string]::IsNullOrWhiteSpace($tok)) { return '' }
    $wsMeta = Get-Cs2WorkshopCatalogEntry $tok
    if ($null -ne $wsMeta) {
        if ($wsMeta.title) {
            $yr = if ($wsMeta.year) { "[$($wsMeta.year)] " } else { '' }
            return "${yr}$($wsMeta.title)"
        }
        return $wsMeta.norm
    }
    return "$tok (CS2 官方图)"
}

function Resolve-Cs2MissingMapActionContext([string]$TargetMap, [string]$SourceMap, [object]$EraInfo = $null) {
    $eff = if ([string]::IsNullOrWhiteSpace($TargetMap)) { '' } else { $TargetMap.Trim() }
    $src = if ([string]::IsNullOrWhiteSpace($SourceMap)) { '' } else { $SourceMap.Trim() }
    $chk = Test-Cs2MapInstalled $eff
    $wsId = ''; $wsUrl = ''; $isSearchUrl = $false
    if ($eff -match '^(?:workshop[:/])?(\d{6,})$') {
        $wsId = $matches[1]; $wsUrl = "https://steamcommunity.com/sharedfiles/filedetails/?id=$wsId"
    } elseif ($null -ne $EraInfo -and $EraInfo.PSObject.Properties['recommendedTarget'] -and ([string]$EraInfo.recommendedTarget -match '^workshop:(\d{6,})$')) {
        $wsId = $matches[1]; $wsUrl = "https://steamcommunity.com/sharedfiles/filedetails/?id=$wsId"
    } elseif (-not [string]::IsNullOrWhiteSpace($src) -and $src -notmatch '^(?:workshop[:/])?\d{6,}$') {
        $wsUrl = "https://steamcommunity.com/workshop/browse/?appid=730&searchtext=$([Uri]::EscapeDataString($src))"
        $isSearchUrl = $true
    } else {
        $wsUrl = 'https://steamcommunity.com/app/730/workshop/'
        $isSearchUrl = $true
    }
    $officialMap = if (-not [string]::IsNullOrWhiteSpace($src) -and $src -notmatch '^(?:workshop[:/])?\d{6,}$') { $src } else { '' }
    $officialExists = (-not [string]::IsNullOrWhiteSpace($officialMap)) -and (Test-Cs2MapInstalled $officialMap).exists
    $officialNote = if ($officialExists) { Get-Cs2OfficialMapYearNote $officialMap } else { '' }
    return [pscustomobject]@{
        targetMap = $eff; sourceMap = $src
        targetDisplay = if ($eff) { Get-Cs2MapDisplayLabel $eff $src } else { $src }
        targetShort   = if ($eff) { Get-Cs2MapShortLabel $eff $src } else { $src }
        exists = [bool]$chk.exists; vpkPath = [string]$chk.vpkPath
        eraLabel = if ($null -ne $EraInfo -and $EraInfo.PSObject.Properties['eraLabel']) { [string]$EraInfo.eraLabel } else { '' }
        wsId = $wsId; workshopUrl = $wsUrl; isSearchUrl = $isSearchUrl
        officialMap = $officialMap; officialExists = $officialExists; officialNote = $officialNote
    }
}

function Show-Cs2MissingMapWarningDialog([object]$MissingContext, [Windows.Forms.IWin32Window]$Owner = $null, [scriptblock]$ValidationHook = $null) {
    if ($null -eq $MissingContext) { return [pscustomobject]@{ action = 'cancel'; openedUrl = '' } }
    $dlg = New-Object Windows.Forms.Form
    $dlg.Text = '警告：本地缺少目标 CS2 地图'
    if ($null -ne $script:AppIcon) { $dlg.Icon = $script:AppIcon }
    $dlg.FormBorderStyle = [Windows.Forms.FormBorderStyle]::FixedDialog
    $dlg.StartPosition = [Windows.Forms.FormStartPosition]::CenterParent
    $dlg.ClientSize = New-Object Drawing.Size((Dpx 580), (Dpx 266))
    $dlg.MinimizeBox = $false; $dlg.MaximizeBox = $false; $dlg.ShowInTaskbar = $false
    $dlg.BackColor = $script:Theme.Background; $dlg.ForeColor = $script:Theme.Text

    $warnCard = New-Panel $dlg (Dpx 18) (Dpx 16) (Dpx 544) (Dpx 174) $script:Theme.DangerBg $script:Theme.DangerBorder
    [void](New-Panel $warnCard (Dpx 10) (Dpx 14) (Dpx 4) (Dpx 146) $script:Theme.DangerDot $script:Theme.DangerDot)

    $lblHead = New-Label $warnCard '⚠ 本地未安装目标地图，无法直接加载' (Dpx 24) (Dpx 12) (Dpx 506) (Dpx 24) -FontSize 10.5 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.DangerFg
    [void](New-Label $warnCard "目标地图：$($MissingContext.targetDisplay)" (Dpx 24) (Dpx 42) (Dpx 506) (Dpx 22) -FontSize 9.25 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.Text)
    $opt2 = if ($MissingContext.officialExists) {
        "2) 点击「使用 CS2 官方图 ($($MissingContext.officialMap)) 直接转换」，跳过工坊下载立即导出 CS2 DEMO。"
    } elseif (-not [string]::IsNullOrWhiteSpace($MissingContext.officialMap)) {
        "2) 本地无 CS2 官方 $($MissingContext.officialMap) 可用，如需导出请先前往 Steam 创意工坊订阅并下载。"
    } else { '2) 暂无可用 CS2 官方兜底图，请前往 Steam 创意工坊下载该地图。' }
    $bodyTxt = "CS2 本地尚未找到该地图 .vpk 文件，无法启动录制转换。您可以：`r`n`r`n1) 点击下方按钮直接前往 Steam 创意工坊订阅下载（完成后点刷新或重新导出）；`r`n$opt2"
    $lblBody = New-Label $warnCard $bodyTxt (Dpx 24) (Dpx 70) (Dpx 506) (Dpx 94) -FontSize 8.75 -Color $script:Theme.Text -Wrap

    $btnWs = New-Button $dlg $(if ($MissingContext.isSearchUrl) { '去创意工坊搜索地图 ↗' } else { '前往下载创意工坊地图 ↗' }) (Dpx 18) (Dpx 208) (Dpx 212) (Dpx 36) $true
    $offTxt = if ($MissingContext.officialExists) { "使用 CS2 官方图 ($($MissingContext.officialMap)) 直接转换" } elseif ($MissingContext.officialMap) { "CS2 无官方 $($MissingContext.officialMap)" } else { '无可用 CS2 官方图' }
    $btnOff = New-Button $dlg $offTxt (Dpx 240) (Dpx 208) (Dpx 224) (Dpx 36) $false
    $btnOff.Enabled = [bool]$MissingContext.officialExists
    $btnCan = New-Button $dlg '取消' (Dpx 474) (Dpx 208) (Dpx 88) (Dpx 36) $false
    $btnCan.DialogResult = [Windows.Forms.DialogResult]::Cancel

    $st = [pscustomobject]@{ Action = 'cancel'; OpenedUrl = '' }
    $btnWs.Add_Click({
        $st.Action = 'workshop'; $st.OpenedUrl = [string]$MissingContext.workshopUrl
        if (-not $ValidateUi -and -not [string]::IsNullOrWhiteSpace($st.OpenedUrl)) {
            try { Start-Process $st.OpenedUrl } catch {}
        }
        $dlg.DialogResult = [Windows.Forms.DialogResult]::OK; $dlg.Close()
    })
    $btnOff.Add_Click({
        if ($MissingContext.officialExists) {
            $st.Action = 'official'; $dlg.DialogResult = [Windows.Forms.DialogResult]::OK; $dlg.Close()
        }
    })
    $dlg.AcceptButton = $btnWs; $dlg.CancelButton = $btnCan
    $dlg.Add_Shown({
        [CSGO2CS2App.WindowGlass]::Apply($dlg.Handle, ($script:ThemeMode -eq 'dark'))
        if ($null -ne $ValidationHook) { & $ValidationHook $dlg $lblHead $lblBody $btnWs $btnOff $btnCan }
    })
    $parentWin = if ($null -ne $Owner) { $Owner } else { $form }
    [void]$dlg.ShowDialog($parentWin)
    $dlg.Dispose()
    return [pscustomobject]@{ action = $st.Action; openedUrl = $st.OpenedUrl }
}

# ---- Pure .NET GDI+ Avatar Pipeline (Zero FFmpeg Dependency) ----
function Get-Cs2TeamLogoLibraryDirectory {
    $dir = Join-Path $script:Root 'tools\cs2-replay-cache\avatars\team-logos'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    return $dir
}

function Get-Cs2AvatarsDirectory([string]$SourceDemoPath = '', [switch]$EnsureExists) {
    $demoRef = if (-not [string]::IsNullOrWhiteSpace($SourceDemoPath)) { $SourceDemoPath.Trim() }
        elseif ($null -ne $txtDemo -and -not [string]::IsNullOrWhiteSpace($txtDemo.Text)) { $txtDemo.Text.Trim() }
        elseif ($script:Parsed -and -not [string]::IsNullOrWhiteSpace([string]$script:Parsed.demoName)) { [string]$script:Parsed.demoName }
        else { 'default' }
    if (Test-Path -LiteralPath $demoRef -PathType Leaf) { try { $demoRef = (Resolve-Path -LiteralPath $demoRef).Path } catch {} }
    $rawStem = [IO.Path]::GetFileNameWithoutExtension($demoRef)
    $prefix = ($rawStem -replace '[^a-zA-Z0-9._-]', '_').Trim('_')
    if ($prefix.Length -gt 36) { $prefix = $prefix.Substring(0, 36).Trim('_') }
    if ([string]::IsNullOrWhiteSpace($prefix)) { $prefix = 'demo' }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hashBytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($demoRef.ToLowerInvariant()))
        $hash8 = [BitConverter]::ToString($hashBytes).Replace('-', '').ToLowerInvariant().Substring(0, 8)
    } finally { $sha.Dispose() }
    $dir = Join-Path $script:Root ("tools\cs2-replay-cache\avatars\by-demo\${prefix}_${hash8}")
    if ($EnsureExists) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    return $dir
}

function Get-CsgoToCs2AvatarSummary([string]$SourceDemoPath = '') {
    $avatarsDir = Get-Cs2AvatarsDirectory $SourceDemoPath
    $players = if ($script:Parsed) { @($script:Parsed.players | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace([string]$_.steam64Id) }) } else { @() }
    $matched = 0
    if (Test-Path -LiteralPath $avatarsDir -PathType Container) {
        foreach ($p in $players) {
            $png = Join-Path $avatarsDir ("$([string]$p.steam64Id).png")
            if ((Test-Path -LiteralPath $png -PathType Leaf) -and (Get-Item -LiteralPath $png).Length -le 16384) { $matched++ }
        }
    }
    return [pscustomobject]@{ total = $players.Count; matched = $matched; dir = $avatarsDir }
}

function Convert-ImageToCs2AvatarPng([string]$SourceImagePath, [string]$DestPngPath) {
    if (-not (Test-Path -LiteralPath $SourceImagePath -PathType Leaf)) {
        throw "找不到选择的图片文件：$SourceImagePath"
    }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $DestPngPath) | Out-Null
    $bmp = $null
    try {
        $bmp = New-Object Drawing.Bitmap($SourceImagePath)
    } catch {
        $ff = Get-Command 'ffmpeg.exe' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1
        if ($ff) {
            $tmpPng = Join-Path ([IO.Path]::GetTempPath()) ('cs2av_conv_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.png')
            try {
                & $ff -y -loglevel error -i $SourceImagePath -frames:v 1 $tmpPng | Out-Null
                if ((Test-Path -LiteralPath $tmpPng -PathType Leaf)) { $bmp = New-Object Drawing.Bitmap($tmpPng) }
            } finally { Remove-Item -LiteralPath $tmpPng -Force -ErrorAction SilentlyContinue }
        }
        if ($null -eq $bmp) { throw "不支持的图片格式（请使用 PNG / JPG / BMP）：$SourceImagePath" }
    }
    try {
        $w = [int]$bmp.Width; $h = [int]$bmp.Height
        if ($w -le 0 -or $h -le 0) { throw '图片尺寸无效。' }
        $hasAlpha = $false
        if ([Drawing.Image]::IsAlphaPixelFormat($bmp.PixelFormat)) {
            for ($gx = 0; $gx -lt 8 -and -not $hasAlpha; $gx++) {
                for ($gy = 0; $gy -lt 8; $gy++) {
                    $sx = [math]::Min($w - 1, [int](($gx + 0.5) * $w / 8.0))
                    $sy = [math]::Min($h - 1, [int](($gy + 0.5) * $h / 8.0))
                    if ($bmp.GetPixel($sx, $sy).A -lt 250) { $hasAlpha = $true; break }
                }
            }
        }
        $rawBytes = [IO.File]::ReadAllBytes($SourceImagePath)
        if ((-not $hasAlpha) -and ($w -eq $h) -and $rawBytes.Length -gt 8 -and $rawBytes.Length -le 16384 -and
            $rawBytes[0] -eq 0x89 -and $rawBytes[1] -eq 0x50 -and $rawBytes[2] -eq 0x4E -and $rawBytes[3] -eq 0x47) {
            [IO.File]::WriteAllBytes($DestPngPath, $rawBytes)
            return $DestPngPath
        }
        foreach ($canvasSz in @(64, 48, 36, 32)) {
            $outBmp = New-Object Drawing.Bitmap($canvasSz, $canvasSz, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
            $g = [Drawing.Graphics]::FromImage($outBmp)
            try {
                $g.Clear([Drawing.Color]::Black)
                $g.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::HighQuality
                $g.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
                if ($hasAlpha) {
                    $maxInner = [int][math]::Round($canvasSz * 0.84)
                    $scale = [math]::Min($maxInner / [double]$w, $maxInner / [double]$h)
                    $dw = [math]::Max(1, [int][math]::Round($w * $scale))
                    $dh = [math]::Max(1, [int][math]::Round($h * $scale))
                    $dx = [int](($canvasSz - $dw) / 2); $dy = [int](($canvasSz - $dh) / 2)
                    $g.DrawImage($bmp, (New-Object Drawing.Rectangle($dx, $dy, $dw, $dh)), (New-Object Drawing.Rectangle(0, 0, $w, $h)), [Drawing.GraphicsUnit]::Pixel)
                } else {
                    $side = [math]::Min($w, $h)
                    $sx = [int](($w - $side) / 2); $sy = [int](($h - $side) / 2)
                    $g.DrawImage($bmp, (New-Object Drawing.Rectangle(0, 0, $canvasSz, $canvasSz)), (New-Object Drawing.Rectangle($sx, $sy, $side, $side)), [Drawing.GraphicsUnit]::Pixel)
                }
            } finally { $g.Dispose() }
            $ms = New-Object IO.MemoryStream
            try {
                $outBmp.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
                $pngBytes = $ms.ToArray()
                if ($pngBytes.Length -gt 8 -and $pngBytes.Length -le 16384) {
                    [IO.File]::WriteAllBytes($DestPngPath, $pngBytes)
                    return $DestPngPath
                }
            } finally { $ms.Dispose(); $outBmp.Dispose() }
        }
        throw "无法将图片压缩至 <= 16 KiB PNG：$SourceImagePath"
    } finally { $bmp.Dispose() }
}

function Show-AvatarManagerDialog([Windows.Forms.IWin32Window]$Owner = $null, [scriptblock]$ValidationHook = $null) {
    if (-not $script:Parsed) { return }
    $avatarsDir = Get-Cs2AvatarsDirectory
    $logoLibDir = Get-Cs2TeamLogoLibraryDirectory
    $players = @($script:Parsed.players | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace([string]$_.steam64Id) } |
        Sort-Object { if ([int]$_.teamNumber -eq 3) { 0 } elseif ([int]$_.teamNumber -eq 2) { 1 } else { 2 } }, name)

    $dlg = New-Object Windows.Forms.Form
    $dlg.Text = '历史头像快捷管理'
    if ($null -ne $script:AppIcon) { $dlg.Icon = $script:AppIcon }
    $dlg.StartPosition = [Windows.Forms.FormStartPosition]::CenterParent
    $dlg.ClientSize = New-Object Drawing.Size((Dpx 680), (Dpx 536))
    $dlg.MinimumSize = New-Object Drawing.Size((Dpx 600), (Dpx 460))
    $dlg.MinimizeBox = $false; $dlg.MaximizeBox = $false; $dlg.ShowInTaskbar = $false
    $dlg.BackColor = $script:Theme.Background; $dlg.ForeColor = $script:Theme.Text

    $lblHint = New-Label $dlg '仅对当前 DEM 生效（切换 Demo 默认恢复原头像）；支持 PNG/JPG/BMP，透明队标自动纯黑垫底：' (Dpx 18) (Dpx 12) (Dpx 644) (Dpx 20) -FontSize 8.75 -Color $script:Theme.Muted
    $lblHint.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right

    $libBar = New-Panel $dlg (Dpx 18) (Dpx 38) (Dpx 644) (Dpx 38)
    $libBar.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
    [void](New-Label $libBar '队标库：' (Dpx 10) (Dpx 9) (Dpx 54) (Dpx 20) -FontSize 8.75 -Color $script:Theme.Muted)
    $cmbLogoLib = New-Object CSGO2CS2App.ModernComboBox
    $cmbLogoLib.Location = New-Object Drawing.Point((Dpx 68), (Dpx 5))
    $cmbLogoLib.Size = New-Object Drawing.Size((Dpx 244), (Dpx 28))
    $cmbLogoLib.Font = New-Object Drawing.Font('Microsoft YaHei UI', 9)
    $cmbLogoLib.BackColor = $script:Theme.Input; $cmbLogoLib.ForeColor = $script:Theme.Text
    $cmbLogoLib.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
    $libBar.Controls.Add($cmbLogoLib)

    $btnLibCt = New-Button $libBar '套用 CT' (Dpx 322) (Dpx 5) (Dpx 94) (Dpx 28)
    $btnLibT  = New-Button $libBar '套用 T'  (Dpx 424) (Dpx 5) (Dpx 94) (Dpx 28)
    $btnLibAdd = New-Button $libBar '导入到库…' (Dpx 526) (Dpx 5) (Dpx 106) (Dpx 28)
    foreach ($lb in @($btnLibCt, $btnLibT, $btnLibAdd)) { $lb.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right }

    $libLogoPaths = New-Object System.Collections.Generic.List[string]
    $refreshLogoLib = {
        param([string]$SelName = '')
        $prev = if ($SelName) { $SelName } elseif ($cmbLogoLib.SelectedIndex -ge 0 -and $libLogoPaths.Count -gt $cmbLogoLib.SelectedIndex) { [IO.Path]::GetFileNameWithoutExtension($libLogoPaths[$cmbLogoLib.SelectedIndex]) } else { '' }
        $cmbLogoLib.Items.Clear(); $libLogoPaths.Clear()
        foreach ($lf in @(Get-ChildItem -LiteralPath $logoLibDir -Filter '*.png' -File -ErrorAction SilentlyContinue | Where-Object { $_.Length -gt 8 -and $_.Length -le 16384 } | Sort-Object Name)) {
            [void]$libLogoPaths.Add($lf.FullName); [void]$cmbLogoLib.Items.Add($lf.BaseName)
        }
        if ($cmbLogoLib.Items.Count -eq 0) {
            [void]$cmbLogoLib.Items.Add('（暂无队标，请点右侧导入到库）')
            $cmbLogoLib.SelectedIndex = 0; $btnLibCt.Enabled = $false; $btnLibT.Enabled = $false
        } else {
            $pick = 0
            for ($li = 0; $li -lt $cmbLogoLib.Items.Count; $li++) { if ([string]::Equals([string]$cmbLogoLib.Items[$li], $prev, [StringComparison]::OrdinalIgnoreCase)) { $pick = $li; break } }
            $cmbLogoLib.SelectedIndex = $pick; $btnLibCt.Enabled = $true; $btnLibT.Enabled = $true
        }
    }
    & $refreshLogoLib

    $gridCard = New-Panel $dlg (Dpx 18) (Dpx 84) (Dpx 644) (Dpx 388)
    $gridCard.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
    $gridAv = New-Object Windows.Forms.DataGridView
    $gridAv.Dock = 'Fill'; $gridAv.ReadOnly = $true; $gridAv.AllowUserToAddRows = $false; $gridAv.AllowUserToDeleteRows = $false
    $gridAv.RowHeadersVisible = $false; $gridAv.MultiSelect = $false; $gridAv.SelectionMode = 'FullRowSelect'
    $gridAv.AutoSizeColumnsMode = 'Fill'; $gridAv.BorderStyle = 'None'
    $gridAv.BackgroundColor = $script:Theme.Card; $gridAv.GridColor = $script:Theme.GridLine
    $gridAv.EnableHeadersVisualStyles = $false
    $gridAv.ColumnHeadersDefaultCellStyle.BackColor = $script:Theme.Header
    $gridAv.ColumnHeadersDefaultCellStyle.ForeColor = $script:Theme.Text
    $gridAv.DefaultCellStyle.BackColor = $script:Theme.Card
    $gridAv.DefaultCellStyle.ForeColor = $script:Theme.Text
    $gridAv.DefaultCellStyle.SelectionBackColor = [CSGO2CS2App.ThemePalette]::Selection
    $gridAv.DefaultCellStyle.SelectionForeColor = $script:Theme.Text
    $gridAv.ColumnHeadersHeight = Dpx 34; $gridAv.RowTemplate.Height = Dpx 32
    [void]$gridAv.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'player'; HeaderText = '选手'; FillWeight = 28 }))
    [void]$gridAv.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'side'; HeaderText = '阵营'; FillWeight = 12 }))
    [void]$gridAv.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'steam64'; HeaderText = 'Steam64'; FillWeight = 32 }))
    [void]$gridAv.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'status'; HeaderText = '头像状态'; FillWeight = 28 }))
    $gridCard.Controls.Add($gridAv)

    $refreshRows = {
        $prevIdx = if ($gridAv.CurrentRow) { $gridAv.CurrentRow.Index } else { 0 }
        $gridAv.Rows.Clear()
        foreach ($p in $players) {
            $sid = [string]$p.steam64Id
            $side = if ([int]$p.teamNumber -eq 3) { 'CT' } elseif ([int]$p.teamNumber -eq 2) { 'T' } else { '-' }
            $avPath = Join-Path $avatarsDir "$sid.png"
            $st = if (Test-Path -LiteralPath $avPath -PathType Leaf) { $sz = [int](Get-Item -LiteralPath $avPath).Length; if ($sz -le 16384) { "已配置 (${sz} B)" } else { "超限 ($sz B)" } } else { '未配置' }
            $rIdx = $gridAv.Rows.Add([string]$p.name, $side, $sid, $st)
            $gridAv.Rows[$rIdx].Tag = $p
        }
        if ($gridAv.Rows.Count -gt 0) { $gridAv.Rows[[math]::Max(0, [math]::Min($prevIdx, $gridAv.Rows.Count - 1))].Selected = $true }
    }
    & $refreshRows

    $btnImport = New-Button $dlg '导入选中头像…' (Dpx 18) (Dpx 488) (Dpx 128) (Dpx 32)
    $btnCt     = New-Button $dlg '批量套用 CT…' (Dpx 154) (Dpx 488) (Dpx 116) (Dpx 32)
    $btnT      = New-Button $dlg '批量套用 T…'  (Dpx 278) (Dpx 488) (Dpx 114) (Dpx 32)
    $btnClr    = New-Button $dlg '清除选中'      (Dpx 404) (Dpx 488) (Dpx 84)  (Dpx 32)
    $btnDir    = New-Button $dlg '打开目录'      (Dpx 496) (Dpx 488) (Dpx 78)  (Dpx 32)
    $btnClose  = New-Button $dlg '完成'          (Dpx 588) (Dpx 488) (Dpx 74)  (Dpx 32) $true
    foreach ($b in @($btnImport, $btnCt, $btnT, $btnClr, $btnDir)) { $b.Anchor = [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left }
    $btnClose.Anchor = [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Right
    $btnClose.DialogResult = [Windows.Forms.DialogResult]::OK

    $applyTeamBytes = {
        param([int]$TeamNum, [string]$Label, [byte[]]$Bytes)
        $targets = @($players | Where-Object { [int]$_.teamNumber -eq $TeamNum })
        if ($targets.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show("未识别到 $Label 阵营选手。", '提示') | Out-Null; return }
        New-Item -ItemType Directory -Force -Path $avatarsDir | Out-Null
        foreach ($tp in $targets) { [IO.File]::WriteAllBytes((Join-Path $avatarsDir "$([string]$tp.steam64Id).png"), $Bytes) }
        & $refreshRows
    }
    $btnLibCt.Add_Click({ if ($cmbLogoLib.SelectedIndex -ge 0 -and $cmbLogoLib.SelectedIndex -lt $libLogoPaths.Count) { & $applyTeamBytes 3 'CT' ([IO.File]::ReadAllBytes($libLogoPaths[$cmbLogoLib.SelectedIndex])) } })
    $btnLibT.Add_Click({ if ($cmbLogoLib.SelectedIndex -ge 0 -and $cmbLogoLib.SelectedIndex -lt $libLogoPaths.Count) { & $applyTeamBytes 2 'T' ([IO.File]::ReadAllBytes($libLogoPaths[$cmbLogoLib.SelectedIndex])) } })
    $btnLibAdd.Add_Click({
        $ofd = New-Object Windows.Forms.OpenFileDialog; $ofd.Filter = '图片文件|*.png;*.jpg;*.jpeg;*.bmp|所有文件|*.*'
        if ($ofd.ShowDialog($dlg) -ne [Windows.Forms.DialogResult]::OK) { return }
        try {
            $safe = ([IO.Path]::GetFileNameWithoutExtension($ofd.FileName) -replace '[\\/:*?"<>|]', '_').Trim()
            if ([string]::IsNullOrWhiteSpace($safe)) { $safe = 'Team_' + (Get-Date -Format 'HHmmss') }
            [void](Convert-ImageToCs2AvatarPng $ofd.FileName (Join-Path $logoLibDir "$safe.png"))
            & $refreshLogoLib $safe
        } catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '导入失败') | Out-Null }
    })
    $btnImport.Add_Click({
        if ($gridAv.SelectedRows.Count -eq 0) { return }
        $p = $gridAv.SelectedRows[0].Tag
        $ofd = New-Object Windows.Forms.OpenFileDialog; $ofd.Filter = '图片文件|*.png;*.jpg;*.jpeg;*.bmp|所有文件|*.*'
        if ($ofd.ShowDialog($dlg) -ne [Windows.Forms.DialogResult]::OK) { return }
        try { [void](Convert-ImageToCs2AvatarPng $ofd.FileName (Join-Path $avatarsDir "$([string]$p.steam64Id).png")); & $refreshRows }
        catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '导入失败') | Out-Null }
    })
    $btnCt.Add_Click({
        $ofd = New-Object Windows.Forms.OpenFileDialog; $ofd.Filter = '图片文件|*.png;*.jpg;*.jpeg;*.bmp|所有文件|*.*'
        if ($ofd.ShowDialog($dlg) -ne [Windows.Forms.DialogResult]::OK) { return }
        $tmp = Join-Path ([IO.Path]::GetTempPath()) ('cs2av_team_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.png')
        try { [void](Convert-ImageToCs2AvatarPng $ofd.FileName $tmp); & $applyTeamBytes 3 'CT' ([IO.File]::ReadAllBytes($tmp)) }
        catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '套用失败') | Out-Null }
        finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    })
    $btnT.Add_Click({
        $ofd = New-Object Windows.Forms.OpenFileDialog; $ofd.Filter = '图片文件|*.png;*.jpg;*.jpeg;*.bmp|所有文件|*.*'
        if ($ofd.ShowDialog($dlg) -ne [Windows.Forms.DialogResult]::OK) { return }
        $tmp = Join-Path ([IO.Path]::GetTempPath()) ('cs2av_team_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.png')
        try { [void](Convert-ImageToCs2AvatarPng $ofd.FileName $tmp); & $applyTeamBytes 2 'T' ([IO.File]::ReadAllBytes($tmp)) }
        catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '套用失败') | Out-Null }
        finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    })
    $btnClr.Add_Click({
        if ($gridAv.SelectedRows.Count -eq 0) { return }
        $p = $gridAv.SelectedRows[0].Tag
        $ap = Join-Path $avatarsDir "$([string]$p.steam64Id).png"
        if (Test-Path -LiteralPath $ap -PathType Leaf) { Remove-Item -LiteralPath $ap -Force -ErrorAction SilentlyContinue }
        & $refreshRows
    })
    $gridAv.Add_CellDoubleClick({ param($s, $e) if ($e.RowIndex -ge 0 -and -not $ValidateUi) { $btnImport.PerformClick() } })
    $btnDir.Add_Click({ New-Item -ItemType Directory -Force -Path $avatarsDir | Out-Null; if (-not $ValidateUi) { Start-Process explorer.exe $avatarsDir } })
    $dlg.AcceptButton = $btnClose; $dlg.CancelButton = $btnClose
    $dlg.Add_Shown({
        [CSGO2CS2App.WindowGlass]::Apply($dlg.Handle, ($script:ThemeMode -eq 'dark'))
        if ($null -ne $ValidationHook) { & $ValidationHook $dlg $gridAv $btnClose }
    })
    $parentWin = if ($null -ne $Owner) { $Owner } else { $form }
    [void]$dlg.ShowDialog($parentWin); $dlg.Dispose()
}

function Show-ExportCompleteDialog([string[]]$ExportedDemos, [string]$OutputDir, [Windows.Forms.IWin32Window]$Owner = $null, [scriptblock]$ValidationHook = $null) {
    $dlg = New-Object Windows.Forms.Form
    $dlg.Text = 'CS2 Demo 导出完成'
    if ($null -ne $script:AppIcon) { $dlg.Icon = $script:AppIcon }
    $dlg.FormBorderStyle = [Windows.Forms.FormBorderStyle]::FixedDialog
    $dlg.StartPosition = [Windows.Forms.FormStartPosition]::CenterParent
    $dlg.ClientSize = New-Object Drawing.Size((Dpx 620), (Dpx 348))
    $dlg.MinimizeBox = $false; $dlg.MaximizeBox = $false; $dlg.ShowInTaskbar = $false
    $dlg.BackColor = $script:Theme.Background; $dlg.ForeColor = $script:Theme.Text

    $okCard = New-Panel $dlg (Dpx 18) (Dpx 14) (Dpx 584) (Dpx 124) $script:Theme.Card
    [void](New-Label $okCard "已成功导出 $($ExportedDemos.Count) 个 CS2 .dem 文件：" (Dpx 14) (Dpx 10) (Dpx 556) (Dpx 22) -FontSize 9.5 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.SuccessFg)
    $listTxt = ($ExportedDemos | ForEach-Object {
        $sz = if (Test-Path -LiteralPath $_ -PathType Leaf) { "{0:N2} MB" -f ((Get-Item -LiteralPath $_).Length / 1MB) } else { '' }
        "• $_  ($sz)"
    }) -join "`r`n"
    $listWrap = New-Panel $okCard (Dpx 14) (Dpx 36) (Dpx 556) (Dpx 76) $script:Theme.Input $script:Theme.Border
    $listWrap.CornerRadius = 6
    $txtList = New-Object Windows.Forms.TextBox
    $txtList.Location = New-Object Drawing.Point((Dpx 8), (Dpx 6))
    $txtList.Size = New-Object Drawing.Size((Dpx 540), (Dpx 64))
    $txtList.Multiline = $true; $txtList.ReadOnly = $true; $txtList.ScrollBars = 'Vertical'; $txtList.BorderStyle = 'None'
    $txtList.BackColor = $script:Theme.Input; $txtList.ForeColor = $script:Theme.Text
    $txtList.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.5)
    $txtList.Text = $listTxt
    $txtList.SelectionLength = 0
    $listWrap.Controls.Add($txtList)

    $tvCard = New-Panel $dlg (Dpx 18) (Dpx 148) (Dpx 584) (Dpx 126) $script:Theme.WarnBg $script:Theme.WarnBorder
    [void](New-Panel $tvCard (Dpx 10) (Dpx 14) (Dpx 4) (Dpx 98) $script:Theme.WarnDot $script:Theme.WarnDot)
    $lblTvHead = New-Label $tvCard '⚠ 重要提示：观看或录制导出的 CS2 Demo 请关闭 TrueView' (Dpx 24) (Dpx 12) (Dpx 546) (Dpx 24) -FontSize 10 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.WarnFg
    $tvBody = "跨引擎导出的 Demo 由服务端重建生成，不含客户端 UserCmd。直接在 CS2 中使用默认 TrueView 播放会导致画面故障闪屏、人物视角与动作错乱。`r`n`r`n请在 CS2 控制台先执行：  cl_demo_predict 0"
    [void](New-Label $tvCard $tvBody (Dpx 24) (Dpx 40) (Dpx 546) (Dpx 76) -FontSize 8.75 -Color $script:Theme.Text -Wrap)

    $firstDem = if ($ExportedDemos.Count -gt 0) { $ExportedDemos[0] } else { '' }
    $playCmd = if ($firstDem) { "cl_demo_predict 0; playdemo `"$($firstDem.Replace('\', '/'))`"" } else { 'cl_demo_predict 0' }

    $btnCopy = New-Button $dlg '复制关闭 TrueView 播放指令' (Dpx 18) (Dpx 292) (Dpx 228) (Dpx 36) $true
    $btnOpen = New-Button $dlg '打开输出目录' (Dpx 256) (Dpx 292) (Dpx 128) (Dpx 36) $false
    $btnDone = New-Button $dlg '完成' (Dpx 506) (Dpx 292) (Dpx 96) (Dpx 36) $false
    $btnDone.DialogResult = [Windows.Forms.DialogResult]::OK

    $copied = [pscustomobject]@{ Text = '' }
    $btnCopy.Add_Click({
        $copied.Text = $playCmd
        if (-not $ValidateUi) { try { [Windows.Forms.Clipboard]::SetText($playCmd) } catch {} }
        $btnCopy.Text = '✓ 已复制：cl_demo_predict 0; playdemo…'
    })
    $btnOpen.Add_Click({
        if (-not $ValidateUi -and (Test-Path -LiteralPath $OutputDir -PathType Container)) {
            Start-Process explorer.exe $OutputDir
        }
    })
    $dlg.AcceptButton = $btnDone; $dlg.CancelButton = $btnDone
    $dlg.Add_Shown({
        [CSGO2CS2App.WindowGlass]::Apply($dlg.Handle, ($script:ThemeMode -eq 'dark'))
        if ($null -ne $ValidationHook) { & $ValidationHook $dlg $lblTvHead $btnCopy $btnDone }
    })
    $parentWin = if ($null -ne $Owner) { $Owner } else { $form }
    [void]$dlg.ShowDialog($parentWin); $dlg.Dispose()
    return $copied.Text
}

# ---- Settings & Per-Era Profile Persistence ----
function Load-MapProfiles {
    $script:MapProfiles = @{}
    if (-not (Test-Path -LiteralPath $script:MapProfilesPath -PathType Leaf)) { return }
    try {
        $raw = [IO.File]::ReadAllText($script:MapProfilesPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($null -ne $raw) {
            foreach ($prop in $raw.PSObject.Properties) {
                $script:MapProfiles[$prop.Name] = $prop.Value
            }
        }
    } catch {}
}

function Get-SavedMapProfile([string]$EraKey) {
    if ([string]::IsNullOrWhiteSpace($EraKey)) { return $null }
    if ($script:MapProfiles.ContainsKey($EraKey)) { return $script:MapProfiles[$EraKey] }
    return $null
}

function Save-SavedMapProfile([string]$EraKey, [string]$TargetMap, [int]$SmokeModeIndex) {
    if ($ValidateUi -or [string]::IsNullOrWhiteSpace($EraKey)) { return }
    $t = if ([string]::IsNullOrWhiteSpace($TargetMap)) { '' } else { $TargetMap.Trim() }
    if ([string]::IsNullOrWhiteSpace($t)) { return }
    $sm = [Math]::Max(0, [Math]::Min(2, $SmokeModeIndex))
    $script:MapProfiles[$EraKey] = [pscustomobject]@{ targetMap = $t; smokeModeIndex = $sm }
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:MapProfilesPath) | Out-Null
        [IO.File]::WriteAllText($script:MapProfilesPath, ($script:MapProfiles | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding($false)))
    } catch {}
}

function Load-AppSettings {
    $defOut = Join-Path $script:Root 'output'
    $defExe = ''
    $defTheme = 'dark'
    if (Test-Path -LiteralPath $script:SettingsPath -PathType Leaf) {
        try {
            $raw = [IO.File]::ReadAllText($script:SettingsPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($null -ne $raw) {
                if ($raw.PSObject.Properties['cs2ExePath']) { $defExe = [string]$raw.cs2ExePath }
                if ($raw.PSObject.Properties['outputDir'] -and -not [string]::IsNullOrWhiteSpace([string]$raw.outputDir)) { $defOut = [string]$raw.outputDir }
                if ($raw.PSObject.Properties['themeMode'] -and ([string]$raw.themeMode -in @('dark', 'light'))) { $defTheme = [string]$raw.themeMode }
            }
        } catch {}
    }
    $script:Settings = [pscustomobject]@{ cs2ExePath = $defExe; outputDir = $defOut; themeMode = $defTheme }
    $foundExe = Find-Cs2ExePath
    if (-not [string]::IsNullOrWhiteSpace($foundExe)) { $script:Settings.cs2ExePath = $foundExe }
    $script:ThemeMode = $defTheme
    $script:Theme = Get-UiTheme $script:ThemeMode
    Sync-Palette
    Load-MapProfiles
}

function Save-AppSettings {
    if ($ValidateUi) { return }
    try {
        $obj = @{
            cs2ExePath = [string]$script:Settings.cs2ExePath
            outputDir  = [string]$txtOutputDir.Text.Trim()
            themeMode  = [string]$script:ThemeMode
        }
        [IO.File]::WriteAllText($script:SettingsPath, ($obj | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding($false)))
    } catch {}
}

function Get-OutputPaths([string]$SourceDemoPath, [int]$RoundNumber, [string]$OutDir) {
    $replaysDir = Join-Path $script:Root 'tools\cs2-replay-cache\replays'
    $rawStem = if (-not [string]::IsNullOrWhiteSpace($SourceDemoPath)) { [IO.Path]::GetFileNameWithoutExtension($SourceDemoPath) } else { 'csgo_demo' }
    $asciiStem = ($rawStem -replace '[^a-zA-Z0-9._-]', '_').Trim('_')
    if ([string]::IsNullOrWhiteSpace($asciiStem) -or $asciiStem.Length -gt 44) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $hash8 = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(($SourceDemoPath + '').ToLowerInvariant()))).Replace('-', '').ToLowerInvariant().Substring(0, 8)
        } finally { $sha.Dispose() }
        $pLen = [math]::Min(36, $asciiStem.Length)
        $pre = if ($pLen -gt 0) { $asciiStem.Substring(0, $pLen).Trim('_') } else { 'demo' }
        if ([string]::IsNullOrWhiteSpace($pre)) { $pre = 'demo' }
        $asciiStem = "${pre}_${hash8}"
    }
    return [pscustomobject]@{
        replaysDir     = $replaysDir
        outputDir      = $OutDir
        dtrPath        = Join-Path $replaysDir "csgo2cs2_${asciiStem}_r${RoundNumber}.dtr"
        directorPath   = Join-Path $replaysDir "csgo2cs2_${asciiStem}_r${RoundNumber}.director.json"
        outputDemoPath = Join-Path $OutDir "csgo2cs2_${asciiStem}_r${RoundNumber}.dem"
    }
}

Load-AppSettings

# ---- Build Main Window ----
$form = New-Object Windows.Forms.Form
$form.Text = 'CS:GO → CS2 Demo Converter'
if ($null -ne $script:AppIcon) { $form.Icon = $script:AppIcon }
$form.ClientSize = New-Object Drawing.Size((Dpx 1020), (Dpx 742))
$form.MinimumSize = New-Object Drawing.Size((Dpx 920), (Dpx 660))
$form.StartPosition = [Windows.Forms.FormStartPosition]::CenterScreen
$form.AllowDrop = $true
$form.Font = New-Object Drawing.Font('Microsoft YaHei UI', 9)
$form.BackColor = $script:Theme.Background
$form.ForeColor = $script:Theme.Text
if ($ValidateUi) { $form.Opacity = 0; $form.ShowInTaskbar = $false }

# Header Bar
$header = New-Panel $form 0 0 (Dpx 1020) (Dpx 56) $script:Theme.Header $script:Theme.HeaderBorder
$header.CornerRadius = 1
$header.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$titleX = Dpx 20
if ($null -ne $script:AppIcon) {
    $picLogo = New-Object Windows.Forms.PictureBox
    $picLogo.Location = New-Object Drawing.Point((Dpx 16), (Dpx 11))
    $picLogo.Size = New-Object Drawing.Size((Dpx 34), (Dpx 34))
    $picLogo.SizeMode = [Windows.Forms.PictureBoxSizeMode]::Zoom
    $picLogo.BackColor = [Drawing.Color]::Transparent
    try { $picLogo.Image = $script:AppIcon.ToBitmap() } catch {}
    $header.Controls.Add($picLogo)
    $titleX = Dpx 58
}
[void](New-Label $header 'CS:GO → CS2 Demo Converter' $titleX (Dpx 8) (Dpx 360) (Dpx 22) -FontSize 11.5 -Style ([Drawing.FontStyle]::Bold))
[void](New-Label $header '源时代老图自动匹配 · 历史头像管理 · 纯净导出 CS2 .dem' $titleX (Dpx 30) (Dpx 420) (Dpx 18) -FontSize 8.25 -Color $script:Theme.Muted)

$btnCs2Path  = New-Button $header '✓ CS2 已识别' (Dpx 542) (Dpx 13) (Dpx 132) (Dpx 30)
$btnEnvSetup = New-Button $header '插件环境'     (Dpx 682) (Dpx 13) (Dpx 216) (Dpx 30)
$btnTheme    = New-Button $header $(if ($script:ThemeMode -eq 'dark') { '☀ 浅色' } else { '☾ 深色' }) (Dpx 906) (Dpx 13) (Dpx 98) (Dpx 30)
foreach ($hb in @($btnCs2Path, $btnEnvSetup, $btnTheme)) { $hb.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right }

# Top Prominent TrueView Reminder Strip
$tvBanner = New-Panel $form (Dpx 16) (Dpx 66) (Dpx 988) (Dpx 40) $script:Theme.WarnBg $script:Theme.WarnBorder
$tvBanner.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$tvAccentBar = New-Panel $tvBanner (Dpx 8) (Dpx 8) (Dpx 4) (Dpx 24) $script:Theme.WarnDot $script:Theme.WarnDot
$lblTvBanner = New-Label $tvBanner '⚠ 观看 / 录制导出的 CS2 Demo 请关闭 TrueView：控制台输入 cl_demo_predict 0（否则画面会闪屏且人物视角/动作错乱）' (Dpx 20) (Dpx 9) (Dpx 760) (Dpx 22) -FontSize 8.75 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.WarnFg
$lblTvBanner.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$btnCopyPredict = New-Button $tvBanner '复制 cl_demo_predict 0' (Dpx 792) (Dpx 6) (Dpx 184) (Dpx 28)
$btnCopyPredict.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right
$script:CopyPredictTimer = New-Object Windows.Forms.Timer
$script:CopyPredictTimer.Interval = 2200
$script:CopyPredictTimer.Add_Tick({
    $script:CopyPredictTimer.Stop()
    $btnCopyPredict.Text = '复制 cl_demo_predict 0'
    $btnCopyPredict.StatusTone = 0
})

# Left Column Cards (X=16, W=454)
$cardDemo = New-Panel $form (Dpx 16) (Dpx 116) (Dpx 454) (Dpx 128) -Card
Add-SectionHeader $cardDemo '01' '载入与解析 CS:GO DEMO' (Dpx 14) (Dpx 10) (Dpx 426)
$demoBox = New-InputBox $cardDemo (Dpx 14) (Dpx 34) (Dpx 426) (Dpx 28) 9
$txtDemo = $demoBox.TextBox
$btnBrowseDemo = New-Button $cardDemo '选择 DEM…' (Dpx 14)  (Dpx 68) (Dpx 112) (Dpx 28)
$btnParseDemo  = New-Button $cardDemo '解析 DEM'   (Dpx 134) (Dpx 68) (Dpx 112) (Dpx 28) $true
$lblDropHint   = New-Label  $cardDemo '支持直接拖入 .dem 文件' (Dpx 254) (Dpx 71) (Dpx 186) (Dpx 22) -FontSize 8.25 -Color $script:Theme.Muted
$lblDropHint.TextAlign = [Drawing.ContentAlignment]::MiddleRight
$lblDemoMeta   = New-Label  $cardDemo '请选择或拖入一个 CS:GO (Source 1) .dem 文件' (Dpx 14) (Dpx 101) (Dpx 426) (Dpx 20) -FontSize 8.25 -Color $script:Theme.Muted

$cardMap = New-Panel $form (Dpx 16) (Dpx 254) (Dpx 454) (Dpx 276) -Card
Add-SectionHeader $cardMap '02' '老地图匹配与创意工坊下载' (Dpx 14) (Dpx 10) (Dpx 426)
[void](New-Label $cardMap '目标 CS2 地图：' (Dpx 14) (Dpx 36) (Dpx 108) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted)
$cmbTargetMap = New-Object CSGO2CS2App.ModernComboBox
$cmbTargetMap.Location = New-Object Drawing.Point((Dpx 124), (Dpx 34))
$cmbTargetMap.Size = New-Object Drawing.Size((Dpx 316), (Dpx 26))
$cmbTargetMap.BackColor = $script:Theme.Input; $cmbTargetMap.ForeColor = $script:Theme.Text
$cmbTargetMap.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.75)
$cardMap.Controls.Add($cmbTargetMap)
[void]$script:ThemedComboBoxes.Add($cmbTargetMap)

[void](New-Label $cardMap '自定义图名/ID：' (Dpx 14) (Dpx 68) (Dpx 108) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted)
$targetMapBox = New-InputBox $cardMap (Dpx 124) (Dpx 66) (Dpx 316) (Dpx 26) 8.75
$txtTargetMap = $targetMapBox.TextBox

[void](New-Label $cardMap '烟雾时长策略：' (Dpx 14) (Dpx 100) (Dpx 108) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted)
$cmbSmokeMode = New-Object CSGO2CS2App.ModernComboBox
$cmbSmokeMode.Location = New-Object Drawing.Point((Dpx 124), (Dpx 98))
$cmbSmokeMode.Size = New-Object Drawing.Size((Dpx 316), (Dpx 26))
$cmbSmokeMode.BackColor = $script:Theme.Input; $cmbSmokeMode.ForeColor = $script:Theme.Text
$cmbSmokeMode.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.75)
foreach ($smTxt in @('智能按需校准（推荐：仅缩短挡视线烟雾）', '全局对齐 CS:GO 18s（所有烟雾按原节奏）', '保持 CS2 原生 22s')) { [void]$cmbSmokeMode.Items.Add($smTxt) }
$cmbSmokeMode.SelectedIndex = 0
$cardMap.Controls.Add($cmbSmokeMode)
[void]$script:ThemedComboBoxes.Add($cmbSmokeMode)

$lblMapReadyStatus = New-Label $cardMap '解析 DEM 后将自动匹配对应年份地图' (Dpx 14) (Dpx 128) (Dpx 426) (Dpx 20) -FontSize 8.25 -Color $script:Theme.Muted

# Inline Prominent Missing-Map Warning Panel inside Card 02
$mapWarnBanner = New-Panel $cardMap (Dpx 12) (Dpx 154) (Dpx 430) (Dpx 110) $script:Theme.DangerBg $script:Theme.DangerBorder
$mapWarnBanner.Visible = $false
$mapWarnAccentBar = New-Panel $mapWarnBanner (Dpx 8) (Dpx 10) (Dpx 4) (Dpx 90) $script:Theme.DangerDot $script:Theme.DangerDot
$lblWarnTitle = New-Label $mapWarnBanner '' (Dpx 20) (Dpx 8) (Dpx 402) (Dpx 20) -FontSize 9 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.DangerFg
$lblWarnDesc  = New-Label $mapWarnBanner '' (Dpx 20) (Dpx 28) (Dpx 402) (Dpx 36) -FontSize 8.25 -Color $script:Theme.Text -Wrap
$btnWarnWs      = New-Button $mapWarnBanner '前往下载创意工坊地图 ↗' (Dpx 20)  (Dpx 72) (Dpx 168) (Dpx 28) $true
$btnWarnOff     = New-Button $mapWarnBanner '改用 CS2 官方图'        (Dpx 194) (Dpx 72) (Dpx 148) (Dpx 28) $false
$btnWarnRefresh = New-Button $mapWarnBanner '刷新'                  (Dpx 348) (Dpx 72) (Dpx 72)  (Dpx 28) $false

# Companion Ready / Empty State Card inside Card 02 (same bounds, shown when $mapWarnBanner is hidden)
$mapReadyCard = New-Panel $cardMap (Dpx 12) (Dpx 154) (Dpx 430) (Dpx 110) $script:Theme.Input $script:Theme.Border
$mapReadyAccentBar = New-Panel $mapReadyCard (Dpx 8) (Dpx 10) (Dpx 4) (Dpx 90) $script:Theme.Accent $script:Theme.Accent
$lblReadyTitle = New-Label $mapReadyCard '' (Dpx 20) (Dpx 8) (Dpx 402) (Dpx 20) -FontSize 9 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.Text
$lblReadyDesc  = New-Label $mapReadyCard '' (Dpx 20) (Dpx 30) (Dpx 402) (Dpx 40) -FontSize 8.25 -Color $script:Theme.Muted -Wrap
$btnReadyWs      = New-Button $mapReadyCard '打开创意工坊页 ↗' (Dpx 20)  (Dpx 74) (Dpx 146) (Dpx 26) $false
$btnReadyRefresh = New-Button $mapReadyCard '刷新本地地图'     (Dpx 174) (Dpx 74) (Dpx 116) (Dpx 26) $false

# Card 03 Avatar & Output Settings
$cardExportCfg = New-Panel $form (Dpx 16) (Dpx 540) (Dpx 454) (Dpx 186) -Card
$cardExportCfg.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left
Add-SectionHeader $cardExportCfg '03' '头像管理与导出设置' (Dpx 14) (Dpx 10) (Dpx 296)
$lblVacBadge = New-Label $cardExportCfg '● VAC 安全' (Dpx 312) (Dpx 10) (Dpx 128) (Dpx 20) -FontSize 8.25 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.SuccessFg
$lblVacBadge.TextAlign = [Drawing.ContentAlignment]::MiddleRight

$btnAvatars    = New-Button $cardExportCfg '历史头像管理…' (Dpx 14) (Dpx 38) (Dpx 130) (Dpx 28)
$lblAvatarInfo = New-Label  $cardExportCfg '头像：解析 DEM 后可按本场选手配置' (Dpx 152) (Dpx 41) (Dpx 288) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted

[void](New-Label $cardExportCfg '导出目录：' (Dpx 14) (Dpx 76) (Dpx 72) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted)
$outDirBox = New-InputBox $cardExportCfg (Dpx 88) (Dpx 74) (Dpx 204) (Dpx 28) 8.5
$txtOutputDir = $outDirBox.TextBox
$txtOutputDir.Text = [string]$script:Settings.outputDir
$script:UiToolTip.SetToolTip($txtOutputDir, $txtOutputDir.Text)
$btnPickOutDir = New-Button $cardExportCfg '更改…' (Dpx 298) (Dpx 74) (Dpx 68) (Dpx 28)
$btnOpenOutDir = New-Button $cardExportCfg '打开'   (Dpx 372) (Dpx 74) (Dpx 68) (Dpx 28)

$chkOverwrite = New-Object Windows.Forms.CheckBox
$chkOverwrite.Text = '覆盖同名 CS2 .dem（取消则复用已导出缓存）'
$chkOverwrite.Checked = $true; $chkOverwrite.Location = New-Object Drawing.Point((Dpx 14), (Dpx 112)); $chkOverwrite.Size = New-Object Drawing.Size((Dpx 426), (Dpx 22))
$chkOverwrite.BackColor = $script:Theme.Card; $chkOverwrite.ForeColor = $script:Theme.Text
$cardExportCfg.Controls.Add($chkOverwrite)
[void]$script:ThemedCheckBoxes.Add($chkOverwrite)

$chkFetchAvatars = New-Object Windows.Forms.CheckBox
$chkFetchAvatars.Text = '转换时在线拉取 Steam 当前头像（默认关闭，优先本地头像）'
$chkFetchAvatars.Checked = $false; $chkFetchAvatars.Location = New-Object Drawing.Point((Dpx 14), (Dpx 138)); $chkFetchAvatars.Size = New-Object Drawing.Size((Dpx 426), (Dpx 22))
$chkFetchAvatars.BackColor = $script:Theme.Card; $chkFetchAvatars.ForeColor = $script:Theme.Text
$cardExportCfg.Controls.Add($chkFetchAvatars)
[void]$script:ThemedCheckBoxes.Add($chkFetchAvatars)

# Right Column: Round Selection, Convert Action & Live Log
$cardRounds = New-Panel $form (Dpx 482) (Dpx 116) (Dpx 522) (Dpx 610) -Card
$cardRounds.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
Add-SectionHeader $cardRounds '04' '选择回合与导出 CS2 DEMO' (Dpx 14) (Dpx 10) (Dpx 494)

[void](New-Label $cardRounds '筛选选手：' (Dpx 14) (Dpx 38) (Dpx 72) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted)
$cmbPlayer = New-Object CSGO2CS2App.ModernComboBox
$cmbPlayer.Location = New-Object Drawing.Point((Dpx 88), (Dpx 36))
$cmbPlayer.Size = New-Object Drawing.Size((Dpx 186), (Dpx 26))
$cmbPlayer.BackColor = $script:Theme.Input; $cmbPlayer.ForeColor = $script:Theme.Text
$cmbPlayer.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$cardRounds.Controls.Add($cmbPlayer)
[void]$script:ThemedComboBoxes.Add($cmbPlayer)

$btnPickHl   = New-Button $cardRounds '高光回合' (Dpx 282) (Dpx 35) (Dpx 84) (Dpx 28)
$btnPickAll  = New-Button $cardRounds '全选'     (Dpx 372) (Dpx 35) (Dpx 64) (Dpx 28)
$btnPickNone = New-Button $cardRounds '清空'     (Dpx 442) (Dpx 35) (Dpx 64) (Dpx 28)
foreach ($rb in @($btnPickHl, $btnPickAll, $btnPickNone)) { $rb.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right }

$wrapRoundList = New-Panel $cardRounds (Dpx 14) (Dpx 70) (Dpx 492) (Dpx 278) $script:Theme.Input $script:Theme.Border
$wrapRoundList.CornerRadius = 8
$wrapRoundList.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
[void]$script:InputWrapPanels.Add($wrapRoundList)

$roundList = New-Object Windows.Forms.CheckedListBox
$roundList.Location = New-Object Drawing.Point((Dpx 6), (Dpx 6))
$roundList.Size = New-Object Drawing.Size(($wrapRoundList.Width - (Dpx 12)), ($wrapRoundList.Height - (Dpx 12)))
$roundList.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$roundList.CheckOnClick = $true; $roundList.IntegralHeight = $false; $roundList.BorderStyle = 'None'
$roundList.BackColor = $script:Theme.Input; $roundList.ForeColor = $script:Theme.Text
$wrapRoundList.Controls.Add($roundList)

$lblRoundEmpty = New-Object Windows.Forms.Label
$lblRoundEmpty.Text = "请先在左侧载入并解析 CS:GO .dem`r`n`r`n点击此处选择文件，或直接将 .dem 文件拖入窗口"
$lblRoundEmpty.Location = New-Object Drawing.Point((Dpx 12), (Dpx 12))
$lblRoundEmpty.Size = New-Object Drawing.Size(($wrapRoundList.Width - (Dpx 24)), ($wrapRoundList.Height - (Dpx 24)))
$lblRoundEmpty.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$lblRoundEmpty.TextAlign = [Drawing.ContentAlignment]::MiddleCenter
$lblRoundEmpty.BackColor = $script:Theme.Input; $lblRoundEmpty.ForeColor = $script:Theme.Muted
$lblRoundEmpty.Font = New-Object Drawing.Font('Microsoft YaHei UI', 9)
$lblRoundEmpty.Cursor = [Windows.Forms.Cursors]::Hand
$wrapRoundList.Controls.Add($lblRoundEmpty)
$lblRoundEmpty.BringToFront()

$btnConvert = New-Button $cardRounds '开始转换并导出 CS2 DEM  →' (Dpx 14) (Dpx 356) (Dpx 492) (Dpx 36) $true
$btnConvert.Anchor = [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right

$lblProgress = New-Label $cardRounds '准备就绪' (Dpx 14) (Dpx 398) (Dpx 492) (Dpx 18) -FontSize 8.5 -Color $script:Theme.Muted
$lblProgress.Anchor = [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right

$progTrack = New-Panel $cardRounds (Dpx 14) (Dpx 419) (Dpx 492) (Dpx 6) $script:Theme.Input $script:Theme.Border
$progTrack.CornerRadius = 3
$progTrack.Anchor = [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$progFill = New-Panel $progTrack 0 0 0 $progTrack.Height $script:Theme.Accent $script:Theme.Accent
$progFill.CornerRadius = 3
$progFill.Visible = $false

$lblLogTitle = New-Label $cardRounds '运行日志' (Dpx 14) (Dpx 431) (Dpx 160) (Dpx 18) -FontSize 8.25 -Color $script:Theme.Muted
$lblLogTitle.Anchor = [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left
$btnClearLog = New-Button $cardRounds '清空日志' (Dpx 432) (Dpx 429) (Dpx 74) (Dpx 22) $false
$btnClearLog.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8)
$btnClearLog.Anchor = [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Right

$wrapTxtLog = New-Panel $cardRounds (Dpx 14) (Dpx 454) (Dpx 492) (Dpx 144) $script:Theme.Input $script:Theme.Border
$wrapTxtLog.CornerRadius = 8
$wrapTxtLog.Anchor = [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
[void]$script:InputWrapPanels.Add($wrapTxtLog)

$txtLog = New-Object Windows.Forms.TextBox
$txtLog.Location = New-Object Drawing.Point((Dpx 6), (Dpx 6))
$txtLog.Size = New-Object Drawing.Size(($wrapTxtLog.Width - (Dpx 12)), ($wrapTxtLog.Height - (Dpx 12)))
$txtLog.Multiline = $true; $txtLog.ReadOnly = $true; $txtLog.ScrollBars = 'Vertical'; $txtLog.BorderStyle = 'None'
$txtLog.BackColor = $script:Theme.Input; $txtLog.ForeColor = $script:Theme.Text
$txtLog.Font = New-Object Drawing.Font('Consolas', 8.5)
$txtLog.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$wrapTxtLog.Controls.Add($txtLog)
[void]$script:ThemedInputs.Add($txtLog)

# ---- App Logic ----
$script:MapChoiceTokens = New-Object System.Collections.Generic.List[string]
$script:RoundIndexMap = @{}
$script:PlayerKillsByRound = @{}
$script:SuppressMapEvents = $false
$script:CurrentMissingCtx = $null

function Add-Log([string]$Text) {
    $line = "[$(Get-Date -Format 'HH:mm:ss')] $Text"
    if ($txtLog.TextLength -gt 0) { $txtLog.AppendText("`r`n") }
    $txtLog.AppendText($line)
    $txtLog.SelectionStart = $txtLog.TextLength
    $txtLog.ScrollToCaret()
    [Windows.Forms.Application]::DoEvents()
}

function Update-ProgressBarVisual {
    $pct = [Math]::Max(0, [Math]::Min(100, $script:ProgressPercent))
    if ($pct -le 0) {
        $progFill.Visible = $false
        $progFill.Width = 0
        return
    }
    $w = [Math]::Max((Dpx 6), [int][Math]::Round($progTrack.Width * ($pct / 100.0)))
    $progFill.Height = $progTrack.Height
    $progFill.Width = [Math]::Min($progTrack.Width, $w)
    $progFill.Visible = $true
}

function Set-ProgressBar([int]$Percent) {
    $script:ProgressPercent = [Math]::Max(0, [Math]::Min(100, $Percent))
    Update-ProgressBarVisual
}
$progTrack.Add_Resize({ Update-ProgressBarVisual })

function Update-ConvertButtonLabel([int]$OverrideCount = -1) {
    if ($script:IsConverting) { return }
    $cnt = if ($OverrideCount -ge 0) { [Math]::Max(0, $OverrideCount) } else { $roundList.CheckedItems.Count }
    $btnConvert.StatusTone = 0
    $btnConvert.DangerHover = $false
    $btnConvert.Primary = $true
    if ($null -eq $script:Parsed) {
        $btnConvert.Text = '开始转换并导出 CS2 DEM  →'
        $btnConvert.Enabled = $false
    } elseif ($cnt -eq 0) {
        $btnConvert.Text = '请先勾选要导出的回合'
        $btnConvert.Enabled = $false
    } else {
        $btnConvert.Text = "开始转换并导出 CS2 DEM (已选 $cnt 回合)  →"
        $btnConvert.Enabled = $true
    }
}

function Refresh-VacBadge([object]$EnvStatus = $null) {
    $st = if ($null -ne $EnvStatus) { $EnvStatus } else { Get-Cs2ReplayEnvironmentStatus }
    if ($st.gameInfoEnabled) {
        $lblVacBadge.Text = '● 点击恢复 VAC 安全'
        $lblVacBadge.ForeColor = $script:Theme.WarnFg
        $lblVacBadge.Cursor = [Windows.Forms.Cursors]::Hand
        $script:UiToolTip.SetToolTip($lblVacBadge, '当前 gameinfo.gi 挂载了转换插件。请勿直接进入 VAC 服务器；点击立即清理并恢复 VAC 安全状态。')
    } else {
        $lblVacBadge.Text = '● VAC 安全'
        $lblVacBadge.ForeColor = $script:Theme.SuccessFg
        $lblVacBadge.Cursor = [Windows.Forms.Cursors]::Default
        $script:UiToolTip.SetToolTip($lblVacBadge, 'gameinfo.gi 未挂载任何第三方插件，处于 VAC 安全纯净状态（仅转换录制期间临时挂载并自动清理）。')
    }
}

function Update-EnvStatusButton {
    $st = Get-Cs2ReplayEnvironmentStatus
    if (-not [string]::IsNullOrWhiteSpace($st.cs2ExePath)) {
        $btnCs2Path.Text = '✓ CS2 已识别'
        $btnCs2Path.StatusTone = 1
        $script:UiToolTip.SetToolTip($btnCs2Path, "已自动识别 CS2 主程序：`r`n$($st.cs2ExePath)`r`n点击可手动更改路径")
    } else {
        $btnCs2Path.Text = '⚠ 指定 CS2 路径…'
        $btnCs2Path.StatusTone = 2
        $script:UiToolTip.SetToolTip($btnCs2Path, '未自动找到 cs2.exe，请点击手动选择 Steam 下的 game\bin\win64\cs2.exe')
    }
    if ($st.allReady) {
        $btnEnvSetup.Text = '✓ CS2 插件就绪'
        $btnEnvSetup.StatusTone = 1
        $script:UiToolTip.SetToolTip($btnEnvSetup, 'Metamod + CounterStrikeSharp + DemoTracer + CsgoHighlightDirector 已就绪（按需挂载、VAC 安全隔离）')
    } else {
        $btnEnvSetup.Text = "⚠ 缺少环境 ($($st.missingComponents.Count) 项) · 点击安装"
        $btnEnvSetup.StatusTone = 2
        $script:UiToolTip.SetToolTip($btnEnvSetup, "缺少以下组件：$($st.missingComponents -join '、')。点击自动下载并编译安装。")
    }
    Refresh-VacBadge $st
}

function Refresh-AvatarSummaryLabel {
    $sum = Get-CsgoToCs2AvatarSummary
    if ($null -eq $script:Parsed) {
        $lblAvatarInfo.Text = '头像：解析 DEM 后可按本场选手配置'
        $lblAvatarInfo.ForeColor = $script:Theme.Muted
    } elseif ($sum.matched -gt 0) {
        $lblAvatarInfo.Text = "已配置本地头像：$($sum.matched) / $($sum.total) 人"
        $lblAvatarInfo.ForeColor = $script:Theme.SuccessFg
    } else {
        $lblAvatarInfo.Text = "未替换本地头像（$($sum.total) 名选手使用默认）"
        $lblAvatarInfo.ForeColor = $script:Theme.Muted
    }
}

function Refresh-MapWarningAndStatus {
    if ($null -eq $script:Parsed) {
        $mapWarnBanner.Visible = $false
        $mapReadyCard.Visible = $true
        $mapReadyCard.FillColor = $script:Theme.Input
        $mapReadyCard.BorderColor = $script:Theme.Border
        $mapReadyAccentBar.FillColor = $script:Theme.Accent
        $mapReadyAccentBar.BorderColor = $script:Theme.Accent
        $lblReadyTitle.Text = '自动匹配 2013–2023 CS:GO 历史地图版本'
        $lblReadyTitle.ForeColor = $script:Theme.Text
        $lblReadyDesc.Text = '解析 Demo 后将按协议年份匹配对应老图（如老 Dust2 / Cache / 古堡 / Inferno 等）；若本地缺图，可一键跳转创意工坊订阅或改用官方图。'
        $lblReadyDesc.ForeColor = $script:Theme.Muted
        $btnReadyWs.Visible = $false
        $btnReadyRefresh.Visible = $false
        $lblMapReadyStatus.Text = '解析 DEM 后将自动匹配对应年份地图'
        $lblMapReadyStatus.ForeColor = $script:Theme.Muted
        return
    }
    $srcMap = if ($script:Parsed.header -and $script:Parsed.header.PSObject.Properties['mapName']) { [string]$script:Parsed.header.mapName } else { '' }
    $netProto = if ($script:Parsed.PSObject.Properties['networkProtocol'] -and $script:Parsed.networkProtocol) { [int]$script:Parsed.networkProtocol } else { 0 }
    $eraInfo = Get-CsgoDemoMapEraInfo $srcMap $netProto
    $effMap = if (-not [string]::IsNullOrWhiteSpace($txtTargetMap.Text)) { $txtTargetMap.Text.Trim() } else { [string]$eraInfo.defaultTarget }
    $ctx = Resolve-Cs2MissingMapActionContext $effMap $srcMap $eraInfo
    $script:CurrentMissingCtx = $ctx

    if ($ctx.exists) {
        $lblMapReadyStatus.Text = "✓ CS2 目标地图就绪：$($ctx.targetDisplay)"
        $lblMapReadyStatus.ForeColor = $script:Theme.SuccessFg
        $mapWarnBanner.Visible = $false
        $mapReadyCard.Visible = $true
        $mapReadyCard.FillColor = $script:Theme.SuccessBg
        $mapReadyCard.BorderColor = $script:Theme.SuccessBorder
        $mapReadyAccentBar.FillColor = $script:Theme.SuccessFg
        $mapReadyAccentBar.BorderColor = $script:Theme.SuccessFg
        $lblReadyTitle.Text = "✓ 目标地图已就绪：$($ctx.targetShort)"
        $lblReadyTitle.ForeColor = $script:Theme.SuccessFg
        $vpkLeaf = if ($ctx.vpkPath) { Split-Path $ctx.vpkPath -Leaf } else { $ctx.targetMap }
        $eraLine = if ($ctx.eraLabel) { $ctx.eraLabel } else { 'CS2 本地已安装' }
        $lblReadyDesc.Text = "年代识别：$eraLine`r`n本地 VPK：$vpkLeaf"
        $lblReadyDesc.ForeColor = $script:Theme.Text
        $btnReadyWs.Visible = (-not [string]::IsNullOrWhiteSpace($ctx.wsId))
        $btnReadyRefresh.Visible = $true
    } else {
        $lblMapReadyStatus.Text = "⚠ 本地缺少目标地图：$($ctx.targetDisplay)"
        $lblMapReadyStatus.ForeColor = $script:Theme.DangerFg
        $lblWarnTitle.Text = "⚠ 本地未安装目标地图：$($ctx.targetShort)"
        $lblWarnTitle.ForeColor = $script:Theme.DangerFg
        $lblWarnDesc.Text = if ($ctx.officialExists) {
            '请点击下方直接前往 Steam 创意工坊订阅下载，或一键改用 CS2 官方图直接导出。'
        } elseif ($ctx.officialMap) {
            "CS2 本地暂无 $($ctx.officialMap) 官方图，请点击下方前往 Steam 创意工坊下载并点「刷新」。"
        } else {
            '请点击下方前往 Steam 创意工坊下载该地图并点「刷新」。'
        }
        $lblWarnDesc.ForeColor = $script:Theme.Text
        $btnWarnWs.Text = if ($ctx.isSearchUrl) { '去创意工坊搜索地图 ↗' } else { '前往下载创意工坊地图 ↗' }
        $btnWarnOff.Text = if ($ctx.officialExists) { "改用 CS2 官方图 ($($ctx.officialMap))" } elseif ($ctx.officialMap) { "CS2 无官方 $($ctx.officialMap)" } else { '无可用官方图' }
        $btnWarnOff.Enabled = [bool]$ctx.officialExists
        $mapReadyCard.Visible = $false
        $mapWarnBanner.Visible = $true
    }
}

function Apply-UiTheme {
    $form.BackColor = $script:Theme.Background
    $form.ForeColor = $script:Theme.Text
    [CSGO2CS2App.WindowGlass]::Apply($form.Handle, ($script:ThemeMode -eq 'dark'))

    $header.FillColor = $script:Theme.Header
    $header.BorderColor = $script:Theme.HeaderBorder
    $tvBanner.FillColor = $script:Theme.WarnBg
    $tvBanner.BorderColor = $script:Theme.WarnBorder
    $tvAccentBar.FillColor = $script:Theme.WarnDot
    $tvAccentBar.BorderColor = $script:Theme.WarnDot
    $lblTvBanner.ForeColor = $script:Theme.WarnFg

    foreach ($p in $script:CardPanels) { $p.FillColor = $script:Theme.Card; $p.BorderColor = $script:Theme.Border }
    foreach ($w in $script:InputWrapPanels) { $w.FillColor = $script:Theme.Input; $w.BorderColor = $script:Theme.Border }
    foreach ($tb in $script:ThemedInputs) { $tb.BackColor = $script:Theme.Input; $tb.ForeColor = $script:Theme.Text }
    foreach ($cmb in $script:ThemedComboBoxes) { $cmb.BackColor = $script:Theme.Input; $cmb.ForeColor = $script:Theme.Text; $cmb.Invalidate() }
    foreach ($chk in $script:ThemedCheckBoxes) { $chk.BackColor = $script:Theme.Card; $chk.ForeColor = $script:Theme.Text }
    foreach ($lbl in $script:PrimaryTextLabels) { $lbl.ForeColor = $script:Theme.Text }
    foreach ($lbl in $script:MutedTextLabels) { $lbl.ForeColor = $script:Theme.Muted }
    foreach ($lbl in $script:AccentStepLabels) { $lbl.ForeColor = $script:Theme.Accent }

    $roundList.BackColor = $script:Theme.Input; $roundList.ForeColor = $script:Theme.Text
    $lblRoundEmpty.BackColor = $script:Theme.Input; $lblRoundEmpty.ForeColor = $script:Theme.Muted
    $progTrack.FillColor = $script:Theme.Input; $progTrack.BorderColor = $script:Theme.Border
    $progFill.FillColor = $script:Theme.Accent; $progFill.BorderColor = $script:Theme.Accent

    $mapWarnBanner.FillColor = $script:Theme.DangerBg
    $mapWarnBanner.BorderColor = $script:Theme.DangerBorder
    $mapWarnAccentBar.FillColor = $script:Theme.DangerDot
    $mapWarnAccentBar.BorderColor = $script:Theme.DangerDot

    $btnTheme.Text = if ($script:ThemeMode -eq 'dark') { '☀ 浅色' } else { '☾ 深色' }
    Update-EnvStatusButton
    Refresh-AvatarSummaryLabel
    Refresh-MapWarningAndStatus
    $form.Invalidate($true)
    $form.Update()
}

function Sync-TargetMapSelector {
    if ($null -eq $script:Parsed) { return }
    $srcMap = if ($script:Parsed.header -and $script:Parsed.header.PSObject.Properties['mapName']) { [string]$script:Parsed.header.mapName } else { 'de_dust2' }
    $netProto = if ($script:Parsed.PSObject.Properties['networkProtocol'] -and $script:Parsed.networkProtocol) { [int]$script:Parsed.networkProtocol } else { 0 }
    $eraInfo = Get-CsgoDemoMapEraInfo $srcMap $netProto
    $script:CurrentEraKey = [string]$eraInfo.eraKey
    $script:CurrentEraInfo = $eraInfo
    $savedProf = Get-SavedMapProfile $script:CurrentEraKey

    $script:Cs2WorkshopVpkNameCache.Clear()
    $script:MapChoiceTokens.Clear()
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $addTok = { param([string]$t); if (-not [string]::IsNullOrWhiteSpace($t)) { $tt = $t.Trim(); if ($seen.Add($tt)) { [void]$script:MapChoiceTokens.Add($tt) } } }

    if ($eraInfo.preferPortByDefault -and -not [string]::IsNullOrWhiteSpace($eraInfo.defaultTarget)) {
        & $addTok $eraInfo.defaultTarget
        foreach ($a in @($eraInfo.alternatives)) { & $addTok ([string]$a.target) }
        foreach ($a in @($eraInfo.allSourceMapAlternatives)) { & $addTok ([string]$a.target) }
        & $addTok $srcMap
    } else {
        & $addTok $srcMap
        foreach ($a in @($eraInfo.alternatives)) { & $addTok ([string]$a.target) }
        foreach ($a in @($eraInfo.allSourceMapAlternatives)) { & $addTok ([string]$a.target) }
    }
    if ($null -ne $savedProf -and -not [string]::IsNullOrWhiteSpace([string]$savedProf.targetMap)) {
        & $addTok ([string]$savedProf.targetMap)
    }
    foreach ($im in @(Get-Cs2InstalledMapList)) { & $addTok $im }

    $defTarget = if ($null -ne $savedProf -and -not [string]::IsNullOrWhiteSpace([string]$savedProf.targetMap)) {
        ([string]$savedProf.targetMap).Trim()
    } elseif (-not [string]::IsNullOrWhiteSpace($eraInfo.defaultTarget)) {
        [string]$eraInfo.defaultTarget
    } else { $srcMap }

    $script:SuppressMapEvents = $true
    try {
        $cmbTargetMap.Items.Clear()
        foreach ($tok in $script:MapChoiceTokens) { [void]$cmbTargetMap.Items.Add((Get-Cs2MapDisplayLabel $tok $srcMap)) }
        $selIdx = 0
        for ($i = 0; $i -lt $script:MapChoiceTokens.Count; $i++) {
            if ([string]::Equals($script:MapChoiceTokens[$i], $defTarget, [StringComparison]::OrdinalIgnoreCase)) { $selIdx = $i; break }
        }
        if ($cmbTargetMap.Items.Count -gt 0) { $cmbTargetMap.SelectedIndex = $selIdx }
        $txtTargetMap.Text = $defTarget
        if ($null -ne $savedProf -and $savedProf.PSObject.Properties['smokeModeIndex']) {
            $cmbSmokeMode.SelectedIndex = [Math]::Max(0, [Math]::Min(2, [int]$savedProf.smokeModeIndex))
        }
    } finally { $script:SuppressMapEvents = $false }
    Refresh-MapWarningAndStatus
}

function Populate-PlayerAndRoundLists {
    $roundList.Items.Clear()
    $script:RoundIndexMap = @{}
    $script:PlayerKillsByRound = @{}
    $cmbPlayer.Items.Clear()
    $script:PlayerMap = @{}
    $lblRoundEmpty.Visible = $true
    if ($null -eq $script:Parsed) { Update-ConvertButtonLabel 0; return }

    [void]$cmbPlayer.Items.Add('全部选手（显示所有击杀摘要）')
    $killCountBySid = @{}
    foreach ($k in @($script:Parsed.kills)) {
        $ksid = if ($k -and $k.killer -and $k.killer.steam64Id) { [string]$k.killer.steam64Id } else { '' }
        if ($ksid) { $killCountBySid[$ksid] = [int]$killCountBySid[$ksid] + 1 }
    }
    $sortedPlayers = @($script:Parsed.players | Sort-Object @{ Expression = { -([int]$killCountBySid[[string]$_.steam64Id]) } }, name)
    foreach ($p in $sortedPlayers) {
        $kc = [int]$killCountBySid[[string]$p.steam64Id]
        $side = if ([int]$p.teamNumber -eq 3) { 'CT' } elseif ([int]$p.teamNumber -eq 2) { 'T' } else { '-' }
        $lbl = "$($p.name) [$side] · ${kc} 杀"
        $script:PlayerMap[$lbl] = $p
        [void]$cmbPlayer.Items.Add($lbl)
    }
    $cmbPlayer.SelectedIndex = 0
}

function Refresh-RoundChecklist {
    $roundList.Items.Clear()
    $script:RoundIndexMap = @{}
    $script:PlayerKillsByRound = @{}
    if ($null -eq $script:Parsed) {
        $lblRoundEmpty.Visible = $true
        $lblRoundEmpty.BringToFront()
        Update-ConvertButtonLabel 0
        return
    }

    $selPlayer = if ($cmbPlayer.SelectedIndex -gt 0 -and $script:PlayerMap.ContainsKey([string]$cmbPlayer.SelectedItem)) { $script:PlayerMap[[string]$cmbPlayer.SelectedItem] } else { $null }
    $rSet = New-Object 'System.Collections.Generic.SortedSet[int]'
    foreach ($r in @($script:Parsed.rounds)) { if ($r -and [int]$r.roundNumber -ge 1) { [void]$rSet.Add([int]$r.roundNumber) } }
    foreach ($k in @($script:Parsed.kills)) {
        if (-not $k) { continue }
        $rn = [int]$k.roundNumber
        if ($rn -ge 1) { [void]$rSet.Add($rn) }
        if ($null -eq $selPlayer -or ([string]$k.killer.steam64Id -eq [string]$selPlayer.steam64Id)) {
            if (-not $script:PlayerKillsByRound.ContainsKey($rn)) { $script:PlayerKillsByRound[$rn] = New-Object System.Collections.ArrayList }
            [void]$script:PlayerKillsByRound[$rn].Add($k)
        }
    }
    foreach ($rn in $rSet) {
        $txt = "回合 $rn"
        if ($script:PlayerKillsByRound.ContainsKey($rn) -and $script:PlayerKillsByRound[$rn].Count -gt 0) {
            $ks = @($script:PlayerKillsByRound[$rn].ToArray() | Sort-Object tick)
            $brief = @($ks | Select-Object -First 3 | ForEach-Object { "$(if ($null -eq $selPlayer) { "$($_.killer.name) " })[$($_.weapon)]->$($_.victim.name)" }) -join ', '
            if ($ks.Count -gt 3) { $brief += ' ...' }
            $txt = "回合 $rn  ·  $($ks.Count) 杀 ($brief)"
        }
        $idx = $roundList.Items.Add($txt, $false)
        $script:RoundIndexMap[$idx] = $rn
    }
    $isEmpty = ($roundList.Items.Count -eq 0)
    $lblRoundEmpty.Visible = $isEmpty
    if ($isEmpty) { $lblRoundEmpty.BringToFront() }
    Update-ConvertButtonLabel 0
}

function Invoke-ParseSelectedDemo([string]$DemoPath) {
    if ([string]::IsNullOrWhiteSpace($DemoPath) -or -not (Test-Path -LiteralPath $DemoPath -PathType Leaf)) {
        [System.Windows.Forms.MessageBox]::Show('请选择一个存在的 CS:GO .dem 文件。', '文件不存在') | Out-Null
        return
    }
    $btnParseDemo.Enabled = $false; $btnBrowseDemo.Enabled = $false
    $lblProgress.Text = '正在解析 CS:GO Demo…'
    Set-ProgressBar 25
    $tmpJson = Join-Path ([IO.Path]::GetTempPath()) ('csgo2cs2_parse_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.json')
    try {
        Add-Log "正在解析：$(Split-Path $DemoPath -Leaf)"
        $parserJs = Join-Path $script:Root 'src\parse-csgo-demo.js'
        [void](Invoke-Node @($parserJs, $DemoPath, $tmpJson) 120)
        Set-ProgressBar 80
        $script:Parsed = [IO.File]::ReadAllText($tmpJson, [Text.Encoding]::UTF8) | ConvertFrom-Json
        $srcMap = [string]$script:Parsed.header.mapName
        $netProto = if ($script:Parsed.PSObject.Properties['networkProtocol']) { [int]$script:Parsed.networkProtocol } else { 0 }
        $yr = Get-CsgoDemoYearEstimate $netProto
        $yrTag = if ($yr) { " (~${yr}年)" } else { '' }
        $lblDemoMeta.Text = "地图：$srcMap$yrTag | 回合：$($script:Parsed.roundsPlayed) | 选手：$($script:Parsed.players.Count) | 击杀：$($script:Parsed.kills.Count)"
        Populate-PlayerAndRoundLists
        Refresh-RoundChecklist
        Sync-TargetMapSelector
        Refresh-AvatarSummaryLabel
        Add-Log "解析完成：地图 $srcMap$yrTag，共 $($script:Parsed.roundsPlayed) 回合 / $($script:Parsed.kills.Count) 次击杀。"
        $lblProgress.Text = '解析完成，请勾选要转换导出的回合。'
        Set-ProgressBar 0
    } catch {
        $script:Parsed = $null
        Add-Log "解析失败：$($_.Exception.Message)"
        $lblProgress.Text = '解析失败'
        Set-ProgressBar 0
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '解析失败', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    } finally {
        Remove-Item -LiteralPath $tmpJson -Force -ErrorAction SilentlyContinue
        $btnParseDemo.Enabled = $true; $btnBrowseDemo.Enabled = $true
        Update-ConvertButtonLabel
    }
}

function Set-ConvertUiBusy([bool]$Busy) {
    $script:IsConverting = $Busy
    $btnBrowseDemo.Enabled = -not $Busy; $btnParseDemo.Enabled = -not $Busy
    $btnAvatars.Enabled = -not $Busy; $btnCs2Path.Enabled = -not $Busy; $btnEnvSetup.Enabled = -not $Busy
    $cmbTargetMap.Enabled = -not $Busy; $txtTargetMap.Enabled = -not $Busy; $cmbSmokeMode.Enabled = -not $Busy
    $cmbPlayer.Enabled = -not $Busy; $btnPickHl.Enabled = -not $Busy; $btnPickAll.Enabled = -not $Busy; $btnPickNone.Enabled = -not $Busy
    $roundList.Enabled = -not $Busy
    if ($Busy) {
        $btnConvert.Primary = $false
        $btnConvert.DangerHover = $true
        $btnConvert.StatusTone = 2
        $btnConvert.Text = '停止转换'
        $btnConvert.Enabled = $true
    } else {
        $btnConvert.StatusTone = 0
        $btnConvert.DangerHover = $false
        $btnConvert.Primary = $true
        Update-ConvertButtonLabel
    }
}

function Invoke-ConvertAndExport {
    if ($script:IsConverting) {
        $script:CancelRequested = $true
        $btnConvert.Enabled = $false
        $btnConvert.Text = '正在停止…'
        Add-Log '已请求取消转换，正在停止进程并安全恢复 gameinfo.gi…'
        return
    }
    if ($null -eq $script:Parsed) {
        [System.Windows.Forms.MessageBox]::Show('请先选择并解析一个 CS:GO .dem 文件。', '未解析 Demo') | Out-Null; return
    }
    $pickedRounds = New-Object 'System.Collections.Generic.List[int]'
    for ($i = 0; $i -lt $roundList.Items.Count; $i++) {
        if ($roundList.GetItemChecked($i)) { [void]$pickedRounds.Add([int]$script:RoundIndexMap[$i]) }
    }
    if ($pickedRounds.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show('请至少勾选 1 个回合。', '未选择回合') | Out-Null; return
    }

    $srcMap = if ($script:Parsed.header -and $script:Parsed.header.PSObject.Properties['mapName']) { [string]$script:Parsed.header.mapName } else { '' }
    $netProto = if ($script:Parsed.PSObject.Properties['networkProtocol']) { [int]$script:Parsed.networkProtocol } else { 0 }
    $eraInfo = Get-CsgoDemoMapEraInfo $srcMap $netProto
    $effMap = if (-not [string]::IsNullOrWhiteSpace($txtTargetMap.Text)) { $txtTargetMap.Text.Trim() } else { [string]$eraInfo.defaultTarget }
    $missCtx = Resolve-Cs2MissingMapActionContext $effMap $srcMap $eraInfo
    if (-not [string]::IsNullOrWhiteSpace($effMap) -and -not $missCtx.exists) {
        $wRes = Show-Cs2MissingMapWarningDialog $missCtx $form
        if ($wRes.action -eq 'official' -and $missCtx.officialExists) {
            $effMap = [string]$missCtx.officialMap
            $txtTargetMap.Text = $effMap
            Refresh-MapWarningAndStatus
        } else { return }
    }

    $envSt = Get-Cs2ReplayEnvironmentStatus
    if (-not $envSt.allReady) {
        $ans = [System.Windows.Forms.MessageBox]::Show("CS2 跨引擎插件环境缺少：$($envSt.missingComponents -join '、')。`r`n是否立即自动下载并编译安装？", '准备 CS2 环境', [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Question)
        if ($ans -ne [Windows.Forms.DialogResult]::Yes) { return }
        if ($envSt.cs2Running) { [System.Windows.Forms.MessageBox]::Show('检测到 cs2.exe 正在运行，请先关闭 CS2 后再安装环境。', 'CS2 运行中') | Out-Null; return }
        Set-ConvertUiBusy $true
        Set-ProgressBar 15
        try {
            $lblProgress.Text = '正在安装 Metamod + CounterStrikeSharp + DemoTracer…'
            $r1 = Invoke-Cs2ReplayEnvAction 'install' @{} 300 { param($ln, $isErr) if ($ln) { Add-Log "[环境] $ln" } }
            if ($r1.exitCode -ne 0) { throw "插件安装失败（退出码 $($r1.exitCode)）" }
            Set-ProgressBar 55
            $lblProgress.Text = '正在编译 CsgoHighlightDirector 插件…'
            $r2 = Invoke-Cs2ReplayEnvAction 'build-director' @{} 180 { param($ln, $isErr) if ($ln) { Add-Log "[编译] $ln" } }
            if ($r2.exitCode -ne 0) { throw "导演插件编译失败（退出码 $($r2.exitCode)）" }
            Update-EnvStatusButton
            Set-ProgressBar 0
        } catch {
            Add-Log "安装环境失败：$($_.Exception.Message)"
            Set-ProgressBar 0
            [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '环境安装失败') | Out-Null
            Set-ConvertUiBusy $false; return
        }
        Set-ConvertUiBusy $false
    }

    if (Get-Process -Name 'cs2' -ErrorAction SilentlyContinue | Select-Object -First 1) {
        $closeAns = [System.Windows.Forms.MessageBox]::Show('导出 CS2 Demo 需要启动独占的 CS2 Dedicated CSTV 进程，是否立即关闭当前正在运行的 CS2？', '关闭 CS2', [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Question)
        if ($closeAns -ne [Windows.Forms.DialogResult]::Yes) { return }
        foreach ($rem in @(Get-Process -Name 'cs2' -ErrorAction SilentlyContinue)) { Stop-Process -Id $rem.Id -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Milliseconds 800
    }

    $outDir = if (-not [string]::IsNullOrWhiteSpace($txtOutputDir.Text)) { $txtOutputDir.Text.Trim() } else { Join-Path $script:Root 'output' }
    New-Item -ItemType Directory -Force -Path $outDir | Out-Null
    Save-AppSettings
    Save-SavedMapProfile $script:CurrentEraKey $effMap $cmbSmokeMode.SelectedIndex

    $smokeModes = @('smart', 'csgo18', 'cs2native')
    $smokeMode = $smokeModes[[math]::Max(0, [math]::Min(2, $cmbSmokeMode.SelectedIndex))]
    $sourceDemoPath = (Resolve-Path -LiteralPath $txtDemo.Text).Path
    $avatarsDir = Get-Cs2AvatarsDirectory $sourceDemoPath
    $cs2Root = Get-Cs2InstallRootDirectory
    $cs2MapsDir = Join-Path $cs2Root 'game\csgo\maps'
    $exporterJs = Join-Path $script:Root 'src\export-csgo-to-dtr.js'

    $producedDemos = New-Object 'System.Collections.Generic.List[string]'
    $pendingJobs = New-Object System.Collections.ArrayList
    $batchSpecPath = ''
    $wasCancelled = $false
    $script:CancelRequested = $false
    Set-ConvertUiBusy $true
    Set-ProgressBar 8

    try {
        for ($i = 0; $i -lt $pickedRounds.Count; $i++) {
            $rn = [int]$pickedRounds[$i]
            $paths = Get-OutputPaths $sourceDemoPath $rn $outDir
            New-Item -ItemType Directory -Force -Path $paths.replaysDir | Out-Null

            if ((-not $chkOverwrite.Checked) -and (Test-Path -LiteralPath $paths.outputDemoPath -PathType Leaf) -and (Get-Item -LiteralPath $paths.outputDemoPath).Length -gt 102400) {
                Add-Log "回合 $rn：复用已存在导出文件 $($paths.outputDemoPath)"
                [void]$producedDemos.Add($paths.outputDemoPath)
                continue
            }

            $pct1 = [int][Math]::Round(10 + 35 * ($i / [double][Math]::Max(1, $pickedRounds.Count)))
            Set-ProgressBar $pct1
            $lblProgress.Text = "阶段 1/2：正在导出回合 $rn 轨迹与导演脚本 ($($i + 1)/$($pickedRounds.Count))…"
            Add-Log "阶段 1/2：导出回合 $rn -> 目标地图 $effMap (smoke=$smokeMode)"
            $exArgs = @(
                $exporterJs, '--demo', $sourceDemoPath, '--round', "$rn", '--out', $paths.dtrPath, '--director', $paths.directorPath,
                '--target-map', $effMap, '--cs2-root', $cs2Root, '--cs2-maps-dir', $cs2MapsDir,
                '--avatars-dir', $avatarsDir, '--smoke-mode', $smokeMode, '--verify'
            )
            if ($chkFetchAvatars.Checked) { $exArgs += '--fetch-steam-avatars' }
            [void](Invoke-Node $exArgs 240 { param($ln, $isErr) if ($ln -match '^\[|error|warn') { Add-Log "[导出 R$rn] $ln" } })
            [void]$pendingJobs.Add([pscustomobject]@{ round = $rn; dtrPath = $paths.dtrPath; directorPath = $paths.directorPath; outputDemo = $paths.outputDemoPath })
        }

        if ($pendingJobs.Count -eq 1) {
            $job = $pendingJobs[0]
            Set-ProgressBar 50
            $lblProgress.Text = "阶段 2/2：正在启动 CS2 Dedicated 录制回合 $($job.round)（约 1 分钟）…"
            Add-Log "阶段 2/2：启动 CS2 Dedicated CSTV 录制回合 $($job.round) -> $($job.outputDemo)"
            $recRes = Invoke-Cs2ReplayEnvAction 'record-demo' @{
                DtrPath = $job.dtrPath; DirectorPath = $job.directorPath; OutputDemo = $job.outputDemo
                Round = $job.round; Map = $effMap
            } 360 {
                param($ln, $isErr)
                if ($ln -match '^\[CSD|\[DTR|GROUND_BAKE|RECORDED_CS2_DEMO=|gameinfo\.gi:|Starting CS2|Error|Exception') { Add-Log "[CS2 R$($job.round)] $ln" }
                if ($ln -match '^\[CSD PROBE') { Set-ProgressBar 62; $lblProgress.Text = '阶段 2/2：正在采样 CS2 地面高度并重烘焙…' }
                elseif ($ln -match '^\[CSD START\]') { Set-ProgressBar 78; $lblProgress.Text = "阶段 2/2：回合 $($job.round) 实时录制中…" }
                elseif ($ln -match '^\[CSD DONE\]') { Set-ProgressBar 92 }
            }
            if ($recRes.exitCode -ne 0 -or -not (Test-Path -LiteralPath $job.outputDemo -PathType Leaf)) {
                $tail = (@($recRes.errorLines) + @($recRes.outputLines) | Select-Object -Last 6) -join ' | '
                throw "CS2 Dedicated 录制回合 $($job.round) 失败（退出码 $($recRes.exitCode)）：$tail"
            }
            [void]$producedDemos.Add($job.outputDemo)
        } elseif ($pendingJobs.Count -ge 2) {
            $batchSpecPath = Join-Path (Join-Path $script:Root 'tools\cs2-replay-cache\replays') ('batch_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.json')
            [IO.File]::WriteAllText($batchSpecPath, ($pendingJobs.ToArray() | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding($false)))
            Set-ProgressBar 50
            $lblProgress.Text = "阶段 2/2：正在批量复用 CS2 Dedicated 录制 $($pendingJobs.Count) 个回合…"
            Add-Log "阶段 2/2：启动 CS2 Dedicated 批量录制（共 $($pendingJobs.Count) 回合）…"
            $recRes = Invoke-Cs2ReplayEnvAction 'record-batch' @{ BatchSpecPath = $batchSpecPath; Map = $effMap } (180 + 180 * $pendingJobs.Count) {
                param($ln, $isErr)
                if ($ln -match '^\[CSD|\[DTR|GROUND_BAKE|Batch \(|RECORDED_CS2_DEMO=|gameinfo\.gi:|Error|Exception') { Add-Log "[CS2 批量] $ln" }
                if ($ln -match '^Batch \((\d+)/(\d+)\): recording round (\d+)') {
                    $bCur = [int]$matches[1]; $bTot = [Math]::Max(1, [int]$matches[2])
                    Set-ProgressBar ([int][Math]::Round(52 + 42 * (($bCur - 1) / [double]$bTot)))
                    $lblProgress.Text = "阶段 2/2：批量录制 $($matches[1])/$($matches[2])（回合 $($matches[3])）…"
                }
            }
            if ($recRes.exitCode -ne 0) {
                $tail = (@($recRes.errorLines) + @($recRes.outputLines) | Select-Object -Last 6) -join ' | '
                throw "CS2 Dedicated 批量录制失败（退出码 $($recRes.exitCode)）：$tail"
            }
            foreach ($job in $pendingJobs) {
                if (-not (Test-Path -LiteralPath $job.outputDemo -PathType Leaf)) { throw "缺少导出文件：$($job.outputDemo)" }
                [void]$producedDemos.Add($job.outputDemo)
            }
        }
    } catch [System.OperationCanceledException] {
        $wasCancelled = $true; Add-Log $_.Exception.Message
        foreach ($rem in @(Get-Process -Name 'cs2' -ErrorAction SilentlyContinue)) { Stop-Process -Id $rem.Id -Force -ErrorAction SilentlyContinue }
    } catch {
        $errMsg = $_.Exception.Message
        Add-Log "导出失败：$errMsg"
        if ($effMap -match '^(?:workshop[:/])?(\d{6,})$' -and -not (Test-Cs2MapInstalled $effMap).exists) {
            [void](Show-Cs2MissingMapWarningDialog (Resolve-Cs2MissingMapActionContext $effMap $srcMap $eraInfo) $form)
        } else {
            [System.Windows.Forms.MessageBox]::Show($errMsg, '导出失败', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        }
    } finally {
        if ($batchSpecPath) { Remove-Item -LiteralPath $batchSpecPath -Force -ErrorAction SilentlyContinue }
        try {
            if ((Get-Cs2ReplayEnvironmentStatus).gameInfoEnabled) {
                foreach ($rem in @(Get-Process -Name 'cs2' -ErrorAction SilentlyContinue)) { Stop-Process -Id $rem.Id -Force -ErrorAction SilentlyContinue }
                [void](Invoke-Cs2ReplayEnvAction 'disable' @{} 30)
            }
        } catch {}
        $script:CancelRequested = $false; $btnConvert.Enabled = $true; Set-ConvertUiBusy $false
        Update-EnvStatusButton
    }

    if (-not $wasCancelled -and $producedDemos.Count -gt 0) {
        Set-ProgressBar 100
        $lblProgress.Text = "导出完成！共生成 $($producedDemos.Count) 个 CS2 DEM（播放请设 cl_demo_predict 0）"
        Add-Log "✓ 导出完成（共 $($producedDemos.Count) 个）。重要提醒：直接在 CS2 观看/录制请先控制台输入 cl_demo_predict 0 关闭 TrueView。"
        [void](Show-ExportCompleteDialog $producedDemos.ToArray() $outDir $form)
    } elseif ($wasCancelled) {
        Set-ProgressBar 0
        $lblProgress.Text = '已取消导出'
    } else {
        Set-ProgressBar 0
        $lblProgress.Text = '导出未完成'
    }
}

# ---- Event Bindings ----
$form.Add_DragEnter({ if ($_.Data.GetDataPresent([Windows.Forms.DataFormats]::FileDrop)) { $_.Effect = 'Copy' } })
$form.Add_DragDrop({
    $files = @($_.Data.GetData([Windows.Forms.DataFormats]::FileDrop))
    $dem = $files | Where-Object { $_ -match '\.dem$' } | Select-Object -First 1
    if ($dem) { $txtDemo.Text = $dem; Invoke-ParseSelectedDemo $dem }
})
$btnCopyPredict.Add_Click({
    if (-not $ValidateUi) { try { [Windows.Forms.Clipboard]::SetText('cl_demo_predict 0') } catch {} }
    $btnCopyPredict.Text = '✓ 已复制 cl_demo_predict 0'
    $btnCopyPredict.StatusTone = 1
    if (-not $ValidateUi) { $script:CopyPredictTimer.Stop(); $script:CopyPredictTimer.Start() }
})
$txtDemo.Add_TextChanged({ $script:UiToolTip.SetToolTip($txtDemo, $txtDemo.Text) })
$txtOutputDir.Add_TextChanged({ $script:UiToolTip.SetToolTip($txtOutputDir, $txtOutputDir.Text) })
$btnBrowseDemo.Add_Click({
    $ofd = New-Object Windows.Forms.OpenFileDialog; $ofd.Filter = 'CS:GO Demo (*.dem)|*.dem|所有文件|*.*'
    if ($ofd.ShowDialog($form) -eq [Windows.Forms.DialogResult]::OK) { $txtDemo.Text = $ofd.FileName; Invoke-ParseSelectedDemo $ofd.FileName }
})
$lblRoundEmpty.Add_Click({ if (-not $ValidateUi) { $btnBrowseDemo.PerformClick() } })
$btnParseDemo.Add_Click({ Invoke-ParseSelectedDemo $txtDemo.Text })
$cmbPlayer.Add_SelectedIndexChanged({ Refresh-RoundChecklist })
$roundList.Add_ItemCheck({
    param($s, $e)
    $delta = if ($e.NewValue -eq [Windows.Forms.CheckState]::Checked -and $e.CurrentValue -ne [Windows.Forms.CheckState]::Checked) { 1 }
             elseif ($e.NewValue -ne [Windows.Forms.CheckState]::Checked -and $e.CurrentValue -eq [Windows.Forms.CheckState]::Checked) { -1 }
             else { 0 }
    Update-ConvertButtonLabel ($roundList.CheckedItems.Count + $delta)
})
$btnPickHl.Add_Click({
    $thresh = 3; $has3 = $false
    foreach ($rn in $script:PlayerKillsByRound.Keys) { if ($script:PlayerKillsByRound[$rn].Count -ge 3) { $has3 = $true; break } }
    if (-not $has3) { $thresh = 1 }
    for ($i = 0; $i -lt $roundList.Items.Count; $i++) {
        $rn = [int]$script:RoundIndexMap[$i]
        $kc = if ($script:PlayerKillsByRound.ContainsKey($rn)) { $script:PlayerKillsByRound[$rn].Count } else { 0 }
        $roundList.SetItemChecked($i, ($kc -ge $thresh))
    }
    Update-ConvertButtonLabel
})
$btnPickAll.Add_Click({ for ($i = 0; $i -lt $roundList.Items.Count; $i++) { $roundList.SetItemChecked($i, $true) }; Update-ConvertButtonLabel })
$btnPickNone.Add_Click({ for ($i = 0; $i -lt $roundList.Items.Count; $i++) { $roundList.SetItemChecked($i, $false) }; Update-ConvertButtonLabel })

$cmbTargetMap.Add_SelectedIndexChanged({
    if ($script:SuppressMapEvents) { return }
    if ($cmbTargetMap.SelectedIndex -ge 0 -and $cmbTargetMap.SelectedIndex -lt $script:MapChoiceTokens.Count) {
        $txtTargetMap.Text = $script:MapChoiceTokens[$cmbTargetMap.SelectedIndex]
        Save-SavedMapProfile $script:CurrentEraKey $txtTargetMap.Text $cmbSmokeMode.SelectedIndex
        Refresh-MapWarningAndStatus
    }
})
$txtTargetMap.Add_TextChanged({ if (-not $script:SuppressMapEvents) { Refresh-MapWarningAndStatus } })
$txtTargetMap.Add_LostFocus({ if (-not $script:SuppressMapEvents -and $script:Parsed) { Save-SavedMapProfile $script:CurrentEraKey $txtTargetMap.Text $cmbSmokeMode.SelectedIndex } })
$cmbSmokeMode.Add_SelectedIndexChanged({ if (-not $script:SuppressMapEvents -and $script:Parsed) { Save-SavedMapProfile $script:CurrentEraKey $txtTargetMap.Text $cmbSmokeMode.SelectedIndex } })

$openWsAction = {
    if ($null -ne $script:CurrentMissingCtx -and $script:CurrentMissingCtx.workshopUrl -and (-not $ValidateUi)) {
        try { Start-Process ([string]$script:CurrentMissingCtx.workshopUrl) } catch {}
    }
}
$refreshMapAction = {
    $script:Cs2WorkshopVpkNameCache.Clear()
    $cur = $txtTargetMap.Text.Trim()
    if ($null -ne $script:Parsed) { Sync-TargetMapSelector; if ($cur) { $txtTargetMap.Text = $cur } }
    Refresh-MapWarningAndStatus
}
$btnWarnWs.Add_Click($openWsAction)
$btnReadyWs.Add_Click($openWsAction)
$btnWarnOff.Add_Click({
    if ($null -ne $script:CurrentMissingCtx -and $script:CurrentMissingCtx.officialExists) {
        $txtTargetMap.Text = [string]$script:CurrentMissingCtx.officialMap
        Save-SavedMapProfile $script:CurrentEraKey $txtTargetMap.Text $cmbSmokeMode.SelectedIndex
        Refresh-MapWarningAndStatus
    }
})
$btnWarnRefresh.Add_Click($refreshMapAction)
$btnReadyRefresh.Add_Click($refreshMapAction)

$lblVacBadge.Add_Click({
    $st = Get-Cs2ReplayEnvironmentStatus
    if (-not $st.gameInfoEnabled) { return }
    if ($st.cs2Running) {
        [System.Windows.Forms.MessageBox]::Show('检测到 cs2.exe 正在运行，请先关闭 CS2 再恢复 VAC 安全状态。', 'CS2 运行中') | Out-Null
        return
    }
    try {
        [void](Invoke-Cs2ReplayEnvAction 'disable' @{} 30)
        Refresh-VacBadge
        Add-Log '已手动清理 gameinfo.gi，恢复 VAC 安全隔离状态。'
    } catch {
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '恢复失败') | Out-Null
    }
})

$btnAvatars.Add_Click({
    if ($null -eq $script:Parsed) { [System.Windows.Forms.MessageBox]::Show('请先解析一个 CS:GO Demo。', '提示') | Out-Null; return }
    Show-AvatarManagerDialog $form
    Refresh-AvatarSummaryLabel
})
$btnPickOutDir.Add_Click({
    $fbd = New-Object Windows.Forms.FolderBrowserDialog
    if (Test-Path -LiteralPath $txtOutputDir.Text) { $fbd.SelectedPath = $txtOutputDir.Text }
    if ($fbd.ShowDialog($form) -eq [Windows.Forms.DialogResult]::OK) { $txtOutputDir.Text = $fbd.SelectedPath; Save-AppSettings }
})
$btnOpenOutDir.Add_Click({
    $d = if ($txtOutputDir.Text.Trim()) { $txtOutputDir.Text.Trim() } else { Join-Path $script:Root 'output' }
    New-Item -ItemType Directory -Force -Path $d | Out-Null
    if (-not $ValidateUi) { Start-Process explorer.exe $d }
})
$btnCs2Path.Add_Click({
    $ofd = New-Object Windows.Forms.OpenFileDialog; $ofd.Filter = 'cs2.exe|cs2.exe|所有文件|*.*'
    if ($ofd.ShowDialog($form) -eq [Windows.Forms.DialogResult]::OK) {
        $script:Settings.cs2ExePath = $ofd.FileName; Save-AppSettings
        Update-EnvStatusButton; if ($script:Parsed) { Sync-TargetMapSelector }
        Add-Log "已设置 CS2 路径：$($ofd.FileName)"
    }
})
$btnEnvSetup.Add_Click({
    $st = Get-Cs2ReplayEnvironmentStatus
    if ($st.cs2Running) { [System.Windows.Forms.MessageBox]::Show('检测到 cs2.exe 正在运行，请先关闭 CS2 再安装或修复插件。', 'CS2 运行中') | Out-Null; return }
    $msg = if ($st.allReady) { 'CS2 插件环境已就绪（gameinfo.gi 保持 VAC 安全隔离）。是否重新校验/重新编译 CsgoHighlightDirector？' } else { "检测到缺少以下组件：$($st.missingComponents -join '、')。是否立即下载并安装？" }
    if ([System.Windows.Forms.MessageBox]::Show($msg, 'CS2 跨引擎环境管理', [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Question) -ne [Windows.Forms.DialogResult]::Yes) { return }
    Set-ConvertUiBusy $true
    Set-ProgressBar 20
    try {
        $lblProgress.Text = '正在安装/校验 CS2 插件环境…'
        $r1 = Invoke-Cs2ReplayEnvAction 'install' @{} 300 { param($ln, $e) if ($ln) { Add-Log "[环境] $ln" } }
        if ($r1.exitCode -ne 0) { throw "插件安装失败（退出码 $($r1.exitCode)）" }
        Set-ProgressBar 65
        $r2 = Invoke-Cs2ReplayEnvAction 'build-director' @{} 180 { param($ln, $e) if ($ln) { Add-Log "[编译] $ln" } }
        if ($r2.exitCode -ne 0) { throw "导演插件编译失败（退出码 $($r2.exitCode)）" }
        Update-EnvStatusButton; Set-ProgressBar 0; $lblProgress.Text = 'CS2 插件环境就绪'
        [System.Windows.Forms.MessageBox]::Show('CS2 插件环境已安装并验证就绪！', '完成') | Out-Null
    } catch {
        Add-Log "环境安装失败：$($_.Exception.Message)"
        Set-ProgressBar 0
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '失败') | Out-Null
    } finally { Set-ConvertUiBusy $false }
})
$btnTheme.Add_Click({
    $script:ThemeMode = if ($script:ThemeMode -eq 'dark') { 'light' } else { 'dark' }
    $script:Theme = Get-UiTheme $script:ThemeMode
    Sync-Palette
    Apply-UiTheme
    Save-AppSettings
})
$btnClearLog.Add_Click({ $txtLog.Clear() })
$btnConvert.Add_Click({ Invoke-ConvertAndExport })

Update-EnvStatusButton
Refresh-MapWarningAndStatus
Update-ConvertButtonLabel
$initSt = Get-Cs2ReplayEnvironmentStatus
$cs2LogHint = if (-not [string]::IsNullOrWhiteSpace($initSt.cs2ExePath)) { "已识别 CS2：$($initSt.cs2ExePath)" } else { '未自动检测到 cs2.exe，请点击右上角手动指定' }
Add-Log "就绪 · $cs2LogHint"
Add-Log '提示：观看/录制转换后的 CS2 Demo 时，请在游戏控制台执行 cl_demo_predict 0 关闭 TrueView。'

# ---- Self-Validation Suite (--validate-ui) ----
if ($ValidateUi) {
    $script:ValidateOkMsg = ''
    $script:ValidateFailErr = $null
    $form.Add_Shown({
        try {
            [CSGO2CS2App.WindowGlass]::Apply($form.Handle, ($script:ThemeMode -eq 'dark'))
            # 0. Verify Icon + Initial Empty States + Live Theme Toggle
            if ($null -eq $form.Icon) { throw 'Custom application icon failed to load.' }
            if (-not $mapReadyCard.Visible -or $mapWarnBanner.Visible) { throw 'Initial Map Ready Card visibility mismatch.' }
            if (-not $lblRoundEmpty.Visible) { throw 'Round checklist empty overlay must be visible initially.' }
            $origTheme = $script:ThemeMode
            $btnTheme.PerformClick()
            if ($script:ThemeMode -eq $origTheme) { throw 'Live theme toggle failed to switch mode.' }
            $btnTheme.PerformClick()
            if ($script:ThemeMode -ne $origTheme) { throw 'Live theme toggle failed to restore mode.' }

            # 1. Verify TrueView reminder
            if ($lblTvBanner.Text -notmatch 'cl_demo_predict 0' -or -not $tvBanner.Visible) {
                throw 'TrueView cl_demo_predict 0 reminder banner missing.'
            }
            $btnCopyPredict.PerformClick()
            if ($btnCopyPredict.Text -notmatch '已复制') { throw 'Copy cl_demo_predict 0 button did not respond.' }

            # 2. Verify Year-Matched Era Catalog
            $eCache = Get-CsgoDemoMapEraInfo 'de_cache' 13541
            $eDust  = Get-CsgoDemoMapEraInfo 'de_dust2' 13551
            if ($eCache.defaultTarget -ne 'workshop:3328271311' -or $eDust.defaultTarget -ne 'workshop:3152330869') {
                throw "Year era check failed: cache=$($eCache.defaultTarget) dust=$($eDust.defaultTarget)"
            }

            # 3. Verify Missing-Map Dialog & Fallback Context
            $mCtxDust = Resolve-Cs2MissingMapActionContext 'workshop:999999999' 'de_dust2' $eDust
            if ($mCtxDust.exists -or $mCtxDust.workshopUrl -ne 'https://steamcommunity.com/sharedfiles/filedetails/?id=999999999') {
                throw 'Missing map context check failed.'
            }
            $rWs = Show-Cs2MissingMapWarningDialog $mCtxDust $form { param($d,$h,$b,$bW,$bO,$bC) $bW.PerformClick() }
            if ($rWs.action -ne 'workshop' -or $rWs.openedUrl -ne 'https://steamcommunity.com/sharedfiles/filedetails/?id=999999999') {
                throw 'Show-Cs2MissingMapWarningDialog workshop click check failed.'
            }
            $mCtxNone = Resolve-Cs2MissingMapActionContext 'workshop:999999999' 'de_nonexistent_map_test'
            $rNo = Show-Cs2MissingMapWarningDialog $mCtxNone $form {
                param($d,$h,$b,$bW,$bO,$bC)
                if ($bO.Enabled) { throw 'Official button must be disabled for nonexistent CS2 map.' }
                $bC.PerformClick()
            }
            if ($rNo.action -ne 'cancel') { throw 'Missing-map cancel action check failed.' }

            # 4. Verify Pure .NET GDI+ Avatar Pipeline
            $tmpSrc = Join-Path ([IO.Path]::GetTempPath()) ('cs2av_val_src_' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.png')
            $tmpDst = Join-Path ([IO.Path]::GetTempPath()) ('cs2av_val_dst_' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.png')
            try {
                $bmp = New-Object Drawing.Bitmap(128, 128, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
                $g = [Drawing.Graphics]::FromImage($bmp)
                try { $g.Clear([Drawing.Color]::Transparent); $br = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(255, 255, 200, 0)); try { $g.FillRectangle($br, 24, 24, 80, 80) } finally { $br.Dispose() } } finally { $g.Dispose() }
                $bmp.Save($tmpSrc, [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
                [void](Convert-ImageToCs2AvatarPng $tmpSrc $tmpDst)
                $info = Get-Item -LiteralPath $tmpDst
                if ($info.Length -le 8 -or $info.Length -gt 16384) { throw "Avatar PNG size invalid: $($info.Length)" }
                $outImg = New-Object Drawing.Bitmap($tmpDst)
                try { if ($outImg.Width -ne 64 -or $outImg.Height -ne 64 -or $outImg.GetPixel(0,0).A -ne 255 -or $outImg.GetPixel(0,0).R -ne 0) { throw 'Avatar PNG black pad check failed.' } }
                finally { $outImg.Dispose() }
            } finally { Remove-Item -LiteralPath $tmpSrc, $tmpDst -Force -ErrorAction SilentlyContinue }

            # 5. Verify Mock Parsed Demo, Inline Missing Map Banner, Empty State Toggle, Convert Label, Avatar Dialog, Export Dialog & Live Streaming
            $p1 = [pscustomobject]@{ id='76561198034202275'; name='s1mple'; steam64Id='76561198034202275'; teamNumber=3 }
            $p2 = [pscustomobject]@{ id='76561198000000002'; name='Enemy';  steam64Id='76561198000000002'; teamNumber=2 }
            $script:Parsed = [pscustomobject]@{
                game='csgo'; demoName='mock_cache_2016'; networkProtocol=13541; roundsPlayed=14
                header=[pscustomobject]@{ mapName='de_nonexistent_map_test' }
                players=@($p1, $p2)
                kills=@([pscustomobject]@{ tick=1000; roundNumber=14; killer=$p1; victim=$p2; weapon='awp' })
                rounds=@([pscustomobject]@{ roundNumber=14; startTick=500; freezeEndTick=700; endTick=2000 })
            }
            Populate-PlayerAndRoundLists; Refresh-RoundChecklist; Sync-TargetMapSelector; Refresh-AvatarSummaryLabel
            if (-not $mapWarnBanner.Visible -or $mapReadyCard.Visible) { throw 'Inline missing-map banner/ready-card mutual exclusion failed.' }
            if ($lblRoundEmpty.Visible) { throw 'Round empty overlay must hide when rounds are loaded.' }
            $btnPickAll.PerformClick()
            if ($roundList.CheckedItems.Count -ne 1 -or ($btnConvert.Text -notmatch '已选 1 回合')) { throw 'Round checklist select-all or button count failed.' }
            Show-AvatarManagerDialog $form { param($d,$gAv,$bCls) if ($gAv.Rows.Count -ne 2) { throw 'Avatar manager row count mismatch.' }; $bCls.PerformClick() }
            $cpCmd = Show-ExportCompleteDialog @('C:\mock\csgo2cs2_r14.dem') 'C:\mock' $form {
                param($d,$lblTv,$bCp,$bOk)
                if ($lblTv.Text -notmatch 'TrueView') { throw 'Export complete dialog missing TrueView warning.' }
                $bCp.PerformClick(); $bOk.PerformClick()
            }
            if ($cpCmd -notmatch 'cl_demo_predict 0') { throw "Export complete copy cmd mismatch: $cpCmd" }

            $streamLines = New-Object 'System.Collections.Generic.List[string]'
            $sRes = Invoke-ProcessStreaming 'cmd.exe' @('/c', 'echo STREAM_OK_1&echo STREAM_OK_2') 15 { param($ln, $isErr) [void]$streamLines.Add($ln) }
            if ($sRes.exitCode -ne 0 -or $streamLines.Count -lt 2) { throw "Live streaming check failed: count=$($streamLines.Count)" }

            $script:ValidateOkMsg = "UI validation OK: roundItems=$($roundList.Items.Count) mapWarn=$($mapWarnBanner.Visible) tvWarn=True streamLines=$($streamLines.Count) iconOk=True"
        } catch {
            $script:ValidateFailErr = $_.Exception.ToString()
            [Environment]::ExitCode = 1
        } finally {
            $form.Close()
        }
    })
    [void]$form.ShowDialog()
    if (-not [string]::IsNullOrWhiteSpace($script:ValidateFailErr)) { throw $script:ValidateFailErr }
    if ([string]::IsNullOrWhiteSpace($script:ValidateOkMsg)) { throw 'Validation did not reach completion.' }
    Write-Output $script:ValidateOkMsg
    exit 0
} else {
    $form.Add_Shown({ [CSGO2CS2App.WindowGlass]::Apply($form.Handle, ($script:ThemeMode -eq 'dark')) })
}

[void]$form.ShowDialog()
if ([Environment]::ExitCode -ne 0) { exit [Environment]::ExitCode }
