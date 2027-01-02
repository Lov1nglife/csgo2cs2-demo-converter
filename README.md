# CSGO2CS2

> CS:GO (Source 1) → CS2 (Source 2) 比赛 `.dem` 高光重构与原生导出工具（Windows 独立应用，无需 HLAE / FFmpeg）。

> [!IMPORTANT]
> **观看或录制转换后的 CS2 Demo 时，必须关闭 TrueView：**
> ```text
> cl_demo_predict 0
> ```
> **原因**：转换后的 `.dem` 由 CS2 Dedicated 服务端通过 Bot 重演并由 CSTV 录制，服务端已写入精确的视角、坐标、下蹲、武器状态与击杀事件，但不包含人类客户端的 `UserCmd` 键鼠预测流。若保持 CS2 默认的 `cl_demo_predict 1`（TrueView 开启），客户端会尝试用空缺预测覆写第一人称视角并与服务端快照冲突，导致**画面闪屏故障、人物动作与持枪视角错乱**。播放时控制台输入 `cl_demo_predict 0` 即可完全恢复正常（观看普通官方比赛 Demo 时再改回 `cl_demo_predict 1`）。

---

## 核心功能（v1.1.7）

- **全链路无损提速（~3x 提速，`v1.1.7`）**：
  - **JS 单遍跳过 + 早停导出（字节级 100% 无损）**：`parse-csgo-demo.js` 补充输出每回合初始比分并由 GUI 自动透传给 `export-csgo-to-dtr.js`，直接跳过 Pass 1 全量扫描；Pass 2 在采样完目标回合窗口后立即调用 `demo.cancel()` 提前结束，不再解码后续回合（`.dtr` / `.ktrack` / `.director.json` 与原双遍结果 SHA-256 逐字节一致，前中期回合提速 2–3 倍）。
  - **CS2 服务端 8x 地面探测 + 4x 极速 CSTV 录制**：首次未缓存地面探测以 `host_timescale 8` 执行（~14s → ~1.5s，测完即恢复 `1x`），CSTV 录制默认以实测无损安全倍率 `host_timescale 4` 执行（100s 回合 ~115s → ~33s，0 丢帧、位置最大偏差 `< 0.01u`、武器/击杀/烟雾完全对齐）。
  - **20ms 原位等长 Snappy ConVar 无损清洗（`--clean-cs2-demo`）**：录制结束后自动解包 `DEM_SignonPacket` 中的 `CNETMsg_SetConVar` 移除 `host_timescale` 与 `sv_cheats` 并原位等长 Snappy 重写（`deltaBytes = 0`，不破坏任何头部/段落偏移），确保导出的 `.dem` 在 CS2 客户端严格以原生 `1.0x` 流速播放；主界面同步提供默认勾选的 **「极速无损录制 4x」** 选项（取消勾选可随时回退 `1x` 原速兼容模式）。
- **通用武器物理/换皮还原与防死亡转身（`v1.1.6`）**：
  - **通用同武器 / 跨武器换枪皮肤切换**：构建完整武器皮肤时间线（`weaponCosmeticTimeline`），在 `OnGiveNamedItemPre`/`Post` 中通过原生 `CEconItemView` 实时覆写皮肤、磨损、模板、贴纸与改名牌，并支持后台持刀状态下换同款枪自动同步（`ProcessHolsteredCosmeticSwaps`）。
  - **通用地面武器落点对齐（`groundWeaponAligns`）**：采集 CS:GO 掉落与死后掉落武器稳定静止落点并自动跳过回合末未落地的空中武器，结合 CS2 烘焙地面高程精准归位，避免拾取前武器因 CS2 物理弹跳偏离原位。
  - **通用后台武器丢弃与防自动切枪**：运行时从 `DropActivePlayerWeapon` 机器码动态解析 `CCSPlayer_WeaponServices::DropWeapon` 虚表槽位抛出后台武器并附带 CS:GO 抛物线初速；拾取替换武器期间通过 `DisableAutoDeploy` 保护当前手持武器（如爪子刀）不被强制切枪。
  - **通用死亡瞬间防 180° 转身**：在击杀前同步 `CCSBot` 内部瞄准朝向，并在 `OnServerPostEntityThink` 短窗内锁回受害者死亡真实视角与朝向，消除 `native_hit` 释放槽位后 `CCSBot` 写回出生点旧朝向造成的瞬间转身问题。
