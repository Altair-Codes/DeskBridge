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

### 1. Display Control & Universal HiDPI
- **Brightness**: Native `DisplayServices` for built-in displays; Apple Silicon `IOAVService` **DDC/CI hardware backlight** (VCP `0x10`) for external monitors with automatic flicker-free software gamma dimming fallback.
- **Refresh Rate Switching**: One-click switching across all supported refresh rates at the active resolution.
- **Color & ICC Profiles**: On-demand ColorSync ICC profile picker, DDC hardware contrast (VCP `0x12`), optional software color temperature (2700K–9000K) & gamma tuning, plus one-click reset.
- **Universal Native HiDPI (1080p / 2K / Ultrawide)**:
  - Recognizes built-in Retina and native 4K/5K HiDPI displays automatically without unnecessary overrides;
  - Filters out impractical half-resolution modes (e.g., `1280×720` on 2K monitors) and injects native macOS Display Override profiles to unlock **native-resolution 2× HiDPI (`2560×1440` HiDPI)** and custom logical resolutions;
  - Pure single-pipeline GPU scaling with zero virtual display mirroring overhead and one-click restore.

### 2. Per-Device Single-Key & Custom Shortcut Mapping
- Matches external keyboards strictly by `VendorID` / `ProductID` / `LocationID` so the built-in MacBook keyboard is never altered.
- Custom single-key `hidutil` rules (defaulting to `Alt → Command ⌘`, `Win → Option ⌥`, plus presets like `Caps Lock → Esc / Control`) with journaled transaction rollback on pause, quit, or unexpected termination.
- Optional custom shortcut remapping (via on-demand `CGEventTap`, e.g., `Ctrl+C/V/X/Z`, `Home/End → ⌘←/→`, `⌥+HJKL` arrows) with built-in key recorder, one-click preset packs, global vs. external-keyboard-only scope, and per-app exclusions.

### 3. Lightweight Mouse Scroll Control
- Separates continuous Trackpad / Magic Mouse gestures from notched external mouse wheel events, reversing only the external mouse while keeping Trackpad natural scrolling intact.
- On-demand exponential smoothing engine with presets (*Precise*, *Balanced*, *Fast*), `Shift + Scroll` horizontal scrolling, and per-app exclusions.

### 4. Adaptive Dual Themes & GitHub Hot-Updates
- Automatically renders native **Liquid Glass** on macOS 26/27+ and **Classic Solid** cards (zero blur overhead) on macOS 15 or when manually selected.
- Built-in GitHub Releases checker downloads `.zip` updates, verifies SHA-256 checksums, safely restores active peripheral states, swaps the `.app`, and relaunches.

---

## Download, Build & Release

### Download (macOS 15.0+)
Download the latest release from [GitHub Releases](https://github.com/Altair-Codes/DeskBridge/releases):
- **`DeskBridge-v<version>.dmg`**: Open the disk image and drag `DeskBridge.app` into `Applications`.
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
