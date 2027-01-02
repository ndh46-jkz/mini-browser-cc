import SwiftUI
import UIKit
import WebKit
import UniformTypeIdentifiers

struct CCCLBWorkspaceView: View {
    @ObservedObject var controller: CCCLBController
    @AppStorage("ccclb.actual.expanded") private var expanded = false
    @State private var displayURL: (Int, String)?
    @State private var candidate: Int?
    @State private var showCandidates = false
    @State private var discard = false
    @State private var stopping = false
    @State private var replacing = false
    @State private var zoom = false
    @State private var copiedField: String?
    let done: () -> Void
    let switchSource: () -> Void
    let differentResource: Bool

    private var preset: CCCLBPreset { controller.preset }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let notice = controller.notice, !notice.isEmpty {
                    NoticeBanner(text: notice)
                }
                if showsPlayer {
                    CCCLBCaptureSection(
                        controller: controller,
                        preset: preset,
                        onStop: { stopping = true }
                    )
                } else if let preview = controller.preview, controller.phase == .previewReady {
                    if controller.gridCount > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(0..<controller.gridCount, id: \.self) { i in
                                    Button("Lưới \(i + 1)") { controller.selectGrid(i) }.buttonStyle(.bordered)
                                        .tint(controller.currentGrid == i ? Color.accentColor : Color.secondary)
                                }
                            }
                        }.disabled(controller.saveState == .saving)
                    }
                    CCCLBResultSection(
                        controller: controller,
                        preview: preview,
                        onZoom: {
                            controller.interaction(.labZoom)
                            zoom = true
                        },
                        onDiscard: { discard = true },
                        onRecompose: { controller.edit(recompose: true) },
                        onRepair: { controller.edit(recompose: false) },
                        onSave: { controller.savePreview(jobID: preview.jobID) },
                        onVisible: { controller.previewVisible() }
                    )
                    if let measured = measuredRun {
                        CCCLBActualConfigSection(
                            measured: measured,
                            captureReport: controller.captureReport,
                            preview: preview,
                            actualAction: controller.run?.action,
                            streamURL: preview.locator?.rawValue ?? "",
                            webURL: preview.sourcePage?.rawValue,
                            isExpanded: $expanded,
                            copiedField: $copiedField
                        )
                    }
                    Picker("Mốc lấy lại", selection: $controller.sampling) {
                        ForEach(FrameSampling.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.disabled(controller.saveState == .saving)
                    CCCLBResultOptionsSection(
                        controller: controller,
                        onRetrySame: { restart(same: true) },
                        onRescan: { restart(same: false) }
                    )
                    .disabled(controller.saveState == .saving)
                } else if controller.phase == .cleaning {
                    ProgressCard(text: "Đang giải phóng trình lấy khung…")
                } else {
                    prepareContent
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .id(showsPlayer ? "worker" : controller.preview?.jobID.uuidString ?? "source")
        .fullScreenCover(isPresented: $zoom) {
            if let preview = controller.preview { ZoomPhoto(image: preview.image) }
        }
        .navigationTitle("CCCLB")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .onChange(of: controller.mode) { _ in controller.interaction(.labChangeMode) }
        .onChange(of: controller.preview?.jobID) { _ in zoom = false }
        .confirmationDialog("Dừng lấy khung? Lượt đang chạy sẽ bị hủy.", isPresented: $stopping, titleVisibility: .visible) {
            Button("Dừng lấy khung", role: .destructive) { stop() }
            Button("Tiếp tục", role: .cancel) {}
        }
        .confirmationDialog("Dùng nguồn video hiện tại? Lượt đang chạy sẽ dừng và các lưới chưa lưu sẽ bị bỏ.", isPresented: $replacing, titleVisibility: .visible) {
            Button("Dùng nguồn mới", role: .destructive, action: switchSource)
            Button("Giữ ảnh hiện tại", role: .cancel) {}
        }
        .confirmationDialog("Bỏ ảnh tạm và các khung đã giữ?", isPresented: $discard, titleVisibility: .visible) {
            Button("Bỏ ảnh tạm", role: .destructive) { controller.discard() }
            Button("Giữ lại", role: .cancel) {}
        }
        .toolbar {
            ToolbarItemGroup(placement: .confirmationAction) {
                if !showsPlayer && canCancelNonCapture {
                    Button("Hủy") { stop() }
                }
                Button(showsPlayer ? "Thu nhỏ" : "Xong", action: done)
            }
        }
        .onAppear {
            controller.appear()
            if controller.phase == .idle { controller.start() }
            else if differentResource { replacing = true }
            else if controller.pinned { controller.compareSource { replacing = true } }
        }
        .onChange(of: controller.saveState) { if $0 == .saved { done() } }
        .onDisappear { controller.disappeared() }
    }

    @ViewBuilder
    private var prepareContent: some View {
        if case .stopped(let reason) = controller.phase {
            NoticeBanner(text: reason.message)
        }
        CCCLBSourceCard(
            controller: controller,
            selectedIndex: selected,
            problem: problem,
            showCandidates: $showCandidates,
            displayURL: $displayURL,
            onSelect: { index in
                controller.interaction(.labSelect, row: index)
                candidate = index
            },
            onRescan: { restart(same: false) }
        )
        if !controller.confirming && controller.phase != .acquiringSource {
            CCCLBPrepareControls(
                controller: controller,
                selectedIndex: selected,
                problem: problem,
                onStart: {
                    if let row = selectedRow, row.available, controller.unavailable(row) == nil {
                        controller.confirm(candidate: row.index, preset: preset)
                    }
                },
                onRetrySame: { restart(same: true) },
                onRescan: { restart(same: false) }
            )
            .disabled(controller.saveState == .saving)
        }
        if let measured = measuredRun, measured.attempt > 0 {
            CCCLBActualConfigSection(
                measured: measured,
                captureReport: controller.captureReport,
                preview: nil,
                actualAction: controller.run?.action,
                streamURL: controller.canRetry ? controller.confirmedURL : "",
                webURL: controller.sessionPage?.rawValue,
                isExpanded: $expanded,
                copiedField: $copiedField
            )
        }
    }

    private var measuredRun: LabRun? {
        guard let run = controller.captureRun ?? controller.run, run.attempt > 0 else { return nil }
        return run
    }

    private var showsPlayer: Bool {
        switch controller.phase {
        case .loading, .capturing, .finalizing: return true
        default: return false
        }
    }

    private var canCancelNonCapture: Bool {
        switch controller.phase {
        case .acquiringSource, .selecting: return true
        default: return false
        }
    }

    private var selected: Int? {
        guard let rows = controller.candidates?.rows else { return nil }
        if let candidate, let row = rows.first(where: { $0.index == candidate && $0.available }) {
            return row.index
        }
        if let row = rows.first(where: { $0.previous == true && $0.available }) {
            return row.index
        }
        let availableRows = rows.filter(\.available)
        if let playing = availableRows.first(where: { $0.playing == true }) { return playing.index }
        if availableRows.count == 1 {
            return availableRows[0].index
        }
        return nil
    }

    private var selectedRow: CCCLBCandidate? {
        guard let selected else { return nil }
        return controller.candidates?.rows.first(where: { $0.index == selected })
    }

    private var problem: String? {
        guard let row = selectedRow else { return nil }
        return controller.unavailable(row)
    }

    private func restart(same: Bool) {
        if differentResource || !controller.hasCurrentDocument {
            if controller.gridCount > 0 { replacing = true }
            else { switchSource() }
            return
        }
        candidate = nil
        displayURL = nil
        showCandidates = false
        if controller.phase == .selecting || controller.phase == .acquiringSource {
            // No worker yet. Cleanup synchronously revokes the previous ticket.
            controller.cancel(.user)
        }
        if same && controller.canRetry {
            controller.retry(preset: preset)
        } else {
            controller.start(refresh: true)
        }
    }

    private func stop() {
        controller.interaction(.labCancel)
        controller.cancel()
    }
}

