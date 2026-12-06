import Foundation

public struct MouseScrollInput: Equatable, Sendable {
    public let deltaY: Double
    public let deltaX: Double
    public let isContinuous: Bool
    public let isShiftPressed: Bool
    public let frontmostBundleID: String?
    public let scrollPhase: Int64?
    public let momentumPhase: Int64?
    public let pointDeltaX: Double
    public let pointDeltaY: Double
    public let isZoomModifierPressed: Bool

    public init(
        deltaY: Double,
        deltaX: Double,
        isContinuous: Bool,
        isShiftPressed: Bool,
        frontmostBundleID: String?,
        scrollPhase: Int64? = nil,
        momentumPhase: Int64? = nil,
        pointDeltaX: Double = 0,
        pointDeltaY: Double = 0,
        isZoomModifierPressed: Bool = false
    ) {
        self.deltaY = deltaY
        self.deltaX = deltaX
        self.isContinuous = isContinuous
        self.isShiftPressed = isShiftPressed
        self.frontmostBundleID = frontmostBundleID
        self.scrollPhase = scrollPhase
        self.momentumPhase = momentumPhase
        self.pointDeltaX = pointDeltaX
        self.pointDeltaY = pointDeltaY
        self.isZoomModifierPressed = isZoomModifierPressed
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

        // 区分 Mac 触控板/Magic Mouse 与高精度无级外接鼠标：
        // 触控板事件必带 scrollPhase 或 momentumPhase；无相位标志的高精度连续外接鼠标（如 MX Master）仍由本引擎接管。
        let isTrackpadGesture: Bool
        if input.scrollPhase == nil && input.momentumPhase == nil {
            isTrackpadGesture = input.isContinuous
        } else {
            isTrackpadGesture = input.isContinuous && ((input.scrollPhase ?? 0) != 0 || (input.momentumPhase ?? 0) != 0)
        }
        guard !isTrackpadGesture else { return .passthrough }

        // 按住 Cmd/Ctrl 进行页面或画布缩放时直接原样放行，防止吞掉或失真缩放手势。
        if input.isZoomModifierPressed {
            return .passthrough
        }

        let hasDelta = input.deltaX != 0 || input.deltaY != 0 || input.pointDeltaX != 0 || input.pointDeltaY != 0
        guard hasDelta else { return .passthrough }

        if let bundleID = input.frontmostBundleID, !bundleID.isEmpty {
            let lowered = bundleID.lowercased()
            if preference.excludedBundleIDs.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowered }) {
                return .passthrough
            }
        }

        let isContinuousExternalMouse = input.isContinuous
        let baseX: Double = (isContinuousExternalMouse && abs(input.pointDeltaX) > 0.001)
            ? input.pointDeltaX / 10.0
            : input.deltaX
        let baseY: Double = (isContinuousExternalMouse && abs(input.pointDeltaY) > 0.001)
            ? input.pointDeltaY / 10.0
            : input.deltaY

        var dx = preference.reverseHorizontal ? -baseX : baseX
        var dy = preference.reverseVertical ? -baseY : baseY

        if preference.shiftHorizontalScroll, input.isShiftPressed {
            if dx == 0, dy != 0 {
                dx = dy
                dy = 0
            } else if dy == 0, dx != 0 {
                // macOS 部分路径会提前把 Shift+纵滚转为 deltaX；补齐与纵滚反向一致的符号逻辑
                dx = preference.reverseVertical ? -dx : dx
            }
        }

        let speed = min(max(preference.speedMultiplier, 0.5), 3.0)
        if preference.smoothScrolling {
            if isContinuousExternalMouse {
                let pixelX = (abs(input.pointDeltaX) > 0.001 ? input.pointDeltaX : baseX * 10.0)
                let pixelY = (abs(input.pointDeltaY) > 0.001 ? input.pointDeltaY : baseY * 10.0)
                var px = preference.reverseHorizontal ? -pixelX : pixelX
                var py = preference.reverseVertical ? -pixelY : pixelY
                if preference.shiftHorizontalScroll, input.isShiftPressed {
                    if px == 0, py != 0 {
                        px = py
                        py = 0
                    } else if py == 0, px != 0 {
                        px = preference.reverseVertical ? -px : px
                    }
                }
                return .smoothImpulse(deltaX: px * speed, deltaY: py * speed)
            }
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
    public let emitIntX: Int32
    public let emitIntY: Int32
    public let isFinished: Bool

    public init(
        dx: Double,
        dy: Double,
        isFinished: Bool,
        emitIntX: Int32? = nil,
        emitIntY: Int32? = nil
    ) {
        self.dx = dx
        self.dy = dy
        self.isFinished = isFinished
        self.emitIntX = emitIntX ?? Int32(dx.rounded())
        self.emitIntY = emitIntY ?? Int32(dy.rounded())
    }
}

public struct SmoothScrollState: Equatable, Sendable {
    private static let maxRemainingPerAxis: Double = 1800.0
    private static let settleThreshold: Double = 0.35

    public private(set) var remainingX: Double = 0
    public private(set) var remainingY: Double = 0
    private var carryX: Double = 0
    private var carryY: Double = 0

    public init() {}

    public var isIdle: Bool {
        abs(remainingX) < Self.settleThreshold && abs(remainingY) < Self.settleThreshold
    }

    public mutating func reset() {
        remainingX = 0
        remainingY = 0
        carryX = 0
        carryY = 0
    }

    public mutating func addImpulse(dx: Double, dy: Double) {
        guard dx.isFinite, dy.isFinite else { return }

        // 反向滚动时立刻清零旧动量与亚像素余数，避免阻尼反向粘滞。
        if dx != 0 {
            if (dx > 0 && remainingX < 0) || (dx < 0 && remainingX > 0) {
                remainingX = 0
                carryX = 0
            }
            remainingX = clampAxis(remainingX + dx)
        }
        if dy != 0 {
            if (dy > 0 && remainingY < 0) || (dy < 0 && remainingY > 0) {
                remainingY = 0
                carryY = 0
            }
            remainingY = clampAxis(remainingY + dy)
        }
    }

    public mutating func step(dt: Double, durationMs: Double) -> SmoothScrollStep {
        guard dt > 0, dt.isFinite else {
            return SmoothScrollStep(dx: 0, dy: 0, isFinished: isIdle, emitIntX: 0, emitIntY: 0)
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
            let totalX = carryX + finalX
            let totalY = carryY + finalY
            let intX = Int32(totalX.rounded())
            let intY = Int32(totalY.rounded())
            remainingX = 0
            remainingY = 0
            carryX = 0
            carryY = 0
            return SmoothScrollStep(dx: finalX, dy: finalY, isFinished: true, emitIntX: intX, emitIntY: intY)
        }

        carryX += outX
        carryY += outY
        let intX = Int32(carryX.rounded(.towardZero))
        let intY = Int32(carryY.rounded(.towardZero))
        carryX -= Double(intX)
        carryY -= Double(intY)
        return SmoothScrollStep(dx: outX, dy: outY, isFinished: false, emitIntX: intX, emitIntY: intY)
    }

    private func clampAxis(_ value: Double) -> Double {
        min(max(value, -Self.maxRemainingPerAxis), Self.maxRemainingPerAxis)
    }
}
