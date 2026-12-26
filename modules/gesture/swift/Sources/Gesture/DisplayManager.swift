import AppKit
import CoreGraphics
import Foundation
import ImageIO
import IOKit

// MARK: - Private Framework Function Types

private typealias DisplayServicesGetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
private typealias DisplayServicesSetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
private typealias DisplayServicesAmbientLightCompensationEnabledFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Bool>) -> Int32
private typealias DisplayServicesEnableAmbientLightCompensationFn = @convention(c) (CGDirectDisplayID, Bool) -> Int32
private typealias CGSConfigureDisplayEnabledFn = @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> CGError
private typealias SLSGetAppearanceThemeLegacyFn = @convention(c) () -> Bool
private typealias SLSSetAppearanceThemeLegacyFn = @convention(c) (Bool) -> Void

private typealias IOAVServiceCreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> UnsafeMutableRawPointer?
private typealias IOAVServiceCreateWithLocationFn = @convention(c) (CFAllocator?, Int32) -> UnsafeMutableRawPointer?
private typealias IOAVServiceReadI2CFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutablePointer<UInt8>, UInt32) -> IOReturn
private typealias IOAVServiceWriteI2CFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutablePointer<UInt8>, UInt32) -> IOReturn

private struct CBBlueLightStatus {
    var active: ObjCBool = false
    var enabled: ObjCBool = false
    var sunSchedulePermitted: ObjCBool = false
    var mode: Int32 = 0
    var fromHour: Int32 = 0
    var fromMinute: Int32 = 0
    var toHour: Int32 = 0
    var toMinute: Int32 = 0
    var disableFlags: UInt64 = 0
    var available: ObjCBool = false
}

// MARK: - DisplayManager

final class DisplayManager: @unchecked Sendable {
    enum DisplayError: Error, LocalizedError {
        case displayNotFound(UInt32)
        case modeNotFound(Int)
        case configurationFailed(CGError)
        case unsupported(String)
        case appleScriptFailed(String)

        var errorDescription: String? {
            switch self {
            case .displayNotFound(let id):
                return "Display \(id) not found"
            case .modeNotFound(let idx):
                return "Display mode index \(idx) not found"
            case .configurationFailed(let err):
                return "Display configuration failed (CGError \(err.rawValue))"
            case .unsupported(let msg):
                return msg
            case .appleScriptFailed(let msg):
                return "AppleScript failed: \(msg)"
            }
        }
    }

    private let lock = NSLock()
    private let ddcQueue = DispatchQueue(label: "dev.sgaxun.tack.display.ddc", qos: .userInitiated)
    private let syncQueue = DispatchQueue(label: "dev.sgaxun.tack.display.sync", qos: .utility)

    // Private framework handles & symbols
    private let displayServicesHandle: UnsafeMutableRawPointer?
    private let dsGetBrightness: DisplayServicesGetBrightnessFn?
    private let dsSetBrightness: DisplayServicesSetBrightnessFn?
    private let dsGetAutoBrightness: DisplayServicesAmbientLightCompensationEnabledFn?
    private let dsSetAutoBrightness: DisplayServicesEnableAmbientLightCompensationFn?

    private let skyLightHandle: UnsafeMutableRawPointer?
    private let cgsConfigureDisplayEnabled: CGSConfigureDisplayEnabledFn?

    private let ioKitHandle: UnsafeMutableRawPointer?
    private let ioavCreateWithService: IOAVServiceCreateWithServiceFn?
    private let ioavCreateWithLocation: IOAVServiceCreateWithLocationFn?
    private let ioavReadI2C: IOAVServiceReadI2CFn?
    private let ioavWriteI2C: IOAVServiceWriteI2CFn?

    private let coreBrightnessHandle: UnsafeMutableRawPointer?
    private let kbClient: NSObject?
    private var lastKeyboardBrightness: Float = 0.5

    // Cached state
    private var cachedModes: [CGDirectDisplayID: [CGDisplayMode]] = [:]
    private var softwareBrightness: [CGDirectDisplayID: Double] = [:]
    private var ddcSupported: [CGDirectDisplayID: Bool] = [:]
    private var ddcLastBrightness: [CGDirectDisplayID: Double] = [:]
    private var ddcLastVolume: [CGDirectDisplayID: Double] = [:]
    private var ddcSupportsVolume: [CGDirectDisplayID: Bool] = [:]
    private var ddcLastProbedAt: [CGDirectDisplayID: Date] = [:]
    private var disabledDisplays: [CGDirectDisplayID: DisplayInfo] = [:]
    private var knownUUIDs: [CGDirectDisplayID: String] = [:]
    private var wallpaperCache: [CGDirectDisplayID: Data] = [:]
    private var brightnessKeyMode: String = "builtin" // "builtin" | "mouse" | "all"
    private var syncExternalBrightness: Bool = false
    private var syncTimer: DispatchSourceTimer?
    private var lastSyncedBuiltInBrightness: Double?

    var onDisplaysChanged: (@Sendable () -> Void)?
    private var reconfigDebounceWorkItem: DispatchWorkItem?

