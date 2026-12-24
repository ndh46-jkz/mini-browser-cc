// MiniCC — NetworkMonitor.swift (split from WebViewContainer.swift)
import Foundation
import Network
import Darwin
import Combine

/// v0.2.15: Bộ đo lưu lượng tổng toàn máy tách biệt (tránh redraw cả ContentView).
/// Chỉ cộng interface vật lý (`en0` Wi-Fi, `pdp_ip0` 4G/5G), bỏ qua `utun*`/`lo0`/`awdl*`/`llw*`/`ap*`
/// để tránh cộng trùng khi bật 1.1.1.1 / WARP. Dùng phép trừ wrap-around `&-` trên `UInt32`.
final class NetworkMonitor: ObservableObject {
    private struct Reading: Equatable {
        var down = 0.0
        var up = 0.0
        var en0Delta: UInt32 = 0
        var pdpDelta: UInt32 = 0
        var en0HasData = false
        var pdpHasData = false
    }

    @Published private var reading = Reading()
    var downBytesPerSec: Double { reading.down }
    var upBytesPerSec: Double { reading.up }
    var lastEn0Delta: UInt32 { reading.en0Delta }
    var lastPdpDelta: UInt32 { reading.pdpDelta }
    var en0HasData: Bool { reading.en0HasData }
    var pdpHasData: Bool { reading.pdpHasData }
    @Published private(set) var pathLabel: String = "Đang kiểm tra"
    @Published private(set) var isVisible: Bool = false

