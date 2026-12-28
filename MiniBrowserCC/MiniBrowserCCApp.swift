import SwiftUI
import UIKit

@main
struct MiniBrowserCCApp: App {
    @StateObject private var store = BrowserStore()
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmRestore = false
    @State private var showDataManagement = false
    @State private var diagnostics = DiagnosticsRuntime()

    var body: some Scene {
        WindowGroup {
            Group {
                if store.dataActivating {
                    ProgressView("Đang kiểm tra dữ liệu khôi phục…")
                } else if store.dataRestartRequired {
                    Text(DataManagementError.restart.localizedDescription)
                        .multilineTextAlignment(.center)
                        .padding()
                } else if store.recoveryRequired {
                    VStack(spacing: 16) {
                        Text("Không thể mở dữ liệu MiniCC").font(.headline)
                        if store.pendingDataActivation {
                            Text("Không thể xác minh bộ dữ liệu đã khôi phục. MiniCC giữ riêng bộ dữ liệu trước đó.")
                        } else {
                            Text("Đã tạm dừng ghi dữ liệu. Hãy thử đọc lại trước khi khôi phục.")
                        }
                        Button("Thử đọc lại") { store.retryLoad() }
                        Button("Mở quản lý dữ liệu") { showDataManagement = true }
                            .sheet(isPresented: $showDataManagement) {
                                NavigationStack {
                                    if store.dataRestartRequired {
                                        Text(DataManagementError.restart.localizedDescription).padding()
                                    } else {
                                        DataManagementView(store: store)
                                    }
                                }
                            }
                        if let count = store.backupTabCount {
                            Button("Khôi phục bản dự phòng (\(count) tab)") { confirmRestore = true }
                                .confirmationDialog("Khôi phục dữ liệu cũ?", isPresented: $confirmRestore, titleVisibility: .visible) {
                                    Button("Khôi phục") { store.restoreBackup() }
                                } message: {
                                    Text("Các thay đổi sau lần sao lưu có thể bị thiếu. MiniCC sẽ giữ riêng tệp lỗi trước khi thay thế.")
                                }
                        }
                        if store.restoreFailed {
                            Text("Khôi phục chưa thành công. Kiểm tra dung lượng và quyền truy cập rồi thử lại.")
                        }
                    }
                    .multilineTextAlignment(.center)
                    .padding()
                } else {
                    ContentView()
                        .environmentObject(store)
                        .safeAreaInset(edge: .top) {
                            if store.saveFailed {
                                Button("Chưa lưu được thay đổi. Chạm để thử lại.") { store.retrySave() }
                                    .padding(8)
                            }
                        }
                }
            }
            .onAppear {
                if scenePhase == .active { startDiagnostics(store.diagnosticsMode) }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                store.trimTabProjections()
                diagnostics.memoryWarning()
            }
        }
        .onChange(of: store.diagnosticsMode) { mode in
            if scenePhase == .active { startDiagnostics(mode) }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                startDiagnostics(store.diagnosticsMode)
                store.resumeSaving()
            }
            guard phase == .background else { return }
            Diagnostics.shared.milestone(.background)
            let ticket = diagnostics.stopTimers()
            let application = UIApplication.shared
            var task = UIBackgroundTaskIdentifier.invalid
            func endTask() {
                guard task != .invalid else { return }
                application.endBackgroundTask(task)
                task = .invalid
            }
            task = application.beginBackgroundTask(withName: "Save browser state", expirationHandler: {
                store.completeBackgroundSaves()
                endTask()
            })
            store.finishTabClosesAndSave {
                diagnostics.finishBackground(ticket, completion: endTask)
            }
        }
    }

    @MainActor
    private func startDiagnostics(_ mode: DiagnosticsMode) {
        diagnostics.activate(mode, tabCount: store.tabs.count) { [weak store] in
            store?.captureDiagnosticsConfig()
        }
        store.captureDiagnosticsConfig()
        if Diagnostics.shared.isEnabled {
            Diagnostics.shared.configure([.extensionEnabled: FileManager.default.fileExists(atPath: BridgeManager.xamvnBundleURL.path) ? 1 : 0])
        }
    }
}
