import Foundation
import ObjectiveC.runtime

enum PowerUIBatteryError: LocalizedError {
    case frameworkUnavailable
    case clientInitFailed
    case callFailed(String)

    var errorDescription: String? {
        switch self {
        case .frameworkUnavailable:
            return "PowerUI.framework 不可用。"
        case .clientInitFailed:
            return "无法初始化 PowerUISmartChargeClient。"
        case .callFailed(let msg):
            return msg
        }
    }
}

final class PowerUIBatteryController: @unchecked Sendable {
    private let lock = NSLock()
    private var loaded = false
    private var clientObj: AnyObject?
    private var clientClass: AnyClass?

    private typealias InitFn = @convention(c) (AnyObject, Selector, NSString) -> AnyObject?
    private typealias BoolFn = @convention(c) (AnyObject, Selector) -> Bool
    private typealias IntErrFn = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> UInt
    private typealias SetIntErrFn = @convention(c) (AnyObject, Selector, UInt, UnsafeMutablePointer<NSError?>?) -> Bool
    private typealias ActionErrFn = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> Bool

    private func ensureClient() throws -> (AnyObject, AnyClass) {
        lock.lock()
        defer { lock.unlock() }

        if !loaded {
            loaded = true
            dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI", RTLD_NOW)
            clientClass = NSClassFromString("PowerUISmartChargeClient")
        }
        guard let cls = clientClass else {
            throw PowerUIBatteryError.frameworkUnavailable
        }
        if let existing = clientObj {
            return (existing, cls)
        }
        let allocSel = NSSelectorFromString("alloc")
        let initSel = NSSelectorFromString("initWithClientName:")
        let obj = (cls as AnyObject).perform(allocSel).takeUnretainedValue()
        let imp = class_getMethodImplementation(cls, initSel)
        guard let imp else {
            throw PowerUIBatteryError.clientInitFailed
        }
        let initFn = unsafeBitCast(imp, to: InitFn.self)
        guard let client = initFn(obj, initSel, "dev.sgaxun.tack" as NSString) else {
            throw PowerUIBatteryError.clientInitFailed
        }
        clientObj = client
        return (client, cls)
    }

    func isSupported() -> Bool {
        guard let (client, cls) = try? ensureClient() else {
            return false
        }
        let sel = NSSelectorFromString("isMCLSupported")
        guard let imp = class_getMethodImplementation(cls, sel) else {
            return false
        }
        let fn = unsafeBitCast(imp, to: BoolFn.self)
        return fn(client, sel)
    }

    func getChargeLimit() throws -> Int {
        let (client, cls) = try ensureClient()
        let sel = NSSelectorFromString("getMCLLimitWithError:")
        guard let imp = class_getMethodImplementation(cls, sel) else {
            throw PowerUIBatteryError.callFailed("缺少 getMCLLimitWithError: 方法")
        }
        let fn = unsafeBitCast(imp, to: IntErrFn.self)
        var err: NSError?
        let val = fn(client, sel, &err)
        if let err {
            throw PowerUIBatteryError.callFailed(err.localizedDescription)
        }
        return Int(val)
    }

    func setChargeLimit(_ limit: Int) throws {
        let (client, cls) = try ensureClient()
        let snapped = snapLimit(limit)

        if snapped < 100 {
            let enabled = (try? callAction(client: client, cls: cls, selectorName: "isMCLCurrentlyEnabled:")) ?? false
            if !enabled {
                try callAction(client: client, cls: cls, selectorName: "enableMCL:")
            }
        }
        try callSetLimit(client: client, cls: cls, limit: snapped)
    }

    func temporarilyFullCharge() throws {
        try setChargeLimit(100)
    }

    private func snapLimit(_ limit: Int) -> Int {
        let allowed = [80, 85, 90, 95, 100]
        var best = 80
        var bestDiff = Int.max
        for a in allowed {
            let d = abs(a - limit)
            if d < bestDiff {
                bestDiff = d
                best = a
            }
        }
        return best
    }

    private func callSetLimit(client: AnyObject, cls: AnyClass, limit: Int) throws {
        let sel = NSSelectorFromString("setMCLLimit:error:")
        guard let imp = class_getMethodImplementation(cls, sel) else {
            throw PowerUIBatteryError.callFailed("缺少 setMCLLimit:error: 方法")
        }
        let fn = unsafeBitCast(imp, to: SetIntErrFn.self)
        var err: NSError?
        let ok = fn(client, sel, UInt(limit), &err)
        if let err {
            throw PowerUIBatteryError.callFailed(err.localizedDescription)
        }
        if !ok {
            throw PowerUIBatteryError.callFailed("PowerUI setMCLLimit(\(limit)) 返回 false")
        }
    }

    @discardableResult
    private func callAction(client: AnyObject, cls: AnyClass, selectorName: String) throws -> Bool {
        let sel = NSSelectorFromString(selectorName)
        guard let imp = class_getMethodImplementation(cls, sel) else {
            throw PowerUIBatteryError.callFailed("缺少 \(selectorName) 方法")
        }
        let fn = unsafeBitCast(imp, to: ActionErrFn.self)
        var err: NSError?
        let ok = fn(client, sel, &err)
        if let err {
            throw PowerUIBatteryError.callFailed(err.localizedDescription)
        }
        return ok
    }
}