- **精简品牌、CT/T 主题图标、一体化顶栏与软件内在线更新（`v1.1.5`）**：
  - 软件标题精简为 **`CSGO2CS2`**（保留 `CSGO2CS2.exe` 文件名兼容老版本直接升级），更换为 **CT 警蓝 + T 匪黄双播放键**自定义高清图标（编译与升级后自动刷新 Windows 图标缓存），并支持 `build-launcher.ps1` 在旧程序被占用时同卷安全替换 `.exe`。
  - 升级为 **一体化无冗余顶栏**（将系统原生标题栏与应用内顶栏合二为一，集成自绘 `— □ ✕` 窗口控制按钮，完整保留顶部拖拽、双击最大化与边缘缩放，任务栏与 `Alt+Tab` 图标/标题不变）。
  - 新增 **软件内一键在线更新**：启动时后台静默检测 GitHub Releases 新版本，支持点击顶栏版本胶囊或「工具箱 → 检查软件更新…」查看更新日志并一键下载 Zip、校验完整性、保留用户设置/头像/地图缓存自动覆盖升级并重启。
- **全新外观设计与刀杀全链路原生还原（`v1.1.4`）**：`1140×760` 宽松浅色/深色主题、峰值残局徽章（`1v4`）与单杀修复、CS:GO → CS2 近战右键重刺（`IN_ATTACK2`）与冷却夹紧/音效全链路原生还原，以及 `CsgoHighlightDirectorPlugin.cs` 源码升级自动重编译机制。
- **Phase 2 `NativeCommandError` 热修复（`v1.1.3`）**：修复独立打包版在 Phase 2 重烘焙/图名回写时因 `dist\export-csgo-to-dtr.bundle.js` 输出 Node.js `[DEP0005] DeprecationWarning` 到 `stderr`、在 Windows PowerShell 5.1 `$ErrorActionPreference = 'Stop'` 下误触发 `NativeCommandError` 导致退出码 `1` 失败的问题；同时在 `--rebake-dtr` / `--patch-dtr-map` 子命令下改为按需懒加载 `demofile`。

- **开箱即用独立包（免 `npm install`）**：Release 已通过 `esbuild` 将解析与导出脚本预打包至 `dist/*.bundle.js`，内置多分辨率图标，解压后双击 `CSGO2CS2.exe` 或 `Start.bat` 即可启动（本地只需 Node.js 与 CS2）；支持直接把 `.dem` 拖到 `CSGO2CS2.exe` / `Start.bat` 上自动载入。
- **载入与解析 CS:GO Demo**：支持拖拽 `.dem` 与**最近载入历史记录下拉**，自动识别地图、推定年份（`networkProtocol`）、回合时间轴、选手与击杀明细（含盲狙 / 空中 / 穿烟 / 全白 / 闪光助攻）。
- **自定义高光列表与片段裁剪**：
  - 回合列表采用自绘彩色徽章（`ACE` / `4K` / `3K`、`NoScope` / `Air` / `Smoke` / `1vN`），悬停显示该回合详细击杀时间轴。
  - 支持开启 **高光片段裁剪（Clip Trim）**：按选定选手击杀自动截取「首杀前 N 秒 ~ 末杀后 N 秒」，自动保留进窗前仍在扩散的烟雾弹、C4 炸弹状态，并在 CS2 服务端静默清理窗前已阵亡的 Bot（无多余击杀广播）。
- **跨 Demo 批处理队列与同图复用**：可将不同 Demo / 不同回合加入**批处理队列**，转换时按目标 CS2 地图自动分组，同一张地图仅启动 1 次 CS2 Dedicated 服务端连续录制，大幅减少重复切图耗时。
- **一键在 CS2 安全播放**：导出完成弹窗与主界面均提供 **`一键在 CS2 安全播放`**，自动以 `+cl_demo_predict 0 +playdemo "<路径>"` 拉起本地 CS2，避免误开 TrueView 导致闪屏与动作错乱。
- **工具箱（工坊老图库 / 命名模板 / 缓存清理）**：
  - 内置 **源时代老地图目录浏览器**（覆盖 2013–2023 Dust2 / Cache / Inferno / Cobblestone / Nuke / Train / Mirage 等），本地缺图时直接警报并可一键直达 Steam 创意工坊，或一键切换本地 CS2 官方图。
  - 自定义输出文件名模板（支持 `{demo}`、`{player}`、`{map}`、`{round}`、`{kills}`、`{clip}` 占位符）及地面高度缓存 / 临时目录清理。
