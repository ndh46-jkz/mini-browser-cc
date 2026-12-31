import SwiftUI
import UIKit
import WebKit
import UniformTypeIdentifiers

struct CCCLBWorkspaceView: View {
    @StateObject private var controller: CCCLBController
    @State private var preset: CCCLBPreset = .sixteen
    @State private var displayURL: (Int, String)?
    @State private var candidate: Int?
    @State private var removing = false
    @State private var resetting = false
    @State private var discard = false
    @State private var stopping = false
    @State private var replacing = false
    @State private var repeatSource = false
    @State private var zoom = false
    @State private var preparing = false
    @State private var scope: LabScope = .all
    @State private var exportName = ""
    private let common: [LabMode] = [.auto, .native, .parity, .immediate]
    @State private var exporting = false
    @State private var exportFailed = false
    @State private var document = LabDocument()
    let workspace: PersonalToolsWorkspace
    let done: () -> Void

    init(workspace: PersonalToolsWorkspace, presentation: PersonalToolsPresentation,
         currentSource: @escaping () -> PersonalToolsWorkspace.Source?, mountedView: @escaping (TabID) -> WKWebView?,
         mediaFrame: @escaping (TabID, WKWebView) -> WKFrameInfo?, store: BrowserStore, done: @escaping () -> Void) {
        self.workspace = workspace
        self.done = done
        _controller = StateObject(wrappedValue: CCCLBController(
            workspace: workspace,
            source: CCCLBSourceReader(workspace: workspace, presentation: presentation,
                                      currentSource: currentSource, blockedPatterns: { store.blockedMediaPatterns },
                                      mountedView: mountedView, mediaFrame: mediaFrame),
            store: store, workspaceIsCurrent: { presentation.workspace?.id == workspace.id }
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsPlayer {
                CCCLBPlayer(controller: controller)
                    .frame(height: 200)
                    .accessibilityHidden(true)
            }
            details
        }
        .overlay {
            if zoom, let preview = controller.preview {
                ZStack(alignment: .topTrailing) {
                    Color.black.ignoresSafeArea()
                    LabZoom(image: preview.image) { controller.interaction(.labZoom) }
                    Button("Thu nhỏ") { zoom = false }.buttonStyle(.borderedProminent).padding()
                }
            }
        }
        .navigationTitle("CCCLB · Astra")
        .interactiveDismissDisabled(showsPlayer || controller.saveState == .saving)
        .onChange(of: controller.mode) { _ in controller.interaction(.labChangeMode) }
        .onChange(of: controller.preview?.jobID) { _ in zoom = false }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: exportName) { result in
            document = LabDocument()
            if case .failure = result { exportFailed = true }
        }
        .confirmationDialog("Xóa lịch sử TRACE 2.0.0 trên máy?", isPresented: $removing) {
            Button("Xóa TRACE LAB", role: .destructive) { controller.clearTrace() }
        }
        .confirmationDialog("Dừng lấy khung? Lượt đang chạy sẽ bị hủy.", isPresented: $stopping) {
            Button("Dừng", role: .destructive) { stop() }
        }
        .confirmationDialog("Lượt mới sẽ thay ảnh chưa lưu. Tiếp tục?", isPresented: $replacing) {
            Button("Thay ảnh", role: .destructive) { restart(same: repeatSource, confirmed: true) }
        }
        .confirmationDialog("Bỏ ảnh tạm và các khung đã giữ?", isPresented: $discard) {
            Button("Bỏ ảnh tạm", role: .destructive) { controller.discard() }
        }
        .confirmationDialog("Đổi mã nguồn ẩn danh? Các lượt mới sẽ không còn nối được với mã cũ.", isPresented: $resetting) {
            Button("Đổi mã", role: .destructive) { controller.resetIdentity() }
        }
        .toolbar {
            ToolbarItemGroup(placement: .confirmationAction) {
                if cancellable {
                    Button(showsPlayer ? "Dừng…" : "Hủy") {
                        if showsPlayer { stopping = true } else { stop() }
                    }
                }
                Button("Xong") {
                    controller.disappeared()
                    done()
                }.disabled(showsPlayer || controller.saveState == .saving)
            }
        }
        .onAppear {
            controller.appear()
            if controller.phase == .idle { controller.start() }
        }
        .onDisappear { controller.disappeared() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            controller.cancel(.background)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            controller.cancel(.memory)
        }
    }

    private func restart(same: Bool, confirmed: Bool = false) {
        if !confirmed && controller.preview != nil && controller.saveState != .saved {
            repeatSource = same
            replacing = true
            return
        }
        candidate = nil
        if same { controller.retry(preset: preset) } else { controller.start() }
    }

