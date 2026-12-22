import SwiftUI
import UIKit

@main
struct MiniBrowserCCApp: App {
    @StateObject private var store = BrowserStore()
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmRestore = false

    var body: some Scene {
        WindowGroup {
            if store.recoveryRequired {
                VStack(spacing: 16) {
                    Text("Không thể mở dữ liệu MiniCC").font(.headline)
                    Text("Đã tạm dừng ghi dữ liệu. Hãy thử đọc lại trước khi khôi phục.")
                    Button("Thử đọc lại") { store.retryLoad() }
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
                            Button("Chưa lưu được thay đổi. Chạm để thử lại.") { store.flushSaveState() }
                                .padding(8)
                        }
                    }
            }
        }
        .onChange(of: scenePhase) { phase in
            guard phase == .background else { return }
            let application = UIApplication.shared
            var task = UIBackgroundTaskIdentifier.invalid
            func endTask() {
                guard task != .invalid else { return }
                application.endBackgroundTask(task)
                task = .invalid
            }
            task = application.beginBackgroundTask(withName: "Save browser state", expirationHandler: endTask)
            store.finishTabClosesAndSave(completion: endTask)
        }
    }
}
