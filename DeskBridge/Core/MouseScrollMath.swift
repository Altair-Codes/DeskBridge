import Foundation

public struct MouseScrollInput: Equatable, Sendable {
    public let deltaY: Double
    public let deltaX: Double
    public let isContinuous: Bool
    public let isShiftPressed: Bool
    public let frontmostBundleID: String?

    public init(
        deltaY: Double,
        deltaX: Double,
        isContinuous: Bool,
        isShiftPressed: Bool,
        frontmostBundleID: String?
    ) {
        self.deltaY = deltaY
        self.deltaX = deltaX
        self.isContinuous = isContinuous
        self.isShiftPressed = isShiftPressed
        self.frontmostBundleID = frontmostBundleID
    }
}

public enum MouseScrollDecision: Equatable, Sendable {
    case passthrough
    case direct(deltaX: Double, deltaY: Double)
    case smoothImpulse(deltaX: Double, deltaY: Double)
}

public enum MouseScrollEngine {
    public static func decide(input: MouseScrollInput, preference: MouseScrollPreference) -> MouseScrollDecision {
        guard preference.enabled else { return .passthrough }
        // 仅处理外接鼠标非连续滚轮，完全保留触控板/Magic Mouse 的系统原生连续手势。
        guard !input.isContinuous else { return .passthrough }
        guard input.deltaX != 0 || input.deltaY != 0 else { return .passthrough }

        if let bundleID = input.frontmostBundleID, !bundleID.isEmpty {
            let lowered = bundleID.lowercased()
            if preference.excludedBundleIDs.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowered }) {
                return .passthrough
            }
        }

        var dx = preference.reverseHorizontal ? -input.deltaX : input.deltaX
        var dy = preference.reverseVertical ? -input.deltaY : input.deltaY

        if preference.shiftHorizontalScroll, input.isShiftPressed, dx == 0, dy != 0 {
            dx = dy
            dy = 0
        }

        let speed = min(max(preference.speedMultiplier, 0.5), 3.0)
        if preference.smoothScrolling {
            let step = min(max(preference.stepSize, 12.0), 96.0)
            return .smoothImpulse(deltaX: dx * step * speed, deltaY: dy * step * speed)
        } else {
            return .direct(deltaX: dx * speed, deltaY: dy * speed)
        }
    }
}

public struct SmoothScrollStep: Equatable, Sendable {
    public let dx: Double
    public let dy: Double
    public let isFinished: Bool

    public init(dx: Double, dy: Double, isFinished: Bool) {
        self.dx = dx
        self.dy = dy
        self.isFinished = isFinished
    }
}

public struct SmoothScrollState: Equatable, Sendable {
    private static let maxRemainingPerAxis: Double = 1800.0
    private static let settleThreshold: Double = 0.35

    public private(set) var remainingX: Double = 0
    public private(set) var remainingY: Double = 0

    public init() {}

    public var isIdle: Bool {
        abs(remainingX) < Self.settleThreshold && abs(remainingY) < Self.settleThreshold
    }

    public mutating func reset() {
        remainingX = 0
        remainingY = 0
    }

    public mutating func addImpulse(dx: Double, dy: Double) {
        guard dx.isFinite, dy.isFinite else { return }

        // 反向滚动时立刻清零旧动量，避免阻尼反向粘滞。
        if dx != 0 {
            if (dx > 0 && remainingX < 0) || (dx < 0 && remainingX > 0) {
                remainingX = 0
            }
            remainingX = clampAxis(remainingX + dx)
        }
        if dy != 0 {
            if (dy > 0 && remainingY < 0) || (dy < 0 && remainingY > 0) {
                remainingY = 0
            }
            remainingY = clampAxis(remainingY + dy)
        }
    }

    public mutating func step(dt: Double, durationMs: Double) -> SmoothScrollStep {
        guard dt > 0, dt.isFinite else {
            return SmoothScrollStep(dx: 0, dy: 0, isFinished: isIdle)
        }

        let clampedDuration = min(max(durationMs, 100.0), 450.0)
        let tau = max(0.03, (clampedDuration / 1000.0) / 3.2)
        let alpha = min(max(1.0 - exp(-dt / tau), 0.01), 1.0)

        let outX = remainingX * alpha
        let outY = remainingY * alpha
        remainingX -= outX
        remainingY -= outY

        let finished = hypot(remainingX, remainingY) < Self.settleThreshold
        if finished {
            let finalX = outX + remainingX
            let finalY = outY + remainingY
            remainingX = 0
            remainingY = 0
            return SmoothScrollStep(dx: finalX, dy: finalY, isFinished: true)
        }
        return SmoothScrollStep(dx: outX, dy: outY, isFinished: false)
    }

    private func clampAxis(_ value: Double) -> Double {
        min(max(value, -Self.maxRemainingPerAxis), Self.maxRemainingPerAxis)
    }
}
