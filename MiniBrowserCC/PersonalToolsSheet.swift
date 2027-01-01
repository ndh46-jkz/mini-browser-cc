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
                    HStack {
                        Button(session.message(tool)) {
                            reopen()
                            if presentation.isPresented {
                                session.destination = tool
                                session.acknowledge(tool)
                            }
                        }
                        Button("Bỏ qua") { session.acknowledge(tool) }
                    }.font(.subheadline).padding().frame(width: min(350, UIScreen.main.bounds.width - 24))
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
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
    @ObservedObject private var jobs = VaultJobs.shared

    private func capture(_ source: PersonalToolsWorkspace.Source?, saved: BrowserStore.Shelf?) -> CCCLBController {
        if let old = session.controller, old.pinned { return old }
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
        next.onInterruption = { [weak session] in session?.report(.capture) }
        session.controller = next
        return next
    }

    var body: some View {
        NavigationStack {
            List {
                NavigationLink {
                    VaultView(store: store, page: currentSource, vaultDiscovery: vaultDiscovery, openSource: { source in
                        queueVaultSource(source)
                        dismiss()
                    })
                } label: { Label("Kho", systemImage: "archivebox") }
                NavigationLink {
                    MediaDestination(store: store, row: nil, capture: false)
                } label: {
                    VStack(alignment: .leading) {
                        Text("Tải media")
                        if jobs.running || jobs.occupied { JobLabel(activity: jobs.activity) }
                        else { discoveryLabel }
                    }
                }
                NavigationLink {
                    MediaDestination(store: store, row: nil, capture: true)
                } label: {
                    VStack(alignment: .leading) {
                        Text("CCCLB")
                        if let controller = session.controller, controller.pinned { CaptureLabel(controller: controller) }
                        else { discoveryLabel }
                    }
                }
                NavigationLink("Ảnh riêng") { AlbumView(parent: nil) }
                ForEach(session.interruptions, id: \.self) { tool in
                    Button(session.message(tool)) {
                        session.destination = tool
                        session.acknowledge(tool)
                    }
                }
            }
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

    private var discoveryLabel: some View {
        Text(vaultDiscovery.mediaStatus == .searching ? "Đang dò…" :
                vaultDiscovery.detectedMediaURLs.isEmpty ? (vaultDiscovery.mediaStatus == .empty ? "Chưa tìm thấy" : "Từ trang hiện tại") :
                "Đã phát hiện \(vaultDiscovery.detectedMediaURLs.count) nguồn").font(.caption)
    }
}

private struct JobLabel: View {
    @ObservedObject var activity: VaultJobs.Activity
    var body: some View {
        VStack(alignment: .leading) {
            Text(activity.status).font(.caption)
            if activity.progress > 0 && activity.phase != .completed {
                ProgressView(value: min(1, activity.progress))
            }
        }
    }
}

private struct CaptureLabel: View {
    @ObservedObject var controller: CCCLBController
    var body: some View {
        Text(controller.preview != nil ? (controller.saveState == .saved ? "Đã lưu" : "Có ảnh xem trước") :
                "\(controller.progress)/\(controller.run?.frames ?? 0) khung").font(.caption)
    }
}

struct MediaDestination: View {
    let store: BrowserStore
    let row: BrowserStore.Shelf?
    let capture: Bool
    @Environment(\.mediaRoutes) private var routes
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: CaptureAttachment
    @State private var controller: CCCLBController?
    @State private var target: BrowserStore.Shelf?
    @State private var bound: PersonalToolsWorkspace.Source?
    @State private var stop: (() -> Void)?
    @State private var waiting = false
    @State private var choosing = false
    @State private var chosen: BrowserStore.Shelf?
    private var resource: BrowserStore.Shelf? { row ?? chosen }

    var body: some View {
        Group {
            if let controller {
                CCCLBWorkspaceView(controller: controller, done: { dismiss() })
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
                           directType: bound?.directMediaType)
                            .id(target.id)
                    }
                    if waiting { ProgressView("Đang chuẩn bị trang nguồn…") }
                    else if bound == nil && !(target?.directImage == true || target?.directKind != nil) {
                        Text("Mở trang nguồn để phát hoặc đăng nhập rồi dò lại.")
                        Button("Dò lại") { resolve() }
                    }
                }.navigationTitle(capture ? "CCCLB" : "Tải media")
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
        .background {
            if waiting, let routes {
                SourceReadiness(discovery: routes.discovery) {
                    guard waiting, let current = routes.current(),
                          resource == nil || resource?.url == current.pageURL else { return }
                    if stop == nil { stop = routes.watch(current.tabID) }
                    guard let page = routes.current(), page.document != nil else { return }
                    let shelf = resource ?? store.shelves().first { $0.url == page.pageURL }
                        ?? store.newShelf(for: page.tabID, url: page.pageURL)
                    guard shelf != nil || capture else { waiting = false; return }
                    waiting = false
                    bound = page
                    if capture { controller = routes.capture(page, nil) }
                    else { target = shelf }
                }.task {
                    try? await Task.sleep(nanoseconds: 10_000_000_000)
                    if !Task.isCancelled { waiting = false }
                }
            }
        }
        .onDisappear { stop?(); stop = nil }
    }

    private func resolve(_ selection: BrowserStore.Shelf? = nil) {
        let row = selection ?? resource
        guard let routes else { return }
        if capture, let old = session.controller, old.pinned { controller = old; return }
        stop?()
        stop = nil
        bound = nil
        target = row
        if let row, row.url != routes.current()?.pageURL {
            if row.directKind != nil {
                if capture { controller = routes.capture(nil, row) }
                return
            }
            if !capture && row.directImage { return }
            routes.prepare(row.url)
        }
        waiting = row != nil || routes.current() != nil
    }
}

private struct SourceReadiness: View {
    @ObservedObject var discovery: WebController
    let check: () -> Void
    var body: some View {
        Color.clear.onAppear(perform: check)
            .onReceive(discovery.objectWillChange) { _ in DispatchQueue.main.async(execute: check) }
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
