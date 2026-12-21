// URLStatusSheet.swift — MiniCC v0.3.0 (extracted from ContentView.swift)
import SwiftUI

/// v0.2.15: Sheet chi tiết trạng thái URL khi nhấn chấm màu trong ô URL.
struct URLStatusSheet: View {
    let urlString: String
    @ObservedObject var controller: WebController
    @Environment(\.dismiss) private var dismiss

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