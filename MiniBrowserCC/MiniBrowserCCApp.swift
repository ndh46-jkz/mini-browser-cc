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
            let task = UIApplication.shared.beginBackgroundTask(withName: "Save browser state", expirationHandler: nil)
            store.finishTabClosesAndFlush()
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
    }
}
