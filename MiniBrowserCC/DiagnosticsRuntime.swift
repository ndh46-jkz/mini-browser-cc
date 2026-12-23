import Foundation
import Darwin

/// Main owns lifecycle switches. The sampler queue owns baselines and probes.
final class DiagnosticsRuntime {
    private let queue = DispatchQueue(label: "local.minibrowser.cc.diagnostics.sampler", qos: .utility)
    private var probes: DispatchSourceTimer?
    private var health: DispatchSourceTimer?
    private var epoch: UInt64 = 0
    private var mode: DiagnosticsMode = .off

    deinit {
        probes?.cancel()
        health?.cancel()
    }

    func activate(_ mode: DiagnosticsMode, tabCount: Int) {
        if self.mode == mode, probes != nil { return }
        stopTimers()
        self.mode = mode
        Diagnostics.shared.setMode(mode, tabCount: tabCount)
        guard mode != .off, let session = Diagnostics.shared.begin() else { return }

        let state = SamplingState()
        let probeInterval: DispatchTimeInterval = mode == .trace ? .milliseconds(250) : .seconds(1)
        let probeTimer = DispatchSource.makeTimerSource(queue: queue)
        probeTimer.schedule(deadline: .now() + probeInterval, repeating: probeInterval, leeway: .milliseconds(50))
        probeTimer.setEventHandler { [weak self] in
            guard let self, !state.probePending, let timing = Diagnostics.shared.begin(in: session) else { return }
            state.probePending = true
            let fired = DispatchTime.now().uptimeNanoseconds
            DispatchQueue.main.async {
                // This includes OS scheduling delay and the main-queue wait, as observed by a real queued callback.
                let delay = DispatchTime.now().uptimeNanoseconds - fired
                Diagnostics.shared.end(.mainQueueDelay, timing)
                if delay >= 100_000_000 { Diagnostics.shared.end(.mainStall, timing) }
                self.queue.async { state.probePending = false }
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
    func stopTimers() -> UInt64 {
        epoch &+= 1
        probes?.cancel()
        probes = nil
        health?.cancel()
        health = nil
        return epoch
    }

    func finishBackground(_ ticket: UInt64, completion: @escaping () -> Void) {
        if ticket == epoch {
            mode = .off
            Diagnostics.shared.setMode(.off)
        }
        Diagnostics.shared.flush {
            if Thread.isMainThread { completion() }
            else { DispatchQueue.main.async(execute: completion) }
        }
    }

    private final class SamplingState {
        var probePending = false
        private var previousCPU: (at: TimeInterval, seconds: Double)?
        private var previousNetwork: NetworkMonitor.Counters?

        func sampleHealth(in session: Diagnostics.Timing) {
            guard let timing = Diagnostics.shared.begin(in: session) else { return }
            let process = ProcessInfo.processInfo
            var values: [Diagnostics.HealthField: UInt64] = [
                .thermalState: UInt64(process.thermalState.rawValue),
                .lowPowerMode: process.isLowPowerModeEnabled ? 1 : 0
            ]
            if let bytes = footprint() { values[.appFootprintBytes] = bytes }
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
