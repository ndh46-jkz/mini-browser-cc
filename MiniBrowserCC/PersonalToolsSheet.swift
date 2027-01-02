import SwiftUI
import WebKit

// Presentation owns only the attachment. The capture controller, WebKit worker
// and verified preview outlive the sheet, including when the active tab changes.
@MainActor
final class CaptureAttachment: ObservableObject {
    @Published var controller: CCCLBController?
    enum Tool: Hashable { case capture, download }
    @Published var interruptions: [Tool] = []
    @Published var destination: Tool?
    func report(_ tool: Tool) {
        if !interruptions.contains(tool) { interruptions.append(tool) }
    }
    func acknowledge(_ tool: Tool) { interruptions.removeAll { $0 == tool } }
    func message(_ tool: Tool) -> String {
        if tool == .download { return "Tác vụ Kho bị gián đoạn. Kiểm tra kết quả chờ hoặc thử lại." }
        return controller?.preview == nil ? "CCCLB bị gián đoạn. Mở lại nguồn để thử lại." : "CCCLB bị gián đoạn. Xem ảnh đã giữ."
    }
    weak var parking: UIView?
    var backgroundAt: TimeInterval?
}

private struct WorkerParking: UIViewRepresentable {
    let session: CaptureAttachment
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        session.parking = view
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

struct PersonalToolsSheetHost: View {
    @ObservedObject var presentation: PersonalToolsPresentation
    let currentSource: () -> PersonalToolsWorkspace.Source?
    let mountedView: (TabID) -> WKWebView?
    let mediaFrame: (TabID, WKWebView) -> WKFrameInfo?
    let vaultDiscovery: WebController
    let store: BrowserStore
    let openVaultSource: (ExactResourceURL) -> Void
    var watch: (TabID) -> (() -> Void)?
    var reopen: () -> Void
    @StateObject private var session = CaptureAttachment()
    @State private var pendingVaultSource: ExactResourceURL? = nil

    var body: some View {
        WorkerParking(session: session)
            .frame(width: 2, height: 2).clipped()
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                session.backgroundAt = ProcessInfo.processInfo.systemUptime
                session.controller?.backgroundAt = session.backgroundAt
                VaultJobs.shared.backgroundAt = session.backgroundAt
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                session.backgroundAt = nil
                session.controller?.backgroundAt = nil
                VaultJobs.shared.backgroundAt = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                session.controller?.memoryWarning()
                if session.controller?.preview == nil { session.controller?.cancel(.memory) }
            }
            .onReceive(VaultJobs.shared.$interrupted) { interrupted in
                if interrupted { session.report(.download) }
            }
            .task {
                LabHistory.shared.recoverInterrupted { if $0 { session.report(.capture) } }
            }
            .overlay(alignment: .top) {
                if !presentation.isPresented, let tool = session.interruptions.first {
                    InterruptionBannerView(
                        tool: tool,
                        fallbackMessage: session.message(tool),
                        onDismiss: { session.acknowledge(tool) },
                        onOpen: {
                            reopen()
                            if presentation.isPresented {
                                session.destination = tool
                                session.acknowledge(tool)
                            }
                        }
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .frame(maxWidth: min(420, UIScreen.main.bounds.width))
                }
            }
            .sheet(item: $presentation.workspace, onDismiss: {
                session.destination = nil
                guard let source = pendingVaultSource else { return }
                pendingVaultSource = nil
                openVaultSource(source)
            }) { workspace in
                PersonalToolsSheet(workspace: workspace, presentation: presentation, currentSource: currentSource,
                                   mountedView: mountedView, mediaFrame: mediaFrame, vaultDiscovery: vaultDiscovery, store: store,
                                   queueVaultSource: { pendingVaultSource = $0 }, prepare: openVaultSource, watch: watch)
                    .environmentObject(session)
            }
    }
}

struct MediaRoutes {
    let current: () -> PersonalToolsWorkspace.Source?
    let prepare: (ExactResourceURL) -> Void
    let watch: (TabID) -> (() -> Void)?
    let capture: (PersonalToolsWorkspace.Source?, BrowserStore.Shelf?) -> CCCLBController
    let discovery: WebController
}

private struct RoutesKey: EnvironmentKey { static let defaultValue: MediaRoutes? = nil }
extension EnvironmentValues {
    var mediaRoutes: MediaRoutes? {
        get { self[RoutesKey.self] }
        set { self[RoutesKey.self] = newValue }
    }
}

private enum MediaHubPalette {
    static let background = Color(red: 16 / 255, green: 16 / 255, blue: 18 / 255) // #101012
    static let vault = Color(red: 40 / 255, green: 92 / 255, blue: 170 / 255)     // #285caa
    static let downloader = Color(red: 70 / 255, green: 86 / 255, blue: 160 / 255) // #4656a0
    static let ccclb = Color(red: 148 / 255, green: 119 / 255, blue: 82 / 255)     // #947752
    static let album = Color(red: 50 / 255, green: 110 / 255, blue: 88 / 255)      // #326e58
    static let bannerCard = Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255)
    static let bannerWarning = Color(red: 245 / 255, green: 166 / 255, blue: 35 / 255)
    static let bannerDismiss = Color(red: 58 / 255, green: 58 / 255, blue: 60 / 255)
    static let bannerAction = Color(red: 10 / 255, green: 132 / 255, blue: 255 / 255)
}