// MARK: - Shared Formatting Helpers

private enum CCCLBFormat {
    static let commonModes: [LabMode] = [.auto, .native, .parity, .immediate]

    static func clock(_ seconds: Double) -> String {
        let value = Int(min(max(0, seconds), Double(Int32.max)))
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    static func duration(ms: Int) -> String {
        let safe = max(0, ms)
        if safe < 1000 { return "\(safe) ms" }
        let seconds = Double(safe) / 1000
        return String(format: "%.1f giây", locale: Locale(identifier: "vi_VN"), seconds)
    }

    static func elapsed(seconds: Int) -> String {
        let safe = max(0, seconds)
        if safe < 60 { return "\(safe) giây" }
        return String(format: "%d:%02d", safe / 60, safe % 60)
    }

    static func bytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, count)), countStyle: .file)
    }

    static func originLabel(_ evidence: String) -> String {
        switch evidence {
        case "direct": return "Trang video"
        case "network": return "Yêu cầu trình phát"
        case "timing": return "Tài nguyên đã tải"
        case "html": return "HTML"
        case "iframe": return "Khung nhúng"
        default: return "Trình phát"
        }
    }

    static func attemptTitle(_ attempt: LabRun.Attempt, in run: LabRun) -> String {
        if let actual = run.actual?.first(where: { $0.attempt == attempt.id }) {
            switch actual.engine {
            case .avFoundation: return "AVFoundation · Range"
            case .native: return "Native"
            case .hls: return "HLS " + (actual.version ?? "—")
            }
        }
        let samples = run.events.filter { $0.attempt == attempt.id }
        if samples.first?.event.hasPrefix("avFallback ") == true {
            return "AVFoundation"
        }
        guard let engineEvent = samples.first(where: { $0.event.hasPrefix("engine ") })?.event else {
            return "Chưa xác định"
        }
        let actual = String(engineEvent.dropFirst(7).prefix { $0 != " " })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !actual.isEmpty && actual != "—" else {
            return "Chưa xác định"
        }
        let lower = actual.lowercased()
        if lower == "hls" || lower.contains("hls") {
            if let boot = samples.first(where: { $0.event.hasPrefix("boot ") })?.event {
                let body = String(boot.dropFirst(5))
                if let raw = extractToken("lib=", from: body), raw.hasPrefix("ccclb-hls-") {
                    let version = String(raw.dropFirst("ccclb-hls-".count))
                    return "HLS " + version
                }
            }
        }
        return actual
    }

    static func attemptSucceeded(_ attempt: LabRun.Attempt) -> Bool {
        let outcome = attempt.outcome ?? ""
        return outcome == "preview" || outcome == "partial" || outcome == "sampled"
    }

    static func attemptFailed(_ attempt: LabRun.Attempt) -> Bool {
        let outcome = attempt.outcome ?? ""
        return outcome == "chuyển" || outcome.hasPrefix("fallback ") || outcome.hasPrefix("avFailed ") ||
            outcome == "timeout" || outcome == "user" || outcome == "background" ||
            outcome == "memory" || outcome == "mediaLoad" || outcome == "mediaDecode"
    }

    static func attemptOutcomeCaption(_ attempt: LabRun.Attempt) -> String? {
        guard let outcome = attempt.outcome, !outcome.isEmpty else { return nil }
        if outcome == "preview" { return nil }
        if outcome == "sampled" { return "Đã lấy khung · Dựng lưới bị dừng" }
        if outcome == "partial" { return "Kết quả một phần" }
        if outcome == "chuyển" { return "Đã chuyển phương án" }
        if outcome.hasPrefix("fallback ") { return String(outcome.dropFirst("fallback ".count)) }
        if outcome.hasPrefix("avFailed ") { return String(outcome.dropFirst("avFailed ".count)) }
        return outcome
    }

    private static func extractToken(_ prefix: String, from text: String) -> String? {
        for part in text.split(separator: " ") {
            if part.hasPrefix(prefix) {
                return String(part.dropFirst(prefix.count))
            }
        }
        return nil
    }
}

