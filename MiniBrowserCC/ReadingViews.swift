import SwiftUI

/// This bar only exists while the user is actually on the page in the run.
struct ReadingBar: View {
    let store: BrowserStore
    let run: ReadingRun
    let revision: UUID
    let context: () -> ToolbarContext
    let mayAdvance: () -> Bool
    let notice: (String) -> Void
    @State private var saving = false
    @Environment(\.scenePhase) private var phase

    private var last: Bool { store.readingTarget(from: run.index + 1, step: 1) == nil }

    var body: some View {
        VStack(spacing: 0) {
            ProgressView(value: Double(run.index + 1), total: Double(run.ids.count))
                .tint(.teal).accessibilityLabel("Tiến độ lượt duyệt")
            HStack(spacing: 4) {
                Button { store.pauseReading() } label: {
                    Image(systemName: "pause.fill").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Tạm dừng lượt duyệt")
                Text("\(run.index + 1)/\(run.ids.count)")
                    .monospacedDigit().font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                Button { _ = store.stepReading(-1, revision: revision) } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Trang trước trong lượt")
                .disabled(store.readingTarget(from: run.index - 1, step: -1) == nil || saving)
                Button(action: save) {
                    HStack(spacing: 4) {
                        if saving { ProgressView() } else { Image(systemName: "bookmark") }
                        Text(last ? "Lưu & xong" : "Lưu & tiếp")
                            .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.72)
                    }
                    .padding(.horizontal, 10).frame(minHeight: 44)
                    .background(Color.teal.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                }
                .disabled(saving)
                .accessibilityHint("Lưu địa chỉ chính xác vào Kho. Không đóng tab.")
                Button {
                    if store.stepReading(1, revision: revision), store.readingRun == nil { notice("Đã xong lượt duyệt") }
                } label: {
                    Image(systemName: last ? "checkmark" : "chevron.right")
                        .font(.headline).frame(width: 44, height: 44)
                }
                .disabled(saving)
                .accessibilityLabel(last ? "Kết thúc, giữ các tab" : "Tiếp theo, giữ tab này")
            }
            .buttonStyle(.plain).padding(.horizontal, 8)
        }
        .background(.bar)
    }

    private func save() {
        let origin = context()
        guard let raw = origin.location, !saving else { return }
        saving = true
        store.saveReadingPage(revision: revision, page: ExactResourceURL(raw), stillReading: {
            phase == .active && mayAdvance() && origin.permits(context(), in: store)
        }) { outcome in
            saving = false
            switch outcome {
            case .advanced: notice(store.readingRun == nil ? "Đã lưu vào Kho và kết thúc lượt" : "Đã lưu vào Kho")
            case .saved: notice("Đã lưu trang trước. Giữ vị trí hiện tại.")
            case .rejected: notice("Chưa lưu được. Kiểm tra trang và thử lại.")
            }
        }
    }
}

struct ReadingSetup: View {
    let store: BrowserStore
    let results: [TabID]
    let resultLabel: String
    let branch: [TabID]
    let started: () -> Void
    @State private var useBranch = false
    @State private var scope = BrowserStore.ReadingScope.all
    @State private var error = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let ids = useBranch ? branch : results
        let ready = store.readingCandidates(ids, scope: scope)
        return NavigationStack {
            List {
                if let run = store.readingRun {
                    Section("Đang dở") {
                        Button {
                            if store.resumeReading() { started() } else { error = true }
                        } label: {
                            Label("Tiếp tục · \(run.index + 1)/\(run.ids.count)", systemImage: "play.fill")
                        }
                        Button("Kết thúc lượt, giữ các tab") { store.endReading(); dismiss() }
                    }
                }
                Section("Nguồn") {
                    Picker("Danh sách", selection: $useBranch) {
                        Text(resultLabel).tag(false)
                        if !branch.isEmpty { Text("Con của nhánh đang đọc").tag(true) }
                    }
                    .pickerStyle(.inline)
                    Picker("Chọn tab", selection: $scope) {
                        ForEach(BrowserStore.ReadingScope.allCases, id: \.rawValue) { Text($0.rawValue).tag($0) }
                    }
                }
                Section {
                    ForEach(ready.prefix(4), id: \.self) { id in
                        if let tab = store.tab(withID: id) {
                            Text(tab.title.isEmpty ? tab.domain : tab.title).lineLimit(1)
                        }
                    }
                    if ready.count > 4 { Text("Và \(ready.count - 4) tab khác").foregroundStyle(.secondary) }
                    if ready.isEmpty { Text("Không còn tab phù hợp.") }
                } header: {
                    Text("Thứ tự đọc · \(ready.count)")
                } footer: {
                    Text("Gồm cả tab trong nhánh thu gọn. Lượt duyệt đi theo tab, bỏ qua tab đã đóng. Có thể tạm dừng và tiếp tục sau khi mở lại MiniCC. Không tự đóng hay đánh dấu đã kiểm tra.")
                }
                if error { Text("Danh sách đã thay đổi. Hãy chọn lại.").foregroundStyle(.red) }
            }
            .navigationTitle("Lượt duyệt").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Đóng") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                Button {
                    guard ready == store.readingCandidates(ids, scope: scope),
                          store.beginReading(ready, scope: scope) else { error = true; return }
                    started()
                } label: {
                    Text(store.readingRun == nil ? "Duyệt \(ready.count) tab" : "Thay lượt bằng \(ready.count) tab")
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent).disabled(ready.isEmpty).padding().background(.bar)
            }
        }
    }
}

