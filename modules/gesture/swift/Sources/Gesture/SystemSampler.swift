import Foundation
import IOKit
import SystemConfiguration

struct ProcessIdentity: Hashable {
    let pid: pid_t
    let start: UInt64

    static func startTime(_ info: proc_bsdinfo) -> UInt64 {
        info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec
    }

    func isCurrent() -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        return pid > 0 && start > 0 &&
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size &&
            Self.startTime(info) == start
    }
}

struct ProcessUsage: Equatable {
    let identity: ProcessIdentity
    var name: String
    var memory: Double
    var cpu: Double
}

struct SystemSample {
    var chip = ""
    var uptime = 0
    var cores: [Double] = []
    var coreLayout: String?
    var gpu: Int?
    var gpuCores: Int?
    var memory: Double?
    var total = Double(ProcessInfo.processInfo.physicalMemory)
    var pressure = ""
    var disk: (free: Double, total: Double)?
    var network = ""
    var rates: (down: Double, up: Double)?
    var sensors: MonitorSensors?
    var processes: [ProcessUsage] = []
    var hasProcessDelta = false
    /// Top resident-memory processes from the same scan as `processes`.
    var memoryProcesses: [ProcessUsage] = []
    /// App (anonymous minus purgeable), wired and compressor bytes.
    var memoryParts: (app: Double, wired: Double, compressed: Double)?
    /// Apple Silicon lists efficiency cores first in host_processor_info.
    var efficiencyCores: Int?
}

// Confined to the monitor's serial queue. Recreate on each visit so elapsed
// time never includes periods when the panel was closed.
final class SystemSampler {
    private let host = mach_host_self()
    private var acceleratorService: io_service_t = 0
    private lazy var dynamicStore: SCDynamicStore? = SCDynamicStoreCreate(
        nil,
        "dev.sgaxun.tack.SystemSampler" as CFString,
        nil,
        nil
    )
    private var cachedPrimaryInterface: (name: String?, updatedAt: Double)?
    private static let primaryInterfaceTTL: Double = 5.0

    deinit {
        mach_port_deallocate(mach_task_self_, host)
        if acceleratorService != 0 {
            IOObjectRelease(acceleratorService)
        }
    }
    private var sample = SystemSample()
    private var previousCPU: [UInt32] = []
    private var traffic: (name: String, rx: UInt64, tx: UInt64, time: Double)?
    private var tasks: [pid_t: (start: UInt64, ticks: UInt64)] = [:]
    private var processTime: Double?
    private var processClock: UInt64?
    private var lastDisk = -Double.infinity
    private var interfaceTypes: [String: String] = [:]

