// URLStatusSheet.swift — MiniCC v0.3.1
import SwiftUI
import WebKit

/// Sheet chi tiết trạng thái URL khi nhấn chấm màu trong ô URL.
/// v0.3.1: Thêm tải lại bỏ cache (`reloadFromOrigin`) và gộp đo độ trễ on-demand.
struct URLStatusSheet: View {
    let urlString: String
    @ObservedObject var controller: WebController
    @Environment(\.dismiss) private var dismiss
    @State private var latencyText: String? = nil
    @State private var isMeasuring = false

    private var statusText: String {
        if controller.isLoadingPage { return "Đang tải…" }
        if let err = controller.lastErrorText, !err.isEmpty { return err }
        if let code = controller.lastHTTPStatus { return "HTTP \(code)" }
        return "Bình thường"
    }

    var body: some View {
        NavigationView {
            List {
                Section("Trang hiện tại") {
                    Text(urlString)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                    HStack {
                        Text("Trạng thái")
                        Spacer()
                        Text(statusText)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundColor((controller.lastErrorText != nil || (controller.lastHTTPStatus ?? 200) >= 400) ? .orange : .green)
                    }
                    if let dur = controller.lastLoadDuration {
                        HStack {
                            Text("Thời gian tải")
                            Spacer()
                            Text(String(format: "%.2fs", dur))
                                .font(.system(size: 13, design: .monospaced))
                        }
                    }
                }
                Section("Thao tác") {
                    Button {
                        controller.webView?.reloadFromOrigin()
                        dismiss()
                    } label: {
                        Label("Tải lại bỏ cache", systemImage: "arrow.clockwise.circle")
                    }
                    Button {
                        guard !isMeasuring else { return }
                        isMeasuring = true
                        controller.diagnoseVideoLatency { text in
                            latencyText = text
                            isMeasuring = false
                        }
                    } label: {
                        HStack {
                            Label("Đo độ trễ", systemImage: "speedometer")
                            Spacer()
                            if isMeasuring {
                                ProgressView()
                            }
                        }
                    }
                    if let latencyText {
                        Text(latencyText)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                }
                if !controller.redirectChain.isEmpty {
                    Section("Chuỗi chuyển hướng") {
                        ForEach(Array(controller.redirectChain.enumerated()), id: \.offset) { idx, item in
                            Text("\(idx + 1). \(item)")
                                .font(.system(size: 12, design: .monospaced))
                        }
                    }
                }
            }
            .navigationTitle("Trạng thái URL")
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
