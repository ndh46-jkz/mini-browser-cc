import SwiftUI
import UIKit

struct TabFilterOptionsSheet: View {
    let title: String
    let options: [String]
    let names: [String: String]
    let selected: String
    let choose: (String) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 8)], spacing: 8) {
                    ForEach(options.filter { query.isEmpty || (names[$0] ?? $0).localizedCaseInsensitiveContains(query) },
                            id: \.self) { option in
                        Button {
                            choose(option)
                            dismiss()
                        } label: {
                            Text(names[option] ?? option)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .tint(option == selected ? .blue : .secondary)
                        .accessibilityAddTraits(option == selected ? .isSelected : [])
                    }
                }
                .padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query)
            .toolbar { Button("Đóng") { dismiss() } }
        }
    }
}

struct MetadataIntent: Identifiable {
    let id: UUID
    let revision: BrowserStore.OrganizerRevision
}

struct TabNoteSheet: View {
    let store: BrowserStore
    let intent: MetadataIntent
    var onCommit: ((BrowserStore.OrganizerUndo?) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var original = ""
    @State private var draftURL: ExactResourceURL?
    @State private var loaded = false
    @State private var error: String?
    @State private var confirmsDiscard = false

    var body: some View {
        NavigationStack {
            Group {
                if loaded {
                    VStack {
                        TextEditor(text: $draft)
                            .accessibilityLabel("Ghi chú")
                            .padding()
                        let alternatives = intent.revision.alternateNotes(for: intent.id)
                        if !alternatives.isEmpty {
                            DisclosureGroup("Ghi chú cũ được giữ lại (\(alternatives.count))") {
                                ScrollView {
                                    VStack(alignment: .leading, spacing: 12) {
                                        ForEach(alternatives.indices, id: \.self) { index in
                                            Text(alternatives[index]).textSelection(.enabled)
                                        }
                                    }
                                }
                                .frame(maxHeight: 180)
                            }
                            .padding(.horizontal)
                        }
                    }
                } else {
                    Text("Tab không còn khả dụng.")
                }
            }
            .navigationTitle("Ghi chú tab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") {
                        if draft == original { dismiss() } else { confirmsDiscard = true }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        guard loaded else { return }
                        do {
                            let undo = try store.saveTabNote(draft, on: intent.id, at: intent.revision)
                            let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                            Diagnostics.shared.usage(trimmed.isEmpty ? .noteDelete : .noteSave, surface: .noteSheet)
                            onCommit?(undo)
                            dismiss()
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                    .disabled(!loaded || draft == original)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("Xóa nội dung", role: .destructive) { draft = "" }
                        .disabled(draft.isEmpty)
                }
            }
            .confirmationDialog("Bỏ thay đổi ghi chú?", isPresented: $confirmsDiscard) {
                Button("Bỏ thay đổi", role: .destructive) {
                    Diagnostics.shared.usage(.noteDiscard, surface: .noteSheet, outcome: .cancel)
                    dismiss()
                }
            }
            .alert("Không thể lưu", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
        .interactiveDismissDisabled(draft != original)
        .onAppear {
            guard let tab = intent.revision.tab(intent.id),
                  !store.pendingDeletedIDs.contains(intent.id) else { return }
            if draftURL == nil {
                draftURL = tab.exactResourceURL
                store.beginMetadataDraft(for: tab.exactResourceURL)
            }
            if !loaded {
                draft = tab.note ?? ""
                original = draft
                loaded = true
            }
        }
        .onDisappear {
            if let draftURL {
                store.endMetadataDraft(for: draftURL)
                self.draftURL = nil
            }
        }
    }
}

struct TabMembershipSheet: View {
    // The picker displays the frozen intent. Commit checks live state.
    let store: BrowserStore
    let targets: Set<UUID>
    let revision: BrowserStore.OrganizerRevision
    var removing = false
    var canCreate = false
    var onCommit: ((BrowserStore.OrganizerUndo?) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<UUID> = []
    @State private var initial: Set<UUID> = []
    @State private var didLoad = false
    @State private var draftURLs: Set<ExactResourceURL> = []
    @State private var query = ""
    @State private var newName = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if canCreate {
                    Section("Tạo và gắn nhóm thẻ") {
                        TextField("Tên nhóm thẻ", text: $newName)
                        Button("Tạo và gắn") {
                            guard let id = targets.first else { return }
                            do {
                                let undo = try store.editOrganizer(.createTag(newName, assigningTo: id), at: revision)
                                Diagnostics.shared.usage(.organizerTagCreate, surface: .groupPicker, outcome: undo != nil ? .done : .cancel)
                                onCommit?(undo)
                                dismiss()
                            } catch {
                                Diagnostics.shared.usage(.organizerTagCreate, surface: .groupPicker, outcome: .blocked)
                                self.error = error.localizedDescription
                            }
                        }
                        .disabled(picked != initial || newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                ForEach(revision.catalog.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { tag in
                    Button {
                        if picked.remove(tag.id) == nil { picked.insert(tag.id) }
                    } label: {
                        HStack {
                            Text(tag.name.isEmpty ? "Nhóm thẻ cũ (tên trống)" : tag.name)
                            Spacer()
                            if picked.contains(tag.id) { Image(systemName: "checkmark") }
                        }
                    }
                    .accessibilityAddTraits(picked.contains(tag.id) ? .isSelected : [])
                }
            }
            .searchable(text: $query)
            .navigationTitle(canCreate ? "Nhóm thẻ" : "\(removing ? "Gỡ nhóm thẻ" : "Gắn nhóm thẻ") · \(targets.count) tab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        do {
                            let remove = removing ? picked : initial.subtracting(picked)
                            let add = removing ? [] : picked.subtracting(initial)
                            let undo = try store.editOrganizer(.membership(targets, add: add, remove: remove), at: revision)
                            Diagnostics.shared.usage(.organizerTagMembership, surface: .groupPicker, outcome: undo != nil ? .done : .cancel)
                            onCommit?(undo)
                            dismiss()
                        } catch {
                            Diagnostics.shared.usage(.organizerTagMembership, surface: .groupPicker, outcome: .blocked)
                            self.error = error.localizedDescription
                        }
                    }
                    .disabled(picked == initial)
                }
            }
            .alert("Không thể lưu", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
        .onAppear {
            if draftURLs.isEmpty {
                draftURLs = Set(targets.compactMap { revision.tab($0)?.exactResourceURL })
                for url in draftURLs { store.beginMetadataDraft(for: url) }
            }
            guard !didLoad else { return }
            didLoad = true
            if canCreate, targets.count == 1, let id = targets.first {
                let assigned = Set(revision.tab(id)?.tagIDs ?? [])
                initial = assigned
                picked = assigned
            }
        }
        .onDisappear {
            for url in draftURLs { store.endMetadataDraft(for: url) }
            draftURLs.removeAll()
        }
    }
}


private struct OrganizerDragHandle: UIViewRepresentable {
    let tabID: UUID
    let onBeginDrag: (UUID) -> OrganizerDragSession
    let onSessionEnd: (UUID, UIDropOperation) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(tabID: tabID, onBeginDrag: onBeginDrag, onSessionEnd: onSessionEnd)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true
        view.isAccessibilityElement = true
        view.accessibilityLabel = "Kéo thả tab"
        view.accessibilityHint = "Kéo để gắn vào tab chính hoặc vùng tách khỏi tab chính"

        let iconView = UIImageView(image: UIImage(systemName: "line.3.horizontal"))
        iconView.tintColor = .secondaryLabel
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),
        ])

        let interaction = UIDragInteraction(delegate: context.coordinator)
        interaction.isEnabled = true
        view.addInteraction(interaction)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.tabID = tabID
        context.coordinator.onBeginDrag = onBeginDrag
        context.coordinator.onSessionEnd = onSessionEnd
    }

