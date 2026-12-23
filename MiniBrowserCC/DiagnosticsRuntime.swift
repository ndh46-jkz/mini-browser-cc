import Foundation
import Darwin
import UIKit

/// Main owns lifecycle switches. The sampler queue owns baselines and probes.
final class DiagnosticsRuntime {
    private let queue = DispatchQueue(label: "local.minibrowser.cc.diagnostics.sampler", qos: .utility)
    private var probes: DispatchSourceTimer?
    private var health: DispatchSourceTimer?
    private var epoch: UInt64 = 0
    private var mode: DiagnosticsMode = .off
    private var frame: CADisplayLink?
    private var frameResume: DispatchWorkItem?
    private var ownsBatteryMonitoring = false
    private let frameObserver = FrameObserver()

    deinit {
        probes?.cancel()
        health?.cancel()
        frame?.invalidate()
        frameResume?.cancel()
    }

    @MainActor
    func activate(_ mode: DiagnosticsMode, tabCount: Int, captureContext: @escaping () -> Void) {
        if self.mode == mode, probes != nil { return }
        stopTimers()
        self.mode = mode
        Diagnostics.shared.setMode(mode, tabCount: tabCount)
        Diagnostics.shared.setPaused(false)
        guard mode != .off, let session = Diagnostics.shared.begin() else { return }
        Diagnostics.shared.milestone(.foreground)
        if !UIDevice.current.isBatteryMonitoringEnabled {
            UIDevice.current.isBatteryMonitoringEnabled = true
            ownsBatteryMonitoring = true
        }
        if mode == .trace {
            frameObserver.last = nil
            let link = CADisplayLink(target: frameObserver, selector: #selector(FrameObserver.tick(_:)))
            link.add(to: .main, forMode: .common)
            frame = link
        }

        let probeNs: UInt64 = mode == .trace ? 250_000_000 : 1_000_000_000
        let batteryInterval: UInt64 = mode == .trace ? 5_000_000_000 : 30_000_000_000

        let state = SamplingState()
        let probeInterval: DispatchTimeInterval = mode == .trace ? .milliseconds(250) : .seconds(1)
        let probeTimer = DispatchSource.makeTimerSource(queue: queue)
        probeTimer.schedule(deadline: .now() + probeInterval, repeating: probeInterval, leeway: .milliseconds(50))
        state.expectedProbe = DispatchTime.now().uptimeNanoseconds + probeNs
        probeTimer.setEventHandler { [weak self] in
            guard let self, let timing = Diagnostics.shared.begin(in: session, operation: true) else { return }
            let fired = DispatchTime.now().uptimeNanoseconds
            let scheduled = state.expectedProbe
            let gap = fired >= scheduled ? fired - scheduled : 0
            let missed = gap / probeNs
            state.expectedProbe = scheduled + (missed + 1) * probeNs
            Diagnostics.shared.operationValue(.mainProbeScheduleGap, value: gap / 1000, unit: .us, operation: timing)
            if missed > 0 { Diagnostics.shared.quantity(.mainProbeSkipped, missed) }
            guard !state.probePending else {
                Diagnostics.shared.quantity(.mainProbeSkipped, 1)
                return
            }
            state.probePending = true
            let readBattery = fired - state.lastBattery >= batteryInterval
            if readBattery { state.lastBattery = fired }
            DispatchQueue.main.async {
                let delay = DispatchTime.now().uptimeNanoseconds - fired
                Diagnostics.shared.end(.mainQueueDelay, timing)
                if delay >= 100_000_000 { Diagnostics.shared.end(.mainStall, timing) }
                let battery: (Float, Int)?
                if readBattery, Diagnostics.shared.begin(in: session) != nil {
                    captureContext()
                    battery = (UIDevice.current.batteryLevel, UIDevice.current.batteryState.rawValue)
                } else {
                    battery = nil
                }
                self.queue.async {
                    state.probePending = false
                    if let battery { state.battery = battery }
                }
            }
        }
        probes = probeTimer
        probeTimer.resume()

        let healthInterval: DispatchTimeInterval = mode == .trace ? .seconds(5) : .seconds(30)
        let healthTimer = DispatchSource.makeTimerSource(queue: queue)
        healthTimer.schedule(deadline: .now(), repeating: healthInterval, leeway: .milliseconds(500))
        healthTimer.setEventHandler { state.sampleHealth(in: session) }
        health = healthTimer
        healthTimer.resume()
    }

    @discardableResult
    @MainActor
    func stopTimers() -> UInt64 {
        epoch &+= 1
        probes?.cancel()
        probes = nil
        health?.cancel()
        health = nil
        frameResume?.cancel()
        frameResume = nil
        frame?.invalidate()
        frame = nil
        if ownsBatteryMonitoring {
            UIDevice.current.isBatteryMonitoringEnabled = false
            ownsBatteryMonitoring = false
        }
        return epoch
    }

    @MainActor
    func finishBackground(_ ticket: UInt64, completion: @escaping () -> Void) {
        if ticket == epoch { Diagnostics.shared.setPaused(true) }
        Diagnostics.shared.flush {
            if Thread.isMainThread { completion() }
            else { DispatchQueue.main.async(execute: completion) }
        }
    }

    @MainActor
    func memoryWarning() {
        Diagnostics.shared.memoryWarning()
        guard let frame else { return }
        frame.isPaused = true
        frameObserver.last = nil
        frameResume?.cancel()
        let delay = 30.0
        let resume = DispatchWorkItem { [weak self, weak frame] in
            guard let self, let frame, self.frame === frame else { return }
            frame.isPaused = false
            Diagnostics.shared.milestone(.frameResumed)
        }
        Diagnostics.shared.milestone(.framePaused)
        frameResume = resume
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: resume)
    }