    private func stop() {
        controller.interaction(.labCancel)
        controller.cancel()
    }

    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let notice = controller.notice {
                    Text(notice).font(.subheadline).foregroundStyle(.orange)
                }
                if case .stopped(let reason) = controller.phase { Text(reason.message).font(.headline) }
                if let preview = controller.preview, controller.phase == .previewReady {
                    result(preview).onAppear { controller.previewVisible() }
                }
                if let run = controller.run {
                    if showsPlayer {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text("Đã qua \(run.workerSeconds) giây · giới hạn \(run.jobLimit) giây")
                                .font(.caption.monospacedDigit())
                        }
                    }
                    Text(run.summary).font(.caption.monospacedDigit())
                    Text("A\(run.attempt) · \(run.last)").font(.footnote).foregroundStyle(.secondary)
                    if !run.effective.isEmpty {
                        DisclosureGroup("Cấu hình thực · \(run.attempt) lượt") {
                            Text(run.effective.joined(separator: "\n")).font(.caption.monospaced())
                        }
                    }
                }
                if !showsPlayer && !controller.confirming && controller.phase != .cleaning &&
                    controller.phase != .acquiringSource {
                    controls.disabled(controller.saveState == .saving)
                }
                if controller.canRetry && !showsPlayer && controller.phase != .selecting {
                    DisclosureGroup("URL đã xác nhận · chỉ xem tại máy") {
                        Text(verbatim: controller.confirmedURL).font(.caption).privacySensitive()
                    }
                }
                if let page = controller.preview?.sourcePage ?? workspace.source?.pageURL {
                    DisclosureGroup("Trang nguồn") {
                        Text(verbatim: page.rawValue).font(.footnote).textSelection(.enabled)
                    }
                }
                switch controller.phase {
                case .idle: EmptyView()
                case .acquiringSource:
                    ProgressView("Đang xác minh trang nguồn…")
                case .selecting:
                    if controller.confirming { ProgressView("Đang xác minh video…") }
                    else { selection }
                case .loading, .capturing, .finalizing:
                    progressView
                case .cleaning:
                    ProgressView("Đang giải phóng trình lấy khung…")
                case .previewReady, .stopped: EmptyView()
                }
                if !showsPlayer && !controller.confirming && controller.phase != .cleaning && controller.phase != .acquiringSource { history }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }.id(showsPlayer ? "worker" : controller.preview?.jobID.uuidString ?? "source")
    }

    private var showsPlayer: Bool {
        switch controller.phase {
        case .loading, .capturing, .finalizing: return true
        default: return false
        }
    }

    private var cancellable: Bool {
        switch controller.phase {
        case .acquiringSource, .selecting, .loading, .capturing, .finalizing: return true
        default: return false
        }
    }

    private var selection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let list = controller.candidates {
                Text("Chọn video").font(.headline)
                ForEach(list.rows) { row in
                    Button {
                        controller.interaction(.labSelect, row: row.index)
                        candidate = row.index
                    } label: {
                        Label(candidateTitle(row), systemImage: selected == row.index ? "largecircle.fill.circle" : "circle")
                    }
                    .disabled(!row.available)
                    if selected == row.index {
                        Text(verbatim: displayURL?.0 == row.index ? displayURL?.1 ?? "" : "…")
                            .font(.caption2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            .onAppear {
                                displayURL = nil
                                controller.displayLocator(row) { raw in
                                    if selected == row.index { displayURL = (row.index, raw) }
                                }
                            }
                            .onDisappear { if displayURL?.0 == row.index { displayURL = nil } }
                    }
                }
                if let problem { Text(problem).foregroundStyle(.orange) }
                Button("Lấy khung") {
                    if let selected { controller.confirm(candidate: selected, preset: preset) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selected == nil || problem != nil)
            }
        }
    }

    private var problem: String? {
        guard let row = controller.candidates?.rows.first(where: { $0.index == selected }) else { return nil }
        return controller.unavailable(row)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Stepper("Ca \(controller.testCase)", value: $controller.testCase, in: 1...999)
            Picker("Mode", selection: $controller.mode) {
                Section("Thường dùng") {
                    ForEach(common, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Section("Nâng cao") {
                    ForEach(LabMode.allCases.filter { !common.contains($0) }, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }.pickerStyle(.menu)
            Picker("Số khung", selection: $preset) {
                ForEach(CCCLBPreset.allCases, id: \.self) { preset in
                    Text("\(preset.rawValue) khung").tag(preset)
                }
            }
            .pickerStyle(.segmented)
            if controller.phase != .selecting {
                Toggle("Dò chủ động lần tới", isOn: $controller.activeScan)
                if controller.activeScan {
                    Text("Thử phát tắt tiếng 0,55 giây ở mỗi tài liệu. Có thể thay đổi vị trí phát.").font(.caption)
                }
                Toggle("TRACE chi tiết lần tới", isOn: $controller.detailed)
                HStack {
                    if controller.canRetry {
                        Button(controller.preview == nil ? "Thử lại cùng nguồn" : "Làm lại toàn bộ") {
                            restart(same: true)
                        }.buttonStyle(.borderedProminent)
                    }
                    Button("Dò lại") { restart(same: false) }.buttonStyle(.bordered)
                }
            } else {
                Text("Bấm Hủy để đổi cách dò hoặc mức TRACE.").font(.caption)
            }
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 10) {
            if controller.traceError || exportFailed {
                Text("Lỗi đọc, ghi hoặc xuất TRACE. Kiểm tra tệp trước khi đóng.").foregroundStyle(.orange)
            }
            DisclosureGroup("LAB TRACE · \(controller.archive.runs.count) lượt gần nhất") {
                Picker("Phạm vi xuất", selection: $scope) {
                    ForEach(LabScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Button(preparing ? "Đang chuẩn bị…" : "Xuất TRACE") { exportTrace() }
                    .buttonStyle(.borderedProminent).disabled(preparing)
                HStack {
                    Button("Xóa TRACE", role: .destructive) { removing = true }
                    Spacer()
                    Button("Đổi mã ẩn danh") { resetting = true }
                }.padding(.vertical).disabled(cancellable || controller.saveState == .saving || preparing)
                ForEach(controller.archive.runs) { run in
                    DisclosureGroup(run.summary) {
                        Text((run.effective + [run.last, "URL \(run.locator) · cleanup \(run.cleanup)"]).joined(separator: "\n"))
                            .font(.caption.monospaced())
                    }
                }
            }
        }.font(.footnote)
    }

    private func exportTrace() {
        preparing = true
        controller.interaction(.labExport)
        let clock = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        exportName = "TRACE-ASTRA-200-" + clock + "-" + String(UUID().uuidString.prefix(4))
        LabHistory.shared.export(scope, session: controller.session, test: controller.testCase) { result in
            preparing = false
            switch result {
            case .success(let data):
                document = LabDocument(data: data)
                exportFailed = false
                exporting = true
            case .failure: exportFailed = true
            }
        }
    }

    private var selected: Int? {
        if let candidate { return candidate }
        if let row = controller.candidates?.rows.first(where: { $0.previous == true }) { return row.index }
        if let row = controller.candidates?.rows.first, row.available { return row.index }
        return nil
    }

    private func candidateTitle(_ row: CCCLBCandidate) -> String {
        let title = "Video \(row.index + 1)"
        guard row.available else { return title + " · Không hỗ trợ" }
        let origin: String
        switch row.evidence {
        case "direct": origin = "Trang video"
        case "network": origin = "Yêu cầu của trình phát"
        case "timing": origin = "Tài nguyên đã tải"
        case "html": origin = "HTML"
        case "iframe": origin = "Khung nhúng"
        default: origin = "Trình phát"
        }
        var detail = [title, row.kind, origin, row.embedded || row.nested == true ? "iframe" : "trang"]
        if row.previous == true { detail.append("Trùng URL trước") }
        if row.width > 0 && row.height > 0 { detail.append("\(row.width)×\(row.height)") }
        if row.duration > 0 && row.duration < Double(Int32.max) {
            detail.append(clock(row.duration))
        }
        return detail.joined(separator: " · ")
    }

    @ViewBuilder private var progressView: some View {
        switch controller.phase {
        case .capturing:
            let count = controller.run?.frames ?? preset.rawValue
            ProgressView(value: Double(controller.progress), total: Double(count)) {
                Text("Đã xử lý \(controller.progress)/\(count) khung")
            }
        case .finalizing: ProgressView("Đang ghép ảnh…")
        default: ProgressView(controller.run?.action == "crop" ? "Đang mở khung tạm…" : "Đang tải video…")
        }
    }

    private func result(_ preview: CCCLBPreview) -> some View {
        let frames = preview.report.frames
        let counts = Dictionary(grouping: frames, by: \.status).mapValues(\.count)
        let valid = counts[.valid, default: 0]
        let summary = "\(valid)/\(frames.count) khung xác minh · Video \(clock(preview.report.duration))"
        return VStack(alignment: .leading, spacing: 12) {
            Text(valid == frames.count ? "Đã tạo ảnh xem trước" : "Kết quả một phần").font(.headline)
            Text(summary).font(.subheadline)
            if valid != frames.count {
                Text("Đen \(counts[.black, default: 0]) · Trùng \(counts[.duplicate, default: 0]) · Chưa xác minh \(counts[.unconfirmed, default: 0]) · Thiếu \(counts[.missing, default: 0])")
                    .font(.footnote)
            }
            Button {
                controller.interaction(.labZoom)
                zoom = true
            } label: {
                Image(uiImage: preview.image).resizable().scaledToFit()
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "plus.magnifyingglass").padding(8).background(.ultraThinMaterial, in: Circle())
                    }
            }.buttonStyle(.plain).accessibilityLabel("Phóng to ảnh lưới khung hình")
            if controller.hasTiles {
                VStack(alignment: .leading) {
                    if valid < frames.count {
                        Button("Thử lại \(frames.count - valid) khung · \(controller.mode.rawValue)") {
                            controller.edit(recompose: false)
                        }.buttonStyle(.borderedProminent)
                        Text("Kiểm tra lại nguồn và một mốc cũ trước khi ghép.").font(.caption)
                    }
                    Picker("Bố cục", selection: $controller.layout) {
                        Text("Ngang").tag("landscape")
                        Text("Dọc").tag("portrait")
                        Text("Dọc trong ngang").tag("embedded")
                    }.pickerStyle(.segmented)
                    HStack {
                        Picker("Cắt viền", selection: $controller.cropInset) {
                            Text("Tự động").tag(-1.0)
                            Text("Giữ nguyên").tag(0.0)
                            ForEach([15], id: \.self) { n in
                                Text("Cắt \(n)% mỗi cạnh").tag(Double(n) / 100)
                            }
                        }
                        Button("Ghép lại") { controller.edit(recompose: true) }.buttonStyle(.bordered)
                    }
                }.disabled(controller.saveState == .saving)
            } else {
                Text("Không còn bộ khung tạm để ghép lại.").font(.caption)
            }
            Button("Bỏ ảnh tạm", role: .destructive) { discard = true }.disabled(controller.saveState == .saving)
            if controller.canSavePreview {
                switch controller.saveState {
                case .saving: ProgressView("Đang lưu vào Kho…")
                case .saved: Label("Đã lưu vào Kho", systemImage: "checkmark.circle")
                case .ready, .failed:
                    if case .failed(let error) = controller.saveState {
                        Text(error.message).font(.footnote)
                    }
                    Button(controller.saveState == .ready ? "Lưu ảnh vào Kho" : "Thử lưu lại") {
                        controller.savePreview(jobID: preview.jobID)
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                Text("Ảnh này chỉ có thể xem trong công cụ.").font(.footnote)
            }
        }
    }

    private func clock(_ seconds: Double) -> String {
        let value = Int(min(seconds, Double(Int32.max)))
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}

private struct CCCLBPlayer: UIViewRepresentable {
    let controller: CCCLBController

    func makeUIView(context: Context) -> Container {
        let view = Container()
        view.controller = controller
        return view
    }

    func updateUIView(_ view: Container, context: Context) {}

    final class Container: UIView {
        weak var controller: CCCLBController?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.controller?.mountWorker(in: self)
            }
        }
    }
}


private struct LabDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}


private struct LabZoom: UIViewRepresentable {
    let image: UIImage
    let onZoom: () -> Void

    func makeUIView(context: Context) -> ZoomView {
        let view = ZoomView()
        view.photo.image = image
        view.onZoom = onZoom
        view.addSubview(view.photo)
        view.maximumZoomScale = 6
        view.delegate = view
        return view
    }

    func updateUIView(_ view: ZoomView, context: Context) {}

    final class ZoomView: UIScrollView, UIScrollViewDelegate {
        let photo = UIImageView()
        var onZoom: (() -> Void)?
        private var previousSize = CGSize.zero

        override func layoutSubviews() {
            super.layoutSubviews()
            if bounds.size != previousSize, let image = photo.image, bounds.width > 0, bounds.height > 0 {
                previousSize = bounds.size
                zoomScale = 1
                let ratio = min(bounds.width / image.size.width, bounds.height / image.size.height)
                photo.frame = CGRect(x: 0, y: 0, width: image.size.width * ratio, height: image.size.height * ratio)
                contentSize = photo.bounds.size
            }
            photo.center = CGPoint(x: max(bounds.width, contentSize.width) / 2,
                                   y: max(bounds.height, contentSize.height) / 2)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }
        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { onZoom?() }
    }
}
