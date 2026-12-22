// NetworkOverlayViews.swift — MiniCC v0.3.0 (extracted from ContentView.swift)
import SwiftUI

struct NetworkOverlay: View {
    @ObservedObject var monitor: NetworkMonitor
    let controller: WebController
    let onTap: () -> Void

    var body: some View {
        if monitor.isVisible {
            NetworkOverlayPillView(monitor: monitor, controller: controller, video: controller.video, onTap: onTap)
        }
    }
}

/// v0.2.17: Pill lưu lượng mạng tối giản 1 dòng (chấm trạng thái + tốc độ tải xuống).
struct NetworkOverlayPillView: View {
    @ObservedObject var monitor: NetworkMonitor
    @ObservedObject var controller: WebController
    @ObservedObject var video: VideoTelemetry
    let onTap: () -> Void

    private var statusColor: Color {
        if controller.isLoadingPage && controller.isStalledWaitingResponse {
            return .gray
        }
        if let err = controller.lastErrorText, !err.isEmpty {
            return .red
        }
        if video.snapshot.waiting {
            let buffered = video.snapshot.buffered ?? 0
            if buffered < 5.0 {
                return monitor.downBytesPerSec < 1024 ? .red : .orange
            }
        }
        return .green
    }

    var body: some View {
        Button(action: {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onTap()
        }) {
            HStack(spacing: 5) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6, height: 6)
                Text("↓ \(NetworkMonitor.formatSpeed(monitor.downBytesPerSec))")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(.primary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
    }
}


/// v0.2.15: Popover Chẩn đoán nhanh khi bấm vào pill lưu lượng mạng.
struct NetworkDiagnoseSheet: View {
    @ObservedObject var monitor: NetworkMonitor
    @ObservedObject var controller: WebController
    @ObservedObject var video: VideoTelemetry
    @Environment(\.dismiss) private var dismiss
    @State private var diagnoseText: String?
    @State private var isDiagnosing = false

    private var videoSummary: String {
        if !video.snapshot.playing { return "Không phát" }
        let buf = video.snapshot.buffered.map { String(format: "%.1fs", $0) } ?? "—"
        return video.snapshot.waiting ? "Waiting · Đệm \(buf)" : "Playing · Đệm \(buf)"
    }

    var body: some View {
        NavigationView {
            List {
                Section {
                    HStack {
                        Text("Đường mạng")
                        Spacer()
                        Text(monitor.pathLabel)
                            .font(.system(size: 13, design: .monospaced))
                    }
                    HStack {
                        Text("Tải xuống / Tải lên")
                        Spacer()
                        Text("↓ \(NetworkMonitor.formatSpeed(monitor.downBytesPerSec))  ↑ \(NetworkMonitor.formatSpeed(monitor.upBytesPerSec))")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    }
                    HStack {
                        Text("Counter en0")
                        Spacer()
                        Text(monitor.en0HasData ? "OK (+\(NetworkMonitor.formatSpeed(Double(monitor.lastEn0Delta) / 1.5)))" : "0 (chưa có)")
                            .font(.system(size: 12, design: .monospaced))
                    }
                    HStack {
                        Text("Counter pdp_ip0")
                        Spacer()
                        Text(monitor.pdpHasData ? "OK (+\(NetworkMonitor.formatSpeed(Double(monitor.lastPdpDelta) / 1.5)))" : "0 (không active)")
                            .font(.system(size: 12, design: .monospaced))
                    }
                    if let dur = controller.lastLoadDuration {
                        HStack {
                            Text("Thời gian tải trang")
                            Spacer()
                            Text(String(format: "%.2fs", dur))
                                .font(.system(size: 12, design: .monospaced))
                        }
                    }
                    HStack {
                        Text("Video hiện tại")
                        Spacer()
                        Text(videoSummary)
                            .font(.system(size: 12, design: .monospaced))
                    }
                }
                if video.snapshot.waiting {
                    Section {
                        Button {
                            guard !isDiagnosing else { return }
                            isDiagnosing = true
                            diagnoseText = nil
                            controller.diagnoseVideoLatency { text in
                                diagnoseText = text
                                isDiagnosing = false
                            }
                        } label: {
                            HStack {
                                Spacer()
                                Text(isDiagnosing ? "Đang đo…" : "Bắn 1 lần đo độ trễ (on-demand)")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                            }
                        }
                        if let res = diagnoseText {
                            Text(res)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Chẩn đoán nhanh")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}