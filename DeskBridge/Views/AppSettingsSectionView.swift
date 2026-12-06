import SwiftUI

struct AppSettingsSectionView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let theme = state.resolvedTheme

        DeskBridgeGlassContainer(theme: theme, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                themeCard(theme: theme)
                iconVisibilityCard(theme: theme)
                updateCard(theme: theme)
                loginCard(theme: theme)
                memoryPrivacyCard(theme: theme)
            }
        }
    }

    private func themeCard(theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                Text("界面主题与系统风格")
                    .font(.headline)

                Picker(
                    "视觉风格",
                    selection: Binding(
                        get: { state.configuration.themePreference },
                        set: { state.setThemePreference($0) }
                    )
                ) {
                    ForEach(ThemePreference.allCases) { pref in
                        Text(pref.title).tag(pref)
                    }
                }
                .pickerStyle(.segmented)

                Text(themeHint(currentTheme: theme))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func iconVisibilityCard(theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("状态栏与程序坞图标")
                        .font(.headline)
                    Spacer()
                    DeskBridgeActionButton("退出 DeskBridge", theme: theme, role: .secondary) {
                        if state.prepareForTermination() {
                            NSApp.terminate(nil)
                        }
                    }
                    .controlSize(.small)
                }

                Toggle(
                    "在顶部状态栏（菜单栏）显示图标",
                    isOn: Binding(
                        get: { state.configuration.showMenuBarIcon },
                        set: { state.setMenuBarIconVisible($0) }
                    )
                )

                Toggle(
                    "在程序坞（Dock）显示图标",
                    isOn: Binding(
                        get: { state.configuration.showDockIcon },
                        set: { state.setDockIconVisible($0) }
                    )
                )

                Text("支持仅状态栏、仅 Dock、同时显示或隐藏全部图标后台运行。开启 Dock 图标后，点击底部 Dock 图标即可打开主控台；全部隐藏后，可通过「聚焦搜索」或「应用程序」重新打开 DeskBridge 唤出主控台。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func updateCard(theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("软件更新（GitHub Releases 热更新）")
                        .font(.headline)
                    Spacer()
                    DeskBridgeStatusBadge(text: "当前 v\(state.currentAppVersion)", tint: .blue, theme: theme)
                }

                Toggle(
                    "启动时自动后台检查新版本",
                    isOn: Binding(
                        get: { state.configuration.update.autoCheckOnLaunch },
                        set: { state.setAutoCheckUpdate($0) }
                    )
                )

                DeskBridgeFlowLayout(spacing: 10, lineSpacing: 8) {
                    DeskBridgeActionButton(
                        state.isCheckingUpdate ? "正在检查…" : "检查更新",
                        systemImage: "arrow.triangle.2.circlepath",
                        theme: theme,
                        role: .secondary
                    ) {
                        Task { await state.checkForUpdates(silentIfUpToDate: false) }
                    }
                    .disabled(state.isCheckingUpdate || state.isDownloadingUpdate)

                    Text(state.updateStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let release = state.availableRelease {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(release.title) (\(release.tagName))")
                            .font(.subheadline.weight(.semibold))

                        if !release.releaseNotes.isEmpty {
                            Text(release.releaseNotes)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(6)
                        }

                        if state.isDownloadingUpdate {
                            ProgressView(value: state.downloadProgress)
                        }

                        DeskBridgeFlowLayout(spacing: 10, lineSpacing: 8) {
                            DeskBridgeActionButton(
                                state.isDownloadingUpdate ? "正在下载校验…" : "立即下载并重启更新",
                                systemImage: "arrow.down.circle.fill",
                                theme: theme,
                                role: .primary
                            ) {
                                Task { await state.downloadAndInstallUpdate() }
                            }
                            .disabled(state.isDownloadingUpdate)

                            DeskBridgeActionButton("跳过此版本", theme: theme, role: .secondary) {
                                state.skipAvailableRelease()
                            }
                            .disabled(state.isDownloadingUpdate)
                        }
                    }
                }
            }
        }
    }

    private func loginCard(theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("登录时启动", value: state.loginStatus)
                    .font(.headline)
                DeskBridgeFlowLayout(spacing: 8, lineSpacing: 8) {
                    DeskBridgeActionButton("开启", theme: theme, role: .secondary) {
                        state.setLogin(enabled: true)
                    }
                    .disabled(state.loginStatus == "已开启")

                    DeskBridgeActionButton("关闭", theme: theme, role: .secondary) {
                        state.setLogin(enabled: false)
                    }
                    .disabled(state.loginStatus == "未开启")

                    DeskBridgeActionButton("重新检测", theme: theme, role: .secondary) {
                        state.updateLoginStatus()
                    }
                }
            }
        }
    }

    private func memoryPrivacyCard(theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("内存优化与隐私")
                        .font(.headline)
                    Spacer()
                    DeskBridgeStatusBadge(
                        text: state.isWithinMemoryBudget
                            ? String(format: "%.1f / %.0f MB 达标", state.memoryFootprintMB, AppState.memoryBudgetLimitMB)
                            : String(format: "%.1f MB 超出预算", state.memoryFootprintMB),
                        tint: state.isWithinMemoryBudget ? .green : .red,
                        theme: theme
                    )
                }

                DeskBridgeFlowLayout(spacing: 8, lineSpacing: 8) {
                    DeskBridgeActionButton("刷新内存读数", theme: theme, role: .secondary) {
                        state.sampleMemoryFootprint()
                    }
                    .controlSize(.small)

                    DeskBridgeActionButton("立即清理非核心缓存", theme: theme, role: .secondary) {
                        state.trimMemoryCaches()
                    }
                    .controlSize(.small)
                }

                Text("• 启动默认静默驻留，关闭主窗口后自动释放可重建缓存。\n• 单键映射使用 hidutil 无需权限；鼠标滚轮与可选组合键按需复用辅助功能权限，关闭组合键时零键盘监听。\n• 配置保存在 ~/Library/Application Support/DeskBridge/（首次自动迁移旧 Winlay 配置）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func themeHint(currentTheme: ResolvedTheme) -> String {
        if AppTheme.supportsLiquidGlass {
            return "当前系统为 \(AppTheme.systemVersionDescription)，支持 macOS 26/27 原生液态玻璃效果；也可切换为「经典无毛玻璃」以还原旧版系统实色卡片布局。"
        }
        return "当前系统为 \(AppTheme.systemVersionDescription)（早于 macOS 26），已自动使用经典无毛玻璃实色布局以节省渲染开销。"
    }
}