    func collect(readSensors: (@Sendable () -> MonitorSensors)?) -> SystemSample {
        let now = ProcessInfo.processInfo.systemUptime
        if sample.chip.isEmpty {
            var name = [CChar](repeating: 0, count: 128)
            var size = name.count
            sample.chip = sysctlbyname("machdep.cpu.brand_string", &name, &size, nil, 0) == 0
                ? String(cString: name) : "Mac"
            var performance: Int32 = 0, efficiency: Int32 = 0
            size = MemoryLayout<Int32>.size
            if sysctlbyname("hw.perflevel0.physicalcpu", &performance, &size, nil, 0) == 0,
               sysctlbyname("hw.perflevel1.physicalcpu", &efficiency, &size, nil, 0) == 0,
               performance > 0, efficiency > 0 {
                sample.coreLayout = "\(performance) 性能核 · \(efficiency) 能效核"
                sample.efficiencyCores = Int(efficiency)
            }
        }
        sample.uptime = Int(now)
        sample.cores = cpu()
        sample.memory = memory()
        var pressure: Int32 = 0
        var size = MemoryLayout.size(ofValue: pressure)
        sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0)
        sample.pressure = [1: "正常", 2: "偏高", 4: "紧张"][Int(pressure)] ?? ""
        gpu()
        network(now)
        disk(now)
        if !sample.hasProcessDelta || now - (processTime ?? -.infinity) >= 2.9 {
            let refreshSensors = processTime == nil || sample.hasProcessDelta
            processes(now)
            if refreshSensors { sample.sensors = readSensors?() }
        }
        return sample
    }

    // The persistent status item never walks processes or requests unselected subsystems.
    func menuSample(_ options: MenuBarOptions, sensors: (@Sendable () -> MonitorSensors)?) -> SystemSample {
        let now = ProcessInfo.processInfo.systemUptime
        let keys = options.items
        if keys.contains("cpu") { sample.cores = cpu() }
        if keys.contains("memory") { sample.memory = memory() }
        if keys.contains("gpu") { gpu() }
        if keys.contains("disk") { disk(now) }
        if keys.contains("network") { network(now) }
        if keys.contains(where: { ["cpuTemp", "gpuTemp", "fan"].contains($0) }),
           now - (lastSensor ?? -.infinity) >= 3 {
            lastSensor = now
            sample.sensors = sensors?()
        }
        return sample
    }

    private var lastSensor: Double?

    private func disk(_ now: Double) {
        if now - lastDisk >= 30 {
            lastDisk = now
            let volume = URL(fileURLWithPath: "/System/Volumes/Data")
            let values = try? volume.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
            sample.disk = nil
            if let total = values?.volumeTotalCapacity, let free = values?.volumeAvailableCapacity, total > 0 {
                sample.disk = (Double(free), Double(total))
            }
        }
    }

    static func utilization(_ old: [UInt32], _ new: [UInt32]) -> [Double] {
        let width = Int(CPU_STATE_MAX)
        guard old.count == new.count, new.count % width == 0 else { return [] }
        return stride(from: 0, to: new.count, by: width).map { base in
            let delta = (base..<(base + width)).map { Double(new[$0] &- old[$0]) }
            let total = delta.reduce(0, +)
            return total > 0 ? 100 * (1 - delta[Int(CPU_STATE_IDLE)] / total) : 0
        }
    }

    private func cpu() -> [Double] {
        var count: mach_msg_type_number_t = 0
        var cores: natural_t = 0
        var info: processor_info_array_t?
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &info, &count) == KERN_SUCCESS,
              let info else { return [] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(count) * 4) }
        let ticks = UnsafeBufferPointer(start: info, count: Int(count)).map { UInt32(bitPattern: $0) }
        defer { previousCPU = ticks }
        return Self.utilization(previousCPU, ticks)
    }

    private func memory() -> Double? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / 4)
        let result = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        // Anonymous pages, wired memory and the physical compressor footprint.
        let page = Double(vm_kernel_page_size)
        let app = max(0, Double(vm.internal_page_count) - Double(vm.purgeable_count)) * page
        let wired = Double(vm.wire_count) * page
        let compressed = Double(vm.compressor_page_count) * page
        sample.memoryParts = (app, wired, compressed)
        return min(sample.total, app + wired + compressed)
    }

    private func ensureAcceleratorService() -> io_service_t {
        if acceleratorService == 0 {
            acceleratorService = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        }
        return acceleratorService
    }

    private func resetAcceleratorService() {
        if acceleratorService != 0 {
            IOObjectRelease(acceleratorService)
            acceleratorService = 0
        }
    }

    private func gpu() {
        sample.gpu = nil
        var service = ensureAcceleratorService()
        guard service != 0 else { return }

        func property(_ svc: io_service_t, _ name: String) -> Any? {
            IORegistryEntryCreateCFProperty(svc, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }

        var stats = property(service, "PerformanceStatistics") as? NSDictionary
        if stats == nil {
            resetAcceleratorService()
            service = ensureAcceleratorService()
            guard service != 0 else { return }
            stats = property(service, "PerformanceStatistics") as? NSDictionary
        }
        if sample.gpuCores == nil { sample.gpuCores = property(service, "gpu-core-count") as? Int }
        if let stats,
           let value = stats["Device Utilization %"] as? Int, (0...100).contains(value) {
            sample.gpu = value
        }
    }

    private func resolvePrimaryInterface(_ now: Double) -> String? {
        if let cached = cachedPrimaryInterface, now - cached.updatedAt < Self.primaryInterfaceTTL {
            return cached.name
        }
        let store = dynamicStore
        var primary = ["IPv4", "IPv6"].lazy.compactMap { family -> String? in
            let key = "State:/Network/Global/" + family
            let state = SCDynamicStoreCopyValue(store, key as CFString) as? NSDictionary
            return state?["PrimaryInterface"] as? String
        }.first
        // A VPN may own the default route. Prefer the underlying active link
        // so bypassed traffic counts too, without counting tunnel bytes twice.
        if let p = primary, p.hasPrefix("utun"), let physical = activeLink() {
            primary = physical
        }
        cachedPrimaryInterface = (primary, now)
        return primary
    }

    private func network(_ now: Double) {
        sample.rates = nil
        sample.network = "未连接"
        guard let name = resolvePrimaryInterface(now) else { traffic = nil; return }
        if interfaceTypes[name] == nil {
            interfaceTypes[name] = name
            for interface in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] {
                guard SCNetworkInterfaceGetBSDName(interface) as String? == name else { continue }
                let type = SCNetworkInterfaceGetInterfaceType(interface)
                if type == kSCNetworkInterfaceTypeIEEE80211 { interfaceTypes[name] = "Wi-Fi" }
                if type == kSCNetworkInterfaceTypeEthernet { interfaceTypes[name] = "以太网" }
            }
        }
        sample.network = interfaceTypes[name] ?? name
        let index = if_nametoindex(name)
        var mib = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(index)]
        var length = 0
        guard index != 0, sysctl(&mib, 6, nil, &length, nil, 0) == 0,
              length >= MemoryLayout<if_msghdr2>.size else {
            cachedPrimaryInterface = nil
            traffic = nil
            return
        }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0,
              length >= MemoryLayout<if_msghdr2>.size else {
            cachedPrimaryInterface = nil
            traffic = nil
            return
        }
        let message = buffer.withUnsafeBytes { $0.loadUnaligned(as: if_msghdr2.self) }
        guard message.ifm_type == RTM_IFINFO2, message.ifm_index == index else { traffic = nil; return }
        let rx = message.ifm_data.ifi_ibytes, tx = message.ifm_data.ifi_obytes
        if let old = traffic, old.name == name, now > old.time, rx >= old.rx, tx >= old.tx {
            let seconds = now - old.time
            sample.rates = (Double(rx - old.rx) / seconds, Double(tx - old.tx) / seconds)
        }
        traffic = (name, rx, tx, now)
    }

    private func activeLink() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let list else { return nil }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = list
        while let entry = cursor?.pointee {
            cursor = entry.ifa_next
            let name = String(cString: entry.ifa_name)
            if name.hasPrefix("en"), entry.ifa_flags & UInt32(IFF_RUNNING) != 0,
               entry.ifa_addr?.pointee.sa_family == UInt8(AF_INET) { return name }
        }
        return nil
    }

    private func processes(_ now: Double) {
        let capacity = max(0, Int(proc_listallpids(nil, 0))) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.stride))
        var next: [pid_t: (start: UInt64, ticks: UInt64)] = [:]
        // proc_pidinfo returns Mach ticks, which differ from nanoseconds on Apple Silicon.
        let clock = mach_absolute_time()
        let elapsed = clock - (processClock ?? clock)
        processClock = clock
        sample.hasProcessDelta = elapsed > 0
        var candidates: [ProcessUsage] = []
        candidates.reserveCapacity(max(0, Int(count)))
        for pid in pids.prefix(max(0, Int(count))) where pid > 0 {
            var info = proc_taskallinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size else { continue }
            let start = ProcessIdentity.startTime(info.pbsd)
            let ticks = info.ptinfo.pti_total_user &+ info.ptinfo.pti_total_system
            next[pid] = (start, ticks)
            var cpu = 0.0
            if elapsed > 0, let old = tasks[pid], old.start == start, ticks >= old.ticks {
                cpu = Double(ticks - old.ticks) * 100 / Double(elapsed)
            }
            let name = withUnsafeBytes(of: info.pbsd.pbi_name) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            candidates.append(ProcessUsage(identity: ProcessIdentity(pid: pid, start: start),
                                           name: name.isEmpty ? "PID \(pid)" : name,
                                           memory: Double(info.ptinfo.pti_resident_size), cpu: cpu))
        }
        sample.processes = sample.hasProcessDelta
            ? Array(candidates.sorted { $0.cpu > $1.cpu }.prefix(5)) : []
        sample.memoryProcesses = Array(candidates.sorted { $0.memory > $1.memory }.prefix(5))
        tasks = next
        processTime = now
    }
}
