import AppKit
import XCTest
@testable import Gesture

final class SystemMonitorTests: XCTestCase {
    func testProcessIdentityRejectsReusedPID() {
        var info = proc_taskallinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        XCTAssertEqual(proc_pidinfo(getpid(), PROC_PIDTASKALLINFO, 0, &info, size), size)
        let start = ProcessIdentity.startTime(info.pbsd)
        XCTAssertTrue(ProcessIdentity(pid: getpid(), start: start).isCurrent())
        XCTAssertFalse(ProcessIdentity(pid: getpid(), start: start + 1).isCurrent())
    }

    @MainActor
    func testMemoryRankingAfterPIDReuse() throws {
        _ = NSApplication.shared
        let view = SystemMonitorView(frame: .zero)
        func descendants(_ parent: NSView) -> [NSView] {
            parent.subviews.flatMap { [$0] + descendants($0) }
        }
        let sort = try XCTUnwrap(descendants(view).compactMap { $0 as? NSSegmentedControl }.first)
        sort.selectedSegment = 1
        func render(_ start: UInt64, _ name: String) -> [String] {
            let id = ProcessIdentity(pid: 900001, start: start)
            var sample = SystemSample()
            sample.memoryProcesses = [ProcessUsage(identity: id, name: name, memory: 123, cpu: 0)]
            view.render(sample)
            return descendants(view).compactMap { ($0 as? NSTextField)?.stringValue }
        }
        XCTAssertTrue(render(1, "OldApp").contains("OldApp"))
        view.clearReadings()
        let names = render(2, "NewApp")
        XCTAssertTrue(names.contains("NewApp"))
        XCTAssertFalse(names.contains("OldApp"))
        XCTAssertTrue(render(3, "ThirdApp").contains("ThirdApp"))
    }

    func testCoreDeltasAndRollover() {
        XCTAssertEqual(SystemSampler.utilization([], [1, 0, 0, 0]), [])
        XCTAssertEqual(SystemSampler.utilization([.max, 0, 0, 0, 1, 2, 3, 4],
                                                 [0, 0, 3, 0, 1, 2, 3, 4]), [25, 0])
    }

