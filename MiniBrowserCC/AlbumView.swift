import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

private enum AlbumIntakeOrigin {
    case none
    case link
    case localBatch
}

private struct AlbumFolderSubtreeSnapshot: Equatable {
    let rootFolder: ImageLibrary.Folder
    let folders: [ImageLibrary.Folder]
    let pictures: [ImageLibrary.Picture]

    static func capture(rootFolder: ImageLibrary.Folder, in library: ImageLibrary) -> AlbumFolderSubtreeSnapshot {
        var ids: Set<UUID> = [rootFolder.id]
        var count = 0
        while count != ids.count {
            count = ids.count
            for candidate in library.folders {
                if let parentID = candidate.parent, ids.contains(parentID) {
                    ids.insert(candidate.id)
                }
            }
        }
        let folders = library.folders
            .filter { ids.contains($0.id) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let pictures = library.pictures
            .filter { $0.parent.map(ids.contains) == true }
            .sorted { $0.mediaID.uuidString < $1.mediaID.uuidString }
        return AlbumFolderSubtreeSnapshot(rootFolder: rootFolder, folders: folders, pictures: pictures)
    }
}

struct AlbumView: View {
    let parent: UUID?
    @ObservedObject private var store = AlbumStore.shared
    @StateObject private var intake = IntakePreview()
    @AppStorage("album.columns") private var columns = 3
    @State private var recursive = false
    @State private var uncompressed = false
    @State private var sort = "Mới nhất"
    @State private var isSelecting = false
    @State private var showLinkInput = false
    @State private var showPhotosPicker = false
    @State private var showFilePicker = false
    @State private var pickedPhotos = [PhotosPickerItem]()
    @State private var raw = ""
    @State private var intakeOrigin: AlbumIntakeOrigin = .none
    @State private var folderForm: AlbumFolderFormRequest?
    @State private var folderAction: AlbumFolderActionRequest?
    @State private var deleteRequest: AlbumDeleteRequest?
    @State private var selection = Set<UUID>()
    @State private var viewerState: AlbumViewerState?
    @State private var pictures = [ImageLibrary.Picture]()
    @State private var childFolders = [ImageLibrary.Folder]()
    @State private var scopePictureCount = 0
    @State private var scopeBytes: Int64 = 0
    @State private var sharing: AlbumExport?

    private var clampedColumns: Int {
        min(4, max(2, columns))
    }