    init() {
        displayServicesHandle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        if let h = displayServicesHandle {
            dsGetBrightness = dlsym(h, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: DisplayServicesGetBrightnessFn.self) }
            dsSetBrightness = dlsym(h, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: DisplayServicesSetBrightnessFn.self) }
            dsGetAutoBrightness = dlsym(h, "DisplayServicesAmbientLightCompensationEnabled").map { unsafeBitCast($0, to: DisplayServicesAmbientLightCompensationEnabledFn.self) }
            dsSetAutoBrightness = dlsym(h, "DisplayServicesEnableAmbientLightCompensation").map { unsafeBitCast($0, to: DisplayServicesEnableAmbientLightCompensationFn.self) }
        } else {
            dsGetBrightness = nil
            dsSetBrightness = nil
            dsGetAutoBrightness = nil
            dsSetAutoBrightness = nil
        }

        skyLightHandle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        if let h = skyLightHandle {
            cgsConfigureDisplayEnabled = dlsym(h, "CGSConfigureDisplayEnabled").map { unsafeBitCast($0, to: CGSConfigureDisplayEnabledFn.self) }
        } else {
            cgsConfigureDisplayEnabled = nil
        }

        ioKitHandle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
        if let h = ioKitHandle {
            ioavCreateWithService = dlsym(h, "IOAVServiceCreateWithService").map { unsafeBitCast($0, to: IOAVServiceCreateWithServiceFn.self) }
            ioavCreateWithLocation = dlsym(h, "IOAVServiceCreateWithLocation").map { unsafeBitCast($0, to: IOAVServiceCreateWithLocationFn.self) }
            ioavReadI2C = dlsym(h, "IOAVServiceReadI2C").map { unsafeBitCast($0, to: IOAVServiceReadI2CFn.self) }
            ioavWriteI2C = dlsym(h, "IOAVServiceWriteI2C").map { unsafeBitCast($0, to: IOAVServiceWriteI2CFn.self) }
        } else {
            ioavCreateWithService = nil
            ioavCreateWithLocation = nil
            ioavReadI2C = nil
            ioavWriteI2C = nil
        }

        coreBrightnessHandle = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        if let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type {
            kbClient = cls.init()
        } else {
            kbClient = nil
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        CGDisplayRegisterReconfigurationCallback(displayReconfigurationCallback, selfPtr)
    }

    deinit {
        syncTimer?.cancel()
        syncTimer = nil
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        CGDisplayRemoveReconfigurationCallback(displayReconfigurationCallback, selfPtr)
        if let h = displayServicesHandle { dlclose(h) }
        if let h = skyLightHandle { dlclose(h) }
        if let h = ioKitHandle { dlclose(h) }
        if let h = coreBrightnessHandle { dlclose(h) }
    }

    // MARK: - Reconfiguration Callback

    fileprivate func handleReconfiguration(flags: CGDisplayChangeSummaryFlags) {
        // Ignore beginConfigurationFlag; act once the configuration has completed.
        if flags.contains(.beginConfigurationFlag) {
            return
        }
        lock.lock()
        ddcLastProbedAt.removeAll()
        wallpaperCache.removeAll()
        reconfigDebounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.onDisplaysChanged?()
        }
        reconfigDebounceWorkItem = item
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    // MARK: - Display Enumeration

    func getDisplays() -> [DisplayInfo] {
        var activeCount: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &activeCount)
        var activeIDs = [CGDirectDisplayID](repeating: 0, count: Int(activeCount))
        if activeCount > 0 {
            CGGetActiveDisplayList(activeCount, &activeIDs, &activeCount)
        }
        let activeSet = Set(activeIDs.prefix(Int(activeCount)))

        var onlineCount: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &onlineCount)
        var onlineIDs = [CGDirectDisplayID](repeating: 0, count: Int(onlineCount))
        if onlineCount > 0 {
            CGGetOnlineDisplayList(onlineCount, &onlineIDs, &onlineCount)
        }
        let onlineList = Array(onlineIDs.prefix(Int(onlineCount)))

        var seenIDs = Set<CGDirectDisplayID>()
        var result: [DisplayInfo] = []

        for id in onlineList {
            seenIDs.insert(id)
            let isActive = activeSet.contains(id) && CGDisplayIsActive(id) != 0
            lock.lock()
            let isSoftDisabled = disabledDisplays[id] != nil
            lock.unlock()
            let enabled = isActive && !isSoftDisabled
            let info = buildDisplayInfo(displayID: id, enabled: enabled)
            if !enabled {
                lock.lock()
                disabledDisplays[id] = info
                lock.unlock()
            }
            result.append(info)
        }
        lock.lock()
        if !wallpaperCache.isEmpty {
            wallpaperCache = wallpaperCache.filter { seenIDs.contains($0.key) }
        }
        lock.unlock()

        // Include soft-disabled displays that disappeared from CGGetOnlineDisplayList
        lock.lock()
        let extraDisabled = disabledDisplays.filter { !seenIDs.contains($0.key) }
        lock.unlock()
        for (_, var info) in extraDisabled {
            info.enabled = false
            info.isMain = false
            result.append(info)
        }

        // Sort: main display first, then built-in, then by originX/originY/displayID
        result.sort { lhs, rhs in
            if lhs.isMain != rhs.isMain { return lhs.isMain }
            if lhs.isBuiltIn != rhs.isBuiltIn { return lhs.isBuiltIn }
            if lhs.originX != rhs.originX { return lhs.originX < rhs.originX }
            if lhs.originY != rhs.originY { return lhs.originY < rhs.originY }
            return lhs.displayID < rhs.displayID
        }

        return result
    }

    private func buildDisplayInfo(displayID: CGDirectDisplayID, enabled: Bool) -> DisplayInfo {
        let isBuiltIn = CGDisplayIsBuiltin(displayID) != 0
        let isMain = enabled && (CGDisplayIsMain(displayID) != 0)
        let uuid = displayUUID(for: displayID)
        let name = displayName(for: displayID, isBuiltIn: isBuiltIn)
        let bounds = CGDisplayBounds(displayID)
        let originX = Int(bounds.origin.x.rounded())
        let originY = Int(bounds.origin.y.rounded())

        let (modes, currentMode) = enumerateModes(for: displayID)
        let width = currentMode?.width ?? Int(bounds.width.rounded())
        let height = currentMode?.height ?? Int(bounds.height.rounded())
        let refreshHz = currentMode?.refreshHz ?? 60.0
        let hiDPI = currentMode?.hiDPI ?? false

        let (brightness, brightnessMode, volume, supportsVolume) = readBrightnessAndVolume(
            displayID: displayID,
            isBuiltIn: isBuiltIn,
            enabled: enabled
        )

        return DisplayInfo(
            displayID: displayID,
            uuid: uuid,
            name: name,
            isBuiltIn: isBuiltIn,
            isMain: isMain,
            enabled: enabled,
            originX: originX,
            originY: originY,
            width: width,
            height: height,
            refreshHz: refreshHz,
            hiDPI: hiDPI,
            brightness: brightness,
            brightnessMode: brightnessMode,
            volume: volume,
            supportsVolume: supportsVolume,
            modes: modes
        )
    }

    private func displayUUID(for displayID: CGDirectDisplayID) -> String {
        if let cfUUID = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() {
            let str = CFUUIDCreateString(kCFAllocatorDefault, cfUUID) as String
            lock.lock()
            knownUUIDs[displayID] = str
            lock.unlock()
            return str
        }
        lock.lock()
        let cached = knownUUIDs[displayID]
        lock.unlock()
        return cached ?? String(displayID)
    }

    private func displayName(for displayID: CGDirectDisplayID, isBuiltIn: Bool) -> String {
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               num.uint32Value == displayID {
                let name = screen.localizedName
                if !name.isEmpty {
                    return name
                }
            }
        }
        return isBuiltIn ? "Built-in Display" : "External Display \(displayID)"
    }

    // MARK: - Modes

    private func enumerateModes(for displayID: CGDirectDisplayID) -> ([DisplayModeInfo], DisplayModeInfo?) {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let cfModes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] else {
            return ([], nil)
        }

        let currentCGMode = CGDisplayCopyDisplayMode(displayID)
        var seenKeys = Set<String>()
        var deduplicatedCGModes: [CGDisplayMode] = []
        var modeInfos: [DisplayModeInfo] = []
        var currentInfo: DisplayModeInfo?

        // Sort candidate modes: higher resolution first, then higher refresh rate, then HiDPI first
        let sorted = cfModes.sorted { a, b in
            if a.width != b.width { return a.width > b.width }
            if a.height != b.height { return a.height > b.height }
            let ra = effectiveRefreshRate(a)
            let rb = effectiveRefreshRate(b)
            if abs(ra - rb) > 0.1 { return ra > rb }
            let ha = a.pixelWidth > a.width
            let hb = b.pixelWidth > b.width
            if ha != hb { return ha }
            return a.pixelWidth > b.pixelWidth
        }

        for mode in sorted {
            let w = mode.width
            let h = mode.height
            let hz = effectiveRefreshRate(mode)
            let hiDPI = mode.pixelWidth > mode.width
            let key = "\(w)x\(h)@\(Int((hz * 100).rounded()))-\(hiDPI ? 1 : 0)"
            if seenKeys.contains(key) { continue }
            seenKeys.insert(key)

            let idx = deduplicatedCGModes.count
            deduplicatedCGModes.append(mode)

            let isCurrent: Bool
            if let cur = currentCGMode {
                isCurrent = (mode.ioDisplayModeID == cur.ioDisplayModeID) ||
                    (mode.width == cur.width &&
                     mode.height == cur.height &&
                     mode.pixelWidth == cur.pixelWidth &&
                     mode.pixelHeight == cur.pixelHeight &&
                     abs(effectiveRefreshRate(mode) - effectiveRefreshRate(cur)) < 0.1)
            } else {
                isCurrent = false
            }

            let info = DisplayModeInfo(
                modeIndex: idx,
                width: w,
                height: h,
                refreshHz: hz,
                hiDPI: hiDPI,
                isCurrent: isCurrent
            )
            if isCurrent {
                currentInfo = info
            }
            modeInfos.append(info)
        }

        lock.lock()
        cachedModes[displayID] = deduplicatedCGModes
        lock.unlock()

        return (modeInfos, currentInfo)
    }

    private func effectiveRefreshRate(_ mode: CGDisplayMode) -> Double {
        let r = mode.refreshRate
        return r > 0 ? r : 60.0
    }

    func setDisplayMode(displayID: CGDirectDisplayID, modeIndex: Int) throws {
        lock.lock()
        var modes = cachedModes[displayID]
        lock.unlock()

        if modes == nil {
            _ = enumerateModes(for: displayID)
            lock.lock()
            modes = cachedModes[displayID]
            lock.unlock()
        }

        guard let modeList = modes, modeIndex >= 0, modeIndex < modeList.count else {
            throw DisplayError.modeNotFound(modeIndex)
        }
        let targetMode = modeList[modeIndex]

        var config: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&config)
        guard beginErr == .success, let cfg = config else {
            throw DisplayError.configurationFailed(beginErr)
        }
        let cfgErr = CGConfigureDisplayWithDisplayMode(cfg, displayID, targetMode, nil)
        guard cfgErr == .success else {
            CGCancelDisplayConfiguration(cfg)
            throw DisplayError.configurationFailed(cfgErr)
        }
        let completeErr = CGCompleteDisplayConfiguration(cfg, .permanently)
        guard completeErr == .success else {
            throw DisplayError.configurationFailed(completeErr)
        }
    }

    // MARK: - Brightness & Volume

    private func readBrightnessAndVolume(
        displayID: CGDirectDisplayID,
        isBuiltIn: Bool,
        enabled: Bool
    ) -> (brightness: Double, brightnessMode: String, volume: Double, supportsVolume: Bool) {
        if !enabled {
            lock.lock()
            let b = softwareBrightness[displayID] ?? ddcLastBrightness[displayID] ?? 1.0
            let v = ddcLastVolume[displayID] ?? 0.5
            let sv = ddcSupportsVolume[displayID] ?? false
            lock.unlock()
            return (b, isBuiltIn ? "native" : "software", v, sv)
        }

        if isBuiltIn {
            if let dsGet = dsGetBrightness {
                var val: Float = 0.5
                if dsGet(displayID, &val) == 0 {
                    return (Double(max(0, min(1, val))), "native", 0.0, false)
                }
            }
            lock.lock()
            let soft = softwareBrightness[displayID] ?? 1.0
            lock.unlock()
            return (soft, "software", 0.0, false)
        }

        // External display: try DDC/CI first
        lock.lock()
        let knownDDC = ddcSupported[displayID]
        let lastProbed = ddcLastProbedAt[displayID]
        let cachedBright = ddcLastBrightness[displayID]
        let cachedVol = ddcLastVolume[displayID]
        let cachedSupportsVol = ddcSupportsVolume[displayID]
        lock.unlock()

        if knownDDC == true, let lastProbed, Date().timeIntervalSince(lastProbed) < 20.0, let cachedBright {
            return (cachedBright, "ddc", cachedVol ?? 0.5, cachedSupportsVol ?? false)
        }

        if knownDDC != false {
            if let (cur, maxVal) = readDDCVCP(displayID: displayID, vcp: 0x10), maxVal > 0 {
                let normalized = Double(cur) / Double(maxVal)
                var volumeVal = cachedVol ?? 0.5
                var hasVolume = cachedSupportsVol ?? false
                if let (vCur, vMax) = readDDCVCP(displayID: displayID, vcp: 0x62), vMax > 0 {
                    volumeVal = Double(vCur) / Double(vMax)
                    hasVolume = true
                }
                lock.lock()
                ddcSupported[displayID] = true
                ddcLastBrightness[displayID] = normalized
                ddcSupportsVolume[displayID] = hasVolume
                if hasVolume { ddcLastVolume[displayID] = volumeVal }
                ddcLastProbedAt[displayID] = Date()
                lock.unlock()
                return (normalized, "ddc", volumeVal, hasVolume)
            } else if knownDDC == true {
                lock.lock()
                ddcLastProbedAt[displayID] = Date()
                lock.unlock()
                return (cachedBright ?? 1.0, "ddc", cachedVol ?? 0.5, cachedSupportsVol ?? false)
            } else if knownDDC == nil {
                lock.lock()
                ddcSupported[displayID] = false
                lock.unlock()
            }
        }

        lock.lock()
        let soft = softwareBrightness[displayID] ?? 1.0
        lock.unlock()
        return (soft, "software", 0.0, false)
    }

    func setDisplayBrightness(displayID: CGDirectDisplayID, level: Double) throws {
        let clamped = max(0.0, min(1.0, level))
        let isBuiltIn = CGDisplayIsBuiltin(displayID) != 0

        if isBuiltIn {
            if let dsSet = dsSetBrightness {
                let res = dsSet(displayID, Float(clamped))
                if res == 0 {
                    return
                }
            }
            // Fallback to software gamma if DisplayServices unavailable
            try applySoftwareBrightness(displayID: displayID, level: clamped)
            return
        }

        // External display: try DDC first unless known unsupported
        lock.lock()
        let knownDDC = ddcSupported[displayID]
        lock.unlock()

        if knownDDC != false {
            if writeDDCVCP(displayID: displayID, vcp: 0x10, value: UInt16((clamped * 100.0).rounded())) {
                lock.lock()
                ddcSupported[displayID] = true
                ddcLastBrightness[displayID] = clamped
                ddcLastProbedAt[displayID] = Date()
                lock.unlock()
                return
            } else {
                lock.lock()
                ddcSupported[displayID] = false
                lock.unlock()
            }
        }

        try applySoftwareBrightness(displayID: displayID, level: clamped)
    }

    private func applySoftwareBrightness(displayID: CGDirectDisplayID, level: Double) throws {
        let clamped = max(0.0, min(1.0, level))
        // Keep gamma max >= 0.08 so the display never becomes completely unreadable
        let gammaMax = CGGammaValue(max(0.08, clamped))
        let err = CGSetDisplayTransferByFormula(
            displayID,
            0.0, gammaMax, 1.0,
            0.0, gammaMax, 1.0,
            0.0, gammaMax, 1.0
        )
        if err != .success {
            throw DisplayError.configurationFailed(err)
        }
        lock.lock()
        softwareBrightness[displayID] = clamped
        lock.unlock()
    }

    func setDisplayVolume(displayID: CGDirectDisplayID, level: Double) throws {
        let clamped = max(0.0, min(1.0, level))
        guard CGDisplayIsBuiltin(displayID) == 0 else {
            throw DisplayError.unsupported("Built-in display volume uses system audio output")
        }
        let vcpValue = UInt16((clamped * 100.0).rounded())
        guard writeDDCVCP(displayID: displayID, vcp: 0x62, value: vcpValue) else {
            throw DisplayError.unsupported("Display \(displayID) does not support DDC/CI volume")
        }
        lock.lock()
        ddcSupportsVolume[displayID] = true
        ddcLastVolume[displayID] = clamped
        ddcLastProbedAt[displayID] = Date()
        lock.unlock()
    }

    // MARK: - Brightness Keys

    func setBrightnessKeyMode(mode: String) {
        lock.lock()
        switch mode {
        case "mouse", "all", "builtin":
            brightnessKeyMode = mode
        default:
            brightnessKeyMode = "builtin"
        }
        lock.unlock()
    }

    func displayWallpaperPNG(displayID: CGDirectDisplayID) -> Data {
        lock.lock()
        if let cached = wallpaperCache[displayID] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }),
        let url = NSWorkspace.shared.desktopImageURL(for: screen) else {
            return Data()
        }

        let png = Self.renderSubsampledWallpaperPNG(from: url)
        if !png.isEmpty {
            lock.lock()
            wallpaperCache[displayID] = png
            lock.unlock()
        }
        return png
    }

    internal static func renderSubsampledWallpaperPNG(from url: URL, targetWidth: Int = 320, targetHeight: Int = 200) -> Data {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceShouldCache: false,
        ]
        let img: NSImage?
        if let src = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary),
           let cgThumb = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOptions as CFDictionary) {
            img = NSImage(cgImage: cgThumb, size: NSSize(width: cgThumb.width, height: cgThumb.height))
        } else {
            img = NSImage(contentsOf: url)
        }
        guard let img else { return Data() }

        let ptSize = NSSize(width: targetWidth, height: targetHeight)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetWidth,
            pixelsHigh: targetHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return Data()
        }
        rep.size = ptSize
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

        let srcSize = img.size
        if srcSize.width > 0 && srcSize.height > 0 {
            let scale = max(ptSize.width / srcSize.width, ptSize.height / srcSize.height)
            let drawW = srcSize.width * scale
            let drawH = srcSize.height * scale
            let drawRect = NSRect(
                x: (ptSize.width - drawW) * 0.5,
                y: (ptSize.height - drawH) * 0.5,
                width: drawW,
                height: drawH
            )
            img.draw(in: drawRect, from: .zero, operation: .copy, fraction: 1.0)
        }
        NSGraphicsContext.restoreGraphicsState()

        return rep.representation(using: .png, properties: [:]) ?? Data()
    }

    func currentBrightnessKeyMode() -> String {
        lock.lock()
        let m = brightnessKeyMode
        lock.unlock()
        return m
    }

    func handleBrightnessKey(up: Bool) {
        let mode = currentBrightnessKeyMode()
        let delta = up ? (1.0 / 16.0) : -(1.0 / 16.0)

        var activeCount: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &activeCount)
        var activeIDs = [CGDirectDisplayID](repeating: 0, count: Int(activeCount))
        if activeCount > 0 {
            CGGetActiveDisplayList(activeCount, &activeIDs, &activeCount)
        }
        let ids = Array(activeIDs.prefix(Int(activeCount)))
        guard !ids.isEmpty else { return }

        let targetIDs: [CGDirectDisplayID]
        switch mode {
        case "all":
            targetIDs = ids
        case "mouse":
            if let cursorID = displayIDUnderMouse(activeIDs: ids) {
                targetIDs = [cursorID]
            } else {
                targetIDs = [CGMainDisplayID()]
            }
        default: // "builtin"
            targetIDs = ids.filter { CGDisplayIsBuiltin($0) != 0 }
        }

        for id in targetIDs {
            let isBuiltIn = CGDisplayIsBuiltin(id) != 0
            let (current, _, _, _) = readBrightnessAndVolume(displayID: id, isBuiltIn: isBuiltIn, enabled: true)
            let next = max(0.0, min(1.0, current + delta))
            try? setDisplayBrightness(displayID: id, level: next)
        }
    }

    private func displayIDUnderMouse(activeIDs: [CGDirectDisplayID]) -> CGDirectDisplayID? {
        let mouseLoc = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            if NSMouseInRect(mouseLoc, screen.frame, false),
               let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                let id = num.uint32Value
                if activeIDs.contains(id) {
                    return id
                }
            }
        }
        return nil
    }

    // MARK: - Arrangement & Main Display & Soft Disconnect

    func setMainDisplay(displayID: CGDirectDisplayID) throws {
        var activeCount: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &activeCount)
        var activeIDs = [CGDirectDisplayID](repeating: 0, count: Int(activeCount))
        if activeCount > 0 {
            CGGetActiveDisplayList(activeCount, &activeIDs, &activeCount)
        }
        let ids = Array(activeIDs.prefix(Int(activeCount)))
        guard ids.contains(displayID) else {
            throw DisplayError.displayNotFound(displayID)
        }

        let targetBounds = CGDisplayBounds(displayID)
        let dx = -Int32(targetBounds.origin.x.rounded())
        let dy = -Int32(targetBounds.origin.y.rounded())

        var config: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&config)
        guard beginErr == .success, let cfg = config else {
            throw DisplayError.configurationFailed(beginErr)
        }

        for id in ids {
            if id == displayID {
                CGConfigureDisplayOrigin(cfg, id, 0, 0)
            } else {
                let b = CGDisplayBounds(id)
                let nx = Int32(b.origin.x.rounded()) + dx
                let ny = Int32(b.origin.y.rounded()) + dy
                CGConfigureDisplayOrigin(cfg, id, nx, ny)
            }
        }

        let completeErr = CGCompleteDisplayConfiguration(cfg, .permanently)
        guard completeErr == .success else {
            throw DisplayError.configurationFailed(completeErr)
        }
    }

    func setDisplayArrangement(items: [DisplayArrangementItem]) throws {
        guard !items.isEmpty else { return }

        var offsetX = 0
        var offsetY = 0
        if let mainItem = items.first(where: { $0.isMain }) {
            offsetX = mainItem.originX
            offsetY = mainItem.originY
        }

        var config: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&config)
        guard beginErr == .success, let cfg = config else {
            throw DisplayError.configurationFailed(beginErr)
        }

        for item in items {
            let nx = Int32(item.originX - offsetX)
            let ny = Int32(item.originY - offsetY)
            CGConfigureDisplayOrigin(cfg, item.displayID, nx, ny)
        }

        let completeErr = CGCompleteDisplayConfiguration(cfg, .permanently)
        guard completeErr == .success else {
            throw DisplayError.configurationFailed(completeErr)
        }
    }

    func setDisplayEnabled(displayID: CGDirectDisplayID, enabled: Bool) throws {
        guard let cgsToggle = cgsConfigureDisplayEnabled else {
            throw DisplayError.unsupported("CGSConfigureDisplayEnabled is not available on this system")
        }

        if !enabled {
            // Snapshot current info before disabling so GetDisplays() keeps showing it
            let snapshot = buildDisplayInfo(displayID: displayID, enabled: false)
            lock.lock()
            disabledDisplays[displayID] = snapshot
            lock.unlock()
        }

        var config: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&config)
        guard beginErr == .success, let cfg = config else {
            throw DisplayError.configurationFailed(beginErr)
        }
        let err = cgsToggle(cfg, displayID, enabled)
        guard err == .success else {
            CGCancelDisplayConfiguration(cfg)
            throw DisplayError.configurationFailed(err)
        }
        let completeErr = CGCompleteDisplayConfiguration(cfg, .permanently)
        guard completeErr == .success else {
            throw DisplayError.configurationFailed(completeErr)
        }

        if enabled {
            lock.lock()
            disabledDisplays.removeValue(forKey: displayID)
            lock.unlock()
        }
    }

    // MARK: - System Visual State (Dark Mode, Night Shift, True Tone)

    func getSystemVisualState() -> SystemVisualState {
        return SystemVisualState(
            darkMode: isDarkModeEnabled(),
            nightShift: isNightShiftEnabled(),
            trueTone: isTrueToneEnabled(),
            autoBrightness: getAutoBrightness(),
            keyboardBacklightOff: isKeyboardBacklightOff()
        )
    }

    private func builtInDisplayID() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        if count > 0 {
            var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
            CGGetOnlineDisplayList(count, &ids, &count)
            for id in ids.prefix(Int(count)) where CGDisplayIsBuiltin(id) != 0 {
                return id
            }
        }
        lock.lock()
        let savedBuiltIn = disabledDisplays.values.first(where: { $0.isBuiltIn })?.displayID
        lock.unlock()
        return savedBuiltIn
    }

    func getAutoBrightness() -> Bool {
        guard let fn = dsGetAutoBrightness, let id = builtInDisplayID() else {
            return false
        }
        var enabled = false
        let rc = fn(id, &enabled)
        return rc == 0 && enabled
    }

    func setAutoBrightness(_ enabled: Bool) throws {
        guard let fn = dsSetAutoBrightness else {
            throw DisplayError.unsupported("Auto-Brightness API is not available")
        }
        guard let id = builtInDisplayID() else {
            throw DisplayError.unsupported("Built-in display not found")
        }
        let rc = fn(id, enabled)
        if rc != 0 {
            throw DisplayError.configurationFailed(CGError(rawValue: rc) ?? .failure)
        }
    }

    private func currentKeyboardBrightness() -> Float? {
        guard let client = kbClient else { return nil }
        let cls: AnyClass = type(of: client)
        let sel = NSSelectorFromString("brightnessForKeyboard:")
        guard let method = class_getInstanceMethod(cls, sel) else { return nil }
        typealias GetFn = @convention(c) (AnyObject, Selector, UInt64) -> Float
        let fn = unsafeBitCast(method_getImplementation(method), to: GetFn.self)
        return fn(client, sel, 1)
    }

    func isKeyboardBacklightOff() -> Bool {
        guard let val = currentKeyboardBrightness() else {
            return false
        }
        return val <= 0.001
    }

    func setSyncExternalBrightness(_ enabled: Bool) {
        lock.lock()
        syncExternalBrightness = enabled
        syncTimer?.cancel()
        syncTimer = nil
        lastSyncedBuiltInBrightness = nil
        if !enabled {
            lock.unlock()
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: syncQueue)
        timer.schedule(deadline: .now(), repeating: 1.5, leeway: .milliseconds(300))
        timer.setEventHandler { [weak self] in
            self?.syncExternalBrightnessTick()
        }
        syncTimer = timer
        lock.unlock()
        timer.resume()
    }

    private func syncExternalBrightnessTick() {
        lock.lock()
        let enabled = syncExternalBrightness
        lock.unlock()
        guard enabled, let getFn = dsGetBrightness else { return }

        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        guard count > 1 else { return }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)

        var builtInID: CGDirectDisplayID?
        var externalIDs: [CGDirectDisplayID] = []
        for id in ids.prefix(Int(count)) {
            if CGDisplayIsBuiltin(id) != 0 {
                builtInID = id
            } else {
                externalIDs.append(id)
            }
        }
        guard let bID = builtInID, !externalIDs.isEmpty else { return }

        var raw: Float = 0
        guard getFn(bID, &raw) == 0 else { return }
        let cur = max(0.0, min(1.0, Double(raw)))

        lock.lock()
        let prev = lastSyncedBuiltInBrightness
        let changed = prev == nil || abs(cur - prev!) >= 0.015
        if changed {
            lastSyncedBuiltInBrightness = cur
        }
        lock.unlock()

        guard changed else { return }
        for extID in externalIDs {
            try? setDisplayBrightness(displayID: extID, level: cur)
        }
        onDisplaysChanged?()
    }

    func setKeyboardBacklightOff(_ off: Bool) throws {
        guard let client = kbClient else {
            throw DisplayError.unsupported("KeyboardBrightnessClient is not available")
        }
        let cls: AnyClass = type(of: client)
        let setSel = NSSelectorFromString("setBrightness:forKeyboard:")
        guard let setMethod = class_getInstanceMethod(cls, setSel) else {
            throw DisplayError.unsupported("KeyboardBrightnessClient.setBrightness:forKeyboard: not found")
        }
        typealias SetFn = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
        let setFn = unsafeBitCast(method_getImplementation(setMethod), to: SetFn.self)

        if off {
            if let cur = currentKeyboardBrightness(), cur > 0.02 {
                lock.lock()
                lastKeyboardBrightness = cur
                lock.unlock()
            }
            let autoSel = NSSelectorFromString("enableAutoBrightness:forKeyboard:")
            if let autoMethod = class_getInstanceMethod(cls, autoSel) {
                typealias AutoFn = @convention(c) (AnyObject, Selector, Bool, UInt64) -> Bool
                let autoFn = unsafeBitCast(method_getImplementation(autoMethod), to: AutoFn.self)
                _ = autoFn(client, autoSel, false, 1)
            }
            _ = setFn(client, setSel, 0.0, 1)
        } else {
            lock.lock()
            let saved = lastKeyboardBrightness
            lock.unlock()
            let target = max(Float(0.25), saved)
            _ = setFn(client, setSel, target, 1)
        }
    }

    func isDarkModeEnabled() -> Bool {
        if let h = skyLightHandle,
           let sym = dlsym(h, "SLSGetAppearanceThemeLegacy") {
            let fn = unsafeBitCast(sym, to: SLSGetAppearanceThemeLegacyFn.self)
            return fn()
        }
        if let val = CFPreferencesCopyValue(
            "AppleInterfaceStyle" as CFString,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? String {
            return val.caseInsensitiveCompare("Dark") == .orderedSame
        }
        return false
    }

    func setDarkMode(enabled: Bool) throws {
        if let h = skyLightHandle,
           let sym = dlsym(h, "SLSSetAppearanceThemeLegacy") {
            let fn = unsafeBitCast(sym, to: SLSSetAppearanceThemeLegacyFn.self)
            fn(enabled)
            return
        }
        let script = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(enabled ? "true" : "false")"
        var errorDict: NSDictionary?
        guard let appleScript = NSAppleScript(source: script) else {
            throw DisplayError.appleScriptFailed("Could not compile AppleScript")
        }
        appleScript.executeAndReturnError(&errorDict)
        if let err = errorDict {
            let msg = (err[NSAppleScript.errorMessage] as? String) ?? "Unknown error"
            throw DisplayError.appleScriptFailed(msg)
        }
    }

    func isNightShiftEnabled() -> Bool {
        guard let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type else {
            return false
        }
        let client = cls.init()
        let sel = NSSelectorFromString("getBlueLightStatus:")
        guard let method = class_getInstanceMethod(cls, sel) else {
            return false
        }
        typealias GetStatusFn = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
        let fn = unsafeBitCast(method_getImplementation(method), to: GetStatusFn.self)
        var status = CBBlueLightStatus()
        let ok = withUnsafeMutablePointer(to: &status) { ptr in
            fn(client, sel, UnsafeMutableRawPointer(ptr))
        }
        guard ok else {
            return false
        }
        return status.enabled.boolValue
    }

    func setNightShift(enabled: Bool) throws {
        guard let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type else {
            throw DisplayError.unsupported("CBBlueLightClient is not available")
        }
        let client = cls.init()
        let sel = NSSelectorFromString("setEnabled:")
        guard let method = class_getInstanceMethod(cls, sel) else {
            throw DisplayError.unsupported("CBBlueLightClient.setEnabled: not found")
        }
        typealias SetEnabledFn = @convention(c) (AnyObject, Selector, Bool) -> Bool
        let fn = unsafeBitCast(method_getImplementation(method), to: SetEnabledFn.self)
        if !fn(client, sel, enabled) {
            throw DisplayError.unsupported("Failed to set Night Shift state")
        }
    }

    func isTrueToneEnabled() -> Bool {
        guard let cls = NSClassFromString("CBTrueToneClient") as? NSObject.Type else {
            return false
        }
        let client = cls.init()
        let selSupported = NSSelectorFromString("supported")
        if let mSup = class_getInstanceMethod(cls, selSupported) {
            typealias BoolFn = @convention(c) (AnyObject, Selector) -> Bool
            let fnSup = unsafeBitCast(method_getImplementation(mSup), to: BoolFn.self)
            if !fnSup(client, selSupported) {
                return false
            }
        }
        let selEnabled = NSSelectorFromString("enabled")
        guard let mEn = class_getInstanceMethod(cls, selEnabled) else {
            return false
        }
        typealias BoolFn = @convention(c) (AnyObject, Selector) -> Bool
        let fnEn = unsafeBitCast(method_getImplementation(mEn), to: BoolFn.self)
        return fnEn(client, selEnabled)
    }

    func setTrueTone(enabled: Bool) throws {
        guard let cls = NSClassFromString("CBTrueToneClient") as? NSObject.Type else {
            throw DisplayError.unsupported("CBTrueToneClient is not available")
        }
        let client = cls.init()
        let selSupported = NSSelectorFromString("supported")
        if let mSup = class_getInstanceMethod(cls, selSupported) {
            typealias BoolFn = @convention(c) (AnyObject, Selector) -> Bool
            let fnSup = unsafeBitCast(method_getImplementation(mSup), to: BoolFn.self)
            if !fnSup(client, selSupported) {
                throw DisplayError.unsupported("True Tone is not supported on this device")
            }
        }
        let selSet = NSSelectorFromString("setEnabled:")
        guard let mSet = class_getInstanceMethod(cls, selSet) else {
            throw DisplayError.unsupported("CBTrueToneClient.setEnabled: not found")
        }
        typealias SetEnabledFn = @convention(c) (AnyObject, Selector, Bool) -> Bool
        let fnSet = unsafeBitCast(method_getImplementation(mSet), to: SetEnabledFn.self)
        if !fnSet(client, selSet, enabled) {
            throw DisplayError.unsupported("Failed to set True Tone state")
        }
    }

    // MARK: - Apple Silicon DDC/CI via IOAVService

    private func findAVService(for displayID: CGDirectDisplayID) -> UnsafeMutableRawPointer? {
        guard let createWithService = ioavCreateWithService else {
            return nil
        }

        // Collect all external DCPAVServiceProxy services
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("DCPAVServiceProxy") else {
            return nil
        }
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard kr == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        // Determine index among external active displays as a fallback matcher
        var onlineCount: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &onlineCount)
        var onlineIDs = [CGDirectDisplayID](repeating: 0, count: Int(onlineCount))
        if onlineCount > 0 {
            CGGetOnlineDisplayList(onlineCount, &onlineIDs, &onlineCount)
        }
        let externalDisplays = onlineIDs.prefix(Int(onlineCount)).filter { CGDisplayIsBuiltin($0) == 0 }
        let targetExternalIndex = externalDisplays.firstIndex(of: displayID) ?? 0

        var externalServices: [UnsafeMutableRawPointer] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }

            let location = IORegistryEntryCreateCFProperty(service, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            if location == "Embedded" {
                continue
            }
            if let av = createWithService(kCFAllocatorDefault, service) {
                externalServices.append(av)
            }
        }

        guard !externalServices.isEmpty else {
            // Fallback: try IOAVServiceCreateWithLocation(kCFAllocatorDefault, 0) if present
            if let createWithLoc = ioavCreateWithLocation {
                return createWithLoc(kCFAllocatorDefault, 0)
            }
            return nil
        }

        let chosenIndex = min(targetExternalIndex, externalServices.count - 1)
        let chosen = externalServices[chosenIndex]
        for (idx, ptr) in externalServices.enumerated() where idx != chosenIndex {
            Unmanaged<AnyObject>.fromOpaque(ptr).release()
        }
        return chosen
    }

    private func readDDCVCP(displayID: CGDirectDisplayID, vcp: UInt8) -> (current: UInt16, max: UInt16)? {
        guard let readI2C = ioavReadI2C, let writeI2C = ioavWriteI2C else {
            return nil
        }
        return ddcQueue.sync {
            guard let avService = findAVService(for: displayID) else {
                return nil
            }
            defer { Unmanaged<AnyObject>.fromOpaque(avService).release() }

            var sendBuf: [UInt8] = [0x82, 0x01, vcp, 0]
            sendBuf[3] = 0x6E ^ 0x51 ^ sendBuf[0] ^ sendBuf[1] ^ sendBuf[2]

            let writeRes = writeI2C(avService, 0x37, 0x51, &sendBuf, UInt32(sendBuf.count))
            guard writeRes == kIOReturnSuccess else {
                return nil
            }

            usleep(15_000)

            var replyBuf = [UInt8](repeating: 0, count: 12)
            let readRes = readI2C(avService, 0x37, 0x51, &replyBuf, UInt32(replyBuf.count))
            guard readRes == kIOReturnSuccess else {
                return nil
            }

            // Validate DDC/CI Get VCP Feature Reply
            guard replyBuf[2] == 0x02, replyBuf[3] == 0x00, replyBuf[4] == vcp else {
                return nil
            }
            let maxVal = (UInt16(replyBuf[6]) << 8) | UInt16(replyBuf[7])
            let curVal = (UInt16(replyBuf[8]) << 8) | UInt16(replyBuf[9])
            return (curVal, maxVal)
        }
    }

    private func writeDDCVCP(displayID: CGDirectDisplayID, vcp: UInt8, value: UInt16) -> Bool {
        guard let writeI2C = ioavWriteI2C else {
            return false
        }
        return ddcQueue.sync {
            guard let avService = findAVService(for: displayID) else {
                return false
            }
            defer { Unmanaged<AnyObject>.fromOpaque(avService).release() }

            let hi = UInt8((value >> 8) & 0xFF)
            let lo = UInt8(value & 0xFF)
            var sendBuf: [UInt8] = [0x84, 0x03, vcp, hi, lo, 0]
            sendBuf[5] = 0x6E ^ 0x51 ^ sendBuf[0] ^ sendBuf[1] ^ sendBuf[2] ^ sendBuf[3] ^ sendBuf[4]

            let res = writeI2C(avService, 0x37, 0x51, &sendBuf, UInt32(sendBuf.count))
            return res == kIOReturnSuccess
        }
    }
}

private func displayReconfigurationCallback(
    _ display: CGDirectDisplayID,
    _ flags: CGDisplayChangeSummaryFlags,
    _ userInfo: UnsafeMutableRawPointer?
) {
    guard let userInfo else { return }
    let manager = Unmanaged<DisplayManager>.fromOpaque(userInfo).takeUnretainedValue()
    manager.handleReconfiguration(flags: flags)
}