struct LinkIntakeView: View {
    let store: BrowserStore
    let root: TabID
    let started: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var variants = false
    @State private var plan: BrowserStore.Intake?
    @State private var message = ""
    @State private var added = [TabID]()
    @FocusState private var editing: Bool

    var body: some View {
        NavigationStack {
            List {
                Section("Thêm tab con vào") {
                    Text(store.tab(withID: root)?.title ?? "Nhánh không còn mở").lineLimit(2)
                    if let tab = store.tab(withID: root) { Text(tab.urlString).font(.caption).foregroundStyle(.secondary) }
                }
                if added.isEmpty {
                    Section {
                        TextEditor(text: $text)
                            .focused($editing).autocorrectionDisabled().textInputAutocapitalization(.never)
                            .frame(minHeight: 105).font(.callout)
                            .accessibilityLabel("Mỗi dòng một URL")
                            .onChange(of: text) { _ in plan = nil; message = "" }
                        Toggle("Giữ URL khác chữ hoa, tham số hoặc vị trí", isOn: $variants)
                            .onChange(of: variants) { _ in plan = nil }
                    } header: {
                        Text("Dán từng URL HTTP hoặc HTTPS trên một dòng")
                    } footer: {
                        Text("Luôn bỏ địa chỉ trùng chính xác và mục đã kiểm tra. Tab đang mở giữ nguyên.")
                    }
                    if let plan {
                        Section("Sẽ thêm \(plan.urls.count) tab nền") {
                            LabeledContent("Trùng chính xác", value: "\(plan.repeated)")
                            LabeledContent("Gần giống", value: "\(plan.similar)")
                            LabeledContent("Đã kiểm tra", value: "\(plan.checked)")
                            LabeledContent("Không hợp lệ", value: "\(plan.invalid)")
                            ForEach(plan.urls, id: \.self) { Text($0.rawValue).font(.caption).textSelection(.enabled) }
                        }
                    }
                }
                if !message.isEmpty { Text(message) }
            }
            .navigationTitle("Gom liên kết").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Đóng") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    if !added.isEmpty {
                        Button("Xong") { dismiss() }
                        Spacer()
                        Button(store.readingRun == nil ? "Duyệt ngay" : "Thay lượt và duyệt") {
                            if store.beginReading(added, scope: .all) { started() }
                            else { message = "Các tab vừa thêm không còn mở." }
                        }.buttonStyle(.borderedProminent)
                    } else if let plan {
                        Button("Xem lại") { self.plan = nil; editing = true }
                        Spacer()
                        Button("Thêm \(plan.urls.count) tab") {
                            if let ids = store.acceptIntake(plan, text: text) {
                                added = ids
                                message = "Đã thêm \(ids.count) tab con. Chưa tải trang nào."
                            } else {
                                self.plan = nil
                                message = "Nhánh hoặc danh sách đã thay đổi. Hãy kiểm tra lại."
                            }
                        }.buttonStyle(.borderedProminent).disabled(plan.urls.isEmpty)
                    } else {
                        Button("Kiểm tra liên kết") {
                            editing = false
                            plan = store.previewIntake(text, root: root, keepVariants: variants)
                            message = plan == nil ? "Nhánh chưa sẵn sàng. Đóng danh sách tab rồi thử lại." : ""
                        }.buttonStyle(.borderedProminent).disabled(text.isEmpty)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 46).padding(.horizontal).padding(.vertical, 6).background(.bar)
            }
        }
    }
}

