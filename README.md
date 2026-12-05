<div align="center">

# DeskBridge

**一款极致轻量的 macOS 菜单栏外设控制中心 — 显示器 · 键盘 · 鼠标三合一，常驻内存约 20 MB**

[简体中文](README.md) · [English](README_EN.md) · [宣传视频分镜与双语字幕](docs/promo-video-script.md)

![macOS 15+](https://img.shields.io/badge/macOS-15.0%2B-0A84FF?style=flat-square)
![Swift](https://img.shields.io/badge/Swift-5%20%2F%206-F05138?style=flat-square)
![Memory](https://img.shields.io/badge/物理内存-~20%20MB-34C759?style=flat-square)
![CPU](https://img.shields.io/badge/空闲%20CPU-0.0%25-30D158?style=flat-square)

</div>

---

> 过去需要同时安装多个独立的外设辅助工具才能解决的问题，现在一个纯原生 **DeskBridge** 全部搞定，且绝不后台驻留重型守护进程。

## 为什么选择 DeskBridge？

| 对比维度 | 多软件分散方案 | **DeskBridge** |
| --- | --- | --- |
| **常驻内存** | 多个 App 叠加约 150–350 MB | **~20 MB 物理内存**（关闭主窗口自动释放缓存） |
| **空闲功耗** | 多套轮询 / 守护进程 | **0.0% 空闲 CPU**（纯 IOKit / CoreGraphics 事件驱动） |
| **视觉体验** | 界面风格割裂 | **macOS 26/27 原生液态玻璃** + **macOS 15 经典无毛玻璃双主题** |
| **安全与隐私** | 部分工具默认申请全键盘监听 | **按需权限边界**；单键映射与未启用组合键时零键盘监听 |
| **版本更新** | 手动下载覆盖或独立更新器 | **原生 GitHub Releases 热更新**（SHA-256 校验 + 一键替换重启） |

---

## 核心功能矩阵

### 1. 全能显示器控制与通用 HiDPI
- **亮度控制**：内建屏幕调用原生 `DisplayServices`；外接显示器通过 Apple Silicon `IOAVService` / Intel I2C 下发 **DDC/CI 硬件背光**（VCP `0x10`），硬件不支持时自动降级为无闪烁软件 Gamma 调光，并支持 `0%–20%` 软件微调 + `20%–100%` 硬件背光的软硬协同「组合亮度」。
- **刷新率一键切换**：读取当前分辨率下可用刷新率（60 / 75 / 100 / 120 / 144Hz 等），菜单栏即可快速切换。
- **色彩与描述文件**：支持枚举与切换系统 **ColorSync ICC 描述文件**、DDC 硬件对比度（VCP `0x12`）以及可选软件色温（2700K–9000K）/ Gamma 微调，支持一键还原。
- **通用单管线原生 HiDPI（1K / 2K / 2.5K / 3K / 超宽屏 / 4K+）**：
  - 通过硬件 EDID、`CoreDisplay` 与 `IOMobileFramebuffer` / `AppleCLCD2` 读取真实物理像素，兜底推导时主动剔除 Override `2×` 缓冲防止误判；
  - 对 1K / 2K / 2.5K / 3K / 超宽屏等默认缺少实用 HiDPI 档位的显示器，一键写入**精简成对系统 Display Override**（16 字节 HiDPI + 8 字节同尺寸渲染缓冲声明，默认收敛至 ≤ 4 档，超宽屏自动补充 `≤ 3072px` 安全宽度），解锁**原分辨率 `2×` HiDPI**（如 1K `1920×1080`、2K `2560×1440`、3K `3000×2000`）；
  - `SkyLight` 精准选模与容错：优先匹配 32 位 SDR 色深（`depth=8`），兼容 Apple Silicon 动态 `freq=0` 时序并过滤隔行/拉伸模式；带宽受限时保持逻辑分辨率不变按 `120 → 100 → 75 → 60 → Auto` 自动降刷重试；
  - **切换后 `180ms` 回读校验 + 自动防缩水回滚 + 15 秒悬浮确认窗**：若未通过校验或意外落入超大 `1× LoDPI`（如 2K 屏变成 `5120×2880@1×`），立即强制回滚并保留桌面与鼠标原始大小；切换成功后弹出脱离菜单栏的 15 秒独立确认浮窗（支持「保留当前设置 / Esc 立即还原 / 超时自动还原」），界面亦内置异常超大 `1×` 一键恢复横幅；
  - 纯系统单管线 GPU 下采样渲染，**零虚拟屏、零镜像拷贝开销**，支持一键卸载并还原备份。

### 2. 外接键盘单键与自定义组合键映射
- **单设备安全隔离**：严格比对 `VendorID` / `ProductID` / `LocationID`，单键映射**仅作用于所选外接蓝牙/外接键盘**，绝不误改 MacBook 内置键盘。
- **启动自动记忆与热插拔自动恢复**：持久化记住单键映射开启状态与自定义规则，App 重启或外接键盘重新接入后通过幂等事务对账自动生效，无需每次手动重开；暂停、退出或异常中断重启后自动安全恢复。
- **自定义单键规则**：默认提供 Windows 转 Mac 布局（物理 `Alt → Command ⌘`、`Win → Option ⌥`），并支持自由增删单键规则及一键预设（如 `Caps Lock → Esc / Control`、`Menu → 右 Command`）。
- **自定义组合快捷键映射（可选）**：支持直接按下录制或手动选择组合键，内置 Windows 编辑（`Ctrl+C/V/X/Z/A`）、`Home/End` 行首行尾、Vim `⌥+HJKL` 方向键等预设包；支持切换「始终全局生效 / 仅外接键盘在线时生效」及「应用例外列表」。

### 3. 轻量化鼠标滚轮控制
- **保留触控板手势**：自动区分连续触控板/Magic Mouse 手势与外接鼠标刻度滚轮，**仅翻转外接鼠标**（垂直/水平可选），触控板保持原生自然滚动。
- **按需平滑物理缓动**：内置指数衰减平滑积分器（提供「细腻跟手 / 均衡流畅 / 长页面疾速」预设），静止时定时器立即休眠，空闲 CPU 保持 `0.0%`。
- **实用效率细节**：支持 `Shift + 滚轮` 转水平横向滚动，支持从当前运行的应用中一键加入「应用例外列表」。

### 4. 版本感知双主题、双入口开关与通用架构热更新
- **双主题自适应**：在 macOS 26 / 27+ 自动呈现 **Liquid Glass（液态玻璃）**；在 macOS 15 及以前自动呈现**经典无毛玻璃实色布局**，并支持在设置中手动切换对比。
- **状态栏与 Dock 双入口自由切换**：可在「设置 → 应用图标展示」自由开启或关闭**顶部菜单栏图标**与**底部 Dock 栏图标**（系统自动保证至少保留一个可见入口，避免窗口无法唤起）。
- **Universal 2 双架构与原生热更新**：原生打包同时包含 **Apple Silicon (`arm64`)** 与 **Intel (`x86_64`)** 双架构二进制；内置 GitHub Releases 检查器，支持 SHA-256 校验与一键替换重启。

---

## 系统架构与原生 HiDPI 工作模型

### 整体系统架构模型

```mermaid
flowchart TB
    UI["交互与常驻入口层<br/>状态栏 & Dock 双入口 · 液态玻璃 / 经典双主题主控台 · 15 秒 HiDPI 独立确认浮窗"]
    Core["DeskBridgeCore（Swift 6 零依赖纯逻辑引擎）<br/>HiDPICalculator · DisplayModeSelector · ModeSwitchVerification<br/>MappingTransaction · KeyboardShortcutEngine · MouseScrollEngine · CombinedBrightnessMath"]
    Services["原生系统服务层（按需权限 · 零驻留守护进程）<br/>DisplayManager + SkyLightDisplayService · KeyboardDeviceManager + KeyboardShortcutController<br/>MouseScrollController · AppUpdater（SHA-256 热更新）"]
    OS["macOS 15–27 系统与硬件底层（Universal 2: arm64 + x86_64）<br/>CoreDisplay / IOMobileFramebuffer / AppleCLCD2 / SkyLight / DDC-CI<br/>IOKit HID hidutil / 按需 CGEventTap"]

    UI --> Core
    UI --> Services
    Services --> Core
    Services --> OS
```

### 原生单管线 HiDPI 超采样与安全校验闭环模型

```mermaid
flowchart LR
    Panel["外接显示器<br/>1K / 2K / 2.5K / 3K / 超宽屏"]
    EDID["硬件原生像素识别<br/>CoreDisplay + EDID + IOMobileFramebuffer<br/>剔除 2× 缓冲防误判"]
    Override["精简成对系统 Override<br/>16B HiDPI + 8B 2× 缓冲<br/>默认 <= 4 档 · 超宽屏含 <= 3072px 安全档"]
    Render["保持原逻辑桌面不变<br/>2× 高清画布 GPU 单管线超采样输出"]
    Selector["DisplayModeSelector 精准选模<br/>匹配 32 位 SDR 色深 depth=8<br/>兼容 freq=0 · 过滤隔行与拉伸<br/>带宽不足时 120->100->75->60->Auto 降刷"]
    Verify["180ms 切换后回读校验"]
    Confirm["15 秒独立悬浮确认浮窗<br/>保留当前设置 / Esc 立即还原 / 归零自动回滚"]
    Rollback["校验失败或检测超大 1× LoDPI<br/>强制自动回滚防界面与鼠标缩小卡顿"]

    Panel --> EDID --> Override --> Render --> Selector --> Verify
    Verify -->|"匹配目标分辨率且为真 2× HiDPI"| Confirm
    Verify -->|"未通过校验或落入超大 1× 缩放"| Rollback
```

### 全分辨率原生 HiDPI 超采样对照表

| 物理显示器规格 | 原分辨率原生 HiDPI 逻辑尺寸 | 底层 `2×` 渲染缓冲 | 精简 Override 备选缩放档位 | 适用场景与安全保护 |
| --- | --- | --- | --- | --- |
| **1K / 1080p**（16:9） | `1920 × 1080 @ 2×` | `3840 × 2160` | `1600 × 900` | 保持 1080p 空间大小同时显著锐化文字边缘 |
| **2K / QHD**（16:9） | `2560 × 1440 @ 2×` | `5120 × 2880` | `2048 × 1152` · `1920 × 1080` | 修复 Apple Silicon 默认仅给 `1280×720` 与误缩成 5K 1× 的卡顿问题 |
| **2.5K**（16:10） | `2560 × 1600 @ 2×` | `5120 × 3200` | 比例档位 `0.85` · `0.75` | 保持 16:10 工作区不变直接提升字体清晰度 |
| **3K**（3:2 / 16:10） | `3000 × 2000` / `2880 × 1800 @ 2×` | `6000 × 4000` / `5760 × 3600` | 比例档位 `0.85` · `0.75` | 大像素画布自动匹配 32 位 SDR 与动态刷新率 |
| **超宽带鱼屏**（21:9） | `3440 × 1440 @ 2×` | `6880 × 2880` | 含 `3072 × 1286`（`<= 6144px` 线缓冲安全档）及 `0.85` / `0.75` | 兼顾高规芯片原分辨率超采样与基础款芯片 6144px 线缓冲上限 |
| **4K / 5K+** | 原生系统直出 HiDPI | `3840 × 2160` / `5120 × 2880` | 系统原生缩放档位 | 自动识别系统自带原生 HiDPI，不注入冗余 Override |

---

## 权限与隐私透明说明

| 功能模块 | 所需权限 | DeskBridge 的边界承诺 |
| --- | --- | --- |
| 显示器亮度 / 刷新率 / 色彩 / HiDPI | **无需额外系统权限** | 仅调用系统图形与 IOKit 显示接口 |
| 外接键盘单键映射（含自定义单键） | **无需辅助功能权限** | 通过 `hidutil` 按设备级属性写入，**绝不读取或记录按键内容** |
| 自定义组合快捷键映射（可选） | **仅开启且有启用规则时按需申请「辅助功能」** | 关闭、无规则或外接离线休眠时立即销毁 `CGEventTap`；所有匹配仅在本地完成，不记录内容 |
| 外接鼠标滚轮反向与平滑 | **仅启用时按需申请「辅助功能」** | 鼠标引擎的 `CGEventTap` 仅订阅 `scrollWheel` 事件 |

所有配置与恢复记录仅本地保存于 `~/Library/Application Support/DeskBridge/`（自动保存并在重启后无损恢复用户偏好与历史映射事务），无任何遥测与数据上传。

---

## 安装、源码构建与热更新发版

### 下载安装（macOS 15.0+）
前往 [GitHub Releases](https://github.com/Altair-Codes/DeskBridge/releases) 下载最新版本：
- **`DeskBridge-v<版本号>.dmg`**（Universal 2：`arm64` + `x86_64`）：打开后将 `DeskBridge.app` 拖入「应用程序（Applications）」即可在 Apple Silicon 与 Intel Mac 上原生运行。
- **`DeskBridge-v<版本号>.zip` + `.sha256`**：供已安装客户端通过「设置 → 软件更新」一键校验并热更新。

### 从源码构建（macOS 15.0+ / Xcode 16+）
```sh
# 运行全部核心单元测试与高频压测
swift test

# 编译 Release 版本
xcodebuild -project DeskBridge.xcodeproj -scheme DeskBridge -configuration Release build
```

### 一键打包发布到 GitHub Releases（DMG 安装包 + ZIP 热更新包）
```sh
./scripts/release.sh
```
脚本会自动构建 Release 应用并输出：
- `dist/DeskBridge-v<版本号>.dmg` 与 `.dmg.sha256`（拖拽安装镜像）
- `dist/DeskBridge-v<版本号>.zip` 与 `.zip.sha256`（客户端热更新压缩包）

将这些产物上传到对应 GitHub Release，已安装的客户端即可在「设置 → 软件更新」一键完成校验、替换与重启升级。

---

## 演示与实机画面（媒体占位区）

> 🎬 **宣传视频**：完整 75 秒中英双语字幕宣传片制作分镜见 [docs/promo-video-script.md](docs/promo-video-script.md)
>
> - *主控台（液态玻璃 / 经典模式对比截图位置）*：`docs/media/overview-glass-vs-classic.png`
> - *通用 1K/2K HiDPI 与显示器控台截图位置*：`docs/media/display-hidpi.png`
> - *菜单栏高频控台截图位置*：`docs/media/menubar-panel.png`
