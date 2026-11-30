import SwiftUI

struct SettingsWindowView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var bindableState = state
        let theme = state.resolvedTheme

        NavigationSplitView {
            List(SectionID.allCases, selection: $bindableState.selection) { item in
                Label(item.rawValue, systemImage: item.icon)
                    .tag(item)
            }
            .navigationSplitViewColumnWidth(min: 145, ideal: 175)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(state.selection?.rawValue ?? SectionID.overview.rawValue)
                            .font(.largeTitle.bold())
                        Spacer()
                        DeskBridgeStatusBadge(
                            text: "\(AppTheme.systemVersionDescription) · \(theme.title)",
                            tint: theme == .liquidGlass ? .blue : .secondary,
                            theme: theme
                        )
                    }

                    if let error = state.errorMessage {
                        DeskBridgeCard(theme: theme) {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                        }
                    }

                    switch state.selection ?? .overview {
                    case .overview:
                        OverviewSectionView()
                    case .displays:
                        DisplaySectionView()
                    case .keyboard:
                        KeyboardSectionView()
                    case .mouse:
                        MouseSectionView()
                    case .settings:
                        AppSettingsSectionView()
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(theme == .classic ? Color(nsColor: .windowBackgroundColor) : .clear)
        }
        .onAppear { state.setSettingsWindowOpen(true) }
        .onDisappear { state.setSettingsWindowOpen(false) }
        .sheet(isPresented: $bindableState.showingOnboarding) {
            onboardingSheet(theme: theme)
        }
        .alert("启用 Mac 键位布局？", isPresented: $bindableState.confirmingWindowsInSettings) {
            Button("取消", role: .cancel) {}
            Button("启用") { state.applyWindowsKeyboard() }
        } message: {
            Text("物理 Alt 将变为 Command，物理 Win 将变为 Option，Ctrl 保持 Control。可随时暂停并恢复。")
        }
    }

    private func onboardingSheet(theme: ResolvedTheme) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("欢迎使用 DeskBridge")
                .font(.title.bold())
            Text("DeskBridge 是一款极致轻量的 macOS 菜单栏桌面外设控制中心，统一管理外接显示器、外接键盘与外接鼠标。")
            Text("• 显示器：亮度（原生/DDC/软调光）、刷新率、ColorSync 色彩与通用 HiDPI 增强。\n• 键盘：外接键盘 Mac 键位安全映射与崩溃恢复日志。\n• 鼠标：外接鼠标独立反向滚轮、按需平滑滚动与应用例外（按需授权，绝不监听键盘）。\n• 极低内存：启动静默驻留菜单栏，关闭控台即释放可重建缓存。")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                DeskBridgeActionButton("开始使用", theme: theme, role: .primary) {
                    state.completeOnboarding()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 500)
    }
}