- **历史头像管理（自适应对比度 + 缩略图 + 拖拽替换）**：纯 `.NET GDI+` 渲染 `32×32` 缩略图预览列，支持将本地图片直接拖拽到选手行替换、内置战队队标库一键批量套用 CT / T；支持 **透明边界自动裁切** 与 **透明底色自适应切换**（默认自动对比度：黑标自动浅白底 `#F4F6F9`、白/亮标纯黑底、黑白双色中灰底，亦可选统一暗黑风反白或手动固定底色），并自动压缩至 `<= 16 KiB`。
- **在线插件管理与双语切换**：支持 **中 / 英文实时切换（`ZH / EN`）**；插件管理器可一键安装或在线检查更新 Metamod / CounterStrikeSharp / DemoTracer 与重编译 `CsgoHighlightDirector`；启动时自动巡检 `gameinfo.gi` 残留并提示一键恢复 VAC 安全状态。
- **高还原跨引擎重构导出**：自动补全早期 Demo（如 2014–2016）连续下蹲（`m_vecViewOffset[2]`）、击杀特殊标识、GOTV 丢包平滑插值、地面高度采样重烘焙（优先横向避墙探针 + 首尾端点离群过滤，防止窗台/箱边误采高台）、开启 `demo_writefullupdate_rate 5` 保障短回合与高光裁剪片段完整写入 `userinfo` / `user_id`（确保外部 CS2 解析器可正常识别击杀归属）以及 VAC 安全 `gameinfo.gi` 自动还原。

---

## 快速开始