    final class Coordinator: NSObject, UIDragInteractionDelegate {
        var tabID: UUID
        var onBeginDrag: (UUID) -> OrganizerDragSession
        var onSessionEnd: (UUID, UIDropOperation) -> Void
        private var lastSession: OrganizerDragSession?

        init(
            tabID: UUID,
            onBeginDrag: @escaping (UUID) -> OrganizerDragSession,
            onSessionEnd: @escaping (UUID, UIDropOperation) -> Void
        ) {
            self.tabID = tabID
            self.onBeginDrag = onBeginDrag
            self.onSessionEnd = onSessionEnd
        }

        func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
            let dragSession = onBeginDrag(tabID)
            lastSession = dragSession
            session.localContext = dragSession.token

            let provider = NSItemProvider()
            let tokenData = dragSession.tokenData
            provider.registerDataRepresentation(
                forTypeIdentifier: OrganizerDragSession.dropTypeIdentifier,
                visibility: .ownProcess
            ) { completion in
                completion(tokenData, nil)
                return nil
            }
            let item = UIDragItem(itemProvider: provider)
            item.localObject = dragSession
            return [item]
        }

        func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem, session: UIDragSession) -> UITargetedDragPreview? {
            guard let view = interaction.view else { return nil }
            let count = (item.localObject as? OrganizerDragSession)?.targets.count ?? lastSession?.targets.count ?? 1

            let pill = UIView()
            pill.backgroundColor = .secondarySystemBackground
            pill.layer.cornerRadius = 16
            pill.layer.masksToBounds = true
            pill.layer.borderWidth = 1
            pill.layer.borderColor = UIColor.separator.cgColor

            let stack = UIStackView()
            stack.axis = .horizontal
            stack.spacing = 6
            stack.alignment = .center
            stack.translatesAutoresizingMaskIntoConstraints = false

            let icon = UIImageView(image: UIImage(systemName: "square.stack"))
            icon.tintColor = .label
            icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)

            let label = UILabel()
            label.font = .systemFont(ofSize: 14, weight: .semibold)
            label.textColor = .label
            label.text = count == 1 ? "Di chuyển 1 tab" : "Di chuyển \(count) tab"

            stack.addArrangedSubview(icon)
            stack.addArrangedSubview(label)
            pill.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 12),
                stack.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -12),
                stack.topAnchor.constraint(equalTo: pill.topAnchor, constant: 8),
                stack.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -8),
            ])
            let size = pill.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            pill.frame = CGRect(origin: .zero, size: size)

            let params = UIPreviewParameters()
            params.backgroundColor = .clear
            let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            let target = UIPreviewTarget(container: view, center: center)
            return UITargetedDragPreview(view: pill, parameters: params, target: target)
        }

        func dragInteraction(_ interaction: UIDragInteraction, session: UIDragSession, didEndWith operation: UIDropOperation) {
            guard let endedToken = (session.localContext as? UUID) ?? lastSession?.token else { return }
            lastSession = nil
            onSessionEnd(endedToken, operation)
        }
    }
}

