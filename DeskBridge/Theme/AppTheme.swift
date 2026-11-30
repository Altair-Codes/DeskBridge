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
            if #available(macOS 26.0, *) {
                content
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                classicCard
            }
        } else {
            classicCard
        }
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
        if theme == .liquidGlass {
            if #available(macOS 26.0, *) {
                GlassEffectContainer(spacing: spacing) {
                    content
                }
            } else {
                content
            }
        } else {
            content
        }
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
            if #available(macOS 26.0, *) {
                switch role {
                case .primary:
                    Button(action: action) { label }
                        .buttonStyle(.glassProminent)
                case .secondary:
                    Button(action: action) { label }
                        .buttonStyle(.glass)
                }
            } else {
                classicButton(label)
            }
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

struct DeskBridgeStatusBadge: View {
    let text: String
    let tint: Color
    let theme: ResolvedTheme

    var body: some View {
        let base = Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)

        if theme == .liquidGlass {
            if #available(macOS 26.0, *) {
                base
                    .glassEffect(.regular.tint(tint.opacity(0.18)), in: Capsule())
            } else {
                classicBadge(base)
            }
        } else {
            classicBadge(base)
        }
    }

    private func classicBadge<V: View>(_ content: V) -> some View {
        content
            .background(tint.opacity(0.12), in: Capsule())
            .overlay(Capsule().stroke(tint.opacity(0.35), lineWidth: 0.75))
    }
}
