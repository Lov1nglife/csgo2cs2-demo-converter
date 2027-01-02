param(
    [switch]$ValidateUi,
    [string]$NodePath = '',
    [string]$DemoPath = '',
    [string]$UiSnapshotPath = '',
    [string]$SnapshotDemoPath = '',
    [string]$SnapshotPlayer = '',
    [string]$SnapshotTheme = ''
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
        [StructLayout(LayoutKind.Sequential)]
        public struct MARGINS {
            public int Left, Right, Top, Bottom;
        }
        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);
        [DllImport("dwmapi.dll")]
        private static extern int DwmExtendFrameIntoClientArea(IntPtr hwnd, ref MARGINS pMarInset);
        [DllImport("user32.dll")]
        private static extern bool PrintWindow(IntPtr hwnd, IntPtr hdcBlt, int nFlags);
        [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)]
        private static extern int SetWindowTheme(IntPtr hWnd, string pszSubAppName, string pszSubIdList);
        [DllImport("uxtheme.dll", EntryPoint = "#133")]
        private static extern bool AllowDarkModeForWindow(IntPtr hWnd, bool allow);
        [DllImport("uxtheme.dll", EntryPoint = "#135")]
        private static extern int SetPreferredAppMode(int appMode);
        public static void Apply(IntPtr hwnd, bool dark) {
            if (hwnd == IntPtr.Zero) return;
            try {
                int useDark = dark ? 1 : 0;
                DwmSetWindowAttribute(hwnd, 20, ref useDark, 4);
                int corner = 2;
                DwmSetWindowAttribute(hwnd, 33, ref corner, 4);
            } catch {}
        }
        public static void ApplyFramelessShadow(IntPtr hwnd, bool dark) {
            if (hwnd == IntPtr.Zero) return;
            Apply(hwnd, dark);
            try {
                MARGINS m = new MARGINS { Left = 0, Right = 0, Top = 1, Bottom = 0 };
                DwmExtendFrameIntoClientArea(hwnd, ref m);
            } catch {}
        }
        public static void ApplyScrollTheme(IntPtr hwnd, bool dark) {
            if (hwnd == IntPtr.Zero) return;
            try { SetPreferredAppMode(dark ? 1 : 3); } catch {}
            try { AllowDarkModeForWindow(hwnd, dark); } catch {}
            try { SetWindowTheme(hwnd, dark ? "DarkMode_Explorer" : "Explorer", null); } catch {}
        }
        public static void CaptureWindow(IntPtr hwnd, System.Drawing.Bitmap target) {
            if (hwnd == IntPtr.Zero || target == null) return;
            using (System.Drawing.Graphics g = System.Drawing.Graphics.FromImage(target)) {
                IntPtr hdc = g.GetHdc();
                try { PrintWindow(hwnd, hdc, 2); }
                finally { g.ReleaseHdc(hdc); }
            }
        }
    }
}
'@ -ReferencedAssemblies System.Windows.Forms, System.Drawing

[CSGO2CS2App.DpiHelper]::Enable()

$script:Root = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$script:SettingsPath = Join-Path $script:Root 'settings.json'
$script:MapProfilesPath = Join-Path $script:Root 'tools\cs2-replay-cache\map-profiles.json'
$script:AppVersion = '1.1.7'
$script:GitHubRepo = 'Lov1nglife/csgo2cs2-demo-converter'
$script:LatestReleaseInfo = $null
$script:UpdateCheckState = $null
try {
    $pkgFile = Join-Path $script:Root 'package.json'
    if (Test-Path -LiteralPath $pkgFile -PathType Leaf) {
        $pkgObj = [IO.File]::ReadAllText($pkgFile, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($pkgObj -and $pkgObj.version) { $script:AppVersion = [string]$pkgObj.version }
    }
} catch {}
$script:AppIcon = $null
$script:AppLogoImage = $null
try {
    $icoCandidate = Join-Path $script:Root 'assets\csgo2cs2.ico'
    if (Test-Path -LiteralPath $icoCandidate -PathType Leaf) {
        $icoBytes = [IO.File]::ReadAllBytes($icoCandidate)
        $icoMs = New-Object IO.MemoryStream(, $icoBytes)
        $script:AppIcon = New-Object System.Drawing.Icon($icoMs)
    }
} catch {}
try {
    $pngCandidate = Join-Path $script:Root 'assets\csgo2cs2-icon.png'
    if (Test-Path -LiteralPath $pngCandidate -PathType Leaf) {
        $pngBytes = [IO.File]::ReadAllBytes($pngCandidate)
        $pngMs = New-Object IO.MemoryStream(, $pngBytes)
        try {
            $tmpImg = [Drawing.Image]::FromStream($pngMs)
            $script:AppLogoImage = New-Object Drawing.Bitmap($tmpImg)
            $tmpImg.Dispose()
        } finally { $pngMs.Dispose() }
    }
} catch {}
$script:UiScale = [Math]::Max(1.0, ([System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero).DpiX / 96.0))
$script:ThemeMode = 'dark'
$script:Lang = 'zh'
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
$script:RightTab = 'rounds'
$script:LogDrawerOpen = $false
$script:ExportQueue = New-Object System.Collections.ArrayList
$script:LastRoundTipIndex = -1
$script:PrimaryTextLabels = New-Object System.Collections.ArrayList
$script:MutedTextLabels = New-Object System.Collections.ArrayList
$script:AccentStepLabels = New-Object System.Collections.ArrayList
$script:CardPanels = New-Object System.Collections.ArrayList
$script:InputWrapPanels = New-Object System.Collections.ArrayList
$script:ThemedInputs = New-Object System.Collections.ArrayList
$script:ThemedComboBoxes = New-Object System.Collections.ArrayList
$script:ThemedCheckBoxes = New-Object System.Collections.ArrayList
$script:UiToolTip = New-Object Windows.Forms.ToolTip
$script:UiToolTip.AutoPopDelay = 10000
$script:UiToolTip.InitialDelay = 250
$script:UiToolTip.ShowAlways = $true

$script:I18n = @{
    zh = @{
        AppSub           = 'CS:GO 经典回合重构 · 源时代老图 · CS2 原生 Demo 导出'
        Cs2Ready         = 'CS2 已就绪'
        Cs2Missing       = '指定 CS2 路径…'
        Cs2TipReady      = "已自动识别 CS2 主程序：`r`n{0}`r`n点击可手动更改路径"
        Cs2TipMissing    = '未自动找到 cs2.exe，请点击手动选择 Steam 下的 game\bin\win64\cs2.exe'
        EnvReady         = '插件已就绪'
        EnvMissing       = '缺 {0} 项·安装'
        EnvTipReady      = 'Metamod + CounterStrikeSharp + DemoTracer + CsgoHighlightDirector 已就绪（按需挂载、VAC 安全隔离，点击可检查或在线更新插件）'
        EnvTipMissing    = '缺少组件：{0}。点击安装或在线更新。'
        Toolbox          = '工具箱'
        ThemeLight       = '◐ 浅色'
        ThemeDark        = '☾ 深色'
        LangSwitch       = 'EN'
        TvBanner         = '观看或录制导出的 CS2 Demo 请关闭 TrueView：控制台输入 cl_demo_predict 0（防止画面闪屏与视角错乱）'
        CopyPredict      = '复制指令'
        CopiedPredict    = '✓ 已复制'
        Sec01            = '载入与解析 CS:GO Demo'
        BrowseDem        = '选择 DEM…'
        Recent           = '最近 ▾'
        ParseDem         = '解析 DEM'
        DropHint         = '支持拖入 .dem'
        MetaEmpty        = '请选择或拖入一个 CS:GO (Source 1) .dem 文件'
        MetaParsed       = '{0}{1} · {2} 回合 · {3} 选手 · {4} 击杀'
        Sec02            = '地图匹配与烟雾校准'
        TargetMapLbl     = '目标地图'
        CustomMapLbl     = '自定义图名'
        SmokeModeLbl     = '烟雾策略'
        SmokeOpt0        = '智能按需校准（推荐：仅缩短挡视线烟雾）'
        SmokeOpt1        = '全局对齐 CS:GO 18s（所有烟雾按原节奏）'
        SmokeOpt2        = '保持 CS2 原生 22s'
        ReadyIdleTitle   = '自动匹配 2013–2023 CS:GO 历史地图'
        ReadyIdleDesc    = '解析后按协议年份自动匹配老图版本（Dust2 / Cache / Inferno 等），缺图可一键订阅或改用官方图。'
        ReadyOkTitle     = '✓ 目标地图已就绪：{0}'
        ReadyOkDesc      = '{0} · {1}'
        OpenWs           = '创意工坊 ↗'
        RefreshMaps      = '刷新地图'
        WarnTitle        = '⚠ 本地未安装目标地图：{0}'
        WarnDescOff      = '请前往 Steam 创意工坊下载，或一键改用 CS2 官方图直接导出。'
        WarnDescNeedWs   = '本地暂无 CS2 官方 {0}，请前往 Steam 创意工坊下载并点「刷新」。'
        WarnDescNeed     = '请前往 Steam 创意工坊下载该地图并点「刷新」。'
        GoWs             = '下载创意工坊地图 ↗'
        GoWsSearch       = '搜索创意工坊地图 ↗'
        UseOfficial      = '改用官方图 ({0})'
        NoOfficial       = '无官方 {0}'
        NoOfficialAny    = '无可用官方图'
        RefreshShort     = '刷新'
        Sec03            = '头像与导出设置'
        VacClean         = '● VAC 安全'
        VacDirty         = '● 点击恢复 VAC 安全'
        VacCleanTip      = 'gameinfo.gi 未挂载任何第三方插件，处于 VAC 安全纯净状态（仅转换录制期间临时挂载并自动清理）。'
        VacDirtyTip      = '当前 gameinfo.gi 挂载了转换插件。请勿直接进入 VAC 服务器；点击立即清理并恢复 VAC 安全状态。'
        AvatarsBtn       = '历史头像管理…'
        AvatarEmpty      = '解析 Demo 后可按选手自定义头像'
        AvatarMatched    = '已配置 {0} / {1} 名选手头像'
        AvatarNone       = '当前 {0} 名选手使用默认头像'
        OutDirLbl        = '导出目录'
        ChangeBtn        = '更改…'
        OpenBtn          = '打开'
        ChkFastRecord    = '极速无损录制 4x（推荐；取消勾选则使用 1x 原速兼容模式）'
        ChkOverwrite     = '覆盖同名 CS2 .dem（取消则复用已导出缓存）'
        ChkFetchAvatars  = '转换时在线拉取 Steam 当前头像（默认关闭，优先本地头像）'
        Sec04            = '选择回合与导出'
        TabRounds        = '当前回合'
        TabQueue         = '导出队列 ({0})'
        FilterPlayer     = '筛选选手'
        AllPlayers       = '全部选手（显示所有击杀摘要）'
        PickHl           = '高光'
        PickAll          = '全选'
        PickNone         = '清空'
        RoundEmpty       = "请先在左侧载入并解析 CS:GO .dem`r`n`r`n点击此处选择文件，或直接将 .dem 文件拖入窗口"
        ChkClipOnly      = '仅导高光片段'
        ClipPre          = '前'
        ClipPost         = '后'
        ClipTip          = '按本回合选中选手的首杀前/末杀后自动裁剪，大幅缩短 CS2 录制时间与 .dem 体积'
        AddQueue         = '+ 加入队列'
        QueueTip         = '相同目标地图的队列任务将自动复用同一个 CS2 实例连续录制'
        QRemove          = '移除选中'
        QClear           = '清空队列'
        QColDemo         = '源 Demo'
        QColRound        = '回合'
        QColMap          = '目标地图'
        QColMode         = '导出模式'
        QColOut          = '输出文件'
        QColStatus       = '状态'
        QModeFull        = '整回合'
        QModeClip        = '高光片段'
        QStatPending     = '待处理'
        QStatDone        = '✓ 完成'
        QStatFailed      = '✗ 失败'
        BtnConvertIdle   = '开始转换并导出 CS2 DEM  →'
        BtnConvertNeed   = '请先勾选要导出的回合'
        BtnConvertCount  = '开始转换并导出 CS2 DEM（已选 {0} 回合）  →'
        BtnConvertQueue  = '开始执行导出队列（共 {0} 项）  →'
        BtnConvertQEmpty = '导出队列为空（请先在回合页加入队列）'
        BtnConvertStop   = '停止转换'
        BtnConvertStopping = '正在停止…'
        ProgReady        = '准备就绪'
        ProgCancelled    = '已取消导出'
        ProgIncomplete   = '导出未完成'
        ProgDone         = '已导出 {0} 个 CS2 DEM（观影需关闭 TrueView: cl_demo_predict 0）'
        Phase1Prog       = '第 1/2 阶段：导出 {0} R{1} ({2}/{3}){4}…'
        Phase2Prog       = '第 2/2 阶段：CS2 录制 {0} R{1} ({2})…'
        Phase2Batch      = '第 2/2 阶段：批量录制 {0} 项 ({1})…'
        ToggleLogShow    = '运行日志 ▾'
        ToggleLogHide    = '收起日志 ▴'
        CopyLog          = '复制日志'
        CopiedLog        = '✓ 已复制'
        LogTitle         = '运行日志'
        ClearLog         = '清空'
        TagNoScope       = '盲狙'
        TagAir           = '空中'
        TagSmoke         = '穿烟'
        TagBlind         = '致盲'
        TagFlashAssist   = '闪助'
        PlayCs2Btn       = '立即在 CS2 中播放'
        CompleteTitle    = 'CS2 Demo 导出完成'
        CompleteHead     = '已成功导出 {0} 个 CS2 .dem 文件：'
        CompleteTvHead   = '⚠ 重要提示：观看或录制导出的 CS2 Demo 请关闭 TrueView'
        CompleteTvBody   = "跨引擎导出的 Demo 由服务端重建生成，不含客户端 UserCmd。直接在 CS2 中使用默认 TrueView 播放会导致画面故障闪屏、人物视角与动作错乱。`r`n`r`n可直接点左下角「立即在 CS2 中播放」，或控制台执行：  cl_demo_predict 0"
        CompleteCopyBtn  = '复制播放指令'
        CompleteDoneBtn  = '完成'
        ToolboxTitle     = '工具箱 · 老图工坊 / 命名模板 / 缓存清理'
        TbTabCatalog     = '老图工坊总览'
        TbTabNaming      = '导出命名模板'
        TbTabCache       = '本地缓存清理'
        PluginDlgTitle   = 'CS2 插件环境管理与更新'
        PluginLocalBtn   = '校验 / 重编导演插件'
        PluginLatestBtn  = '在线检查并更新插件 (适配 CS2 新版本)'
        PluginVacBtn     = '恢复 gameinfo.gi VAC 安全状态'
        VacGuardPrompt   = "检测到 CS2 gameinfo.gi 目前仍保留上次异常退出的 Metamod 搜索路径！`r`n在参与 VAC 官匹/平台对局前必须清理。是否立即恢复为 VAC 安全纯净状态？"
        RecentEmpty      = '（暂无最近打开记录）'
        RecentClear      = '清除历史记录'
        CheckUpdateBtn   = '检查软件更新…'
        UpdateTipCurrent = '当前版本 v{0} · 点击检查在线更新'
        UpdateTipAvail   = '发现新版本 {0} · 点击查看更新说明并一键升级'
        UpdateBadgeNew   = '↑ {0}'
        UpdateDlgTitle   = 'CSGO2CS2 在线更新'
        UpdateCurVer     = '当前版本：'
        UpdateNewVer     = '最新版本：'
        UpdateChecking   = '正在连接 GitHub Releases 检查最新版本…'
        UpdateUpToDate   = '✓ 当前已是最新版本（v{0}）'
        UpdateAvailable  = '★ 发现新版本 {0}（发布于 {1}）'
        UpdateError      = '检查更新失败：{0}'
        UpdateNoAsset    = '该版本未附带 Windows 压缩包，请点击「打开 GitHub」手动下载。'
        UpdateDownloading = '正在下载 {0} ({1} / {2})…'
        UpdateVerifying  = '正在校验压缩包完整性并准备升级…'
        UpdateApplying   = '校验通过，正在自动替换文件并重启 CSGO2CS2…'
        UpdateNowBtn     = '立即下载并自动更新'
        UpdateCheckAgainBtn = '重新检查'
        UpdateOpenGitHubBtn = '打开 GitHub ↗'
        UpdateCloseBtn   = '关闭'
        UpdatePreserveNote = '说明：自动升级会完整保留您的 settings.json、历史头像、地面缓存与输出目录，并在重启后自动刷新图标缓存。'
    }
    en = @{
        AppSub           = 'Era-Matched Legacy Maps · Highlight Slicing · Native CS2 .dem Export'
        Cs2Ready         = 'CS2 Ready'
        Cs2Missing       = 'Set CS2 Path…'
        Cs2TipReady      = "Auto-detected CS2 executable:`r`n{0}`r`nClick to change path"
        Cs2TipMissing    = 'cs2.exe not found automatically. Click to locate game\bin\win64\cs2.exe'
        EnvReady         = 'Plugins Ready'
        EnvMissing       = '{0} Missing'
        EnvTipReady      = 'Metamod + CounterStrikeSharp + DemoTracer + CsgoHighlightDirector ready (VAC-safe isolation). Click to manage or update.'
        EnvTipMissing    = 'Missing: {0}. Click to install or update online.'
        Toolbox          = 'Toolbox'
        ThemeLight       = '◐ Light'
        ThemeDark        = '☾ Dark'
        LangSwitch       = '中'
        TvBanner         = 'Disable TrueView when watching exported CS2 demos: cl_demo_predict 0 (prevents view/model glitching)'
        CopyPredict      = 'Copy Cmd'
        CopiedPredict    = '✓ Copied'
        Sec01            = 'LOAD & PARSE CS:GO DEMO'
        BrowseDem        = 'Browse DEM…'
        Recent           = 'Recent ▾'
        ParseDem         = 'Parse DEM'
        DropHint         = 'Drag & drop .dem'
        MetaEmpty        = 'Select or drop a CS:GO (Source 1) .dem file'
        MetaParsed       = '{0}{1} · {2} rounds · {3} players · {4} kills'
        Sec02            = 'MAP MATCHING & SMOKE TIMING'
        TargetMapLbl     = 'Target Map'
        CustomMapLbl     = 'Custom / ID'
        SmokeModeLbl     = 'Smoke Mode'
        SmokeOpt0        = 'Smart Trim (Recommended: trim sight-blocking smokes)'
        SmokeOpt1        = 'Align All to CS:GO 18s (Match original timing)'
        SmokeOpt2        = 'Keep CS2 Native 22s'
        ReadyIdleTitle   = 'Auto-Match 2013–2023 CS:GO Historical Maps'
        ReadyIdleDesc    = 'Selects the matching CS2 Workshop port by demo protocol year, with one-click Workshop download or official fallback.'
        ReadyOkTitle     = '✓ Target Map Ready: {0}'
        ReadyOkDesc      = '{0} · {1}'
        OpenWs           = 'Workshop ↗'
        RefreshMaps      = 'Refresh'
        WarnTitle        = '⚠ Missing Local Map: {0}'
        WarnDescOff      = 'Download from Steam Workshop below, or switch to the local CS2 official map.'
        WarnDescNeedWs   = 'No official CS2 {0} locally. Subscribe via Workshop below, then click Refresh.'
        WarnDescNeed     = 'Subscribe via Steam Workshop below, then click Refresh.'
        GoWs             = 'Download Workshop Map ↗'
        GoWsSearch       = 'Search Workshop ↗'
        UseOfficial      = 'Use Official ({0})'
        NoOfficial       = 'No Official {0}'
        NoOfficialAny    = 'No Official Map'
        RefreshShort     = 'Refresh'
        Sec03            = 'AVATARS & EXPORT SETTINGS'
        VacClean         = '● VAC Safe'
        VacDirty         = '● Restore VAC Safe'
        VacCleanTip      = 'gameinfo.gi has no active Metamod hook (VAC-safe clean state; mounted only during offline recording).'
        VacDirtyTip      = 'Metamod hook is active in gameinfo.gi. Click to restore VAC-safe state before online matchmaking.'
        AvatarsBtn       = 'Avatar Manager…'
        AvatarEmpty      = 'Parse a demo to configure avatars'
        AvatarMatched    = '{0} / {1} custom avatars configured'
        AvatarNone       = 'Using default avatars ({0} players)'
        OutDirLbl        = 'Output Dir'
        ChangeBtn        = 'Browse…'
        OpenBtn          = 'Open'
        ChkFastRecord    = 'Fast lossless recording 4x (recommended; uncheck for 1x)'
        ChkOverwrite     = 'Overwrite existing CS2 .dem (uncheck to reuse cache)'
        ChkFetchAvatars  = 'Fetch current Steam avatars online (default off, local first)'
        Sec04            = 'SELECT ROUNDS & EXPORT'
        TabRounds        = 'Rounds'
        TabQueue         = 'Queue ({0})'
        FilterPlayer     = 'Player'
        AllPlayers       = 'All Players (show all round kills)'
        PickHl           = 'Highlights'
        PickAll          = 'All'
        PickNone         = 'Clear'
        RoundEmpty       = "Load & parse a CS:GO .dem on the left first`r`n`r`nClick here to browse, or drop a .dem file anywhere"
        ChkClipOnly      = 'Clip Highlights Only'
        ClipPre          = 'Pre'
        ClipPost         = 'Post'
        ClipTip          = 'Trim around selected player kills (Pre s before first kill to Post s after last kill) for faster CS2 export'
        AddQueue         = '+ Add Queue'
        QueueTip         = 'Same-map queue items share one CS2 instance'
        QRemove          = 'Remove'
        QClear           = 'Clear Queue'
        QColDemo         = 'Demo'
        QColRound        = 'Round'
        QColMap          = 'Target Map'
        QColMode         = 'Mode'
        QColOut          = 'Output File'
        QColStatus       = 'Status'
        QModeFull        = 'Full Round'
        QModeClip        = 'Clipped'
        QStatPending     = 'Pending'
        QStatDone        = '✓ Done'
        QStatFailed      = '✗ Failed'
        BtnConvertIdle   = 'Convert & Export CS2 DEM  →'
        BtnConvertNeed   = 'Select at least 1 round'
        BtnConvertCount  = 'Convert & Export CS2 DEM ({0} selected)  →'
        BtnConvertQueue  = 'Run Export Queue ({0} items)  →'
        BtnConvertQEmpty = 'Export Queue is empty'
        BtnConvertStop   = 'Stop Export'
        BtnConvertStopping = 'Stopping…'
        ProgReady        = 'Ready'
        ProgCancelled    = 'Export cancelled'
        ProgIncomplete   = 'Export incomplete'
        ProgDone         = 'Exported {0} CS2 DEM(s) (remember cl_demo_predict 0)'
        Phase1Prog       = 'Phase 1/2: Exporting {0} R{1} ({2}/{3}){4}…'
        Phase2Prog       = 'Phase 2/2: Recording {0} R{1} on {2}…'
        Phase2Batch      = 'Phase 2/2: Batch recording {0} items on {1}…'
        ToggleLogShow    = 'Live Log ▾'
        ToggleLogHide    = 'Hide Log ▴'
        CopyLog          = 'Copy'
        CopiedLog        = '✓ Copied'
        LogTitle         = 'Live Log'
        ClearLog         = 'Clear'
        TagNoScope       = 'NoScope'
        TagAir           = 'Air'
        TagSmoke         = 'Smoke'
        TagBlind         = 'Blind'
        TagFlashAssist   = 'FlashAst'
        PlayCs2Btn       = 'Play in CS2 Now'
        CompleteTitle    = 'CS2 Demo Export Complete'
        CompleteHead     = 'Successfully exported {0} CS2 .dem file(s):'
        CompleteTvHead   = '⚠ Important: Disable TrueView when playing/recording exported CS2 demos'
        CompleteTvBody   = "Converted demos are reconstructed server-side without client UserCmd streams. Playing with TrueView enabled causes flickering and broken POV/animations.`r`n`r`nClick 'Play in CS2 Now' below or run in CS2 console:  cl_demo_predict 0"
        CompleteCopyBtn  = 'Copy Play Command'
        CompleteDoneBtn  = 'Done'
        ToolboxTitle     = 'Toolbox · Workshop Maps / Naming / Cache Cleaner'
        TbTabCatalog     = 'Workshop Catalog'
        TbTabNaming      = 'Naming Template'
        TbTabCache       = 'Cache Cleaner'
        PluginDlgTitle   = 'CS2 Plugin Environment & Updater'
        PluginLocalBtn   = 'Verify / Rebuild Director Plugin'
        PluginLatestBtn  = 'Check & Update Plugins Online (for CS2 Updates)'
        PluginVacBtn     = 'Restore gameinfo.gi VAC-Safe State'
        VacGuardPrompt   = "CS2 gameinfo.gi still has an active Metamod SearchPath from a previous interrupted session!`r`nYou must restore it before joining VAC servers. Restore VAC-safe state now?"
        RecentEmpty      = '(No recent demos)'
        RecentClear      = 'Clear History'
        CheckUpdateBtn   = 'Check Updates…'
        UpdateTipCurrent = 'Current version v{0} · Click to check for updates'
        UpdateTipAvail   = 'New release {0} available · Click to view notes & update'
        UpdateBadgeNew   = '↑ {0}'
        UpdateDlgTitle   = 'CSGO2CS2 Online Updater'
        UpdateCurVer     = 'Current:'
        UpdateNewVer     = 'Latest:'
        UpdateChecking   = 'Checking GitHub Releases for updates…'
        UpdateUpToDate   = '✓ You are already on the latest version (v{0}).'
        UpdateAvailable  = '★ New version {0} is available (published {1})'
        UpdateError      = 'Update check failed: {0}'
        UpdateNoAsset    = 'No Windows zip asset attached to this release. Click Open GitHub to download manually.'
        UpdateDownloading = 'Downloading {0} ({1} / {2})…'
        UpdateVerifying  = 'Verifying archive integrity and staging update…'
        UpdateApplying   = 'Verified! Applying update and restarting CSGO2CS2…'
        UpdateNowBtn     = 'Download & Auto-Update'
        UpdateCheckAgainBtn = 'Check Again'
        UpdateOpenGitHubBtn = 'Open GitHub ↗'
        UpdateCloseBtn   = 'Close'
        UpdatePreserveNote = 'Note: Your settings.json, custom avatars, ground cache, and output demos are preserved automatically, and the .exe icon cache is refreshed.'
    }
}

function T([string]$Key, [object[]]$FmtArgs = @()) {
    $tbl = if ($script:I18n.ContainsKey($script:Lang)) { $script:I18n[$script:Lang] } else { $script:I18n['zh'] }
    $raw = if ($tbl.ContainsKey($Key)) { [string]$tbl[$Key] } elseif ($script:I18n['zh'].ContainsKey($Key)) { [string]$script:I18n['zh'][$Key] } else { $Key }
    if ($null -ne $FmtArgs -and $FmtArgs.Count -gt 0) {
        try { return [string]::Format($raw, $FmtArgs) } catch { return $raw }
    }
    return $raw
}

function Get-UiTheme([string]$Mode) {
    if ($Mode -eq 'dark') {
        return @{
            Mode             = 'dark'
            Background       = [Drawing.Color]::FromArgb(11, 15, 23)
            Header           = [Drawing.Color]::FromArgb(16, 22, 34)
            HeaderBorder     = [Drawing.Color]::FromArgb(29, 38, 56)
            Card             = [Drawing.Color]::FromArgb(19, 26, 39)
            Input            = [Drawing.Color]::FromArgb(13, 19, 30)
            Border           = [Drawing.Color]::FromArgb(31, 43, 64)
            GridLine         = [Drawing.Color]::FromArgb(31, 41, 59)
            Text             = [Drawing.Color]::FromArgb(241, 245, 249)
            Muted            = [Drawing.Color]::FromArgb(148, 163, 184)
            Accent           = [Drawing.Color]::FromArgb(99, 102, 241)
            AccentEnd        = [Drawing.Color]::FromArgb(124, 108, 246)
            AccentHover      = [Drawing.Color]::FromArgb(116, 119, 248)
            SuccessBg        = [Drawing.Color]::FromArgb(15, 42, 34)
            SuccessHover     = [Drawing.Color]::FromArgb(20, 56, 45)
            SuccessBorder    = [Drawing.Color]::FromArgb(28, 82, 65)
            SuccessFg        = [Drawing.Color]::FromArgb(52, 211, 153)
            DangerBg         = [Drawing.Color]::FromArgb(48, 20, 30)
            DangerHoverBg    = [Drawing.Color]::FromArgb(64, 26, 39)
            DangerBorder     = [Drawing.Color]::FromArgb(118, 40, 62)
            DangerFg         = [Drawing.Color]::FromArgb(251, 113, 133)
            DangerDot        = [Drawing.Color]::FromArgb(244, 63, 94)
            WarnBg           = [Drawing.Color]::FromArgb(44, 32, 13)
            WarnHover        = [Drawing.Color]::FromArgb(58, 42, 17)
            WarnBorder       = [Drawing.Color]::FromArgb(120, 83, 22)
            WarnFg           = [Drawing.Color]::FromArgb(251, 191, 36)
            WarnDot          = [Drawing.Color]::FromArgb(245, 158, 11)
            ButtonSec        = [Drawing.Color]::FromArgb(26, 35, 51)
            ButtonSecHov     = [Drawing.Color]::FromArgb(35, 46, 66)
            ButtonBorder     = [Drawing.Color]::FromArgb(46, 60, 84)
            HoverRow         = [Drawing.Color]::FromArgb(22, 30, 45)
            CoralBg          = [Drawing.Color]::FromArgb(56, 22, 34)
            CoralBorder      = [Drawing.Color]::FromArgb(128, 42, 66)
            CoralFg          = [Drawing.Color]::FromArgb(253, 164, 175)
            IndigoPillBg     = [Drawing.Color]::FromArgb(32, 37, 74)
            IndigoPillBorder = [Drawing.Color]::FromArgb(67, 76, 148)
            IndigoPillFg     = [Drawing.Color]::FromArgb(165, 180, 252)
        }
    }
    return @{
        Mode             = 'light'
        Background       = [Drawing.Color]::FromArgb(245, 247, 251)
        Header           = [Drawing.Color]::FromArgb(255, 255, 255)
        HeaderBorder     = [Drawing.Color]::FromArgb(229, 234, 243)
        Card             = [Drawing.Color]::FromArgb(255, 255, 255)
        Input            = [Drawing.Color]::FromArgb(246, 248, 252)
        Border           = [Drawing.Color]::FromArgb(226, 232, 242)
        GridLine         = [Drawing.Color]::FromArgb(234, 238, 246)
        Text             = [Drawing.Color]::FromArgb(15, 23, 42)
        Muted            = [Drawing.Color]::FromArgb(100, 116, 139)
        Accent           = [Drawing.Color]::FromArgb(79, 70, 229)
        AccentEnd        = [Drawing.Color]::FromArgb(99, 102, 241)
        AccentHover      = [Drawing.Color]::FromArgb(67, 56, 202)
        SuccessBg        = [Drawing.Color]::FromArgb(236, 253, 245)
        SuccessHover     = [Drawing.Color]::FromArgb(209, 250, 229)
        SuccessBorder    = [Drawing.Color]::FromArgb(167, 243, 208)
        SuccessFg        = [Drawing.Color]::FromArgb(4, 120, 87)
        DangerBg         = [Drawing.Color]::FromArgb(255, 241, 242)
        DangerHoverBg    = [Drawing.Color]::FromArgb(255, 228, 230)
        DangerBorder     = [Drawing.Color]::FromArgb(254, 205, 211)
        DangerFg         = [Drawing.Color]::FromArgb(190, 18, 60)
        DangerDot        = [Drawing.Color]::FromArgb(244, 63, 94)
        WarnBg           = [Drawing.Color]::FromArgb(255, 251, 235)
        WarnHover        = [Drawing.Color]::FromArgb(254, 243, 199)
        WarnBorder       = [Drawing.Color]::FromArgb(253, 230, 138)
        WarnFg           = [Drawing.Color]::FromArgb(180, 83, 9)
        WarnDot          = [Drawing.Color]::FromArgb(245, 158, 11)
        ButtonSec        = [Drawing.Color]::FromArgb(248, 250, 252)
        ButtonSecHov     = [Drawing.Color]::FromArgb(241, 245, 249)
        ButtonBorder     = [Drawing.Color]::FromArgb(216, 223, 236)
        HoverRow         = [Drawing.Color]::FromArgb(248, 250, 253)
        CoralBg          = [Drawing.Color]::FromArgb(255, 241, 242)
        CoralBorder      = [Drawing.Color]::FromArgb(254, 205, 211)
        CoralFg          = [Drawing.Color]::FromArgb(190, 18, 60)
        IndigoPillBg     = [Drawing.Color]::FromArgb(238, 242, 255)
        IndigoPillBorder = [Drawing.Color]::FromArgb(199, 210, 254)
        IndigoPillFg     = [Drawing.Color]::FromArgb(67, 56, 202)
    }
}
$script:Theme = Get-UiTheme $script:ThemeMode

Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace CSGO2CS2App {
    public static class ThemePalette {
        public static bool IsDark = true;
        public static Color Background = Color.FromArgb(11, 15, 23);
        public static Color Card = Color.FromArgb(19, 26, 39);
        public static Color Input = Color.FromArgb(13, 19, 30);
        public static Color Border = Color.FromArgb(31, 43, 64);
        public static Color Text = Color.FromArgb(241, 245, 249);
        public static Color Muted = Color.FromArgb(148, 163, 184);
        public static Color Accent = Color.FromArgb(99, 102, 241);
        public static Color AccentEnd = Color.FromArgb(124, 108, 246);
        public static Color AccentHover = Color.FromArgb(116, 119, 248);
        public static Color ButtonSec = Color.FromArgb(26, 35, 51);
        public static Color ButtonSecHover = Color.FromArgb(35, 46, 66);
        public static Color ButtonBorder = Color.FromArgb(46, 60, 84);
        public static Color ButtonDisabled = Color.FromArgb(22, 29, 43);
        public static Color ButtonDisabledBorder = Color.FromArgb(52, 66, 92);
        public static Color ButtonDisabledText = Color.FromArgb(132, 148, 175);
        public static Color CheckboxBorder = Color.FromArgb(84, 100, 128);
        public static Color SuccessBg = Color.FromArgb(15, 42, 34);
        public static Color SuccessHover = Color.FromArgb(20, 56, 45);
        public static Color SuccessBorder = Color.FromArgb(28, 82, 65);
        public static Color SuccessFg = Color.FromArgb(52, 211, 153);
        public static Color DangerBg = Color.FromArgb(48, 20, 30);
        public static Color DangerHoverBg = Color.FromArgb(64, 26, 39);
        public static Color DangerBorder = Color.FromArgb(118, 40, 62);
        public static Color DangerFg = Color.FromArgb(251, 113, 133);
        public static Color WarnBg = Color.FromArgb(44, 32, 13);
        public static Color WarnHover = Color.FromArgb(58, 42, 17);
        public static Color WarnBorder = Color.FromArgb(120, 83, 22);
        public static Color WarnFg = Color.FromArgb(251, 191, 36);
        public static Color Selection = Color.FromArgb(31, 39, 68);
        public static Color HoverRow = Color.FromArgb(22, 30, 45);
        public static Color CoralBg = Color.FromArgb(56, 22, 34);
        public static Color CoralBorder = Color.FromArgb(128, 42, 66);
        public static Color CoralFg = Color.FromArgb(253, 164, 175);
        public static Color IndigoPillBg = Color.FromArgb(32, 37, 74);
        public static Color IndigoPillBorder = Color.FromArgb(67, 76, 148);
        public static Color IndigoPillFg = Color.FromArgb(165, 180, 252);
        public static Color Divider = Color.FromArgb(26, 148, 163, 184);

        public static void Sync(
            bool dark, Color bg, Color card, Color input, Color border, Color text, Color muted,
            Color accent, Color accentEnd, Color accentHover,
            Color btnSec, Color btnSecHover, Color btnBorder,
            Color successBg, Color successHover, Color successBorder, Color successFg,
            Color dangerBg, Color dangerHoverBg, Color dangerBorder, Color dangerFg,
            Color warnBg, Color warnHover, Color warnBorder, Color warnFg,
            Color hoverRow, Color coralBg, Color coralBorder, Color coralFg,
            Color indigoBg, Color indigoBorder, Color indigoFg
        ) {
            IsDark = dark;
            Background = bg; Card = card; Input = input; Border = border; Text = text; Muted = muted;
            Accent = accent; AccentEnd = accentEnd; AccentHover = accentHover;
            ButtonSec = btnSec; ButtonSecHover = btnSecHover; ButtonBorder = btnBorder;
            SuccessBg = successBg; SuccessHover = successHover; SuccessBorder = successBorder; SuccessFg = successFg;
            DangerBg = dangerBg; DangerHoverBg = dangerHoverBg; DangerBorder = dangerBorder; DangerFg = dangerFg;
            WarnBg = warnBg; WarnHover = warnHover; WarnBorder = warnBorder; WarnFg = warnFg;
            HoverRow = hoverRow; CoralBg = coralBg; CoralBorder = coralBorder; CoralFg = coralFg;
            IndigoPillBg = indigoBg; IndigoPillBorder = indigoBorder; IndigoPillFg = indigoFg;
            if (dark) {
                ButtonDisabled = Color.FromArgb(22, 29, 43);
                ButtonDisabledBorder = Color.FromArgb(52, 66, 92);
                ButtonDisabledText = Color.FromArgb(132, 148, 175);
                CheckboxBorder = Color.FromArgb(84, 100, 128);
                Selection = Color.FromArgb(31, 39, 68);
                Divider = Color.FromArgb(24, 148, 163, 184);
            } else {
                ButtonDisabled = Color.FromArgb(241, 245, 249);
                ButtonDisabledBorder = Color.FromArgb(209, 217, 230);
                ButtonDisabledText = Color.FromArgb(124, 138, 158);
                CheckboxBorder = Color.FromArgb(148, 163, 184);
                Selection = Color.FromArgb(238, 242, 255);
                Divider = Color.FromArgb(22, 100, 116, 139);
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

    public class ModernForm : Form {
        public int HeaderHeightPx { get; set; }
        public int ResizeBorderPx { get; set; }
        public Color FrameBorderColor { get; set; }

        private const int WM_NCCALCSIZE = 0x0083;
        private const int WM_NCHITTEST  = 0x0084;
        private const int WM_NCACTIVATE = 0x0086;

        [StructLayout(LayoutKind.Sequential)]
        private struct RECT { public int Left, Top, Right, Bottom; }

        [StructLayout(LayoutKind.Sequential)]
        private struct NCCALCSIZE_PARAMS {
            public RECT rgrc0, rgrc1, rgrc2;
            public IntPtr lppos;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct MONITORINFO {
            public int cbSize;
            public RECT rcMonitor;
            public RECT rcWork;
            public uint dwFlags;
        }

        [DllImport("user32.dll")]
        private static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
        [DllImport("user32.dll")]
        private static extern bool IsZoomed(IntPtr hWnd);
        [DllImport("user32.dll")]
        private static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint dwFlags);
        [DllImport("user32.dll")]
        private static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO lpmi);

        public ModernForm() {
            SetStyle(ControlStyles.ResizeRedraw | ControlStyles.OptimizedDoubleBuffer, true);
            HeaderHeightPx = 64;
            ResizeBorderPx = 6;
            FrameBorderColor = Color.FromArgb(203, 213, 225);
        }

        protected override Size SizeFromClientSize(Size clientSize) {
            return clientSize;
        }

        protected override void OnHandleCreated(EventArgs e) {
            base.OnHandleCreated(e);
            SetWindowPos(Handle, IntPtr.Zero, 0, 0, 0, 0, 0x0020 | 0x0002 | 0x0001 | 0x0004 | 0x0010);
        }

        protected override void WndProc(ref Message m) {
            if (m.Msg == WM_NCCALCSIZE && m.WParam != IntPtr.Zero) {
                NCCALCSIZE_PARAMS p = (NCCALCSIZE_PARAMS)Marshal.PtrToStructure(m.LParam, typeof(NCCALCSIZE_PARAMS));
                if (IsZoomed(Handle)) {
                    IntPtr hMon = MonitorFromWindow(Handle, 2);
                    if (hMon != IntPtr.Zero) {
                        MONITORINFO mi = new MONITORINFO();
                        mi.cbSize = Marshal.SizeOf(typeof(MONITORINFO));
                        if (GetMonitorInfo(hMon, ref mi)) {
                            p.rgrc0 = mi.rcWork;
                        }
                    }
                }
                Marshal.StructureToPtr(p, m.LParam, false);
                m.Result = IntPtr.Zero;
                return;
            }
            if (m.Msg == WM_NCACTIVATE && WindowState != FormWindowState.Minimized) {
                m.Result = new IntPtr(1);
                return;
            }
            base.WndProc(ref m);
            if (m.Msg == WM_NCHITTEST && m.Result == (IntPtr)1) {
                long lp = m.LParam.ToInt64();
                int sx = unchecked((short)(lp & 0xFFFF));
                int sy = unchecked((short)((lp >> 16) & 0xFFFF));
                Point pt = PointToClient(new Point(sx, sy));
                if (WindowState != FormWindowState.Maximized) {
                    int b = Math.Max(6, ResizeBorderPx);
                    bool left = pt.X < b;
                    bool right = pt.X >= ClientSize.Width - b;
                    bool top = pt.Y < b;
                    bool bottom = pt.Y >= ClientSize.Height - b;
                    if (top && left) { m.Result = (IntPtr)13; return; }
                    if (top && right) { m.Result = (IntPtr)14; return; }
                    if (bottom && left) { m.Result = (IntPtr)16; return; }
                    if (bottom && right) { m.Result = (IntPtr)17; return; }
                    if (left) { m.Result = (IntPtr)10; return; }
                    if (right) { m.Result = (IntPtr)11; return; }
                    if (top) { m.Result = (IntPtr)12; return; }
                    if (bottom) { m.Result = (IntPtr)15; return; }
                }
                if (pt.Y >= 0 && pt.Y < HeaderHeightPx) {
                    m.Result = (IntPtr)2;
                }
            }
        }

        protected override void OnPaint(PaintEventArgs e) {
            base.OnPaint(e);
            if (WindowState != FormWindowState.Maximized && ClientSize.Width > 2 && ClientSize.Height > 2) {
                using (Pen pen = new Pen(FrameBorderColor, 1f)) {
                    e.Graphics.DrawRectangle(pen, 0, 0, ClientSize.Width - 1, ClientSize.Height - 1);
                }
            }
        }
    }

    public class TitleLabel : Label {
        protected override void WndProc(ref Message m) {
            if (m.Msg == 0x0084) { m.Result = (IntPtr)(-1); return; }
            base.WndProc(ref m);
        }
    }

    public class TitlePictureBox : PictureBox {
        protected override void WndProc(ref Message m) {
            if (m.Msg == 0x0084) { m.Result = (IntPtr)(-1); return; }
            base.WndProc(ref m);
        }
    }

    public class WindowCaptionButton : Control {
        public int Kind { get; set; } // 0=Minimize, 1=Maximize/Restore, 2=Close
        private bool isMaximized = false;
        public bool IsMaximized { get { return isMaximized; } set { if (isMaximized != value) { isMaximized = value; Invalidate(); } } }
        private bool hovering = false;
        private bool pressing = false;
        public WindowCaptionButton() {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor, true);
            BackColor = Color.Transparent;
            Cursor = Cursors.Hand;
        }
        protected override void OnMouseEnter(EventArgs e) { hovering = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hovering = false; pressing = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseDown(MouseEventArgs e) { if (e.Button == MouseButtons.Left) { pressing = true; Invalidate(); } base.OnMouseDown(e); }
        protected override void OnMouseUp(MouseEventArgs e) { pressing = false; Invalidate(); base.OnMouseUp(e); }
        protected override void OnPaintBackground(PaintEventArgs e) { e.Graphics.Clear(DrawUtil.ResolveBg(this)); }
        protected override void OnPaint(PaintEventArgs e) {
            e.Graphics.Clear(DrawUtil.ResolveBg(this));
            Color glyph = ThemePalette.Text;
            if (Kind == 2 && (hovering || pressing)) {
                Color bg = pressing ? Color.FromArgb(196, 15, 30) : Color.FromArgb(232, 17, 35);
                using (SolidBrush br = new SolidBrush(bg)) e.Graphics.FillRectangle(br, ClientRectangle);
                glyph = Color.White;
            } else if (hovering || pressing) {
                int alpha = pressing ? (ThemePalette.IsDark ? 42 : 28) : (ThemePalette.IsDark ? 24 : 15);
                Color tint = ThemePalette.IsDark ? Color.FromArgb(alpha, 255, 255, 255) : Color.FromArgb(alpha, 15, 23, 42);
                using (SolidBrush br = new SolidBrush(tint)) e.Graphics.FillRectangle(br, ClientRectangle);
            }
            float sc = Math.Max(0.85f, Height / 60f);
            float pw = Math.Max(1.1f, 1.25f * sc);
            int sz = Math.Max(8, (int)Math.Round(10.0f * sc));
            int cx = Width / 2;
            int cy = Height / 2;
            int l = cx - sz / 2;
            int t = cy - sz / 2;
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            using (Pen pen = new Pen(glyph, pw)) {
                if (Kind == 0) {
                    e.Graphics.SmoothingMode = SmoothingMode.None;
                    e.Graphics.DrawLine(pen, l, cy, l + sz, cy);
                } else if (Kind == 1) {
                    e.Graphics.SmoothingMode = SmoothingMode.None;
                    if (!isMaximized) {
                        e.Graphics.DrawRectangle(pen, l, t, sz, sz);
                    } else {
                        int off = Math.Max(2, (int)Math.Round(2.0f * sc));
                        int inner = Math.Max(6, sz - off);
                        e.Graphics.DrawLine(pen, l + off, t, l + off + inner, t);
                        e.Graphics.DrawLine(pen, l + off + inner, t, l + off + inner, t + inner);
                        e.Graphics.DrawRectangle(pen, l, t + off, inner, inner);
                    }
                } else {
                    pen.StartCap = LineCap.Round;
                    pen.EndCap = LineCap.Round;
                    e.Graphics.DrawLine(pen, l, t, l + sz, t + sz);
                    e.Graphics.DrawLine(pen, l + sz, t, l, t + sz);
                }
            }
        }
    }

    public class RoundPanel : Panel {
        private Color fillColor = Color.FromArgb(19, 26, 39);
        private Color borderColor = Color.FromArgb(31, 43, 64);
        private int cornerRadius = 12;
        private bool elevated = false;
        private int barDockEdge = 0; // 0=rounded box, 1=full top bar + bottom hairline, 2=full bottom bar + top hairline
        private bool isTitleBar = false;
        private int resizeEdgePx = 6;
        private bool drawOuterSides = false;
        public Color FillColor { get { return fillColor; } set { fillColor = value; Invalidate(); } }
        public Color BorderColor { get { return borderColor; } set { borderColor = value; Invalidate(); } }
        public int CornerRadius { get { return cornerRadius; } set { cornerRadius = Math.Max(1, value); Invalidate(); } }
        public bool Elevated { get { return elevated; } set { elevated = value; Invalidate(); } }
        public int BarDockEdge { get { return barDockEdge; } set { barDockEdge = value; Invalidate(); } }
        public bool IsTitleBar { get { return isTitleBar; } set { isTitleBar = value; } }
        public int ResizeEdgePx { get { return resizeEdgePx; } set { resizeEdgePx = Math.Max(4, value); } }
        public bool DrawOuterSides { get { return drawOuterSides; } set { drawOuterSides = value; Invalidate(); } }
        public RoundPanel() {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        }
        protected override void WndProc(ref Message m) {
            const int WM_NCHITTEST = 0x0084;
            if (m.Msg == WM_NCHITTEST) {
                if (isTitleBar) {
                    m.Result = (IntPtr)(-1);
                    return;
                }
                if (barDockEdge == 2) {
                    long lp = m.LParam.ToInt64();
                    int sx = unchecked((short)(lp & 0xFFFF));
                    int sy = unchecked((short)((lp >> 16) & 0xFFFF));
                    Point pt = PointToClient(new Point(sx, sy));
                    if (pt.Y >= Height - resizeEdgePx || pt.X < resizeEdgePx || pt.X >= Width - resizeEdgePx) {
                        m.Result = (IntPtr)(-1);
                        return;
                    }
                }
            }
            base.WndProc(ref m);
        }
        protected override void OnPaintBackground(PaintEventArgs e) {
            e.Graphics.Clear(barDockEdge > 0 ? fillColor : DrawUtil.ResolveBg(this));
        }
        protected override void OnPaint(PaintEventArgs e) {
            if (Width < 3 || Height < 3) return;
            if (barDockEdge > 0) {
                using (SolidBrush br = new SolidBrush(fillColor)) e.Graphics.FillRectangle(br, ClientRectangle);
                using (Pen pen = new Pen(borderColor, 1f)) {
                    int yLine = barDockEdge == 1 ? Height - 1 : 0;
                    e.Graphics.DrawLine(pen, 0, yLine, Width, yLine);
                    if (drawOuterSides) {
                        e.Graphics.DrawLine(pen, 0, 0, 0, Height - 1);
                        e.Graphics.DrawLine(pen, Width - 1, 0, Width - 1, Height - 1);
                        if (barDockEdge == 1) e.Graphics.DrawLine(pen, 0, 0, Width - 1, 0);
                        else e.Graphics.DrawLine(pen, 0, Height - 1, Width - 1, Height - 1);
                    }
                }
                return;
            }
            if (Width <= 6 || Height <= 4) {
                using (SolidBrush br = new SolidBrush(fillColor)) e.Graphics.FillRectangle(br, ClientRectangle);
                return;
            }
            e.Graphics.Clear(DrawUtil.ResolveBg(this));
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            Rectangle r = new Rectangle(1, 1, Width - 3, elevated ? Height - 4 : Height - 3);
            if (r.Width < 3 || r.Height < 3) return;
            if (elevated && !ThemePalette.IsDark) {
                Rectangle s2 = new Rectangle(r.X + 1, r.Y + 2, r.Width - 2, r.Height);
                using (GraphicsPath sp2 = DrawUtil.RoundedRect(s2, cornerRadius))
                using (SolidBrush sb2 = new SolidBrush(Color.FromArgb(8, 15, 23, 42))) e.Graphics.FillPath(sb2, sp2);
                Rectangle s1 = new Rectangle(r.X, r.Y + 1, r.Width, r.Height);
                using (GraphicsPath sp1 = DrawUtil.RoundedRect(s1, cornerRadius))
                using (SolidBrush sb1 = new SolidBrush(Color.FromArgb(14, 15, 23, 42))) e.Graphics.FillPath(sb1, sp1);
            }
            using (GraphicsPath path = DrawUtil.RoundedRect(r, cornerRadius)) {
                using (SolidBrush br = new SolidBrush(fillColor)) e.Graphics.FillPath(br, path);
                using (Pen pen = new Pen(borderColor, 1f)) e.Graphics.DrawPath(pen, path);
            }
            if (elevated && ThemePalette.IsDark && r.Width > cornerRadius * 2 + 4) {
                using (Pen hi = new Pen(Color.FromArgb(16, 255, 255, 255), 1f)) {
                    e.Graphics.DrawLine(hi, r.X + cornerRadius, r.Y + 1, r.Right - cornerRadius, r.Y + 1);
                }
            }
        }
    }

    public class GlassButton : Button {
        private bool primary = false;
        private bool dangerHover = false;
        private bool pill = false;
        private bool ghost = false;
        private Color dotColor = Color.Empty;
        private int statusTone = 0; // 0=Default, 1=Success, 2=Danger, 3=Warn
        public bool Primary { get { return primary; } set { primary = value; Invalidate(); } }
        public bool DangerHover { get { return dangerHover; } set { dangerHover = value; Invalidate(); } }
        public bool Pill { get { return pill; } set { pill = value; Invalidate(); } }
        public bool Ghost { get { return ghost; } set { ghost = value; Invalidate(); } }
        public Color DotColor { get { return dotColor; } set { dotColor = value; Invalidate(); } }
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
            int radius = pill ? Math.Max(4, r.Height / 2) : 8;
            Color fg;
            using (GraphicsPath path = DrawUtil.RoundedRect(r, radius)) {
                if (!Enabled) {
                    if (!ghost) {
                        using (SolidBrush br = new SolidBrush(ThemePalette.ButtonDisabled)) e.Graphics.FillPath(br, path);
                        using (Pen p = new Pen(ThemePalette.ButtonDisabledBorder, 1f)) e.Graphics.DrawPath(p, path);
                    }
                    fg = ThemePalette.ButtonDisabledText;
                } else if (Primary) {
                    Color c1 = pressing ? ThemePalette.Accent : (hovering ? ThemePalette.AccentHover : ThemePalette.Accent);
                    Color c2 = pressing ? ThemePalette.Accent : (hovering ? ThemePalette.AccentHover : ThemePalette.AccentEnd);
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
                } else if (ghost) {
                    if (hovering || pressing) {
                        using (SolidBrush br = new SolidBrush(ThemePalette.ButtonSecHover)) e.Graphics.FillPath(br, path);
                        fg = ThemePalette.Text;
                    } else {
                        fg = ThemePalette.Muted;
                    }
                } else {
                    Color bg = hovering ? ThemePalette.ButtonSecHover : ThemePalette.ButtonSec;
                    using (SolidBrush br = new SolidBrush(bg)) e.Graphics.FillPath(br, path);
                    using (Pen p = new Pen(ThemePalette.ButtonBorder, 1f)) e.Graphics.DrawPath(p, path);
                    fg = ThemePalette.Text;
                }
            }
            if (!dotColor.IsEmpty) {
                Size ts = TextRenderer.MeasureText(e.Graphics, Text, Font, new Size(Math.Max(1, Width - 20), Height), TextFormatFlags.NoPadding);
                int dotSz = Math.Max(6, Math.Min(8, Height / 4));
                int gap = 6;
                int totalW = Math.Min(Width - 12, dotSz + gap + ts.Width);
                int startX = Math.Max(8, (Width - totalW) / 2);
                int dotY = (Height - dotSz) / 2;
                using (SolidBrush dBr = new SolidBrush(dotColor)) e.Graphics.FillEllipse(dBr, startX, dotY, dotSz, dotSz);
                Rectangle tr = new Rectangle(startX + dotSz + gap, 0, Math.Max(1, Width - (startX + dotSz + gap) - 6), Height);
                TextRenderer.DrawText(e.Graphics, Text, Font, tr, fg, TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
            } else {
                TextRenderer.DrawText(e.Graphics, Text, Font, new Rectangle(8, 0, Math.Max(1, Width - 16), Height), fg, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
            }
        }
    }

    public class ModernComboBox : ComboBox {
        private bool hovering = false;
        private bool dropped = false;
        public ModernComboBox() {
            DropDownStyle = ComboBoxStyle.DropDownList;
            FlatStyle = FlatStyle.Flat;
            DrawMode = DrawMode.OwnerDrawFixed;
            ItemHeight = 26;
        }
        protected override void OnMouseEnter(EventArgs e) { hovering = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hovering = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnGotFocus(EventArgs e) { Invalidate(); base.OnGotFocus(e); }
        protected override void OnLostFocus(EventArgs e) { Invalidate(); base.OnLostFocus(e); }
        protected override void OnDropDown(EventArgs e) { dropped = true; Invalidate(); base.OnDropDown(e); }
        protected override void OnDropDownClosed(EventArgs e) { dropped = false; Invalidate(); base.OnDropDownClosed(e); }
        protected override void OnSelectedIndexChanged(EventArgs e) { Invalidate(); base.OnSelectedIndexChanged(e); }
        protected override void OnTextChanged(EventArgs e) { Invalidate(); base.OnTextChanged(e); }
        protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }
        protected override void OnResize(EventArgs e) { Invalidate(); base.OnResize(e); }
        private void DrawComboSurface(Graphics g) {
            if (Width < 6 || Height < 6) return;
            g.Clear(DrawUtil.ResolveBg(this));
            g.SmoothingMode = SmoothingMode.AntiAlias;
            Rectangle r = new Rectangle(1, 1, Width - 3, Height - 3);
            Color fill = Enabled ? ThemePalette.Input : ThemePalette.ButtonDisabled;
            Color bdr = !Enabled ? ThemePalette.ButtonDisabledBorder : ((Focused || dropped) ? ThemePalette.Accent : (hovering ? ThemePalette.ButtonBorder : ThemePalette.Border));
            using (GraphicsPath path = DrawUtil.RoundedRect(r, 7)) {
                using (SolidBrush br = new SolidBrush(fill)) g.FillPath(br, path);
                using (Pen pen = new Pen(bdr, 1f)) g.DrawPath(pen, path);
            }
            string txt = SelectedIndex >= 0 && SelectedIndex < Items.Count && Items[SelectedIndex] != null ? Items[SelectedIndex].ToString() : Text;
            Color fg = Enabled ? ThemePalette.Text : ThemePalette.ButtonDisabledText;
            Rectangle tr = new Rectangle(10, 0, Math.Max(1, Width - 34), Height);
            TextRenderer.DrawText(g, txt ?? string.Empty, Font, tr, fg, TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
            float cx = Width - 16f;
            float cy = Height / 2f;
            using (Pen chev = new Pen(Enabled ? ThemePalette.Muted : ThemePalette.ButtonDisabledText, 1.6f)) {
                chev.StartCap = LineCap.Round; chev.EndCap = LineCap.Round; chev.LineJoin = LineJoin.Round;
                g.DrawLines(chev, new PointF[] { new PointF(cx - 4f, cy - 2f), new PointF(cx, cy + 2f), new PointF(cx + 4f, cy - 2f) });
            }
        }
        protected override void WndProc(ref Message m) {
            const int WM_PAINT = 0x000F;
            const int WM_ERASEBKGND = 0x0014;
            const int WM_PRINT = 0x0317;
            const int WM_PRINTCLIENT = 0x0318;
            if (m.Msg == WM_ERASEBKGND) {
                m.Result = (IntPtr)1;
                return;
            }
            base.WndProc(ref m);
            if (m.Msg == WM_PAINT) {
                try {
                    using (Graphics g = Graphics.FromHwnd(Handle)) DrawComboSurface(g);
                } catch {}
            } else if ((m.Msg == WM_PRINT || m.Msg == WM_PRINTCLIENT) && m.WParam != IntPtr.Zero) {
                try {
                    using (Graphics g = Graphics.FromHdc(m.WParam)) DrawComboSurface(g);
                } catch {}
            }
        }
        protected override void OnDrawItem(DrawItemEventArgs e) {
            if (e.Index < 0 || e.Index >= Items.Count) return;
            bool isEdit = (e.State & DrawItemState.ComboBoxEdit) == DrawItemState.ComboBoxEdit;
            bool selected = !isEdit && ((e.State & DrawItemState.Selected) == DrawItemState.Selected);
            Color bg = selected ? ThemePalette.Selection : (isEdit ? ThemePalette.Input : ThemePalette.Card);
            Color fg = Enabled ? ThemePalette.Text : ThemePalette.ButtonDisabledText;
            using (SolidBrush b = new SolidBrush(bg)) e.Graphics.FillRectangle(b, e.Bounds);
            string txt = Items[e.Index] != null ? Items[e.Index].ToString() : string.Empty;
            Rectangle tr = new Rectangle(e.Bounds.X + 10, e.Bounds.Y, Math.Max(1, e.Bounds.Width - 16), e.Bounds.Height);
            TextRenderer.DrawText(e.Graphics, txt, Font, tr, fg, TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        }
    }

    public class ModernCheckBox : Control {
        private bool isChecked = false;
        private bool hovering = false;
        public event EventHandler CheckedChanged;
        public bool Checked {
            get { return isChecked; }
            set {
                if (isChecked != value) {
                    isChecked = value;
                    Invalidate();
                    if (CheckedChanged != null) CheckedChanged(this, EventArgs.Empty);
                }
            }
        }
        public ModernCheckBox() {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor, true);
            BackColor = Color.Transparent;
            Cursor = Cursors.Hand;
        }
        public void PerformClick() {
            if (Enabled) Checked = !Checked;
        }
        protected override void OnTextChanged(EventArgs e) { Invalidate(); base.OnTextChanged(e); }
        protected override void OnEnabledChanged(EventArgs e) { base.OnEnabledChanged(e); Cursor = Enabled ? Cursors.Hand : Cursors.Default; Invalidate(); }
        protected override void OnMouseEnter(EventArgs e) { hovering = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hovering = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnClick(EventArgs e) { PerformClick(); base.OnClick(e); }
        protected override void OnKeyDown(KeyEventArgs e) {
            if (e.KeyCode == Keys.Space) {
                PerformClick();
                e.Handled = true;
                return;
            }
            base.OnKeyDown(e);
        }
        protected override void OnPaintBackground(PaintEventArgs e) { e.Graphics.Clear(DrawUtil.ResolveBg(this)); }
        protected override void OnPaint(PaintEventArgs e) {
            e.Graphics.Clear(DrawUtil.ResolveBg(this));
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            int boxSz = Math.Max(14, Math.Min(18, Height - 4));
            int boxX = 1;
            int boxY = (Height - boxSz) / 2;
            Rectangle boxR = new Rectangle(boxX, boxY, boxSz, boxSz);
            using (GraphicsPath bp = DrawUtil.RoundedRect(boxR, 5)) {
                if (!Enabled) {
                    using (SolidBrush br = new SolidBrush(ThemePalette.ButtonDisabled)) e.Graphics.FillPath(br, bp);
                    using (Pen pn = new Pen(ThemePalette.ButtonDisabledBorder, 1f)) e.Graphics.DrawPath(pn, bp);
                } else if (isChecked) {
                    Color c = hovering ? ThemePalette.AccentHover : ThemePalette.Accent;
                    using (SolidBrush br = new SolidBrush(c)) e.Graphics.FillPath(br, bp);
                    using (Pen cp = new Pen(Color.White, 1.9f)) {
                        cp.StartCap = LineCap.Round; cp.EndCap = LineCap.Round; cp.LineJoin = LineJoin.Round;
                        e.Graphics.DrawLines(cp, new PointF[] {
                            new PointF(boxX + boxSz * 0.24f, boxY + boxSz * 0.52f),
                            new PointF(boxX + boxSz * 0.44f, boxY + boxSz * 0.72f),
                            new PointF(boxX + boxSz * 0.78f, boxY + boxSz * 0.29f)
                        });
                    }
                } else {
                    using (SolidBrush br = new SolidBrush(ThemePalette.Input)) e.Graphics.FillPath(br, bp);
                    using (Pen pn = new Pen(hovering ? ThemePalette.Accent : ThemePalette.CheckboxBorder, 1.25f)) e.Graphics.DrawPath(pn, bp);
                }
            }
            int tx = boxX + boxSz + 8;
            Color fg = Enabled ? ThemePalette.Text : ThemePalette.ButtonDisabledText;
            TextRenderer.DrawText(e.Graphics, Text ?? string.Empty, Font, new Rectangle(tx, 0, Math.Max(1, Width - tx - 2), Height), fg, TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        }
    }

    public class CompactStepper : Control {
        private decimal minimum = 1m;
        private decimal maximum = 60m;
        private decimal val = 8m;
        private string suffix = "s";
        private int hoverPart = 0; // -1=minus, 0=none, 1=plus
        public event EventHandler ValueChanged;
        public decimal Minimum { get { return minimum; } set { minimum = value; if (val < minimum) Value = minimum; Invalidate(); } }
        public decimal Maximum { get { return maximum; } set { maximum = value; if (val > maximum) Value = maximum; Invalidate(); } }
        public string Suffix { get { return suffix; } set { suffix = value ?? ""; Invalidate(); } }
        public decimal Value {
            get { return val; }
            set {
                decimal clamped = Math.Max(minimum, Math.Min(maximum, value));
                if (val != clamped) {
                    val = clamped;
                    Invalidate();
                    if (ValueChanged != null) ValueChanged(this, EventArgs.Empty);
                }
            }
        }
        public CompactStepper() {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor, true);
            BackColor = Color.Transparent;
            Cursor = Cursors.Hand;
        }
        protected override void OnEnabledChanged(EventArgs e) { base.OnEnabledChanged(e); Cursor = Enabled ? Cursors.Hand : Cursors.Default; Invalidate(); }
        protected override void OnMouseMove(MouseEventArgs e) {
            int btnW = Math.Max(20, Math.Min(28, Width / 3));
            int np = !Enabled ? 0 : (e.X < btnW ? -1 : (e.X >= Width - btnW ? 1 : 0));
            if (np != hoverPart) { hoverPart = np; Invalidate(); }
            base.OnMouseMove(e);
        }
        protected override void OnMouseLeave(EventArgs e) { if (hoverPart != 0) { hoverPart = 0; Invalidate(); } base.OnMouseLeave(e); }
        protected override void OnMouseDown(MouseEventArgs e) {
            if (Enabled && e.Button == MouseButtons.Left) {
                int btnW = Math.Max(20, Math.Min(28, Width / 3));
                if (e.X < btnW) Value = val - 1m;
                else if (e.X >= Width - btnW) Value = val + 1m;
            }
            base.OnMouseDown(e);
        }
        protected override void OnMouseWheel(MouseEventArgs e) {
            if (Enabled && e.Delta != 0) Value = val + (e.Delta > 0 ? 1m : -1m);
            base.OnMouseWheel(e);
        }
        protected override void OnPaintBackground(PaintEventArgs e) { e.Graphics.Clear(DrawUtil.ResolveBg(this)); }
        protected override void OnPaint(PaintEventArgs e) {
            e.Graphics.Clear(DrawUtil.ResolveBg(this));
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            Rectangle r = new Rectangle(1, 1, Width - 3, Height - 3);
            if (r.Width < 12 || r.Height < 8) return;
            Color bg = Enabled ? ThemePalette.Input : ThemePalette.ButtonDisabled;
            Color bdr = Enabled ? ThemePalette.Border : ThemePalette.ButtonDisabledBorder;
            int btnW = Math.Max(20, Math.Min(28, Width / 3));
            using (GraphicsPath path = DrawUtil.RoundedRect(r, 7)) {
                using (SolidBrush br = new SolidBrush(bg)) e.Graphics.FillPath(br, path);
                if (Enabled && hoverPart != 0) {
                    e.Graphics.SetClip(path);
                    Rectangle hr = hoverPart < 0 ? new Rectangle(0, 0, btnW, Height) : new Rectangle(Width - btnW, 0, btnW, Height);
                    using (SolidBrush hbr = new SolidBrush(ThemePalette.ButtonSecHover)) e.Graphics.FillRectangle(hbr, hr);
                    e.Graphics.ResetClip();
                }
                using (Pen pen = new Pen(bdr, 1f)) e.Graphics.DrawPath(pen, path);
            }
            using (Pen sep = new Pen(ThemePalette.Divider, 1f)) {
                e.Graphics.DrawLine(sep, btnW, r.Y + 4, btnW, r.Bottom - 4);
                e.Graphics.DrawLine(sep, Width - btnW, r.Y + 4, Width - btnW, r.Bottom - 4);
            }
            Color fg = Enabled ? ThemePalette.Text : ThemePalette.ButtonDisabledText;
            Color opFg = Enabled ? ThemePalette.Muted : ThemePalette.ButtonDisabledText;
            TextRenderer.DrawText(e.Graphics, "−", Font, new Rectangle(1, 0, btnW, Height), hoverPart < 0 ? fg : opFg, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
            TextRenderer.DrawText(e.Graphics, ((int)val).ToString() + suffix, Font, new Rectangle(btnW, 0, Math.Max(1, Width - btnW * 2), Height), fg, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
            TextRenderer.DrawText(e.Graphics, "+", Font, new Rectangle(Width - btnW, 0, btnW, Height), hoverPart > 0 ? fg : opFg, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
        }
    }

    public class RoundRowItem {
        public int RoundNumber { get; set; }
        public int KillCount { get; set; }
        public string Summary { get; set; }
        public string TooltipText { get; set; }
        public bool Checked { get; set; }
        public string HighlightTag { get; set; }
        public int HighlightLevel { get; set; }
        public string ClutchTag { get; set; }
        public bool ClutchWon { get; set; }
        public string[] ExtraTags { get; set; }
        public RoundRowItem() {
            Summary = string.Empty;
            TooltipText = string.Empty;
            HighlightTag = string.Empty;
            ClutchTag = string.Empty;
            ClutchWon = false;
            ExtraTags = new string[0];
        }
        public override string ToString() {
            return Summary ?? string.Empty;
        }
    }

    public class RoundChecklistBox : ListBox {
        [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)]
        private static extern int SetWindowTheme(IntPtr hWnd, string pszSubAppName, string pszSubIdList);
        [DllImport("uxtheme.dll", EntryPoint = "#133")]
        private static extern bool AllowDarkModeForWindow(IntPtr hWnd, bool allow);
        public event EventHandler CheckChanged;
        private int hoverIndex = -1;
        public RoundChecklistBox() {
            DrawMode = DrawMode.OwnerDrawFixed;
            BorderStyle = BorderStyle.None;
            IntegralHeight = false;
            DoubleBuffered = true;
            ItemHeight = 40;
        }
        public void ApplyScrollChrome() {
            if (!IsHandleCreated) return;
            try { AllowDarkModeForWindow(Handle, ThemePalette.IsDark); } catch {}
            try { SetWindowTheme(Handle, ThemePalette.IsDark ? "DarkMode_Explorer" : "Explorer", null); } catch {}
        }
        protected override void OnHandleCreated(EventArgs e) {
            base.OnHandleCreated(e);
            ApplyScrollChrome();
        }
        public void SetItemChecked(int index, bool value) {
            if (index < 0 || index >= Items.Count) return;
            var item = Items[index] as RoundRowItem;
            if (item == null || item.Checked == value) return;
            item.Checked = value;
            Invalidate(GetItemRectangle(index));
            if (CheckChanged != null) CheckChanged(this, EventArgs.Empty);
        }
        public bool GetItemChecked(int index) {
            if (index < 0 || index >= Items.Count) return false;
            var item = Items[index] as RoundRowItem;
            return item != null && item.Checked;
        }
        public int GetCheckedCount() {
            int n = 0;
            for (int i = 0; i < Items.Count; i++) {
                var it = Items[i] as RoundRowItem;
                if (it != null && it.Checked) n++;
            }
            return n;
        }
        public void ToggleItemChecked(int index) {
            if (index < 0 || index >= Items.Count) return;
            var item = Items[index] as RoundRowItem;
            if (item == null) return;
            item.Checked = !item.Checked;
            Invalidate(GetItemRectangle(index));
            if (CheckChanged != null) CheckChanged(this, EventArgs.Empty);
        }
        protected override void OnMouseMove(MouseEventArgs e) {
            int ni = IndexFromPoint(e.Location);
            if (ni < 0 || ni >= Items.Count) ni = -1;
            if (ni != hoverIndex) {
                int old = hoverIndex;
                hoverIndex = ni;
                if (old >= 0 && old < Items.Count) Invalidate(GetItemRectangle(old));
                if (hoverIndex >= 0 && hoverIndex < Items.Count) Invalidate(GetItemRectangle(hoverIndex));
            }
            base.OnMouseMove(e);
        }
        protected override void OnMouseLeave(EventArgs e) {
            if (hoverIndex >= 0) {
                int old = hoverIndex;
                hoverIndex = -1;
                if (old < Items.Count) Invalidate(GetItemRectangle(old));
            }
            base.OnMouseLeave(e);
        }
        protected override void OnMouseDown(MouseEventArgs e) {
            base.OnMouseDown(e);
            if (e.Button != MouseButtons.Left) return;
            int idx = IndexFromPoint(e.Location);
            if (idx >= 0 && idx < Items.Count) ToggleItemChecked(idx);
        }
        protected override void OnKeyDown(KeyEventArgs e) {
            if (e.KeyCode == Keys.Space && SelectedIndex >= 0 && SelectedIndex < Items.Count) {
                ToggleItemChecked(SelectedIndex);
                e.Handled = true;
                e.SuppressKeyPress = true;
                return;
            }
            base.OnKeyDown(e);
        }
        private static int DrawTagPill(Graphics g, Font f, int x, int rowTop, int rowH, string text, Color bg, Color border, Color fg) {
            if (string.IsNullOrEmpty(text)) return x;
            Size sz = TextRenderer.MeasureText(g, text, f, new Size(200, rowH), TextFormatFlags.NoPadding);
            int pw = sz.Width + 12;
            int ph = Math.Min(rowH - 12, 22);
            int py = rowTop + (rowH - ph) / 2;
            Rectangle pr = new Rectangle(x, py, pw, ph);
            using (GraphicsPath pp = DrawUtil.RoundedRect(pr, 6)) {
                using (SolidBrush br = new SolidBrush(bg)) g.FillPath(br, pp);
                using (Pen pn = new Pen(border, 1f)) g.DrawPath(pn, pp);
            }
            TextRenderer.DrawText(g, text, f, pr, fg, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
            return x + pw + 6;
        }
        protected override void OnDrawItem(DrawItemEventArgs e) {
            if (e.Index < 0 || e.Index >= Items.Count) return;
            var item = Items[e.Index] as RoundRowItem;
            if (item == null) return;
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            bool isHover = (e.Index == hoverIndex);
            Color rowBg = item.Checked ? ThemePalette.Selection : (isHover ? ThemePalette.HoverRow : ThemePalette.Input);
            using (SolidBrush bgBr = new SolidBrush(rowBg)) g.FillRectangle(bgBr, e.Bounds);

            if (item.Checked) {
                Rectangle barR = new Rectangle(e.Bounds.X + 2, e.Bounds.Y + 7, 3, Math.Max(8, e.Bounds.Height - 14));
                using (GraphicsPath barP = DrawUtil.RoundedRect(barR, 2))
                using (SolidBrush barBr = new SolidBrush(ThemePalette.Accent)) g.FillPath(barBr, barP);
            }

            int boxSz = Math.Max(14, Math.Min(17, e.Bounds.Height - 20));
            int boxX = e.Bounds.X + 12;
            int boxY = e.Bounds.Y + (e.Bounds.Height - boxSz) / 2;
            Rectangle cbRect = new Rectangle(boxX, boxY, boxSz, boxSz);
            using (GraphicsPath cbPath = DrawUtil.RoundedRect(cbRect, 5)) {
                if (item.Checked) {
                    using (SolidBrush br = new SolidBrush(ThemePalette.Accent)) g.FillPath(br, cbPath);
                    using (Pen cp = new Pen(Color.White, 1.9f)) {
                        cp.StartCap = LineCap.Round; cp.EndCap = LineCap.Round; cp.LineJoin = LineJoin.Round;
                        PointF p1 = new PointF(boxX + boxSz * 0.24f, boxY + boxSz * 0.52f);
                        PointF p2 = new PointF(boxX + boxSz * 0.44f, boxY + boxSz * 0.72f);
                        PointF p3 = new PointF(boxX + boxSz * 0.78f, boxY + boxSz * 0.29f);
                        g.DrawLines(cp, new PointF[] { p1, p2, p3 });
                    }
                } else {
                    using (SolidBrush br = new SolidBrush(ThemePalette.Card)) g.FillPath(br, cbPath);
                    using (Pen pn = new Pen(isHover ? ThemePalette.Accent : ThemePalette.CheckboxBorder, 1.25f)) g.DrawPath(pn, cbPath);
                }
            }

            int x = boxX + boxSz + 10;
            using (Font boldF = new Font(Font.FontFamily, Font.Size, FontStyle.Bold))
            using (Font tagF = new Font(Font.FontFamily, Math.Max(7.5f, Font.Size - 1.0f), FontStyle.Bold)) {
                string rTxt = "R" + item.RoundNumber.ToString();
                Size rSz = TextRenderer.MeasureText(g, rTxt, boldF, new Size(80, e.Bounds.Height), TextFormatFlags.NoPadding);
                int rW = Math.Max(34, rSz.Width + 6);
                TextRenderer.DrawText(g, rTxt, boldF, new Rectangle(x, e.Bounds.Y, rW, e.Bounds.Height), ThemePalette.Text, TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
                x += rW + 6;

                if (!string.IsNullOrEmpty(item.HighlightTag)) {
                    Color hBg = item.HighlightLevel >= 3 ? ThemePalette.WarnBg : (item.HighlightLevel == 2 ? ThemePalette.CoralBg : ThemePalette.IndigoPillBg);
                    Color hBd = item.HighlightLevel >= 3 ? ThemePalette.WarnBorder : (item.HighlightLevel == 2 ? ThemePalette.CoralBorder : ThemePalette.IndigoPillBorder);
                    Color hFg = item.HighlightLevel >= 3 ? ThemePalette.WarnFg : (item.HighlightLevel == 2 ? ThemePalette.CoralFg : ThemePalette.IndigoPillFg);
                    x = DrawTagPill(g, tagF, x, e.Bounds.Y, e.Bounds.Height, item.HighlightTag, hBg, hBd, hFg);
                }
                if (!string.IsNullOrEmpty(item.ClutchTag)) {
                    Color cBg = item.ClutchWon ? ThemePalette.SuccessBg : ThemePalette.ButtonSec;
                    Color cBd = item.ClutchWon ? ThemePalette.SuccessBorder : ThemePalette.ButtonBorder;
                    Color cFg = item.ClutchWon ? ThemePalette.SuccessFg : ThemePalette.Muted;
                    x = DrawTagPill(g, tagF, x, e.Bounds.Y, e.Bounds.Height, item.ClutchTag, cBg, cBd, cFg);
                }
                if (item.ExtraTags != null) {
                    int drawn = 0;
                    for (int ti = 0; ti < item.ExtraTags.Length && drawn < 3; ti++) {
                        if (string.IsNullOrEmpty(item.ExtraTags[ti])) continue;
                        x = DrawTagPill(g, tagF, x, e.Bounds.Y, e.Bounds.Height, item.ExtraTags[ti], ThemePalette.ButtonSec, ThemePalette.ButtonBorder, ThemePalette.Muted);
                        drawn++;
                    }
                }
            }

            int remW = Math.Max(20, e.Bounds.Right - x - 10);
            Color txtCol = item.KillCount > 0 ? ThemePalette.Text : ThemePalette.Muted;
            TextRenderer.DrawText(g, item.Summary ?? string.Empty, Font, new Rectangle(x, e.Bounds.Y, remW, e.Bounds.Height), txtCol, TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);

            using (Pen sep = new Pen(ThemePalette.Divider, 1f)) {
                g.DrawLine(sep, e.Bounds.X + 12, e.Bounds.Bottom - 1, e.Bounds.Right - 12, e.Bounds.Bottom - 1);
            }
        }
    }

    public static class AvatarCompositor {
        public static bool HasAlpha(Bitmap src) {
            if (src == null || !Image.IsAlphaPixelFormat(src.PixelFormat)) return false;
            int w = src.Width, h = src.Height;
            if (w <= 0 || h <= 0) return false;
            using (Bitmap argb = new Bitmap(w, h, PixelFormat.Format32bppArgb)) {
                using (Graphics g = Graphics.FromImage(argb)) {
                    g.CompositingMode = CompositingMode.SourceCopy;
                    g.Clear(Color.Transparent);
                    g.DrawImage(src, new Rectangle(0, 0, w, h), 0, 0, w, h, GraphicsUnit.Pixel);
                }
                BitmapData bd = argb.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
                try {
                    int stride = Math.Abs(bd.Stride);
                    byte[] px = new byte[stride * h];
                    Marshal.Copy(bd.Scan0, px, 0, px.Length);
                    int trans = 0;
                    bool cornerTrans = false;
                    for (int y = 0; y < h; y++) {
                        int row = y * stride;
                        for (int x = 0; x < w; x++) {
                            byte a = px[row + x * 4 + 3];
                            if (a < 250) {
                                trans++;
                                if ((x == 0 || x == w - 1) && (y == 0 || y == h - 1)) cornerTrans = true;
                            }
                        }
                    }
                    return trans > 0 && (cornerTrans || trans >= Math.Max(4, (w * h) / 200));
                } finally {
                    argb.UnlockBits(bd);
                }
            }
        }

        public static byte[] BuildAvatarPngBytes(Bitmap src, string bgMode) {
            if (src == null || src.Width <= 0 || src.Height <= 0) return null;
            int w = src.Width, h = src.Height;
            using (Bitmap argb = new Bitmap(w, h, PixelFormat.Format32bppArgb)) {
                using (Graphics g = Graphics.FromImage(argb)) {
                    g.CompositingMode = CompositingMode.SourceCopy;
                    g.Clear(Color.Transparent);
                    g.DrawImage(src, new Rectangle(0, 0, w, h), 0, 0, w, h, GraphicsUnit.Pixel);
                }
                BitmapData bd = argb.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadWrite, PixelFormat.Format32bppArgb);
                int minX = w, minY = h, maxX = -1, maxY = -1;
                bool hasAlpha = false;
                Color bgColor = Color.FromArgb(255, 0, 0, 0);
                try {
                    int stride = Math.Abs(bd.Stride);
                    byte[] px = new byte[stride * h];
                    Marshal.Copy(bd.Scan0, px, 0, px.Length);

                    int transparentCount = 0;
                    bool cornerTransparent = false;
                    double sumW = 0, sumLumW = 0, sumSatW = 0, sumMaxChW = 0, darkW = 0, lightW = 0;

                    for (int y = 0; y < h; y++) {
                        int row = y * stride;
                        for (int x = 0; x < w; x++) {
                            int o = row + x * 4;
                            byte b = px[o];
                            byte gg = px[o + 1];
                            byte r = px[o + 2];
                            byte a = px[o + 3];
                            if (a < 250) {
                                transparentCount++;
                                if ((x == 0 || x == w - 1) && (y == 0 || y == h - 1)) cornerTransparent = true;
                            }
                            if (a >= 16) {
                                if (x < minX) minX = x;
                                if (x > maxX) maxX = x;
                                if (y < minY) minY = y;
                                if (y > maxY) maxY = y;
                            }
                            if (a >= 40) {
                                double wt = a / 255.0;
                                double lum = 0.299 * r + 0.587 * gg + 0.114 * b;
                                int maxCh = Math.Max(r, Math.Max(gg, b));
                                int minCh = Math.Min(r, Math.Min(gg, b));
                                double sat = maxCh - minCh;
                                sumW += wt;
                                sumLumW += lum * wt;
                                sumSatW += sat * wt;
                                sumMaxChW += maxCh * wt;
                                if (lum < 65.0 && maxCh < 100) darkW += wt;
                                if (lum > 190.0 || maxCh > 215) lightW += wt;
                            }
                        }
                    }

                    hasAlpha = transparentCount > 0 && (cornerTransparent || transparentCount >= Math.Max(4, (w * h) / 200));
                    if (hasAlpha) {
                        string mode = (bgMode ?? "auto").Trim().ToLowerInvariant();
                        double avgLum = sumW > 0 ? (sumLumW / sumW) : 128.0;
                        double avgSat = sumW > 0 ? (sumSatW / sumW) : 0.0;
                        double avgMaxCh = sumW > 0 ? (sumMaxChW / sumW) : 128.0;
                        double darkFrac = sumW > 0 ? (darkW / sumW) : 0.0;
                        double lightFrac = sumW > 0 ? (lightW / sumW) : 0.0;

                        if (mode == "white") {
                            bgColor = Color.FromArgb(255, 255, 255, 255);
                        } else if (mode == "soft_white") {
                            bgColor = Color.FromArgb(255, 244, 246, 249);
                        } else if (mode == "gray") {
                            bgColor = Color.FromArgb(255, 110, 116, 128);
                        } else if (mode == "dark_invert") {
                            bgColor = Color.FromArgb(255, 0, 0, 0);
                            if (avgLum < 95.0 && avgSat < 55.0) {
                                for (int y = 0; y < h; y++) {
                                    int row = y * stride;
                                    for (int x = 0; x < w; x++) {
                                        int o = row + x * 4;
                                        if (px[o + 3] > 0) {
                                            px[o] = (byte)(255 - px[o]);
                                            px[o + 1] = (byte)(255 - px[o + 1]);
                                            px[o + 2] = (byte)(255 - px[o + 2]);
                                        }
                                    }
                                }
                                Marshal.Copy(px, 0, bd.Scan0, px.Length);
                            } else if (avgLum < 85.0 && avgMaxCh < 115.0) {
                                for (int y = 0; y < h; y++) {
                                    int row = y * stride;
                                    for (int x = 0; x < w; x++) {
                                        int o = row + x * 4;
                                        if (px[o + 3] > 0) {
                                            px[o] = (byte)Math.Min(255, px[o] + 95);
                                            px[o + 1] = (byte)Math.Min(255, px[o + 1] + 95);
                                            px[o + 2] = (byte)Math.Min(255, px[o + 2] + 95);
                                        }
                                    }
                                }
                                Marshal.Copy(px, 0, bd.Scan0, px.Length);
                            }
                        } else if (mode == "black") {
                            bgColor = Color.FromArgb(255, 0, 0, 0);
                        } else {
                            if (darkFrac >= 0.22 && lightFrac >= 0.22) {
                                bgColor = Color.FromArgb(255, 110, 116, 128);
                            } else if ((avgLum < 90.0 && avgMaxCh < 115.0) || (darkFrac >= 0.65 && lightFrac < 0.15)) {
                                bgColor = Color.FromArgb(255, 244, 246, 249);
                            } else {
                                bgColor = Color.FromArgb(255, 0, 0, 0);
                            }
                        }
                    }
                } finally {
                    argb.UnlockBits(bd);
                }

                Rectangle srcRect;
                if (hasAlpha && minX <= maxX && minY <= maxY) {
                    int tx = Math.Max(0, minX - 1);
                    int ty = Math.Max(0, minY - 1);
                    int tr = Math.Min(w - 1, maxX + 1);
                    int tb = Math.Min(h - 1, maxY + 1);
                    srcRect = new Rectangle(tx, ty, Math.Max(1, tr - tx + 1), Math.Max(1, tb - ty + 1));
                } else if (hasAlpha) {
                    srcRect = new Rectangle(0, 0, w, h);
                } else {
                    int side = Math.Min(w, h);
                    srcRect = new Rectangle((w - side) / 2, (h - side) / 2, side, side);
                }

                int[] sizes = new[] { 64, 48, 36, 32 };
                foreach (int canvasSz in sizes) {
                    using (Bitmap outBmp = new Bitmap(canvasSz, canvasSz, PixelFormat.Format24bppRgb)) {
                        using (Graphics og = Graphics.FromImage(outBmp)) {
                            og.Clear(bgColor);
                            og.InterpolationMode = InterpolationMode.HighQualityBicubic;
                            og.SmoothingMode = SmoothingMode.HighQuality;
                            og.PixelOffsetMode = PixelOffsetMode.HighQuality;
                            if (hasAlpha) {
                                int maxInner = (int)Math.Round(canvasSz * 0.84);
                                double sc = Math.Min(maxInner / (double)srcRect.Width, maxInner / (double)srcRect.Height);
                                int dw = Math.Max(1, (int)Math.Round(srcRect.Width * sc));
                                int dh = Math.Max(1, (int)Math.Round(srcRect.Height * sc));
                                int dx = (canvasSz - dw) / 2;
                                int dy = (canvasSz - dh) / 2;
                                og.DrawImage(argb, new Rectangle(dx, dy, dw, dh), srcRect, GraphicsUnit.Pixel);
                            } else {
                                og.DrawImage(argb, new Rectangle(0, 0, canvasSz, canvasSz), srcRect, GraphicsUnit.Pixel);
                            }
                        }
                        using (MemoryStream ms = new MemoryStream()) {
                            outBmp.Save(ms, ImageFormat.Png);
                            byte[] png = ms.ToArray();
                            if (png.Length > 8 && png.Length <= 16384) return png;
                        }
                    }
                }
            }
            return null;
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
        $script:Theme.WarnBg, $script:Theme.WarnHover, $script:Theme.WarnBorder, $script:Theme.WarnFg,
        $script:Theme.HoverRow, $script:Theme.CoralBg, $script:Theme.CoralBorder, $script:Theme.CoralFg,
        $script:Theme.IndigoPillBg, $script:Theme.IndigoPillBorder, $script:Theme.IndigoPillFg
    )
}
Sync-Palette

function Dpx([double]$v) { return [int][Math]::Round($v * $script:UiScale) }

$script:SectionBadgePanels = New-Object System.Collections.ArrayList
$script:SectionBadgeLabels = New-Object System.Collections.ArrayList

function New-Panel {
    param([Windows.Forms.Control]$Parent, [int]$X, [int]$Y, [int]$W, [int]$H, [Drawing.Color]$Fill = [Drawing.Color]::Empty, [Drawing.Color]$Border = [Drawing.Color]::Empty, [switch]$Card, [switch]$Elevated)
    $p = New-Object CSGO2CS2App.RoundPanel
    $p.Location = New-Object Drawing.Point($X, $Y)
    $p.Size = New-Object Drawing.Size($W, $H)
    $p.FillColor = if ($Fill.IsEmpty) { $script:Theme.Card } else { $Fill }
    $p.BorderColor = if ($Border.IsEmpty) { $script:Theme.Border } else { $Border }
    if ($Elevated) { $p.Elevated = $true }
    if ($W -le 6 -or $H -le 6) { $p.CornerRadius = 2 }
    $Parent.Controls.Add($p)
    if ($Card) { [void]$script:CardPanels.Add($p) }
    return $p
}

function Add-SectionHeader {
    param([Windows.Forms.Control]$Parent, [string]$Num, [string]$Title, [int]$X, [int]$Y, [int]$W)
    $badge = New-Panel $Parent $X $Y (Dpx 26) (Dpx 20) $script:Theme.IndigoPillBg $script:Theme.IndigoPillBorder
    $badge.CornerRadius = 6
    [void]$script:SectionBadgePanels.Add($badge)
    $nLbl = New-Label $badge $Num 0 0 (Dpx 26) (Dpx 20) -FontSize 8.25 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.IndigoPillFg
    $nLbl.TextAlign = [Drawing.ContentAlignment]::MiddleCenter
    [void]$script:SectionBadgeLabels.Add($nLbl)
    $tLbl = New-Label $Parent $Title ($X + (Dpx 34)) ($Y - 1) ([Math]::Max((Dpx 60), $W - (Dpx 34))) (Dpx 22) -FontSize 9.75 -Style ([Drawing.FontStyle]::Bold)
    return $tLbl
}

function Resolve-JsScript([string]$BaseName) {
    $bundle = Join-Path $script:Root ("dist\$BaseName.bundle.js")
    if (Test-Path -LiteralPath $bundle -PathType Leaf) { return $bundle }
    return (Join-Path $script:Root ("src\$BaseName.js"))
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
        [Drawing.Color]$Color = [Drawing.Color]::Empty, [switch]$Wrap, [switch]$Passthrough
    )
    $l = if ($Passthrough) { New-Object CSGO2CS2App.TitleLabel } else { New-Object Windows.Forms.Label }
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
    $fullArgs = @('--no-deprecation') + @($NodeArgs)
    $res = Invoke-ProcessStreaming (Resolve-NodeExePath) $fullArgs $TimeoutSeconds $OnLine
    if ($res.exitCode -ne 0) {
        $msg = (@($res.errorLines) + @($res.outputLines) | Select-Object -Last 6) -join "`r`n"
        if ([string]::IsNullOrWhiteSpace($msg)) { $msg = "Node 进程失败（退出码 $($res.exitCode)）" }
        throw $msg
    }
    return ($res.outputLines -join "`r`n")
}

function Get-Cs2ReplayEnvironmentStatus([string]$Cs2ExePath = '') {
    $envScript = Join-Path $script:Root 'tools\cs2-replay-env.ps1'
    $exporterBundle = Join-Path $script:Root 'dist\export-csgo-to-dtr.bundle.js'
    $exporterSrc = Join-Path $script:Root 'src\export-csgo-to-dtr.js'
    $exporter = if (Test-Path -LiteralPath $exporterBundle -PathType Leaf) { $exporterBundle } else { $exporterSrc }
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

function Convert-ImageToCs2AvatarPng([string]$SourceImagePath, [string]$DestPngPath, [string]$BgMode = '') {
    if (-not (Test-Path -LiteralPath $SourceImagePath -PathType Leaf)) {
        throw "找不到选择的图片文件：$SourceImagePath"
    }
    $effMode = if (-not [string]::IsNullOrWhiteSpace($BgMode)) {
        $BgMode.Trim().ToLowerInvariant()
    } elseif ($script:Settings -and $script:Settings.PSObject.Properties['avatarBgMode'] -and -not [string]::IsNullOrWhiteSpace([string]$script:Settings.avatarBgMode)) {
        ([string]$script:Settings.avatarBgMode).Trim().ToLowerInvariant()
    } else { 'auto' }
    if ($effMode -notin @('auto', 'dark_invert', 'black', 'soft_white', 'white', 'gray')) { $effMode = 'auto' }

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
        $hasAlpha = [CSGO2CS2App.AvatarCompositor]::HasAlpha($bmp)
        $rawBytes = [IO.File]::ReadAllBytes($SourceImagePath)
        if ((-not $hasAlpha) -and ($w -eq $h) -and $rawBytes.Length -gt 8 -and $rawBytes.Length -le 16384 -and
            $rawBytes[0] -eq 0x89 -and $rawBytes[1] -eq 0x50 -and $rawBytes[2] -eq 0x4E -and $rawBytes[3] -eq 0x47) {
            [IO.File]::WriteAllBytes($DestPngPath, $rawBytes)
            return $DestPngPath
        }
        $pngBytes = [CSGO2CS2App.AvatarCompositor]::BuildAvatarPngBytes($bmp, $effMode)
        if ($null -ne $pngBytes -and $pngBytes.Length -gt 8 -and $pngBytes.Length -le 16384) {
            [IO.File]::WriteAllBytes($DestPngPath, $pngBytes)
            return $DestPngPath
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
    $dlg.Text = if ($script:Lang -eq 'en') { 'Avatar Manager' } else { '历史头像快捷管理' }
    if ($null -ne $script:AppIcon) { $dlg.Icon = $script:AppIcon }
    $dlg.StartPosition = [Windows.Forms.FormStartPosition]::CenterParent
    $dlg.ClientSize = New-Object Drawing.Size((Dpx 720), (Dpx 584))
    $dlg.MinimumSize = New-Object Drawing.Size((Dpx 620), (Dpx 506))
    $dlg.MinimizeBox = $false; $dlg.MaximizeBox = $false; $dlg.ShowInTaskbar = $false
    $dlg.BackColor = $script:Theme.Background; $dlg.ForeColor = $script:Theme.Text

    $hintTxt = if ($script:Lang -eq 'en') {
        'Applies only to the current demo; drag & drop PNG/JPG/BMP onto any row (auto-contrasts & trims transparent logos):'
    } else {
        '仅对当前 DEM 生效；支持将 PNG/JPG/BMP 直接拖入列表行替换（透明队标自动按明暗配色并裁边）：'
    }
    $lblHint = New-Label $dlg $hintTxt (Dpx 18) (Dpx 12) (Dpx 684) (Dpx 20) -FontSize 8.75 -Color $script:Theme.Muted
    $lblHint.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right

    $libBar = New-Panel $dlg (Dpx 18) (Dpx 38) (Dpx 684) (Dpx 38)
    $libBar.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
    [void](New-Label $libBar $(if ($script:Lang -eq 'en') { 'Logos:' } else { '队标库：' }) (Dpx 10) (Dpx 9) (Dpx 54) (Dpx 20) -FontSize 8.75 -Color $script:Theme.Muted)
    $cmbLogoLib = New-Object CSGO2CS2App.ModernComboBox
    $cmbLogoLib.Location = New-Object Drawing.Point((Dpx 68), (Dpx 4))
    $cmbLogoLib.Size = New-Object Drawing.Size((Dpx 284), (Dpx 32))
    $cmbLogoLib.ItemHeight = Dpx 26
    $cmbLogoLib.Font = New-Object Drawing.Font('Microsoft YaHei UI', 9)
    $cmbLogoLib.BackColor = $script:Theme.Input; $cmbLogoLib.ForeColor = $script:Theme.Text
    $cmbLogoLib.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
    $libBar.Controls.Add($cmbLogoLib)

    $btnLibCt  = New-Button $libBar $(if ($script:Lang -eq 'en') { 'Apply CT' } else { '套用 CT' }) (Dpx 362) (Dpx 5) (Dpx 94)  (Dpx 28)
    $btnLibT   = New-Button $libBar $(if ($script:Lang -eq 'en') { 'Apply T' } else { '套用 T' })   (Dpx 464) (Dpx 5) (Dpx 94)  (Dpx 28)
    $btnLibAdd = New-Button $libBar $(if ($script:Lang -eq 'en') { 'Add Logo…' } else { '导入到库…' }) (Dpx 566) (Dpx 5) (Dpx 106) (Dpx 28)
    foreach ($lb in @($btnLibCt, $btnLibT, $btnLibAdd)) { $lb.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right }

    $bgBar = New-Panel $dlg (Dpx 18) (Dpx 82) (Dpx 684) (Dpx 34)
    $bgBar.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
    [void](New-Label $bgBar $(if ($script:Lang -eq 'en') { 'Transparent BG:' } else { '透明底色：' }) (Dpx 10) (Dpx 7) (Dpx 96) (Dpx 20) -FontSize 8.75 -Color $script:Theme.Muted)
    $cmbAvBg = New-Object CSGO2CS2App.ModernComboBox
    $cmbAvBg.Location = New-Object Drawing.Point((Dpx 110), (Dpx 1))
    $cmbAvBg.Size = New-Object Drawing.Size((Dpx 562), (Dpx 32))
    $cmbAvBg.ItemHeight = Dpx 26
    $cmbAvBg.Font = New-Object Drawing.Font('Microsoft YaHei UI', 9)
    $cmbAvBg.BackColor = $script:Theme.Input; $cmbAvBg.ForeColor = $script:Theme.Text
    $cmbAvBg.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
    $avBgKeys = @('auto', 'dark_invert', 'black', 'soft_white', 'gray')
    $avBgLabels = if ($script:Lang -eq 'en') {
        @(
            'Auto Contrast (Dark Logo -> Soft White / Light -> Black / Mixed -> Gray)',
            'Unified Dark Style (Invert Monochrome Dark Logo -> White on Black)',
            'Pure Black (#000000)',
            'Soft White (#F4F6F9)',
            'Neutral Gray (#6E7480)'
        )
    } else {
        @(
            '自动对比度（黑标浅白底 / 白标黑底 / 双色灰底）',
            '统一暗黑风（纯黑单色标自动转白 + 黑底）',
            '纯黑底 (#000000)',
            '柔和白底 (#F4F6F9)',
            '中灰底 (#6E7480)'
        )
    }
    foreach ($lbl in $avBgLabels) { [void]$cmbAvBg.Items.Add($lbl) }
    $curBgMode = if ($script:Settings.PSObject.Properties['avatarBgMode']) { [string]$script:Settings.avatarBgMode } else { 'auto' }
    $curBgIdx = [array]::IndexOf($avBgKeys, $curBgMode)
    if ($curBgIdx -lt 0) { $curBgIdx = if ($curBgMode -eq 'white') { 3 } else { 0 } }
    $cmbAvBg.SelectedIndex = $curBgIdx
    $cmbAvBg.Add_SelectedIndexChanged({
        if ($cmbAvBg.SelectedIndex -ge 0 -and $cmbAvBg.SelectedIndex -lt $avBgKeys.Count) {
            $script:Settings.avatarBgMode = $avBgKeys[$cmbAvBg.SelectedIndex]
            Save-AppSettings
        }
    })
    $bgBar.Controls.Add($cmbAvBg)

    $libLogoPaths = New-Object System.Collections.Generic.List[string]
    $refreshLogoLib = {
        param([string]$SelName = '')
        $prev = if ($SelName) { $SelName } elseif ($cmbLogoLib.SelectedIndex -ge 0 -and $libLogoPaths.Count -gt $cmbLogoLib.SelectedIndex) { [IO.Path]::GetFileNameWithoutExtension($libLogoPaths[$cmbLogoLib.SelectedIndex]) } else { '' }
        $cmbLogoLib.Items.Clear(); $libLogoPaths.Clear()
        foreach ($lf in @(Get-ChildItem -LiteralPath $logoLibDir -Filter '*.png' -File -ErrorAction SilentlyContinue | Where-Object { $_.Length -gt 8 -and $_.Length -le 16384 } | Sort-Object Name)) {
            [void]$libLogoPaths.Add($lf.FullName); [void]$cmbLogoLib.Items.Add($lf.BaseName)
        }
        if ($cmbLogoLib.Items.Count -eq 0) {
            [void]$cmbLogoLib.Items.Add($(if ($script:Lang -eq 'en') { '(Empty library — click Add Logo)' } else { '（暂无队标，请点右侧导入到库）' }))
            $cmbLogoLib.SelectedIndex = 0; $btnLibCt.Enabled = $false; $btnLibT.Enabled = $false
        } else {
            $pick = 0
            for ($li = 0; $li -lt $cmbLogoLib.Items.Count; $li++) { if ([string]::Equals([string]$cmbLogoLib.Items[$li], $prev, [StringComparison]::OrdinalIgnoreCase)) { $pick = $li; break } }
            $cmbLogoLib.SelectedIndex = $pick; $btnLibCt.Enabled = $true; $btnLibT.Enabled = $true
        }
    }
    & $refreshLogoLib

    $gridCard = New-Panel $dlg (Dpx 18) (Dpx 124) (Dpx 684) (Dpx 400)
    $gridCard.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
    $gridAv = New-Object Windows.Forms.DataGridView
    $gridAv.Dock = 'Fill'; $gridAv.ReadOnly = $true; $gridAv.AllowUserToAddRows = $false; $gridAv.AllowUserToDeleteRows = $false
    $gridAv.RowHeadersVisible = $false; $gridAv.MultiSelect = $false; $gridAv.SelectionMode = 'FullRowSelect'
    $gridAv.AutoSizeColumnsMode = 'Fill'; $gridAv.BorderStyle = 'None'; $gridAv.AllowDrop = $true
    $gridAv.BackgroundColor = $script:Theme.Card; $gridAv.GridColor = $script:Theme.GridLine
    $gridAv.EnableHeadersVisualStyles = $false
    $gridAv.ColumnHeadersDefaultCellStyle.BackColor = $script:Theme.Header
    $gridAv.ColumnHeadersDefaultCellStyle.ForeColor = $script:Theme.Text
    $gridAv.DefaultCellStyle.BackColor = $script:Theme.Card
    $gridAv.DefaultCellStyle.ForeColor = $script:Theme.Text
    $gridAv.DefaultCellStyle.SelectionBackColor = [CSGO2CS2App.ThemePalette]::Selection
    $gridAv.DefaultCellStyle.SelectionForeColor = $script:Theme.Text
    $gridAv.ColumnHeadersHeight = Dpx 34; $gridAv.RowTemplate.Height = Dpx 40

    $imgCol = New-Object Windows.Forms.DataGridViewImageColumn
    $imgCol.Name = 'preview'; $imgCol.HeaderText = if ($script:Lang -eq 'en') { 'Preview' } else { '预览' }
    $imgCol.ImageLayout = [Windows.Forms.DataGridViewImageCellLayout]::Zoom
    $imgCol.FillWeight = 11
    [void]$gridAv.Columns.Add($imgCol)
    [void]$gridAv.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'player'; HeaderText = $(if ($script:Lang -eq 'en') { 'Player' } else { '选手' }); FillWeight = 25 }))
    [void]$gridAv.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'side'; HeaderText = $(if ($script:Lang -eq 'en') { 'Side' } else { '阵营' }); FillWeight = 10 }))
    [void]$gridAv.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'steam64'; HeaderText = 'Steam64'; FillWeight = 30 }))
    [void]$gridAv.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'status'; HeaderText = $(if ($script:Lang -eq 'en') { 'Status' } else { '头像状态' }); FillWeight = 24 }))
    $gridCard.Controls.Add($gridAv)

    $thumbBmps = New-Object System.Collections.ArrayList
    $disposeThumbs = {
        foreach ($bm in $thumbBmps) { try { $bm.Dispose() } catch {} }
        $thumbBmps.Clear()
    }
    $emptyThumb = New-Object Drawing.Bitmap(32, 32)
    $penEmpty = New-Object Drawing.Pen($script:Theme.Border, 1)
    $eg2 = [Drawing.Graphics]::FromImage($emptyThumb)
    try { $eg2.Clear([Drawing.Color]::Transparent); $eg2.DrawRectangle($penEmpty, 2, 2, 27, 27) } finally { $eg2.Dispose(); $penEmpty.Dispose() }

    $refreshRows = {
        $prevIdx = if ($gridAv.CurrentRow) { $gridAv.CurrentRow.Index } else { 0 }
        $gridAv.Rows.Clear()
        & $disposeThumbs
        foreach ($p in $players) {
            $sid = [string]$p.steam64Id
            $side = if ([int]$p.teamNumber -eq 3) { 'CT' } elseif ([int]$p.teamNumber -eq 2) { 'T' } else { '-' }
            $avPath = Join-Path $avatarsDir "$sid.png"
            $thumb = $emptyThumb
            $st = if ($script:Lang -eq 'en') { 'Default' } else { '未配置' }
            if (Test-Path -LiteralPath $avPath -PathType Leaf) {
                $sz = [int](Get-Item -LiteralPath $avPath).Length
                $st = if ($sz -le 16384) { if ($script:Lang -eq 'en') { "Custom (${sz} B)" } else { "已配置 (${sz} B)" } } else { "超限 ($sz B)" }
                try {
                    $rawAv = [IO.File]::ReadAllBytes($avPath)
                    $msAv = New-Object IO.MemoryStream(, $rawAv)
                    try {
                        $srcBmp = [Drawing.Bitmap]::FromStream($msAv)
                        $copyBmp = New-Object Drawing.Bitmap($srcBmp)
                        $srcBmp.Dispose()
                        [void]$thumbBmps.Add($copyBmp)
                        $thumb = $copyBmp
                    } finally { $msAv.Dispose() }
                } catch {}
            }
            $rIdx = $gridAv.Rows.Add($thumb, [string]$p.name, $side, $sid, $st)
            $gridAv.Rows[$rIdx].Tag = $p
        }
        if ($gridAv.Rows.Count -gt 0) { $gridAv.Rows[[math]::Max(0, [math]::Min($prevIdx, $gridAv.Rows.Count - 1))].Selected = $true }
    }
    & $refreshRows

    $btnImport = New-Button $dlg $(if ($script:Lang -eq 'en') { 'Import Selected…' } else { '导入选中头像…' }) (Dpx 18)  (Dpx 534) (Dpx 132) (Dpx 32)
    $btnCt     = New-Button $dlg $(if ($script:Lang -eq 'en') { 'Set CT Team…' } else { '批量套用 CT…' })     (Dpx 158) (Dpx 534) (Dpx 118) (Dpx 32)
    $btnT      = New-Button $dlg $(if ($script:Lang -eq 'en') { 'Set T Team…' } else { '批量套用 T…' })       (Dpx 284) (Dpx 534) (Dpx 114) (Dpx 32)
    $btnClr    = New-Button $dlg $(if ($script:Lang -eq 'en') { 'Clear' } else { '清除选中' })               (Dpx 408) (Dpx 534) (Dpx 86)  (Dpx 32)
    $btnDir    = New-Button $dlg $(if ($script:Lang -eq 'en') { 'Open Dir' } else { '打开目录' })            (Dpx 502) (Dpx 534) (Dpx 84)  (Dpx 32)
    $btnClose  = New-Button $dlg $(if ($script:Lang -eq 'en') { 'Done' } else { '完成' })                   (Dpx 618) (Dpx 534) (Dpx 84)  (Dpx 32) $true
    foreach ($b in @($btnImport, $btnCt, $btnT, $btnClr, $btnDir)) { $b.Anchor = [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left }
    $btnClose.Anchor = [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Right
    $btnClose.DialogResult = [Windows.Forms.DialogResult]::OK

    $applyTeamBytes = {
        param([int]$TeamNum, [string]$Label, [byte[]]$Bytes)
        $targets = @($players | Where-Object { [int]$_.teamNumber -eq $TeamNum })
        if ($targets.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show("No $Label players found.", 'Notice') | Out-Null; return }
        New-Item -ItemType Directory -Force -Path $avatarsDir | Out-Null
        foreach ($tp in $targets) { [IO.File]::WriteAllBytes((Join-Path $avatarsDir "$([string]$tp.steam64Id).png"), $Bytes) }
        & $refreshRows
    }
    $btnLibCt.Add_Click({ if ($cmbLogoLib.SelectedIndex -ge 0 -and $cmbLogoLib.SelectedIndex -lt $libLogoPaths.Count) { & $applyTeamBytes 3 'CT' ([IO.File]::ReadAllBytes($libLogoPaths[$cmbLogoLib.SelectedIndex])) } })
    $btnLibT.Add_Click({ if ($cmbLogoLib.SelectedIndex -ge 0 -and $cmbLogoLib.SelectedIndex -lt $libLogoPaths.Count) { & $applyTeamBytes 2 'T' ([IO.File]::ReadAllBytes($libLogoPaths[$cmbLogoLib.SelectedIndex])) } })
    $btnLibAdd.Add_Click({
        $ofd = New-Object Windows.Forms.OpenFileDialog; $ofd.Filter = 'Images|*.png;*.jpg;*.jpeg;*.bmp|All|*.*'
        if ($ofd.ShowDialog($dlg) -ne [Windows.Forms.DialogResult]::OK) { return }
        try {
            $safe = ([IO.Path]::GetFileNameWithoutExtension($ofd.FileName) -replace '[\\/:*?"<>|]', '_').Trim()
            if ([string]::IsNullOrWhiteSpace($safe)) { $safe = 'Team_' + (Get-Date -Format 'HHmmss') }
            [void](Convert-ImageToCs2AvatarPng $ofd.FileName (Join-Path $logoLibDir "$safe.png"))
            & $refreshLogoLib $safe
        } catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Import Error') | Out-Null }
    })
    $btnImport.Add_Click({
        if ($gridAv.SelectedRows.Count -eq 0) { return }
        $p = $gridAv.SelectedRows[0].Tag
        $ofd = New-Object Windows.Forms.OpenFileDialog; $ofd.Filter = 'Images|*.png;*.jpg;*.jpeg;*.bmp|All|*.*'
        if ($ofd.ShowDialog($dlg) -ne [Windows.Forms.DialogResult]::OK) { return }
        try { [void](Convert-ImageToCs2AvatarPng $ofd.FileName (Join-Path $avatarsDir "$([string]$p.steam64Id).png")); & $refreshRows }
        catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Import Error') | Out-Null }
    })
    $gridAv.Add_DragEnter({
        if ($_.Data.GetDataPresent([Windows.Forms.DataFormats]::FileDrop)) { $_.Effect = 'Copy' }
    })
    $gridAv.Add_DragDrop({
        $files = @($_.Data.GetData([Windows.Forms.DataFormats]::FileDrop))
        $imgFile = $files | Where-Object { $_ -match '\.(png|jpg|jpeg|bmp)$' } | Select-Object -First 1
        if (-not $imgFile) { return }
        $pt = $gridAv.PointToClient((New-Object Drawing.Point($_.X, $_.Y)))
        $ht = $gridAv.HitTest($pt.X, $pt.Y)
        $rowIdx = if ($ht.RowIndex -ge 0 -and $ht.RowIndex -lt $gridAv.Rows.Count) { $ht.RowIndex } elseif ($gridAv.SelectedRows.Count -gt 0) { $gridAv.SelectedRows[0].Index } else { -1 }
        if ($rowIdx -lt 0) { return }
        $gridAv.ClearSelection()
        $gridAv.Rows[$rowIdx].Selected = $true
        $p = $gridAv.Rows[$rowIdx].Tag
        try { [void](Convert-ImageToCs2AvatarPng $imgFile (Join-Path $avatarsDir "$([string]$p.steam64Id).png")); & $refreshRows }
        catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Drop Import Error') | Out-Null }
    })
    $btnCt.Add_Click({
        $ofd = New-Object Windows.Forms.OpenFileDialog; $ofd.Filter = 'Images|*.png;*.jpg;*.jpeg;*.bmp|All|*.*'
        if ($ofd.ShowDialog($dlg) -ne [Windows.Forms.DialogResult]::OK) { return }
        $tmp = Join-Path ([IO.Path]::GetTempPath()) ('cs2av_team_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.png')
        try { [void](Convert-ImageToCs2AvatarPng $ofd.FileName $tmp); & $applyTeamBytes 3 'CT' ([IO.File]::ReadAllBytes($tmp)) }
        catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Apply Error') | Out-Null }
        finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    })
    $btnT.Add_Click({
        $ofd = New-Object Windows.Forms.OpenFileDialog; $ofd.Filter = 'Images|*.png;*.jpg;*.jpeg;*.bmp|All|*.*'
        if ($ofd.ShowDialog($dlg) -ne [Windows.Forms.DialogResult]::OK) { return }
        $tmp = Join-Path ([IO.Path]::GetTempPath()) ('cs2av_team_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.png')
        try { [void](Convert-ImageToCs2AvatarPng $ofd.FileName $tmp); & $applyTeamBytes 2 'T' ([IO.File]::ReadAllBytes($tmp)) }
        catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Apply Error') | Out-Null }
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
    try {
        [void]$dlg.ShowDialog($parentWin)
    } finally {
        $gridAv.Rows.Clear()
        & $disposeThumbs
        try { $emptyThumb.Dispose() } catch {}
        $dlg.Dispose()
    }
}

function Start-Cs2SafeDemoPlayback([string]$DemoPath) {
    if ([string]::IsNullOrWhiteSpace($DemoPath) -or -not (Test-Path -LiteralPath $DemoPath -PathType Leaf)) {
        throw "Demo file not found: $DemoPath"
    }
    $st = Get-Cs2ReplayEnvironmentStatus
    if ([string]::IsNullOrWhiteSpace($st.cs2ExePath) -or -not (Test-Path -LiteralPath $st.cs2ExePath -PathType Leaf)) {
        throw 'cs2.exe not found. Please configure CS2 Path first.'
    }
    if ($st.cs2Running) {
        [System.Windows.Forms.MessageBox]::Show(
            $(if ($script:Lang -eq 'en') { 'cs2.exe is already running. Please close CS2 first or run cl_demo_predict 0; playdemo in console.' } else { '检测到 CS2 正在运行。请先关闭 CS2 后再使用一键播放，或直接粘贴指令到控制台执行。' }),
            'CS2 Running'
        ) | Out-Null
        return $false
    }
    if ($st.gameInfoEnabled) {
        [void](Invoke-Cs2ReplayEnvAction 'disable' @{} 30)
        Refresh-VacBadge
    }
    $cs2GameDir = Get-Cs2GameRootDirectory
    $replaysDir = Join-Path $cs2GameDir 'replays'
    $cfgDir = Join-Path $cs2GameDir 'cfg'
    New-Item -ItemType Directory -Force -Path $replaysDir, $cfgDir | Out-Null
    $previewDem = Join-Path $replaysDir 'csgo2cs2_preview.dem'
    Copy-Item -LiteralPath $DemoPath -Destination $previewDem -Force
    $previewCfg = Join-Path $cfgDir 'csgo2cs2_preview.cfg'
    $cfgContent = "cl_demo_predict 0`r`nplaydemo `"replays/csgo2cs2_preview.dem`"`r`n"
    [IO.File]::WriteAllText($previewCfg, $cfgContent, (New-Object Text.UTF8Encoding($false)))
    Start-Process -FilePath $st.cs2ExePath -ArgumentList '-worldwide -novid +exec csgo2cs2_preview'
    return $true
}

function Show-ExportCompleteDialog([string[]]$ExportedDemos, [string]$OutputDir, [Windows.Forms.IWin32Window]$Owner = $null, [scriptblock]$ValidationHook = $null) {
    $dlg = New-Object Windows.Forms.Form
    $dlg.Text = T 'CompleteTitle'
    if ($null -ne $script:AppIcon) { $dlg.Icon = $script:AppIcon }
    $dlg.FormBorderStyle = [Windows.Forms.FormBorderStyle]::FixedDialog
    $dlg.StartPosition = [Windows.Forms.FormStartPosition]::CenterParent
    $dlg.ClientSize = New-Object Drawing.Size((Dpx 660), (Dpx 352))
    $dlg.MinimizeBox = $false; $dlg.MaximizeBox = $false; $dlg.ShowInTaskbar = $false
    $dlg.BackColor = $script:Theme.Background; $dlg.ForeColor = $script:Theme.Text

    $okCard = New-Panel $dlg (Dpx 18) (Dpx 14) (Dpx 624) (Dpx 124) $script:Theme.Card
    [void](New-Label $okCard (T 'CompleteHead' @($ExportedDemos.Count)) (Dpx 14) (Dpx 10) (Dpx 596) (Dpx 22) -FontSize 9.5 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.SuccessFg)
    $listTxt = ($ExportedDemos | ForEach-Object {
        $sz = if (Test-Path -LiteralPath $_ -PathType Leaf) { "{0:N2} MB" -f ((Get-Item -LiteralPath $_).Length / 1MB) } else { '' }
        "• $_  ($sz)"
    }) -join "`r`n"
    $listWrap = New-Panel $okCard (Dpx 14) (Dpx 36) (Dpx 596) (Dpx 76) $script:Theme.Input $script:Theme.Border
    $listWrap.CornerRadius = 6
    $txtList = New-Object Windows.Forms.TextBox
    $txtList.Location = New-Object Drawing.Point((Dpx 8), (Dpx 6))
    $txtList.Size = New-Object Drawing.Size((Dpx 580), (Dpx 64))
    $txtList.Multiline = $true; $txtList.ReadOnly = $true; $txtList.ScrollBars = 'Vertical'; $txtList.BorderStyle = 'None'
    $txtList.BackColor = $script:Theme.Input; $txtList.ForeColor = $script:Theme.Text
    $txtList.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.5)
    $txtList.Text = $listTxt
    $txtList.SelectionLength = 0
    $listWrap.Controls.Add($txtList)

    $tvCard = New-Panel $dlg (Dpx 18) (Dpx 148) (Dpx 624) (Dpx 130) $script:Theme.WarnBg $script:Theme.WarnBorder
    [void](New-Panel $tvCard (Dpx 10) (Dpx 14) (Dpx 4) (Dpx 102) $script:Theme.WarnDot $script:Theme.WarnDot)
    $lblTvHead = New-Label $tvCard (T 'CompleteTvHead') (Dpx 24) (Dpx 12) (Dpx 586) (Dpx 24) -FontSize 10 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.WarnFg
    [void](New-Label $tvCard (T 'CompleteTvBody') (Dpx 24) (Dpx 40) (Dpx 586) (Dpx 80) -FontSize 8.75 -Color $script:Theme.Text -Wrap)

    $firstDem = if ($ExportedDemos.Count -gt 0) { $ExportedDemos[0] } else { '' }
    $playCmd = if ($firstDem) { "cl_demo_predict 0; playdemo `"$($firstDem.Replace('\', '/'))`"" } else { 'cl_demo_predict 0' }

    $btnPlay = New-Button $dlg (T 'PlayCs2Btn') (Dpx 18) (Dpx 296) (Dpx 154) (Dpx 36) $true
    $btnCopy = New-Button $dlg (T 'CompleteCopyBtn') (Dpx 180) (Dpx 296) (Dpx 154) (Dpx 36) $false
    $btnOpen = New-Button $dlg (T 'OpenBtn') (Dpx 342) (Dpx 296) (Dpx 108) (Dpx 36) $false
    $btnDone = New-Button $dlg (T 'CompleteDoneBtn') (Dpx 554) (Dpx 296) (Dpx 88) (Dpx 36) $false
    $btnDone.DialogResult = [Windows.Forms.DialogResult]::OK
    $btnPlay.Enabled = -not [string]::IsNullOrWhiteSpace($firstDem)

    $copied = [pscustomobject]@{ Text = ''; Played = $false }
    $btnPlay.Add_Click({
        $copied.Played = $true
        if (-not $ValidateUi) {
            try {
                if (Start-Cs2SafeDemoPlayback $firstDem) { $dlg.Close() }
            } catch {
                [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Launch CS2 Error') | Out-Null
            }
        }
    })
    $btnCopy.Add_Click({
        $copied.Text = $playCmd
        if (-not $ValidateUi) { try { [Windows.Forms.Clipboard]::SetText($playCmd) } catch {} }
        $btnCopy.Text = '✓ cl_demo_predict 0…'
        $btnCopy.StatusTone = 1
    })
    $btnOpen.Add_Click({
        if (-not $ValidateUi -and (Test-Path -LiteralPath $OutputDir -PathType Container)) {
            Start-Process explorer.exe $OutputDir
        }
    })
    $dlg.AcceptButton = $btnDone; $dlg.CancelButton = $btnDone
    $dlg.Add_Shown({
        [CSGO2CS2App.WindowGlass]::Apply($dlg.Handle, ($script:ThemeMode -eq 'dark'))
        if ($null -ne $ValidationHook) { & $ValidationHook $dlg $lblTvHead $btnCopy $btnDone $btnPlay }
    })
    $parentWin = if ($null -ne $Owner) { $Owner } else { $form }
    [void]$dlg.ShowDialog($parentWin); $dlg.Dispose()
    return $copied.Text
}

function Show-PluginManagerDialog([Windows.Forms.IWin32Window]$Owner = $null, [scriptblock]$ValidationHook = $null) {
    $st = Get-Cs2ReplayEnvironmentStatus
    $dlg = New-Object Windows.Forms.Form
    $dlg.Text = T 'PluginDlgTitle'
    if ($null -ne $script:AppIcon) { $dlg.Icon = $script:AppIcon }
    $dlg.FormBorderStyle = [Windows.Forms.FormBorderStyle]::FixedDialog
    $dlg.StartPosition = [Windows.Forms.FormStartPosition]::CenterParent
    $dlg.ClientSize = New-Object Drawing.Size((Dpx 520), (Dpx 290))
    $dlg.MinimizeBox = $false; $dlg.MaximizeBox = $false; $dlg.ShowInTaskbar = $false
    $dlg.BackColor = $script:Theme.Background; $dlg.ForeColor = $script:Theme.Text

    $infoCard = New-Panel $dlg (Dpx 18) (Dpx 16) (Dpx 484) (Dpx 104) $script:Theme.Card
    $stTitle = if ($st.allReady) { if ($script:Lang -eq 'en') { '✓ All CS2 replay plugins installed and ready' } else { '✓ CS2 跨引擎转换插件环境已就绪' } } else { if ($script:Lang -eq 'en') { "⚠ Missing components: $($st.missingComponents -join ', ')" } else { "⚠ 缺少组件：$($st.missingComponents -join '、')" } }
    [void](New-Label $infoCard $stTitle (Dpx 14) (Dpx 12) (Dpx 456) (Dpx 22) -FontSize 9.5 -Style ([Drawing.FontStyle]::Bold) -Color $(if ($st.allReady) { $script:Theme.SuccessFg } else { $script:Theme.DangerFg }))
    $stBody = if ($script:Lang -eq 'en') {
        "CS2 Root: $($st.cs2Root)`r`nVAC Status: $(if ($st.gameInfoEnabled) { 'ACTIVE (Metamod loaded)' } else { 'CLEAN (VAC-safe)' })`r`nIf a major CS2 update breaks offsets, use 'Update Plugins Online' below."
    } else {
        "CS2 目录：$($st.cs2Root)`r`nVAC 隔离状态：$(if ($st.gameInfoEnabled) { '未清理 (需还原)' } else { '纯净 VAC 安全' })`r`n如遇 CS2 大更新导致偏移失效或闪退，可点击下方「在线检查并更新插件」。"
    }
    [void](New-Label $infoCard $stBody (Dpx 14) (Dpx 38) (Dpx 456) (Dpx 56) -FontSize 8.5 -Color $script:Theme.Muted -Wrap)

    $act = [pscustomobject]@{ Choice = 'cancel' }
    $btnLocal  = New-Button $dlg (T 'PluginLocalBtn')  (Dpx 18) (Dpx 134) (Dpx 484) (Dpx 36) (-not $st.allReady)
    $btnLatest = New-Button $dlg (T 'PluginLatestBtn') (Dpx 18) (Dpx 178) (Dpx 484) (Dpx 36) $st.allReady
    $btnVac    = New-Button $dlg (T 'PluginVacBtn')    (Dpx 18) (Dpx 222) (Dpx 340) (Dpx 32) $false
    $btnVac.Enabled = [bool]$st.gameInfoEnabled
    $btnClose  = New-Button $dlg (T 'CompleteDoneBtn') (Dpx 370) (Dpx 222) (Dpx 132) (Dpx 32) $false
    $btnClose.DialogResult = [Windows.Forms.DialogResult]::Cancel

    $btnLocal.Add_Click({ $act.Choice = 'local'; $dlg.DialogResult = [Windows.Forms.DialogResult]::OK; $dlg.Close() })
    $btnLatest.Add_Click({ $act.Choice = 'latest'; $dlg.DialogResult = [Windows.Forms.DialogResult]::OK; $dlg.Close() })
    $btnVac.Add_Click({ $act.Choice = 'vac'; $dlg.DialogResult = [Windows.Forms.DialogResult]::OK; $dlg.Close() })
    $dlg.CancelButton = $btnClose
    $dlg.Add_Shown({
        [CSGO2CS2App.WindowGlass]::Apply($dlg.Handle, ($script:ThemeMode -eq 'dark'))
        if ($null -ne $ValidationHook) { & $ValidationHook $dlg $btnLocal $btnLatest $btnClose }
    })
    $parentWin = if ($null -ne $Owner) { $Owner } else { $form }
    [void]$dlg.ShowDialog($parentWin); $dlg.Dispose()
    return $act.Choice
}

function Format-ByteSize([long]$Bytes) {
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N2} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N1} KB' -f ($Bytes / 1KB)) }
    return "$Bytes B"
}

function Format-ExportDemoFileName([string]$Template, [string]$SourceDemoPath, [int]$RoundNumber, [string]$TargetMap = '', [string]$PlayerName = '', [int]$KillCount = 0, [bool]$IsClipped = $false) {
    $tpl = if ([string]::IsNullOrWhiteSpace($Template)) { 'csgo2cs2_{demo}_r{round}' } else { $Template.Trim() }
    $rawStem = if (-not [string]::IsNullOrWhiteSpace($SourceDemoPath)) { [IO.Path]::GetFileNameWithoutExtension($SourceDemoPath) } else { 'csgo_demo' }
    $pClean = if ([string]::IsNullOrWhiteSpace($PlayerName)) { 'all' } else { $PlayerName.Trim() }
    $mClean = if ([string]::IsNullOrWhiteSpace($TargetMap)) { 'map' } else { ($TargetMap.Trim() -replace ':', '_') }
    $clipTag = if ($IsClipped) { '_clip' } else { '' }
    $outName = $tpl.Replace('{demo}', $rawStem).Replace('{player}', $pClean).Replace('{map}', $mClean).Replace('{round}', "$RoundNumber").Replace('{kills}', "$KillCount").Replace('{clip}', $clipTag)
    if ($IsClipped -and ($tpl -notmatch '\{clip\}')) {
        $outName += '_clip'
    }
    $outName = ($outName -replace '[\\/:*?"<>|]', '_').Trim(' .')
    if ([string]::IsNullOrWhiteSpace($outName)) { $outName = "csgo2cs2_r$RoundNumber" }
    if (-not $outName.EndsWith('.dem', [StringComparison]::OrdinalIgnoreCase)) { $outName += '.dem' }
    return $outName
}

# ---- In-App Online Updater ----
$script:FetchReleaseJsonScript = {
    param([string]$Url, [string]$UserAgent, [int]$TimeoutSec)
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $req = [Net.HttpWebRequest]::Create($Url)
        $req.Method = 'GET'
        $req.UserAgent = $UserAgent
        $req.Accept = 'application/vnd.github+json'
        $req.Timeout = [Math]::Max(2000, $TimeoutSec * 1000)
        $req.ReadWriteTimeout = [Math]::Max(2000, $TimeoutSec * 1000)
        $resp = $req.GetResponse()
        try {
            $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
            try {
                return [pscustomobject]@{ ok = $true; json = $sr.ReadToEnd(); error = '' }
            } finally { $sr.Dispose() }
        } finally { $resp.Dispose() }
    } catch {
        return [pscustomobject]@{ ok = $false; json = ''; error = $_.Exception.Message }
    }
}

function ConvertTo-SemVerTuple([string]$Tag) {
    $t = if ($null -eq $Tag) { '' } else { $Tag.Trim() }
    if ($t -match '(\d+)\.(\d+)(?:\.(\d+))?') {
        $maj = [int]$matches[1]
        $min = [int]$matches[2]
        $pat = if ($matches[3]) { [int]$matches[3] } else { 0 }
        return @($maj, $min, $pat)
    }
    return @(0, 0, 0)
}

function Compare-AppSemVer([string]$VerA, [string]$VerB) {
    $a = ConvertTo-SemVerTuple $VerA
    $b = ConvertTo-SemVerTuple $VerB
    for ($i = 0; $i -lt 3; $i++) {
        if ($a[$i] -gt $b[$i]) { return 1 }
        if ($a[$i] -lt $b[$i]) { return -1 }
    }
    return 0
}

function Select-ReleaseZipAsset($ReleaseObj) {
    if ($null -eq $ReleaseObj -or -not $ReleaseObj.PSObject.Properties['assets']) { return $null }
    $assets = @($ReleaseObj.assets | Where-Object {
        $_ -and $_.name -and $_.browser_download_url -and ([string]$_.name -match '\.zip$')
    })
    if ($assets.Count -eq 0) { return $null }
    $preferred = $assets | Where-Object { [string]$_.name -match 'win64\.zip$' } | Select-Object -First 1
    $chosen = if ($null -ne $preferred) { $preferred } else { $assets[0] }
    $sz = if ($chosen.PSObject.Properties['size']) { [long]$chosen.size } else { 0L }
    return [pscustomobject]@{
        name = [string]$chosen.name
        url  = [string]$chosen.browser_download_url
        size = $sz
    }
}

function Convert-ReleaseResponseToInfo($RawFetchResult) {
    if ($null -eq $RawFetchResult -or -not $RawFetchResult.ok) {
        $errMsg = if ($RawFetchResult -and $RawFetchResult.error) { [string]$RawFetchResult.error } else { 'Network error' }
        return [pscustomobject]@{
            ok = $false; tag = ''; version = ''; name = ''; body = ''; publishedAt = ''
            htmlUrl = "https://github.com/$($script:GitHubRepo)/releases"; asset = $null; hasUpdate = $false; error = $errMsg
        }
    }
    try {
        $obj = $RawFetchResult.json | ConvertFrom-Json
        $tag = if ($obj.PSObject.Properties['tag_name']) { [string]$obj.tag_name } else { '' }
        $ver = ($tag -replace '^[vV]+', '').Trim()
        $relName = if ($obj.PSObject.Properties['name'] -and $obj.name) { [string]$obj.name } else { $tag }
        $body = if ($obj.PSObject.Properties['body'] -and $obj.body) { ([string]$obj.body) -replace "`r?`n", "`r`n" } else { '' }
        $pub = if ($obj.PSObject.Properties['published_at'] -and $obj.published_at) {
            try { ([DateTime]::Parse([string]$obj.published_at)).ToLocalTime().ToString('yyyy-MM-dd HH:mm') } catch { [string]$obj.published_at }
        } else { '' }
        $htmlUrl = if ($obj.PSObject.Properties['html_url'] -and $obj.html_url) { [string]$obj.html_url } else { "https://github.com/$($script:GitHubRepo)/releases" }
        $asset = Select-ReleaseZipAsset $obj
        $hasUpdate = (-not [string]::IsNullOrWhiteSpace($ver)) -and ((Compare-AppSemVer $ver $script:AppVersion) -gt 0)
        return [pscustomobject]@{
            ok = $true; tag = $tag; version = $ver; name = $relName; body = $body
            publishedAt = $pub; htmlUrl = $htmlUrl; asset = $asset; hasUpdate = $hasUpdate; error = ''
        }
    } catch {
        return [pscustomobject]@{
            ok = $false; tag = ''; version = ''; name = ''; body = ''; publishedAt = ''
            htmlUrl = "https://github.com/$($script:GitHubRepo)/releases"; asset = $null; hasUpdate = $false; error = $_.Exception.Message
        }
    }
}

function Get-LatestAppReleaseInfo([int]$TimeoutSec = 8) {
    $url = "https://api.github.com/repos/$($script:GitHubRepo)/releases/latest"
    $ua  = "CSGO2CS2/$($script:AppVersion)"
    $raw = & $script:FetchReleaseJsonScript $url $ua $TimeoutSec
    return (Convert-ReleaseResponseToInfo $raw)
}

function Sync-VersionUpdateBadge($ReleaseInfo = $null) {
    if ($null -ne $ReleaseInfo) { $script:LatestReleaseInfo = $ReleaseInfo }
    $info = $script:LatestReleaseInfo
    if ($null -ne $info -and $info.ok -and $info.hasUpdate) {
        $lbl = if ($info.tag) { $info.tag } else { "v$($info.version)" }
        $btnVersionUpdate.Text = T 'UpdateBadgeNew' @($lbl)
        $btnVersionUpdate.StatusTone = 1
        $btnVersionUpdate.Width = Dpx 98
        $script:UiToolTip.SetToolTip($btnVersionUpdate, (T 'UpdateTipAvail' @($lbl)))
    } else {
        $btnVersionUpdate.Text = "v$($script:AppVersion)"
        $btnVersionUpdate.StatusTone = 0
        $btnVersionUpdate.Width = Dpx 68
        $script:UiToolTip.SetToolTip($btnVersionUpdate, (T 'UpdateTipCurrent' @($script:AppVersion)))
    }
}

function Copy-StagedUpdateFiles([string]$StageDir, [string]$InstallDir) {
    $srcRoot = $StageDir
    if (-not (Test-Path -LiteralPath (Join-Path $srcRoot 'CSGO2CS2.ps1') -PathType Leaf)) {
        $subDirs = @(Get-ChildItem -LiteralPath $StageDir -Directory -ErrorAction SilentlyContinue)
        if ($subDirs.Count -eq 1 -and (Test-Path -LiteralPath (Join-Path $subDirs[0].FullName 'CSGO2CS2.ps1') -PathType Leaf)) {
            $srcRoot = $subDirs[0].FullName
        }
    }
    foreach ($req in @('CSGO2CS2.exe', 'CSGO2CS2.ps1')) {
        if (-not (Test-Path -LiteralPath (Join-Path $srcRoot $req) -PathType Leaf)) {
            throw "Update package missing required file: $req"
        }
    }
    $copied = 0
    $rootFiles = @('CSGO2CS2.exe', 'CSGO2CS2.ps1', 'Launcher.cs', 'Start.bat', 'build-launcher.ps1', 'package.json', 'README.md', 'LICENSE', '.gitignore')
    foreach ($rf in $rootFiles) {
        $s = Join-Path $srcRoot $rf
        if (Test-Path -LiteralPath $s -PathType Leaf) {
            Copy-Item -LiteralPath $s -Destination (Join-Path $InstallDir $rf) -Force
            $copied++
        }
    }
    $dirSpecs = @(
        @{ Rel = 'assets'; Filter = '*' },
        @{ Rel = 'src'; Filter = '*.js' },
        @{ Rel = 'dist'; Filter = '*.bundle.js' },
        @{ Rel = 'tools'; Filter = 'cs2-replay-env.ps1' },
        @{ Rel = 'tools'; Filter = 'bundle-js.js' },
        @{ Rel = 'tools\cs2-director-plugin'; Filter = '*.cs' },
        @{ Rel = 'tools\cs2-director-plugin'; Filter = '*.csproj' }
    )
    foreach ($sp in $dirSpecs) {
        $sDir = Join-Path $srcRoot $sp.Rel
        if (-not (Test-Path -LiteralPath $sDir -PathType Container)) { continue }
        $dDir = New-Item -ItemType Directory -Force -Path (Join-Path $InstallDir $sp.Rel)
        foreach ($f in @(Get-ChildItem -LiteralPath $sDir -Filter $sp.Filter -File -ErrorAction SilentlyContinue)) {
            Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $dDir.FullName $f.Name) -Force
            $copied++
        }
    }
    return $copied
}

function Stop-BackgroundUpdateCheck {
    $st = $script:UpdateCheckState
    if ($null -eq $st) { return }
    $script:UpdateCheckState = $null
    try { if ($st.Timer) { $st.Timer.Stop(); $st.Timer.Dispose() } } catch {}
    try { if ($st.Ps) { $st.Ps.Stop(); $st.Ps.Dispose() } } catch {}
}

function Start-BackgroundUpdateCheck {
    if ($ValidateUi) { return }
    Stop-BackgroundUpdateCheck
    try {
        $ps = [System.Management.Automation.PowerShell]::Create()
        $url = "https://api.github.com/repos/$($script:GitHubRepo)/releases/latest"
        $ua  = "CSGO2CS2/$($script:AppVersion)"
        [void]$ps.AddScript($script:FetchReleaseJsonScript.ToString()).AddArgument($url).AddArgument($ua).AddArgument(6)
        $iar = $ps.BeginInvoke()
        $tmr = New-Object Windows.Forms.Timer
        $tmr.Interval = 350
        $state = [pscustomobject]@{ Ps = $ps; Handle = $iar; Timer = $tmr; Started = (Get-Date) }
        $script:UpdateCheckState = $state
        $tmr.Add_Tick({
            $st = $script:UpdateCheckState
            if ($null -eq $st) { return }
            $elapsed = ((Get-Date) - $st.Started).TotalSeconds
            if ((-not $st.Handle.IsCompleted) -and ($elapsed -lt 10.0)) { return }
            try {
                if ($st.Handle.IsCompleted) {
                    $raw = $st.Ps.EndInvoke($st.Handle) | Select-Object -First 1
                    $info = Convert-ReleaseResponseToInfo $raw
                    if ($info.ok) {
                        Sync-VersionUpdateBadge $info
                        if ($info.hasUpdate) {
                            Add-Log "Update available: $($info.tag) -> $($info.htmlUrl)"
                        }
                    }
                }
            } catch {} finally {
                Stop-BackgroundUpdateCheck
            }
        })
        $tmr.Start()
    } catch {}
}

function Show-AppUpdateDialog([Windows.Forms.IWin32Window]$Owner = $null, $MockReleaseInfo = $null, [scriptblock]$ValidationHook = $null) {
    $dlg = New-Object Windows.Forms.Form
    $dlg.Text = T 'UpdateDlgTitle'
    if ($null -ne $script:AppIcon) { $dlg.Icon = $script:AppIcon }
    $dlg.FormBorderStyle = [Windows.Forms.FormBorderStyle]::FixedDialog
    $dlg.StartPosition = [Windows.Forms.FormStartPosition]::CenterParent
    $dlg.ClientSize = New-Object Drawing.Size((Dpx 580), (Dpx 440))
    $dlg.MinimizeBox = $false; $dlg.MaximizeBox = $false; $dlg.ShowInTaskbar = $false
    $dlg.BackColor = $script:Theme.Background; $dlg.ForeColor = $script:Theme.Text

    $topCard = New-Panel $dlg (Dpx 18) (Dpx 16) (Dpx 544) (Dpx 72) $script:Theme.Card
    $lblStatus = New-Label $topCard (T 'UpdateChecking') (Dpx 14) (Dpx 12) (Dpx 516) (Dpx 24) -FontSize 9.75 -Style ([Drawing.FontStyle]::Bold)
    $lblVerSub = New-Label $topCard "$(T 'UpdateCurVer') v$($script:AppVersion)" (Dpx 14) (Dpx 38) (Dpx 516) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted

    $notesCard = New-Panel $dlg (Dpx 18) (Dpx 98) (Dpx 544) (Dpx 212) $script:Theme.Input
    $txtNotes = New-Object Windows.Forms.TextBox
    $txtNotes.Location = New-Object Drawing.Point((Dpx 12), (Dpx 10))
    $txtNotes.Size = New-Object Drawing.Size((Dpx 520), (Dpx 192))
    $txtNotes.Multiline = $true; $txtNotes.ReadOnly = $true; $txtNotes.ScrollBars = 'Vertical'; $txtNotes.BorderStyle = 'None'
    $txtNotes.BackColor = $script:Theme.Input; $txtNotes.ForeColor = $script:Theme.Text
    $txtNotes.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.75)
    $notesCard.Controls.Add($txtNotes)

    [void](New-Label $dlg (T 'UpdatePreserveNote') (Dpx 18) (Dpx 318) (Dpx 544) (Dpx 22) -FontSize 8.25 -Color $script:Theme.Muted)

    $lblProg = New-Label $dlg '' (Dpx 18) (Dpx 342) (Dpx 544) (Dpx 20) -FontSize 8.25 -Color $script:Theme.Muted
    $upTrackFill = if ($script:ThemeMode -eq 'dark') { [Drawing.Color]::FromArgb(24, 34, 52) } else { [Drawing.Color]::FromArgb(226, 232, 240) }
    $upTrackBdr  = if ($script:ThemeMode -eq 'dark') { [Drawing.Color]::FromArgb(44, 58, 86) } else { [Drawing.Color]::FromArgb(203, 213, 225) }
    $upTrack = New-Panel $dlg (Dpx 18) (Dpx 366) (Dpx 544) (Dpx 8) $upTrackFill $upTrackBdr
    $upTrack.CornerRadius = 4
    $upFill = New-Panel $upTrack 0 0 0 $upTrack.Height $script:Theme.Accent $script:Theme.Accent
    $upFill.CornerRadius = 4
    $upFill.Visible = $false

    $btnUpdate   = New-Button $dlg (T 'UpdateNowBtn')        (Dpx 18)  (Dpx 390) (Dpx 188) (Dpx 34) $true
    $btnRecheck  = New-Button $dlg (T 'UpdateCheckAgainBtn') (Dpx 214) (Dpx 390) (Dpx 110) (Dpx 34) $false
    $btnOpenGh   = New-Button $dlg (T 'UpdateOpenGitHubBtn') (Dpx 332) (Dpx 390) (Dpx 130) (Dpx 34) $false
    $btnClose    = New-Button $dlg (T 'UpdateCloseBtn')      (Dpx 470) (Dpx 390) (Dpx 92)  (Dpx 34) $false
    $btnUpdate.Enabled = $false

    $upState = @{ Info = $MockReleaseInfo; Downloading = $false; Cancel = $false }

    $setUpProgress = {
        param([int]$Pct, [string]$Text = '')
        $p = [Math]::Max(0, [Math]::Min(100, $Pct))
        if ($p -le 0) {
            $upFill.Visible = $false
            $upFill.Width = 0
        } else {
            $upFill.Visible = $true
            $upFill.Width = [Math]::Min($upTrack.Width, [Math]::Max((Dpx 6), [int][Math]::Round($upTrack.Width * ($p / 100.0))))
        }
        if ($Text) { $lblProg.Text = $Text }
    }

    $applyInfoToUi = {
        param($Info)
        $upState.Info = $Info
        if ($null -eq $Info -or (-not $Info.ok)) {
            $err = if ($Info -and $Info.error) { $Info.error } else { 'Unknown error' }
            $lblStatus.Text = T 'UpdateError' @($err)
            $lblStatus.ForeColor = $script:Theme.DangerFg
            $lblVerSub.Text = "$(T 'UpdateCurVer') v$($script:AppVersion)"
            $txtNotes.Text = ''
            $btnUpdate.Enabled = $false
            return
        }
        Sync-VersionUpdateBadge $Info
        $txtNotes.Text = if ([string]::IsNullOrWhiteSpace($Info.body)) { $Info.name } else { $Info.body }
        $latTag = if ($Info.tag) { $Info.tag } else { "v$($Info.version)" }
        $lblVerSub.Text = "$(T 'UpdateCurVer') v$($script:AppVersion)   |   $(T 'UpdateNewVer') $latTag"
        if ($Info.hasUpdate) {
            $pubStr = if ($Info.publishedAt) { $Info.publishedAt } else { $latTag }
            $lblStatus.Text = T 'UpdateAvailable' @($latTag, $pubStr)
            $lblStatus.ForeColor = $script:Theme.SuccessFg
            if ($null -ne $Info.asset) {
                $btnUpdate.Enabled = $true
                $lblProg.Text = "$($Info.asset.name) ($(Format-ByteSize $Info.asset.size))"
            } else {
                $btnUpdate.Enabled = $false
                $lblProg.Text = T 'UpdateNoAsset'
            }
        } else {
            $lblStatus.Text = T 'UpdateUpToDate' @($script:AppVersion)
            $lblStatus.ForeColor = $script:Theme.Text
            $btnUpdate.Enabled = $false
            $lblProg.Text = ''
        }
    }

    $runCheck = {
        if ($upState.Downloading) { return }
        $btnRecheck.Enabled = $false
        $btnUpdate.Enabled = $false
        $lblStatus.Text = T 'UpdateChecking'
        $lblStatus.ForeColor = $script:Theme.Muted
        [Windows.Forms.Application]::DoEvents()
        $res = Get-LatestAppReleaseInfo 8
        & $applyInfoToUi $res
        $btnRecheck.Enabled = $true
    }

    $btnRecheck.Add_Click($runCheck)
    $btnOpenGh.Add_Click({
        $u = if ($upState.Info -and $upState.Info.htmlUrl) { $upState.Info.htmlUrl } else { "https://github.com/$($script:GitHubRepo)/releases" }
        try { Start-Process $u | Out-Null } catch {}
    })
    $btnClose.Add_Click({
        $upState.Cancel = $true
        $dlg.Close()
    })

    $btnUpdate.Add_Click({
        if ($upState.Downloading -or $null -eq $upState.Info -or $null -eq $upState.Info.asset) { return }
        $asset = $upState.Info.asset
        $upState.Downloading = $true
        $upState.Cancel = $false
        $btnUpdate.Enabled = $false
        $btnRecheck.Enabled = $false

        $tagClean = ($upState.Info.tag -replace '[^a-zA-Z0-9._-]', '_')
        if ([string]::IsNullOrWhiteSpace($tagClean)) { $tagClean = 'latest' }
        $workRoot = Join-Path ([IO.Path]::GetTempPath()) ("csgo2cs2_update_${tagClean}_" + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $zipPath = Join-Path $workRoot 'release.zip'
        $stageDir = Join-Path $workRoot 'stage'
        try {
            New-Item -ItemType Directory -Force -Path $workRoot, $stageDir | Out-Null
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $req = [Net.HttpWebRequest]::Create($asset.url)
            $req.Method = 'GET'
            $req.UserAgent = "CSGO2CS2/$($script:AppVersion)"
            $req.Timeout = 20000
            $req.ReadWriteTimeout = 30000
            $resp = $req.GetResponse()
            try {
                [long]$totalBytes = if ($resp.ContentLength -gt 0) { $resp.ContentLength } elseif ($asset.size -gt 0) { $asset.size } else { 0L }
                $inStream = $resp.GetResponseStream()
                $outStream = [IO.File]::Create($zipPath)
                try {
                    $buf = New-Object byte[] 65536
                    [long]$readTotal = 0L
                    $lastUiMs = [Environment]::TickCount
                    while ($true) {
                        if ($upState.Cancel) { throw 'Cancelled by user' }
                        $n = $inStream.Read($buf, 0, $buf.Length)
                        if ($n -le 0) { break }
                        $outStream.Write($buf, 0, $n)
                        $readTotal += $n
                        $nowMs = [Environment]::TickCount
                        if (($nowMs - $lastUiMs) -ge 80 -or $n -lt $buf.Length) {
                            $lastUiMs = $nowMs
                            $pct = if ($totalBytes -gt 0) { [int][Math]::Min(99, [Math]::Max(1, [Math]::Round($readTotal * 100.0 / $totalBytes))) } else { 50 }
                            $totStr = if ($totalBytes -gt 0) { Format-ByteSize $totalBytes } else { '...' }
                            & $setUpProgress $pct (T 'UpdateDownloading' @($asset.name, (Format-ByteSize $readTotal), $totStr))
                            [Windows.Forms.Application]::DoEvents()
                        }
                    }
                } finally {
                    $outStream.Dispose()
                    $inStream.Dispose()
                }
            } finally { $resp.Dispose() }

            & $setUpProgress 99 (T 'UpdateVerifying')
            [Windows.Forms.Application]::DoEvents()
            $zipArchive = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
            try {
                $entryNames = @($zipArchive.Entries | ForEach-Object { ([string]$_.FullName).Replace('\', '/') })
                $hasExe = @($entryNames | Where-Object { $_ -match '(^|/)CSGO2CS2\.exe$' }).Count -gt 0
                $hasPs1 = @($entryNames | Where-Object { $_ -match '(^|/)CSGO2CS2\.ps1$' }).Count -gt 0
                if (-not ($hasExe -and $hasPs1)) { throw 'Zip verification failed: CSGO2CS2.exe / CSGO2CS2.ps1 not found.' }
            } finally { $zipArchive.Dispose() }

            [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $stageDir)
            & $setUpProgress 100 (T 'UpdateApplying')
            [Windows.Forms.Application]::DoEvents()

            $applyScriptPath = Join-Path $workRoot 'apply-update.ps1'
            $escStage = $stageDir.Replace("'", "''")
            $escInst  = $script:Root.Replace("'", "''")
            $escWork  = $workRoot.Replace("'", "''")
            $copyFnBody = (Get-Item 'function:Copy-StagedUpdateFiles').Definition
            $applyLines = @(
                "`$ErrorActionPreference = 'Stop'",
                "`$parentPid = $PID",
                "`$stageDir = '$escStage'",
                "`$installDir = '$escInst'",
                "`$workRoot = '$escWork'",
                "function Copy-StagedUpdateFiles {`r`n$copyFnBody`r`n}",
                "`$deadline = (Get-Date).AddSeconds(25)",
                "while ((Get-Date) -lt `$deadline) {",
                "    `$p = Get-Process -Id `$parentPid -ErrorAction SilentlyContinue",
                "    if (`$null -eq `$p) { break }",
                "    Start-Sleep -Milliseconds 250",
                "}",
                "Start-Sleep -Milliseconds 350",
                "`$ok = `$false; `$lastErr = ''",
                "for (`$try = 0; `$try -lt 12; `$try++) {",
                "    try {",
                "        [void](Copy-StagedUpdateFiles `$stageDir `$installDir)",
                "        `$ok = `$true; break",
                "    } catch {",
                "        `$lastErr = `$_.Exception.Message",
                "        Start-Sleep -Milliseconds 400",
                "    }",
                "}",
                "if (`$ok) {",
                "    `$exePath = Join-Path `$installDir 'CSGO2CS2.exe'",
                "    try {",
                "        Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class UpdShell { [DllImport(""shell32.dll"", CharSet = CharSet.Unicode)] public static extern void SHChangeNotify(int e, int f, IntPtr i1, IntPtr i2); [DllImport(""shell32.dll"", CharSet = CharSet.Unicode)] public static extern void SHChangeNotify(int e, int f, string i1, IntPtr i2); }' -ErrorAction SilentlyContinue",
                "        [UpdShell]::SHChangeNotify(0x00002000, 0x0005, `$exePath, [IntPtr]::Zero)",
                "        [UpdShell]::SHChangeNotify(0x08000000, 0x0000, [IntPtr]::Zero, [IntPtr]::Zero)",
                "        `$ie = Join-Path `$env:WINDIR 'System32\ie4uinit.exe'",
                "        if (Test-Path -LiteralPath `$ie -PathType Leaf) { Start-Process -FilePath `$ie -ArgumentList '-show' -WindowStyle Hidden -ErrorAction SilentlyContinue }",
                "    } catch {}",
                "    if (Test-Path -LiteralPath `$exePath -PathType Leaf) { Start-Process -FilePath `$exePath -WorkingDirectory `$installDir }",
                "} else {",
                "    Add-Type -AssemblyName System.Windows.Forms",
                "    [System.Windows.Forms.MessageBox]::Show(""Auto-update failed: `$lastErr"", 'CSGO2CS2', 'OK', 'Error') | Out-Null",
                "}",
                "try { Remove-Item -LiteralPath `$workRoot -Recurse -Force -ErrorAction SilentlyContinue } catch {}"
            ) -join "`r`n"
            [IO.File]::WriteAllText($applyScriptPath, $applyLines, (New-Object Text.UTF8Encoding($false)))
            Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', $applyScriptPath) -WindowStyle Hidden | Out-Null
            $dlg.DialogResult = [Windows.Forms.DialogResult]::OK
            $dlg.Close()
            $form.Close()
        } catch {
            $upState.Downloading = $false
            & $setUpProgress 0 ''
            $lblStatus.Text = T 'UpdateError' @($_.Exception.Message)
            $lblStatus.ForeColor = $script:Theme.DangerFg
            $btnRecheck.Enabled = $true
            $btnUpdate.Enabled = ($null -ne $upState.Info -and $upState.Info.hasUpdate -and $null -ne $upState.Info.asset)
            try { if (Test-Path -LiteralPath $workRoot) { Remove-Item -LiteralPath $workRoot -Recurse -Force -ErrorAction SilentlyContinue } } catch {}
        }
    })

    $dlg.CancelButton = $btnClose
    $dlg.Add_Shown({
        [CSGO2CS2App.WindowGlass]::Apply($dlg.Handle, ($script:ThemeMode -eq 'dark'))
        if ($txtNotes.IsHandleCreated) { [CSGO2CS2App.WindowGlass]::ApplyScrollTheme($txtNotes.Handle, ($script:ThemeMode -eq 'dark')) }
        if ($null -ne $MockReleaseInfo) {
            & $applyInfoToUi $MockReleaseInfo
        } elseif ($null -ne $script:LatestReleaseInfo -and $script:LatestReleaseInfo.ok) {
            & $applyInfoToUi $script:LatestReleaseInfo
        } elseif ($null -eq $ValidationHook) {
            & $runCheck
        }
        if ($null -ne $ValidationHook) { & $ValidationHook $dlg $lblStatus $lblVerSub $txtNotes $btnUpdate $btnRecheck $btnClose }
    })
    $parentWin = if ($null -ne $Owner) { $Owner } else { $form }
    [void]$dlg.ShowDialog($parentWin); $dlg.Dispose()
}

function Show-ToolboxDialog([Windows.Forms.IWin32Window]$Owner = $null, [scriptblock]$ValidationHook = $null) {
    $dlg = New-Object Windows.Forms.Form
    $dlg.Text = T 'ToolboxTitle'
    if ($null -ne $script:AppIcon) { $dlg.Icon = $script:AppIcon }
    $dlg.StartPosition = [Windows.Forms.FormStartPosition]::CenterParent
    $dlg.ClientSize = New-Object Drawing.Size((Dpx 720), (Dpx 510))
    $dlg.MinimumSize = New-Object Drawing.Size((Dpx 640), (Dpx 440))
    $dlg.MinimizeBox = $false; $dlg.MaximizeBox = $false; $dlg.ShowInTaskbar = $false
    $dlg.BackColor = $script:Theme.Background; $dlg.ForeColor = $script:Theme.Text

    $btnTbCat   = New-Button $dlg (T 'TbTabCatalog') (Dpx 18)  (Dpx 14) (Dpx 156) (Dpx 30) $true
    $btnTbName  = New-Button $dlg (T 'TbTabNaming')  (Dpx 182) (Dpx 14) (Dpx 156) (Dpx 30) $false
    $btnTbCache = New-Button $dlg (T 'TbTabCache')   (Dpx 346) (Dpx 14) (Dpx 156) (Dpx 30) $false
    $btnTbUpdate = New-Button $dlg (T 'CheckUpdateBtn') (Dpx 18) (Dpx 464) (Dpx 190) (Dpx 32) $false
    $btnTbUpdate.Anchor = [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left
    $btnTbUpdate.Add_Click({ Show-AppUpdateDialog $dlg $script:LatestReleaseInfo })
    $btnTbClose = New-Button $dlg (T 'CompleteDoneBtn') (Dpx 614) (Dpx 464) (Dpx 88) (Dpx 32) $true
    $btnTbClose.Anchor = [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Right
    $btnTbClose.DialogResult = [Windows.Forms.DialogResult]::OK

    # Tab 1: Workshop Catalog Browser
    $pCat = New-Panel $dlg (Dpx 18) (Dpx 54) (Dpx 684) (Dpx 398) $script:Theme.Card
    $pCat.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
    $gridCat = New-Object Windows.Forms.DataGridView
    $gridCat.Location = New-Object Drawing.Point((Dpx 12), (Dpx 12))
    $gridCat.Size = New-Object Drawing.Size((Dpx 660), (Dpx 334))
    $gridCat.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
    $gridCat.ReadOnly = $true; $gridCat.AllowUserToAddRows = $false; $gridCat.AllowUserToDeleteRows = $false
    $gridCat.RowHeadersVisible = $false; $gridCat.MultiSelect = $false; $gridCat.SelectionMode = 'FullRowSelect'
    $gridCat.AutoSizeColumnsMode = 'Fill'; $gridCat.BorderStyle = 'None'
    $gridCat.BackgroundColor = $script:Theme.Card; $gridCat.GridColor = $script:Theme.GridLine
    $gridCat.EnableHeadersVisualStyles = $false
    $gridCat.ColumnHeadersDefaultCellStyle.BackColor = $script:Theme.Header
    $gridCat.ColumnHeadersDefaultCellStyle.ForeColor = $script:Theme.Text
    $gridCat.DefaultCellStyle.BackColor = $script:Theme.Card; $gridCat.DefaultCellStyle.ForeColor = $script:Theme.Text
    $gridCat.DefaultCellStyle.SelectionBackColor = [CSGO2CS2App.ThemePalette]::Selection; $gridCat.DefaultCellStyle.SelectionForeColor = $script:Theme.Text
    $gridCat.ColumnHeadersHeight = Dpx 32; $gridCat.RowTemplate.Height = Dpx 28
    [void]$gridCat.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'src'; HeaderText = $(if ($script:Lang -eq 'en') { 'Source' } else { '原图' }); FillWeight = 15 }))
    [void]$gridCat.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'year'; HeaderText = $(if ($script:Lang -eq 'en') { 'Era' } else { '年份' }); FillWeight = 15 }))
    [void]$gridCat.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'title'; HeaderText = $(if ($script:Lang -eq 'en') { 'Workshop Map Title' } else { '创意工坊地图' }); FillWeight = 36 }))
    [void]$gridCat.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'id'; HeaderText = 'ID'; FillWeight = 16 }))
    [void]$gridCat.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'state'; HeaderText = $(if ($script:Lang -eq 'en') { 'Status' } else { '本地状态' }); FillWeight = 18 }))
    $pCat.Controls.Add($gridCat)

    $btnCatWs  = New-Button $pCat (T 'OpenWs')      (Dpx 12)  (Dpx 356) (Dpx 160) (Dpx 30) $true
    $btnCatRef = New-Button $pCat (T 'RefreshMaps') (Dpx 180) (Dpx 356) (Dpx 132) (Dpx 30) $false
    $btnCatWs.Anchor = [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left
    $btnCatRef.Anchor = [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left

    $fillCatalog = {
        $gridCat.Rows.Clear()
        $seenId = New-Object 'System.Collections.Generic.HashSet[string]'
        foreach ($entry in (Get-CsgoLegacyWorkshopCatalog).Values) {
            foreach ($alt in @($entry.alternatives)) {
                if ($null -eq $alt) { continue }
                $tok = [string]$alt.target
                if ($tok -match '(\d{6,})') {
                    $wsId = $matches[1]
                    if (-not $seenId.Add($wsId)) { continue }
                    $chk = Test-Cs2MapInstalled $tok
                    $stTxt = if ($chk.exists) { if ($script:Lang -eq 'en') { '✓ Installed' } else { '✓ 已安装' } } else { if ($script:Lang -eq 'en') { 'Missing' } else { '未下载' } }
                    $rIdx = $gridCat.Rows.Add([string]$entry.sourceMap, [string]$alt.year, [string]$alt.title, $wsId, $stTxt)
                    $gridCat.Rows[$rIdx].Tag = "https://steamcommunity.com/sharedfiles/filedetails/?id=$wsId"
                }
            }
        }
    }
    & $fillCatalog
    $openCatRow = {
        if ($gridCat.SelectedRows.Count -gt 0 -and $gridCat.SelectedRows[0].Tag -and (-not $ValidateUi)) {
            try { Start-Process ([string]$gridCat.SelectedRows[0].Tag) } catch {}
        }
    }
    $btnCatWs.Add_Click($openCatRow)
    $gridCat.Add_CellDoubleClick({ param($s, $e) if ($e.RowIndex -ge 0) { & $openCatRow } })
    $btnCatRef.Add_Click($fillCatalog)

    # Tab 2: Export Naming Template
    $pName = New-Panel $dlg (Dpx 18) (Dpx 54) (Dpx 684) (Dpx 398) $script:Theme.Card
    $pName.Visible = $false
    [void](New-Label $pName $(if ($script:Lang -eq 'en') { 'Quick Presets:' } else { '常用模板预设：' }) (Dpx 18) (Dpx 20) (Dpx 140) (Dpx 22) -FontSize 9 -Color $script:Theme.Muted)
    $cmbTplPreset = New-Object CSGO2CS2App.ModernComboBox
    $cmbTplPreset.Location = New-Object Drawing.Point((Dpx 164), (Dpx 16))
    $cmbTplPreset.Size = New-Object Drawing.Size((Dpx 496), (Dpx 32))
    $cmbTplPreset.ItemHeight = Dpx 26
    $cmbTplPreset.BackColor = $script:Theme.Input; $cmbTplPreset.ForeColor = $script:Theme.Text
    $tplPresets = @('csgo2cs2_{demo}_r{round}', '{player}_{map}_R{round}_{kills}K{clip}', '{map}_R{round}_{player}_{demo}{clip}')
    foreach ($tp in $tplPresets) { [void]$cmbTplPreset.Items.Add($tp) }
    $pName.Controls.Add($cmbTplPreset)

    [void](New-Label $pName $(if ($script:Lang -eq 'en') { 'Custom Template:' } else { '自定义命名模板：' }) (Dpx 18) (Dpx 64) (Dpx 140) (Dpx 22) -FontSize 9 -Color $script:Theme.Muted)
    $tplWrap = New-Panel $pName (Dpx 164) (Dpx 62) (Dpx 496) (Dpx 30) $script:Theme.Input $script:Theme.Border
    $tplWrap.CornerRadius = 6
    $txtTpl = New-Object Windows.Forms.TextBox
    $txtTpl.BorderStyle = 'None'; $txtTpl.BackColor = $script:Theme.Input; $txtTpl.ForeColor = $script:Theme.Text
    $txtTpl.Location = New-Object Drawing.Point((Dpx 8), (Dpx 6)); $txtTpl.Size = New-Object Drawing.Size((Dpx 480), (Dpx 20))
    $txtTpl.Text = [string]$script:Settings.outputNameTemplate
    $tplWrap.Controls.Add($txtTpl)

    $phHelp = if ($script:Lang -eq 'en') {
        'Placeholders: {demo} (source name), {player} (selected player), {map} (target map), {round} (round #), {kills} (kill count), {clip} (_clip if trimmed)'
    } else {
        '可用占位符：{demo} 源文件名、{player} 所选选手、{map} 目标地图、{round} 回合号、{kills} 击杀数、{clip} 裁剪标记(_clip)'
    }
    [void](New-Label $pName $phHelp (Dpx 18) (Dpx 104) (Dpx 642) (Dpx 36) -FontSize 8.5 -Color $script:Theme.Muted -Wrap)
    $lblTplPrev = New-Label $pName '' (Dpx 18) (Dpx 152) (Dpx 642) (Dpx 26) -FontSize 9.25 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.SuccessFg
    $btnTplSave = New-Button $pName $(if ($script:Lang -eq 'en') { 'Save Template' } else { '保存命名模板' }) (Dpx 18) (Dpx 194) (Dpx 150) (Dpx 34) $true

    $updateTplPreview = {
        $ex = Format-ExportDemoFileName $txtTpl.Text 'natus-vincere-vs-liquid-m2-nuke' 22 'de_nuke' 's1mple' 4 $false
        $lblTplPrev.Text = "$(if ($script:Lang -eq 'en') { 'Preview: ' } else { '预览文件名：' })$ex"
    }
    $cmbTplPreset.Add_SelectedIndexChanged({ if ($cmbTplPreset.SelectedIndex -ge 0) { $txtTpl.Text = [string]$cmbTplPreset.SelectedItem } })
    $txtTpl.Add_TextChanged($updateTplPreview)
    $btnTplSave.Add_Click({
        $script:Settings.outputNameTemplate = if ([string]::IsNullOrWhiteSpace($txtTpl.Text)) { 'csgo2cs2_{demo}_r{round}' } else { $txtTpl.Text.Trim() }
        Save-AppSettings
        $btnTplSave.Text = if ($script:Lang -eq 'en') { '✓ Saved' } else { '✓ 已保存' }
        $btnTplSave.StatusTone = 1
    })
    & $updateTplPreview

    # Tab 3: Cache Cleaner
    $pCache = New-Panel $dlg (Dpx 18) (Dpx 54) (Dpx 684) (Dpx 398) $script:Theme.Card
    $pCache.Visible = $false
    $cacheRoot = Join-Path $script:Root 'tools\cs2-replay-cache'
    $cDirs = @(
        @{ Key = 'replays'; Dir = (Join-Path $cacheRoot 'replays');   Zh = 'DTR 轨迹与导演脚本缓存 (replays)'; En = 'DTR Replay & Director Cache'; Preserve = '' },
        @{ Key = 'dl';      Dir = (Join-Path $cacheRoot 'downloads'); Zh = '插件压缩包与 .NET 安装缓存 (downloads)'; En = 'Plugin & SDK Download Cache'; Preserve = '' },
        @{ Key = 'ground';  Dir = (Join-Path $cacheRoot 'ground-cache'); Zh = 'CS2 地面高度采样缓存 (ground-cache)'; En = 'CS2 Ground-Z Probe Cache'; Preserve = '' },
        @{ Key = 'avatars'; Dir = (Join-Path $cacheRoot 'avatars\by-demo'); Zh = '按场隔离选手头像缓存 (by-demo)'; En = 'Per-Demo Avatar Cache'; Preserve = '' }
    )
    $cacheLabels = @{}
    $refreshCacheStats = {
        foreach ($cd in $cDirs) {
            [long]$sz = 0
            $cnt = 0
            if (Test-Path -LiteralPath $cd.Dir -PathType Container) {
                $files = @(Get-ChildItem -LiteralPath $cd.Dir -Recurse -File -ErrorAction SilentlyContinue)
                $cnt = $files.Count
                foreach ($f in $files) { $sz += $f.Length }
            }
            $name = if ($script:Lang -eq 'en') { $cd.En } else { $cd.Zh }
            $cacheLabels[$cd.Key].Text = "${name}: $(Format-ByteSize $sz) ($cnt files)"
        }
    }
    $cy = Dpx 22
    foreach ($cd in $cDirs) {
        $lblC = New-Label $pCache '' (Dpx 18) $cy (Dpx 500) (Dpx 26) -FontSize 9
        $cacheLabels[$cd.Key] = $lblC
        $btnClean = New-Button $pCache $(if ($script:Lang -eq 'en') { 'Clean' } else { '清理' }) (Dpx 536) ($cy - 2) (Dpx 124) (Dpx 30) $false
        $btnClean.DangerHover = $true
        $targetDir = $cd.Dir
        $btnClean.Add_Click({
            if (-not $ValidateUi -and (Test-Path -LiteralPath $targetDir -PathType Container)) {
                Get-ChildItem -LiteralPath $targetDir -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
                & $refreshCacheStats
            }
        }.GetNewClosure())
        $cy += Dpx 54
    }
    [void](New-Label $pCache $(if ($script:Lang -eq 'en') { 'Note: gameinfo.gi.orig backup and saved team logos are never deleted.' } else { '说明：清理缓存绝不会删除 gameinfo.gi.orig 备份与已保存的战队队标库。' }) (Dpx 18) ($cy + 12) (Dpx 642) (Dpx 24) -FontSize 8.5 -Color $script:Theme.Muted)
    & $refreshCacheStats

    $switchTbTab = {
        param([string]$TabName)
        $pCat.Visible   = ($TabName -eq 'cat')
        $pName.Visible  = ($TabName -eq 'name')
        $pCache.Visible = ($TabName -eq 'cache')
        $btnTbCat.Primary   = ($TabName -eq 'cat')
        $btnTbName.Primary  = ($TabName -eq 'name')
        $btnTbCache.Primary = ($TabName -eq 'cache')
        if ($TabName -eq 'cache') { & $refreshCacheStats }
    }
    $btnTbCat.Add_Click({ & $switchTbTab 'cat' })
    $btnTbName.Add_Click({ & $switchTbTab 'name' })
    $btnTbCache.Add_Click({ & $switchTbTab 'cache' })

    $dlg.AcceptButton = $btnTbClose; $dlg.CancelButton = $btnTbClose
    $dlg.Add_Shown({
        [CSGO2CS2App.WindowGlass]::Apply($dlg.Handle, ($script:ThemeMode -eq 'dark'))
        if ($null -ne $ValidationHook) { & $ValidationHook $dlg $btnTbCat $btnTbName $btnTbCache $btnTbClose $gridCat $txtTpl }
    })
    $parentWin = if ($null -ne $Owner) { $Owner } else { $form }
    [void]$dlg.ShowDialog($parentWin); $dlg.Dispose()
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
    $defLang = 'zh'
    $defTpl = 'csgo2cs2_{demo}_r{round}'
    $defRecent = @()
    $defClipOnly = $false
    $defClipPre = 8
    $defClipPost = 4
    $defAvatarBg = 'auto'
    $defFastRecord = $true
    if (Test-Path -LiteralPath $script:SettingsPath -PathType Leaf) {
        try {
            $raw = [IO.File]::ReadAllText($script:SettingsPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($null -ne $raw) {
                if ($raw.PSObject.Properties['cs2ExePath']) { $defExe = [string]$raw.cs2ExePath }
                if ($raw.PSObject.Properties['outputDir'] -and -not [string]::IsNullOrWhiteSpace([string]$raw.outputDir)) { $defOut = [string]$raw.outputDir }
                if ($raw.PSObject.Properties['themeMode'] -and ([string]$raw.themeMode -in @('dark', 'light'))) { $defTheme = [string]$raw.themeMode }
                if ($raw.PSObject.Properties['lang'] -and ([string]$raw.lang -in @('zh', 'en'))) { $defLang = [string]$raw.lang }
                if ($raw.PSObject.Properties['outputNameTemplate'] -and -not [string]::IsNullOrWhiteSpace([string]$raw.outputNameTemplate)) { $defTpl = [string]$raw.outputNameTemplate }
                if ($raw.PSObject.Properties['recentDemos']) { $defRecent = @($raw.recentDemos | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -First 8) }
                if ($raw.PSObject.Properties['clipOnly']) { $defClipOnly = [bool]$raw.clipOnly }
                if ($raw.PSObject.Properties['clipPreSec']) { $defClipPre = [Math]::Max(1, [Math]::Min(60, [int]$raw.clipPreSec)) }
                if ($raw.PSObject.Properties['clipPostSec']) { $defClipPost = [Math]::Max(1, [Math]::Min(30, [int]$raw.clipPostSec)) }
                if ($raw.PSObject.Properties['avatarBgMode'] -and ([string]$raw.avatarBgMode -in @('auto', 'dark_invert', 'black', 'soft_white', 'white', 'gray'))) { $defAvatarBg = [string]$raw.avatarBgMode }
                if ($raw.PSObject.Properties['fastRecord']) { $defFastRecord = [bool]$raw.fastRecord }
            }
        } catch {}
    }
    $script:Settings = [pscustomobject]@{
        cs2ExePath         = $defExe
        outputDir          = $defOut
        themeMode          = $defTheme
        lang               = $defLang
        outputNameTemplate = $defTpl
        recentDemos        = @($defRecent)
        clipOnly           = $defClipOnly
        clipPreSec         = $defClipPre
        clipPostSec        = $defClipPost
        avatarBgMode       = $defAvatarBg
        fastRecord         = $defFastRecord
    }
    $foundExe = Find-Cs2ExePath
    if (-not [string]::IsNullOrWhiteSpace($foundExe)) { $script:Settings.cs2ExePath = $foundExe }
    $script:ThemeMode = $defTheme
    $script:Lang = $defLang
    $script:Theme = Get-UiTheme $script:ThemeMode
    Sync-Palette
    Load-MapProfiles
}

function Save-AppSettings {
    if ($ValidateUi) { return }
    try {
        $outText = if ($null -ne $txtOutputDir) { [string]$txtOutputDir.Text.Trim() } else { [string]$script:Settings.outputDir }
        $cOnly = if ($null -ne $chkClipOnly) { [bool]$chkClipOnly.Checked } else { [bool]$script:Settings.clipOnly }
        $cPre  = if ($null -ne $numClipPre)  { [int]$numClipPre.Value }   else { [int]$script:Settings.clipPreSec }
        $cPost = if ($null -ne $numClipPost) { [int]$numClipPost.Value }  else { [int]$script:Settings.clipPostSec }
        $fRec  = if ($null -ne $chkFastRecord) { [bool]$chkFastRecord.Checked } else { [bool]$script:Settings.fastRecord }
        $obj = @{
            cs2ExePath         = [string]$script:Settings.cs2ExePath
            outputDir          = $outText
            themeMode          = [string]$script:ThemeMode
            lang               = [string]$script:Lang
            outputNameTemplate = [string]$script:Settings.outputNameTemplate
            recentDemos        = @($script:Settings.recentDemos | Select-Object -First 8)
            clipOnly           = $cOnly
            clipPreSec         = $cPre
            clipPostSec        = $cPost
            avatarBgMode       = [string]$script:Settings.avatarBgMode
            fastRecord         = $fRec
        }
        [IO.File]::WriteAllText($script:SettingsPath, ($obj | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding($false)))
    } catch {}
}

function Add-RecentDemo([string]$Path) {
    if ($ValidateUi -or [string]::IsNullOrWhiteSpace($Path)) { return }
    $norm = [IO.Path]::GetFullPath($Path)
    $list = New-Object 'System.Collections.Generic.List[string]'
    [void]$list.Add($norm)
    foreach ($r in @($script:Settings.recentDemos)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$r) -and -not [string]::Equals([string]$r, $norm, [StringComparison]::OrdinalIgnoreCase)) {
            [void]$list.Add([string]$r)
            if ($list.Count -ge 8) { break }
        }
    }
    $script:Settings.recentDemos = @($list.ToArray())
    Save-AppSettings
}

function Compute-HighlightClipTicks($ParsedDemo, [int]$RoundNum, $SelectedPlayer, [int]$PreSec, [int]$PostSec) {
    if ($null -eq $ParsedDemo) { return $null }
    $rObj = @($ParsedDemo.rounds | Where-Object { $_ -and [int]$_.roundNumber -eq $RoundNum } | Select-Object -First 1)
    if ($rObj.Count -eq 0 -or $null -eq $rObj[0].endTick) { return $null }
    $r = $rObj[0]
    $freezeTick = [int]$r.freezeEndTick
    $endTick = [int]$r.endTick
    $rate = if ($ParsedDemo.PSObject.Properties['tickRate'] -and [double]$ParsedDemo.tickRate -gt 0) { [double]$ParsedDemo.tickRate } else { 128.0 }
    $sid = if ($null -ne $SelectedPlayer -and $SelectedPlayer.PSObject.Properties['steam64Id']) { [string]$SelectedPlayer.steam64Id } else { '' }
    $ks = @($ParsedDemo.kills | Where-Object {
        $_ -and [int]$_.roundNumber -eq $RoundNum -and ([string]::IsNullOrWhiteSpace($sid) -or ($_.killer -and [string]$_.killer.steam64Id -eq $sid))
    } | Sort-Object tick)
    if ($ks.Count -eq 0) { return $null }
    $minK = [int]$ks[0].tick
    $maxK = [int]$ks[$ks.Count - 1].tick
    $cStart = [Math]::Max($freezeTick, [int][Math]::Floor($minK - ($PreSec * $rate)))
    $cEnd = [Math]::Min([int][Math]::Ceiling($endTick + (2.0 * $rate)), [int][Math]::Ceiling($maxK + ($PostSec * $rate)))
    if ($cStart -le $freezeTick -and $cEnd -ge $endTick) { return $null }
    if (($cEnd - $cStart) -lt [int](2.5 * $rate)) {
        $cEnd = [Math]::Min([int][Math]::Ceiling($endTick + (2.0 * $rate)), $cStart + [int](3.0 * $rate))
    }
    return [pscustomobject]@{
        clipStartTick = $cStart
        clipEndTick   = $cEnd
        estSeconds    = [int][Math]::Round(($cEnd - $cStart) / $rate)
    }
}

function Get-OutputPaths([string]$SourceDemoPath, [int]$RoundNumber, [string]$OutDir, [string]$TargetMap = '', [string]$PlayerName = '', [int]$KillCount = 0, [bool]$IsClipped = $false) {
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
    $clipSfx = if ($IsClipped) { '_clip' } else { '' }
    $outFileName = Format-ExportDemoFileName $script:Settings.outputNameTemplate $SourceDemoPath $RoundNumber $TargetMap $PlayerName $KillCount $IsClipped
    return [pscustomobject]@{
        replaysDir     = $replaysDir
        outputDir      = $OutDir
        dtrPath        = Join-Path $replaysDir "csgo2cs2_${asciiStem}_r${RoundNumber}${clipSfx}.dtr"
        directorPath   = Join-Path $replaysDir "csgo2cs2_${asciiStem}_r${RoundNumber}${clipSfx}.director.json"
        outputDemoPath = Join-Path $OutDir $outFileName
    }
}

Load-AppSettings

# ---- Build Main Window ----
$form = New-Object CSGO2CS2App.ModernForm
$form.Text = "CSGO2CS2  v$($script:AppVersion)"
if ($null -ne $script:AppIcon) { $form.Icon = $script:AppIcon }
$form.HeaderHeightPx = Dpx 64
$form.ResizeBorderPx = Dpx 6
$form.FrameBorderColor = $script:Theme.HeaderBorder
$form.ClientSize = New-Object Drawing.Size((Dpx 1140), (Dpx 760))
$form.MinimumSize = New-Object Drawing.Size((Dpx 1040), (Dpx 680))
$form.StartPosition = [Windows.Forms.FormStartPosition]::CenterScreen
$form.AllowDrop = $true
$form.Font = New-Object Drawing.Font('Microsoft YaHei UI', 9)
$form.BackColor = $script:Theme.Background
$form.ForeColor = $script:Theme.Text
if ($ValidateUi) {
    if (-not [string]::IsNullOrWhiteSpace($UiSnapshotPath)) {
        $form.StartPosition = [Windows.Forms.FormStartPosition]::Manual
        $form.Location = New-Object Drawing.Point(0, 0)
        $form.Opacity = 1.0
        $form.ShowInTaskbar = $false
    } else {
        $form.Opacity = 0
        $form.ShowInTaskbar = $false
    }
}

# Integrated Unified Header Titlebar (64px)
$header = New-Panel $form 0 0 (Dpx 1140) (Dpx 64) $script:Theme.Header $script:Theme.HeaderBorder
$header.BarDockEdge = 1
$header.IsTitleBar = $true
$header.ResizeEdgePx = Dpx 6
$header.DrawOuterSides = $true
$header.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$titleX = Dpx 16
$logoRenderImg = if ($null -ne $script:AppLogoImage) { $script:AppLogoImage } elseif ($null -ne $script:AppIcon) { $script:AppIcon.ToBitmap() } else { $null }
if ($null -ne $logoRenderImg) {
    $picLogo = New-Object CSGO2CS2App.TitlePictureBox
    $picLogo.Location = New-Object Drawing.Point((Dpx 16), (Dpx 14))
    $picLogo.Size = New-Object Drawing.Size((Dpx 36), (Dpx 36))
    $picLogo.BackColor = [Drawing.Color]::Transparent
    $picLogo.Add_Paint({
        param($s, $pe)
        if ($null -eq $logoRenderImg) { return }
        $pe.Graphics.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $pe.Graphics.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $pe.Graphics.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $pe.Graphics.DrawImage($logoRenderImg, (New-Object Drawing.Rectangle(0, 0, $s.Width, $s.Height)))
    }.GetNewClosure())
    $header.Controls.Add($picLogo)
    $titleX = Dpx 60
}
$lblHeaderTitle = New-Label $header 'CSGO2CS2' $titleX (Dpx 9) (Dpx 140) (Dpx 26) -FontSize 13.0 -Style ([Drawing.FontStyle]::Bold) -Passthrough
$titleMeasW = [Windows.Forms.TextRenderer]::MeasureText($lblHeaderTitle.Text, $lblHeaderTitle.Font).Width
$lblHeaderTitle.Width = [Math]::Max((Dpx 116), ($titleMeasW + (Dpx 10)))
$btnVersionUpdate = New-Button $header "v$($script:AppVersion)" ($titleX + $lblHeaderTitle.Width + (Dpx 6)) (Dpx 11) (Dpx 66) (Dpx 22) $false
$btnVersionUpdate.Pill = $true
$btnVersionUpdate.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8, [Drawing.FontStyle]::Bold)
$script:UiToolTip.SetToolTip($btnVersionUpdate, (T 'UpdateTipCurrent' @($script:AppVersion)))

$capW = Dpx 40
$capH = [Math]::Max(20, ($header.ClientSize.Height - 2))
$xWinClose = $header.ClientSize.Width - 1 - $capW
$xWinMax   = $xWinClose - $capW
$xWinMin   = $xWinMax - $capW
$divH = Dpx 26
$divY = [int](($header.ClientSize.Height - $divH) / 2)
$divX = $xWinMin - (Dpx 9)
$headerDivider = New-Panel $header $divX $divY 1 $divH $script:Theme.HeaderBorder $script:Theme.HeaderBorder
$headerDivider.IsTitleBar = $true
$headerDivider.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right

$wLang = Dpx 48; $xLang = $divX - (Dpx 9) - $wLang
$wTheme = Dpx 82; $xTheme = $xLang - (Dpx 6) - $wTheme
$wTool = Dpx 76; $xTool = $xTheme - (Dpx 6) - $wTool
$wEnv = Dpx 122; $xEnv = $xTool - (Dpx 6) - $wEnv
$wCs2 = Dpx 116; $xCs2 = $xEnv - (Dpx 6) - $wCs2

$subMaxW = [Math]::Max((Dpx 220), ($xCs2 - $titleX - (Dpx 12)))
$lblHeaderSub = New-Label $header (T 'AppSub') $titleX (Dpx 36) $subMaxW (Dpx 18) -FontSize 8.25 -Color $script:Theme.Muted -Passthrough

$btnCs2Path  = New-Button $header (T 'Cs2Ready')   $xCs2   (Dpx 17) $wCs2   (Dpx 30)
$btnEnvSetup = New-Button $header (T 'EnvReady')   $xEnv   (Dpx 17) $wEnv   (Dpx 30)
$btnToolbox  = New-Button $header (T 'Toolbox')    $xTool  (Dpx 17) $wTool  (Dpx 30)
$btnTheme    = New-Button $header $(if ($script:ThemeMode -eq 'dark') { T 'ThemeLight' } else { T 'ThemeDark' }) $xTheme (Dpx 17) $wTheme (Dpx 30)
$btnLang     = New-Button $header (T 'LangSwitch') $xLang  (Dpx 17) $wLang  (Dpx 30)
foreach ($hb in @($btnCs2Path, $btnEnvSetup, $btnToolbox, $btnTheme, $btnLang)) {
    $hb.Pill = $true
    $hb.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right
}

$btnWinMin = New-Object CSGO2CS2App.WindowCaptionButton
$btnWinMin.Kind = 0
$btnWinMin.SetBounds($xWinMin, 1, $capW, $capH)
$btnWinMin.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right
$btnWinMax = New-Object CSGO2CS2App.WindowCaptionButton
$btnWinMax.Kind = 1
$btnWinMax.SetBounds($xWinMax, 1, $capW, $capH)
$btnWinMax.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right
$btnWinClose = New-Object CSGO2CS2App.WindowCaptionButton
$btnWinClose.Kind = 2
$btnWinClose.SetBounds($xWinClose, 1, $capW, $capH)
$btnWinClose.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right
$header.Controls.AddRange(@($btnWinMin, $btnWinMax, $btnWinClose))
$script:UiToolTip.SetToolTip($btnWinMin, $(if ($script:Lang -eq 'en') { 'Minimize' } else { '最小化' }))
$script:UiToolTip.SetToolTip($btnWinMax, $(if ($script:Lang -eq 'en') { 'Maximize / Restore' } else { '最大化 / 还原' }))
$script:UiToolTip.SetToolTip($btnWinClose, $(if ($script:Lang -eq 'en') { 'Close' } else { '关闭' }))

$btnWinMin.Add_Click({ $form.WindowState = [Windows.Forms.FormWindowState]::Minimized })
$btnWinMax.Add_Click({
    $form.WindowState = if ($form.WindowState -eq [Windows.Forms.FormWindowState]::Maximized) {
        [Windows.Forms.FormWindowState]::Normal
    } else {
        [Windows.Forms.FormWindowState]::Maximized
    }
})
$btnWinClose.Add_Click({ $form.Close() })
$form.Add_Resize({
    $isMax = ($form.WindowState -eq [Windows.Forms.FormWindowState]::Maximized)
    $btnWinMax.IsMaximized = $isMax
    $header.DrawOuterSides = (-not $isMax)
    if ($null -ne $footerBar) { $footerBar.DrawOuterSides = (-not $isMax) }
    $topPad = if ($isMax) { 0 } else { 1 }
    $rightPad = if ($isMax) { 0 } else { 1 }
    $cw = $btnWinClose.Width
    $ch = [Math]::Max(20, ($header.ClientSize.Height - $topPad - 1))
    $xc = $header.ClientSize.Width - $rightPad - $cw
    $xm = $xc - $cw
    $xn = $xm - $cw
    $btnWinClose.SetBounds($xc, $topPad, $cw, $ch)
    $btnWinMax.SetBounds($xm, $topPad, $cw, $ch)
    $btnWinMin.SetBounds($xn, $topPad, $cw, $ch)
    $form.Invalidate()
})

# Top Prominent TrueView Reminder Strip
$tvBanner = New-Panel $form (Dpx 20) (Dpx 74) (Dpx 1100) (Dpx 36) $script:Theme.WarnBg $script:Theme.WarnBorder
$tvBanner.CornerRadius = 10
$tvBanner.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$tvAccentBar = New-Panel $tvBanner (Dpx 12) (Dpx 14) (Dpx 8) (Dpx 8) $script:Theme.WarnDot $script:Theme.WarnDot
$tvAccentBar.CornerRadius = 4
$lblTvBanner = New-Label $tvBanner (T 'TvBanner') (Dpx 28) (Dpx 7) (Dpx 918) (Dpx 22) -FontSize 8.75 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.WarnFg
$lblTvBanner.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$btnCopyPredict = New-Button $tvBanner (T 'CopyPredict') (Dpx 960) (Dpx 4) (Dpx 128) (Dpx 28)
$btnCopyPredict.Pill = $true
$btnCopyPredict.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right
$script:CopyPredictTimer = New-Object Windows.Forms.Timer
$script:CopyPredictTimer.Interval = 2200
$script:CopyPredictTimer.Add_Tick({
    $script:CopyPredictTimer.Stop()
    $btnCopyPredict.Text = T 'CopyPredict'
    $btnCopyPredict.StatusTone = 0
})

# Left Column Cards (X=20, W=438)
$cardDemo = New-Panel $form (Dpx 20) (Dpx 122) (Dpx 438) (Dpx 134) -Card -Elevated
$cardDemo.CornerRadius = 12
$lblSec01 = Add-SectionHeader $cardDemo '01' (T 'Sec01') (Dpx 16) (Dpx 10) (Dpx 286)
$lblDropHint = New-Label $cardDemo (T 'DropHint') (Dpx 310) (Dpx 9) (Dpx 112) (Dpx 20) -FontSize 8.25 -Color $script:Theme.Muted
$lblDropHint.TextAlign = [Drawing.ContentAlignment]::MiddleRight
$demoBox = New-InputBox $cardDemo (Dpx 16) (Dpx 36) (Dpx 406) (Dpx 30) 9
$demoBox.Panel.CornerRadius = 7
$txtDemo = $demoBox.TextBox
$btnBrowseDemo  = New-Button $cardDemo (T 'BrowseDem') (Dpx 16)  (Dpx 74) (Dpx 118) (Dpx 30)
$btnRecentDemos = New-Button $cardDemo (T 'Recent')    (Dpx 142) (Dpx 74) (Dpx 76)  (Dpx 30)
$btnParseDemo   = New-Button $cardDemo (T 'ParseDem')  (Dpx 226) (Dpx 74) (Dpx 196) (Dpx 30) $true
$lblDemoMeta    = New-Label  $cardDemo (T 'MetaEmpty') (Dpx 16)  (Dpx 109) (Dpx 406) (Dpx 20) -FontSize 8.25 -Color $script:Theme.Muted
$recentMenu = New-Object Windows.Forms.ContextMenuStrip

$cardMap = New-Panel $form (Dpx 20) (Dpx 266) (Dpx 438) (Dpx 252) -Card -Elevated
$cardMap.CornerRadius = 12
$lblSec02 = Add-SectionHeader $cardMap '02' (T 'Sec02') (Dpx 16) (Dpx 12) (Dpx 406)
$lblTargetMapTitle = New-Label $cardMap (T 'TargetMapLbl') (Dpx 16) (Dpx 45) (Dpx 84) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted
$cmbTargetMap = New-Object CSGO2CS2App.ModernComboBox
$cmbTargetMap.Location = New-Object Drawing.Point((Dpx 104), (Dpx 40))
$cmbTargetMap.Size = New-Object Drawing.Size((Dpx 318), (Dpx 32))
$cmbTargetMap.ItemHeight = Dpx 26
$cmbTargetMap.BackColor = $script:Theme.Input; $cmbTargetMap.ForeColor = $script:Theme.Text
$cmbTargetMap.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.75)
$cardMap.Controls.Add($cmbTargetMap)
[void]$script:ThemedComboBoxes.Add($cmbTargetMap)

$lblCustomMapTitle = New-Label $cardMap (T 'CustomMapLbl') (Dpx 16) (Dpx 83) (Dpx 84) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted
$targetMapBox = New-InputBox $cardMap (Dpx 104) (Dpx 78) (Dpx 318) (Dpx 30) 8.75
$targetMapBox.Panel.CornerRadius = 7
$txtTargetMap = $targetMapBox.TextBox

$lblSmokeModeTitle = New-Label $cardMap (T 'SmokeModeLbl') (Dpx 16) (Dpx 119) (Dpx 84) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted
$cmbSmokeMode = New-Object CSGO2CS2App.ModernComboBox
$cmbSmokeMode.Location = New-Object Drawing.Point((Dpx 104), (Dpx 114))
$cmbSmokeMode.Size = New-Object Drawing.Size((Dpx 318), (Dpx 32))
$cmbSmokeMode.ItemHeight = Dpx 26
$cmbSmokeMode.BackColor = $script:Theme.Input; $cmbSmokeMode.ForeColor = $script:Theme.Text
$cmbSmokeMode.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.75)
foreach ($smTxt in @((T 'SmokeOpt0'), (T 'SmokeOpt1'), (T 'SmokeOpt2'))) { [void]$cmbSmokeMode.Items.Add($smTxt) }
$cmbSmokeMode.SelectedIndex = 0
$cardMap.Controls.Add($cmbSmokeMode)
[void]$script:ThemedComboBoxes.Add($cmbSmokeMode)

# Inline Prominent Missing-Map Warning Panel inside Card 02
$mapWarnBanner = New-Panel $cardMap (Dpx 16) (Dpx 154) (Dpx 406) (Dpx 88) $script:Theme.DangerBg $script:Theme.DangerBorder
$mapWarnBanner.CornerRadius = 10
$mapWarnBanner.Visible = $false
$mapWarnAccentBar = New-Panel $mapWarnBanner (Dpx 10) (Dpx 12) (Dpx 3) (Dpx 64) $script:Theme.DangerDot $script:Theme.DangerDot
$mapWarnAccentBar.CornerRadius = 2
$lblWarnTitle = New-Label $mapWarnBanner '' (Dpx 20) (Dpx 8) (Dpx 376) (Dpx 18) -FontSize 8.75 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.DangerFg
$lblWarnDesc  = New-Label $mapWarnBanner '' (Dpx 20) (Dpx 27) (Dpx 376) (Dpx 22) -FontSize 8.25 -Color $script:Theme.Text -Wrap
$btnWarnWs      = New-Button $mapWarnBanner (T 'GoWs')         (Dpx 20)  (Dpx 53) (Dpx 168) (Dpx 26) $true
$btnWarnOff     = New-Button $mapWarnBanner ''                 (Dpx 194) (Dpx 53) (Dpx 134) (Dpx 26) $false
$btnWarnRefresh = New-Button $mapWarnBanner (T 'RefreshShort') (Dpx 334) (Dpx 53) (Dpx 62)  (Dpx 26) $false

# Unified Ready / Empty Map State Card inside Card 02 (no duplicate status row)
$mapReadyCard = New-Panel $cardMap (Dpx 16) (Dpx 154) (Dpx 406) (Dpx 88) $script:Theme.Input $script:Theme.Border
$mapReadyCard.CornerRadius = 10
$lblReadyTitle = New-Label $mapReadyCard '' (Dpx 14) (Dpx 10) (Dpx 378) (Dpx 20) -FontSize 8.75 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.Text
$lblReadyDesc  = New-Label $mapReadyCard '' (Dpx 14) (Dpx 31) (Dpx 378) (Dpx 44) -FontSize 8.25 -Color $script:Theme.Muted -Wrap
$btnReadyWs      = New-Button $mapReadyCard (T 'OpenWs')      (Dpx 14)  (Dpx 55) (Dpx 126) (Dpx 24) $false
$btnReadyRefresh = New-Button $mapReadyCard (T 'RefreshMaps') (Dpx 148) (Dpx 55) (Dpx 94)  (Dpx 24) $false
$btnReadyWs.Pill = $true; $btnReadyRefresh.Pill = $true

# Card 03 Avatar & Output Settings
$cardExportCfg = New-Panel $form (Dpx 20) (Dpx 528) (Dpx 438) (Dpx 182) -Card -Elevated
$cardExportCfg.CornerRadius = 12
$cardExportCfg.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left
$lblSec03 = Add-SectionHeader $cardExportCfg '03' (T 'Sec03') (Dpx 16) (Dpx 10) (Dpx 276)
$lblVacBadge = New-Label $cardExportCfg (T 'VacClean') (Dpx 298) (Dpx 10) (Dpx 124) (Dpx 20) -FontSize 8.25 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.SuccessFg
$lblVacBadge.TextAlign = [Drawing.ContentAlignment]::MiddleRight

$btnAvatars    = New-Button $cardExportCfg (T 'AvatarsBtn') (Dpx 16) (Dpx 38) (Dpx 130) (Dpx 28)
$lblAvatarInfo = New-Label  $cardExportCfg (T 'AvatarEmpty') (Dpx 156) (Dpx 41) (Dpx 266) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted

$lblOutDirTitle = New-Label $cardExportCfg (T 'OutDirLbl') (Dpx 16) (Dpx 77) (Dpx 66) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted
$outDirBox = New-InputBox $cardExportCfg (Dpx 86) (Dpx 73) (Dpx 206) (Dpx 28) 8.5
$outDirBox.Panel.CornerRadius = 7
$txtOutputDir = $outDirBox.TextBox
$txtOutputDir.Text = [string]$script:Settings.outputDir
$script:UiToolTip.SetToolTip($txtOutputDir, $txtOutputDir.Text)
$btnPickOutDir = New-Button $cardExportCfg (T 'ChangeBtn') (Dpx 298) (Dpx 73) (Dpx 60) (Dpx 28)
$btnOpenOutDir = New-Button $cardExportCfg (T 'OpenBtn')   (Dpx 364) (Dpx 73) (Dpx 58) (Dpx 28)

$chkFastRecord = New-Object CSGO2CS2App.ModernCheckBox
$chkFastRecord.Text = T 'ChkFastRecord'
$chkFastRecord.Checked = [bool]$script:Settings.fastRecord; $chkFastRecord.Location = New-Object Drawing.Point((Dpx 16), (Dpx 108)); $chkFastRecord.Size = New-Object Drawing.Size((Dpx 406), (Dpx 22))
$chkFastRecord.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.75)
$cardExportCfg.Controls.Add($chkFastRecord)
[void]$script:ThemedCheckBoxes.Add($chkFastRecord)

$chkOverwrite = New-Object CSGO2CS2App.ModernCheckBox
$chkOverwrite.Text = T 'ChkOverwrite'
$chkOverwrite.Checked = $true; $chkOverwrite.Location = New-Object Drawing.Point((Dpx 16), (Dpx 131)); $chkOverwrite.Size = New-Object Drawing.Size((Dpx 406), (Dpx 22))
$chkOverwrite.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.75)
$cardExportCfg.Controls.Add($chkOverwrite)
[void]$script:ThemedCheckBoxes.Add($chkOverwrite)

$chkFetchAvatars = New-Object CSGO2CS2App.ModernCheckBox
$chkFetchAvatars.Text = T 'ChkFetchAvatars'
$chkFetchAvatars.Checked = $false; $chkFetchAvatars.Location = New-Object Drawing.Point((Dpx 16), (Dpx 154)); $chkFetchAvatars.Size = New-Object Drawing.Size((Dpx 406), (Dpx 22))
$chkFetchAvatars.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.75)
$cardExportCfg.Controls.Add($chkFetchAvatars)
[void]$script:ThemedCheckBoxes.Add($chkFetchAvatars)

# Right Column Hero Card: Round Selection, Multi-Demo Queue, Clip Slicer, Action & Collapsible Log Drawer
$cardRounds = New-Panel $form (Dpx 474) (Dpx 122) (Dpx 646) (Dpx 586) -Card -Elevated
$cardRounds.CornerRadius = 12
$cardRounds.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$lblSec04 = Add-SectionHeader $cardRounds '04' (T 'Sec04') (Dpx 18) (Dpx 16) (Dpx 360)

$segWrap = New-Panel $cardRounds (Dpx 424) (Dpx 11) (Dpx 204) (Dpx 32) $script:Theme.Input $script:Theme.Border
$segWrap.CornerRadius = 16
$segWrap.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right
[void]$script:InputWrapPanels.Add($segWrap)

$btnTabRounds = New-Button $segWrap (T 'TabRounds') (Dpx 3) (Dpx 3) (Dpx 94) (Dpx 26) $true
$btnTabQueue  = New-Button $segWrap (T 'TabQueue' @(0)) (Dpx 101) (Dpx 3) (Dpx 100) (Dpx 26) $false
$btnTabRounds.Pill = $true; $btnTabQueue.Pill = $true; $btnTabQueue.Ghost = $true
$btnTabRounds.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.25, [Drawing.FontStyle]::Bold)
$btnTabQueue.Font  = New-Object Drawing.Font('Microsoft YaHei UI', 8.25, [Drawing.FontStyle]::Bold)

# Tab 0 Controls
$lblFilterPlayer = New-Label $cardRounds (T 'FilterPlayer') (Dpx 18) (Dpx 55) (Dpx 68) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted
$cmbPlayer = New-Object CSGO2CS2App.ModernComboBox
$cmbPlayer.Location = New-Object Drawing.Point((Dpx 90), (Dpx 50))
$cmbPlayer.Size = New-Object Drawing.Size((Dpx 306), (Dpx 32))
$cmbPlayer.ItemHeight = Dpx 26
$cmbPlayer.BackColor = $script:Theme.Input; $cmbPlayer.ForeColor = $script:Theme.Text
$cmbPlayer.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.75)
$cmbPlayer.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$cardRounds.Controls.Add($cmbPlayer)
[void]$script:ThemedComboBoxes.Add($cmbPlayer)

$btnPickHl   = New-Button $cardRounds (T 'PickHl')   (Dpx 404) (Dpx 51) (Dpx 70) (Dpx 30)
$btnPickAll  = New-Button $cardRounds (T 'PickAll')  (Dpx 482) (Dpx 51) (Dpx 68) (Dpx 30)
$btnPickNone = New-Button $cardRounds (T 'PickNone') (Dpx 558) (Dpx 51) (Dpx 68) (Dpx 30)
foreach ($rb in @($btnPickHl, $btnPickAll, $btnPickNone)) { $rb.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right }

$wrapRoundList = New-Panel $cardRounds (Dpx 18) (Dpx 92) (Dpx 610) (Dpx 394) $script:Theme.Input $script:Theme.Border
$wrapRoundList.CornerRadius = 10
[void]$script:InputWrapPanels.Add($wrapRoundList)

$roundList = New-Object CSGO2CS2App.RoundChecklistBox
$roundList.Location = New-Object Drawing.Point((Dpx 4), (Dpx 4))
$roundList.Size = New-Object Drawing.Size(($wrapRoundList.Width - (Dpx 8)), ($wrapRoundList.Height - (Dpx 8)))
$roundList.ItemHeight = Dpx 40
$roundList.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$roundList.BackColor = $script:Theme.Input; $roundList.ForeColor = $script:Theme.Text
$wrapRoundList.Controls.Add($roundList)

$lblRoundEmpty = New-Object Windows.Forms.Label
$lblRoundEmpty.Text = T 'RoundEmpty'
$lblRoundEmpty.Location = New-Object Drawing.Point((Dpx 16), (Dpx 16))
$lblRoundEmpty.Size = New-Object Drawing.Size(($wrapRoundList.Width - (Dpx 32)), ($wrapRoundList.Height - (Dpx 32)))
$lblRoundEmpty.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$lblRoundEmpty.TextAlign = [Drawing.ContentAlignment]::MiddleCenter
$lblRoundEmpty.BackColor = $script:Theme.Input; $lblRoundEmpty.ForeColor = $script:Theme.Muted
$lblRoundEmpty.Font = New-Object Drawing.Font('Microsoft YaHei UI', 9.25)
$lblRoundEmpty.Cursor = [Windows.Forms.Cursors]::Hand
$wrapRoundList.Controls.Add($lblRoundEmpty)
$lblRoundEmpty.BringToFront()

# Highlight Clip Trim Row
$clipBar = New-Panel $cardRounds (Dpx 18) (Dpx 494) (Dpx 610) (Dpx 30) $script:Theme.Card $script:Theme.Card
[void]$script:CardPanels.Add($clipBar)

$chkClipOnly = New-Object CSGO2CS2App.ModernCheckBox
$chkClipOnly.Text = T 'ChkClipOnly'
$chkClipOnly.Checked = [bool]$script:Settings.clipOnly
$chkClipOnly.Location = New-Object Drawing.Point(0, (Dpx 4)); $chkClipOnly.Size = New-Object Drawing.Size((Dpx 156), (Dpx 22))
$chkClipOnly.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.75)
$clipBar.Controls.Add($chkClipOnly)
[void]$script:ThemedCheckBoxes.Add($chkClipOnly)
$script:UiToolTip.SetToolTip($chkClipOnly, (T 'ClipTip'))

$lblClipPre = New-Label $clipBar (T 'ClipPre') (Dpx 168) (Dpx 4) (Dpx 28) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted
$lblClipPre.TextAlign = [Drawing.ContentAlignment]::MiddleRight
$numClipPre = New-Object CSGO2CS2App.CompactStepper
$numClipPre.Minimum = 1; $numClipPre.Maximum = 60; $numClipPre.Suffix = 's'; $numClipPre.Value = [decimal]$script:Settings.clipPreSec
$numClipPre.Location = New-Object Drawing.Point((Dpx 202), (Dpx 2)); $numClipPre.Size = New-Object Drawing.Size((Dpx 92), (Dpx 26))
$numClipPre.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.5, [Drawing.FontStyle]::Bold)
$clipBar.Controls.Add($numClipPre)

$lblClipPost = New-Label $clipBar (T 'ClipPost') (Dpx 306) (Dpx 4) (Dpx 28) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted
$lblClipPost.TextAlign = [Drawing.ContentAlignment]::MiddleRight
$numClipPost = New-Object CSGO2CS2App.CompactStepper
$numClipPost.Minimum = 1; $numClipPost.Maximum = 30; $numClipPost.Suffix = 's'; $numClipPost.Value = [decimal]$script:Settings.clipPostSec
$numClipPost.Location = New-Object Drawing.Point((Dpx 340), (Dpx 2)); $numClipPost.Size = New-Object Drawing.Size((Dpx 92), (Dpx 26))
$numClipPost.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.5, [Drawing.FontStyle]::Bold)
$clipBar.Controls.Add($numClipPost)

# Tab 1 Controls (Queue Panel)
$queueToolbar = New-Panel $cardRounds (Dpx 18) (Dpx 51) (Dpx 610) (Dpx 30) $script:Theme.Card $script:Theme.Card
$queueToolbar.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$queueToolbar.Visible = $false
[void]$script:CardPanels.Add($queueToolbar)
$lblQueueTip = New-Label $queueToolbar (T 'QueueTip') 0 (Dpx 4) (Dpx 430) (Dpx 22) -FontSize 8.25 -Color $script:Theme.Muted
$lblQueueTip.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$btnQRemove = New-Button $queueToolbar (T 'QRemove') (Dpx 444) 0 (Dpx 80) (Dpx 28)
$btnQClear  = New-Button $queueToolbar (T 'QClear')  (Dpx 530) 0 (Dpx 80) (Dpx 28)
$btnQRemove.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right
$btnQClear.Anchor  = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right

$queuePanel = New-Panel $cardRounds (Dpx 18) (Dpx 92) (Dpx 610) (Dpx 430) $script:Theme.Input $script:Theme.Border
$queuePanel.CornerRadius = 10
$queuePanel.Visible = $false
[void]$script:InputWrapPanels.Add($queuePanel)

$gridQueue = New-Object Windows.Forms.DataGridView
$gridQueue.Location = New-Object Drawing.Point((Dpx 4), (Dpx 4))
$gridQueue.Size = New-Object Drawing.Size(($queuePanel.Width - (Dpx 8)), ($queuePanel.Height - (Dpx 8)))
$gridQueue.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$gridQueue.ReadOnly = $true; $gridQueue.AllowUserToAddRows = $false; $gridQueue.AllowUserToDeleteRows = $false
$gridQueue.RowHeadersVisible = $false; $gridQueue.SelectionMode = 'FullRowSelect'; $gridQueue.MultiSelect = $true
$gridQueue.AutoSizeColumnsMode = 'Fill'; $gridQueue.BorderStyle = 'None'
$gridQueue.BackgroundColor = $script:Theme.Input; $gridQueue.GridColor = $script:Theme.GridLine
$gridQueue.EnableHeadersVisualStyles = $false
$gridQueue.ColumnHeadersDefaultCellStyle.BackColor = $script:Theme.Header
$gridQueue.ColumnHeadersDefaultCellStyle.ForeColor = $script:Theme.Text
$gridQueue.DefaultCellStyle.BackColor = $script:Theme.Input
$gridQueue.DefaultCellStyle.ForeColor = $script:Theme.Text
$gridQueue.DefaultCellStyle.SelectionBackColor = [CSGO2CS2App.ThemePalette]::Selection
$gridQueue.DefaultCellStyle.SelectionForeColor = $script:Theme.Text
$gridQueue.ColumnHeadersHeight = Dpx 30; $gridQueue.RowTemplate.Height = Dpx 28
[void]$gridQueue.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'demo';   HeaderText = (T 'QColDemo');   FillWeight = 24 }))
[void]$gridQueue.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'round';  HeaderText = (T 'QColRound');  FillWeight = 10 }))
[void]$gridQueue.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'map';    HeaderText = (T 'QColMap');    FillWeight = 20 }))
[void]$gridQueue.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'mode';   HeaderText = (T 'QColMode');   FillWeight = 14 }))
[void]$gridQueue.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'out';    HeaderText = (T 'QColOut');    FillWeight = 20 }))
[void]$gridQueue.Columns.Add((New-Object Windows.Forms.DataGridViewTextBoxColumn -Property @{ Name = 'status'; HeaderText = (T 'QColStatus'); FillWeight = 12 }))
$queuePanel.Controls.Add($gridQueue)

# Primary Action Buttons
$btnAddQueue = New-Button $cardRounds (T 'AddQueue') (Dpx 18) (Dpx 530) (Dpx 136) (Dpx 40) $false
$btnConvert  = New-Button $cardRounds (T 'BtnConvertIdle') (Dpx 164) (Dpx 530) (Dpx 464) (Dpx 40) $true

# Collapsible Log Drawer inside Card 04 (hidden by default)
$logDrawerPanel = New-Panel $cardRounds (Dpx 18) (Dpx 420) (Dpx 610) (Dpx 150) $script:Theme.Input $script:Theme.Border
$logDrawerPanel.CornerRadius = 10
$logDrawerPanel.Visible = $false
[void]$script:InputWrapPanels.Add($logDrawerPanel)

$lblLogTitle = New-Label $logDrawerPanel (T 'LogTitle') (Dpx 12) (Dpx 6) (Dpx 180) (Dpx 20) -FontSize 8.25 -Style ([Drawing.FontStyle]::Bold) -Color $script:Theme.Muted
$btnCopyLog = New-Button $logDrawerPanel (T 'CopyLog') (Dpx 418) (Dpx 4) (Dpx 72) (Dpx 22) $false
$btnClearLog = New-Button $logDrawerPanel (T 'ClearLog') (Dpx 496) (Dpx 4) (Dpx 52) (Dpx 22) $false
$btnCollapseLog = New-Button $logDrawerPanel '✕' (Dpx 554) (Dpx 4) (Dpx 44) (Dpx 22) $false
foreach ($lb in @($btnCopyLog, $btnClearLog, $btnCollapseLog)) {
    $lb.Ghost = $true; $lb.Pill = $true
    $lb.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8)
    $lb.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right
}

$txtLog = New-Object Windows.Forms.TextBox
$txtLog.Location = New-Object Drawing.Point((Dpx 10), (Dpx 30))
$txtLog.Size = New-Object Drawing.Size(($logDrawerPanel.Width - (Dpx 20)), ($logDrawerPanel.Height - (Dpx 38)))
$txtLog.Multiline = $true; $txtLog.ReadOnly = $true; $txtLog.ScrollBars = 'Vertical'; $txtLog.BorderStyle = 'None'
$txtLog.BackColor = $script:Theme.Input; $txtLog.ForeColor = $script:Theme.Text
$txtLog.Font = New-Object Drawing.Font('Consolas', 8.5)
$txtLog.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right
$logDrawerPanel.Controls.Add($txtLog)
[void]$script:ThemedInputs.Add($txtLog)

# Docked Bottom Status Footer Bar (40px)
$footerBar = New-Panel $form 0 (Dpx 720) (Dpx 1140) (Dpx 40) $script:Theme.Header $script:Theme.HeaderBorder
$footerBar.BarDockEdge = 2
$footerBar.ResizeEdgePx = Dpx 6
$footerBar.DrawOuterSides = $true
$footerBar.Anchor = [Windows.Forms.AnchorStyles]::Bottom -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right

$lblProgDot = New-Panel $footerBar (Dpx 22) (Dpx 16) (Dpx 8) (Dpx 8) $script:Theme.SuccessFg $script:Theme.SuccessFg
$lblProgDot.CornerRadius = 4

$lblProgress = New-Label $footerBar (T 'ProgReady') (Dpx 38) (Dpx 9) (Dpx 610) (Dpx 22) -FontSize 8.5 -Color $script:Theme.Muted
$lblProgress.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Left -bor [Windows.Forms.AnchorStyles]::Right

$progTrackFill = if ($script:ThemeMode -eq 'dark') { [Drawing.Color]::FromArgb(24, 34, 52) } else { [Drawing.Color]::FromArgb(226, 232, 240) }
$progTrackBdr  = if ($script:ThemeMode -eq 'dark') { [Drawing.Color]::FromArgb(44, 58, 86) } else { [Drawing.Color]::FromArgb(203, 213, 225) }
$progTrack = New-Panel $footerBar (Dpx 662) (Dpx 16) (Dpx 316) (Dpx 8) $progTrackFill $progTrackBdr
$progTrack.CornerRadius = 4
$progTrack.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right
$progFill = New-Panel $progTrack 0 0 0 $progTrack.Height $script:Theme.Accent $script:Theme.Accent
$progFill.CornerRadius = 4
$progFill.Visible = $false

$btnToggleLog = New-Button $footerBar (T 'ToggleLogShow') (Dpx 992) (Dpx 6) (Dpx 128) (Dpx 28) $false
$btnToggleLog.Pill = $true
$btnToggleLog.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.25, [Drawing.FontStyle]::Bold)
$btnToggleLog.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right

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

function Update-ClipInputsEnabled {
    $en = [bool]$chkClipOnly.Checked -and (-not $script:IsConverting)
    $numClipPre.Enabled = $en
    $numClipPost.Enabled = $en
}

function Refresh-QueueGrid {
    $gridQueue.Rows.Clear()
    foreach ($it in $script:ExportQueue) {
        $mLbl = if ($it.isClipped) { T 'QModeClip' } else { T 'QModeFull' }
        $sLbl = switch ([string]$it.status) {
            'done'   { T 'QStatDone' }
            'failed' { T 'QStatFailed' }
            default  { T 'QStatPending' }
        }
        $rIdx = $gridQueue.Rows.Add($it.demoName, "R$($it.round)", $it.targetMap, $mLbl, ([IO.Path]::GetFileName($it.outputDemoPath)), $sLbl)
        $gridQueue.Rows[$rIdx].Tag = $it
    }
    $btnTabQueue.Text = T 'TabQueue' @($script:ExportQueue.Count)
    Update-ConvertButtonLabel
}

function Update-ConvertButtonLabel {
    if ($script:IsConverting) { return }
    $btnConvert.StatusTone = 0
    $btnConvert.DangerHover = $false
    $btnConvert.Primary = $true
    if ($script:RightTab -eq 'queue') {
        $btnAddQueue.Enabled = $false
        if ($script:ExportQueue.Count -eq 0) {
            $btnConvert.Text = T 'BtnConvertQEmpty'
            $btnConvert.Enabled = $false
        } else {
            $btnConvert.Text = T 'BtnConvertQueue' @($script:ExportQueue.Count)
            $btnConvert.Enabled = $true
        }
        return
    }
    $cnt = $roundList.GetCheckedCount()
    $btnAddQueue.Enabled = ($null -ne $script:Parsed -and $cnt -gt 0)
    if ($null -eq $script:Parsed) {
        $btnConvert.Text = T 'BtnConvertIdle'
        $btnConvert.Enabled = $false
    } elseif ($cnt -eq 0) {
        $btnConvert.Text = T 'BtnConvertNeed'
        $btnConvert.Enabled = $false
    } else {
        $btnConvert.Text = T 'BtnConvertCount' @($cnt)
        $btnConvert.Enabled = $true
    }
}

function Update-RightCardLayout {
    $W = [int]$cardRounds.ClientSize.Width
    $H = [int]$cardRounds.ClientSize.Height
    if ($W -le (Dpx 100) -or $H -le (Dpx 180)) { return }
    $padX = Dpx 18
    $contentW = [Math]::Max((Dpx 180), $W - ($padX * 2))
    $isQ = ($script:RightTab -eq 'queue')
    $bottomY = $H - (Dpx 16)

    if ($script:LogDrawerOpen) {
        $drawerH = Dpx 148
        $drawerY = [Math]::Max((Dpx 240), $bottomY - $drawerH)
        $logDrawerPanel.Location = New-Object Drawing.Point($padX, $drawerY)
        $logDrawerPanel.Size = New-Object Drawing.Size($contentW, $drawerH)
        $logDrawerPanel.Visible = $true
        $actionY = $drawerY - (Dpx 48)
    } else {
        $logDrawerPanel.Visible = $false
        $actionY = $bottomY - (Dpx 40)
    }

    $btnH = Dpx 40
    if ($isQ) {
        $btnAddQueue.Visible = $false
        $btnConvert.Location = New-Object Drawing.Point($padX, $actionY)
        $btnConvert.Size = New-Object Drawing.Size($contentW, $btnH)
        $listBottom = $actionY - (Dpx 12)
    } else {
        $btnAddQueue.Visible = $true
        $addW = Dpx 136
        $gap = Dpx 10
        $btnAddQueue.Location = New-Object Drawing.Point($padX, $actionY)
        $btnAddQueue.Size = New-Object Drawing.Size($addW, $btnH)
        $btnConvert.Location = New-Object Drawing.Point(($padX + $addW + $gap), $actionY)
        $btnConvert.Size = New-Object Drawing.Size(([Math]::Max((Dpx 120), $contentW - $addW - $gap)), $btnH)

        $clipH = Dpx 30
        $clipY = $actionY - $clipH - (Dpx 8)
        $clipBar.Location = New-Object Drawing.Point($padX, $clipY)
        $clipBar.Size = New-Object Drawing.Size($contentW, $clipH)
        $listBottom = $clipY - (Dpx 8)
    }

    $listTop = Dpx 92
    $listH = [Math]::Max((Dpx 96), $listBottom - $listTop)
    $wrapRoundList.Location = New-Object Drawing.Point($padX, $listTop)
    $wrapRoundList.Size = New-Object Drawing.Size($contentW, $listH)
    $queuePanel.Location = New-Object Drawing.Point($padX, $listTop)
    $queuePanel.Size = New-Object Drawing.Size($contentW, $listH)
}
$cardRounds.Add_Resize({ Update-RightCardLayout })

function Set-LogDrawerOpen([bool]$Open) {
    $script:LogDrawerOpen = $Open
    $btnToggleLog.Text = if ($Open) { T 'ToggleLogHide' } else { T 'ToggleLogShow' }
    $btnToggleLog.StatusTone = if ($Open) { 0 } else { 0 }
    $btnToggleLog.Primary = $Open
    Update-RightCardLayout
    if ($Open) {
        $txtLog.SelectionStart = $txtLog.TextLength
        $txtLog.ScrollToCaret()
    }
}

function Switch-RightPanelTab([string]$Tab) {
    $script:RightTab = if ($Tab -eq 'queue') { 'queue' } else { 'rounds' }
    $isQ = ($script:RightTab -eq 'queue')
    $btnTabRounds.Primary = (-not $isQ)
    $btnTabRounds.Ghost   = $isQ
    $btnTabQueue.Primary  = $isQ
    $btnTabQueue.Ghost    = (-not $isQ)

    $lblFilterPlayer.Visible = (-not $isQ)
    $cmbPlayer.Visible       = (-not $isQ)
    $btnPickHl.Visible       = (-not $isQ)
    $btnPickAll.Visible      = (-not $isQ)
    $btnPickNone.Visible     = (-not $isQ)
    $wrapRoundList.Visible   = (-not $isQ)
    $clipBar.Visible         = (-not $isQ)
    $btnAddQueue.Visible     = (-not $isQ)

    $queueToolbar.Visible    = $isQ
    $queuePanel.Visible      = $isQ
    Update-RightCardLayout
    Update-ConvertButtonLabel
}

function Refresh-VacBadge([object]$EnvStatus = $null) {
    $st = if ($null -ne $EnvStatus) { $EnvStatus } else { Get-Cs2ReplayEnvironmentStatus }
    if ($st.gameInfoEnabled) {
        $lblVacBadge.Text = T 'VacDirty'
        $lblVacBadge.ForeColor = $script:Theme.WarnFg
        $lblVacBadge.Cursor = [Windows.Forms.Cursors]::Hand
        $script:UiToolTip.SetToolTip($lblVacBadge, (T 'VacDirtyTip'))
    } else {
        $lblVacBadge.Text = T 'VacClean'
        $lblVacBadge.ForeColor = $script:Theme.SuccessFg
        $lblVacBadge.Cursor = [Windows.Forms.Cursors]::Default
        $script:UiToolTip.SetToolTip($lblVacBadge, (T 'VacCleanTip'))
    }
}

function Update-EnvStatusButton {
    $st = Get-Cs2ReplayEnvironmentStatus
    if (-not [string]::IsNullOrWhiteSpace($st.cs2ExePath)) {
        $btnCs2Path.Text = T 'Cs2Ready'
        $btnCs2Path.StatusTone = 0
        $btnCs2Path.DotColor = $script:Theme.SuccessFg
        $script:UiToolTip.SetToolTip($btnCs2Path, (T 'Cs2TipReady' @($st.cs2ExePath)))
    } else {
        $btnCs2Path.Text = T 'Cs2Missing'
        $btnCs2Path.StatusTone = 2
        $btnCs2Path.DotColor = $script:Theme.DangerDot
        $script:UiToolTip.SetToolTip($btnCs2Path, (T 'Cs2TipMissing'))
    }
    if ($st.allReady) {
        $btnEnvSetup.Text = T 'EnvReady'
        $btnEnvSetup.StatusTone = 0
        $btnEnvSetup.DotColor = $script:Theme.SuccessFg
        $script:UiToolTip.SetToolTip($btnEnvSetup, (T 'EnvTipReady'))
    } else {
        $btnEnvSetup.Text = T 'EnvMissing' @($st.missingComponents.Count)
        $btnEnvSetup.StatusTone = 2
        $btnEnvSetup.DotColor = $script:Theme.DangerDot
        $script:UiToolTip.SetToolTip($btnEnvSetup, (T 'EnvTipMissing' @($st.missingComponents -join ', ')))
    }
    Refresh-VacBadge $st
}

function Refresh-AvatarSummaryLabel {
    $sum = Get-CsgoToCs2AvatarSummary
    if ($null -eq $script:Parsed) {
        $lblAvatarInfo.Text = T 'AvatarEmpty'
        $lblAvatarInfo.ForeColor = $script:Theme.Muted
    } elseif ($sum.matched -gt 0) {
        $lblAvatarInfo.Text = T 'AvatarMatched' @($sum.matched, $sum.total)
        $lblAvatarInfo.ForeColor = $script:Theme.SuccessFg
    } else {
        $lblAvatarInfo.Text = T 'AvatarNone' @($sum.total)
        $lblAvatarInfo.ForeColor = $script:Theme.Muted
    }
}

function Refresh-MapWarningAndStatus {
    if ($null -eq $script:Parsed) {
        $mapWarnBanner.Visible = $false
        $mapReadyCard.Visible = $true
        $mapReadyCard.FillColor = $script:Theme.Input
        $mapReadyCard.BorderColor = $script:Theme.Border
        $lblReadyTitle.Text = T 'ReadyIdleTitle'
        $lblReadyTitle.ForeColor = $script:Theme.Text
        $lblReadyDesc.Height = Dpx 44
        $lblReadyDesc.Text = T 'ReadyIdleDesc'
        $lblReadyDesc.ForeColor = $script:Theme.Muted
        $btnReadyWs.Visible = $false
        $btnReadyRefresh.Visible = $false
        return
    }
    $srcMap = if ($script:Parsed.header -and $script:Parsed.header.PSObject.Properties['mapName']) { [string]$script:Parsed.header.mapName } else { '' }
    $netProto = if ($script:Parsed.PSObject.Properties['networkProtocol'] -and $script:Parsed.networkProtocol) { [int]$script:Parsed.networkProtocol } else { 0 }
    $eraInfo = Get-CsgoDemoMapEraInfo $srcMap $netProto
    $effMap = if (-not [string]::IsNullOrWhiteSpace($txtTargetMap.Text)) { $txtTargetMap.Text.Trim() } else { [string]$eraInfo.defaultTarget }
    $ctx = Resolve-Cs2MissingMapActionContext $effMap $srcMap $eraInfo
    $script:CurrentMissingCtx = $ctx

    if ($ctx.exists) {
        $mapWarnBanner.Visible = $false
        $mapReadyCard.Visible = $true
        $mapReadyCard.FillColor = $script:Theme.SuccessBg
        $mapReadyCard.BorderColor = $script:Theme.SuccessBorder
        $lblReadyTitle.Text = T 'ReadyOkTitle' @($ctx.targetShort)
        $lblReadyTitle.ForeColor = $script:Theme.SuccessFg
        $vpkLeaf = if ($ctx.vpkPath) { Split-Path $ctx.vpkPath -Leaf } else { $ctx.targetMap }
        $eraLine = if ($ctx.eraLabel) { $ctx.eraLabel } else { 'CS2 Local Map' }
        $eraShort = ($eraLine -replace '[（(][^）)]+[）)]', '').Trim()
        $lblReadyDesc.Height = Dpx 22
        $lblReadyDesc.Text = T 'ReadyOkDesc' @($vpkLeaf, $eraShort)
        $lblReadyDesc.ForeColor = $script:Theme.Text
        $script:UiToolTip.SetToolTip($lblReadyDesc, "$eraLine · $vpkLeaf")
        $btnReadyWs.Visible = (-not [string]::IsNullOrWhiteSpace($ctx.wsId))
        $btnReadyRefresh.Visible = $true
    } else {
        $lblWarnTitle.Text = T 'WarnTitle' @($ctx.targetShort)
        $lblWarnTitle.ForeColor = $script:Theme.DangerFg
        $lblWarnDesc.Text = if ($ctx.officialExists) { T 'WarnDescOff' } elseif ($ctx.officialMap) { T 'WarnDescNeedWs' @($ctx.officialMap) } else { T 'WarnDescNeed' }
        $lblWarnDesc.ForeColor = $script:Theme.Text
        $btnWarnWs.Text = if ($ctx.isSearchUrl) { T 'GoWsSearch' } else { T 'GoWs' }
        $btnWarnOff.Text = if ($ctx.officialExists) { T 'UseOfficial' @($ctx.officialMap) } elseif ($ctx.officialMap) { T 'NoOfficial' @($ctx.officialMap) } else { T 'NoOfficialAny' }
        $btnWarnOff.Enabled = [bool]$ctx.officialExists
        $mapReadyCard.Visible = $false
        $mapWarnBanner.Visible = $true
    }
}

function Apply-UiTheme {
    $form.BackColor = $script:Theme.Background
    $form.ForeColor = $script:Theme.Text
    $form.FrameBorderColor = $script:Theme.HeaderBorder
    [CSGO2CS2App.WindowGlass]::ApplyFramelessShadow($form.Handle, ($script:ThemeMode -eq 'dark'))

    $header.FillColor = $script:Theme.Header
    $header.BorderColor = $script:Theme.HeaderBorder
    $headerDivider.FillColor = $script:Theme.HeaderBorder
    $headerDivider.BorderColor = $script:Theme.HeaderBorder
    $btnWinMin.Invalidate(); $btnWinMax.Invalidate(); $btnWinClose.Invalidate()
    $footerBar.FillColor = $script:Theme.Header
    $footerBar.BorderColor = $script:Theme.HeaderBorder
    $lblProgDot.FillColor = $script:Theme.SuccessFg; $lblProgDot.BorderColor = $script:Theme.SuccessFg
    $tvBanner.FillColor = $script:Theme.WarnBg
    $tvBanner.BorderColor = $script:Theme.WarnBorder
    $tvAccentBar.FillColor = $script:Theme.WarnDot
    $tvAccentBar.BorderColor = $script:Theme.WarnDot
    $lblTvBanner.ForeColor = $script:Theme.WarnFg

    foreach ($bp in $script:SectionBadgePanels) { $bp.FillColor = $script:Theme.IndigoPillBg; $bp.BorderColor = $script:Theme.IndigoPillBorder }
    foreach ($bl in $script:SectionBadgeLabels) { $bl.ForeColor = $script:Theme.IndigoPillFg }
    foreach ($p in $script:CardPanels) { $p.FillColor = $script:Theme.Card; $p.BorderColor = $script:Theme.Border }
    foreach ($w in $script:InputWrapPanels) { $w.FillColor = $script:Theme.Input; $w.BorderColor = $script:Theme.Border }
    foreach ($tb in $script:ThemedInputs) { $tb.BackColor = $script:Theme.Input; $tb.ForeColor = $script:Theme.Text }
    foreach ($cmb in $script:ThemedComboBoxes) { $cmb.BackColor = $script:Theme.Input; $cmb.ForeColor = $script:Theme.Text; $cmb.Invalidate() }
    foreach ($chk in $script:ThemedCheckBoxes) { $chk.Invalidate() }
    $numClipPre.Invalidate(); $numClipPost.Invalidate()
    foreach ($lbl in $script:PrimaryTextLabels) { $lbl.ForeColor = $script:Theme.Text }
    foreach ($lbl in $script:MutedTextLabels) { $lbl.ForeColor = $script:Theme.Muted }
    foreach ($lbl in $script:AccentStepLabels) { $lbl.ForeColor = $script:Theme.Accent }

    $isDarkNow = ($script:ThemeMode -eq 'dark')
    $roundList.BackColor = $script:Theme.Input; $roundList.ForeColor = $script:Theme.Text; $roundList.ApplyScrollChrome(); $roundList.Invalidate()
    $lblRoundEmpty.BackColor = $script:Theme.Input; $lblRoundEmpty.ForeColor = $script:Theme.Muted
    $gridQueue.BackgroundColor = $script:Theme.Input; $gridQueue.GridColor = $script:Theme.GridLine
    $gridQueue.ColumnHeadersDefaultCellStyle.BackColor = $script:Theme.Header; $gridQueue.ColumnHeadersDefaultCellStyle.ForeColor = $script:Theme.Text
    $gridQueue.DefaultCellStyle.BackColor = $script:Theme.Input; $gridQueue.DefaultCellStyle.ForeColor = $script:Theme.Text
    $gridQueue.DefaultCellStyle.SelectionBackColor = [CSGO2CS2App.ThemePalette]::Selection; $gridQueue.DefaultCellStyle.SelectionForeColor = $script:Theme.Text
    if ($gridQueue.IsHandleCreated) { [CSGO2CS2App.WindowGlass]::ApplyScrollTheme($gridQueue.Handle, $isDarkNow) }
    if ($txtLog.IsHandleCreated) { [CSGO2CS2App.WindowGlass]::ApplyScrollTheme($txtLog.Handle, $isDarkNow) }
    $progTrackFill = if ($isDarkNow) { [Drawing.Color]::FromArgb(24, 34, 52) } else { [Drawing.Color]::FromArgb(226, 232, 240) }
    $progTrackBdr  = if ($isDarkNow) { [Drawing.Color]::FromArgb(44, 58, 86) } else { [Drawing.Color]::FromArgb(203, 213, 225) }
    $progTrack.FillColor = $progTrackFill; $progTrack.BorderColor = $progTrackBdr
    $progFill.FillColor = $script:Theme.Accent; $progFill.BorderColor = $script:Theme.Accent

    $mapWarnBanner.FillColor = $script:Theme.DangerBg
    $mapWarnBanner.BorderColor = $script:Theme.DangerBorder
    $mapWarnAccentBar.FillColor = $script:Theme.DangerDot
    $mapWarnAccentBar.BorderColor = $script:Theme.DangerDot

    $btnTheme.Text = if ($script:ThemeMode -eq 'dark') { T 'ThemeLight' } else { T 'ThemeDark' }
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
    if ($null -eq $script:Parsed) { Update-ConvertButtonLabel; return }

    [void]$cmbPlayer.Items.Add((T 'AllPlayers'))
    $killCountBySid = @{}
    foreach ($k in @($script:Parsed.kills)) {
        $ksid = if ($k -and $k.killer -and $k.killer.steam64Id) { [string]$k.killer.steam64Id } else { '' }
        if ($ksid) { $killCountBySid[$ksid] = [int]$killCountBySid[$ksid] + 1 }
    }
    $sortedPlayers = @($script:Parsed.players | Sort-Object @{ Expression = { -([int]$killCountBySid[[string]$_.steam64Id]) } }, name)
    foreach ($p in $sortedPlayers) {
        $kc = [int]$killCountBySid[[string]$p.steam64Id]
        $side = if ([int]$p.teamNumber -eq 3) { 'CT' } elseif ([int]$p.teamNumber -eq 2) { 'T' } else { '-' }
        $lbl = "$($p.name) [$side] · ${kc} K"
        $script:PlayerMap[$lbl] = $p
        [void]$cmbPlayer.Items.Add($lbl)
    }
    $cmbPlayer.SelectedIndex = 0
}

$script:WeaponDisplayMap = @{
    knife_karambit = 'Karambit'; knife_m9_bayonet = 'M9 Bayonet'; knife_butterfly = 'Butterfly'
    knife_bayonet = 'Bayonet'; knife_talon = 'Talon'; knife_skeleton = 'Skeleton'
    knife_stiletto = 'Stiletto'; knife_ursus = 'Ursus'; knife_flip = 'Flip Knife'
    knife_gut = 'Gut Knife'; knife_falchion = 'Falchion'; knife_bowie = 'Bowie'
    knife_survival_bowie = 'Bowie'; knife_navaja = 'Navaja'; knife_nomad = 'Nomad'
    knife_classic = 'Classic Knife'; knife_css = 'Classic Knife'; knife_t = 'Knife'; knife_ct = 'Knife'; knife = 'Knife'
    m4a1_silencer = 'M4A1-S'; m4a1 = 'M4A4'; ak47 = 'AK-47'; awp = 'AWP'; deagle = 'Deagle'
    usp_silencer = 'USP-S'; glock = 'Glock'; hkp2000 = 'P2000'; p250 = 'P250'
    fiveseven = 'Five-SeveN'; tec9 = 'Tec-9'; cz75a = 'CZ75'; elite = 'Dualies'; revolver = 'R8'
    ssg08 = 'Scout'; scar20 = 'SCAR-20'; g3sg1 = 'G3SG1'; galilar = 'Galil'; famas = 'FAMAS'
    aug = 'AUG'; sg556 = 'SG 553'; mp9 = 'MP9'; mac10 = 'MAC-10'; mp7 = 'MP7'; mp5sd = 'MP5-SD'
    ump45 = 'UMP-45'; p90 = 'P90'; bizon = 'PP-Bizon'; nova = 'Nova'; xm1014 = 'XM1014'
    mag7 = 'MAG-7'; sawedoff = 'Sawed-Off'; m249 = 'M249'; negev = 'Negev'
    hegrenade = 'HE'; inferno = 'Molotov'; molotov = 'Molotov'; incgrenade = 'Molotov'
    flashbang = 'Flash'; smokegrenade = 'Smoke'; decoy = 'Decoy'; taser = 'Zeus'
}

function Format-WeaponDisplayName([string]$Raw) {
    if ([string]::IsNullOrWhiteSpace($Raw)) { return '?' }
    $k = ($Raw.Trim() -replace '^weapon_', '').ToLowerInvariant()
    if ($script:WeaponDisplayMap.ContainsKey($k)) { return $script:WeaponDisplayMap[$k] }
    if ($k -like 'knife*') { return 'Knife' }
    return ($k -replace '_', ' ').ToUpperInvariant()
}

function Get-BestClutchBadge([object[]]$Kills) {
    $all = @($Kills | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace([string]$_.clutch) })
    if ($all.Count -eq 0) { return $null }
    $won = @($all | Where-Object { [bool]$_.clutchWon })
    $pool = if ($won.Count -gt 0) { $won } else { $all }
    $best = $null; $bestN = -1; $bestTick = [int]::MaxValue
    foreach ($kl in $pool) {
        $cStr = ([string]$kl.clutch).Trim()
        $n = 0
        if ($cStr -match '^1v(\d+)$') { $n = [int]$matches[1] }
        $t = if ($null -ne $kl.tick) { [int]$kl.tick } else { [int]::MaxValue }
        if ($n -gt $bestN -or ($n -eq $bestN -and $t -lt $bestTick)) {
            $best = $kl; $bestN = $n; $bestTick = $t
        }
    }
    return $best
}

function Refresh-RoundChecklist {
    $prevCheckedRounds = New-Object 'System.Collections.Generic.HashSet[int]'
    for ($ci = 0; $ci -lt $roundList.Items.Count; $ci++) {
        if ($roundList.GetItemChecked($ci) -and $script:RoundIndexMap.ContainsKey($ci)) {
            [void]$prevCheckedRounds.Add([int]$script:RoundIndexMap[$ci])
        }
    }
    $roundList.Items.Clear()
    $script:RoundIndexMap = @{}
    $script:PlayerKillsByRound = @{}
    if ($null -eq $script:Parsed) {
        $lblRoundEmpty.Visible = $true
        $lblRoundEmpty.BringToFront()
        Update-ConvertButtonLabel
        return
    }

    $selPlayer = if ($cmbPlayer.SelectedIndex -gt 0 -and $script:PlayerMap.ContainsKey([string]$cmbPlayer.SelectedItem)) { $script:PlayerMap[[string]$cmbPlayer.SelectedItem] } else { $null }
    $rSet = New-Object 'System.Collections.Generic.SortedSet[int]'
    foreach ($r in @($script:Parsed.rounds)) { if ($r -and [int]$r.roundNumber -ge 1) { [void]$rSet.Add([int]$r.roundNumber) } }
    $roundObjByNum = @{}
    foreach ($r in @($script:Parsed.rounds)) { if ($r -and [int]$r.roundNumber -ge 1) { $roundObjByNum[[int]$r.roundNumber] = $r } }
    foreach ($k in @($script:Parsed.kills)) {
        if (-not $k) { continue }
        $rn = [int]$k.roundNumber
        if ($rn -ge 1) { [void]$rSet.Add($rn) }
        if ($null -eq $selPlayer -or ([string]$k.killer.steam64Id -eq [string]$selPlayer.steam64Id)) {
            if (-not $script:PlayerKillsByRound.ContainsKey($rn)) { $script:PlayerKillsByRound[$rn] = New-Object System.Collections.ArrayList }
            [void]$script:PlayerKillsByRound[$rn].Add($k)
        }
    }
    $rate = if ($script:Parsed.PSObject.Properties['tickRate'] -and [double]$script:Parsed.tickRate -gt 0) { [double]$script:Parsed.tickRate } else { 128.0 }
    $rFreezeByNum = @{}
    foreach ($rnKey in $roundObjByNum.Keys) { $rFreezeByNum[$rnKey] = [int]$roundObjByNum[$rnKey].freezeEndTick }

    foreach ($rn in $rSet) {
        $row = New-Object CSGO2CS2App.RoundRowItem
        $row.RoundNumber = $rn
        $row.Checked = $prevCheckedRounds.Contains($rn)
        $ks = @(if ($script:PlayerKillsByRound.ContainsKey($rn)) { $script:PlayerKillsByRound[$rn].ToArray() | Sort-Object tick })
        $row.KillCount = $ks.Count
        if ($ks.Count -eq 0) {
            $row.Summary = if ($script:Lang -eq 'en') { 'No recorded kills' } else { '无击杀记录' }
            $row.TooltipText = if ($script:Lang -eq 'en') { "Round $rn — No kills" } else { "第 $rn 回合 — 无击杀" }
        } else {
            if ($ks.Count -ge 5) { $row.HighlightTag = 'ACE'; $row.HighlightLevel = 3 }
            elseif ($ks.Count -eq 4) { $row.HighlightTag = '4K'; $row.HighlightLevel = 2 }
            elseif ($ks.Count -eq 3) { $row.HighlightTag = '3K'; $row.HighlightLevel = 1 }

            $tagList = New-Object System.Collections.Generic.List[string]
            if ($ks | Where-Object { $_.noscope } | Select-Object -First 1) { [void]$tagList.Add((T 'TagNoScope')) }
            if ($ks | Where-Object { $_.attackerinair } | Select-Object -First 1) { [void]$tagList.Add((T 'TagAir')) }
            if ($ks | Where-Object { $_.thrusmoke } | Select-Object -First 1) { [void]$tagList.Add((T 'TagSmoke')) }
            $row.ExtraTags = @($tagList.ToArray())

            $clutchKill = Get-BestClutchBadge $ks
            if ($null -ne $clutchKill) {
                $row.ClutchTag = [string]$clutchKill.clutch
                $row.ClutchWon = [bool]$clutchKill.clutchWon
            }

            $brief = @($ks | Select-Object -First 3 | ForEach-Object {
                $wName = Format-WeaponDisplayName ([string]$_.weapon)
                if ($null -eq $selPlayer) { "$($_.killer.name) ($wName) → $($_.victim.name)" } else { "$wName → $($_.victim.name)" }
            }) -join ' · '
            if ($ks.Count -gt 3) { $brief += ' …' }
            $kWord = if ($script:Lang -eq 'en') { 'K' } else { '杀' }
            $row.Summary = if ([string]::IsNullOrEmpty($row.HighlightTag)) { "$($ks.Count)$kWord · $brief" } else { $brief }

            $fTick = if ($rFreezeByNum.ContainsKey($rn)) { [int]$rFreezeByNum[$rn] } else { [int]$ks[0].tick }
            $tipLines = New-Object System.Collections.Generic.List[string]
            foreach ($kl in $ks) {
                $dtSec = [Math]::Max(0.0, ([int]$kl.tick - $fTick) / $rate)
                $flags = @()
                if ($kl.headshot) { $flags += 'HS' }
                if ($kl.noscope)  { $flags += (T 'TagNoScope') }
                if ($kl.attackerinair) { $flags += (T 'TagAir') }
                if ($kl.thrusmoke) { $flags += (T 'TagSmoke') }
                $fStr = if ($flags.Count -gt 0) { ' · ' + ($flags -join ' ') } else { '' }
                $wTip = Format-WeaponDisplayName ([string]$kl.weapon)
                [void]$tipLines.Add(('{0,5:N1}s  {1} ({2}{3}) → {4}' -f $dtSec, $kl.killer.name, $wTip, $fStr, $kl.victim.name))
            }
            $row.TooltipText = $tipLines -join "`r`n"
        }
        $idx = $roundList.Items.Add($row)
        $script:RoundIndexMap[$idx] = $rn
    }
    $isEmpty = ($roundList.Items.Count -eq 0)
    $lblRoundEmpty.Visible = $isEmpty
    if ($isEmpty) { $lblRoundEmpty.BringToFront() }
    Update-ConvertButtonLabel
}

function Apply-UiLanguage {
    $lblHeaderSub.Text = T 'AppSub'
    $btnToolbox.Text = T 'Toolbox'
    $btnTheme.Text = if ($script:ThemeMode -eq 'dark') { T 'ThemeLight' } else { T 'ThemeDark' }
    $btnLang.Text = T 'LangSwitch'
    $script:UiToolTip.SetToolTip($btnWinMin, $(if ($script:Lang -eq 'en') { 'Minimize' } else { '最小化' }))
    $script:UiToolTip.SetToolTip($btnWinMax, $(if ($script:Lang -eq 'en') { 'Maximize / Restore' } else { '最大化 / 还原' }))
    $script:UiToolTip.SetToolTip($btnWinClose, $(if ($script:Lang -eq 'en') { 'Close' } else { '关闭' }))
    $lblTvBanner.Text = T 'TvBanner'
    $btnCopyPredict.Text = T 'CopyPredict'
    $lblSec01.Text = T 'Sec01'
    $btnBrowseDemo.Text = T 'BrowseDem'
    $btnRecentDemos.Text = T 'Recent'
    $btnParseDemo.Text = T 'ParseDem'
    $lblDropHint.Text = T 'DropHint'
    if ($null -eq $script:Parsed) {
        $lblDemoMeta.Text = T 'MetaEmpty'
    } else {
        $srcM = [string]$script:Parsed.header.mapName
        $np = if ($script:Parsed.PSObject.Properties['networkProtocol']) { [int]$script:Parsed.networkProtocol } else { 0 }
        $yr = Get-CsgoDemoYearEstimate $np
        $yrTag = if ($yr) { " (~$yr)" } else { '' }
        $lblDemoMeta.Text = T 'MetaParsed' @($srcM, $yrTag, $script:Parsed.roundsPlayed, $script:Parsed.players.Count, $script:Parsed.kills.Count)
    }
    $lblSec02.Text = T 'Sec02'
    $lblTargetMapTitle.Text = T 'TargetMapLbl'
    $lblCustomMapTitle.Text = T 'CustomMapLbl'
    $lblSmokeModeTitle.Text = T 'SmokeModeLbl'
    $prevSm = $cmbSmokeMode.SelectedIndex
    $script:SuppressMapEvents = $true
    try {
        $cmbSmokeMode.Items.Clear()
        foreach ($smTxt in @((T 'SmokeOpt0'), (T 'SmokeOpt1'), (T 'SmokeOpt2'))) { [void]$cmbSmokeMode.Items.Add($smTxt) }
        $cmbSmokeMode.SelectedIndex = [Math]::Max(0, [Math]::Min(2, $prevSm))
    } finally { $script:SuppressMapEvents = $false }
    $btnReadyWs.Text = T 'OpenWs'
    $btnReadyRefresh.Text = T 'RefreshMaps'
    $btnWarnRefresh.Text = T 'RefreshShort'

    $lblSec03.Text = T 'Sec03'
    $btnAvatars.Text = T 'AvatarsBtn'
    $lblOutDirTitle.Text = T 'OutDirLbl'
    $btnPickOutDir.Text = T 'ChangeBtn'
    $btnOpenOutDir.Text = T 'OpenBtn'
    $chkFastRecord.Text = T 'ChkFastRecord'
    $chkOverwrite.Text = T 'ChkOverwrite'
    $chkFetchAvatars.Text = T 'ChkFetchAvatars'

    $lblSec04.Text = T 'Sec04'
    $btnTabRounds.Text = T 'TabRounds'
    $btnTabQueue.Text = T 'TabQueue' @($script:ExportQueue.Count)
    $lblFilterPlayer.Text = T 'FilterPlayer'
    $btnPickHl.Text = T 'PickHl'
    $btnPickAll.Text = T 'PickAll'
    $btnPickNone.Text = T 'PickNone'
    $lblRoundEmpty.Text = T 'RoundEmpty'
    $chkClipOnly.Text = T 'ChkClipOnly'
    $lblClipPre.Text = T 'ClipPre'
    $lblClipPost.Text = T 'ClipPost'
    $script:UiToolTip.SetToolTip($chkClipOnly, (T 'ClipTip'))
    $btnAddQueue.Text = T 'AddQueue'
    $lblQueueTip.Text = T 'QueueTip'
    $btnQRemove.Text = T 'QRemove'
    $btnQClear.Text = T 'QClear'
    $gridQueue.Columns['demo'].HeaderText   = T 'QColDemo'
    $gridQueue.Columns['round'].HeaderText  = T 'QColRound'
    $gridQueue.Columns['map'].HeaderText    = T 'QColMap'
    $gridQueue.Columns['mode'].HeaderText   = T 'QColMode'
    $gridQueue.Columns['out'].HeaderText    = T 'QColOut'
    $gridQueue.Columns['status'].HeaderText = T 'QColStatus'
    $lblLogTitle.Text = T 'LogTitle'
    $btnCopyLog.Text = T 'CopyLog'
    $btnClearLog.Text = T 'ClearLog'
    $btnToggleLog.Text = if ($script:LogDrawerOpen) { T 'ToggleLogHide' } else { T 'ToggleLogShow' }
    if (-not $script:IsConverting) { $lblProgress.Text = T 'ProgReady' }

    if ($null -ne $script:Parsed) {
        $prevPSel = $cmbPlayer.SelectedIndex
        Populate-PlayerAndRoundLists
        if ($prevPSel -ge 0 -and $prevPSel -lt $cmbPlayer.Items.Count) { $cmbPlayer.SelectedIndex = $prevPSel }
        Refresh-RoundChecklist
    }
    Refresh-QueueGrid
    Update-EnvStatusButton
    Refresh-AvatarSummaryLabel
    Refresh-MapWarningAndStatus
    Update-ConvertButtonLabel
    Sync-VersionUpdateBadge $script:LatestReleaseInfo
}

function Invoke-ParseSelectedDemo([string]$DemoPath) {
    if ([string]::IsNullOrWhiteSpace($DemoPath) -or -not (Test-Path -LiteralPath $DemoPath -PathType Leaf)) {
        [System.Windows.Forms.MessageBox]::Show('请选择一个存在的 CS:GO .dem 文件。', 'File Not Found') | Out-Null
        return
    }
    $btnParseDemo.Enabled = $false; $btnBrowseDemo.Enabled = $false
    $lblProgress.Text = if ($script:Lang -eq 'en') { 'Parsing CS:GO Demo…' } else { '正在解析 CS:GO Demo…' }
    Set-ProgressBar 25
    $tmpJson = Join-Path ([IO.Path]::GetTempPath()) ('csgo2cs2_parse_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.json')
    try {
        Add-Log "Parsing: $(Split-Path $DemoPath -Leaf)"
        $parserJs = Resolve-JsScript 'parse-csgo-demo'
        [void](Invoke-Node @($parserJs, $DemoPath, $tmpJson) 120)
        Set-ProgressBar 80
        $script:Parsed = [IO.File]::ReadAllText($tmpJson, [Text.Encoding]::UTF8) | ConvertFrom-Json
        Add-RecentDemo $DemoPath
        $srcMap = [string]$script:Parsed.header.mapName
        $netProto = if ($script:Parsed.PSObject.Properties['networkProtocol']) { [int]$script:Parsed.networkProtocol } else { 0 }
        $yr = Get-CsgoDemoYearEstimate $netProto
        $yrTag = if ($yr) { " (~$yr)" } else { '' }
        $lblDemoMeta.Text = T 'MetaParsed' @($srcMap, $yrTag, $script:Parsed.roundsPlayed, $script:Parsed.players.Count, $script:Parsed.kills.Count)
        Populate-PlayerAndRoundLists
        Refresh-RoundChecklist
        Sync-TargetMapSelector
        Refresh-AvatarSummaryLabel
        Add-Log "Parsed: $srcMap$yrTag, $($script:Parsed.roundsPlayed) rounds / $($script:Parsed.kills.Count) kills."
        $lblProgress.Text = if ($script:Lang -eq 'en') { 'Parsed. Select rounds to export.' } else { '解析完成，请勾选要转换导出的回合。' }
        Set-ProgressBar 0
    } catch {
        $script:Parsed = $null
        Add-Log "Parse failed: $($_.Exception.Message)"
        $lblProgress.Text = 'Parse failed'
        Set-ProgressBar 0
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Parse Error', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    } finally {
        Remove-Item -LiteralPath $tmpJson -Force -ErrorAction SilentlyContinue
        $btnParseDemo.Enabled = $true; $btnBrowseDemo.Enabled = $true
        Update-ConvertButtonLabel
    }
}

function Add-SelectedRoundsToQueue {
    if ($null -eq $script:Parsed) { return 0 }
    $sourceDemoPath = if (-not [string]::IsNullOrWhiteSpace($txtDemo.Text) -and (Test-Path -LiteralPath $txtDemo.Text -PathType Leaf)) { (Resolve-Path -LiteralPath $txtDemo.Text).Path } else { [string]$script:Parsed.demoName }
    $demoName = [IO.Path]::GetFileNameWithoutExtension($sourceDemoPath)
    $srcMap = if ($script:Parsed.header -and $script:Parsed.header.PSObject.Properties['mapName']) { [string]$script:Parsed.header.mapName } else { '' }
    $netProto = if ($script:Parsed.PSObject.Properties['networkProtocol']) { [int]$script:Parsed.networkProtocol } else { 0 }
    $eraInfo = Get-CsgoDemoMapEraInfo $srcMap $netProto
    $effMap = if (-not [string]::IsNullOrWhiteSpace($txtTargetMap.Text)) { $txtTargetMap.Text.Trim() } else { [string]$eraInfo.defaultTarget }
    $outDir = if (-not [string]::IsNullOrWhiteSpace($txtOutputDir.Text)) { $txtOutputDir.Text.Trim() } else { Join-Path $script:Root 'output' }
    $smokeModes = @('smart', 'csgo18', 'cs2native')
    $smokeMode = $smokeModes[[math]::Max(0, [math]::Min(2, $cmbSmokeMode.SelectedIndex))]
    $selPlayer = if ($cmbPlayer.SelectedIndex -gt 0 -and $script:PlayerMap.ContainsKey([string]$cmbPlayer.SelectedItem)) { $script:PlayerMap[[string]$cmbPlayer.SelectedItem] } else { $null }
    $pName = if ($null -ne $selPlayer) { [string]$selPlayer.name } else { 'all' }

    $added = 0
    for ($i = 0; $i -lt $roundList.Items.Count; $i++) {
        if (-not $roundList.GetItemChecked($i)) { continue }
        $rn = [int]$script:RoundIndexMap[$i]
        $kc = if ($script:PlayerKillsByRound.ContainsKey($rn)) { $script:PlayerKillsByRound[$rn].Count } else { 0 }
        $clipInfo = if ($chkClipOnly.Checked) { Compute-HighlightClipTicks $script:Parsed $rn $selPlayer ([int]$numClipPre.Value) ([int]$numClipPost.Value) } else { $null }
        $cStart = if ($null -ne $clipInfo) { [int]$clipInfo.clipStartTick } else { 0 }
        $cEnd   = if ($null -ne $clipInfo) { [int]$clipInfo.clipEndTick } else { 0 }
        $isClip = ($cStart -gt 0 -or $cEnd -gt 0)
        $paths = Get-OutputPaths $sourceDemoPath $rn $outDir $effMap $pName $kc $isClip

        $dup = $false
        foreach ($q in $script:ExportQueue) {
            if ($q.outputDemoPath -eq $paths.outputDemoPath -and $q.clipStartTick -eq $cStart -and $q.clipEndTick -eq $cEnd -and $q.targetMap -eq $effMap) {
                $dup = $true; break
            }
        }
        if ($dup) { continue }
        $rObj = if ($script:Parsed -and $script:Parsed.PSObject.Properties['rounds']) { @($script:Parsed.rounds | Where-Object { $null -ne $_ -and [int]$_.roundNumber -eq $rn } | Select-Object -First 1) } else { @() }
        $rFreeze = if ($rObj.Count -gt 0 -and $rObj[0].PSObject.Properties['freezeEndTick'] -and $rObj[0].freezeEndTick) { [int]$rObj[0].freezeEndTick } else { 0 }
        $rEnd = if ($rObj.Count -gt 0 -and $rObj[0].PSObject.Properties['endTick'] -and $rObj[0].endTick) { [int]$rObj[0].endTick } else { 0 }
        $rScoreCt = if ($rObj.Count -gt 0 -and $rObj[0].PSObject.Properties['scoreCt']) { [int]$rObj[0].scoreCt } else { 0 }
        $rScoreT  = if ($rObj.Count -gt 0 -and $rObj[0].PSObject.Properties['scoreT'])  { [int]$rObj[0].scoreT }  else { 0 }
        $rTickRate = if ($script:Parsed -and $script:Parsed.PSObject.Properties['tickRate'] -and [double]$script:Parsed.tickRate -gt 0) { [double]$script:Parsed.tickRate } else { 0 }
        [void]$script:ExportQueue.Add([pscustomobject]@{
            demoPath           = $sourceDemoPath
            demoName           = $demoName
            round              = $rn
            playerName         = $pName
            killCount          = $kc
            targetMap          = $effMap
            sourceMap          = $srcMap
            netProto           = $netProto
            eraKey             = [string]$eraInfo.eraKey
            smokeMode          = $smokeMode
            clipStartTick      = $cStart
            clipEndTick        = $cEnd
            isClipped          = $isClip
            roundFreezeEndTick = $rFreeze
            roundEndTick       = $rEnd
            srcTickRate        = $rTickRate
            scoreCt            = $rScoreCt
            scoreT             = $rScoreT
            outputDir          = $outDir
            outputDemoPath     = $paths.outputDemoPath
            dtrPath            = $paths.dtrPath
            directorPath       = $paths.directorPath
            fetchAvatars       = [bool]$chkFetchAvatars.Checked
            status             = 'pending'
        })
        $added++
    }
    Refresh-QueueGrid
    return $added
}

function Set-ConvertUiBusy([bool]$Busy) {
    $script:IsConverting = $Busy
    $btnBrowseDemo.Enabled = -not $Busy; $btnParseDemo.Enabled = -not $Busy; $btnRecentDemos.Enabled = -not $Busy
    $btnAvatars.Enabled = -not $Busy; $btnCs2Path.Enabled = -not $Busy; $btnEnvSetup.Enabled = -not $Busy
    $btnToolbox.Enabled = -not $Busy; $btnLang.Enabled = -not $Busy
    $cmbTargetMap.Enabled = -not $Busy; $txtTargetMap.Enabled = -not $Busy; $cmbSmokeMode.Enabled = -not $Busy
    $cmbPlayer.Enabled = -not $Busy; $btnPickHl.Enabled = -not $Busy; $btnPickAll.Enabled = -not $Busy; $btnPickNone.Enabled = -not $Busy
    $roundList.Enabled = -not $Busy; $chkClipOnly.Enabled = -not $Busy; $chkFastRecord.Enabled = -not $Busy
    $btnTabRounds.Enabled = -not $Busy; $btnTabQueue.Enabled = -not $Busy
    $btnQRemove.Enabled = -not $Busy; $btnQClear.Enabled = -not $Busy
    Update-ClipInputsEnabled
    if ($Busy) {
        $btnAddQueue.Enabled = $false
        $btnConvert.Primary = $false
        $btnConvert.DangerHover = $true
        $btnConvert.StatusTone = 2
        $btnConvert.Text = T 'BtnConvertStop'
        $btnConvert.Enabled = $true
    } else {
        $btnConvert.StatusTone = 0
        $btnConvert.DangerHover = $false
        $btnConvert.Primary = $true
        Update-ConvertButtonLabel
    }
}

function Ensure-EnvironmentReadyForConvert {
    $envSt = Get-Cs2ReplayEnvironmentStatus
    if ($envSt.allReady) { return $true }
    $ans = [System.Windows.Forms.MessageBox]::Show("CS2 跨引擎插件环境缺少：$($envSt.missingComponents -join '、')。`r`n是否立即自动下载并编译安装？", '准备 CS2 环境', [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Question)
    if ($ans -ne [Windows.Forms.DialogResult]::Yes) { return $false }
    if ($envSt.cs2Running) { [System.Windows.Forms.MessageBox]::Show('检测到 cs2.exe 正在运行，请先关闭 CS2 后再安装环境。', 'CS2 Running') | Out-Null; return $false }
    Set-ConvertUiBusy $true
    Set-ProgressBar 15
    try {
        $lblProgress.Text = 'Installing Metamod + CounterStrikeSharp + DemoTracer…'
        $r1 = Invoke-Cs2ReplayEnvAction 'install' @{} 300 { param($ln, $isErr) if ($ln) { Add-Log "[环境] $ln" } }
        if ($r1.exitCode -ne 0) { throw "插件安装失败（退出码 $($r1.exitCode)）" }
        Set-ProgressBar 55
        $lblProgress.Text = 'Building CsgoHighlightDirector…'
        $r2 = Invoke-Cs2ReplayEnvAction 'build-director' @{} 180 { param($ln, $isErr) if ($ln) { Add-Log "[编译] $ln" } }
        if ($r2.exitCode -ne 0) { throw "导演插件编译失败（退出码 $($r2.exitCode)）" }
        Update-EnvStatusButton
        Set-ProgressBar 0
        return $true
    } catch {
        Add-Log "安装环境失败：$($_.Exception.Message)"
        Set-ProgressBar 0
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '环境安装失败') | Out-Null
        return $false
    } finally {
        Set-ConvertUiBusy $false
    }
}

function Invoke-ConvertAndExport {
    if ($script:IsConverting) {
        $script:CancelRequested = $true
        $btnConvert.Enabled = $false
        $btnConvert.Text = T 'BtnConvertStopping'
        Add-Log 'Cancellation requested, stopping process and restoring gameinfo.gi…'
        return
    }

    $jobsToRun = New-Object System.Collections.ArrayList
    if ($script:RightTab -eq 'queue') {
        foreach ($q in $script:ExportQueue) {
            $q.status = 'pending'
            [void]$jobsToRun.Add($q)
        }
        if ($jobsToRun.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show((T 'BtnConvertQEmpty'), 'Queue Empty') | Out-Null; return
        }
        Refresh-QueueGrid
    } else {
        if ($null -eq $script:Parsed) {
            [System.Windows.Forms.MessageBox]::Show((T 'MetaEmpty'), 'No Demo') | Out-Null; return
        }
        $srcMap = if ($script:Parsed.header -and $script:Parsed.header.PSObject.Properties['mapName']) { [string]$script:Parsed.header.mapName } else { '' }
        $netProto = if ($script:Parsed.PSObject.Properties['networkProtocol']) { [int]$script:Parsed.networkProtocol } else { 0 }
        $eraInfo = Get-CsgoDemoMapEraInfo $srcMap $netProto
        $effMap = if (-not [string]::IsNullOrWhiteSpace($txtTargetMap.Text)) { $txtTargetMap.Text.Trim() } else { [string]$eraInfo.defaultTarget }
        $outDir = if (-not [string]::IsNullOrWhiteSpace($txtOutputDir.Text)) { $txtOutputDir.Text.Trim() } else { Join-Path $script:Root 'output' }
        $smokeModes = @('smart', 'csgo18', 'cs2native')
        $smokeMode = $smokeModes[[math]::Max(0, [math]::Min(2, $cmbSmokeMode.SelectedIndex))]
        $sourceDemoPath = if (-not [string]::IsNullOrWhiteSpace($txtDemo.Text) -and (Test-Path -LiteralPath $txtDemo.Text -PathType Leaf)) { (Resolve-Path -LiteralPath $txtDemo.Text).Path } else { '' }
        if ([string]::IsNullOrWhiteSpace($sourceDemoPath)) { [System.Windows.Forms.MessageBox]::Show((T 'MetaEmpty'), 'No Demo') | Out-Null; return }
        $demoName = [IO.Path]::GetFileNameWithoutExtension($sourceDemoPath)
        $selPlayer = if ($cmbPlayer.SelectedIndex -gt 0 -and $script:PlayerMap.ContainsKey([string]$cmbPlayer.SelectedItem)) { $script:PlayerMap[[string]$cmbPlayer.SelectedItem] } else { $null }
        $pName = if ($null -ne $selPlayer) { [string]$selPlayer.name } else { 'all' }

        for ($i = 0; $i -lt $roundList.Items.Count; $i++) {
            if (-not $roundList.GetItemChecked($i)) { continue }
            $rn = [int]$script:RoundIndexMap[$i]
            $kc = if ($script:PlayerKillsByRound.ContainsKey($rn)) { $script:PlayerKillsByRound[$rn].Count } else { 0 }
            $clipInfo = if ($chkClipOnly.Checked) { Compute-HighlightClipTicks $script:Parsed $rn $selPlayer ([int]$numClipPre.Value) ([int]$numClipPost.Value) } else { $null }
            $cStart = if ($null -ne $clipInfo) { [int]$clipInfo.clipStartTick } else { 0 }
            $cEnd   = if ($null -ne $clipInfo) { [int]$clipInfo.clipEndTick } else { 0 }
            $isClip = ($cStart -gt 0 -or $cEnd -gt 0)
            $paths = Get-OutputPaths $sourceDemoPath $rn $outDir $effMap $pName $kc $isClip
            $rObj = if ($script:Parsed -and $script:Parsed.PSObject.Properties['rounds']) { @($script:Parsed.rounds | Where-Object { $null -ne $_ -and [int]$_.roundNumber -eq $rn } | Select-Object -First 1) } else { @() }
            $rFreeze = if ($rObj.Count -gt 0 -and $rObj[0].PSObject.Properties['freezeEndTick'] -and $rObj[0].freezeEndTick) { [int]$rObj[0].freezeEndTick } else { 0 }
            $rEnd = if ($rObj.Count -gt 0 -and $rObj[0].PSObject.Properties['endTick'] -and $rObj[0].endTick) { [int]$rObj[0].endTick } else { 0 }
            $rScoreCt = if ($rObj.Count -gt 0 -and $rObj[0].PSObject.Properties['scoreCt']) { [int]$rObj[0].scoreCt } else { 0 }
            $rScoreT  = if ($rObj.Count -gt 0 -and $rObj[0].PSObject.Properties['scoreT'])  { [int]$rObj[0].scoreT }  else { 0 }
            $rTickRate = if ($script:Parsed -and $script:Parsed.PSObject.Properties['tickRate'] -and [double]$script:Parsed.tickRate -gt 0) { [double]$script:Parsed.tickRate } else { 0 }
            [void]$jobsToRun.Add([pscustomobject]@{
                demoPath           = $sourceDemoPath
                demoName           = $demoName
                round              = $rn
                playerName         = $pName
                killCount          = $kc
                targetMap          = $effMap
                sourceMap          = $srcMap
                netProto           = $netProto
                eraKey             = [string]$eraInfo.eraKey
                smokeMode          = $smokeMode
                clipStartTick      = $cStart
                clipEndTick        = $cEnd
                isClipped          = $isClip
                roundFreezeEndTick = $rFreeze
                roundEndTick       = $rEnd
                srcTickRate        = $rTickRate
                scoreCt            = $rScoreCt
                scoreT             = $rScoreT
                outputDir          = $outDir
                outputDemoPath     = $paths.outputDemoPath
                dtrPath            = $paths.dtrPath
                directorPath       = $paths.directorPath
                fetchAvatars       = [bool]$chkFetchAvatars.Checked
                status             = 'pending'
            })
        }
        if ($jobsToRun.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show((T 'BtnConvertNeed'), 'No Rounds') | Out-Null; return
        }
        Save-SavedMapProfile $script:CurrentEraKey $effMap $cmbSmokeMode.SelectedIndex
    }

    # Check map availability for all unique target maps
    $checkedMaps = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($j in $jobsToRun) {
        $mk = "$($j.targetMap)|$($j.sourceMap)"
        if (-not $checkedMaps.Add($mk)) { continue }
        $eInf = Get-CsgoDemoMapEraInfo $j.sourceMap $j.netProto
        $missCtx = Resolve-Cs2MissingMapActionContext $j.targetMap $j.sourceMap $eInf
        if (-not [string]::IsNullOrWhiteSpace($j.targetMap) -and -not $missCtx.exists) {
            $wRes = Show-Cs2MissingMapWarningDialog $missCtx $form
            if ($wRes.action -eq 'official' -and $missCtx.officialExists) {
                $newMap = [string]$missCtx.officialMap
                foreach ($jj in $jobsToRun) { if ($jj.targetMap -eq $j.targetMap -and $jj.sourceMap -eq $j.sourceMap) { $jj.targetMap = $newMap } }
                if ($script:RightTab -eq 'rounds') { $txtTargetMap.Text = $newMap; Refresh-MapWarningAndStatus }
                else { Refresh-QueueGrid }
            } else { return }
        }
    }

    if (-not (Ensure-EnvironmentReadyForConvert)) { return }

    if (Get-Process -Name 'cs2' -ErrorAction SilentlyContinue | Select-Object -First 1) {
        $closeAns = [System.Windows.Forms.MessageBox]::Show('导出 CS2 Demo 需要启动独占的 CS2 Dedicated CSTV 进程，是否立即关闭当前正在运行的 CS2？', 'Close CS2', [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Question)
        if ($closeAns -ne [Windows.Forms.DialogResult]::Yes) { return }
        foreach ($rem in @(Get-Process -Name 'cs2' -ErrorAction SilentlyContinue)) { Stop-Process -Id $rem.Id -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Milliseconds 800
    }

    Save-AppSettings
    $cs2Root = Get-Cs2InstallRootDirectory
    $cs2MapsDir = Join-Path $cs2Root 'game\csgo\maps'
    $exporterJs = Resolve-JsScript 'export-csgo-to-dtr'

    $producedDemos = New-Object 'System.Collections.Generic.List[string]'
    $phase2Jobs = New-Object System.Collections.ArrayList
    $batchSpecPath = ''
    $wasCancelled = $false
    $script:CancelRequested = $false
    $lastOutDir = [string]$jobsToRun[0].outputDir
    Set-ConvertUiBusy $true
    Set-ProgressBar 8

    try {
        # Phase 1: Export DTR + Director JSON for all items
        for ($i = 0; $i -lt $jobsToRun.Count; $i++) {
            $j = $jobsToRun[$i]
            New-Item -ItemType Directory -Force -Path $j.outputDir | Out-Null
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $j.dtrPath) | Out-Null
            $lastOutDir = [string]$j.outputDir

            if ((-not $chkOverwrite.Checked) -and (Test-Path -LiteralPath $j.outputDemoPath -PathType Leaf) -and (Get-Item -LiteralPath $j.outputDemoPath).Length -gt 102400) {
                Add-Log "R$($j.round): reusing existing $($j.outputDemoPath)"
                $j.status = 'done'
                [void]$producedDemos.Add($j.outputDemoPath)
                continue
            }

            $pct1 = [int][Math]::Round(10 + 35 * ($i / [double][Math]::Max(1, $jobsToRun.Count)))
            Set-ProgressBar $pct1
            $clipNote = if ($j.isClipped) { " [clip $($j.clipStartTick)..$($j.clipEndTick)]" } else { '' }
            $lblProgress.Text = T 'Phase1Prog' @($j.demoName, $j.round, ($i + 1), $jobsToRun.Count, $clipNote)
            Add-Log "Phase 1/2: $($j.demoName) R$($j.round) -> $($j.targetMap) (smoke=$($j.smokeMode))$clipNote"
            $avatarsDir = Get-Cs2AvatarsDirectory $j.demoPath
            $exArgs = @(
                $exporterJs, '--demo', $j.demoPath, '--round', "$($j.round)", '--out', $j.dtrPath, '--director', $j.directorPath,
                '--target-map', $j.targetMap, '--cs2-root', $cs2Root, '--cs2-maps-dir', $cs2MapsDir,
                '--avatars-dir', $avatarsDir, '--smoke-mode', $j.smokeMode, '--verify'
            )
            if ($j.clipStartTick -gt 0) { $exArgs += @('--clip-start-tick', "$($j.clipStartTick)") }
            if ($j.clipEndTick -gt 0)   { $exArgs += @('--clip-end-tick', "$($j.clipEndTick)") }
            if ($j.fetchAvatars)        { $exArgs += '--fetch-steam-avatars' }
            if ($j.PSObject.Properties['roundFreezeEndTick'] -and [int]$j.roundFreezeEndTick -gt 0 -and
                $j.PSObject.Properties['roundEndTick'] -and [int]$j.roundEndTick -ge [int]$j.roundFreezeEndTick) {
                $exArgs += @('--round-freeze-end-tick', "$($j.roundFreezeEndTick)", '--round-end-tick', "$($j.roundEndTick)")
                if ($j.PSObject.Properties['srcTickRate'] -and [double]$j.srcTickRate -gt 0) {
                    $exArgs += @('--src-tick-rate', ([double]$j.srcTickRate).ToString('0.###', [Globalization.CultureInfo]::InvariantCulture))
                }
                if (-not [string]::IsNullOrWhiteSpace([string]$j.sourceMap)) {
                    $exArgs += @('--source-map', [string]$j.sourceMap)
                }
                if ($j.PSObject.Properties['scoreCt']) { $exArgs += @('--score-ct', "$([int]$j.scoreCt)") }
                if ($j.PSObject.Properties['scoreT'])  { $exArgs += @('--score-t', "$([int]$j.scoreT)") }
            }
            [void](Invoke-Node $exArgs 240 { param($ln, $isErr) if ($ln -match '^\[|error|warn') { Add-Log "[Export R$($j.round)] $ln" } })
            [void]$phase2Jobs.Add($j)
        }
        if ($script:RightTab -eq 'queue') { Refresh-QueueGrid }

        $useFastRec = [bool]$chkFastRecord.Checked
        $recTsStr = if ($useFastRec) { '4' } else { '1' }
        $probeTsStr = if ($useFastRec) { '8' } else { '1' }

        # Phase 2: Group by targetMap to reuse CS2 Dedicated across queued demos
        $mapGroups = @($phase2Jobs.ToArray() | Group-Object targetMap)
        for ($gi = 0; $gi -lt $mapGroups.Count; $gi++) {
            $grp = $mapGroups[$gi]
            $grpMap = [string]$grp.Name
            $grpItems = @($grp.Group)
            $basePct = [int][Math]::Round(48 + 46 * ($gi / [double][Math]::Max(1, $mapGroups.Count)))
            Set-ProgressBar $basePct

            if ($grpItems.Count -eq 1) {
                $job = $grpItems[0]
                $lblProgress.Text = T 'Phase2Prog' @($job.demoName, $job.round, $grpMap)
                Add-Log "Phase 2/2: Recording R$($job.round) ($grpMap, ${recTsStr}x) -> $($job.outputDemoPath)"
                $recRes = Invoke-Cs2ReplayEnvAction 'record-demo' @{
                    DtrPath = $job.dtrPath; DirectorPath = $job.directorPath; OutputDemo = $job.outputDemoPath
                    Round = $job.round; Map = $grpMap; RecordTimescale = $recTsStr; ProbeTimescale = $probeTsStr
                } 360 {
                    param($ln, $isErr)
                    if ($ln -match '^\[CSD|\[DTR|GROUND_BAKE|RECORDED_CS2_DEMO=|gameinfo\.gi:|Starting CS2|Error|Exception') { Add-Log "[CS2 R$($job.round)] $ln" }
                    if ($ln -match '^\[CSD PROBE') { Set-ProgressBar ([Math]::Min(96, $basePct + 12)); $lblProgress.Text = if ($script:Lang -eq 'en') { "Phase 2/2: Probing CS2 ground-Z ($grpMap)…" } else { "第 2/2 阶段：采样 CS2 地面高度 ($grpMap)…" } }
                    elseif ($ln -match '^\[CSD START\]') { Set-ProgressBar ([Math]::Min(96, $basePct + 24)); $lblProgress.Text = if ($script:Lang -eq 'en') { "Phase 2/2: Recording R$($job.round) (${recTsStr}x)…" } else { "第 2/2 阶段：正在录制 R$($job.round) (${recTsStr}x)…" } }
                }
                if ($recRes.exitCode -ne 0 -or -not (Test-Path -LiteralPath $job.outputDemoPath -PathType Leaf)) {
                    $job.status = 'failed'
                    $tail = (@($recRes.errorLines) + @($recRes.outputLines) | Select-Object -Last 6) -join ' | '
                    throw "CS2 Dedicated failed on R$($job.round) (exit $($recRes.exitCode)): $tail"
                }
                $job.status = 'done'
                [void]$producedDemos.Add($job.outputDemoPath)
            } else {
                $batchSpecPath = Join-Path (Join-Path $script:Root 'tools\cs2-replay-cache\replays') ('batch_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.json')
                $specObjs = @($grpItems | ForEach-Object { @{ round = $_.round; dtrPath = $_.dtrPath; directorPath = $_.directorPath; outputDemo = $_.outputDemoPath } })
                [IO.File]::WriteAllText($batchSpecPath, ($specObjs | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding($false)))
                $lblProgress.Text = T 'Phase2Batch' @($grpItems.Count, $grpMap)
                Add-Log "Phase 2/2: CS2 Dedicated batch ($($grpItems.Count) items, map=$grpMap, ${recTsStr}x)…"
                $recRes = Invoke-Cs2ReplayEnvAction 'record-batch' @{ BatchSpecPath = $batchSpecPath; Map = $grpMap; RecordTimescale = $recTsStr; ProbeTimescale = $probeTsStr } (180 + 180 * $grpItems.Count) {
                    param($ln, $isErr)
                    if ($ln -match '^\[CSD|\[DTR|GROUND_BAKE|Batch \(|RECORDED_CS2_DEMO=|gameinfo\.gi:|Error|Exception') { Add-Log "[CS2 Batch] $ln" }
                    if ($ln -match '^Batch \((\d+)/(\d+)\): recording round (\d+)') {
                        $bCur = [int]$matches[1]; $bTot = [Math]::Max(1, [int]$matches[2])
                        Set-ProgressBar ([int][Math]::Round($basePct + (94 - $basePct) * (($bCur - 1) / [double]$bTot)))
                        $lblProgress.Text = if ($script:Lang -eq 'en') { "Phase 2/2: Batch $($matches[1])/$($matches[2]) (R$($matches[3]))…" } else { "第 2/2 阶段：批量 $($matches[1])/$($matches[2]) (R$($matches[3]))…" }
                    }
                }
                Remove-Item -LiteralPath $batchSpecPath -Force -ErrorAction SilentlyContinue; $batchSpecPath = ''
                if ($recRes.exitCode -ne 0) {
                    foreach ($giItem in $grpItems) { $giItem.status = 'failed' }
                    $tail = (@($recRes.errorLines) + @($recRes.outputLines) | Select-Object -Last 6) -join ' | '
                    throw "CS2 Dedicated batch failed ($grpMap, exit $($recRes.exitCode)): $tail"
                }
                foreach ($giItem in $grpItems) {
                    if (-not (Test-Path -LiteralPath $giItem.outputDemoPath -PathType Leaf)) {
                        $giItem.status = 'failed'
                        throw "Missing output demo: $($giItem.outputDemoPath)"
                    }
                    $giItem.status = 'done'
                    [void]$producedDemos.Add($giItem.outputDemoPath)
                }
            }
            if ($script:RightTab -eq 'queue') { Refresh-QueueGrid }
        }
    } catch [System.OperationCanceledException] {
        $wasCancelled = $true; Add-Log $_.Exception.Message
        foreach ($rem in @(Get-Process -Name 'cs2' -ErrorAction SilentlyContinue)) { Stop-Process -Id $rem.Id -Force -ErrorAction SilentlyContinue }
    } catch {
        $errMsg = $_.Exception.Message
        if ($errMsg -match 'exited early|NetCon readiness|Director load failed|dtr_bots|DemoTracer error') {
            $errMsg += "`r`n`r`n" + $(if ($script:Lang -eq 'en') {
                "Tip: If CS2 recently updated, click 'Plugins Ready' -> 'Check & Update Plugins Online' to update Metamod/CounterStrikeSharp."
            } else {
                '提示：如遇 CS2 刚刚大更新，请点击顶部「插件管理」→「在线检查并更新插件」以适配新版本偏移量。'
            })
        }
        Add-Log "Export failed: $errMsg"
        [System.Windows.Forms.MessageBox]::Show($errMsg, 'Export Failed', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Error) | Out-Null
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
        $lblProgress.Text = T 'ProgDone' @($producedDemos.Count)
        Add-Log "✓ Done ($($producedDemos.Count) file(s)). Remember: run cl_demo_predict 0 before watching/recording."
        [void](Show-ExportCompleteDialog $producedDemos.ToArray() $lastOutDir $form)
    } elseif ($wasCancelled) {
        Set-ProgressBar 0
        $lblProgress.Text = T 'ProgCancelled'
    } else {
        Set-ProgressBar 0
        $lblProgress.Text = T 'ProgIncomplete'
    }
}

function Ensure-NodeAndDependenciesReady {
    $resolved = Resolve-NodeExePath
    $nodeOk = $false
    try {
        $pInfo = New-Object System.Diagnostics.ProcessStartInfo
        $pInfo.FileName = $resolved; $pInfo.Arguments = '-v'; $pInfo.UseShellExecute = $false; $pInfo.CreateNoWindow = $true; $pInfo.RedirectStandardOutput = $true
        $pr = [System.Diagnostics.Process]::Start($pInfo)
        $pr.WaitForExit(3000) | Out-Null
        if ($pr.ExitCode -eq 0) { $nodeOk = $true }
    } catch {}
    if (-not $nodeOk) {
        $ans = [System.Windows.Forms.MessageBox]::Show(
            $(if ($script:Lang -eq 'en') { "Node.js (node.exe) was not found. Install Node.js LTS to parse/export demos.`r`nOpen https://nodejs.org/ now?" } else { "未检测到 Node.js (node.exe)，无法解析和转换 Demo。`r`n是否打开 https://nodejs.org/ 下载安装 Node.js LTS？" }),
            'Node.js Required', [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Warning)
        if ($ans -eq [Windows.Forms.DialogResult]::Yes) { try { Start-Process 'https://nodejs.org/' } catch {} }
        return
    }
    $bundleParse = Join-Path $script:Root 'dist\parse-csgo-demo.bundle.js'
    $bundleExp   = Join-Path $script:Root 'dist\export-csgo-to-dtr.bundle.js'
    $demofilePkg = Join-Path $script:Root 'node_modules\demofile\package.json'
    if ((-not (Test-Path -LiteralPath $bundleParse -PathType Leaf) -or -not (Test-Path -LiteralPath $bundleExp -PathType Leaf)) -and
        -not (Test-Path -LiteralPath $demofilePkg -PathType Leaf)) {
        $ans = [System.Windows.Forms.MessageBox]::Show(
            $(if ($script:Lang -eq 'en') { "Runtime bundles (dist/) and node_modules/demofile are missing.`r`nRun 'npm install --omit=dev' automatically now?" } else { "未找到独立运行包 (dist/) 且尚未安装 demofile 依赖。`r`n是否立即自动执行 npm install --omit=dev 安装依赖？" }),
            'Install Dependencies', [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Question)
        if ($ans -eq [Windows.Forms.DialogResult]::Yes) {
            try {
                Add-Log 'Running npm install --omit=dev…'
                [void](Invoke-ProcessStreaming 'npm.cmd' @('install', '--omit=dev') 180 { param($ln, $e) if ($ln) { Add-Log "[npm] $ln" } })
                Add-Log '✓ demofile dependency installed.'
            } catch {
                [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'npm install failed') | Out-Null
            }
        }
    }
}

function Test-StartupGameInfoGuard {
    $st = Get-Cs2ReplayEnvironmentStatus
    if (-not $st.gameInfoEnabled) { return }
    $ans = [System.Windows.Forms.MessageBox]::Show((T 'VacGuardPrompt'), 'VAC Safety Guard', [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Warning)
    if ($ans -eq [Windows.Forms.DialogResult]::Yes) {
        if ($st.cs2Running) {
            [System.Windows.Forms.MessageBox]::Show('检测到 cs2.exe 正在运行，请先关闭 CS2 再恢复。', 'CS2 Running') | Out-Null
            return
        }
        try {
            [void](Invoke-Cs2ReplayEnvAction 'disable' @{} 30)
            Refresh-VacBadge
            Add-Log '✓ Startup guard restored gameinfo.gi to VAC-safe state.'
        } catch {
            [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Restore Failed') | Out-Null
        }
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
    $btnCopyPredict.Text = T 'CopiedPredict'
    $btnCopyPredict.StatusTone = 1
    if (-not $ValidateUi) { $script:CopyPredictTimer.Stop(); $script:CopyPredictTimer.Start() }
})
$txtDemo.Add_TextChanged({ $script:UiToolTip.SetToolTip($txtDemo, $txtDemo.Text) })
$txtOutputDir.Add_TextChanged({ $script:UiToolTip.SetToolTip($txtOutputDir, $txtOutputDir.Text) })
$btnBrowseDemo.Add_Click({
    $ofd = New-Object Windows.Forms.OpenFileDialog; $ofd.Filter = 'CS:GO Demo (*.dem)|*.dem|All Files|*.*'
    if ($ofd.ShowDialog($form) -eq [Windows.Forms.DialogResult]::OK) { $txtDemo.Text = $ofd.FileName; Invoke-ParseSelectedDemo $ofd.FileName }
})
$btnRecentDemos.Add_Click({
    $recentMenu.Items.Clear()
    $validRec = @($script:Settings.recentDemos | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    if ($validRec.Count -eq 0) {
        $emptyIt = $recentMenu.Items.Add((T 'RecentEmpty'))
        $emptyIt.Enabled = $false
    } else {
        foreach ($rp in $validRec) {
            $mi = $recentMenu.Items.Add($rp)
            $capPath = [string]$rp
            $mi.Add_Click({ $txtDemo.Text = $capPath; Invoke-ParseSelectedDemo $capPath }.GetNewClosure())
        }
        [void]$recentMenu.Items.Add((New-Object Windows.Forms.ToolStripSeparator))
        $clrIt = $recentMenu.Items.Add((T 'RecentClear'))
        $clrIt.Add_Click({ $script:Settings.recentDemos = @(); Save-AppSettings })
    }
    $recentMenu.Show($btnRecentDemos, (New-Object Drawing.Point(0, $btnRecentDemos.Height)))
})
$lblRoundEmpty.Add_Click({ if (-not $ValidateUi) { $btnBrowseDemo.PerformClick() } })
$btnParseDemo.Add_Click({ Invoke-ParseSelectedDemo $txtDemo.Text })
$cmbPlayer.Add_SelectedIndexChanged({ Refresh-RoundChecklist })
$roundList.Add_CheckChanged({ Update-ConvertButtonLabel })
$roundList.Add_MouseMove({
    $idx = $roundList.IndexFromPoint($_.Location)
    if ($idx -ne $script:LastRoundTipIndex) {
        $script:LastRoundTipIndex = $idx
        $tip = if ($idx -ge 0 -and $idx -lt $roundList.Items.Count) { [string]$roundList.Items[$idx].TooltipText } else { '' }
        $script:UiToolTip.SetToolTip($roundList, $tip)
    }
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

$chkFastRecord.Add_CheckedChanged({ Save-AppSettings })
$chkClipOnly.Add_CheckedChanged({ Update-ClipInputsEnabled; Save-AppSettings })
$numClipPre.Add_ValueChanged({ Save-AppSettings })
$numClipPost.Add_ValueChanged({ Save-AppSettings })

$btnTabRounds.Add_Click({ Switch-RightPanelTab 'rounds' })
$btnTabQueue.Add_Click({ Switch-RightPanelTab 'queue' })
$btnAddQueue.Add_Click({
    $added = Add-SelectedRoundsToQueue
    if ($added -gt 0) { Add-Log "Queued $added item(s) (total=$($script:ExportQueue.Count))." }
})
$btnQRemove.Add_Click({
    if ($gridQueue.SelectedRows.Count -eq 0) { return }
    $toRemove = @($gridQueue.SelectedRows | ForEach-Object { $_.Tag })
    foreach ($tr in $toRemove) { $script:ExportQueue.Remove($tr) }
    Refresh-QueueGrid
})
$btnQClear.Add_Click({ $script:ExportQueue.Clear(); Refresh-QueueGrid })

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
        [System.Windows.Forms.MessageBox]::Show('检测到 cs2.exe 正在运行，请先关闭 CS2 再恢复 VAC 安全状态。', 'CS2 Running') | Out-Null
        return
    }
    try {
        [void](Invoke-Cs2ReplayEnvAction 'disable' @{} 30)
        Refresh-VacBadge
        Add-Log 'Restored gameinfo.gi to VAC-safe state.'
    } catch {
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Restore Failed') | Out-Null
    }
})

$btnAvatars.Add_Click({
    if ($null -eq $script:Parsed) { [System.Windows.Forms.MessageBox]::Show('Please parse a CS:GO Demo first.', 'Notice') | Out-Null; return }
    Show-AvatarManagerDialog $form
    Refresh-AvatarSummaryLabel
})
$btnPickOutDir.Add_Click({
    $fbd = New-Object Windows.Forms.FolderBrowserDialog
    if (-not [string]::IsNullOrWhiteSpace($txtOutputDir.Text) -and (Test-Path -LiteralPath $txtOutputDir.Text)) { $fbd.SelectedPath = $txtOutputDir.Text }
    if ($fbd.ShowDialog($form) -eq [Windows.Forms.DialogResult]::OK) { $txtOutputDir.Text = $fbd.SelectedPath; Save-AppSettings }
})
$btnOpenOutDir.Add_Click({
    $d = if ($txtOutputDir.Text.Trim()) { $txtOutputDir.Text.Trim() } else { Join-Path $script:Root 'output' }
    New-Item -ItemType Directory -Force -Path $d | Out-Null
    if (-not $ValidateUi) { Start-Process explorer.exe $d }
})
$btnCs2Path.Add_Click({
    $ofd = New-Object Windows.Forms.OpenFileDialog; $ofd.Filter = 'cs2.exe|cs2.exe|All Files|*.*'
    if ($ofd.ShowDialog($form) -eq [Windows.Forms.DialogResult]::OK) {
        $script:Settings.cs2ExePath = $ofd.FileName; Save-AppSettings
        Update-EnvStatusButton; if ($script:Parsed) { Sync-TargetMapSelector }
        Add-Log "CS2 Path set: $($ofd.FileName)"
    }
})
$btnEnvSetup.Add_Click({
    $choice = Show-PluginManagerDialog $form
    if ($choice -eq 'cancel') { return }
    $st = Get-Cs2ReplayEnvironmentStatus
    if ($st.cs2Running) { [System.Windows.Forms.MessageBox]::Show('Detected cs2.exe running. Close CS2 before modifying plugins.', 'CS2 Running') | Out-Null; return }
    if ($choice -eq 'vac') {
        try { [void](Invoke-Cs2ReplayEnvAction 'disable' @{} 30); Update-EnvStatusButton; Add-Log 'Restored VAC-safe gameinfo.gi.' }
        catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Failed') | Out-Null }
        return
    }
    Set-ConvertUiBusy $true
    Set-ProgressBar 15
    try {
        if ($choice -eq 'latest') {
            $lblProgress.Text = 'Checking & updating Metamod + CounterStrikeSharp + DemoTracer online…'
            $rUpd = Invoke-Cs2ReplayEnvAction 'update-plugins' @{} 360 { param($ln, $e) if ($ln) { Add-Log "[Update] $ln" } }
            if ($rUpd.exitCode -ne 0) { throw "Plugin update failed (exit $($rUpd.exitCode))" }
        } else {
            $lblProgress.Text = 'Verifying/installing CS2 plugins…'
            $r1 = Invoke-Cs2ReplayEnvAction 'install' @{} 300 { param($ln, $e) if ($ln) { Add-Log "[Env] $ln" } }
            if ($r1.exitCode -ne 0) { throw "Install failed (exit $($r1.exitCode))" }
            Set-ProgressBar 65
            $r2 = Invoke-Cs2ReplayEnvAction 'build-director' @{} 180 { param($ln, $e) if ($ln) { Add-Log "[Build] $ln" } }
            if ($r2.exitCode -ne 0) { throw "Build failed (exit $($r2.exitCode))" }
        }
        Update-EnvStatusButton; Set-ProgressBar 0; $lblProgress.Text = 'CS2 plugins ready'
        [System.Windows.Forms.MessageBox]::Show('CS2 plugin environment ready!', 'Done') | Out-Null
    } catch {
        Add-Log "Plugin operation failed: $($_.Exception.Message)"
        Set-ProgressBar 0
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Failed') | Out-Null
    } finally { Set-ConvertUiBusy $false }
})
$btnVersionUpdate.Add_Click({
    Show-AppUpdateDialog $form $script:LatestReleaseInfo
})
$btnToolbox.Add_Click({
    [void](Show-ToolboxDialog $form)
    Refresh-MapWarningAndStatus
})
$btnTheme.Add_Click({
    $script:ThemeMode = if ($script:ThemeMode -eq 'dark') { 'light' } else { 'dark' }
    $script:Theme = Get-UiTheme $script:ThemeMode
    Sync-Palette
    Apply-UiTheme
    Save-AppSettings
})
$btnLang.Add_Click({
    $script:Lang = if ($script:Lang -eq 'zh') { 'en' } else { 'zh' }
    Apply-UiLanguage
    Save-AppSettings
})
$btnToggleLog.Add_Click({ Set-LogDrawerOpen (-not $script:LogDrawerOpen) })
$btnCollapseLog.Add_Click({ Set-LogDrawerOpen $false })
$btnCopyLog.Add_Click({
    if (-not $ValidateUi -and -not [string]::IsNullOrWhiteSpace($txtLog.Text)) {
        try { [Windows.Forms.Clipboard]::SetText($txtLog.Text) } catch {}
    }
    $btnCopyLog.Text = T 'CopiedLog'
})
$btnClearLog.Add_Click({ $txtLog.Clear() })
$btnConvert.Add_Click({ Invoke-ConvertAndExport })

Update-ClipInputsEnabled
Update-EnvStatusButton
Refresh-MapWarningAndStatus
Update-RightCardLayout
Update-ConvertButtonLabel
$initSt = Get-Cs2ReplayEnvironmentStatus
$cs2LogHint = if (-not [string]::IsNullOrWhiteSpace($initSt.cs2ExePath)) { "CS2 detected: $($initSt.cs2ExePath)" } else { 'cs2.exe not auto-detected' }
Add-Log "Ready v$($script:AppVersion) · $cs2LogHint"
Add-Log 'Tip: Run cl_demo_predict 0 in CS2 console to disable TrueView before watching converted demos.'

# ---- Self-Validation Suite (--validate-ui) ----
if ($ValidateUi) {
    $script:ValidateOkMsg = ''
    $script:ValidateFailErr = $null
    $form.Add_Shown({
        try {
            if (-not [string]::IsNullOrWhiteSpace($SnapshotTheme) -and ($SnapshotTheme -in @('light', 'dark'))) {
                $script:ThemeMode = $SnapshotTheme
                $script:Theme = Get-UiTheme $script:ThemeMode
                Sync-Palette
                Apply-UiTheme
            }
            Update-RightCardLayout
            [CSGO2CS2App.WindowGlass]::ApplyFramelessShadow($form.Handle, ($script:ThemeMode -eq 'dark'))

            # 0. Verify Icon, PNG Logo, Version Title, Unified Titlebar, JS Bundles, DPI Controls, Live Theme & Bilingual Toggles
            if ($null -eq $form.Icon) { throw 'Custom application icon failed to load.' }
            if ($null -eq $script:AppLogoImage) { throw 'PNG app logo failed to load.' }
            if (-not ($form -is [CSGO2CS2App.ModernForm])) { throw 'Main form must use ModernForm.' }
            if (-not $header.IsTitleBar -or -not $btnWinMin.Visible -or -not $btnWinMax.Visible -or -not $btnWinClose.Visible) { throw 'Unified caption buttons or titlebar missing.' }
            if ($form.Text -notmatch '^CSGO2CS2\s+v' -or $form.Text -notmatch [regex]::Escape($script:AppVersion)) { throw "Window title brand/version mismatch: $($form.Text)" }
            if ($lblHeaderTitle.Text -ne 'CSGO2CS2') { throw "Header title brand mismatch: $($lblHeaderTitle.Text)" }
            if ($btnVersionUpdate.Text -notmatch [regex]::Escape($script:AppVersion)) { throw "Version pill mismatch: $($btnVersionUpdate.Text)" }
            if (($btnVersionUpdate.Right + (Dpx 12)) -ge $btnCs2Path.Left -or $btnLang.Right -ge $btnWinMin.Left) {
                throw "Header overlap detected: verR=$($btnVersionUpdate.Right) cs2L=$($btnCs2Path.Left) langR=$($btnLang.Right) minL=$($btnWinMin.Left)"
            }
            if ($cmbTargetMap.Height -lt (Dpx 28) -or $cmbPlayer.Height -lt (Dpx 28)) { throw "ComboBox height too small: map=$($cmbTargetMap.Height) player=$($cmbPlayer.Height)" }
            $bParse = Resolve-JsScript 'parse-csgo-demo'
            $bExp   = Resolve-JsScript 'export-csgo-to-dtr'
            if (-not (Test-Path -LiteralPath $bParse) -or -not (Test-Path -LiteralPath $bExp)) { throw 'Resolved JS scripts missing.' }
            if (-not $mapReadyCard.Visible -or $mapWarnBanner.Visible) { throw 'Initial Map Ready Card visibility mismatch.' }
            if (-not $lblRoundEmpty.Visible) { throw 'Round checklist empty overlay must be visible initially.' }
            if ($logDrawerPanel.Visible) { throw 'Log drawer must be collapsed initially.' }

            # Verify collapsible log drawer toggle
            $btnToggleLog.PerformClick()
            if (-not $logDrawerPanel.Visible) { throw 'Log drawer failed to open.' }
            $btnToggleLog.PerformClick()
            if ($logDrawerPanel.Visible) { throw 'Log drawer failed to close.' }

            # Verify CompactStepper bounds
            $origPre = $numClipPre.Value
            $numClipPre.Value = 999
            if ($numClipPre.Value -ne $numClipPre.Maximum) { throw "CompactStepper clamp failed: $($numClipPre.Value)" }
            $numClipPre.Value = $origPre

            $origTheme = $script:ThemeMode
            $btnTheme.PerformClick()
            if ($script:ThemeMode -eq $origTheme) { throw 'Live theme toggle failed.' }
            $btnTheme.PerformClick()
            if ($script:ThemeMode -ne $origTheme) { throw 'Live theme restore failed.' }

            $origLang = $script:Lang
            $btnLang.PerformClick()
            if ($script:Lang -eq $origLang) { throw 'Live language toggle failed.' }
            $btnLang.PerformClick()
            if ($script:Lang -ne $origLang) { throw 'Live language restore failed.' }

            # 1. Verify TrueView reminder
            if ($lblTvBanner.Text -notmatch 'cl_demo_predict 0' -or -not $tvBanner.Visible) {
                throw 'TrueView cl_demo_predict 0 reminder banner missing.'
            }
            $btnCopyPredict.PerformClick()
            if (-not ($btnCopyPredict.StatusTone -eq 1)) { throw 'Copy cl_demo_predict 0 button did not respond.' }
            $btnCopyPredict.Text = T 'CopyPredict'; $btnCopyPredict.StatusTone = 0

            # 2. Verify Year-Matched Era Catalog & Output Template
            $eCache = Get-CsgoDemoMapEraInfo 'de_cache' 13541
            $eDust  = Get-CsgoDemoMapEraInfo 'de_dust2' 13551
            if ($eCache.defaultTarget -ne 'workshop:3328271311' -or $eDust.defaultTarget -ne 'workshop:3152330869') {
                throw "Year era check failed: cache=$($eCache.defaultTarget) dust=$($eDust.defaultTarget)"
            }
            $fmtOut = Format-ExportDemoFileName '{player}_{map}_R{round}_{kills}K{clip}' 'C:\x\navi.dem' 22 'de_nuke' 's1mple' 4 $true
            if ($fmtOut -ne 's1mple_de_nuke_R22_4K_clip.dem') { throw "Naming template format mismatch: $fmtOut" }

            # 3. Verify Missing-Map Dialog & Avatar/Toolbox/Plugin Dialogs + Capture Clean Snapshot Option
            if (-not [string]::IsNullOrWhiteSpace($UiSnapshotPath) -and -not [string]::IsNullOrWhiteSpace($SnapshotDemoPath) -and (Test-Path -LiteralPath $SnapshotDemoPath -PathType Leaf)) {
                $txtDemo.Text = $SnapshotDemoPath
                Invoke-ParseSelectedDemo $SnapshotDemoPath
                if (-not [string]::IsNullOrWhiteSpace($SnapshotPlayer)) {
                    for ($pi = 0; $pi -lt $cmbPlayer.Items.Count; $pi++) {
                        if ([string]$cmbPlayer.Items[$pi] -match [regex]::Escape($SnapshotPlayer)) {
                            $cmbPlayer.SelectedIndex = $pi
                            break
                        }
                    }
                }
                Refresh-RoundChecklist
                $targetIdx = -1
                for ($ri = 0; $ri -lt $roundList.Items.Count; $ri++) {
                    if ($roundList.Items[$ri].RoundNumber -eq 22) { $targetIdx = $ri; break }
                }
                if ($targetIdx -lt 0 -and $roundList.Items.Count -gt 0) { $targetIdx = $roundList.Items.Count - 1 }
                if ($targetIdx -ge 0) {
                    $roundList.SetItemChecked($targetIdx, $true)
                    $roundList.TopIndex = [Math]::Max(0, $targetIdx - 4)
                    $roundList.SelectedIndex = $targetIdx
                }
                Update-RightCardLayout
                $form.PerformLayout()
                $form.Invalidate($true)
                $form.Update()
                $form.Refresh()
                [Windows.Forms.Application]::DoEvents()
                Start-Sleep -Milliseconds 150
                [Windows.Forms.Application]::DoEvents()
                $bmpSnap = New-Object Drawing.Bitmap($form.Width, $form.Height)
                try {
                    [CSGO2CS2App.WindowGlass]::CaptureWindow($form.Handle, $bmpSnap)
                    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $UiSnapshotPath) | Out-Null
                    $bmpSnap.Save($UiSnapshotPath, [Drawing.Imaging.ImageFormat]::Png)
                } finally {
                    $bmpSnap.Dispose()
                    $form.Hide()
                }
                $script:ValidateOkMsg = "UI snapshot saved: $UiSnapshotPath (theme=$($script:ThemeMode), rounds=$($roundList.Items.Count))"
                return
            }

            $mCtxDust = Resolve-Cs2MissingMapActionContext 'workshop:999999999' 'de_dust2' $eDust
            $rWs = Show-Cs2MissingMapWarningDialog $mCtxDust $form { param($d,$h,$b,$bW,$bO,$bC) $bW.PerformClick() }
            if ($rWs.action -ne 'workshop') { throw 'Show-Cs2MissingMapWarningDialog workshop click failed.' }

            # 4. Verify Pure .NET GDI+ Avatar Pipeline
            $tmpSrc = Join-Path ([IO.Path]::GetTempPath()) ('cs2av_val_src_' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.png')
            $tmpDst = Join-Path ([IO.Path]::GetTempPath()) ('cs2av_val_dst_' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.png')
            try {
                $bmp = New-Object Drawing.Bitmap(128, 128, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
                $g = [Drawing.Graphics]::FromImage($bmp)
                try { $g.Clear([Drawing.Color]::Transparent); $br = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(255, 255, 200, 0)); try { $g.FillRectangle($br, 24, 24, 80, 80) } finally { $br.Dispose() } } finally { $g.Dispose() }
                $bmp.Save($tmpSrc, [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
                [void](Convert-ImageToCs2AvatarPng $tmpSrc $tmpDst 'auto')
                $info = Get-Item -LiteralPath $tmpDst
                if ($info.Length -le 8 -or $info.Length -gt 16384) { throw "Avatar PNG size invalid: $($info.Length)" }
                $bY = New-Object Drawing.Bitmap($tmpDst)
                try {
                    $cY = $bY.GetPixel(0, 0)
                    if ($cY.R -gt 5 -or $cY.G -gt 5 -or $cY.B -gt 5) { throw "Expected black corner for yellow logo, got RGB=$($cY.R),$($cY.G),$($cY.B)" }
                } finally { $bY.Dispose() }

                $blk = New-Object Drawing.Bitmap(128, 128, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
                $gB = [Drawing.Graphics]::FromImage($blk)
                try { $gB.Clear([Drawing.Color]::Transparent); $brB = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(255, 12, 12, 12)); try { $gB.FillRectangle($brB, 24, 24, 80, 80) } finally { $brB.Dispose() } } finally { $gB.Dispose() }
                $blk.Save($tmpSrc, [Drawing.Imaging.ImageFormat]::Png); $blk.Dispose()

                [void](Convert-ImageToCs2AvatarPng $tmpSrc $tmpDst 'auto')
                $bA = New-Object Drawing.Bitmap($tmpDst)
                try {
                    $cA = $bA.GetPixel(0, 0); $mA = $bA.GetPixel(32, 32)
                    if ($cA.R -lt 235 -or $cA.G -lt 238 -or $cA.B -lt 240 -or $mA.R -gt 40) { throw "Dark logo auto soft_white check failed." }
                } finally { $bA.Dispose() }

                [void](Convert-ImageToCs2AvatarPng $tmpSrc $tmpDst 'dark_invert')
                $bI = New-Object Drawing.Bitmap($tmpDst)
                try {
                    $cI = $bI.GetPixel(0, 0); $mI = $bI.GetPixel(32, 32)
                    if ($cI.R -gt 5 -or $mI.R -lt 220) { throw "Dark logo dark_invert check failed." }
                } finally { $bI.Dispose() }

                $sp = New-Object Drawing.Bitmap(128, 128, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
                $gS = [Drawing.Graphics]::FromImage($sp)
                try {
                    $gS.Clear([Drawing.Color]::Transparent)
                    $br1 = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(255, 10, 10, 10))
                    $br2 = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(255, 245, 245, 245))
                    try { $gS.FillRectangle($br1, 24, 24, 40, 80); $gS.FillRectangle($br2, 64, 24, 40, 80) } finally { $br1.Dispose(); $br2.Dispose() }
                } finally { $gS.Dispose() }
                $sp.Save($tmpSrc, [Drawing.Imaging.ImageFormat]::Png); $sp.Dispose()

                [void](Convert-ImageToCs2AvatarPng $tmpSrc $tmpDst 'auto')
                $bSp = New-Object Drawing.Bitmap($tmpDst)
                try {
                    $cSp = $bSp.GetPixel(0, 0)
                    if ($cSp.R -lt 90 -or $cSp.R -gt 135 -or $cSp.B -lt 105) { throw "Split black+white gray check failed." }
                } finally { $bSp.Dispose() }
            } finally { Remove-Item -LiteralPath $tmpSrc, $tmpDst -Force -ErrorAction SilentlyContinue }

            # 5. Verify Custom RoundChecklistBox (ACE + 1v4 clutch + pretty weapons), Clip Calc, Queue Workflow, Dialogs & Streaming
            $p1 = [pscustomobject]@{ id='76561198034202275'; name='s1mple'; steam64Id='76561198034202275'; teamNumber=3 }
            $p2 = [pscustomobject]@{ id='76561198000000002'; name='Enemy';  steam64Id='76561198000000002'; teamNumber=2 }
            $script:Parsed = [pscustomobject]@{
                game='csgo'; demoName='mock_cache_2016'; networkProtocol=13541; roundsPlayed=22; tickRate=128
                header=[pscustomobject]@{ mapName='de_nonexistent_map_test' }
                players=@($p1, $p2)
                kills=@(
                    [pscustomobject]@{ tick=1200; roundNumber=14; killer=$p1; victim=$p2; weapon='awp'; noscope=$true; attackerinair=$true },
                    [pscustomobject]@{ tick=1400; roundNumber=14; killer=$p1; victim=$p2; weapon='awp'; thrusmoke=$true },
                    [pscustomobject]@{ tick=1600; roundNumber=14; killer=$p1; victim=$p2; weapon='awp' },
                    [pscustomobject]@{ tick=1800; roundNumber=14; killer=$p1; victim=$p2; weapon='awp' },
                    [pscustomobject]@{ tick=2000; roundNumber=14; killer=$p1; victim=$p2; weapon='awp' },
                    [pscustomobject]@{ tick=4100; roundNumber=22; killer=$p1; victim=$p2; weapon='knife_karambit'; clutch='1v4'; clutchWon=$true },
                    [pscustomobject]@{ tick=4250; roundNumber=22; killer=$p1; victim=$p2; weapon='awp'; clutch='1v3'; clutchWon=$true },
                    [pscustomobject]@{ tick=4400; roundNumber=22; killer=$p1; victim=$p2; weapon='awp'; clutch='1v2'; clutchWon=$true },
                    [pscustomobject]@{ tick=4600; roundNumber=22; killer=$p1; victim=$p2; weapon='awp'; clutch='1v1'; clutchWon=$true }
                )
                rounds=@(
                    [pscustomobject]@{ roundNumber=14; startTick=500; freezeEndTick=700; endTick=3200 },
                    [pscustomobject]@{ roundNumber=22; startTick=3800; freezeEndTick=3950; endTick=5200 }
                )
            }
            Populate-PlayerAndRoundLists; Refresh-RoundChecklist; Sync-TargetMapSelector; Refresh-AvatarSummaryLabel
            if (-not $mapWarnBanner.Visible -or $mapReadyCard.Visible) { throw 'Inline missing-map banner/ready-card mutual exclusion failed.' }
            if ($lblRoundEmpty.Visible) { throw 'Round empty overlay must hide when rounds are loaded.' }
            if ($roundList.Items.Count -ne 2 -or $roundList.Items[0].HighlightTag -ne 'ACE') { throw 'RoundChecklistBox ACE badge check failed.' }
            $r22Item = $roundList.Items[1]
            if ($r22Item.HighlightTag -ne '4K' -or $r22Item.ClutchTag -ne '1v4' -or (-not $r22Item.ClutchWon) -or ($r22Item.Summary -notmatch 'Karambit') -or ($r22Item.Summary -match 'knife_karambit')) {
                throw "Clutch 1v4 or pretty weapon check failed: hl=$($r22Item.HighlightTag) clutch=$($r22Item.ClutchTag) won=$($r22Item.ClutchWon) sum=$($r22Item.Summary)"
            }

            $clipRes = Compute-HighlightClipTicks $script:Parsed 14 $p1 3 2
            if ($null -eq $clipRes -or $clipRes.clipStartTick -le 700 -or $clipRes.clipEndTick -ge 3200) { throw 'Compute-HighlightClipTicks range check failed.' }

            $btnPickAll.PerformClick()
            if ($roundList.GetCheckedCount() -ne 2 -or ($btnConvert.Text -notmatch '2')) { throw 'Round checklist select-all or count check failed.' }

            $btnAddQueue.PerformClick()
            if ($script:ExportQueue.Count -ne 2) { throw 'Add-to-Queue check failed.' }
            $btnTabQueue.PerformClick()
            if ($script:RightTab -ne 'queue' -or $gridQueue.Rows.Count -ne 2) { throw 'Queue tab switch/grid check failed.' }
            $btnQClear.PerformClick()
            if ($script:ExportQueue.Count -ne 0) { throw 'Clear queue failed.' }
            $btnTabRounds.PerformClick()

            Show-AvatarManagerDialog $form {
                param($d,$gAv,$bCls)
                if ($gAv.Rows.Count -ne 2 -or $gAv.Columns[0].Name -ne 'preview' -or -not $gAv.AllowDrop) { throw 'Avatar manager thumbnail/drop check failed.' }
                $bCls.PerformClick()
            }
            Show-ToolboxDialog $form {
                param($d,$bC,$bN,$bCa,$bCl,$gC,$tT)
                if ($gC.Rows.Count -lt 10) { throw 'Toolbox catalog rows missing.' }
                $bN.PerformClick(); $bCa.PerformClick(); $bC.PerformClick(); $bCl.PerformClick()
            }
            $plugAct = Show-PluginManagerDialog $form { param($d,$bL,$bLat,$bCl) $bCl.PerformClick() }
            if ($plugAct -ne 'cancel') { throw 'Plugin manager cancel check failed.' }

            $cpCmd = Show-ExportCompleteDialog @('C:\mock\csgo2cs2_r14.dem') 'C:\mock' $form {
                param($d,$lblTv,$bCp,$bOk,$bPlay)
                if ($lblTv.Text -notmatch 'TrueView' -or $null -eq $bPlay) { throw 'Export complete dialog missing Play CS2 or TrueView warning.' }
                $bPlay.PerformClick(); $bCp.PerformClick(); $bOk.PerformClick()
            }
            if ($cpCmd -notmatch 'cl_demo_predict 0') { throw "Export complete copy cmd mismatch: $cpCmd" }

            $streamLines = New-Object 'System.Collections.Generic.List[string]'
            $sRes = Invoke-ProcessStreaming 'cmd.exe' @('/c', 'echo STREAM_OK_1&echo STREAM_OK_2') 15 { param($ln, $isErr) [void]$streamLines.Add($ln) }
            if ($sRes.exitCode -ne 0 -or $streamLines.Count -lt 2) { throw "Live streaming check failed: count=$($streamLines.Count)" }

            # 6. Verify Online Updater SemVer, Asset Picker, Mock Dialog & Cache-Preserving Stage Copy
            if ((Compare-AppSemVer '1.1.5' '1.1.4') -le 0 -or (Compare-AppSemVer 'v1.2.0' '1.1.9') -le 0 -or (Compare-AppSemVer '1.1.5' 'v1.1.5') -ne 0 -or (Compare-AppSemVer '1.1.4' '1.1.5') -ge 0) {
                throw 'Compare-AppSemVer failed assertion.'
            }
            $mockRawRel = [pscustomobject]@{
                tag_name = 'v9.9.9'
                name = 'CSGO2CS2 v9.9.9'
                body = "Mock update notes line 1`nMock update notes line 2"
                published_at = '2027-01-01T08:00:00Z'
                html_url = "https://github.com/$($script:GitHubRepo)/releases/tag/v9.9.9"
                assets = @(
                    [pscustomobject]@{ name = 'source.zip'; browser_download_url = 'https://example.com/src.zip'; size = 100 },
                    [pscustomobject]@{ name = 'CSGO2CS2-Demo-Converter-v9.9.9-win64.zip'; browser_download_url = 'https://example.com/win64.zip'; size = 1234567 }
                )
            }
            $pickedAsset = Select-ReleaseZipAsset $mockRawRel
            if ($null -eq $pickedAsset -or $pickedAsset.name -ne 'CSGO2CS2-Demo-Converter-v9.9.9-win64.zip') {
                throw "Select-ReleaseZipAsset mismatch: $($pickedAsset.name)"
            }
            $mockParsedRel = Convert-ReleaseResponseToInfo ([pscustomobject]@{ ok = $true; json = ($mockRawRel | ConvertTo-Json -Depth 4); error = '' })
            if (-not $mockParsedRel.ok -or -not $mockParsedRel.hasUpdate -or $mockParsedRel.asset.name -ne 'CSGO2CS2-Demo-Converter-v9.9.9-win64.zip') {
                throw 'Convert-ReleaseResponseToInfo mismatch.'
            }
            Show-AppUpdateDialog $form $mockParsedRel {
                param($d,$lblSt,$lblSub,$txtN,$bUp,$bRe,$bCl)
                if (-not $bUp.Enabled -or ($txtN.Text -notmatch 'Mock update notes') -or ($lblSub.Text -notmatch 'v9\.9\.9')) {
                    throw "Show-AppUpdateDialog check failed: en=$($bUp.Enabled) sub=$($lblSub.Text)"
                }
                $bCl.PerformClick()
            }
            $updSandbox = Join-Path ([IO.Path]::GetTempPath()) ('csgo2cs2_updsb_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
            try {
                $sbStage = Join-Path $updSandbox 'stage\inner'
                $sbInst  = Join-Path $updSandbox 'install'
                New-Item -ItemType Directory -Force -Path (Join-Path $sbStage 'assets'), (Join-Path $sbInst 'assets'), (Join-Path $sbInst 'tools\cs2-replay-cache') | Out-Null
                [IO.File]::WriteAllText((Join-Path $sbStage 'CSGO2CS2.exe'), 'NEW_EXE')
                [IO.File]::WriteAllText((Join-Path $sbStage 'CSGO2CS2.ps1'), 'NEW_PS1')
                [IO.File]::WriteAllText((Join-Path $sbStage 'assets\csgo2cs2-icon.png'), 'NEW_ICON')
                [IO.File]::WriteAllText((Join-Path $sbInst 'CSGO2CS2.exe'), 'OLD_EXE')
                [IO.File]::WriteAllText((Join-Path $sbInst 'CSGO2CS2.ps1'), 'OLD_PS1')
                [IO.File]::WriteAllText((Join-Path $sbInst 'settings.json'), 'KEEP_SETTINGS')
                [IO.File]::WriteAllText((Join-Path $sbInst 'tools\cs2-replay-cache\sentinel.txt'), 'KEEP_CACHE')
                $nCopied = Copy-StagedUpdateFiles (Join-Path $updSandbox 'stage') $sbInst
                if ($nCopied -lt 3 -or ([IO.File]::ReadAllText((Join-Path $sbInst 'CSGO2CS2.ps1')) -ne 'NEW_PS1') -or ([IO.File]::ReadAllText((Join-Path $sbInst 'settings.json')) -ne 'KEEP_SETTINGS') -or ([IO.File]::ReadAllText((Join-Path $sbInst 'tools\cs2-replay-cache\sentinel.txt')) -ne 'KEEP_CACHE')) {
                    throw 'Copy-StagedUpdateFiles sandbox verification failed.'
                }
            } finally {
                Remove-Item -LiteralPath $updSandbox -Recurse -Force -ErrorAction SilentlyContinue
            }

            $script:ValidateOkMsg = "UI validation OK v$($script:AppVersion): rounds=$($roundList.Items.Count) r14=$($roundList.Items[0].HighlightTag) r22=$($r22Item.HighlightTag)+$($r22Item.ClutchTag) bundle=$(Split-Path $bParse -Leaf) stream=$($streamLines.Count)"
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
    $form.Add_Shown({
        Update-RightCardLayout
        [CSGO2CS2App.WindowGlass]::ApplyFramelessShadow($form.Handle, ($script:ThemeMode -eq 'dark'))
        Ensure-NodeAndDependenciesReady
        Test-StartupGameInfoGuard
        if (-not [string]::IsNullOrWhiteSpace($DemoPath) -and (Test-Path -LiteralPath $DemoPath -PathType Leaf)) {
            $txtDemo.Text = $DemoPath
            Invoke-ParseSelectedDemo $DemoPath
        }
        Start-BackgroundUpdateCheck
    })
    $form.Add_FormClosing({
        Stop-BackgroundUpdateCheck
    })
}

[void]$form.ShowDialog()
if ([Environment]::ExitCode -ne 0) { exit [Environment]::ExitCode }