private struct InterruptionBannerView: View {
    let tool: CaptureAttachment.Tool
    let fallbackMessage: String
    let onDismiss: () -> Void
    let onOpen: () -> Void

    private var title: String {
        tool == .capture ? "CCCLB bị gián đoạn" : "Tải media bị gián đoạn"
    }

    private var detail: String {
        fallbackMessage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(MediaHubPalette.bannerWarning)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline.weight(.semibold))
                        .foregroundColor(.white)
                    Text(detail)
                        .font(.subheadline)
                        .foregroundColor(Color.white.opacity(0.68))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.6))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Đóng thông báo")
            }
            HStack(spacing: 12) {
                Button("Bỏ qua", action: onDismiss)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(MediaHubPalette.bannerDismiss, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .buttonStyle(.plain)
                Button("Xem tác vụ", action: onOpen)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(MediaHubPalette.bannerAction, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(MediaHubPalette.bannerCard, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }
}

private struct MediaHubTileCard<Subtitle: View>: View {
    let title: String
    let systemImage: String
    let color: Color
    let minHeight: CGFloat
    @ViewBuilder let subtitle: () -> Subtitle

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.95))
                    .frame(width: 26, height: 26)
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            Spacer(minLength: 4)
            subtitle()
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: minHeight, maxHeight: minHeight, alignment: .topLeading)
        .background(
            LinearGradient(
                colors: [color.opacity(0.96), color.opacity(0.78)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

private func mediaByteString(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
}

private func mediaDiscoveryText(for discovery: WebController, hasSource: Bool) -> String {
    guard hasSource else { return "Từ trang hiện tại" }
    switch discovery.mediaStatus {
    case .searching:
        return "Đang dò…"
    case .empty:
        return "Chưa phát hiện nguồn"
    case .stale, .idle, .filtered, .failed, .timedOut:
        return "Từ trang hiện tại"
    case .found, .partial, .partialTimeout:
        return discovery.detectedMediaURLs.isEmpty ? "Chưa phát hiện nguồn" : "Đã phát hiện \(discovery.detectedMediaURLs.count) nguồn"
    }
}

private struct PersonalToolsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: CaptureAttachment
    let workspace: PersonalToolsWorkspace
    let presentation: PersonalToolsPresentation
    let currentSource: () -> PersonalToolsWorkspace.Source?
    let mountedView: (TabID) -> WKWebView?
    let mediaFrame: (TabID, WKWebView) -> WKFrameInfo?
    @ObservedObject var vaultDiscovery: WebController
    let store: BrowserStore
    let queueVaultSource: (ExactResourceURL) -> Void
    let prepare: (ExactResourceURL) -> Void
    let watch: (TabID) -> (() -> Void)?
    @State private var vaultSummary: BrowserStore.DataSummary?

    private func capture(_ source: PersonalToolsWorkspace.Source?, saved: BrowserStore.Shelf?) -> CCCLBController {
        let binding = PersonalToolsPresentation()
        binding.open(source: source, stopSourceWatch: source.flatMap { watch($0.tabID) })
        let scope = binding.workspace!
        let store = self.store
        let reader = CCCLBSourceReader(workspace: scope, presentation: binding, currentSource: currentSource,
                                       blockedPatterns: { store.blockedMediaPatterns }, mountedView: mountedView, mediaFrame: mediaFrame)
        reader.savedDirect = saved
        let next = CCCLBController(workspace: scope, source: reader, store: store,
                                   workspaceIsCurrent: { binding.workspace?.id == scope.id })
        next.parking = session.parking
        next.mode = session.controller?.mode ?? .auto
        next.preset = session.controller?.preset ?? .sixteen
        next.layout = session.controller?.layout ?? "auto"
        next.activeScan = session.controller?.activeScan ?? false
        next.detailed = session.controller?.detailed ?? true
        next.onInterruption = { [weak session] in session?.report(.capture) }
        session.controller = next
        return next
    }

    private func refreshVaultSummary() {
        vaultSummary = store.dataSummary()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(session.interruptions, id: \.self) { tool in
                        InterruptionBannerView(
                            tool: tool,
                            fallbackMessage: session.message(tool),
                            onDismiss: { session.acknowledge(tool) },
                            onOpen: {
                                session.destination = tool
                                session.acknowledge(tool)
                            }
                        )
                    }

                    // 2x: Kho
                    NavigationLink {
                        VaultView(store: store, page: currentSource, vaultDiscovery: vaultDiscovery, openSource: { source in
                            queueVaultSource(source)
                            dismiss()
                        })
                    } label: {
                        MediaHubTileCard(
                            title: "Kho",
                            systemImage: "archivebox.fill",
                            color: MediaHubPalette.vault,
                            minHeight: 132
                        ) {
                            VaultTileSubtitle(summary: vaultSummary ?? store.dataSummary())
                        }
                    }
                    .buttonStyle(.plain)

                    // 1x + 1x: Tải media & CCCLB
                    HStack(spacing: 12) {
                        NavigationLink {
                            MediaDestination(store: store, row: nil, capture: false)
                        } label: {
                            MediaHubTileCard(
                                title: "Tải media",
                                systemImage: "arrow.down.circle.fill",
                                color: MediaHubPalette.downloader,
                                minHeight: 124
                            ) {
                                DownloaderTileSubtitle(discovery: vaultDiscovery, hasSource: workspace.source != nil)
                            }
                        }
                        .buttonStyle(.plain)

                        NavigationLink {
                            MediaDestination(store: store, row: nil, capture: true)
                        } label: {
                            MediaHubTileCard(
                                title: "CCCLB",
                                systemImage: "square.grid.2x2.fill",
                                color: MediaHubPalette.ccclb,
                                minHeight: 124
                            ) {
                                CCCLBTileSubtitle(
                                    controller: session.controller,
                                    discovery: vaultDiscovery,
                                    hasSource: workspace.source != nil
                                )
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    // 2x: Ảnh riêng
                    NavigationLink {
                        AlbumView(parent: nil)
                    } label: {
                        MediaHubTileCard(
                            title: "Ảnh riêng",
                            systemImage: "photo.on.rectangle.angled",
                            color: MediaHubPalette.album,
                            minHeight: 132
                        ) {
                            AlbumTileSubtitle()
                        }
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .background(MediaHubPalette.background.ignoresSafeArea())
            .onAppear(perform: refreshVaultSummary)
            .onReceive(VaultJobs.shared.$revision) { _ in refreshVaultSummary() }
            .navigationDestination(isPresented: Binding(get: { session.destination != nil },
                                                       set: { if !$0 { session.destination = nil } })) {
                MediaDestination(store: store, row: nil, capture: session.destination == .capture)
            }
            .navigationTitle("Media")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } }
            }
        }
        .environment(\.mediaRoutes, MediaRoutes(current: currentSource, prepare: prepare, watch: watch,
                                                capture: capture, discovery: vaultDiscovery))
    }
}

private struct VaultTileSubtitle: View {
    let summary: BrowserStore.DataSummary

    var body: some View {
        Text("\(summary.resources) trang · \(summary.assets) media · \(mediaByteString(Int64(summary.jpegBytes)))")
            .font(.subheadline)
            .foregroundColor(Color.white.opacity(0.86))
            .lineLimit(2)
    }
}

private struct DownloaderTileSubtitle: View {
    @ObservedObject private var jobs = VaultJobs.shared
    @ObservedObject private var activity = VaultJobs.shared.activity
    @ObservedObject var discovery: WebController
    let hasSource: Bool

    private var transferLine: String? {
        guard let sample = activity.transfer else { return nil }
        let current = mediaByteString(sample.bytes)
        if let total = sample.total, total > 0 {
            return "\(current) / \(mediaByteString(total))"
        }
        return current
    }

    private var completedLine: String? {
        guard let item = jobs.result?.items.first else {
            return activity.status.isEmpty ? nil : activity.status
        }
        if item.originalBytes > 0 && item.bytes != item.originalBytes {
            return "Đã lưu · \(mediaByteString(Int64(item.originalBytes))) → \(mediaByteString(Int64(item.bytes)))"
        }
        return activity.status.isEmpty ? "Đã lưu vào Kho" : activity.status
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if jobs.running || jobs.occupied {
                Text(activity.status.isEmpty ? "Đang xử lý…" : activity.status)
                    .font(.caption.weight(.medium))
                    .foregroundColor(Color.white.opacity(0.92))
                    .lineLimit(2)
                if let transferLine {
                    Text(transferLine)
                        .font(.caption2)
                        .foregroundColor(Color.white.opacity(0.78))
                        .lineLimit(1)
                }
                if activity.progress > 0 && activity.phase != .completed {
                    ProgressView(value: min(1, max(0, activity.progress)))
                        .tint(.white)
                }
            } else if activity.phase == .completed, let completedLine {
                Text(completedLine)
                    .font(.caption.weight(.medium))
                    .foregroundColor(Color.white.opacity(0.92))
                    .lineLimit(2)
            } else {
                Text(mediaDiscoveryText(for: discovery, hasSource: hasSource))
                    .font(.subheadline)
                    .foregroundColor(Color.white.opacity(0.86))
                    .lineLimit(2)
            }
        }
    }
}

private struct CCCLBTileSubtitle: View {
    let controller: CCCLBController?
    @ObservedObject var discovery: WebController
    let hasSource: Bool

    var body: some View {
        if let controller {
            ObservedCaptureTileSubtitle(controller: controller, discovery: discovery, hasSource: hasSource)
        } else {
            Text(mediaDiscoveryText(for: discovery, hasSource: hasSource))
                .font(.subheadline)
                .foregroundColor(Color.white.opacity(0.86))
                .lineLimit(2)
        }
    }
}

private struct ObservedCaptureTileSubtitle: View {
    @ObservedObject var controller: CCCLBController
    @ObservedObject var discovery: WebController
    let hasSource: Bool

    var body: some View {
        if controller.pinned {
            if controller.preview != nil {
                Text(controller.saveState == .saved ? "Đã lưu vào Kho" : "Có ảnh xem trước · Chạm để xem")
                    .font(.caption.weight(.medium))
                    .foregroundColor(Color.white.opacity(0.94))
                    .lineLimit(2)
            } else if let total = controller.run?.frames, total > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    let label = controller.run?.offlineAtMs != nil ? "Dựng lưới" :
                        controller.run?.actual?.last?.engine == .avFoundation ? "Range" : "Khung"
                    Text("\(label) · \(controller.progress)/\(total)")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(Color.white.opacity(0.92))
                        .lineLimit(1)
                    ProgressView(value: min(1, max(0, Double(controller.progress) / Double(total))))
                        .tint(.white)
                }
            } else {
                Text(controller.stage)
                    .font(.caption.weight(.medium))
                    .foregroundColor(Color.white.opacity(0.9))
                    .lineLimit(2)
            }
        } else {
            Text(mediaDiscoveryText(for: discovery, hasSource: hasSource))
                .font(.subheadline)
                .foregroundColor(Color.white.opacity(0.86))
                .lineLimit(2)
        }
    }
}

