# CS:GO → CS2 Demo Converter

将经典 **CS:GO (Source 1)** 比赛 `.dem` 高光回合直接重构并导出为可在 **CS2 (Source 2)** 中原生播放与录制的 `.dem` 文件（Windows 独立工具，无需 HLAE / FFmpeg）。

> [!IMPORTANT]
> **观看或录制转换后的 CS2 Demo 时，必须关闭 TrueView：**
> ```text
> cl_demo_predict 0
> ```
> **原因**：转换后的 `.dem` 由 CS2 Dedicated 服务端通过 Bot 重演并由 CSTV 录制，服务端已写入精确的视角、坐标、下蹲、武器状态与击杀事件，但不包含人类客户端的 `UserCmd` 键鼠预测流。若保持 CS2 默认的 `cl_demo_predict 1`（TrueView 开启），客户端会尝试用空缺预测覆写第一人称视角并与服务端快照冲突，导致**画面闪屏故障、人物动作与持枪视角错乱**。播放时控制台输入 `cl_demo_predict 0` 即可完全恢复正常（观看普通官方比赛 Demo 时再改回 `cl_demo_predict 1`）。

---

## 核心功能

- **载入与解析 CS:GO Demo**：支持文件选择或直接拖拽 `.dem`，自动识别地图、推定年份（`networkProtocol`）、回合时间轴、选手与击杀明细。
- **回合勾选与高光筛选**：可按选手查看每回合击杀数与武器详情，支持一键勾选高光回合 / 全选 / 清空。
- **源时代老地图匹配与创意工坊直达**：按源 Demo 年份自动推荐对应的 CS2 创意工坊移植老图（如 2013–2017 Dust2、2014/2015–2019/2019–2023 Cache、老版 Inferno / Cobblestone / Nuke / Train 等）；若本地缺失目标地图，界面与转换前都会给出醒目警告，支持**点击直达 Steam 创意工坊下载**，或**一键改用本地 CS2 官方图**直接转换。
- **历史头像管理（纯 .NET 图形处理）**：按当前 Demo 隔离存放自定义头像，内置战队队标库，支持单个导入或 CT / T 一键批量套用，自动将透明 PNG 队标纯黑垫底并压缩至 CS2 要求的 `<= 16 KiB`。
- **高还原跨引擎重构导出**：
  - 早期 CS:GO Demo（如 2014–2016 赛事）自动补全连续下蹲（`m_vecViewOffset[2]`）、盲狙（`noscope`）、空中击杀（`attackerinair`）、穿烟（`thrusmoke`）、全白/闪光助攻（`attackerblind` / `assistedflash`）标识，以及多帧 GOTV 丢包平滑插值与落地防穿模。
  - CS2 地图地面高度自动采样重烘焙（Ground Z Probe + Cache）。
- **VAC 安全隔离**：仅在离线本地 `-insecure` Dedicated CSTV 录制阶段临时启用 `gameinfo.gi` 中的 Metamod 搜索路径，录制结束、异常或手动停止后自动恢复原版 `gameinfo.gi`。

---

## 快速开始

### 方式一：直接下载 Release（推荐）
1. 前往 [Releases](https://github.com/Lov1nglife/csgo2cs2-demo-converter/releases) 下载最新版 `CSGO2CS2-Demo-Converter-v1.0.1-win64.zip` 并解压。
2. 确保本机已安装 [Node.js LTS](https://nodejs.org/) 与 **Counter-Strike 2**。
3. 双击运行 **`Start.bat`**（首次运行会自动安装 `demofile` 依赖并启动 `CSGO2CS2.exe`）。

### 方式二：从源码运行
```powershell
git clone https://github.com/Lov1nglife/csgo2cs2-demo-converter.git
cd csgo2cs2-demo-converter
npm install
.\build-launcher.ps1   # 可选：编译生成 CSGO2CS2.exe
.\Start.bat
```

### 使用步骤
1. 工具会自动扫描注册表与 Steam 库目录识别 CS2；若顶部显示 **`✓ CS2 已识别`** 即可直接使用，仅当未识别或使用自定义目录时才需手动指定 `cs2.exe`。接着点击 **`✓ CS2 插件就绪 / 缺少环境 · 点击安装`** 自动部署 Metamod、CounterStrikeSharp、DemoTracer 并编译 `CsgoHighlightDirector`（支持实时日志与进度条显示）。
2. 在 **01 载入与解析** 选择或拖入 `.dem`，点击 **「解析 DEM」**。
3. 在 **02 老地图匹配与下载** 确认目标地图；如果显示红色缺图警告，点 **`前往下载创意工坊地图 ↗`** 订阅并等待 Steam 下载完成，或点击 **`改用 CS2 官方图`**。
4. 如需还原历史队标或选手头像，点 **03 「历史头像管理…」** 导入（支持 PNG / JPG / BMP）。
5. 在右侧勾选回合后点击 **「开始转换并导出 CS2 DEM →」**。
6. 导出完成后，先在 CS2 控制台执行：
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

**CS:GO → CS2 Demo Converter** is a lightweight standalone Windows GUI + CLI pipeline to convert **CS:GO (Source 1)** demo rounds into playable **CS2 (Source 2)** `.dem` files.

- **Important when watching converted demos in CS2**: Always run **`cl_demo_predict 0`** in the CS2 console before `playdemo` to disable client-side TrueView prediction (converted CSTV bot-replay demos do not carry client `UserCmd` streams; leaving `cl_demo_predict 1` enabled causes flickering and broken first-person view/animations).
- Includes year-matched CS:GO Workshop legacy map detection with missing-map warnings, per-demo Avatar Manager (pure .NET GDI+, no FFmpeg required), automatic ground-Z probing, GOTV gap de-choking, pre-2020 killfeed flag inference (`noscope`, `attackerinair`, `thrusmoke`, `attackerblind`, `assistedflash`), and VAC-safe `gameinfo.gi` restoration.

---

## License

[MIT](LICENSE)
