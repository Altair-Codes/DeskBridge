# DeskBridge 高质感宣传视频制作脚本与中英双语字幕（75 秒）

## 一、视频制作规格（高质感标准）

- **分辨率与帧率**：`3840 × 2160`（4K 16:9）或 `2560 × 1440`（2K HiDPI 2×），**60 fps** 录屏与导出。
- **画面风格**：
  - 前半段展示 macOS 27 **液态玻璃（Liquid Glass）** 通透弹窗质感，中段穿插一键切换 **经典无毛玻璃** 的无缝过渡动画；
  - 所有操作配合流畅的 120Hz/60Hz 指针移动与局部放大特写（Zoom 1.4x，缓入缓出 `cubic-bezier(0.22, 1, 0.36, 1)`）。
- **配乐建议**：极简现代科技感电子 Lo-Fi / Ambient Synth（105–115 BPM，低频干净，不抢人声或视觉节奏）。
- **字幕规范**：底部居中双行字幕——上方 **简体中文（PingFang SC Medium, 42pt）**，下方 **英文（SF Pro Display Regular, 28pt, 85% 不透明度）**，带轻柔暗色渐变底衬保证可读性。

---

## 二、分镜脚本与中英双语字幕时间轴

| 时间轴 | 镜头与画面指导 | 画面动效 / 录屏动作 | 双语字幕（中 / EN） |
| --- | --- | --- | --- |
| **00:00 – 00:08** | **开场痛点**：桌面并排打开 3 个外设软件，活动监视器显示内存占用 >250 MB；随后画面一扫，仅剩右上角极简的 DeskBridge 图标与 `20 MB` 徽章 | 快速蒙太奇切镜 + 数字滚动对比动画 | **中**：为了外接显示器、键盘和鼠标，你装了几个常驻软件？<br>**EN**: How many background apps are you running just for your display, keyboard, and mouse? |
| **00:08 – 00:16** | **品牌亮相**：点击菜单栏 DeskBridge 图标，液态玻璃控制中心丝滑展开，展示三外设卡片 | 图标点击波纹 + 弹窗轻盈弹入 + 局部特写 | **中**：认识 DeskBridge —— 专为 macOS 打造的 20MB 轻量外设中枢。<br>**EN**: Meet DeskBridge — a 20 MB native peripheral hub built for macOS. |
| **00:16 – 00:28** | **显示器与通用 HiDPI**：拖动外接屏亮度滑块（DDC 硬件调光），切换 144Hz 刷新率；接着在一台 1080p/2K 显示器上开启「虚拟屏 HiDPI」，对比开关前后锐利字体特写 | 分屏放大对比（LoDPI 锯齿 vs 2× HiDPI 锐利字体） | **中**：硬件级亮度、刷新率与色彩调节，还能让非 HiDPI 屏幕免重启开启锐利 2× 缩放。<br>**EN**: Hardware brightness, refresh rate, color tuning, and reboot-free 2× HiDPI for any monitor. |
| **00:28 – 00:39** | **外接键盘安全映射**：切入主控台「键盘」分区，选中外接蓝牙键盘，点击「启用 Mac 键位布局」，展示 `Alt→⌘ / Win→⌥` 键帽芯片 | 光标选中设备 + 键帽高亮动效 + 内置键盘对比测试 | **中**：精准识别外接键盘，一键切换 Mac 键位，绝不误改内置键盘。<br>**EN**: Per-device Mac modifier mapping — external keyboards only, built-in keyboard untouched. |
| **00:39 – 00:51** | **外接鼠标独立反向与平滑滚动**：打开「鼠标」页并切入长代码网页，展示外接鼠标丝滑反向滚动，紧接着用 MacBook 触控板滑动证明互不干扰 | 网页 60fps 丝滑长滚动 + 画中画手势提示 | **中**：外接鼠标独立反向与物理平滑滚动，同时完整保留触控板的自然手势。<br>**EN**: Independent mouse wheel inversion and smooth scrolling, keeping Trackpad gestures intact. |
| **00:51 – 01:02** | **双主题切换与极低功耗**：进入「设置」，在「液态玻璃」与「经典无毛玻璃」间一键切换；镜头下拉至「活动监视器」：`0.0% CPU / 20 MB` | 主题切换渐变转场 + 活动监视器数值特写 | **中**：适配 macOS 液态玻璃与经典主题；纯事件驱动，空闲零 CPU 占用。<br>**EN**: Adaptive Liquid Glass and Classic themes. Purely event-driven with 0.0% idle CPU. |
| **01:02 – 01:15** | **热更新与收尾**：点击「检查更新」，展示 GitHub Releases 一键更新卡片；画面定格 DeskBridge Logo 与 GitHub 仓库地址 | 呼吸感图标动画 + GitHub Star CTA | **中**：支持 GitHub Releases 一键热更新。开源轻量，立即前往下载体验。<br>**EN**: Built-in GitHub Releases hot-updates. Open-source and ultra-light — try DeskBridge today. |

---

## 三、录制操作小贴士（保证一次成片）

1. **纯净桌面**：录制前开启 macOS「勿扰模式」，隐藏桌面杂乱文件（可使用 `defaults write com.apple.finder CreateDesktop false && killall Finder` 临时隐藏，录完改回 `true`）。
2. **字幕文件生成**：可将上表双语文本直接导入剪映 / Final Cut Pro / DaVinci Resolve，利用双语字幕轨道分别设置中英文样式后统一压制导出。
3. **验证对比素材**：在打开 DeskBridge 主控台「设置」页时，直接展示页面内自带的实时物理内存读数与关闭窗口后的缓存清理回落效果，画面更具真实说服力。
