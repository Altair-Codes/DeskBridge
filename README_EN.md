<div align="center">

# DeskBridge

**An Ultra-Light macOS Menu Bar Peripheral Hub — Display · Keyboard · Mouse in ~20 MB RAM**

[简体中文](README.md) · [English](README_EN.md) · [Promo Video Storyboard & Bilingual Subtitles](docs/promo-video-script.md)

![macOS 15+](https://img.shields.io/badge/macOS-15.0%2B-0A84FF?style=flat-square)
![Swift](https://img.shields.io/badge/Swift-5%20%2F%206-F05138?style=flat-square)
![Memory](https://img.shields.io/badge/Memory-~20%20MB-34C759?style=flat-square)
![CPU](https://img.shields.io/badge/Idle%20CPU-0.0%25-30D158?style=flat-square)

</div>

---

> Instead of running multiple separate peripheral utilities in the background, **DeskBridge** unifies display control, per-device keyboard layout mapping, and smooth mouse scroll inversion in one native Swift app.

## Why DeskBridge?

| Metric | Separate Utilities | **DeskBridge** |
| --- | --- | --- |
| **Resident Footprint** | ~150–350 MB combined | **~20 MB physical footprint** (caches auto-trimmed when closed) |
| **Idle CPU Usage** | Background daemons & timers | **0.0% idle CPU** (pure IOKit & CoreGraphics event-driven) |
| **UI Adaptation** | Fragmented styles | **macOS 26/27 Liquid Glass** + **macOS 15 Classic Solid** themes |
| **Privacy Boundary** | Broad input monitoring | **On-demand permissions**; zero keyboard monitoring for single-key mapping or when shortcut remapping is off |
| **In-App Updates** | Manual re-download | **Built-in GitHub Releases hot-updater** (SHA-256 verified) |

---

## Features

### 1. Display Control, Universal HiDPI & Smart Eye-Care
- **Brightness & Full DDC/CI Hardware Control**: Native `DisplayServices` for built-in displays; Apple Silicon `IOAVService` / Intel I2C **DDC/CI hardware backlight** (VCP `0x10`) with hybrid **Combined Brightness** (`0%–20%` smooth software dimming + `20%–100%` hardware backlight), plus full DDC **contrast, R/G/B gains, R/G/B black levels, power/backlight toggles, factory reset, and input source switching** (DP 1/2, HDMI 1/2/3, USB-C/TB 1–4, custom VCP codes).
- **Display Modes, VRR, Color Depth, Rotation & Underscan**: Browse the complete display mode list with favorites (`D`/`N`/`C`, aspect ratio, Hz, and bit-depth badges), switch fixed or **Variable Refresh Rate (VRR)** modes, toggle **8-bit / 10-bit color depth**, **rotate (`0°/90°/180°/270°`)** with a 15s auto-revert safety panel, and tune **underscan (`85%–100%`)**.
- **Precision Image Adjustments & ICC Profiles**: On-demand ColorSync ICC picker, software contrast, overall gain/gamma, color temperature (2700K–9000K), and **per-channel R/G/B gamma & gain** controls with one-click reset.
- **Scheduled Eye-Care, Ambient Camera True Tone, Per-App Color Rules & Optional MiniMax AI Advisor**:
  - Manual or scheduled Eye-Care (cross-midnight schedules with smooth transitions);
  - **Opt-in Camera Ambient Adaptation (disabled by default)**: Uses a detected local/USB physical camera (ignoring phone Continuity Cameras by default) for low-frequency single-frame sampling (15–120s), immediately shutting off the camera session to smoothly adapt brightness and True Tone color ratios;
  - **Per-App Color Profiles (highest priority)**: Zero-permission frontmost app tracking with *Color-Accurate Passthrough* (temporarily pausing Eye-Care & True Tone) or custom color temperature / RGB / ICC rules that restore automatically on app switch;
  - **Optional MiniMax AI Color Advisor**: Keychain-secured user API key (`MiniMax-M4` or custom model) analyzing purely numeric ambient light ratios and display specs with zero image uploads.
- **Universal Single-Pipeline Native HiDPI (1K / 2K / 2.5K / 3K / Ultrawide / 4K+)**:
  - Reads genuine physical panel pixels via `CoreDisplay`, hardware EDID, and `IOMobileFramebuffer` / `AppleCLCD2`, filtering out injected 2× Override backings so 1K/2K monitors are never misidentified as 4K/5K panels;
  - Injects streamlined paired macOS Display Override profiles (16-byte HiDPI + 8-byte same-size backing companion, capped at ≤ 4 default tiers with a `≤ 3072px` base-chip safe width on ultrawide monitors) to unlock **native-resolution `2×` HiDPI** (`1920×1080 @ 2×`, `2560×1440 @ 2×`, `3000×2000 @ 2×`, etc.) without changing desktop or cursor size;
  - Precision `SkyLight` mode selector: prioritizes 32-bit SDR bit depth (`depth=8`), supports Apple Silicon `freq=0` dynamic timings, filters interlaced/stretched flags, and steps down refresh rates cleanly (`120 → 100 → 75 → 60 → Auto`) at the exact same logical resolution when bandwidth-limited;
  - **180ms read-back verification + forced rollback + 15-second floating confirmation panel**: automatically reverts if a switch fails verification or falls into oversized `1× LoDPI` (e.g., `5120×2880 @ 1×` on a 2K display), and presents an independent 15s confirmation panel with `Esc` instant revert and countdown auto-rollback, plus an in-app one-click recovery banner;
  - Pure single-pipeline GPU downsampling with **zero virtual displays and zero mirror overhead**, plus one-click uninstall.

### 2. Per-Device Single-Key & Custom Shortcut Mapping
- Matches external keyboards strictly by `VendorID` / `ProductID` / `LocationID` so the built-in MacBook keyboard is never altered.
- **Reliable Reboot/Wake Auto-Start & Port Drift Healing**: Persists single-key mapping enablement and an explicit launch auto-start toggle, automatically tracking the same physical keyboard across USB/receiver `LocationID` shifts after reboots or wakes with bounded startup retries.
- Custom single-key `hidutil` rules (defaulting to `Alt → Command ⌘`, `Win → Option ⌥`, plus presets like `Caps Lock → Esc / Control`) and optional custom shortcut remapping (on-demand `CGEventTap` with live key recorder, built-in preset packs, global vs. external-keyboard-only scope, and per-app exclusions).

### 3. Lightweight Mouse Scroll Control
- Separates continuous Trackpad / Magic Mouse gestures from notched external mouse wheel events, reversing only the external mouse while keeping Trackpad natural scrolling intact.
- On-demand exponential smoothing engine with presets (*Precise*, *Balanced*, *Fast*), `Shift + Scroll` horizontal scrolling, and per-app exclusions.

### 4. Adaptive Dual Themes, Menu Bar / Dock Controls & Universal Hot-Updates
- Automatically renders native **Liquid Glass** on macOS 26/27+ and **Classic Solid** cards (zero blur overhead) on macOS 15 or when manually selected.
- Independently toggle **Menu Bar icon** and **Dock icon** visibility in Settings (automatically preserving at least one entry point).
- Ships as a **Universal 2 binary (`arm64` Apple Silicon + `x86_64` Intel)** with a built-in GitHub Releases SHA-256 verified hot-updater.

---

## Architecture & Native HiDPI Pipeline Model

### System Architecture Model

```mermaid
flowchart TB
    UI["UI & Entry Layer<br/>Menu Bar & Dock Toggles · Liquid Glass / Classic Hub · 15s HiDPI/Rotation Confirm Panel"]
    Core["DeskBridgeCore (Zero-Dependency Swift 6 Engine)<br/>HiDPICalculator · DisplayModeSelector · ModeSwitchVerification · ColorPipelineEngine<br/>MappingTransaction (Drift Healing) · KeyboardShortcutEngine · MouseScrollEngine · CombinedBrightnessMath"]
    Services["Native System Services (On-Demand Permissions · Zero Background Daemons)<br/>DisplayManager + SkyLightDisplayService + AmbientLightCameraService + AppColorProfileController<br/>KeyboardDeviceManager + KeyboardShortcutController · MouseScrollController · Keychain + MiniMax · AppUpdater"]
    OS["macOS 15–27 Hardware & System Layer (Universal 2: arm64 + x86_64)<br/>CoreDisplay / IOMobileFramebuffer / AppleCLCD2 / SkyLight / MonitorPanel / DDC-CI<br/>IOKit HID hidutil / On-Demand CGEventTap / AVFoundation Single-Frame / Security Keychain"]

    UI --> Core
    UI --> Services
    Services --> Core
    Services --> OS
```

### Single-Pipeline Native HiDPI Verification & Rollback Model

```mermaid
flowchart LR
    Panel["External Monitor<br/>1K / 2K / 2.5K / 3K / Ultrawide"]
    EDID["Hardware Pixel Detection<br/>CoreDisplay + EDID + IOMobileFramebuffer<br/>Excludes 2× Override Backings"]
    Override["Streamlined Paired Override<br/>16B HiDPI + 8B 2× Backing<br/>Capped <= 4 Tiers · Ultrawide Safe <= 3072px"]
    Render["Unchanged Logical Workspace<br/>2× High-Res Canvas GPU Downsampling"]
    Selector["DisplayModeSelector<br/>Matches 32-bit SDR depth=8<br/>Allows freq=0 · Filters Interlaced & Stretched<br/>Step-Down Refresh 120->100->75->60->Auto"]
    Verify["180ms Post-Switch Read-Back"]
    Confirm["15s Floating Confirmation Panel<br/>Keep Settings / Esc Instant Revert / Timeout Rollback"]
    Rollback["Verification Failed or Oversized 1× LoDPI<br/>Forced Rollback Prevents Shrunk UI & Cursor Lag"]

    Panel --> EDID --> Override --> Render --> Selector --> Verify
    Verify -->|"Exact Logical Size & True 2× HiDPI"| Confirm
    Verify -->|"Mismatch or Oversized 1× Fallback"| Rollback
```

### Universal Resolution HiDPI Reference

| Monitor Class | Native Logical HiDPI Size | `2×` Backing Buffer | Streamlined Override Tiers | Notes & Hardware Protection |
| --- | --- | --- | --- | --- |
| **1K / 1080p** (16:9) | `1920 × 1080 @ 2×` | `3840 × 2160` | `1600 × 900` | Crisp text without changing 1080p workspace scale |
| **2K / QHD** (16:9) | `2560 × 1440 @ 2×` | `5120 × 2880` | `2048 × 1152` · `1920 × 1080` | Prevents Apple Silicon `1280×720`-only lock and oversized `5120×2880 @ 1×` shrink/lag |
| **2.5K** (16:10) | `2560 × 1600 @ 2×` | `5120 × 3200` | Proportional `0.85` · `0.75` | Preserves 16:10 proportions with 2× supersampling |
| **3K** (3:2 / 16:10) | `3000 × 2000` / `2880 × 1800 @ 2×` | `6000 × 4000` / `5760 × 3600` | Proportional `0.85` · `0.75` | High-canvas timing aligned to 32-bit SDR depth |
| **Ultrawide** (21:9) | `3440 × 1440 @ 2×` | `6880 × 2880` | Includes `3072 × 1286` (`<= 6144px` safe tier) + `0.85` / `0.75` | Compatible with both high-bandwidth and 6144px line-buffer-limited chips |
| **4K / 5K+** | Native macOS HiDPI | `3840 × 2160` / `5120 × 2880` | Built-in scaled modes | Detected as natively HiDPI without redundant overrides |

---

## Download, Build & Release

### Download (macOS 15.0+)
Download the latest release from [GitHub Releases](https://github.com/Altair-Codes/DeskBridge/releases):
- **`DeskBridge-v<version>.dmg`** (Universal 2: `arm64` + `x86_64`): Open the disk image and drag `DeskBridge.app` into `Applications`.
- **`DeskBridge-v<version>.zip` + `.sha256`**: Used by the built-in hot-updater in **Settings → Software Update**.

### Build & Package
```sh
# Run unit & stress tests
swift test

# Build Release app
xcodebuild -project DeskBridge.xcodeproj -scheme DeskBridge -configuration Release build

# Package distributable DMG + ZIP + SHA-256 for GitHub Releases
./scripts/release.sh
```
