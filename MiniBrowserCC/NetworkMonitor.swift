// MiniCC — NetworkMonitor.swift (split from WebViewContainer.swift)
import Foundation
import Network
import Darwin
import Combine

/// v0.2.15: Bộ đo lưu lượng tổng toàn máy tách biệt (tránh redraw cả ContentView).
/// Chỉ cộng interface vật lý (`en0` Wi-Fi, `pdp_ip0` 4G/5G), bỏ qua `utun*`/`lo0`/`awdl*`/`llw*`/`ap*`
/// để tránh cộng trùng khi bật 1.1.1.1 / WARP. Dùng phép trừ wrap-around `&-` trên `UInt32`.
final class NetworkMonitor: ObservableObject {
    @Published private(set) var downBytesPerSec: Double = 0
    @Published private(set) var upBytesPerSec: Double = 0
    @Published private(set) var lastEn0Delta: UInt32 = 0
    @Published private(set) var lastPdpDelta: UInt32 = 0
    @Published private(set) var en0HasData: Bool = false
    @Published private(set) var pdpHasData: Bool = false
    @Published private(set) var pathLabel: String = "Đang kiểm tra"
    @Published private(set) var isVisible: Bool = false

    private var mode: NetworkOverlayMode = .off
    private var isVideoPlaying: Bool = false
    private var timer: Timer?
    private var stopWorkItem: DispatchWorkItem?
    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "minicc.network.monitor", qos: .utility)

    private var prevEn0In: UInt32?
    private var prevEn0Out: UInt32?
    private var prevPdpIn: UInt32?
    private var prevPdpOut: UInt32?
    private var lastSampleTime: TimeInterval?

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
            } else if modeChanged && !playing {
                stopEverything()
                if isVisible { isVisible = false }
            } else if timer != nil && stopWorkItem == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self, self.mode == .video, !self.isVideoPlaying else { return }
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
                    if self?.pathLabel != label { self?.pathLabel = label }
                }
            }
            pm.start(queue: monitorQueue)
            pathMonitor = pm
        }

        guard timer == nil else { return }
        resetBaseline()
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
        resetBaseline()
        downBytesPerSec = 0
        upBytesPerSec = 0
    }

    private func resetBaseline() {
        prevEn0In = nil
        prevEn0Out = nil
        prevPdpIn = nil
        prevPdpOut = nil
        lastSampleTime = nil
    }

    private func sample() {
        let now = ProcessInfo.processInfo.systemUptime
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return }
        defer { freeifaddrs(ifaddr) }

        var en0In: UInt32 = 0
        var en0Out: UInt32 = 0
        var pdpIn: UInt32 = 0
        var pdpOut: UInt32 = 0
        var sawEn0 = false
        var sawPdp = false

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
                        en0In = dataPtr.pointee.ifi_ibytes
                        en0Out = dataPtr.pointee.ifi_obytes
                        sawEn0 = true
                    } else if name == "pdp_ip0" {
                        pdpIn = dataPtr.pointee.ifi_ibytes
                        pdpOut = dataPtr.pointee.ifi_obytes
                        sawPdp = true
                    }
                }
            }
            ptr = curr.pointee.ifa_next
        }

        if let lastTime = lastSampleTime,
           let pEn0In = prevEn0In, let pEn0Out = prevEn0Out,
           let pPdpIn = prevPdpIn, let pPdpOut = prevPdpOut {
            let dt = max(0.25, now - lastTime)
            let dEn0In = sawEn0 ? (en0In &- pEn0In) : 0
            let dEn0Out = sawEn0 ? (en0Out &- pEn0Out) : 0
            let dPdpIn = sawPdp ? (pdpIn &- pPdpIn) : 0
            let dPdpOut = sawPdp ? (pdpOut &- pPdpOut) : 0
            let totalIn = Double(dEn0In) + Double(dPdpIn)
            let totalOut = Double(dEn0Out) + Double(dPdpOut)

            downBytesPerSec = totalIn / dt
            upBytesPerSec = totalOut / dt
            lastEn0Delta = dEn0In &+ dEn0Out
            lastPdpDelta = dPdpIn &+ dPdpOut
            en0HasData = sawEn0 && (en0In > 0 || en0Out > 0)
            pdpHasData = sawPdp && (pdpIn > 0 || pdpOut > 0)
        }

        prevEn0In = en0In
        prevEn0Out = en0Out
        prevPdpIn = pdpIn
        prevPdpOut = pdpOut
        lastSampleTime = now
    }

    static func formatSpeed(_ bytesPerSec: Double) -> String {
        let kb = bytesPerSec / 1024.0
        if kb >= 1024.0 {
            return String(format: "%.1f MB/s", kb / 1024.0)
        }
        return String(format: "%.0f KB/s", max(0, kb))
    }
}