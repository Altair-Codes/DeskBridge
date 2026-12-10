import SwiftUI

struct SettingsWindowView: View {
    @Environment(AppState.self) private var state
    @State private var widthClass: DeskBridgeWidthClass = .regular

    var body: some View {
        @Bindable var bindableState = state
        let theme = state.resolvedTheme
        let metrics = DeskBridgeLayoutMetrics.forWidthClass(widthClass)

        HStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebarColumn(theme: theme)
                    .frame(width: metrics.sidebarWidth)
                Divider()
                    .opacity(0.55)
            }
            .frame(width: state.isSidebarVisible ? metrics.sidebarWidth + 1 : 0, alignment: .trailing)
            .clipped()
            .opacity(state.isSidebarVisible ? 1 : 0)
            .allowsHitTesting(state.isSidebarVisible)
            .accessibilityHidden(!state.isSidebarVisible)

            ScrollView {
                VStack(alignment: .leading, spacing: metrics.sectionSpacing) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(state.selection?.rawValue ?? SectionID.overview.rawValue)
                            .font(.largeTitle.bold())
                        Spacer(minLength: 8)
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
                    case .fans:
                        FanControlSectionView()
                    case .settings:
                        AppSettingsSectionView()
                    }
                }
                .padding(metrics.pagePadding)
                .frame(maxWidth: metrics.maxReadableWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .geometryGroup()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: DeskBridgeWidthClass.self) { proxy in
                DeskBridgeWidthClass.from(contentWidth: proxy.size.width)
            } action: { _, newClass in
                widthClass = newClass
            }
        }
        .environment(\.deskBridgeLayoutMetrics, metrics)
        .clipped()
        .background(
            theme == .classic
                ? Color(nsColor: .windowBackgroundColor)
                : Color(nsColor: .windowBackgroundColor).opacity(0.96)
        )
        .onAppear { state.setSettingsWindowOpen(true) }
        .onDisappear { state.setSettingsWindowOpen(false) }
        .sheet(isPresented: $bindableState.showingOnboarding) {
            onboardingSheet(theme: theme)
        }
        .alert("启用外接键盘单键映射？", isPresented: $bindableState.confirmingWindowsInSettings) {
            Button("取消", role: .cancel) {}
            Button("启用") { state.applySingleKeyMappings() }
        } message: {
            Text("将向外接键盘写入 \(state.enabledSingleKeyRuleCount) 条自定义单键映射（默认：Alt 变为 Command，Win 变为 Option），内置键盘保持原样，可随时暂停并恢复。")
        }
    }

    private func sidebarColumn(theme: ResolvedTheme) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(SectionID.allCases) { item in
                let isSelected = (state.selection ?? .overview) == item
                Button {
                    state.selection = item
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.icon)
                            .font(.body.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.white : Color.accentColor)
                            .frame(width: 20, alignment: .center)
                        Text(item.rawValue)
                            .font(.body.weight(isSelected ? .medium : .regular))
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? Color.accentColor : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(theme == .liquidGlass ? 0.35 : 0.6))
    }

    private func onboardingSheet(theme: ResolvedTheme) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("欢迎使用 DeskBridge")
                .font(.title.bold())
            Text("DeskBridge 是一款极致轻量的 macOS 菜单栏桌面外设控制中心，统一管理外接显示器、外接键盘与外接鼠标。")
            Text("• 显示器：亮度（原生/DDC/软调光）、刷新率、ColorSync 色彩与通用 HiDPI 增强。\n• 键盘：外接键盘单键与可选组合快捷键自定义映射，带崩溃恢复日志。\n• 鼠标：外接鼠标独立反向滚轮、按需平滑滚动与应用例外（按需授权，不监听键盘）。\n• 温控风扇：实时读取整机温度传感器与风扇转速，支持按温度曲线/恒定转速控温；MacBook Air 自动识别为仅监测。\n• 极低内存：启动静默驻留菜单栏，关闭控台即释放可重建缓存。")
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
