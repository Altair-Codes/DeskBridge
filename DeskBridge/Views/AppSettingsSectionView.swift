import SwiftUI

struct AppSettingsSectionView: View {
    @Environment(AppState.self) private var state
    @State private var repoDraft = ""

    var body: some View {
        let theme = state.resolvedTheme

        DeskBridgeGlassContainer(theme: theme, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                themeCard(theme: theme)
                updateCard(theme: theme)
                loginCard(theme: theme)
                memoryPrivacyCard(theme: theme)
            }
        }
        .onAppear {
            repoDraft = state.configuration.update.repository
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

    private func updateCard(theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("软件更新（GitHub Releases 热更新）")
                        .font(.headline)
                    Spacer()
                    DeskBridgeStatusBadge(text: "当前 v\(state.currentAppVersion)", tint: .blue, theme: theme)
                }

                HStack(spacing: 8) {
                    Text("GitHub 仓库")
                        .font(.subheadline)
                    TextField("owner/repo", text: $repoDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { state.updateRepository(repoDraft) }
                    DeskBridgeActionButton("保存", theme: theme, role: .secondary) {
                        state.updateRepository(repoDraft)
                    }
                    .controlSize(.small)
                }

                Toggle(
                    "启动时自动后台检查新版本",
                    isOn: Binding(
                        get: { state.configuration.update.autoCheckOnLaunch },
                        set: { state.setAutoCheckUpdate($0) }
                    )
                )

                HStack(spacing: 10) {
                    DeskBridgeActionButton(
                        state.isCheckingUpdate ? "正在检查…" : "检查更新",
                        systemImage: "arrow.triangle.2.circlepath",
                        theme: theme,
                        role: .secondary
                    ) {
                        state.updateRepository(repoDraft)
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

                        HStack(spacing: 10) {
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
                HStack(spacing: 8) {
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
                    Text(String(format: "当前物理内存：%.1f MB", state.memoryFootprintMB))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    DeskBridgeActionButton("刷新内存读数", theme: theme, role: .secondary) {
                        state.sampleMemoryFootprint()
                    }
                    .controlSize(.small)

                    DeskBridgeActionButton("立即清理非核心缓存", theme: theme, role: .secondary) {
                        state.trimMemoryCaches()
                    }
                    .controlSize(.small)
                }

                Text("• 启动默认静默驻留菜单栏，关闭主窗口后自动释放可重建缓存。\n• 鼠标模块仅在启用时请求辅助功能权限且仅订阅滚轮事件，绝不监听键盘按键。\n• 配置保存在 ~/Library/Application Support/DeskBridge/（首次自动迁移旧 Winlay 配置）。")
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