struct CleanupReview: View {
    let store: BrowserStore
    let pool: WebViewPool
    @Environment(\.dismiss) private var dismiss
    @State private var wide = false
    @State private var plan: BrowserStore.CleanupPlan?
    @State private var notice = ""
    @State private var confirm = false

    private func refresh() {
        plan = store.cleanupPlan(exactOnly: !wide, liveTabIDs: pool.liveTabIDs, activePiPTabID: pool.activePiPTabID)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Gộp cả URL gần giống", isOn: $wide)
                        .onChange(of: wide) { _ in notice = ""; refresh() }
                } footer: {
                    Text(wide ? "Có thể mất vị trí, chữ hoa hoặc tham số khác nhau. Giữ trang có ghi chú hoặc thẻ riêng."
                              : "Chỉ gộp URL giống từng byte. Tab đang phát PiP được ưu tiên. Các tab con có thể chuyển sang nhánh được giữ.")
                }
                if !notice.isEmpty { Text(notice) }
                if let plan {
                    Section("Sẽ đóng \(plan.count) tab") {
                        if plan.count == 0 { Text("Không còn tab có thể gộp với lựa chọn này.") }
                        ForEach(plan.replacements.keys.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                            if let loser = store.tab(withID: id), let winner = plan.replacements[id].flatMap(store.tab(withID:)) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Label("Giữ · " + winner.title, systemImage: "checkmark.circle").foregroundStyle(.teal)
                                    Text(winner.urlString).font(.caption)
                                    Label("Đóng · " + loser.title, systemImage: "minus.circle").foregroundStyle(.orange)
                                    if loser.exactResourceURL != winner.exactResourceURL { Text(loser.urlString).font(.caption) }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Soát tab trùng").navigationBarTitleDisplayMode(.inline)
            .onAppear { refresh() }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Đóng") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                if let plan, plan.count > 0 {
                    Button("Gộp và đóng \(plan.count) tab", role: .destructive) { confirm = true }
                        .buttonStyle(.bordered).padding(8)
                        .confirmationDialog("Không thể hoàn tác việc gộp.", isPresented: $confirm, titleVisibility: .visible) {
                            Button("Đóng \(plan.count) tab", role: .destructive) {
                                let removed = store.removeDuplicateTabs(liveTabIDs: pool.liveTabIDs,
                                                                       activePiPTabID: pool.activePiPTabID, approved: plan)
                                notice = removed == 0 ? "Danh sách đã thay đổi. Kiểm tra lại trước khi gộp." : "Đã gộp \(removed) tab."
                                refresh()
                            }
                            Button("Hủy", role: .cancel) {}
                        }
                }
            }
        }
    }
}