    private final class FrameObserver: NSObject {
        var last: CFTimeInterval?

        @MainActor @objc func tick(_ link: CADisplayLink) {
            defer { last = link.timestamp }
            guard let last, link.timestamp >= last else { return }
            Diagnostics.shared.duration(.frameInterval, microseconds: UInt64((link.timestamp - last) * 1_000_000))
        }
    }

    private final class SamplingState {
        var probePending = false
        var expectedProbe: UInt64 = 0
        var lastBattery: UInt64 = 0
        var battery: (level: Float, state: Int)?
        private var previousSample: UInt64?
        private var previousFootprint: UInt64?
        private var peakFootprint: UInt64 = 0
        private var previousCPU: (at: TimeInterval, seconds: Double)?
        private var previousNetwork: NetworkMonitor.Counters?

        func sampleHealth(in session: Diagnostics.Timing) {
            guard let timing = Diagnostics.shared.begin(in: session) else { return }
            let process = ProcessInfo.processInfo
            var values: [Diagnostics.HealthField: UInt64] = [
                .thermalState: UInt64(process.thermalState.rawValue),
                .lowPowerMode: process.isLowPowerModeEnabled ? 1 : 0
            ]
            let sampledAt = DispatchTime.now().uptimeNanoseconds
            if let previousSample { values[.sampleIntervalUs] = (sampledAt - previousSample) / 1000 }
            previousSample = sampledAt
            values[.activeProbeCount] = probePending ? 1 : 0
            if let battery {
                if battery.level >= 0 { values[.batteryPermille] = UInt64(battery.level * 1000) }
                if battery.state > 0 { values[.batteryState] = UInt64(battery.state) }
            }
            if let bytes = footprint() {
                values[.appFootprintBytes] = bytes
                peakFootprint = max(peakFootprint, bytes)
                values[.appFootprintPeakBytes] = peakFootprint
                if let previousFootprint {
                    values[.appFootprintDeltaUpBytes] = bytes >= previousFootprint ? bytes - previousFootprint : 0
                    values[.appFootprintDeltaDownBytes] = previousFootprint >= bytes ? previousFootprint - bytes : 0
                }
                previousFootprint = bytes
            }
            if let cpu = cpuUsage(at: process.systemUptime) { values[.appCPUPercentMilli] = cpu }
            if let current = NetworkMonitor.readCounters() {
                if let previousNetwork, let rates = NetworkMonitor.diagnosticsRates(from: previousNetwork, to: current) {
                    values[.interfaceDownBytesPerSecond] = rates.rx
                    values[.interfaceUpBytesPerSecond] = rates.tx
                }
                previousNetwork = current
            } else {
                previousNetwork = nil
            }
            Diagnostics.shared.captureHealth(values, started: timing)
        }

        private func footprint() -> UInt64? {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return result == KERN_SUCCESS ? info.phys_footprint : nil
        }

        private func cpuUsage(at uptime: TimeInterval) -> UInt64? {
            var usage = rusage()
            guard getrusage(RUSAGE_SELF, &usage) == 0 else {
                previousCPU = nil
                return nil
            }
            let seconds = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
                + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
            let previous = previousCPU
            previousCPU = (uptime, seconds)
            guard let previous, uptime > previous.at, seconds >= previous.seconds else { return nil }
            // 100,000 is 100% of one core. A multi-threaded app may exceed it.
            return UInt64((seconds - previous.seconds) / (uptime - previous.at) * 100_000)
        }
    }
}