private struct AlbumTileSubtitle: View {
    @ObservedObject private var album = AlbumStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if album.busy {
                Text(album.total > 0 ? "Nén \(album.processed)/\(album.total)" : "Đang xử lý…")
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(Color.white.opacity(0.92))
                    .lineLimit(1)
                if album.total > 0 {
                    ProgressView(value: min(1, max(0, Double(album.processed) / Double(album.total))))
                        .tint(.white)
                }
            } else {
                let count = album.library.pictures.count
                let folders = album.library.folders.count
                let bytes = album.library.pictures.reduce(Int64(0)) { $0 + Int64($1.bytes) }
                Text("\(count) ảnh · \(folders) thư mục · \(mediaByteString(bytes))")
                    .font(.subheadline)
                    .foregroundColor(Color.white.opacity(0.86))
                    .lineLimit(2)
            }
        }
    }
}

struct MediaDestination: View {
    let store: BrowserStore
    let row: BrowserStore.Shelf?
    let capture: Bool
    @Environment(\.mediaRoutes) private var routes
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: CaptureAttachment
    @ObservedObject private var vaultJobs = VaultJobs.shared
    @State private var controller: CCCLBController?
    @State private var target: BrowserStore.Shelf?
    @State private var bound: PersonalToolsWorkspace.Source?
    @State private var stop: (() -> Void)?
    @State private var waiting = false
    @State private var generation = UUID()
    @State private var forceScan = false
    @State private var choosing = false
    @State private var chosen: BrowserStore.Shelf?
    private var resource: BrowserStore.Shelf? { row ?? chosen }

