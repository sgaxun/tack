import Foundation
import IOKit.pwr_mgt

final class KeepAwakeController: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "dev.sgaxun.tack.keepawake", qos: .utility)

    private var active = false
    private var mode = "both" // "both" | "system" | "display"
    private var durationMin = 0
    private var expiresAt: Date?

    private var displayAssertionID: IOPMAssertionID = 0
    private var systemAssertionID: IOPMAssertionID = 0
    private var refreshTimer: DispatchSourceTimer?

    var onStatusChange: (@Sendable () -> Void)?

    deinit {
        lock.lock()
        releaseAssertionsLocked()
        stopTimerLocked()
        lock.unlock()
    }

    func setKeepAwake(active: Bool, mode: String, durationMin: Int) {
        let normalizedMode: String
        switch mode {
        case "system", "display", "both":
            normalizedMode = mode
        default:
            normalizedMode = "both"
        }
        let normalizedDuration = max(0, durationMin)

        lock.lock()
        releaseAssertionsLocked()
        stopTimerLocked()

        self.mode = normalizedMode
        self.durationMin = normalizedDuration
        self.active = active
        self.expiresAt = nil

        if active {
            var createdAny = false
            if normalizedMode == "both" || normalizedMode == "display" {
                var id: IOPMAssertionID = 0
                let res = IOPMAssertionCreateWithName(
                    kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    "Tack Keep Awake (Display)" as CFString,
                    &id
                )
                if res == kIOReturnSuccess {
                    displayAssertionID = id
                    createdAny = true
                }
            }
            if normalizedMode == "both" || normalizedMode == "system" {
                var id: IOPMAssertionID = 0
                let res = IOPMAssertionCreateWithName(
                    kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    "Tack Keep Awake (System)" as CFString,
                    &id
                )
                if res == kIOReturnSuccess {
                    systemAssertionID = id
                    createdAny = true
                }
            }
            self.active = createdAny
            if createdAny && normalizedDuration > 0 {
                self.expiresAt = Date().addingTimeInterval(TimeInterval(normalizedDuration * 60))
                startTimerLocked()
            }
        }
        lock.unlock()

        onStatusChange?()
    }

    func getStatus() -> KeepAwakeStatus {
        lock.lock()
        let isActive = active
        let curMode = mode
        let curDuration = durationMin
        let exp = expiresAt
        lock.unlock()

        var remaining = 0
        if isActive, let exp {
            remaining = max(0, Int(ceil(exp.timeIntervalSinceNow)))
        }
        return KeepAwakeStatus(
            active: isActive,
            mode: curMode,
            durationMin: curDuration,
            remainingSec: remaining
        )
    }

    private func startTimerLocked() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 15.0, repeating: 15.0)
        timer.setEventHandler { [weak self] in
            self?.checkExpiration()
        }
        refreshTimer = timer
        timer.resume()
    }

    private func stopTimerLocked() {
        refreshTimer?.cancel()
        refreshTimer = nil
    }

    private func checkExpiration() {
        lock.lock()
        guard active, let exp = expiresAt else {
            lock.unlock()
            return
        }
        if Date() >= exp {
            active = false
            expiresAt = nil
            releaseAssertionsLocked()
            stopTimerLocked()
            lock.unlock()
            onStatusChange?()
            return
        }
        lock.unlock()
        onStatusChange?()
    }

    private func releaseAssertionsLocked() {
        if displayAssertionID != 0 {
            IOPMAssertionRelease(displayAssertionID)
            displayAssertionID = 0
        }
        if systemAssertionID != 0 {
            IOPMAssertionRelease(systemAssertionID)
            systemAssertionID = 0
        }
    }
}
