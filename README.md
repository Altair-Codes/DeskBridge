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
- **亮度控制**：内建屏幕调用原生 `DisplayServices`；外接显示器通过 Apple Silicon `IOAVService` 下发 **DDC/CI 硬件背光**（VCP `0x10`），硬件不支持时自动降级为无闪烁软件 Gamma 调光。
- **刷新率一键切换**：读取当前分辨率下可用刷新率（60 / 75 / 100 / 120 / 144Hz 等），菜单栏即可快速切换。
- **色彩与描述文件**：支持枚举与切换系统 **ColorSync ICC 描述文件**、DDC 硬件对比度（VCP `0x12`）以及可选软件色温（2700K–9000K）/ Gamma 微调，支持一键还原。
- **通用 HiDPI 增强（支持 1K / 1080p / 2K / 带鱼屏）**：
  - 自动识别内建 Retina 或已具备实用原生 HiDPI 的显示器（如 4K/5K 屏），不干扰原生体验；
  - 对 2K/1K 等默认仅提供半倍 HiDPI（如 `1280×720`）的显示器，支持一键注入系统原生 Display Override 配置，直接解锁 **原分辨率（如 `2560×1440` 2×）** 及自定义逻辑分辨率；
  - 纯系统单管线硬件 GPU 缩放，**零虚拟屏、零镜像拷贝开销**，支持一键卸载并还原备份。

### 2. 外接键盘单键与自定义组合键映射
- **单设备安全隔离**：严格比对 `VendorID` / `ProductID` / `LocationID`，单键映射**仅作用于所选外接蓝牙/外接键盘**，绝不误改 MacBook 内置键盘。
- **即插即用事务与崩溃恢复**：单键映射前写入恢复日志并校验写入结果；暂停、退出或异常中断重启后自动安全恢复。
- **自定义单键规则**：默认提供 Windows 转 Mac 布局（物理 `Alt → Command ⌘`、`Win → Option ⌥`），并支持自由增删单键规则及一键预设（如 `Caps Lock → Esc / Control`、`Menu → 右 Command`）。
- **自定义组合快捷键映射（可选）**：支持直接按下录制或手动选择组合键，内置 Windows 编辑（`Ctrl+C/V/X/Z/A`）、`Home/End` 行首行尾、Vim `⌥+HJKL` 方向键等预设包；支持切换「始终全局生效 / 仅外接键盘在线时生效」及「应用例外列表」。

### 3. 轻量化鼠标滚轮控制
- **保留触控板手势**：自动区分连续触控板/Magic Mouse 手势与外接鼠标刻度滚轮，**仅翻转外接鼠标**（垂直/水平可选），触控板保持原生自然滚动。
- **按需平滑物理缓动**：内置指数衰减平滑积分器（提供「细腻跟手 / 均衡流畅 / 长页面疾速」预设），静止时定时器立即休眠，空闲 CPU 保持 `0.0%`。
- **实用效率细节**：支持 `Shift + 滚轮` 转水平横向滚动，支持从当前运行的应用中一键加入「应用例外列表」。

### 4. 版本感知双主题与原生热更新
- **双主题自适应**：在 macOS 26 / 27+ 自动呈现 **Liquid Glass（液态玻璃）**；在 macOS 15 及以前自动呈现**经典无毛玻璃实色布局**，并支持在设置中手动切换对比。
- **应用内热更新**：对接 GitHub Releases，支持自动/手动检查版本、读取 Release Notes、SHA-256 校验下载，并自动备份旧版完成原位替换重启。

---

## 权限与隐私透明说明

| 功能模块 | 所需权限 | DeskBridge 的边界承诺 |
| --- | --- | --- |
| 显示器亮度 / 刷新率 / 色彩 / HiDPI | **无需额外系统权限** | 仅调用系统图形与 IOKit 显示接口 |
| 外接键盘单键映射（含自定义单键） | **无需辅助功能权限** | 通过 `hidutil` 按设备级属性写入，**绝不读取或记录按键内容** |
| 自定义组合快捷键映射（可选） | **仅开启且有启用规则时按需申请「辅助功能」** | 关闭、无规则或外接离线休眠时立即销毁 `CGEventTap`；所有匹配仅在本地完成，不记录内容 |
| 外接鼠标滚轮反向与平滑 | **仅启用时按需申请「辅助功能」** | 鼠标引擎的 `CGEventTap` 仅订阅 `scrollWheel` 事件 |

所有配置与恢复记录仅本地保存于 `~/Library/Application Support/DeskBridge/`（首次运行自动无损迁移旧 `Winlay` 配置），无任何遥测与数据上传。

---

## 安装、源码构建与热更新发版

### 下载安装（macOS 15.0+）
前往 [GitHub Releases](https://github.com/Altair-Codes/DeskBridge/releases) 下载最新版本：
- **`DeskBridge-v<版本号>.dmg`**：打开后将 `DeskBridge.app` 拖入「应用程序（Applications）」即可使用。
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