    var body: some View {
        Group {
            if let controller {
                CCCLBWorkspaceView(controller: controller, done: { dismiss() }, switchSource: {
                    controller.relinquish {
                        guard session.controller === controller else { return }
                        self.controller = nil
                        resolve(force: true)
                    }
                }, differentResource: resource.map { $0.url != controller.sessionPage } ??
                    (controller.savedLink && routes?.current()?.pageURL != controller.sessionPage))
                .id(controller.session)
            } else {
                List {
                    if !capture { VaultJobStatus(store: store) }
                    if let resource { Text(verbatim: resource.url.rawValue).font(.caption).textSelection(.enabled) }
                    if row == nil && !waiting {
                        Button("Chọn URL trong Kho") { choosing = true }
                    }
                    if let target, let routes, !capture {
                        VaultImportView(store: store, row: target, authorized: {
                            !target.isDraft || bound?.matches(routes.current()) == true
                        }, discovery: routes.discovery, canScan: { bound?.matches(routes.current()) == true },
                           directType: bound?.directMediaType, rebind: { resolve(force: true) })
                            .id(target.id)
                    }
                    if waiting {
                        ProgressView("Đang chuẩn bị trang nguồn…")
                        Button("Hủy") { stopWaiting() }
                    } else if bound == nil && target == nil {
                        Text("Trang nguồn chưa sẵn sàng hoặc đã thay đổi.")
                        Button("Dò lại") { resolve(force: true) }
                    }
                }
                .navigationTitle(capture ? "CCCLB" : "Tải media")
                .toolbar {
                    if !capture {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(vaultJobs.running ? "Thu nhỏ" : "Xong") { dismiss() }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $choosing) {
            TargetResourcePickerSheet(title: "Chọn nguồn", targets: store.shelves()) { picked in
                choosing = false
                chosen = picked
                resolve(picked)
            }
        }
        .task {
            session.acknowledge(capture ? .capture : .download)
            resolve()
        }
        .task(id: generation) { @MainActor [request = generation] in
            // Navigation completion and store projection need not publish
            // another WebController change. Watch only during this bounded wait.
            guard waiting, let routes else { return }
            var watched: TabID?
            for _ in 0..<40 {
                guard !Task.isCancelled, request == generation, waiting else { return }
                if let current = routes.current(), resource == nil || resource?.url == current.pageURL {
                    if watched != current.tabID || stop == nil {
                        stop?()
                        watched = current.tabID
                        stop = routes.watch(current.tabID)
                    }
                    if let page = routes.current(), page.tabID == current.tabID,
                       page.pageURL == current.pageURL, page.document != nil {
                        let shelf = resource ?? store.shelves().first { $0.url == page.pageURL }
                            ?? store.newShelf(for: page.tabID, url: page.pageURL)
                        guard shelf != nil || capture else { stopWaiting(); return }
                        waiting = false
                        bound = page
                        if capture {
                            let next = routes.capture(page, nil)
                            next.refreshOnOpen = forceScan
                            controller = next
                        } else {
                            if forceScan {
                                routes.discovery.scanMedia(directType: page.directMediaType,
                                    blockedPatterns: store.blockedMediaPatterns, detailed: true, refresh: true)
                            }
                            target = shelf
                        }
                        return
                    }
                }
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            }
            if request == generation { stopWaiting() }
        }
        .onDisappear { stopWaiting() }
    }

    private func stopWaiting() {
        generation = UUID()
        if waiting && !capture { target = resource }
        waiting = false
        stop?()
        stop = nil
    }

    private func resolve(_ selection: BrowserStore.Shelf? = nil, force: Bool = false) {
        let row = selection ?? resource
        guard let routes else { return }
        if capture, !force, let old = session.controller, old.pinned { controller = old; return }
        stopWaiting()
        forceScan = force
        bound = nil
        target = nil
        if let row, row.url != routes.current()?.pageURL {
            if row.directKind != nil {
                if capture { controller = routes.capture(nil, row) }
                else { target = row }
                return
            }
            if !capture && row.directImage { target = row; return }
            if !force { routes.prepare(row.url) }
        }
        waiting = row != nil || routes.current() != nil
    }
}

extension BrowserStore.Shelf {
    var directKind: String? {
        switch URL(string: url.rawValue)?.pathExtension.lowercased() {
        case "mp4", "mov", "m4v": return "MP4"
        case "m3u8": return "HLS"
        default: return nil
        }
    }
    var directImage: Bool {
        ["jpg","jpeg","heic","png","webp","avif","gif"].contains(URL(string: url.rawValue)?.pathExtension.lowercased() ?? "")
    }
}