private struct OrganizerDropDelegate: DropDelegate {
    let destination: OrganizerDragDestination
    let isActiveDrag: () -> Bool
    let canAcceptHover: () -> Bool
    let onHoverChange: (OrganizerDragDestination?) -> Void
    let onPerformDrop: (OrganizerDragDestination, DropInfo) -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        isActiveDrag() && info.hasItemsConforming(to: [OrganizerDragSession.dropTypeIdentifier])
    }

    func dropEntered(info: DropInfo) {
        if validateDrop(info: info), canAcceptHover() {
            onHoverChange(destination)
        } else {
            onHoverChange(nil)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info), canAcceptHover() else {
            onHoverChange(nil)
            return DropProposal(operation: .forbidden)
        }
        onHoverChange(destination)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        onHoverChange(nil)
    }

    func performDrop(info: DropInfo) -> Bool {
        guard validateDrop(info: info) else {
            onHoverChange(nil)
            return false
        }
        return onPerformDrop(destination, info)
    }
}

struct TabOrganizer: View {
    let store: BrowserStore
    @ObservedObject private var changes: TabListChanges
    @State private var query = ""
    @State private var selected: Set<UUID> = []
    @State private var tag: UUID?
    @State private var domain = ""
    @State private var route: Route?
    @State private var confirmation: Confirmation?
    @State private var error: String?
    @State private var undo: BrowserStore.OrganizerUndo?
    @State private var undoExpiry: Task<Void, Never>?
    @State private var projection = Projection()
    @Environment(\.scenePhase) private var scenePhase
    @State private var dragSession: OrganizerDragSession?
    @State private var inFlightDropToken: UUID?
    @State private var hoveredDropTarget: OrganizerDragDestination?
    @State private var pendingDragConfirmation: PendingDragConfirmation?

    private final class Projection {
        weak var snapshot: TabListSnapshot?
        var query = ""
        var tag: UUID?
        var domain = ""
        var rows: [BrowserTab] = []
        var ids: Set<UUID> = []

        func update(_ source: TabListSnapshot, query: String, tag: UUID?, domain: String) {
            guard snapshot !== source || self.query != query || self.tag != tag || self.domain != domain else { return }
            let timing = Diagnostics.shared.begin()
            defer { Diagnostics.shared.end(.organizerProjection, timing) }
            let filter = Diagnostics.shared.begin()
            defer { Diagnostics.shared.end(.organizerFilter, filter) }
            (rows, ids) = source.organizerRows(query: query, tag: tag, domain: domain)
            snapshot = source
            self.query = query
            self.tag = tag
            self.domain = domain
        }

        func clear() {
            snapshot = nil
            rows = []
            ids = []
        }
    }

    init(store: BrowserStore) {
        self.store = store
        _changes = ObservedObject(wrappedValue: store.tabListChanges)
    }

    private enum Route: Identifiable {
        case note(MetadataIntent), tags(Set<UUID>, BrowserStore.OrganizerRevision, Bool), parent(Set<UUID>, BrowserStore.OrganizerRevision), catalog, domains
        var id: Int {
            switch self {
            case .note: return 0
            case .tags: return 1
            case .parent: return 2
            case .catalog: return 3
            case .domains: return 4
            }
        }
    }

    private struct Confirmation {
        let title: String
        let action: () -> Void
    }

    private struct PendingDragConfirmation: Equatable {
        let session: OrganizerDragSession
        let destination: OrganizerDragDestination
        let title: String
    }