    @MainActor
    func testWarmupCacheAndDisable() async throws {
        let session = MonitorSession()
        session.start(view: nil, readSensors: nil)
        for _ in 0..<50 where session.isSampling {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(session.isSampling)
        let sample = try XCTUnwrap(session.cached)
        XCTAssertTrue(sample.hasProcessDelta)
        XCTAssertFalse(sample.cores.isEmpty)
        session.stop()
        XCTAssertNotNil(session.cached)
        _ = NSApplication.shared
        let view = SystemMonitorView(frame: .zero)
        let header = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first)
        session.start(view: view, readSensors: nil)
        XCTAssertTrue(header.stringValue.contains("上次记录"))
        for _ in 0..<50 where header.stringValue.contains("上次记录") {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(header.stringValue.contains("已运行"))
        XCTAssertTrue(session.isSampling)
        session.stop(clearCache: true)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNil(session.cached)
        XCTAssertFalse(session.isSampling)
    }

    @MainActor
    func testStaticTrayNeedsNoPolling() throws {
        _ = NSApplication.shared
        let renderer = MenuBarMetrics()
        let received = expectation(description: "static items render immediately")
        let options = MenuBarOptions(items: ["percent"], compact: false, seconds: 0, percent: "83%")
        renderer.configure(options, sensors: nil) { data, layout in
            XCTAssertFalse(data.isEmpty)
            XCTAssertEqual(layout, [MenuBarColumn(width: 39, stacked: false)])
            received.fulfill()
        }
        wait(for: [received], timeout: 0.1)
    }

    @MainActor
    func testMenuBarRendering() throws {
        _ = NSApplication.shared
        var options = MenuBarOptions(items: ["cpu", "memory"], compact: false, seconds: 2, icon: Data(), battery: Data(), percent: "")
        let s = SystemSample(cores: [20, 22], memory: 78, total: 100, rates: (1024, 2048))
        let columns = MenuBarMetrics.columns(s, options)
        XCTAssertEqual(columns.map(\.bottom), ["21%", "78%"])
        let data = try XCTUnwrap(MenuBarMetrics.render(columns))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual(rep.pixelsHigh, 36)
        XCTAssertEqual(rep.pixelsWide, 124)
        if let path = ProcessInfo.processInfo.environment["TACK_TRAY_PREVIEW"] {
            try data.write(to: URL(fileURLWithPath: path))
        }
        options.compact = true
        options.items.append("network")
        let stacked = MenuBarMetrics.columns(s, options)
        XCTAssertEqual(stacked.map(\.layout), [MenuBarColumn(width: 48, stacked: true), MenuBarColumn(width: 45, stacked: false)])
        XCTAssertEqual(stacked.map(\.top), ["CPU 21%", "↑ 2.0K"])
        XCTAssertEqual(stacked.map(\.bottom), ["MEM 78%", "↓ 1.0K"])
        options.items = ["cpu", "battery", "network", "percent", "memory", "icon"]
        options.percent = "80%"
        options.battery = data
        options.icon = data
        let mixed = MenuBarMetrics.columns(s, options)
        XCTAssertEqual(mixed.map(\.top), ["CPU 21%", "", "↑ 2.0K", "80%", "MEM 78%", ""])
        XCTAssertEqual(mixed.map(\.width), [48, 35, 45, 39, 48, 20])
        XCTAssertNotNil(MenuBarMetrics.render(mixed))
        let sample = SystemSampler().menuSample(options, sensors: { XCTFail("unexpected SMC read"); return MonitorSensors(cpuc: 0, gpuc: 0) })
        XCTAssertNil(sample.disk)
        XCTAssertFalse(sample.hasProcessDelta)
    }

    @MainActor
    func testPanelAdaptsToFansAndPressure() throws {
        _ = NSApplication.shared
        func texts(_ view: NSView) -> [String] {
            view.subviews.flatMap { sub -> [String] in
                ((sub as? NSTextField).map { [$0.stringValue] } ?? []) + texts(sub)
            }
        }
        let view = SystemMonitorView(frame: .zero)
        var sample = SystemSample(chip: "Apple M2", uptime: 200_000, cores: [10, 12, 8, 9, 4, 3, 5, 4],
                                  memory: 12.7e9, total: 16e9, pressure: "偏高",
                                  sensors: MonitorSensors(cpuc: 48, gpuc: 40))
        sample.coreLayout = "4 性能核 · 4 能效核"
        view.render(sample)
        var shown = texts(view)
        XCTAssertTrue(shown.contains("4 性能核 · 4 能效核"), "fanless Macs show the core layout")
        XCTAssertTrue(shown.contains("内存压力偏高"), "the only issue leads the status line")
        sample.pressure = "正常"
        sample.sensors = MonitorSensors(cpuc: 60, gpuc: 50, fanRPM: [4800], fanMax: [6000])
        view.render(sample)
        shown = texts(view)
        XCTAssertTrue(shown.contains { $0.hasPrefix("风扇 ") && $0.hasSuffix("80%") })
        XCTAssertTrue(shown.contains("风扇高速运转"))
    }

    func testPanelSwitching() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let controller = ControlCenterController()
            let panel = controller.buildPanel()
            let content = try XCTUnwrap(panel.contentView)
            let stack = try XCTUnwrap(content.subviews.first as? NSStackView)
            let tabs = try XCTUnwrap(stack.arrangedSubviews.first as? NSSegmentedControl)
            let controls = stack.arrangedSubviews.last
            XCTAssertTrue(tabs.isHidden)
            controller.setMonitorEnabled(true)
            XCTAssertFalse(tabs.isHidden)
            controller.monitoring.stop()
            XCTAssertTrue(controller.selectPage("monitor"))
            XCTAssertFalse(controller.selectPage("monitor"))
            XCTAssertEqual(tabs.selectedSegment, 1)
            XCTAssertTrue(controller.selectPage("control"))
            XCTAssertEqual(tabs.selectedSegment, 0)
            for _ in 0..<3 {
                tabs.selectedSegment = 1
                XCTAssertTrue(tabs.sendAction(tabs.action, to: tabs.target))
                content.layoutSubtreeIfNeeded()
                let monitor = try XCTUnwrap(stack.arrangedSubviews.last as? SystemMonitorView)
                XCTAssertEqual(stack.arrangedSubviews.count, 2)
                XCTAssertEqual(monitor.frame.size, NSSize(width: 296, height: 484))
                XCTAssertTrue(content.bounds.contains(monitor.convert(monitor.bounds, to: content)))
                XCTAssertFalse(controller.monitoring.isSampling)
                var state = controller.currentState
                state.batteryPresent = true
                state.batteryPercent = 80
                state.batteryHealthPercent = 85
                state.batteryCycleCount = 252
                state.batteryExternalConnected = true
                state.batterySystemWatts = 18.2
                state.batteryTemperatureC = 32
                controller.update(state: state)
                content.layoutSubtreeIfNeeded()
                XCTAssertEqual(monitor.frame.height, 514)
                XCTAssertTrue(content.bounds.contains(monitor.convert(monitor.bounds, to: content)))
                var sample = SystemSample(chip: "Apple M1 Pro", uptime: 300000, cores: [30, 50, 80, 30, 20, 90, 30, 30],
                                          gpu: 57, gpuCores: 14, memory: 25e9, total: 34e9, pressure: "正常",
                                          disk: (152e9, 494e9), network: "Wi-Fi", rates: (21000, 22000),
                                          sensors: MonitorSensors(cpuc: 56, gpuc: 53, fanRPM: [2312, 2280], fanMax: [5500, 6000]))
                sample.processes = (1...5).map { ProcessUsage(identity: ProcessIdentity(pid: pid_t(900_000 + $0), start: 1), name: "Process \($0)", memory: 2.66e9, cpu: 105 / Double($0)) }
                sample.memoryProcesses = sample.processes.reversed()
                sample.memoryParts = (12e9, 4e9, 2e9)
                sample.efficiencyCores = 2
                sample.total = 32 * 1024 * 1024 * 1024
                sample.coreLayout = "6 性能核 · 2 能效核"
                for i in 0..<65 {
                    sample.gpu = 57 + Int(15 * sin(Double(i) / 5))
                    monitor.render(sample)
                }
                if let path = ProcessInfo.processInfo.environment["TACK_MONITOR_PREVIEW"] {
                    let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
                    content.cacheDisplay(in: content.bounds, to: rep)
                    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                }
                controller.monitoring.start(view: monitor, readSensors: nil)
                XCTAssertTrue(controller.monitoring.isSampling)
                controller.hide()
                XCTAssertFalse(controller.monitoring.isSampling)
                controller.monitoring.start(view: monitor, readSensors: nil)
                state.batteryPresent = false
                controller.update(state: state)
                tabs.selectedSegment = 0
                XCTAssertTrue(tabs.sendAction(tabs.action, to: tabs.target))
                XCTAssertFalse(controller.monitoring.isSampling)
                XCTAssertTrue(stack.arrangedSubviews.last === controls)
                XCTAssertEqual(stack.arrangedSubviews.count, 2)
            }
            tabs.selectedSegment = 1
            XCTAssertTrue(tabs.sendAction(tabs.action, to: tabs.target))
            controller.setMonitorEnabled(false)
            XCTAssertFalse(controller.selectPage("monitor"))
            XCTAssertTrue(tabs.isHidden)
            XCTAssertEqual(tabs.selectedSegment, 0)
            XCTAssertTrue(stack.arrangedSubviews.last === controls)
            XCTAssertFalse(controller.monitoring.isSampling)
            XCTAssertNil(controller.monitoring.cached)
        }
    }
}
