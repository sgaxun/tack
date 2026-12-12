import AppKit
import Carbon.HIToolbox
import Foundation
import IOKit.hid
import IOKit.hidsystem

/// Native rollover-safe Hold-Tap ("SpaceFN" / generalized hold-key combo) engine.
/// Intercepts only configured trigger keys inside CGEventTap and attributes events
/// to the most recently active physical keyboard via IOHIDManager when available.
final class HoldComboEngine: @unchecked Sendable {
    private static let syntheticMarker: Int64 = 0x5441434B // "TACK"

    private struct CompiledRule {
        let deviceProduct: String
        let triggerCode: CGKeyCode
        let comboCode: CGKeyCode
        let actionType: String
        let action: String
        let repeatEnabled: Bool
    }

    private enum State {
        case idle
        case pending(
            triggerCode: CGKeyCode,
            triggerDownTimeNs: UInt64,
            deviceProduct: String,
            pendingComboCode: CGKeyCode?,
            pendingComboRule: CompiledRule?
        )
        case active(
            triggerCode: CGKeyCode,
            deviceProduct: String
        )
    }

    private let lock = NSLock()
    private var paused: Bool = false
    private var thresholdNs: UInt64 = 200_000_000
    private var excludedBundleIDs: Set<String> = []
    private var rulesByTrigger: [CGKeyCode: [CompiledRule]] = [:]
    private var state: State = .idle

    // Per-device attribution via IOHIDManager
    private var hidManager: IOHIDManager?
    private var hidThread: Thread?
    private var hidRunLoop: CFRunLoop?
    private var lastDeviceProduct: String = ""
    private var lastDeviceTimeNs: UInt64 = 0

    private let actionQueue = DispatchQueue(label: "dev.sgaxun.tack.holdcombo.action", qos: .userInteractive)

    func updateConfig(_ cfg: HoldComboConfigNative) {
        let clampedMs = max(100, min(500, cfg.thresholdMs == 0 ? 200 : cfg.thresholdMs))
        var grouped: [CGKeyCode: [CompiledRule]] = [:]
        for r in cfg.rules {
            guard let tCode = MacGestureService.virtualKeyCode(for: r.triggerKey),
                  let cCode = MacGestureService.virtualKeyCode(for: r.comboKey),
                  tCode != cCode else {
                continue
            }
            let compiled = CompiledRule(
                deviceProduct: r.deviceProduct,
                triggerCode: tCode,
                comboCode: cCode,
                actionType: r.actionType,
                action: r.action,
                repeatEnabled: r.`repeat`
            )
            grouped[tCode, default: []].append(compiled)
        }

        lock.lock()
        thresholdNs = UInt64(clampedMs) * 1_000_000
        excludedBundleIDs = Set(cfg.excludedBundleIDs.filter { !$0.isEmpty })
        rulesByTrigger = grouped
        let hasRules = !grouped.isEmpty
        if !hasRules {
            state = .idle
        }
        lock.unlock()

        if hasRules {
            ensureHIDStarted()
        }
    }

    func setPaused(_ paused: Bool) {
        lock.lock()
        self.paused = paused
        if paused {
            state = .idle
        }
        lock.unlock()
    }

