import SwiftUI
import UIKit
import WebKit
import UniformTypeIdentifiers

struct CCCLBWorkspaceView: View {
    @StateObject private var controller: CCCLBController
    @State private var preset: CCCLBPreset = .sixteen
    @State private var candidate: Int?
    @State private var removing = false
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
        .navigationTitle("CCCLB · 6.6.6 LAB")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "TRACE-LAB-666") { result in
            if case .failure = result { exportFailed = true }
        }
        .confirmationDialog("Xóa lịch sử TRACE 6.6.6 trên máy?", isPresented: $removing) {
            Button("Xóa TRACE LAB", role: .destructive) { controller.clearTrace() }
        }
        .toolbar {
            ToolbarItemGroup(placement: .confirmationAction) {
                if cancellable { Button("Hủy") { controller.cancel() } }
                Button("Xong") {
                    controller.disappeared()
                    done()
                }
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

    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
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
                if controller.canRetry && !showsPlayer {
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
                case .idle:
                    Button("Dò video") { controller.start() }
                case .acquiringSource:
                    ProgressView("Đang xác minh trang nguồn…")
                case .selecting:
                    if controller.confirming { ProgressView("Đang xác minh video…") }
                    else { selection }
                case .loading, .capturing, .finalizing:
                    progressView
                case .cleaning:
                    ProgressView("Đang giải phóng trình lấy khung…")
                case .previewReady:
                    if let preview = controller.preview { result(preview) }
                case .stopped(let reason):
                    Text(reason.message)
                }
                if !showsPlayer { history }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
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
                        candidate = row.index
                    } label: {
                        Label(candidateTitle(row), systemImage: selected == row.index ? "largecircle.fill.circle" : "circle")
                    }
                    .disabled(!row.available)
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
                ForEach(LabMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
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
                        Button("Thử lại cùng nguồn") {
                            candidate = nil
                            controller.retry(preset: preset)
                        }.buttonStyle(.borderedProminent)
                    }
                    Button("Dò lại") { candidate = nil; controller.start() }.buttonStyle(.bordered)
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
            if !controller.archive.runs.isEmpty || controller.traceError {
                HStack {
                    Button("Xuất TRACE (\(controller.archive.runs.count))") {
                        do {
                            document = LabDocument(data: try controller.archive.export())
                            exportFailed = false
                            exporting = true
                        } catch { exportFailed = true }
                    }
                    Spacer()
                    Button("Xóa TRACE", role: .destructive) { removing = true }
                        .disabled(cancellable || controller.phase == .cleaning || controller.saveState == .saving)
                }
                ForEach(controller.archive.runs) { run in
                    DisclosureGroup(run.summary) {
                        Text((run.effective + [run.last, "URL \(run.locator) · cleanup \(run.cleanup)"]).joined(separator: "\n"))
                            .font(.caption.monospaced())
                    }
                }
            }
        }.font(.footnote)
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
            ProgressView(value: Double(controller.progress), total: Double(preset.rawValue)) {
                Text("Đã xử lý \(controller.progress)/\(preset.rawValue) khung")
            }
        case .finalizing: ProgressView("Đang ghép ảnh…")
        default: ProgressView("Đang tải video…")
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
            Image(uiImage: preview.image)
                .resizable()
                .scaledToFit()
                .accessibilityLabel("Ảnh lưới khung hình video")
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