    private var thumbnailLimit: Int {
        switch clampedColumns {
        case 2: return 512
        case 4: return 320
        default: return 420
        }
    }

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 6), count: clampedColumns)
    }

    private var folderColumns: [GridItem] {
        [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
    }

    private var currentTitle: String {
        store.library.folders.first(where: { $0.id == parent })?.name ?? "Ảnh riêng"
    }

    private var hasActiveIntake: Bool {
        intake.checking || !intake.items.isEmpty || !intake.message.isEmpty
    }

    private var scopeSummaryText: String {
        let sizeText = ByteCountFormatter.string(fromByteCount: scopeBytes, countStyle: .file)
        let filterTag = uncompressed ? " · Chưa nén" : ""
        if recursive {
            return "\(scopePictureCount) ảnh (gồm thư mục con)\(filterTag) · \(sizeText)"
        }
        return "\(scopePictureCount) ảnh · \(childFolders.count) thư mục · \(sizeText)\(filterTag) · chỉ thư mục này"
    }

    private var linkTextBinding: Binding<String> {
        Binding(
            get: { raw },
            set: { newValue in
                guard newValue != raw else { return }
                raw = newValue
                intakeOrigin = newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .none : .link
                intake.probe(newValue, videos: false, access: MediaAccess())
            }
        )
    }

    private func reload() {
        let library = store.library
        let queried = library.query(
            parent: parent,
            recursive: recursive,
            uncompressed: uncompressed,
            sort: sort,
            seed: store.seed
        )
        pictures = queried
        childFolders = library.folders.filter { $0.parent == parent }
        scopePictureCount = queried.count
        scopeBytes = queried.reduce(Int64(0)) { $0 + Int64($1.bytes) }
        selection.formIntersection(queried.map(\.mediaID))
    }

    private func resetLinkState(clearIfLink: Bool) {
        raw = ""
        showLinkInput = false
        if clearIfLink && intakeOrigin == .link {
            intake.clear()
            intakeOrigin = .none
        }
    }

    private func prepareLocalBatch(_ sources: [IntakeSource]) {
        guard !store.busy, !sources.isEmpty else { return }
        raw = ""
        showLinkInput = false
        intakeOrigin = .localBatch
        intake.prepare(sources, videos: false)
    }

    private func pasteFromClipboard() {
        guard !store.busy else { return }
        let board = UIPasteboard.general
        if let image = board.itemProviders.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) {
            prepareLocalBatch([.paste(image)])
        } else if let text = board.url?.absoluteString ?? board.string {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                store.message = "Bảng nhớ tạm không có ảnh hoặc link ảnh."
                return
            }
            raw = trimmed
            showLinkInput = true
            intakeOrigin = .link
            intake.probe(trimmed, videos: false, access: MediaAccess())
        } else {
            store.message = "Bảng nhớ tạm không có ảnh hoặc link ảnh."
        }
    }

    private func isDescendant(_ candidateID: UUID, of folderID: UUID, in library: ImageLibrary) -> Bool {
        var current: UUID? = candidateID
        var visited = Set<UUID>()
        while let id = current, visited.insert(id).inserted, visited.count <= 64 {
            if id == folderID { return true }
            current = library.folders.first(where: { $0.id == id })?.parent
        }
        return false
    }

    private func validMoveDestinations(excluding folder: ImageLibrary.Folder) -> [ImageLibrary.Folder] {
        store.library.folders.filter { !isDescendant($0.id, of: folder.id, in: store.library) }
    }

    private func commitChecked(_ mutation: (inout ImageLibrary) throws -> Void) -> Bool {
        guard !store.busy else {
            if store.message.isEmpty {
                store.message = "Đang xử lý tác vụ khác. Vui lòng thử lại sau."
            }
            return false
        }
        var succeeded = false
        store.change { library in
            try mutation(&library)
            succeeded = true
        }
        return succeeded && store.message.isEmpty
    }

    private func movePicturesSnapshot(_ ids: Set<UUID>, to target: ImageLibrary.Folder?, clearSelectionOnSuccess: Bool) {
        guard !store.busy else { return }
        let snapshot = pictures.filter { ids.contains($0.mediaID) }
        guard !snapshot.isEmpty else { return }
        let ok = commitChecked { library in
            if let target {
                guard library.folders.contains(target) else {
                    store.message = "Thư mục đích đã thay đổi hoặc không còn tồn tại."
                    throw ImageLibrary.Issue.missing
                }
            }
            let byID = Dictionary(uniqueKeysWithValues: library.pictures.enumerated().map { ($0.element.mediaID, $0) })
            var indices = [Int]()
            for expected in snapshot {
                guard let pair = byID[expected.mediaID], pair.element == expected else {
                    store.message = "Danh sách ảnh đã thay đổi. Vui lòng chọn lại."
                    throw ImageLibrary.Issue.missing
                }
                indices.append(pair.offset)
            }
            for i in indices {
                library.pictures[i].parent = target?.id
            }
        }
        if ok && clearSelectionOnSuccess {
            selection.removeAll()
        }
    }

    private func compressPicturesSnapshot(_ ids: Set<UUID>, clearSelectionOnSuccess: Bool) {
        guard !store.busy else { return }
        let liveIDs = Set(pictures.filter { ids.contains($0.mediaID) }.map(\.mediaID))
        guard !liveIDs.isEmpty else { return }
        store.compress(liveIDs)
        if store.busy {
            if clearSelectionOnSuccess {
                selection.removeAll()
            }
        } else if store.message.isEmpty {
            store.message = "Không thể bắt đầu nén ảnh. Vui lòng thử lại."
        }
    }

    private func setCoverSnapshot(picture: ImageLibrary.Picture, owner: UUID) {
        guard !store.busy else { return }
        guard let ownerFolder = store.library.folders.first(where: { $0.id == owner }) else {
            store.message = "Không tìm thấy thư mục sở hữu ảnh."
            return
        }
        _ = commitChecked { library in
            guard let livePic = library.pictures.first(where: { $0.mediaID == picture.mediaID }),
                  livePic == picture,
                  library.contains(livePic, in: ownerFolder.id),
                  let folderIndex = library.folders.firstIndex(of: ownerFolder) else {
                store.message = "Ảnh hoặc thư mục sở hữu đã thay đổi. Vui lòng thử lại."
                throw ImageLibrary.Issue.missing
            }
            library.folders[folderIndex].cover = livePic.mediaID
        }
    }

    private func moveFolderSnapshot(_ folder: ImageLibrary.Folder, to target: ImageLibrary.Folder?) {
        guard !store.busy else { return }
        _ = commitChecked { library in
            guard let folderIndex = library.folders.firstIndex(of: folder) else {
                store.message = "Thư mục đã thay đổi hoặc không còn tồn tại."
                throw ImageLibrary.Issue.missing
            }
            if let target {
                guard library.folders.contains(target),
                      !isDescendant(target.id, of: folder.id, in: library) else {
                    store.message = "Thư mục đích không hợp lệ hoặc đã thay đổi."
                    throw ImageLibrary.Issue.invalid
                }
            }
            library.folders[folderIndex].parent = target?.id
        }
    }

    private func sharePictures(_ ids: Set<UUID>) {
        let urls = pictures.filter { ids.contains($0.mediaID) }.map { store.file($0.id) }
        guard !urls.isEmpty else { return }
        Task {
            do {
                sharing = try await Task.detached(priority: .userInitiated) {
                    try AlbumExport(urls)
                }.value
            } catch {
                store.message = "Không chuẩn bị được bản chia sẻ."
            }
        }
    }

    private func copyPicture(_ pic: ImageLibrary.Picture) {
        let path = store.file(pic.id).path
        Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                UIImage(contentsOfFile: path)
            }.value
            if let loaded {
                UIPasteboard.general.image = loaded
                store.message = "Đã sao chép ảnh vào bảng nhớ tạm."
            } else {
                store.message = "Không đọc được ảnh để sao chép."
            }
        }
    }

    private func requestDelete(_ ids: Set<UUID>) {
        guard !store.busy else { return }
        let pinned = pictures.filter { ids.contains($0.mediaID) }
        guard !pinned.isEmpty else { return }
        deleteRequest = AlbumDeleteRequest(pictures: pinned)
    }

    private func requestFolderRemoval(_ folder: ImageLibrary.Folder, dissolve: Bool) {
        guard !store.busy else { return }
        let snapshot = AlbumFolderSubtreeSnapshot.capture(rootFolder: folder, in: store.library)
        let info = store.summary[folder.id] ?? ImageLibrary.FolderSummary()
        folderAction = AlbumFolderActionRequest(
            folder: folder,
            snapshot: snapshot,
            dissolve: dissolve,
            itemCount: info.count,
            bytes: Int64(info.bytes)
        )
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                scopeHeader
                statusBanner
                intakeActionsBar
                if showLinkInput {
                    linkInputSection
                }
                if hasActiveIntake {
                    intakePreviewCard
                }
                filterControlBar
                if !recursive && !childFolders.isEmpty {
                    foldersSection
                }
                picturesSection
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, isSelecting ? 88 : 20)
        }
        .background(Color(UIColor.systemGroupedBackground))
        .navigationTitle(currentTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                selectionActionBar
            }
        }
        .onAppear(perform: reload)
        .onChange(of: sort) { _ in reload() }
        .onChange(of: recursive) { _ in reload() }
        .onChange(of: store.seed) { _ in reload() }
        .onChange(of: uncompressed) { _ in reload() }
        .onChange(of: pickedPhotos) { items in
            guard !items.isEmpty else { return }
            pickedPhotos = []
            prepareLocalBatch(items.map(IntakeSource.photo))
        }
        .onReceive(store.$library) { _ in
            DispatchQueue.main.async { reload() }
        }
        .photosPicker(
            isPresented: $showPhotosPicker,
            selection: $pickedPhotos,
            matching: .images,
            preferredItemEncoding: .current
        )
        .sheet(isPresented: $showFilePicker) {
            FileIntake(multiple: true) { urls in
                showFilePicker = false
                prepareLocalBatch(urls.map(IntakeSource.file))
            }
        }
        .sheet(item: $folderForm) { request in
            AlbumFolderFormSheet(request: request) { name in
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                _ = commitChecked { library in
                    switch request.mode {
                    case .create:
                        library.folders.append(.init(id: UUID(), parent: parent, name: trimmed))
                    case .rename(let target):
                        guard let i = library.folders.firstIndex(of: target) else {
                            store.message = "Thư mục đã thay đổi hoặc không còn tồn tại."
                            throw ImageLibrary.Issue.missing
                        }
                        library.folders[i].name = trimmed
                    }
                }
            }
        }
        .sheet(item: $sharing) { AlbumShare(export: $0) }
        .fullScreenCover(item: $viewerState) { state in
            AlbumPager(pictures: state.pictures, current: state.startID, root: store.root)
        }
        .alert(
            deleteRequest.map { "Xóa vĩnh viễn \($0.pictures.count) ảnh?" } ?? "Xóa ảnh?",
            isPresented: Binding(
                get: { deleteRequest != nil },
                set: { if !$0 { deleteRequest = nil } }
            ),
            presenting: deleteRequest
        ) { request in
            Button("Xóa vĩnh viễn", role: .destructive) {
                let expectedPictures = request.pictures
                let expectedIDs = Set(expectedPictures.map(\.mediaID))
                let ok = commitChecked { library in
                    let liveByID = Dictionary(uniqueKeysWithValues: library.pictures.map { ($0.mediaID, $0) })
                    for expected in expectedPictures {
                        guard liveByID[expected.mediaID] == expected else {
                            store.message = "Danh sách ảnh đã thay đổi. Vui lòng chọn lại trước khi xóa."
                            throw ImageLibrary.Issue.missing
                        }
                    }
                    library.pictures.removeAll { expectedIDs.contains($0.mediaID) }
                }
                if ok {
                    selection.subtract(expectedIDs)
                }
            }
            .disabled(store.busy)
            Button("Hủy", role: .cancel) {}
        } message: { _ in
            Text("Thao tác này không thể hoàn tác.")
        }
        .confirmationDialog(
            folderAction.map { $0.dissolve ? "Rã thư mục “\($0.folder.name)”?" : "Xóa thư mục “\($0.folder.name)”?" } ?? "Thư mục",
            isPresented: Binding(
                get: { folderAction != nil },
                set: { if !$0 { folderAction = nil } }
            ),
            titleVisibility: .visible,
            presenting: folderAction
        ) { request in
            if request.dissolve {
                Button("Rã, chuyển nội dung lên cha") {
                    _ = commitChecked { library in
                        let live = AlbumFolderSubtreeSnapshot.capture(rootFolder: request.folder, in: library)
                        guard live == request.snapshot else {
                            store.message = "Nội dung thư mục đã thay đổi. Vui lòng xác nhận lại."
                            throw ImageLibrary.Issue.missing
                        }
                        try library.removeFolder(request.folder, dissolve: true)
                    }
                }
                .disabled(store.busy)
            } else {
                Button("Xóa vĩnh viễn cả nội dung", role: .destructive) {
                    _ = commitChecked { library in
                        let live = AlbumFolderSubtreeSnapshot.capture(rootFolder: request.folder, in: library)
                        guard live == request.snapshot else {
                            store.message = "Nội dung thư mục đã thay đổi. Vui lòng xác nhận lại."
                            throw ImageLibrary.Issue.missing
                        }
                        try library.removeFolder(request.folder, dissolve: false)
                    }
                }
                .disabled(store.busy)
            }
            Button("Hủy", role: .cancel) {}
        } message: { request in
            if request.dissolve {
                Text("Các ảnh và thư mục con bên trong sẽ được chuyển lên thư mục cha.")
            } else {
                let sizeText = ByteCountFormatter.string(fromByteCount: request.bytes, countStyle: .file)
                Text("Sẽ xóa vĩnh viễn \(request.itemCount) ảnh (\(sizeText)) và mọi thư mục con. Không thể hoàn tác.")
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            Button(isSelecting ? "Xong" : "Chọn") {
                isSelecting.toggle()
                if !isSelecting { selection.removeAll() }
            }
            .disabled(store.busy || (pictures.isEmpty && !isSelecting))

            Menu {
                Button {
                    folderForm = AlbumFolderFormRequest(mode: .create)
                } label: {
                    Label("Tạo thư mục mới", systemImage: "folder.badge.plus")
                }
                .disabled(store.busy)

                Divider()

                Button {
                    recursive.toggle()
                } label: {
                    if recursive {
                        Label("Xem tất cả ảnh (phẳng)", systemImage: "checkmark")
                    } else {
                        Label("Xem tất cả ảnh (phẳng)", systemImage: "square.grid.3x3.topleft.filled")
                    }
                }

                Button {
                    uncompressed.toggle()
                } label: {
                    if uncompressed {
                        Label("Chỉ ảnh chưa nén", systemImage: "checkmark")
                    } else {
                        Label("Chỉ ảnh chưa nén", systemImage: "arrow.down.right.and.arrow.up.left")
                    }
                }

                Menu {
                    Picker("Cột", selection: $columns) {
                        Text("2 cột").tag(2)
                        Text("3 cột").tag(3)
                        Text("4 cột").tag(4)
                    }
                } label: {
                    Label("Mật độ lưới (\(clampedColumns) cột)", systemImage: "square.grid.3x2")
                }

                Menu {
                    ForEach(["Mới nhất", "Dung lượng", "Ngẫu nhiên"], id: \.self) { option in
                        Button {
                            sort = option
                        } label: {
                            if sort == option {
                                Label(option, systemImage: "checkmark")
                            } else {
                                Text(option)
                            }
                        }
                    }
                } label: {
                    Label("Sắp xếp: \(sort)", systemImage: "arrow.up.arrow.down")
                }

                if sort == "Ngẫu nhiên" {
                    Button {
                        store.seed = UUID()
                    } label: {
                        Label("Xáo lại", systemImage: "shuffle")
                    }
                    .disabled(store.busy)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    private var scopeHeader: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(scopeSummaryText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Ảnh riêng trên máy · độc lập Kho và bản sao lưu trình duyệt.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private var statusBanner: some View {
        if store.busy {
            HStack(spacing: 10) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.message.isEmpty ? "Đang xử lý…" : store.message)
                        .font(.subheadline.weight(.medium))
                    if store.total > 0 {
                        Text("\(store.processed)/\(store.total)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(store.stopping ? "Đang dừng…" : "Dừng sau ảnh này") { store.stopBatch() }
                    .disabled(store.stopping)
            }
            .padding(12)
            .background(Color(UIColor.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        } else if !store.message.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                Text(store.message)
                    .font(.caption)
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                Button {
                    store.message = ""
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(10)
            .background(Color(UIColor.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private var intakeActionsBar: some View {
        HStack(spacing: 10) {
            Button {
                pasteFromClipboard()
            } label: {
                Label("Dán ảnh", systemImage: "doc.on.clipboard")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.busy)

            Menu {
                Button {
                    showPhotosPicker = true
                } label: {
                    Label("Photos", systemImage: "photo.on.rectangle")
                }
                Button {
                    showFilePicker = true
                } label: {
                    Label("Tệp", systemImage: "folder")
                }
                Button {
                    showLinkInput.toggle()
                    if !showLinkInput {
                        resetLinkState(clearIfLink: true)
                    }
                } label: {
                    Label("Link ảnh trực tiếp", systemImage: "link")
                }
            } label: {
                Label("Nhập ảnh", systemImage: "plus.circle")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.bordered)
            .disabled(store.busy)
        }
    }

    private var linkInputSection: some View {
        HStack(spacing: 8) {
            TextField("Link ảnh HTTPS", text: linkTextBinding)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .disabled(store.busy)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(UIColor.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Button {
                resetLinkState(clearIfLink: true)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    private var intakePreviewCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            IntakePanel(preview: intake, videos: false) { batch, failed, original, _ in
                guard !store.busy, !batch.isEmpty else {
                    if store.busy {
                        store.message = "Đang xử lý tác vụ khác. Giữ lại bản xem trước để thử lại."
                    }
                    return
                }
                store.add(batch, skipped: failed.count, to: parent, original: original)
                if store.busy {
                    intake.clear()
                    raw = ""
                    showLinkInput = false
                    intakeOrigin = .none
                } else if store.message.isEmpty {
                    store.message = "Không thể bắt đầu lưu ảnh. Vui lòng thử lại."
                }
            }
            .disabled(store.busy)
        }
        .padding(12)
        .background(Color(UIColor.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var filterControlBar: some View {
        HStack(spacing: 8) {
            Menu {
                Button {
                    recursive = false
                } label: {
                    if !recursive { Label("Thư mục này", systemImage: "checkmark") }
                    else { Text("Thư mục này") }
                }
                Button {
                    recursive = true
                } label: {
                    if recursive { Label("Tất cả ảnh (phẳng)", systemImage: "checkmark") }
                    else { Text("Tất cả ảnh (phẳng)") }
                }
            } label: {
                Label(recursive ? "Phẳng" : "Thư mục", systemImage: recursive ? "square.grid.3x3.topleft.filled" : "folder")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                uncompressed.toggle()
            } label: {
                Label("Chưa nén", systemImage: uncompressed ? "checkmark.circle.fill" : "circle")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .tint(uncompressed ? .accentColor : .secondary)
            .controlSize(.small)

            Spacer(minLength: 4)

            if sort == "Ngẫu nhiên" {
                Button {
                    store.seed = UUID()
                } label: {
                    Image(systemName: "shuffle")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.busy)
                .accessibilityLabel("Xáo lại")
            }

            Menu {
                ForEach(["Mới nhất", "Dung lượng", "Ngẫu nhiên"], id: \.self) { option in
                    Button {
                        sort = option
                    } label: {
                        if sort == option { Label(option, systemImage: "checkmark") }
                        else { Text(option) }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(sort)
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                }
                .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private var foldersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Thư mục")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            LazyVGrid(columns: folderColumns, spacing: 10) {
                ForEach(childFolders) { folder in
                    let info = store.summary[folder.id] ?? ImageLibrary.FolderSummary()
                    NavigationLink {
                        AlbumView(parent: folder.id)
                    } label: {
                        AlbumFolderCard(folder: folder, info: info, fileProvider: store.file)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        folderContextMenu(folder)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func folderContextMenu(_ folder: ImageLibrary.Folder) -> some View {
        Button {
            folderForm = AlbumFolderFormRequest(mode: .rename(folder))
        } label: {
            Label("Đổi tên", systemImage: "pencil")
        }
        .disabled(store.busy)

        Menu {
            Button("Gốc") {
                moveFolderSnapshot(folder, to: nil)
            }
            ForEach(validMoveDestinations(excluding: folder)) { target in
                Button(target.name) {
                    moveFolderSnapshot(folder, to: target)
                }
            }
        } label: {
            Label("Chuyển thư mục", systemImage: "folder")
        }
        .disabled(store.busy)

        Button {
            requestFolderRemoval(folder, dissolve: true)
        } label: {
            Label("Rã thư mục", systemImage: "rectangle.stack.badge.minus")
        }
        .disabled(store.busy)

        Button(role: .destructive) {
            requestFolderRemoval(folder, dissolve: false)
        } label: {
            Label("Xóa thư mục", systemImage: "trash")
        }
        .disabled(store.busy)
    }

    private var picturesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !recursive && !childFolders.isEmpty {
                Text("Ảnh")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            if pictures.isEmpty {
                emptyPicturesView
            } else {
                LazyVGrid(columns: gridColumns, spacing: 6) {
                    ForEach(pictures, id: \.mediaID) { picture in
                        AlbumPictureTile(
                            picture: picture,
                            file: store.file(picture.id),
                            limit: thumbnailLimit,
                            isSelecting: isSelecting,
                            isSelected: selection.contains(picture.mediaID),
                            onTap: {
                                if isSelecting {
                                    if !selection.insert(picture.mediaID).inserted {
                                        selection.remove(picture.mediaID)
                                    }
                                } else {
                                    viewerState = AlbumViewerState(pictures: pictures, startID: picture.mediaID)
                                }
                            }
                        )
                        .contextMenu {
                            pictureContextMenu(picture)
                        }
                    }
                }
            }
        }
    }

    private var emptyPicturesView: some View {
        VStack(spacing: 8) {
            Image(systemName: uncompressed ? "checkmark.circle" : "photo.on.rectangle")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(uncompressed ? "Không có ảnh nào được đánh dấu chưa nén." : "Chưa có ảnh trong phạm vi này.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if uncompressed {
                Text("Ảnh cũ không có metadata nén sẽ không bị đoán từ dung lượng.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }

    @ViewBuilder
    private func pictureContextMenu(_ pic: ImageLibrary.Picture) -> some View {
        Button {
            sharePictures([pic.mediaID])
        } label: {
            Label("Chia sẻ", systemImage: "square.and.arrow.up")
        }

        Button {
            copyPicture(pic)
        } label: {
            Label("Sao chép ảnh", systemImage: "doc.on.doc")
        }

        folderDestinationsMenu { target in
            movePicturesSnapshot([pic.mediaID], to: target, clearSelectionOnSuccess: false)
        }
        .disabled(store.busy)

        Button {
            compressPicturesSnapshot([pic.mediaID], clearSelectionOnSuccess: false)
        } label: {
            Label("Nén", systemImage: "arrow.down.right.and.arrow.up.left")
        }
        .disabled(store.busy)

        if let parent, parent != pic.parent {
            Button("Đặt bìa thư mục đang xem") { setCoverSnapshot(picture: pic, owner: parent) }
                .disabled(store.busy)
        }
        if let owner = pic.parent {
            Button {
                setCoverSnapshot(picture: pic, owner: owner)
            } label: {
                Label(
                    owner == parent ? "Đặt bìa thư mục" : "Đặt bìa thư mục sở hữu",
                    systemImage: "photo.badge.checkmark"
                )
            }
            .disabled(store.busy)
        }

        Button(role: .destructive) {
            requestDelete([pic.mediaID])
        } label: {
            Label("Xóa", systemImage: "trash")
        }
        .disabled(store.busy)
    }

    private var selectionActionBar: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Đã chọn \(selection.count)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(selection.count == pictures.count ? "Bỏ chọn" : "Chọn tất cả") {
                    if selection.count == pictures.count {
                        selection.removeAll()
                    } else {
                        selection = Set(pictures.map(\.mediaID))
                    }
                }
                .font(.caption.weight(.medium))
                .disabled(pictures.isEmpty || store.busy)
            }

            HStack(spacing: 12) {
                Button {
                    sharePictures(selection)
                } label: {
                    Label("Chia sẻ", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .disabled(selection.isEmpty || store.busy)

                folderDestinationsMenu { target in
                    movePicturesSnapshot(selection, to: target, clearSelectionOnSuccess: true)
                }
                .font(.caption.weight(.medium))
                .frame(maxWidth: .infinity)
                .disabled(selection.isEmpty || store.busy)

                Button {
                    compressPicturesSnapshot(selection, clearSelectionOnSuccess: true)
                } label: {
                    Label("Nén", systemImage: "arrow.down.right.and.arrow.up.left")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .disabled(selection.isEmpty || store.busy)

                Button(role: .destructive) {
                    requestDelete(selection)
                } label: {
                    Label("Xóa", systemImage: "trash")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .disabled(selection.isEmpty || store.busy)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(UIColor.secondarySystemBackground))
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func folderDestinationsMenu(_ onSelect: @escaping (ImageLibrary.Folder?) -> Void) -> some View {
        Menu {
            Button("Gốc") { onSelect(nil) }
            ForEach(store.library.folders) { folder in
                Button(folder.name) { onSelect(folder) }
            }
        } label: {
            Label("Chuyển", systemImage: "folder")
        }
    }
}

private struct AlbumFolderCard: View {
    let folder: ImageLibrary.Folder
    let info: ImageLibrary.FolderSummary
    let fileProvider: (UUID) -> URL

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            coverMosaic
                .frame(height: 108)
                .frame(maxWidth: .infinity)
                .background(Color(UIColor.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                let sizeText = ByteCountFormatter.string(fromByteCount: Int64(info.bytes), countStyle: .file)
                Text("\(info.count) ảnh · \(sizeText)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .padding(8)
        .background(Color(UIColor.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private var coverMosaic: some View {
        let covers = Array(info.covers.prefix(4))
        switch covers.count {
        case 0:
            Image(systemName: "folder.fill")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case 1:
            AlbumImage(file: fileProvider(covers[0].id), limit: 256)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        case 2:
            HStack(spacing: 2) {
                AlbumImage(file: fileProvider(covers[0].id), limit: 192)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                AlbumImage(file: fileProvider(covers[1].id), limit: 192)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
        case 3:
            VStack(spacing: 2) {
                HStack(spacing: 2) {
                    AlbumImage(file: fileProvider(covers[0].id), limit: 192)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                    AlbumImage(file: fileProvider(covers[1].id), limit: 192)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
                AlbumImage(file: fileProvider(covers[2].id), limit: 192)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
        default:
            VStack(spacing: 2) {
                HStack(spacing: 2) {
                    AlbumImage(file: fileProvider(covers[0].id), limit: 192)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                    AlbumImage(file: fileProvider(covers[1].id), limit: 192)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
                HStack(spacing: 2) {
                    AlbumImage(file: fileProvider(covers[2].id), limit: 192)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                    AlbumImage(file: fileProvider(covers[3].id), limit: 192)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
            }
        }
    }
}

private struct AlbumPictureTile: View {
    let picture: ImageLibrary.Picture
    let file: URL
    let limit: Int
    let isSelecting: Bool
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ZStack(alignment: .topTrailing) {
                AlbumImage(file: file, limit: limit)
                    .id(limit)
                    .frame(maxWidth: .infinity, minHeight: 92, maxHeight: 118)
                    .background(Color(UIColor.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .padding(5)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected && isSelecting ? Color.accentColor : Color.clear, lineWidth: 2)
            )

            HStack(spacing: 3) {
                Text(ByteCountFormatter.string(fromByteCount: Int64(picture.bytes), countStyle: .file))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if picture.compressed == true {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}

private struct AlbumViewerState: Identifiable {
    let id = UUID()
    let pictures: [ImageLibrary.Picture]
    let startID: UUID
}

private struct AlbumDeleteRequest: Identifiable {
    let id = UUID()
    let pictures: [ImageLibrary.Picture]
}

private struct AlbumFolderActionRequest: Identifiable {
    let id = UUID()
    let folder: ImageLibrary.Folder
    let snapshot: AlbumFolderSubtreeSnapshot
    let dissolve: Bool
    let itemCount: Int
    let bytes: Int64
}

private struct AlbumFolderFormRequest: Identifiable {
    enum Mode {
        case create
        case rename(ImageLibrary.Folder)
    }
    let id = UUID()
    let mode: Mode
}

private struct AlbumFolderFormSheet: View {
    let request: AlbumFolderFormRequest
    let onSubmit: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    private var isRename: Bool {
        if case .rename = request.mode { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Tên thư mục") {
                    TextField("Nhập tên thư mục", text: $name)
                        .submitLabel(.done)
                }
            }
            .navigationTitle(isRename ? "Đổi tên thư mục" : "Tạo thư mục mới")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isRename ? "Lưu" : "Tạo") {
                        onSubmit(name)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if case .rename(let folder) = request.mode {
                    name = folder.name
                }
            }
        }
        .presentationDetents([.height(220)])
    }
}

private struct AlbumPager: View {
    let pictures: [ImageLibrary.Picture]
    @State var current: UUID
    let root: URL

    private var currentIndex: Int {
        pictures.firstIndex(where: { $0.mediaID == current }) ?? 0
    }

    private var currentPicture: ImageLibrary.Picture? {
        pictures.first(where: { $0.mediaID == current })
    }

    private var pages: some View {
        TabView(selection: $current) {
            ForEach(pictures, id: \.mediaID) { picture in
                Group {
                    if current == picture.mediaID {
                        ZoomFile(url: root.appendingPathComponent(picture.id.uuidString))
                    } else {
                        Color.black
                    }
                }
                .tag(picture.mediaID)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea()
    }

    private func caption(_ pic: ImageLibrary.Picture) -> String {
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(pic.bytes), countStyle: .file)
        let original = pic.originalBytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        let history = pic.compressionReason.flatMap { VaultMedia.Compression(rawValue: $0)?.label }
        let prefix = original.map { $0 + " → " } ?? ""
        let suffix = history.map { " · " + $0 } ?? ""
        return "\(currentIndex + 1)/\(pictures.count) · \(prefix)\(sizeText)\(suffix)"
    }

    private func captionView(_ pic: ImageLibrary.Picture) -> some View {
        Text(caption(pic))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.6))
            .clipShape(Capsule())
            .padding()
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            pages
            if let pic = currentPicture {
                captionView(pic)
            }
        }
    }
}

private final class AlbumExport: Identifiable {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private(set) var files = [URL]()
    init(_ urls: [URL]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            for url in urls {
                let copy = folder.appendingPathComponent(url.lastPathComponent).appendingPathExtension(AlbumCodec.format(url)?.rawValue ?? "img")
                try FileManager.default.copyItem(at: url, to: copy)
                files.append(copy)
            }
        } catch { try? FileManager.default.removeItem(at: folder); throw error }
    }
    deinit { try? FileManager.default.removeItem(at: folder) }
}

private struct AlbumShare: UIViewControllerRepresentable {
    let export: AlbumExport
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: export.files, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