    private var mode: NetworkOverlayMode = .off
    private var isVideoPlaying: Bool = false
    private var timer: Timer?
    private var stopWorkItem: DispatchWorkItem?
    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "minicc.network.monitor", qos: .utility)

    struct Counters {
        let time: TimeInterval
        var en0In: UInt32 = 0
        var en0Out: UInt32 = 0
        var pdpIn: UInt32 = 0
        var pdpOut: UInt32 = 0
        var sawEn0 = false
        var sawPdp = false
    }

    private var previous: Counters?
    private var generation = UUID()
    private var sampleInFlight = false

    deinit {
        stopEverything()
    }

    func update(mode newMode: NetworkOverlayMode, isVideoPlaying playing: Bool) {
        let modeChanged = (mode != newMode)
        guard modeChanged || isVideoPlaying != playing else { return }
        mode = newMode
        isVideoPlaying = playing

        switch mode {
        case .off:
            stopWorkItem?.cancel()
            stopWorkItem = nil
            stopEverything()
            if isVisible { isVisible = false }
        case .always:
            stopWorkItem?.cancel()
            stopWorkItem = nil
            if !isVisible { isVisible = true }
            startIfNeeded()
        case .video:
            if playing {
                stopWorkItem?.cancel()
                stopWorkItem = nil
                if !isVisible { isVisible = true }
                startIfNeeded()
            } else if modeChanged {
                stopWorkItem?.cancel()
                stopWorkItem = nil
                stopEverything()
                if isVisible { isVisible = false }
            } else if timer != nil && stopWorkItem == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self, self.mode == .video, !self.isVideoPlaying else { return }
                    self.stopWorkItem = nil
                    self.stopEverything()
                    if self.isVisible { self.isVisible = false }
                }
                stopWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: work)
            }
        }
    }

    private func startIfNeeded() {
        if pathMonitor == nil {
            let session = generation
            let pm = NWPathMonitor()
            pm.pathUpdateHandler = { [weak self] path in
                let isWifi = path.usesInterfaceType(.wifi)
                let isCell = path.usesInterfaceType(.cellular)
                let hasVPN = path.availableInterfaces.contains(where: { $0.name.hasPrefix("utun") && path.usesInterfaceType(.other) })
                let base: String
                if path.status != .satisfied {
                    base = "Mất mạng"
                } else if isWifi {
                    base = "Wi-Fi (en0)"
                } else if isCell {
                    base = "4G/5G (pdp_ip0)"
                } else {
                    base = "Khác"
                }
                let label = hasVPN ? "\(base) + VPN" : base
                DispatchQueue.main.async {
                    guard let self, self.generation == session else { return }
                    if self.pathLabel != label { self.pathLabel = label }
                }
            }
            pm.start(queue: monitorQueue)
            pathMonitor = pm
        }

        guard timer == nil else { return }
        sample()
        let t = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.sample()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopEverything() {
        timer?.invalidate()
        timer = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        generation = UUID()
        previous = nil
        sampleInFlight = false
        if reading != Reading() { reading = Reading() }
    }

    private func sample() {
        guard !sampleInFlight else { return }
        sampleInFlight = true
        let session = generation
        monitorQueue.async { [weak self] in
            let current = Self.readCounters()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == session else { return }
                self.sampleInFlight = false
                if let current { self.accept(current) }
            }
        }
    }

    static func readCounters() -> Counters? {
        let now = ProcessInfo.processInfo.systemUptime
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var current = Counters(time: now)

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let curr = ptr {
            let name = String(cString: curr.pointee.ifa_name)
            let flags = Int32(curr.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let dataPtr = curr.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                let addrFamily = curr.pointee.ifa_addr?.pointee.sa_family
                if addrFamily == UInt8(AF_LINK) {
                    if name == "en0" {
                        current.en0In = dataPtr.pointee.ifi_ibytes
                        current.en0Out = dataPtr.pointee.ifi_obytes
                        current.sawEn0 = true
                    } else if name == "pdp_ip0" {
                        current.pdpIn = dataPtr.pointee.ifi_ibytes
                        current.pdpOut = dataPtr.pointee.ifi_obytes
                        current.sawPdp = true
                    }
                }
            }
            ptr = curr.pointee.ifa_next
        }

        return current
    }

    private static func deltas(from previous: Counters, to current: Counters)
        -> (rx: Double, tx: Double, en0: UInt32, pdp: UInt32) {
        let elapsed = max(0.25, current.time - previous.time)
        let en0In = current.sawEn0 && previous.sawEn0 ? current.en0In &- previous.en0In : 0
        let en0Out = current.sawEn0 && previous.sawEn0 ? current.en0Out &- previous.en0Out : 0
        let pdpIn = current.sawPdp && previous.sawPdp ? current.pdpIn &- previous.pdpIn : 0
        let pdpOut = current.sawPdp && previous.sawPdp ? current.pdpOut &- previous.pdpOut : 0
        return ((Double(en0In) + Double(pdpIn)) / elapsed,
                (Double(en0Out) + Double(pdpOut)) / elapsed, en0In &+ en0Out, pdpIn &+ pdpOut)
    }

    static func diagnosticsRates(from previous: Counters, to current: Counters) -> (rx: UInt64, tx: UInt64)? {
        guard current.sawEn0 == previous.sawEn0, current.sawPdp == previous.sawPdp,
              current.sawEn0 || current.sawPdp else { return nil }
        let rates = deltas(from: previous, to: current)
        return (UInt64(rates.rx), UInt64(rates.tx))
    }

    private func accept(_ current: Counters) {
        defer { previous = current }
        guard let previous else { return }
        let change = Self.deltas(from: previous, to: current)
        let next = Reading(
            down: change.rx, up: change.tx,
            en0Delta: change.en0, pdpDelta: change.pdp,
            en0HasData: current.sawEn0 && (current.en0In > 0 || current.en0Out > 0),
            pdpHasData: current.sawPdp && (current.pdpIn > 0 || current.pdpOut > 0)
        )
        if reading != next { reading = next }
    }

    static func formatSpeed(_ bytesPerSec: Double) -> String {
        let kb = bytesPerSec / 1024.0
        if kb >= 1024.0 {
            return String(format: "%.1f MB/s", kb / 1024.0)
        }
        return String(format: "%.0f KB/s", max(0, kb))
    }
}