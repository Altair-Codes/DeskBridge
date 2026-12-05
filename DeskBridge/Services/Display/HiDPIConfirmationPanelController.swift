import AppKit
import CoreGraphics
import SwiftUI

/// 切换 HiDPI 成功后的 15 秒独立确认浮窗（脱离菜单栏弹出层独立存在）：
/// 若用户未点击「保留当前设置」，倒计时结束或关闭窗口时自动回滚到切换前显示模式。
@MainActor
final class HiDPIConfirmationPanelController {
    fileprivate final class StateModel: ObservableObject {
        @Published var title: String = ""
        @Published var displayName: String = ""
        @Published var modeSummary: String = ""
        @Published var detailMessage: String = ""
        @Published var remainingSeconds: Int = 15
        @Published var isReverting: Bool = false
    }

    private let state = StateModel()
    private var panel: NSPanel?
    private var countdownTimer: Timer?
    private var onRevertHandler: (@MainActor () async -> Void)?

    func present(
        displayID: CGDirectDisplayID,
        displayName: String,
        appliedDescriptor: DisplayModeDescriptor?,
        customTitle: String? = nil,
        customSummary: String? = nil,
        customDetail: String? = nil,
        timeoutSeconds: Int = 15,
        onRevert: @escaping @MainActor () async -> Void
    ) {
        dismissWithoutAction()

        state.displayName = displayName
        state.title = customTitle ?? "确认 \(displayName) 显示效果"
        if let customSummary {
            state.modeSummary = customSummary
        } else if let appliedDescriptor {
            let scaleLabel = appliedDescriptor.isNativeHiDPI ? "HiDPI 2×" : "1×"
            let rateLabel = appliedDescriptor.refreshRate > 0
                ? String(format: " @ %.0fHz", appliedDescriptor.refreshRate.rounded())
                : ""
            state.modeSummary = "\(appliedDescriptor.logicalWidth) × \(appliedDescriptor.logicalHeight)（\(scaleLabel)\(rateLabel) · 渲染缓冲 \(appliedDescriptor.pixelWidth) × \(appliedDescriptor.pixelHeight)）"
        } else {
            state.modeSummary = "原生 HiDPI 已应用"
        }
        state.detailMessage = customDetail ?? "如果发现画面模糊、鼠标变小、桌面整体缩小或明显卡顿，请点「立即还原」，或等待倒计时结束自动恢复原模式。"
        state.remainingSeconds = max(5, timeoutSeconds)
        state.isReverting = false
        onRevertHandler = onRevert

        let rootView = ConfirmationCardView(
            state: state,
            totalSeconds: state.remainingSeconds,
            onKeep: { [weak self] in
                self?.keepCurrentSetting()
            },
            onRevert: { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.revertNow()
                }
            }
        )

        let hosting = NSHostingView(rootView: rootView)
        let cardSize = NSSize(width: 440, height: 196)
        hosting.frame = NSRect(origin: .zero, size: cardSize)

        let panel = ConfirmationPanel(
            contentRect: NSRect(origin: .zero, size: cardSize),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.contentView = hosting

        positionPanel(panel, on: screen(for: displayID) ?? NSScreen.main)
        panel.orderFrontRegardless()
        self.panel = panel

        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleTick()
            }
        }
    }

    func dismissWithoutAction() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        onRevertHandler = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func keepCurrentSetting() {
        dismissWithoutAction()
    }

    private func handleTick() {
        guard !state.isReverting else { return }
        if state.remainingSeconds <= 1 {
            Task { @MainActor [weak self] in
                await self?.revertNow()
            }
        } else {
            state.remainingSeconds -= 1
        }
    }

    private func revertNow() async {
        guard !state.isReverting else { return }
        state.isReverting = true
        countdownTimer?.invalidate()
        countdownTimer = nil

        let handler = onRevertHandler
        onRevertHandler = nil
        await handler?()

        panel?.orderOut(nil)
        panel = nil
    }

    private func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { screen in
            let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return num?.uint32Value == displayID
        }
    }

    private func positionPanel(_ panel: NSPanel, on screen: NSScreen?) {
        guard let screen else {
            panel.center()
            return
        }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let x = visible.midX - size.width / 2.0
        let y = visible.maxY - size.height - 48.0
        panel.setFrameOrigin(NSPoint(x: x, y: max(visible.minY + 24.0, y)))
    }

    private final class ConfirmationPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }
}

private struct ConfirmationCardView: View {
    @ObservedObject var state: HiDPIConfirmationPanelController.StateModel
    let totalSeconds: Int
    let onKeep: () -> Void
    let onRevert: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles.tv")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.tint)

                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title)
                        .font(.headline)
                    Text(state.modeSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Text("\(state.remainingSeconds)s")
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                    .foregroundStyle(state.remainingSeconds <= 5 ? .orange : .secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }

            Text(state.detailMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ProgressView(
                value: Double(max(0, state.remainingSeconds)),
                total: Double(max(1, totalSeconds))
            )
            .tint(state.remainingSeconds <= 5 ? .orange : .accentColor)

            HStack(spacing: 10) {
                Button("立即还原 (\(state.remainingSeconds)s)", action: onRevert)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                    .disabled(state.isReverting)

                Spacer()

                Button("保留当前设置", action: onKeep)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(state.isReverting)
            }
        }
        .padding(16)
        .frame(width: 440)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.24), radius: 18, x: 0, y: 10)
    }
}