    func stop() {
        lock.lock()
        state = .idle
        let rl = hidRunLoop
        let mgr = hidManager
        hidRunLoop = nil
        hidManager = nil
        hidThread = nil
        lock.unlock()

        if let rl {
            CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) {
                if let mgr {
                    IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.commonModes.rawValue)
                    IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
                }
                CFRunLoopStop(rl)
            }
            CFRunLoopWakeUp(rl)
        }
    }

    /// Returns `nil` when the event is swallowed by the state machine, or the original event to pass through.
    /// The second tuple element indicates whether this engine handled the event (so caller skips further processing).
    func handleEvent(
        type: CGEventType,
        event: CGEvent,
        frontBundleID: String,
        service: MacGestureService
    ) -> (handled: Bool, passEvent: Unmanaged<CGEvent>?) {
        guard type == .keyDown || type == .keyUp else {
            return (false, Unmanaged.passUnretained(event))
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker {
            return (false, Unmanaged.passUnretained(event))
        }

        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let mods = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate])
        let nowNs = DispatchTime.now().uptimeNanoseconds

        lock.lock()
        if paused || rulesByTrigger.isEmpty {
            lock.unlock()
            return (false, Unmanaged.passUnretained(event))
        }
        if !frontBundleID.isEmpty && excludedBundleIDs.contains(frontBundleID) {
            if case .pending(let tCode, _, _, _, _) = state, type == .keyUp, keyCode == tCode {
                state = .idle
            } else if case .active(let tCode, _) = state, type == .keyUp, keyCode == tCode {
                state = .idle
            }
            lock.unlock()
            return (false, Unmanaged.passUnretained(event))
        }

        switch state {
        case .idle:
            guard type == .keyDown, !isRepeat, mods.isEmpty,
                  let candidates = rulesByTrigger[keyCode], !candidates.isEmpty else {
                lock.unlock()
                return (false, Unmanaged.passUnretained(event))
            }
            let devProd = resolveActiveDeviceLocked(nowNs: nowNs, candidates: candidates)
            guard !devProd.isEmpty || lastDeviceTimeNs == 0 else {
                // Another physical keyboard (without hold-combo enabled) pressed this key.
                lock.unlock()
                return (false, Unmanaged.passUnretained(event))
            }
            state = .pending(
                triggerCode: keyCode,
                triggerDownTimeNs: nowNs,
                deviceProduct: devProd,
                pendingComboCode: nil,
                pendingComboRule: nil
            )
            lock.unlock()
            return (true, nil)

        case .pending(let triggerCode, let downNs, let devProd, let pendingComboCode, let pendingComboRule):
            if type == .keyDown {
                if keyCode == triggerCode {
                    // Ignore auto-repeat of trigger while pending
                    lock.unlock()
                    return (true, nil)
                }
                if let rule = findRuleLocked(triggerCode: triggerCode, comboCode: keyCode, deviceProduct: devProd) {
                    let elapsed = nowNs >= downNs ? (nowNs - downNs) : 0
                    if elapsed >= thresholdNs {
                        // Held past threshold: immediately enter active & fire action
                        state = .active(triggerCode: triggerCode, deviceProduct: devProd)
                        lock.unlock()
                        dispatchAction(rule, service: service)
                        return (true, nil)
                    } else if pendingComboCode == nil {
                        // Fast nested tap candidate: wait to see if combo releases before trigger
                        state = .pending(
                            triggerCode: triggerCode,
                            triggerDownTimeNs: downNs,
                            deviceProduct: devProd,
                            pendingComboCode: keyCode,
                            pendingComboRule: rule
                        )
                        lock.unlock()
                        return (true, nil)
                    } else {
                        // Already have a pending combo key; flush everything as normal typing
                        state = .idle
                        lock.unlock()
                        postSyntheticKey(triggerCode, keyDown: true)
                        if let pc = pendingComboCode {
                            postSyntheticKey(pc, keyDown: true)
                        }
                        return (false, Unmanaged.passUnretained(event))
                    }
                } else {
                    // Unmapped key pressed while trigger held -> flush trigger + pending combo as normal typing
                    state = .idle
                    lock.unlock()
                    postSyntheticKey(triggerCode, keyDown: true)
                    if let pc = pendingComboCode {
                        postSyntheticKey(pc, keyDown: true)
                    }
                    return (false, Unmanaged.passUnretained(event))
                }
            } else {
                // keyUp while pending
                if let pc = pendingComboCode, let pRule = pendingComboRule, keyCode == pc {
                    // Combo key released BEFORE trigger -> nested tap! Enter active & fire action
                    state = .active(triggerCode: triggerCode, deviceProduct: devProd)
                    lock.unlock()
                    dispatchAction(pRule, service: service)
                    return (true, nil)
                }
                if keyCode == triggerCode {
                    // Trigger released before combo key -> normal typing (short tap + rollover)
                    state = .idle
                    lock.unlock()
                    postSyntheticKey(triggerCode, keyDown: true)
                    if let pc = pendingComboCode {
                        postSyntheticKey(pc, keyDown: true)
                    }
                    postSyntheticKey(triggerCode, keyDown: false)
                    return (true, nil)
                }
                lock.unlock()
                return (false, Unmanaged.passUnretained(event))
            }

        case .active(let triggerCode, let devProd):
            if type == .keyUp && keyCode == triggerCode {
                state = .idle
                lock.unlock()
                return (true, nil)
            }
            if type == .keyDown {
                if keyCode == triggerCode {
                    lock.unlock()
                    return (true, nil)
                }
                if let rule = findRuleLocked(triggerCode: triggerCode, comboCode: keyCode, deviceProduct: devProd) {
                    if !isRepeat || rule.repeatEnabled {
                        lock.unlock()
                        dispatchAction(rule, service: service)
                        return (true, nil)
                    }
                    lock.unlock()
                    return (true, nil)
                }
                // Unmapped key while trigger is active: pass through without trigger
                lock.unlock()
                return (false, Unmanaged.passUnretained(event))
            }
            // keyUp for mapped combo keys while active: swallow
            if findRuleLocked(triggerCode: triggerCode, comboCode: keyCode, deviceProduct: devProd) != nil {
                lock.unlock()
                return (true, nil)
            }
            lock.unlock()
            return (false, Unmanaged.passUnretained(event))
        }
    }

    private func resolveActiveDeviceLocked(nowNs: UInt64, candidates: [CompiledRule]) -> String {
        if lastDeviceTimeNs > 0 && nowNs >= lastDeviceTimeNs && (nowNs - lastDeviceTimeNs) < 120_000_000 {
            let prod = lastDeviceProduct
            if candidates.contains(where: { $0.deviceProduct == prod }) {
                return prod
            }
            return ""
        }
        // Fallback if IOHIDManager didn't report (e.g. no Input Monitoring): match any configured device
        return candidates.first?.deviceProduct ?? ""
    }

    private func findRuleLocked(triggerCode: CGKeyCode, comboCode: CGKeyCode, deviceProduct: String) -> CompiledRule? {
        guard let list = rulesByTrigger[triggerCode] else { return nil }
        if !deviceProduct.isEmpty {
            return list.first(where: { $0.comboCode == comboCode && $0.deviceProduct == deviceProduct })
        }
        return list.first(where: { $0.comboCode == comboCode })
    }

    private func postSyntheticKey(_ keyCode: CGKeyCode, keyDown: Bool) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let ev = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: keyDown) else {
            return
        }
        ev.setIntegerValueField(.eventSourceUserData, value: Self.syntheticMarker)
        ev.post(tap: .cghidEventTap)
    }

    private func dispatchAction(_ rule: CompiledRule, service: MacGestureService) {
        actionQueue.async {
            switch rule.actionType {
            case "media":
                Self.postMediaKey(rule.action)
            case "system":
                try? service.performSystemAction(action: rule.action)
            case "shortcut":
                let parts = rule.action.split(separator: "+").map { String($0) }
                guard let key = parts.last, !key.isEmpty else { return }
                var cmd = false
                var opt = false
                var ctrl = false
                var shift = false
                for mod in parts.dropLast() {
                    switch mod.lowercased() {
                    case "super", "cmd", "command": cmd = true
                    case "alt", "opt", "option": opt = true
                    case "ctrl", "control": ctrl = true
                    case "shift": shift = true
                    default: break
                    }
                }
                try? service.sendShortcut(key: key, cmd: cmd, opt: opt, ctrl: ctrl, shift: shift)
            default:
                break
            }
        }
    }

    private static func postMediaKey(_ id: String) {
        let nxKey: Int32
        switch id {
        case "volume_up": nxKey = 0         // NX_KEYTYPE_SOUND_UP
        case "volume_down": nxKey = 1       // NX_KEYTYPE_SOUND_DOWN
        case "brightness_up": nxKey = 2     // NX_KEYTYPE_BRIGHTNESS_UP
        case "brightness_down": nxKey = 3   // NX_KEYTYPE_BRIGHTNESS_DOWN
        case "mute": nxKey = 7              // NX_KEYTYPE_MUTE
        case "play_pause": nxKey = 16       // NX_KEYTYPE_PLAY
        case "next_track": nxKey = 17       // NX_KEYTYPE_NEXT
        case "prev_track": nxKey = 18       // NX_KEYTYPE_PREVIOUS
        case "illumination_up": nxKey = 21  // NX_KEYTYPE_ILLUMINATION_UP
        case "illumination_down": nxKey = 22 // NX_KEYTYPE_ILLUMINATION_DOWN
        default: return
        }

        var postedHID = false
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        if service != 0 {
            var connect: io_connect_t = 0
            let kr = IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect)
            IOObjectRelease(service)
            if kr == KERN_SUCCESS {
                let loc = IOGPoint(x: 0, y: 0)
                var downEv = NXEventData()
                downEv.compound.subType = Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS)
                downEv.compound.misc.L.0 = (nxKey << 16) | (0xA << 8)
                let kr1 = IOHIDPostEvent(connect, UInt32(NX_SYSDEFINED), loc, &downEv, UInt32(kNXEventDataVersion), 0, 0)

                var upEv = NXEventData()
                upEv.compound.subType = Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS)
                upEv.compound.misc.L.0 = (nxKey << 16) | (0xB << 8)
                let kr2 = IOHIDPostEvent(connect, UInt32(NX_SYSDEFINED), loc, &upEv, UInt32(kNXEventDataVersion), 0, 0)

                IOServiceClose(connect)
                postedHID = (kr1 == KERN_SUCCESS && kr2 == KERN_SUCCESS)
            }
        }
        if postedHID {
            return
        }

        let send = { (down: Bool) in
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = Int((nxKey << 16) | ((down ? 0xA : 0xB) << 8))
            if let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            ) {
                ev.cgEvent?.post(tap: .cghidEventTap)
            }
        }
        DispatchQueue.main.async {
            send(true)
            send(false)
        }
    }

    // MARK: - IOHIDManager Per-Device Attribution

    private func ensureHIDStarted() {
        lock.lock()
        let alreadyStarted = (hidManager != nil)
        lock.unlock()
        if alreadyStarted { return }

        let thread = Thread { [weak self] in
            guard let self else { return }
            let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            let match: [String: Any] = [
                kIOHIDDeviceUsagePageKey as String: kHIDPage_GenericDesktop,
                kIOHIDDeviceUsageKey as String: kHIDUsage_GD_Keyboard,
            ]
            IOHIDManagerSetDeviceMatching(mgr, match as CFDictionary)

            let ctx = Unmanaged.passUnretained(self).toOpaque()
            IOHIDManagerRegisterInputValueCallback(mgr, { context, _, sender, _ in
                guard let context, let sender else { return }
                let engine = Unmanaged<HoldComboEngine>.fromOpaque(context).takeUnretainedValue()
                let dev = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
                let prod = ((IOHIDDeviceGetProperty(dev, kIOHIDProductKey as CFString) as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !prod.isEmpty else { return }
                let now = DispatchTime.now().uptimeNanoseconds
                engine.lock.lock()
                engine.lastDeviceProduct = prod
                engine.lastDeviceTimeNs = now
                engine.lock.unlock()
            }, ctx)

            guard let rl = CFRunLoopGetCurrent() else { return }
            IOHIDManagerScheduleWithRunLoop(mgr, rl, CFRunLoopMode.commonModes.rawValue)
            _ = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))

            self.lock.lock()
            self.hidManager = mgr
            self.hidRunLoop = rl
            self.lock.unlock()

            CFRunLoopRun()
        }
        thread.name = "dev.sgaxun.tack.holdcombo.hid"
        lock.lock()
        hidThread = thread
        lock.unlock()
        thread.start()
    }
}