    var body: some View {
        let snapshot = store.tabListSnapshot()
        projection.update(snapshot, query: query, tag: tag, domain: domain)
        let visible = projection.rows
        let visibleIDs = projection.ids
        let targets = selected.intersection(visibleIDs)
        return List {
            Section {
                Button {
                    route = .catalog
                } label: {
                    Label(tag.flatMap { id in snapshot.tags.first { $0.id == id }?.name } ?? "Nhóm thẻ", systemImage: "tag")
                }
                Button {
                    route = .domains
                } label: {
                    Label(domain.isEmpty ? "Tất cả tên miền" : domain, systemImage: "globe")
                }
                if tag != nil || !domain.isEmpty {
                    Button("Xóa bộ lọc") { tag = nil; domain = "" }
                }
            }
            Section {
                HStack {
                    Text("Đã chọn \(targets.count)/\(visible.count)")
                    Spacer()
                    if selected.count > targets.count {
                        Text("\(selected.count - targets.count) ngoài bộ lọc").foregroundColor(.secondary)
                    }
                }
                if !visibleIDs.isEmpty {
                    Button("Chọn mọi kết quả") {
                        confirmation = Confirmation(title: "Chọn \(visibleIDs.count) kết quả hiện tại?") {
                            guard liveVisibleIDs() == visibleIDs else {
                                error = BrowserStore.OrganizerError.stale.localizedDescription
                                return
                            }
                            selected = visibleIDs
                        }
                    }
                }
                if !selected.isEmpty { Button("Bỏ chọn tất cả") { selected.removeAll() } }
                if !targets.isEmpty { actions(targets) }
            }
            Section {
                ForEach(visible) { tab in
                    let isHovered = hoveredDropTarget == .root(tab.id)
                    HStack(spacing: 4) {
                        Button {
                            if selected.remove(tab.id) == nil { selected.insert(tab.id) }
                        } label: {
                            HStack {
                                Image(systemName: selected.contains(tab.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(.accentColor)
                                if tab.groupRootID != nil {
                                    Image(systemName: "arrow.turn.down.right").foregroundColor(.secondary)
                                }
                                VStack(alignment: .leading) {
                                    Text(tab.title.isEmpty ? snapshot.domain(for: tab) : tab.title).lineLimit(1)
                                    Text(relationshipLabel(tab, snapshot: snapshot))
                                        .font(.caption).foregroundColor(.secondary).lineLimit(1)
                                }
                                Spacer()
                                if tab.hasNote { Image(systemName: "note.text").foregroundColor(.secondary) }
                                if tab.hasTags { Image(systemName: "tag").foregroundColor(.secondary) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected.contains(tab.id) ? .isSelected : [])

                        OrganizerDragHandle(
                            tabID: tab.id,
                            onBeginDrag: { draggedID in
                                beginDrag(from: draggedID, visibleIDs: visibleIDs)
                            },
                            onSessionEnd: { endedToken, operation in
                                handleSessionEnd(endedToken: endedToken, operation: operation)
                            }
                        )
                        .frame(width: 44, height: 44)
                    }
                    .padding(.vertical, 2)
                    .padding(.horizontal, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isHovered ? Color.accentColor.opacity(0.12) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(isHovered ? Color.accentColor : Color.clear, lineWidth: 1.5)
                    )
                    .onDrop(
                        of: [OrganizerDragSession.dropTypeIdentifier],
                        delegate: OrganizerDropDelegate(
                            destination: .root(tab.id),
                            isActiveDrag: { dragSession != nil },
                            canAcceptHover: {
                                guard let session = dragSession else { return false }
                                return session.canAcceptHover(
                                    destination: .root(tab.id),
                                    currentRevision: store.organizerRevision,
                                    currentFilterContext: currentFilterContext(),
                                    recoveryRequired: store.recoveryRequired,
                                    hasPendingClose: !store.pendingDeletedIDs.isEmpty,
                                    isRootTab: { id in OrganizerDragPlanner.isExistingRoot(id, in: store) }
                                )
                            },
                            onHoverChange: { next in
                                if next == nil {
                                    if hoveredDropTarget == .root(tab.id) { hoveredDropTarget = nil }
                                } else if hoveredDropTarget != next {
                                    hoveredDropTarget = next
                                }
                            },
                            onPerformDrop: { dest, info in
                                handleDrop(destination: dest, info: info)
                            }
                        )
                    )
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Tổ chức tab")
        .searchable(text: $query, prompt: "Tìm tab")
        .safeAreaInset(edge: .top) {
            if dragSession != nil {
                detachDropZone()
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let undo {
                FeedbackBanner(
                    message: "Đã áp dụng thay đổi",
                    icon: "arrow.uturn.backward",
                    actionTitle: "Hoàn tác",
                    action: {
                        do {
                            try store.undoOrganizer(undo)
                            Diagnostics.shared.usage(.organizerUndo, surface: .organizer)
                        } catch {
                            Diagnostics.shared.usage(.organizerUndo, surface: .organizer, outcome: .stale)
                            self.error = error.localizedDescription
                        }
                        clearUndo()
                    },
                    close: clearUndo
                )
            }
        }
        .sheet(item: $route) { route in
            switch route {
            case let .note(intent):
                TabNoteSheet(store: store, intent: intent, onCommit: showUndo)
            case let .tags(ids, revision, removing):
                TabMembershipSheet(store: store, targets: ids, revision: revision, removing: removing, onCommit: showUndo)
            case let .parent(ids, revision):
                ParentTabSheet(store: store, targets: ids) { id in
                    do {
                        let undo = try store.editOrganizer(.reparent(ids, to: id), at: revision)
                        Diagnostics.shared.usage(.organizerReparent, surface: .organizer, outcome: undo != nil ? .done : .cancel)
                        showUndo(undo)
                    } catch {
                        Diagnostics.shared.usage(.organizerReparent, surface: .organizer, outcome: .blocked)
                        throw error
                    }
                }
            case .catalog:
                TagCatalogSheet(store: store, onCommit: showUndo) { tag = $0 }
            case .domains:
                TabFilterOptionsSheet(title: "Tên miền", options: snapshot.domains, names: [:], selected: domain) {
                    domain = $0
                }
            }
        }
        .confirmationDialog(confirmation?.title ?? "", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), titleVisibility: .visible
        ) {
            if let confirmation {
                Button("Xác nhận", action: confirmation.action)
                Button("Hủy", role: .cancel) {}
            }
        }
        .confirmationDialog(pendingDragConfirmation?.title ?? "", isPresented: Binding(
            get: { pendingDragConfirmation != nil },
            set: { if !$0 { pendingDragConfirmation = nil } }
        ), titleVisibility: .visible) {
            if let pending = pendingDragConfirmation {
                Button("Xác nhận") {
                    confirmPendingDrag(pending)
                }
                Button("Hủy", role: .cancel) {
                    if pendingDragConfirmation?.session.token == pending.session.token {
                        Diagnostics.shared.usage(.organizerReparent, surface: .organizer, outcome: .cancel)
                        pendingDragConfirmation = nil
                    }
                }
            }
        }
        .alert("Không thể cập nhật tab", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
        .onAppear { Diagnostics.shared.count(.organizerOpen) }
        .onDisappear {
            clearDragState(cancelConfirmation: true)
            clearUndo()
            projection.clear()
            Diagnostics.shared.count(.organizerClose)
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                clearDragState(cancelConfirmation: true)
            }
        }
        .onChange(of: query) { _ in clearDragState(cancelConfirmation: true) }
        .onChange(of: tag) { _ in clearDragState(cancelConfirmation: true) }
        .onChange(of: domain) { _ in clearDragState(cancelConfirmation: true) }
        .onChange(of: changes.revision) { _ in
            if let tag, !store.tagCatalog.contains(where: { $0.id == tag }) { self.tag = nil }
            let live = selected.filter { store.tab(withID: $0) != nil && !store.pendingDeletedIDs.contains($0) }
            if live != selected { selected = live }
        }
        .onChange(of: selected) { Diagnostics.shared.quantity(.organizerSelection, UInt64($0.count)) }
    }

    private func currentFilterContext() -> OrganizerFilterContext {
        OrganizerFilterContext(query: query, tag: tag, domain: domain)
    }

    private func liveVisibleIDs() -> Set<UUID> {
        projection.update(store.tabListSnapshot(), query: query, tag: tag, domain: domain)
        return projection.ids
    }

    private func detachDropZone() -> some View {
        let isHovered = hoveredDropTarget == .detach
        let count = dragSession?.targets.count ?? 0
        return HStack(spacing: 10) {
            Image(systemName: "arrow.uturn.left.circle.fill")
                .foregroundColor(isHovered ? .accentColor : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(count > 1 ? "Tách \(count) tab khỏi tab chính" : "Tách khỏi tab chính")
                    .font(.subheadline.weight(.semibold))
                Text("Giữ nguyên nhóm thẻ và ghi chú")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isHovered ? Color.accentColor.opacity(0.16) : Color(.secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isHovered ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: isHovered ? 2 : 1)
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial)
        .onDrop(
            of: [OrganizerDragSession.dropTypeIdentifier],
            delegate: OrganizerDropDelegate(
                destination: .detach,
                isActiveDrag: { dragSession != nil },
                canAcceptHover: {
                    guard let session = dragSession else { return false }
                    return session.canAcceptHover(
                        destination: .detach,
                        currentRevision: store.organizerRevision,
                        currentFilterContext: currentFilterContext(),
                        recoveryRequired: store.recoveryRequired,
                        hasPendingClose: !store.pendingDeletedIDs.isEmpty,
                        isRootTab: { id in OrganizerDragPlanner.isExistingRoot(id, in: store) }
                    )
                },
                onHoverChange: { next in
                    if next == nil {
                        if hoveredDropTarget == .detach { hoveredDropTarget = nil }
                    } else if hoveredDropTarget != next {
                        hoveredDropTarget = next
                    }
                },
                onPerformDrop: { dest, info in
                    handleDrop(destination: dest, info: info)
                }
            )
        )
    }

    private func beginDrag(from draggedID: UUID, visibleIDs: Set<UUID>) -> OrganizerDragSession {
        let session = OrganizerDragPlanner.makeSession(
            token: UUID(),
            draggedID: draggedID,
            selected: selected,
            visibleIDs: liveVisibleIDs(),
            filterContext: currentFilterContext(),
            store: store
        )
        inFlightDropToken = nil
        hoveredDropTarget = nil
        pendingDragConfirmation = nil
        dragSession = session
        return session
    }

    private func handleSessionEnd(endedToken: UUID, operation: UIDropOperation) {
        let isCanceledOrForbidden = (operation == .cancel || operation == .forbidden)
        if OrganizerDragPlanner.shouldClearOnSessionEnd(
            endedToken: endedToken,
            isCanceledOrForbidden: isCanceledOrForbidden,
            currentSession: dragSession,
            inFlightDropToken: inFlightDropToken
        ) {
            clearDragState(cancelConfirmation: false)
        }
    }

    private func handleDrop(destination: OrganizerDragDestination, info: DropInfo) -> Bool {
        guard let capturedSession = dragSession, !capturedSession.committed else {
            return false
        }
        let providers = info.itemProviders(for: [OrganizerDragSession.dropTypeIdentifier])
        guard providers.count == 1, let provider = providers.first else {
            Diagnostics.shared.usage(.organizerReparent, surface: .organizer, outcome: .blocked)
            clearDragSessionIfMatching(capturedSession.token)
            return false
        }
        // Prevent session-end(.move) from clearing dragSession before async token verification finishes.
        guard inFlightDropToken == nil else { return false }
        inFlightDropToken = capturedSession.token
        hoveredDropTarget = nil

        provider.loadDataRepresentation(forTypeIdentifier: OrganizerDragSession.dropTypeIdentifier) { data, _ in
            DispatchQueue.main.async {
                finishVerifiedDrop(
                    payloadData: data,
                    capturedSession: capturedSession,
                    destination: destination
                )
            }
        }
        return true
    }

    private func finishVerifiedDrop(
        payloadData: Data?,
        capturedSession: OrganizerDragSession,
        destination: OrganizerDragDestination
    ) {
        if inFlightDropToken == capturedSession.token {
            inFlightDropToken = nil
        }
        // Bind exact UTF-8 token bytes to both the captured drop session and current live session.
        guard OrganizerDragPlanner.verifyDropToken(
            payloadData: payloadData,
            capturedSession: capturedSession,
            currentSession: dragSession
        ) else {
            // Do NOT clear an unrelated newer session if a late/mismatched callback arrives.
            if dragSession?.token == capturedSession.token {
                clearDragState(cancelConfirmation: false)
            }
            return
        }
        var session = capturedSession
        clearDragState(cancelConfirmation: false)

        let currentVisibleIDs = liveVisibleIDs()
        let decision = OrganizerDragPlanner.evaluate(
            session: session,
            destination: destination,
            store: store,
            currentVisibleIDs: currentVisibleIDs,
            currentFilterContext: currentFilterContext()
        )
        switch decision {
        case .noOp:
            Diagnostics.shared.usage(.organizerReparent, surface: .organizer, outcome: .cancel)
        case .blocked(let message):
            let outcome: Diagnostics.UsageOutcome = session.revision != store.organizerRevision ? .stale : .blocked
            Diagnostics.shared.usage(.organizerReparent, surface: .organizer, outcome: outcome)
            error = message
        case .valid(let targets, let dest):
            if targets.count == 1 {
                session.committed = true
                commitDrag(targets: targets, destination: dest, revision: session.revision)
            } else {
                let title: String
                switch dest {
                case .detach:
                    title = "Tách \(targets.count) tab khỏi tab chính?"
                case .root(let rootID):
                    let parent = store.tab(withID: rootID)
                    let snapshot = store.tabListSnapshot()
                    let parentName = parent.map { $0.title.isEmpty ? snapshot.domain(for: $0) : $0.title } ?? "tab chính"
                    title = "Chuyển \(targets.count) tab vào “\(parentName)”?"
                }
                pendingDragConfirmation = PendingDragConfirmation(
                    session: session,
                    destination: dest,
                    title: title
                )
            }
        }
    }

    private func confirmPendingDrag(_ pending: PendingDragConfirmation) {
        // Guard exact current pending confirmation & token before clearing or committing.
        guard let current = pendingDragConfirmation,
              current == pending,
              current.session.token == pending.session.token,
              !current.session.committed else {
            return
        }
        pendingDragConfirmation = nil
        var session = current.session
        let currentVisibleIDs = liveVisibleIDs()
        let decision = OrganizerDragPlanner.evaluate(
            session: session,
            destination: current.destination,
            store: store,
            currentVisibleIDs: currentVisibleIDs,
            currentFilterContext: currentFilterContext()
        )
        switch decision {
        case .noOp:
            Diagnostics.shared.usage(.organizerReparent, surface: .organizer, outcome: .cancel)
        case .blocked(let message):
            let outcome: Diagnostics.UsageOutcome = session.revision != store.organizerRevision ? .stale : .blocked
            Diagnostics.shared.usage(.organizerReparent, surface: .organizer, outcome: outcome)
            error = message
        case .valid(let targets, let dest):
            session.committed = true
            commitDrag(targets: targets, destination: dest, revision: session.revision)
        }
    }

    private func commitDrag(targets: Set<UUID>, destination: OrganizerDragDestination, revision: BrowserStore.OrganizerRevision) {
        let rootID: UUID? = {
            if case .root(let id) = destination { return id }
            return nil
        }()
        do {
            let undo = try store.editOrganizer(.reparent(targets, to: rootID), at: revision)
            Diagnostics.shared.usage(.organizerReparent, surface: .organizer, outcome: undo != nil ? .done : .cancel)
            showUndo(undo)
        } catch let orgError as BrowserStore.OrganizerError {
            Diagnostics.shared.usage(.organizerReparent, surface: .organizer, outcome: orgError == .stale ? .stale : .blocked)
            self.error = orgError.localizedDescription
        } catch {
            Diagnostics.shared.usage(.organizerReparent, surface: .organizer, outcome: .blocked)
            self.error = error.localizedDescription
        }
    }

    private func clearDragSessionIfMatching(_ token: UUID) {
        guard dragSession?.token == token else { return }
        clearDragState(cancelConfirmation: false)
    }

    private func clearDragState(cancelConfirmation: Bool) {
        dragSession = nil
        inFlightDropToken = nil
        hoveredDropTarget = nil
        if cancelConfirmation {
            pendingDragConfirmation = nil
        }
    }

    private func relationshipLabel(_ tab: BrowserTab, snapshot: TabListSnapshot) -> String {
        if let root = tab.groupRootID, let parent = store.tab(withID: root) { return "Tab phụ · \(parent.title)" }
        let children = snapshot.childCount(for: tab.id)
        return children > 0 ? "Tab chính · \(children) tab phụ" : "Tab độc lập"
    }

    private func actions(_ ids: Set<UUID>) -> some View {
        let revision = store.organizerRevision
        let children = Set(ids.filter { store.tab(withID: $0)?.groupRootID != nil })
        return Menu("Thao tác cho \(ids.count) tab") {
            Button("Gắn nhóm thẻ") { route = .tags(ids, revision, false) }
            Button("Gỡ nhóm thẻ") { route = .tags(ids, revision, true) }
            Button("Chọn tab chính") {
                if ids.contains(where: store.hasChildren) {
                    error = "Hãy tách nhóm của tab chính trước khi chuyển tab đó thành tab phụ."
                } else {
                    route = .parent(ids, revision)
                }
            }
            if !children.isEmpty {
                Button("Tách tab phụ đã chọn") {
                    routeConfirmation(.reparent(children, to: nil), at: revision, title: "Tách \(children.count) tab phụ?")
                }
            }
            if ids.count == 1, let id = ids.first, let tab = store.tab(withID: id) {
                Button("Ghi chú") { route = .note(MetadataIntent(id: id, revision: store.organizerRevision)) }
                if tab.groupRootID == nil, store.hasChildren(id) {
                    Button("Tách nhóm") {
                        let count = store.childTabs(of: id).count
                        routeConfirmation(.dissolve(id), at: revision, title: "Tách \(count) tab phụ khỏi nhóm?")
                    }
                } else if let root = tab.groupRootID {
                    Button("Đôn thành tab chính") {
                        let count = store.childTabs(of: root).count + 1
                        routeConfirmation(.promote(id), at: revision, title: "Đổi tab chính trong nhóm \(count) tab?")
                    }
                }
            }
        }
    }

    private func routeConfirmation(_ edit: BrowserStore.OrganizerEdit, at revision: BrowserStore.OrganizerRevision, title: String) {
        let timing = Diagnostics.shared.begin()
        defer { Diagnostics.shared.end(.organizerPreparation, timing) }
        confirmation = Confirmation(title: title) {
            commit(edit, at: revision)
        }
    }

    private static func usageAction(for edit: BrowserStore.OrganizerEdit) -> Diagnostics.UsageAction {
        switch edit {
        case .createTag: return .organizerTagCreate
        case .renameTag: return .organizerTagRename
        case .deleteTag: return .organizerTagDelete
        case .membership: return .organizerTagMembership
        case .note: return .noteSave
        case .reparent: return .organizerReparent
        case .dissolve: return .organizerDissolve
        case .promote: return .tabsBranchPromote
        }
    }

    private func commit(_ edit: BrowserStore.OrganizerEdit, at revision: BrowserStore.OrganizerRevision) {
        let action = Self.usageAction(for: edit)
        do {
            let undo = try store.editOrganizer(edit, at: revision)
            Diagnostics.shared.usage(action, surface: .organizer, outcome: undo != nil ? .done : .cancel)
            showUndo(undo)
        } catch {
            Diagnostics.shared.usage(action, surface: .organizer, outcome: .blocked)
            self.error = error.localizedDescription
        }
    }

    private func showUndo(_ value: BrowserStore.OrganizerUndo?) {
        guard let value else { return }
        clearUndo()
        undo = value
        undoExpiry = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 6_000_000_000) } catch { return }
            clearUndo()
        }
    }

    private func clearUndo() {
        undoExpiry?.cancel()
        undoExpiry = nil
        undo = nil
    }
}

private struct ParentTabSheet: View {
    let store: BrowserStore
    let targets: Set<UUID>
    let choose: (UUID) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var candidate: BrowserTab?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List(options) { tab in
                Button {
                    candidate = tab
                } label: {
                    VStack(alignment: .leading) {
                        Text(tab.title.isEmpty ? tab.domain : tab.title).lineLimit(1)
                        Text(tab.urlString).font(.caption).foregroundColor(.secondary).lineLimit(1)
                    }
                }
            }
            .searchable(text: $query, prompt: "Tìm tab chính")
            .navigationTitle("Chọn tab chính")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Hủy") { dismiss() } }
            .confirmationDialog(candidate.map { "Chuyển \(targets.count) tab vào “\($0.title)”?" } ?? "",
                                isPresented: Binding(get: { candidate != nil }, set: { if !$0 { candidate = nil } }),
                                titleVisibility: .visible) {
                if let candidate {
                    Button("Xác nhận") {
                        do {
                            try choose(candidate.id)
                            dismiss()
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                }
            }
            .alert("Không thể chuyển tab", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    private var options: [BrowserTab] {
        let timing = Diagnostics.shared.begin()
        defer { Diagnostics.shared.end(.organizerParentSelector, timing) }
        return store.tabs.filter {
            $0.groupRootID == nil && !store.pendingDeletedIDs.contains($0.id) && !targets.contains($0.id) &&
                (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) ||
                    $0.urlString.localizedCaseInsensitiveContains(query))
        }
    }
}

private struct TagCatalogSheet: View {
    @ObservedObject var store: BrowserStore
    let onCommit: (BrowserStore.OrganizerUndo?) -> Void
    let filter: (UUID?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var name = ""
    @State private var renaming: UUID?
    private struct Deletion {
        let id: UUID
        let revision: BrowserStore.OrganizerRevision
    }
    @State private var deleting: Deletion?
    @State private var revision: BrowserStore.OrganizerRevision?
    @State private var error: String?

    var body: some View {
        let counts = membershipCounts
        return NavigationStack {
            List {
                Section(renaming == nil ? "Tạo nhóm thẻ" : "Đổi tên nhóm thẻ") {
                    TextField("Tên nhóm thẻ", text: $name)
                    Button("Lưu") {
                        if let renaming { apply(.renameTag(renaming, name)) }
                        else { apply(.createTag(name)) }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if renaming != nil { Button("Hủy đổi tên") { reset() } }
                }
                Button("Tất cả nhóm thẻ") { filter(nil); dismiss() }
                ForEach(store.tagCatalog.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { tag in
                    HStack {
                        Button {
                            filter(tag.id)
                            dismiss()
                        } label: {
                            Text(tag.name.isEmpty ? "Nhóm thẻ cũ (tên trống)" : tag.name)
                                .lineLimit(1)
                        }
                        .buttonStyle(.borderless)
                        Spacer()
                        Text("\(counts[tag.id, default: 0])").foregroundColor(.secondary)
                        Menu {
                            Button("Đổi tên") {
                                name = tag.name
                                renaming = tag.id
                                revision = store.organizerRevision
                            }
                            Button("Xóa nhóm thẻ", role: .destructive) {
                                deleting = Deletion(id: tag.id, revision: store.organizerRevision)
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle").accessibilityLabel("Quản lý nhóm thẻ")
                        }
                        .disabled(renaming != nil || !name.isEmpty)
                    }
                }
            }
            .searchable(text: $query, prompt: "Tìm nhóm thẻ")
            .navigationTitle("Quản lý nhóm thẻ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Đóng") { dismiss() } }
            .confirmationDialog(deleting.map { "Xóa nhóm khỏi \(counts[$0.id, default: 0]) tab?" } ?? "",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible) {
                if let deleting {
                    Button("Xóa nhóm thẻ", role: .destructive) { apply(.deleteTag(deleting.id), at: deleting.revision) }
                }
            }
            .alert("Không thể cập nhật nhóm thẻ", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    private var membershipCounts: [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for tab in store.tabs {
            for id in tab.tagIDs ?? [] { counts[id, default: 0] += 1 }
        }
        return counts
    }

    private func apply(_ edit: BrowserStore.OrganizerEdit, at deletionRevision: BrowserStore.OrganizerRevision? = nil) {
        let action: Diagnostics.UsageAction
        switch edit {
        case .createTag: action = .organizerTagCreate
        case .renameTag: action = .organizerTagRename
        case .deleteTag: action = .organizerTagDelete
        case .membership: action = .organizerTagMembership
        case .note: action = .noteSave
        case .reparent: action = .organizerReparent
        case .dissolve: action = .organizerDissolve
        case .promote: action = .tabsBranchPromote
        }
        do {
            let undo = try store.editOrganizer(edit, at: deletionRevision ?? revision ?? store.organizerRevision)
            Diagnostics.shared.usage(action, surface: .organizer, outcome: undo != nil ? .done : .cancel)
            onCommit(undo)
            reset()
            if undo != nil { dismiss() }
        } catch {
            Diagnostics.shared.usage(action, surface: .organizer, outcome: .blocked)
            self.error = error.localizedDescription
        }
    }

    private func reset() {
        renaming = nil
        revision = nil
        name = ""
    }
}
