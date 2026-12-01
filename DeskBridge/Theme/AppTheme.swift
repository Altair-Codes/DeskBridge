import SwiftUI

enum ResolvedTheme: Equatable {
    case liquidGlass
    case classic

    var title: String {
        switch self {
        case .liquidGlass: return "液态玻璃"
        case .classic: return "经典无毛玻璃"
        }
    }
}

enum AppTheme {
    static var supportsLiquidGlass: Bool {
        if #available(macOS 26.0, *) {
            return true
        }
        return false
    }

    static var systemVersionDescription: String {
        let ver = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(ver.majorVersion).\(ver.minorVersion)"
    }

    static func resolve(_ preference: ThemePreference) -> ResolvedTheme {
        switch preference {
        case .auto:
            return supportsLiquidGlass ? .liquidGlass : .classic
        case .liquidGlass:
            return supportsLiquidGlass ? .liquidGlass : .classic
        case .classic:
            return .classic
        }
    }
}

struct DeskBridgeCard<Content: View>: View {
    let theme: ResolvedTheme
    @ViewBuilder let content: Content

    init(theme: ResolvedTheme, @ViewBuilder content: () -> Content) {
        self.theme = theme
        self.content = content()
    }

    var body: some View {
        if theme == .liquidGlass {
            liquidSurfaceCard
        } else {
            classicCard
        }
    }

    /// 采用纯 GPU 矢量高光层替代大面积 `.glassEffect` 实时背景折射重采样，消除侧边栏伸缩及窗口缩放时的 5K 帧率骤降。
    private var liquidSurfaceCard: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                shape.fill(Color(nsColor: .controlBackgroundColor).opacity(0.76))
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.55),
                            Color(nsColor: .separatorColor).opacity(0.38)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            )
            .shadow(color: Color.black.opacity(0.035), radius: 6, x: 0, y: 2)
    }

    private var classicCard: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1)
            )
    }
}

struct DeskBridgeGlassContainer<Content: View>: View {
    let theme: ResolvedTheme
    let spacing: CGFloat
    @ViewBuilder let content: Content

    init(theme: ResolvedTheme, spacing: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.theme = theme
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        // 避免大面积嵌套 GlassEffectContainer 引发整页多卡片高频重采样导致 CPU/GPU 飙升
        content
    }
}

struct DeskBridgeActionButton: View {
    enum Role {
        case primary
        case secondary
    }

    let title: String
    let systemImage: String?
    let theme: ResolvedTheme
    let role: Role
    let action: () -> Void

    init(
        _ title: String,
        systemImage: String? = nil,
        theme: ResolvedTheme,
        role: Role = .secondary,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.theme = theme
        self.role = role
        self.action = action
    }

    var body: some View {
        let label = Group {
            if let systemImage {
                Label(title, systemImage: systemImage)
            } else {
                Text(title)
            }
        }

        if theme == .liquidGlass {
            Button(action: action) { label }
                .buttonStyle(DeskBridgeLiquidButtonStyle(role: role))
        } else {
            classicButton(label)
        }
    }

    @ViewBuilder
    private func classicButton<L: View>(_ label: L) -> some View {
        switch role {
        case .primary:
            Button(action: action) { label }
                .buttonStyle(.borderedProminent)
        case .secondary:
            Button(action: action) { label }
                .buttonStyle(.bordered)
        }
    }
}

private struct DeskBridgeLiquidButtonStyle: ButtonStyle {
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled
    let role: DeskBridgeActionButton.Role

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        let isSmall = (controlSize == .small || controlSize == .mini)
        let hPad: CGFloat = isSmall ? 10 : 13
        let vPad: CGFloat = isSmall ? 4.5 : 6.5
        let shape = Capsule(style: .continuous)

        configuration.label
            .font(isSmall ? .caption.weight(.medium) : .subheadline.weight(.medium))
            .foregroundStyle(role == .primary ? Color.white : Color.primary)
            .padding(.horizontal, hPad)
            .padding(.vertical, vPad)
            .background(
                Group {
                    if role == .primary {
                        shape.fill(Color.accentColor.opacity(configuration.isPressed ? 0.84 : 1.0))
                    } else {
                        shape.fill(
                            Color(nsColor: .controlBackgroundColor)
                                .opacity(configuration.isPressed ? 0.95 : 0.82)
                        )
                    }
                }
            )
            .overlay(
                shape.strokeBorder(
                    role == .primary
                        ? Color.white.opacity(0.28)
                        : Color(nsColor: .separatorColor).opacity(0.55),
                    lineWidth: 0.85
                )
            )
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .contentShape(shape)
    }
}

struct DeskBridgeStatusBadge: View {
    let text: String
    let tint: Color
    let theme: ResolvedTheme

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(tint.opacity(theme == .liquidGlass ? 0.14 : 0.12), in: Capsule())
            .overlay(Capsule().stroke(tint.opacity(0.32), lineWidth: 0.75))
    }
}
