import CoreGraphics
import Foundation

internal let kTackSmoothScrollTag: Int64 = 0x5441434B5343524C

internal struct SmoothScrollState {
    private(set) var remainingX: Double = 0
    private(set) var remainingY: Double = 0
    private var fracX: Double = 0
    private var fracY: Double = 0

    mutating func enqueue(dx: Double, dy: Double) {
        if dx != 0 {
            if (remainingX > 0 && dx < 0) || (remainingX < 0 && dx > 0) {
                remainingX = 0
                fracX = 0
            }
            remainingX += dx
        }
        if dy != 0 {
            if (remainingY > 0 && dy < 0) || (remainingY < 0 && dy > 0) {
                remainingY = 0
                fracY = 0
            }
            remainingY += dy
        }
    }

    mutating func reset() {
        remainingX = 0
        remainingY = 0
        fracX = 0
        fracY = 0
    }

    mutating func step(gain: Double = 0.22) -> (dx: Int32, dy: Int32, active: Bool) {
        let stepX = consumeAxis(remaining: &remainingX, frac: &fracX, gain: gain)
        let stepY = consumeAxis(remaining: &remainingY, frac: &fracY, gain: gain)
        let active = remainingX != 0 || remainingY != 0
        return (stepX, stepY, active)
    }

    private func consumeAxis(remaining: inout Double, frac: inout Double, gain: Double) -> Int32 {
        guard remaining != 0 else { return 0 }
        let raw: Double
        if abs(remaining) < 0.6 {
            raw = remaining
            remaining = 0
        } else {
            raw = remaining * gain
            remaining -= raw
        }
        let total = raw + frac
        let intPart = Int32(total.rounded(.towardZero))
        frac = total - Double(intPart)
        if remaining == 0 {
            let tail = Int32(frac.rounded())
            frac = 0
            return intPart + tail
        }
        return intPart
    }
}

internal func computeSmoothWheelPixels(
    deltaAxis1: Int64,
    pointDeltaAxis1: Int64,
    deltaAxis2: Int64,
    pointDeltaAxis2: Int64,
    reverse: Bool,
    speed: Double,
    shiftPressed: Bool
) -> (dx: Double, dy: Double) {
    let mult = (reverse ? -1.0 : 1.0) * (speed > 0 ? speed : 1.0)
    var rawY = pointDeltaAxis1 != 0 ? Double(pointDeltaAxis1) : Double(deltaAxis1) * 12.0
    var rawX = pointDeltaAxis2 != 0 ? Double(pointDeltaAxis2) : Double(deltaAxis2) * 12.0
    if shiftPressed && rawX == 0 && rawY != 0 {
        rawX = rawY
        rawY = 0
    }
    return (rawX * mult, rawY * mult)
}

internal final class SmoothScrollAnimator: @unchecked Sendable {
    private let lock = NSLock()
    private var state = SmoothScrollState()
    private var timer: DispatchSourceTimer?
    private var lastFlags: CGEventFlags = []
    private let queue = DispatchQueue(label: "dev.sgaxun.tack.smoothscroll", qos: .userInteractive)

    func enqueue(dx: Double, dy: Double, flags: CGEventFlags) {
        lock.lock()
        state.enqueue(dx: dx, dy: dy)
        lastFlags = flags
        let needsStart = (timer == nil)
        if needsStart {
            startTimerLocked()
        }
        lock.unlock()
    }

    func reset() {
        lock.lock()
        state.reset()
        stopTimerLocked()
        lock.unlock()
    }

    private func startTimerLocked() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in
            self?.tick()
        }
        timer = t
        t.resume()
    }

    private func stopTimerLocked() {
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        lock.lock()
        let res = state.step()
        let flags = lastFlags
        if !res.active {
            stopTimerLocked()
        }
        lock.unlock()

        guard res.dx != 0 || res.dy != 0 else { return }
        guard let ev = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: res.dy,
            wheel2: res.dx,
            wheel3: 0
        ) else { return }
        ev.flags = flags
        ev.setIntegerValueField(.eventSourceUserData, value: kTackSmoothScrollTag)
        ev.post(tap: .cgSessionEventTap)
    }
}