private struct NoticeBanner: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.subheadline)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct ProgressCard: View {
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - State 1: Chuẩn bị

private struct CCCLBSourceCard: View {
    @ObservedObject var controller: CCCLBController
    let selectedIndex: Int?
    let problem: String?
    @Binding var showCandidates: Bool
    @Binding var displayURL: (Int, String)?
    let onSelect: (Int) -> Void
    let onRescan: () -> Void

    private var rows: [CCCLBCandidate] { controller.candidates?.rows ?? [] }
    private var activeRow: CCCLBCandidate? { rows.first(where: { $0.index == selectedIndex }) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Nguồn video")
                    .font(.headline)
                Spacer()
                Button("Dò lại", action: onRescan)
                    .font(.subheadline.weight(.medium))
                    .disabled(controller.confirming || controller.saveState == .saving)
            }

            if controller.phase == .acquiringSource {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Đang xác minh trang nguồn…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } else if controller.confirming {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Đang xác minh video…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } else if let activeRow {
                selectedSummaryButton(activeRow)
                if let problem {
                    Text(problem)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                if showCandidates {
                    Divider()
                    candidateList
                }
            } else if !rows.isEmpty {
                candidateList
            } else {
                emptySourceRow
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func selectedSummaryButton(_ row: CCCLBCandidate) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                showCandidates.toggle()
            }
        } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(.tertiarySystemFill))
                    .frame(width: 52, height: 52)
                    .overlay {
                        Image(systemName: "film")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                VStack(alignment: .leading, spacing: 3) {
                    Text(rows.count == 1 ? "Video đã phát hiện" : "Video \(row.index + 1)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(metadataLine(row))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(row.available ? "Đang được chọn" : "Không hỗ trợ")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(row.available ? Color.green : Color.orange)
                }
                Spacer(minLength: 8)
                Image(systemName: showCandidates ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var candidateList: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        onSelect(row.index)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: selectedIndex == row.index ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(selectedIndex == row.index ? Color.accentColor : Color.secondary)
                                .font(.body)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Video \(row.index + 1) · \(row.kind)")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(detailLine(row))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!row.available)

                    if selectedIndex == row.index {
                        Text(verbatim: displayURL?.0 == row.index ? (displayURL?.1 ?? "") : "Đang đọc URL nguồn…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .padding(.leading, 28)
                            .textSelection(.enabled)
                            .onAppear {
                                displayURL = nil
                                controller.displayLocator(row) { raw in
                                    if selectedIndex == row.index { displayURL = (row.index, raw) }
                                }
                            }
                            .onDisappear {
                                if displayURL?.0 == row.index { displayURL = nil }
                            }
                    }
                }
            }
        }
    }

