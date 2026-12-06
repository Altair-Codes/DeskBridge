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

enum DeskBridgeWidthClass: Equatable, Sendable {
    case compact
    case regular
    case wide

    static func from(contentWidth: CGFloat) -> DeskBridgeWidthClass {
        if contentWidth < 680 {
            return .compact
        }
        if contentWidth <= 980 {
            return .regular
        }
        return .wide
    }
}

struct DeskBridgeLayoutMetrics: Equatable, Sendable {
    let widthClass: DeskBridgeWidthClass
    let pagePadding: CGFloat
    let cardPadding: CGFloat
    let sectionSpacing: CGFloat
    let sidebarWidth: CGFloat
    let overviewColumns: Int
    let maxReadableWidth: CGFloat

    static func forWidthClass(_ widthClass: DeskBridgeWidthClass) -> DeskBridgeLayoutMetrics {
        switch widthClass {
        case .compact:
            return DeskBridgeLayoutMetrics(
                widthClass: .compact,
                pagePadding: 16,
                cardPadding: 12,
                sectionSpacing: 12,
                sidebarWidth: 152,
                overviewColumns: 1,
                maxReadableWidth: .infinity
            )
        case .regular:
            return DeskBridgeLayoutMetrics(
                widthClass: .regular,
                pagePadding: 20,
                cardPadding: 15,
                sectionSpacing: 14,
                sidebarWidth: 172,
                overviewColumns: 2,
                maxReadableWidth: .infinity
            )
        case .wide:
            return DeskBridgeLayoutMetrics(
                widthClass: .wide,
                pagePadding: 24,
                cardPadding: 16,
                sectionSpacing: 16,
                sidebarWidth: 184,
                overviewColumns: 2,
                maxReadableWidth: 1120
            )
        }
    }

    static let `default` = DeskBridgeLayoutMetrics.forWidthClass(.regular)
}

private struct DeskBridgeLayoutMetricsKey: EnvironmentKey {
    static let defaultValue: DeskBridgeLayoutMetrics = .default
}

extension EnvironmentValues {
    var deskBridgeLayoutMetrics: DeskBridgeLayoutMetrics {
        get { self[DeskBridgeLayoutMetricsKey.self] }
        set { self[DeskBridgeLayoutMetricsKey.self] = newValue }
    }
}

/// 原生 SwiftUI 流式换行布局：按子视图自然宽度横向排列，超出可用宽度时自动优雅折行，消除不同分辨率下按钮被挤压成两行的问题。
struct DeskBridgeFlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8
    var alignment: VerticalAlignment = .center

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let layout = computeRows(maxWidth: maxWidth, subviews: subviews)
        return layout.totalSize
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        let layout = computeRows(maxWidth: maxWidth, subviews: subviews)

        var y = bounds.minY
        for row in layout.rows {
            var x = bounds.minX
            for item in row.items {
                let yOffset: CGFloat
                switch alignment {
                case .top:
                    yOffset = 0
                case .bottom:
                    yOffset = row.height - item.size.height
                default:
                    yOffset = (row.height - item.size.height) * 0.5
                }
                item.subview.place(
                    at: CGPoint(x: x, y: y + yOffset),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct RowItem {
        let subview: LayoutSubview
        let size: CGSize
    }

    private struct Row {
        var items: [RowItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> (rows: [Row], totalSize: CGSize) {
        guard !subviews.isEmpty else {
            return ([], .zero)
        }

        let limit = (maxWidth.isFinite && maxWidth > 0) ? maxWidth : CGFloat.greatestFiniteMagnitude
        var rows: [Row] = [Row()]
        var maxUsedWidth: CGFloat = 0

        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            if size.width > limit {
                size = subview.sizeThatFits(ProposedViewSize(width: limit, height: nil))
            }
            let currentIdx = rows.count - 1
            let needed = rows[currentIdx].items.isEmpty ? size.width : (rows[currentIdx].width + spacing + size.width)
            if !rows[currentIdx].items.isEmpty && needed > limit {
                maxUsedWidth = max(maxUsedWidth, rows[currentIdx].width)
                rows.append(Row(items: [RowItem(subview: subview, size: size)], width: size.width, height: size.height))
            } else {
                rows[currentIdx].items.append(RowItem(subview: subview, size: size))
                rows[currentIdx].width = needed
                rows[currentIdx].height = max(rows[currentIdx].height, size.height)
            }
        }

        if let last = rows.last {
            maxUsedWidth = max(maxUsedWidth, last.width)
        }
        let totalHeight = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * lineSpacing
        let resolvedWidth = maxWidth.isFinite ? max(maxUsedWidth, min(maxWidth, maxUsedWidth)) : maxUsedWidth
        return (rows, CGSize(width: resolvedWidth, height: totalHeight))
    }
}

struct DeskBridgeCard<Content: View>: View {
    @Environment(\.deskBridgeLayoutMetrics) private var metrics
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
            .padding(metrics.cardPadding)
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
        let compactPad = max(10, metrics.cardPadding - 2)
        return content
            .padding(compactPad)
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
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: true)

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
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: true)
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(tint.opacity(theme == .liquidGlass ? 0.14 : 0.12), in: Capsule())
            .overlay(Capsule().stroke(tint.opacity(0.32), lineWidth: 0.75))
    }
}