### 方式一：直接下载 Release（推荐，免 `npm install`）
1. 前往 [Releases](https://github.com/Lov1nglife/csgo2cs2-demo-converter/releases) 下载最新版 `CSGO2CS2-Demo-Converter-v1.1.7-win64.zip` 并解压。
2. 确保本机已安装 [Node.js LTS](https://nodejs.org/) 与 **Counter-Strike 2**。
3. 双击运行 **`CSGO2CS2.exe`** 或 **`Start.bat`**（也可以直接把 `.dem` 文件拖到 `CSGO2CS2.exe` / `Start.bat` 图标上快速载入）。

### 方式二：从源码构建与运行
```powershell
git clone https://github.com/Lov1nglife/csgo2cs2-demo-converter.git
cd csgo2cs2-demo-converter
npm install
npm run build:js       # 生成 dist/*.bundle.js
.\build-launcher.ps1   # 编译生成 CSGO2CS2.exe
.\Start.bat
```

### 使用步骤
1. 工具会自动扫描注册表与 Steam 库目录识别 CS2；若顶部显示 **`✓ CS2 已识别`** 即可直接使用，仅当未识别或使用自定义目录时才需手动指定 `cs2.exe`。接着点击 **`✓ CS2 插件就绪 / 缺少环境 · 点击安装`** 打开插件管理，可一键安装或在线更新 Metamod、CounterStrikeSharp、DemoTracer 并编译 `CsgoHighlightDirector`（带实时日志与进度条）。
2. 在 **01 载入与解析** 选择、历史下拉或拖入 `.dem`，点击 **「解析 DEM」**。
3. 在 **02 老地图匹配与下载** 确认目标地图；如果显示红色缺图警告，点 **`前往下载创意工坊地图 ↗`** 订阅并等待 Steam 下载完成，或点击 **`改用 CS2 官方图`**。
4. 如需还原历史队标或选手头像，点 **03 「历史头像管理…」**（支持 PNG / JPG / BMP、拖拽替换与 `32×32` 缩略图预览）。
5. 在右侧勾选回合（或开启**片段裁剪**、加入**批处理队列**）后点击 **「开始转换并导出 CS2 DEM →」**。
6. 导出完成后可直接在弹窗点击 **「一键在 CS2 安全播放」**，或手动在 CS2 控制台执行：
   ```text
   cl_demo_predict 0
   playdemo "<导出的 .dem 路径>"
   ```

---

## 系统要求

- **操作系统**：Windows 10 / 11 (x64)
- **依赖软件**：
  - [Node.js](https://nodejs.org/) v18+（已测试 v20–v26）
  - Steam 与 Counter-Strike 2（用于 CS2 Dedicated 服务端重演与地面采样）
  - .NET Framework 4.x（Windows 自带）；编译 CS2 服务端插件时如本机未装 .NET 10 SDK，工具会自动拉取便携版 `.NET 10 SDK`

---

## English Summary

**CSGO2CS2 (v1.1.7)** is a standalone Windows GUI + CLI pipeline to convert **CS:GO (Source 1)** demo rounds and highlight clips into playable **CS2 (Source 2)** `.dem` files.

- **Important when watching converted demos in CS2**: Always run **`cl_demo_predict 0`** in the CS2 console before `playdemo` to disable client-side TrueView prediction (converted CSTV bot-replay demos do not carry client `UserCmd` streams; leaving `cl_demo_predict 1` enabled causes flickering and broken first-person view/animations). Or simply click **"Play in CS2 Now"** after export.
- **What's New in v1.1.7**:
  - **Lossless ~3x Pipeline Speedup**:
    - **Single-Pass + Early-Cancel JS Export (Byte-Identical)**: `parse-csgo-demo.js` outputs per-round initial scores and the GUI forwards pre-parsed round bounds (`--round-freeze-end-tick` / `--round-end-tick` / `--src-tick-rate` / `--score-ct` / `--score-t`) to skip Pass 1 completely, while Pass 2 invokes `demo.cancel()` right after `windowEnd` (SHA-256 byte-identical `.dtr` / `.ktrack` / `.director.json`).
    - **8x Ground Probe & 4x Lossless CSTV Recording**: Uncached CS2 ground-Z probing runs at `host_timescale 8` (~14s -> ~1.5s, reset to `1x` immediately afterward), and CSTV recording defaults to verified lossless `host_timescale 4` (~115s -> ~33s for a 100s round, zero dropped snapshots, `<0.01u` max position delta, identical weapons/kills/smokes).
    - **20ms In-Place Snappy ConVar Scrubbing (`--clean-cs2-demo`)**: Automatically strips replicated `host_timescale` and `sv_cheats` from `DEM_SignonPacket` `CNETMsg_SetConVar` in place (`deltaBytes = 0`, verified Snappy round-trip) so converted demos play at native `1.0x` speed in the CS2 client. Includes a persisted **"Fast lossless recording 4x"** toggle in the GUI (uncheck for `1x` fallback).
- **What's New in v1.1.6**:
  - **Universal Weapon Swap Cosmetic Timeline (`weaponCosmeticTimeline`)**: Captures per-weapon skin/sticker/nametag phase transitions (including same-weapon swaps like one AK-47 skin to another) and applies native `CEconItemView` overrides via `OnGiveNamedItemPre`/`Post`, plus `ProcessHolsteredCosmeticSwaps` when picking up holstered weapons.
  - **Universal Ground Weapon Rest Alignment (`groundWeaponAligns`)**: Captures settled CS:GO dropped weapon resting positions (skipping unsettled mid-air round-end throws) and aligns unowned CS2 ground weapons using baked CS2 floor Z so dropped rifles/AWPs remain accurately placed for pickups.
  - **Universal Holstered Weapon Drops & Auto-Deploy Guard**: Dynamically resolves `CCSPlayer_WeaponServices::DropWeapon` from `CCSPlayer_ItemServices_DropActivePlayerWeapon` machine code at runtime to throw holstered weapons with CS:GO initial velocity, while setting `DisableAutoDeploy = true` across replacement `GiveNamedItem` calls so active knives/pistols stay uninterrupted.
  - **Universal Death-Angle Lock**: Syncs `CCSBot` look angles and locks dying `EyeAngles`/`V_angle`/`DeathEyeAngles`/`SceneNode` rotation across `OnServerPostEntityThink` so `native_hit` slot releases never snap victim ragdolls ~180° back to round-start spawn angles.
- **What's New in v1.1.5**:
  - **CT Blue + T Yellow Brand Icon & Shorter App Name**: Rebranded header/title to **`CSGO2CS2`** (keeping `CSGO2CS2.exe` for seamless upgrades), replaced the app icon with a CT-Blue + T-Yellow double play-triangle icon plus automatic Windows icon-cache refresh, and added lock-safe same-volume EXE swap in `build-launcher.ps1`.
  - **Unified Integrated Titlebar**: Replaced the duplicate OS + in-app header bars with a single `ModernForm` integrated titlebar (`WM_NCCALCSIZE`/`WM_NCHITTEST` + vector `— □ ✕` caption buttons), preserving native drag, Aero Snap, and crisp 1px outer borders.
  - **In-App Online Updater**: Silent startup check against GitHub Releases, clickable version/update pill in the header & Toolbox trigger, release notes viewer, and one-click verified download + restart updater that preserves `settings.json`, custom avatars, and map caches.
- **What's New in v1.1.4**:
  - **UI Redesign & New Brand Icon**: Modernized spacious `1140×760` layout with refined Light/Dark themes (`◐ Light / ☾ Dark`), full-bleed header/footer dividers, dark-mode Win32 scrollbars, crisp checkboxes/steppers/progress track, collapsible log drawer, and a crisp halo-free custom icon (`assets/csgo2cs2.ico` & `assets/csgo2cs2-icon.png`).
  - **Clutch & Round Display Fixes**: `Get-BestClutchBadge` shows peak round clutch (`1v4` instead of final `1v1`), cleans weapon display names (`Karambit`, `AWP`, etc.), and fixes PowerShell 5.1 1-element array unrolling so single-kill rounds cleanly display `1K` / `1杀`.
  - **Universal Knife Attack & Kill Fidelity**: Synthesizes `IN_ATTACK2` right-click stabs (omitted by CS:GO `weapon_fire`), includes melee actions in `fireActions` and `CsgoHighlightDirector` cooldown clamping (`FIRE_CLAMP`/`SEC_CLAMP`, up to 24 ticks), widens melee native hurt matching & `DMG_SLASH|DMG_CLUB` compatibility, uses `Weapon_Knife.Hit` / `Weapon_Knife.Stab` fallback SFX, and automatically rebuilds `CsgoHighlightDirector.dll` whenever `CsgoHighlightDirectorPlugin.cs` is newer.
- **Previous Highlights (`v1.1.1`–`v1.1.3`)**:
  - **Phase 2 `NativeCommandError` Hotfix (`v1.1.3`)**: Wraps external Node invocations with `--no-deprecation` + temporary `Continue` error action preference in `cs2-replay-env.ps1` (checking `$LASTEXITCODE` explicitly so harmless Node `stderr` warnings never trigger PowerShell 5.1 `NativeCommandError`), and lazy-loads `demofile` only during `.dem` parsing passes so `--rebake-dtr` and `--patch-dtr-map` never trigger `bytebuffer` `[DEP0005]`.
  - **Short-Demo & Highlight Clip `userinfo` Keyframe Fix (`v1.1.2`)**: Sets `demo_writefullupdate_rate 5` during CSTV recording so short rounds (< 60s) and clipped highlights always embed full player `user_id` tables for external CS2 demo parsers (`demoparser2`, HLAE, Demo Recorder).
  - **Adaptive Team Logo Avatars**: Auto-trims transparent borders and chooses background contrast automatically (dark/black logos -> soft white `#F4F6F9`, light/vibrant logos -> black `#000000`, split black+white logos -> gray `#6E7480`, plus optional dark-style inversion and manual color selector).
  - **Universal Wall-Adjacent Ground Probe Fix**: Reorders CS2 ground probe passes to try XY wall-nudges before vertical drops and filters endpoint outliers in `computeBakedZAndVz` (fixes ledge/sill snagging such as Mirage Sniper's Nest window).
  - Pre-bundled `dist/*.bundle.js` via `esbuild` — Release zip runs without `npm install`, plus `.dem` drag-onto-EXE CLI auto-load.
  - One-click safe CS2 playback (`+cl_demo_predict 0 +playdemo`), live `ZH / EN` language switch, and startup `gameinfo.gi` VAC-residual guard.
  - Highlight **Clip Trim** (`--clip-start-tick` / `--clip-end-tick`) preserving active pre-window smokes, bomb state, and silent pre-dead bot cleanup.
  - Cross-demo **Batch Queue** grouped by target map, owner-drawn round list badges (`ACE`, `4K`, `NoScope`, `Air`, `Smoke`, `1vN`) + kill tooltips, Recent Demos history, Avatar `32×32` thumbnails + drag-and-drop replacement, Toolbox (Workshop catalog, `{demo}/{player}/{map}/{round}/{kills}/{clip}` templates, cache cleaner), and online plugin updater.

---

## License

[MIT](LICENSE)