    private var emptySourceRow: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.tertiarySystemFill))
                .frame(width: 52, height: 52)
                .overlay {
                    Image(systemName: "film.stack")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            VStack(alignment: .leading, spacing: 3) {
                Text("Chưa có nguồn video hợp lệ")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Text("Bấm Dò lại sau khi trang video tải xong.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func metadataLine(_ row: CCCLBCandidate) -> String {
        var parts = [row.kind]
        if row.duration > 0 && row.duration < Double(Int32.max) {
            parts.append(CCCLBFormat.clock(row.duration))
        }
        if row.width > 0 && row.height > 0 {
            parts.append("\(row.width)×\(row.height)")
        }
        if row.previous == true {
            parts.append("Trùng URL trước")
        }
        return parts.joined(separator: " · ")
    }

    private func detailLine(_ row: CCCLBCandidate) -> String {
        guard row.available else { return "Không hỗ trợ định dạng này" }
        var parts = [CCCLBFormat.originLabel(row.evidence), row.embedded || row.nested == true ? "iframe" : "trang"]
        if row.width > 0 && row.height > 0 { parts.append("\(row.width)×\(row.height)") }
        if row.duration > 0 && row.duration < Double(Int32.max) { parts.append(CCCLBFormat.clock(row.duration)) }
        if row.previous == true { parts.append("Trùng URL trước") }
        return parts.joined(separator: " · ")
    }
}

private struct CCCLBPrepareControls: View {
    @ObservedObject var controller: CCCLBController
    let selectedIndex: Int?
    let problem: String?
    let onStart: () -> Void
    let onRetrySame: () -> Void
    let onRescan: () -> Void

    private var layoutSegmentBinding: Binding<String> {
        Binding(
            get: { controller.layout == "embedded" ? "portrait" : controller.layout },
            set: { value in
                controller.layout = value
                if value != "embedded" { controller.cropInset = -1.0 }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Số khung")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Picker("Số khung", selection: $controller.preset) {
                    ForEach(CCCLBPreset.allCases, id: \.self) { item in
                        Text("\(item.rawValue) khung").tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Bố cục")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if controller.candidates?.rows.first(where: { $0.index == selectedIndex })?.kind == "MP4" {
                        Text("MP4 · HTTP Range").font(.caption)
                    } else { optionsMenu }
                }
                Picker("Bố cục", selection: layoutSegmentBinding) {
                    Text("Auto").tag("auto")
                    Text("Ngang").tag("landscape")
                    Text("Dọc").tag("portrait")
                }
                .pickerStyle(.segmented)
                if controller.layout == "embedded" {
                    Text("Đang chọn bố cục Dọc nhúng ngang (9:16).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if controller.phase == .selecting {
                Button(action: onStart) {
                    Label("Lấy \(controller.preset.rawValue) khung", systemImage: "film")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(selectedIndex == nil || problem != nil || controller.invalidSource)

                Text("Bấm Hủy để đổi phương án engine hoặc cách dò.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                if controller.canRetry {
                    Button(action: onRetrySame) {
                        Label("Lấy \(controller.preset.rawValue) khung · cùng nguồn", systemImage: "film")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                } else {
                    Button(action: onRescan) {
                        Label("Dò nguồn video", systemImage: "arrow.clockwise")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                if controller.activeScan {
                    Text("Dò chủ động: thử phát tắt tiếng 0,55 giây ở mỗi tài liệu. Có thể thay đổi vị trí phát.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var optionsMenu: some View {
        Menu {
            Menu("Phương án engine: \(controller.mode.rawValue)") {
                Button("Đặt lại tự học Auto", action: controller.resetLearning)
                Section("Thường dùng") {
                    ForEach(CCCLBFormat.commonModes, id: \.self) { mode in
                        Button {
                            controller.mode = mode
                        } label: {
                            if controller.mode == mode {
                                Label(mode.rawValue, systemImage: "checkmark")
                            } else {
                                Text(mode.rawValue)
                            }
                        }
                    }
                }
                Section("Nâng cao") {
                    ForEach(LabMode.allCases.filter { !CCCLBFormat.commonModes.contains($0) }, id: \.self) { mode in
                        Button {
                            controller.mode = mode
                        } label: {
                            if controller.mode == mode {
                                Label(mode.rawValue, systemImage: "checkmark")
                            } else {
                                Text(mode.rawValue)
                            }
                        }
                    }
                }
            }
            Divider()
            Button {
                let next = controller.layout != "embedded"
                controller.layout = next ? "embedded" : "portrait"
                if !next { controller.cropInset = -1.0 }
            } label: {
                if controller.layout == "embedded" {
                    Label("Dọc nhúng ngang (9:16)", systemImage: "checkmark")
                } else {
                    Text("Dọc nhúng ngang (9:16)")
                }
            }
            if controller.phase != .selecting {
                Divider()
                Button {
                    controller.activeScan.toggle()
                } label: {
                    if controller.activeScan {
                        Label("Dò chủ động lần tới", systemImage: "checkmark")
                    } else {
                        Text("Dò chủ động lần tới")
                    }
                }
            }
        } label: {
            Label(controller.mode.rawValue, systemImage: "slider.horizontal.3")
                .font(.caption.weight(.medium))
        }
    }
}

// MARK: - State 2: Đang lấy khung

private struct CCCLBCaptureSection: View {
    @ObservedObject var controller: CCCLBController
    let preset: CCCLBPreset
    let onStop: () -> Void

    private var frameTotal: Int { max(1, controller.run?.frames ?? preset.rawValue) }

    private var isRange: Bool { controller.run?.actual?.last?.engine == .avFoundation }

    private var statusTitle: String {
        if controller.run?.offlineAtMs != nil { return "Đang dựng lưới…" }
        if isRange { return "Khung đã lấy" }
        switch controller.phase {
        case .finalizing: return "Đang ghép ảnh…"
        case .capturing: return "Đang lấy khung"
        default: return controller.run?.action == "crop" ? "Đang mở khung tạm…" : "Đang chuẩn bị…"
        }
    }

    private var modeLabel: String {
        if controller.run?.action == "crop" { return "Ghép lại" }
        if let run = controller.run, let attempt = run.attempts.last, run.actual?.last?.attempt == attempt.id {
            return CCCLBFormat.attemptTitle(attempt, in: run)
        }
        return controller.run?.mode?.rawValue ?? controller.mode.rawValue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            CCCLBPlayer(controller: controller)
                .frame(maxWidth: .infinity)
                .frame(height: 210)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    if let image = controller.nativePreview {
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.black)
                    } else if !controller.firstImage && (controller.progress == 0 || controller.stage != "Đang chờ khung đầu…") {
                        ZStack {
                            Color.black
                            VStack(spacing: 10) {
                                ProgressView()
                                    .tint(.white)
                                Text(controller.stage)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .multilineTextAlignment(.center)
                            }
                            .padding(20)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(statusTitle)
                        .font(.headline)
                    Spacer()
                    Text("\(controller.progress)/\(frameTotal)")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.primary)
                }

                if isRange, let requests = controller.run?.rangeRequests, let bytes = controller.run?.loadedBytes {
                    Text("Range · \(requests) yêu cầu · \(CCCLBFormat.bytes(bytes)) dữ liệu nhận")
                        .font(.caption.monospacedDigit())
                }
                if controller.phase == .capturing || isRange {
                    ProgressView(value: Double(min(controller.progress, frameTotal)), total: Double(frameTotal))
                } else {
                    ProgressView()
                }

                if let run = controller.run {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        HStack {
                            Text("Đã chạy \(CCCLBFormat.elapsed(seconds: run.workerSeconds))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(modeLabel)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            Button("Dừng lấy khung", role: .destructive, action: onStop)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

// MARK: - State 3: Kết quả

private struct CCCLBResultSection: View {
    @ObservedObject var controller: CCCLBController
    let preview: CCCLBPreview
    let onZoom: () -> Void
    let onDiscard: () -> Void
    let onRecompose: () -> Void
    let onRepair: () -> Void
    let onSave: () -> Void
    let onVisible: () -> Void

    private var frames: [CCCLBReport.Frame] { preview.report.frames }
    private var counts: [CCCLBFrameStatus: Int] { Dictionary(grouping: frames, by: \.status).mapValues(\.count) }
    private var validCount: Int { counts[.valid, default: 0] }
    private var originalCaptureMs: Int? {
        if let report = controller.captureReport {
            return report.loadMs + report.captureMs
        }
        return nil
    }

    private var layoutSegmentBinding: Binding<String> {
        Binding(
            get: { controller.layout == "embedded" ? "portrait" : controller.layout },
            set: { value in
                controller.layout = value
                if value != "embedded" { controller.cropInset = -1.0 }
            }
        )
    }

    private var embeddedLayoutBinding: Binding<Bool> {
        Binding(
            get: { controller.layout == "embedded" },
            set: { enabled in
                controller.layout = enabled ? "embedded" : "portrait"
                if !enabled { controller.cropInset = -1.0 }
            }
        )
    }

    private var crop15Binding: Binding<Bool> {
        Binding(
            get: { controller.cropInset == 0.15 },
            set: { enabled in
                guard controller.layout == "embedded" else { return }
                controller.cropInset = enabled ? 0.15 : 0.0
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 8) {
                Button(action: onZoom) {
                    Image(uiImage: preview.image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Phóng to ảnh lưới khung hình")

                Text("Chạm ảnh để xem toàn màn hình")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .onAppear(perform: onVisible)

            HStack(alignment: .firstTextBaseline) {
                Text("\(validCount)/\(frames.count) khung")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(validCount == frames.count ? Color.green : Color.orange)
                Spacer()
                Text(summaryRightText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if validCount != frames.count {
                Text("Đen \(counts[.black, default: 0]) · Trùng \(counts[.duplicate, default: 0]) · Chưa xác minh \(counts[.unconfirmed, default: 0]) · Thiếu \(counts[.missing, default: 0])")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if controller.hasTiles {
                recomposeControls
            } else {
                Text("Không còn bộ khung tạm để ghép lại.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            saveAndDiscardControls
        }
    }

    private var summaryRightText: String {
        var parts = [String]()
        if let originalCaptureMs {
            parts.append(CCCLBFormat.duration(ms: originalCaptureMs))
        }
        parts.append(CCCLBFormat.bytes(preview.jpeg.count))
        return parts.joined(separator: " · ")
    }

    private var recomposeControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Bố cục", selection: layoutSegmentBinding) {
                Text("Auto").tag("auto")
                Text("Ngang").tag("landscape")
                Text("Dọc").tag("portrait")
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 10) {
                Toggle("Dọc nhúng ngang (9:16)", isOn: embeddedLayoutBinding)
                    .font(.subheadline)
                if controller.layout == "embedded" {
                    Toggle("Crop 15% mỗi cạnh", isOn: crop15Binding)
                        .font(.subheadline)
                    Text("Center 9:16 toàn chiều cao, thu vào 15% mỗi cạnh không tích lũy.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button(action: onRecompose) {
                    Text("Ghép lại")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if validCount < frames.count {
                VStack(alignment: .leading, spacing: 6) {
                    Button("Thử lại \(frames.count - validCount) khung · \(controller.mode.rawValue)", action: onRepair)
                        .disabled(controller.invalidSource)
                        .buttonStyle(.borderedProminent)
                    Text("Kiểm tra lại nguồn và một mốc cũ trước khi ghép.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .disabled(controller.saveState == .saving)
    }

    @ViewBuilder
    private var saveAndDiscardControls: some View {
        VStack(spacing: 10) {
            if controller.canSavePreview {
                switch controller.saveState {
                case .saving:
                    ProgressView("Đang lưu vào Kho…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                case .saved:
                    Label("Đã lưu vào Kho", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.green)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                case .ready, .failed:
                    if case .failed(let error) = controller.saveState {
                        Text(error.message)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button(action: onSave) {
                        Label(controller.saveState == .ready ? "Lưu ảnh vào Kho" : "Thử lưu lại",
                              systemImage: "tray.and.arrow.down")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            } else {
                Text("Ảnh này chỉ có thể xem trong công cụ.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button("Bỏ ảnh tạm", role: .destructive, action: onDiscard)
                .font(.subheadline.weight(.medium))
                .padding(.vertical, 6)
                .disabled(controller.saveState == .saving)
        }
    }
}

// MARK: - Cấu hình thực (Addendum ưu tiên)

private struct CCCLBActualConfigSection: View {
    let measured: LabRun
    let captureReport: CCCLBReport?
    let preview: CCCLBPreview?
    let actualAction: String?
    let streamURL: String
    let webURL: String?
    @Binding var isExpanded: Bool
    @Binding var copiedField: String?

    private var requestedModeText: String {
        measured.mode?.rawValue ?? (measured.action == "crop" ? "Ghép lại" : "—")
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 14) {
                attemptsBlock
                Divider()
                timingBlock
                if !streamURL.isEmpty || (webURL?.isEmpty == false) {
                    Divider()
                    urlBlock
                }
            }
            .padding(.top, 10)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                Text("Cấu hình thực")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text("\(requestedModeText) · \(measured.attempt) lượt")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var attemptsBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Phương án thực tế")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            ForEach(measured.attempts) { item in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: attemptIcon(item))
                        .font(.subheadline)
                        .foregroundStyle(attemptColor(item))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(CCCLBFormat.attemptTitle(item, in: measured))
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                        if let note = CCCLBFormat.attemptOutcomeCaption(item) {
                            Text(note)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    Text(item.milliseconds.map(CCCLBFormat.duration(ms:)) ?? "—")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var timingBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let requests = measured.rangeRequests, let bytes = measured.loadedBytes {
                metricRow("Range · \(requests) yêu cầu", value: CCCLBFormat.bytes(bytes))
            }
            if let report = captureReport {
                metricRow("Nạp nguồn (lượt đạt)", value: CCCLBFormat.duration(ms: report.loadMs))
                metricRow("Lấy khung (lượt đạt)", value: CCCLBFormat.duration(ms: report.captureMs))
            }
            if let preview {
                metricRow(actualAction == "crop" ? "Ghép lại gần nhất" : "Ghép ảnh",
                          value: CCCLBFormat.duration(ms: preview.report.composeMs))
            }
            if let confirmed = measured.confirmedAtMs, measured.elapsedMs >= confirmed {
                metricRow("Tổng capture gốc", value: CCCLBFormat.duration(ms: measured.elapsedMs - confirmed))
            }
            if let duration = captureReport?.duration ?? preview?.report.duration,
               duration > 0 && duration < Double(Int32.max) {
                metricRow("Thời lượng video", value: CCCLBFormat.clock(duration))
            }
            if let preview {
                let valid = preview.report.frames.filter { $0.status == .valid }.count
                metricRow("Khung hợp lệ", value: "\(valid)/\(preview.report.frames.count) khung")
                metricRow("Dung lượng ảnh", value: CCCLBFormat.bytes(preview.jpeg.count))
            }
        }
    }

    private var urlBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !streamURL.isEmpty {
                urlRow(title: "URL stream", value: streamURL, field: "stream")
            }
            if let webURL, !webURL.isEmpty {
                urlRow(title: "URL web", value: webURL, field: "web")
            }
        }
    }

    private func urlRow(title: String, value: String, field: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .center, spacing: 10) {
                Text(verbatim: value)
                    .font(.caption)
                    .foregroundStyle(.blue)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .privacySensitive()
                Button {
                    UIPasteboard.general.string = value
                    copiedField = field
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        if copiedField == field { copiedField = nil }
                    }
                } label: {
                    Image(systemName: copiedField == field ? "checkmark" : "doc.on.doc")
                        .font(.subheadline)
                        .foregroundStyle(copiedField == field ? Color.green : Color.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Sao chép \(title)")
            }
        }
    }

    private func metricRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.primary)
        }
    }

    private func attemptIcon(_ item: LabRun.Attempt) -> String {
        if CCCLBFormat.attemptSucceeded(item) { return "checkmark.circle" }
        if CCCLBFormat.attemptFailed(item) { return "xmark.circle" }
        return "clock"
    }

    private func attemptColor(_ item: LabRun.Attempt) -> Color {
        if CCCLBFormat.attemptSucceeded(item) { return .green }
        if CCCLBFormat.attemptFailed(item) { return .red }
        return .secondary
    }
}

private struct CCCLBResultOptionsSection: View {
    @ObservedObject var controller: CCCLBController
    let onRetrySame: () -> Void
    let onRescan: () -> Void
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Số khung", selection: $controller.preset) {
                    ForEach(CCCLBPreset.allCases, id: \.self) { item in
                        Text("\(item.rawValue) khung").tag(item)
                    }
                }
                .pickerStyle(.segmented)

                if controller.currentKind == "MP4" {
                    Text("MP4 · AVFoundation qua HTTP Range")
                } else {
                Picker("Phương án engine", selection: $controller.mode) {
                    Section("Thường dùng") {
                        ForEach(CCCLBFormat.commonModes, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    Section("Nâng cao") {
                        ForEach(LabMode.allCases.filter { !CCCLBFormat.commonModes.contains($0) }, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                }
                .pickerStyle(.menu)
                }

                Toggle("Dò chủ động lần tới", isOn: $controller.activeScan)
                    .font(.subheadline)
                if controller.activeScan {
                    Text("Thử phát tắt tiếng 0,55 giây ở mỗi tài liệu. Có thể thay đổi vị trí phát.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    if controller.canRetry {
                        Button("Làm lại toàn bộ", action: onRetrySame)
                            .buttonStyle(.borderedProminent)
                            .frame(maxWidth: .infinity)
                    }
                    Button("Dò lại", action: onRescan)
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.top, 10)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(.secondary)
                Text("Tùy chọn & làm lại")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(controller.mode.rawValue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - Player & Shared Zoom Viewer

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

struct ZoomPhoto: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            LabZoom(image: image, onZoom: {})
            Button("Xong") { dismiss() }.buttonStyle(.borderedProminent).padding()
        }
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
        let tap = UITapGestureRecognizer(target: view, action: #selector(ZoomView.toggleZoom(_:)))
        tap.numberOfTapsRequired = 2
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: ZoomView, context: Context) {}

    final class ZoomView: UIScrollView, UIScrollViewDelegate {
        let photo = UIImageView()
        var onZoom: (() -> Void)?
        private var previousSize = CGSize.zero

        @objc func toggleZoom(_ tap: UITapGestureRecognizer) {
            if zoomScale > 1 { setZoomScale(1, animated: true); return }
            let p = tap.location(in: photo)
            let size = CGSize(width: bounds.width / 3, height: bounds.height / 3)
            zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }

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
