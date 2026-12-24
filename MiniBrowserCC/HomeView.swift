import SwiftUI

struct HomeView: View {
    @ObservedObject var store: BrowserStore
    @Binding var focusSearch: Bool
    var onNavigate: (String) -> Void
    var onOpenBasecore: () -> Void
    var onOpenPersonalTools: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var queryText = ""
    @State private var showImagePicker = false
    @State private var showAddBookmark = false
    @State private var targetBookmarkFolderID: UUID?
    @State private var editingBookmark: BookmarkItem?
    @State private var bmTitle = ""
    @State private var bmURL = ""

    @State private var showFolderNameAlert = false
    @State private var folderAlertParentID: UUID?
    @State private var renamingFolder: BookmarkFolder?
    @State private var folderNameDraft = ""

    @State private var activeFolderSheet: BookmarkFolderSheetTarget?
    @State private var moveTarget: BookmarkMoveTarget?
    @State private var deleteFolderRequest: BookmarkFolder?
    @State private var deleteEmptyFolderConfirm: BookmarkFolder?
    @State private var actionNotice: String?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    private var hasAvailableBasecore: Bool {
        if store.basecoreBookmarkName != nil { return true }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return FileManager.default.fileExists(atPath: docs.appendingPathComponent("Basecore/index.html").path)
    }

    var body: some View {
        let rootFolders = store.bookmarkFolders(in: nil)
        let rootBookmarks = store.bookmarks(in: nil)
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // Header
                HStack {
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(LinearGradient(colors: [.blue, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 30, height: 30)
                            .overlay(
                                Text("M")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundColor(.white)
                            )
                        Text("MiniCC")
                            .font(.system(size: 18, weight: .bold))
                    }
                    Spacer()
                    Menu {
                        ForEach(AdBlockMode.allCases) { mode in
                            Button {
                                store.adBlockMode = mode
                            } label: {
                                if store.adBlockMode == mode {
                                    Label("Chặn QC: \(mode.rawValue)", systemImage: "checkmark")
                                } else {
                                    Text("Chặn QC: \(mode.rawValue)")
                                }
                            }
                        }
                    } label: {
                        Text("● Chặn QC: \(store.adBlockMode.rawValue)")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(store.adBlockMode == .off ? .secondary : .green)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                (store.adBlockMode == .off ? Color.secondary.opacity(0.12) : Color.green.opacity(0.12))
                            )
                            .clipShape(Capsule())
                    }
                }

                // Modern Search Bar + Image Search Button
                VStack(alignment: .trailing, spacing: 8) {
                    HStack(spacing: 8) {
                        HStack(spacing: 8) {
                            Text(store.searchEngine.badgeLetter)
                                .font(.caption.bold())
                                .foregroundColor(.blue)
                                .frame(width: 24, height: 24)
                                .background(Color.blue.opacity(0.12))
                                .clipShape(Circle())

                            URLTextField(
                                placeholder: store.searchEngine.placeholder,
                                text: $queryText,
                                requestFocus: $focusSearch,
                                textAlignment: .left
                            ) {
                                submitSearch()
                            }
                            .frame(height: 28)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 50)
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color(.separator).opacity(0.4), lineWidth: 0.7)
                        )
                        .shadow(color: .black.opacity(0.05), radius: 8, y: 3)

                        Button {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                showImagePicker.toggle()
                            }
                        } label: {
                            Image(systemName: "camera.viewfinder")
                                .font(.system(size: 20, weight: .medium))
                                .foregroundColor(showImagePicker ? .blue : .primary)
                                .frame(width: 50, height: 50)
                                .background(showImagePicker ? Color.blue.opacity(0.14) : Color(.secondarySystemGroupedBackground))
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(showImagePicker ? Color.blue : Color(.separator).opacity(0.4), lineWidth: 0.8)
                                )
                                .shadow(color: .black.opacity(0.05), radius: 8, y: 3)
                        }
                    }

                    if showImagePicker {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("MỞ TRANG TÌM ẢNH")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.top, 4)

                            ForEach(ImageSearchEngine.allCases) { engine in
                                Button {
                                    showImagePicker = false
                                    onNavigate(engine.homeURL)
                                } label: {
                                    HStack(spacing: 10) {
                                        Text(engine.badge)
                                            .font(.subheadline.bold())
                                            .foregroundColor(engine == .yandexImages ? .red : .blue)
                                            .frame(width: 30, height: 30)
                                            .background((engine == .yandexImages ? Color.red : Color.blue).opacity(0.12))
                                            .clipShape(RoundedRectangle(cornerRadius: 8))

                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(engine.rawValue)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundColor(.primary)
                                            Text(engine.subtitle)
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(6)
                        .frame(width: 245)
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                    }
                }

                // Bookmarks Grid (root folders + root bookmarks, 4-column LazyVGrid, simple icons)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Dấu trang nhanh")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.secondary)
                        Spacer()
                        Menu {
                            Button {
                                bmTitle = ""
                                bmURL = ""
                                editingBookmark = nil
                                targetBookmarkFolderID = nil
                                showAddBookmark = true
                            } label: {
                                Label("Thêm dấu trang", systemImage: "plus")
                            }
                            Button {
                                folderNameDraft = ""
                                renamingFolder = nil
                                folderAlertParentID = nil
                                showFolderNameAlert = true
                            } label: {
                                Label("Thêm thư mục", systemImage: "folder.badge.plus")
                            }
                        } label: {
                            Image(systemName: "plus.circle")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.secondary)
                        }
                    }

                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(rootFolders) { folder in
                            Button {
                                activeFolderSheet = BookmarkFolderSheetTarget(id: folder.id)
                            } label: {
                                BookmarkFolderTile(
                                    folder: folder,
                                    count: store.bookmarkFolderChildCount(folder.id)
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    renamingFolder = folder
                                    folderNameDraft = folder.name
                                    folderAlertParentID = folder.parentID
                                    showFolderNameAlert = true
                                } label: {
                                    Label("Đổi tên thư mục", systemImage: "pencil")
                                }
                                Button {
                                    moveTarget = .folder(folder.id)
                                } label: {
                                    Label("Di chuyển…", systemImage: "folder")
                                }
                                Button {
                                    store.reorderBookmarkFolder(folder.id, by: -1)
                                } label: {
                                    Label("Lên trước", systemImage: "arrow.left")
                                }
                                Button {
                                    store.reorderBookmarkFolder(folder.id, by: 1)
                                } label: {
                                    Label("Xuống sau", systemImage: "arrow.right")
                                }
                                Button(role: .destructive) {
                                    if store.isBookmarkFolderEmpty(folder.id) {
                                        deleteEmptyFolderConfirm = folder
                                    } else {
                                        deleteFolderRequest = folder
                                    }
                                } label: {
                                    Label("Xóa thư mục", systemImage: "trash")
                                }
                            }
                        }

                        ForEach(rootBookmarks) { item in
                            Button {
                                Diagnostics.shared.usage(.homeBookmarkOpen, surface: .home)
                                onNavigate(item.urlString)
                            } label: {
                                BookmarkLinkTile(item: item)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    editingBookmark = item
                                    targetBookmarkFolderID = item.folderID
                                    bmTitle = item.title
                                    bmURL = item.urlString
                                    showAddBookmark = true
                                } label: {
                                    Label("Sửa dấu trang", systemImage: "pencil")
                                }
                                Button {
                                    moveTarget = .bookmark(item.id)
                                } label: {
                                    Label("Di chuyển…", systemImage: "folder")
                                }
                                Button {
                                    store.reorderBookmark(item.id, by: -1)
                                } label: {
                                    Label("Lên trước", systemImage: "arrow.left")
                                }
                                Button {
                                    store.reorderBookmark(item.id, by: 1)
                                } label: {
                                    Label("Xuống sau", systemImage: "arrow.right")
                                }
                                Button(role: .destructive) {
                                    store.removeBookmark(item.id)
                                } label: {
                                    Label("Xóa", systemImage: "trash")
                                }
                            }
                        }

                        Menu {
                            Button {
                                bmTitle = ""
                                bmURL = ""
                                editingBookmark = nil
                                targetBookmarkFolderID = nil
                                showAddBookmark = true
                            } label: {
                                Label("Thêm dấu trang", systemImage: "plus")
                            }
                            Button {
                                folderNameDraft = ""
                                renamingFolder = nil
                                folderAlertParentID = nil
                                showFolderNameAlert = true
                            } label: {
                                Label("Thêm thư mục", systemImage: "folder.badge.plus")
                            }
                        } label: {
                            VStack(spacing: 6) {
                                Image(systemName: "plus")
                                    .font(.title3)
                                    .foregroundColor(.secondary)
                                    .frame(width: 54, height: 54)
                                    .background(Color(.secondarySystemGroupedBackground).opacity(0.5))
                                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
                                            .foregroundColor(Color(.separator))
                                    )
                                Text("Thêm")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button(action: onOpenPersonalTools) {
                    Label("Công cụ cá nhân", systemImage: "wrench.and.screwdriver")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 12)
                        .background(Color(.secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 13))
                }
                .buttonStyle(.plain)

                // Read-only Basecore Card (chỉ hiện khi đã liên kết thư mục hoặc có bản backup cục bộ)
                if hasAvailableBasecore {
                    Button {
                        Diagnostics.shared.usage(.homeBasecoreOpen, surface: .home)
                        onOpenBasecore()
                    } label: {
                        HStack(spacing: 12) {
                            Text("V")
                                .font(.headline.bold())
                                .foregroundColor(.orange)
                                .frame(width: 38, height: 38)
                                .background(Color.orange.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                Text("VideoGrid Basecore")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.primary)
                                Text("Dữ liệu cục bộ từ bản backup")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Text("Chỉ đọc")
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color(.tertiarySystemFill))
                                .clipShape(Capsule())
                        }
                        .padding(12)
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
        .onTapGesture {
            if showImagePicker {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                    showImagePicker = false
                }
            }
        }
        .alert(editingBookmark == nil ? "Thêm dấu trang" : "Sửa dấu trang", isPresented: $showAddBookmark) {
            TextField("Tên hiển thị", text: $bmTitle)
            TextField("URL (ví dụ: https://...)", text: $bmURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
            Button("Lưu") {
                let ok: Bool
                if let item = editingBookmark {
                    ok = store.updateBookmark(item, title: bmTitle, urlString: bmURL)
                } else {
                    ok = store.addBookmark(title: bmTitle, urlString: bmURL, folderID: targetBookmarkFolderID)
                }
                if !ok {
                    actionNotice = "Không thể lưu dấu trang. Hãy kiểm tra lại địa chỉ URL hoặc thư mục đích."
                }
                editingBookmark = nil
                targetBookmarkFolderID = nil
            }
            Button("Hủy", role: .cancel) {
                editingBookmark = nil
                targetBookmarkFolderID = nil
            }
        }
        .alert(renamingFolder == nil ? "Thêm thư mục" : "Đổi tên thư mục", isPresented: $showFolderNameAlert) {
            TextField("Tên thư mục", text: $folderNameDraft)
            Button("Lưu") {
                let ok: Bool
                if let folder = renamingFolder {
                    ok = store.renameBookmarkFolder(folder.id, to: folderNameDraft)
                } else {
                    ok = store.addBookmarkFolder(name: folderNameDraft, parentID: folderAlertParentID) != nil
                }
                if !ok {
                    actionNotice = "Tên thư mục không hợp lệ hoặc thư mục không còn tồn tại."
                }
                renamingFolder = nil
                folderAlertParentID = nil
                folderNameDraft = ""
            }
            Button("Hủy", role: .cancel) {
                renamingFolder = nil
                folderAlertParentID = nil
                folderNameDraft = ""
            }
        }
        .sheet(item: $activeFolderSheet) { target in
            BookmarkFolderBrowserSheet(
                store: store,
                initialFolderID: target.id,
                onNavigate: { url in
                    activeFolderSheet = nil
                    Diagnostics.shared.usage(.homeBookmarkOpen, surface: .home)
                    onNavigate(url)
                }
            )
        }
        .sheet(item: $moveTarget) { target in
            BookmarkMoveSheet(store: store, target: target)
        }
        .sheet(item: $deleteFolderRequest) { folder in
            BookmarkDeleteFolderSheet(store: store, folder: folder)
        }
        .confirmationDialog(
            "Xóa thư mục trống?",
            isPresented: Binding(
                get: { deleteEmptyFolderConfirm != nil },
                set: { if !$0 { deleteEmptyFolderConfirm = nil } }
            ),
            titleVisibility: .visible,
            presenting: deleteEmptyFolderConfirm
        ) { folder in
            Button("Xóa thư mục", role: .destructive) {
                deleteEmptyFolderConfirm = nil
                guard store.bookmarkFolder(withID: folder.id) != nil else {
                    actionNotice = "Thư mục này không còn tồn tại."
                    return
                }
                if store.isBookmarkFolderEmpty(folder.id) {
                    if !store.deleteBookmarkFolder(folder.id, moveContentsTo: nil) {
                        actionNotice = "Không thể xóa thư mục. Vui lòng thử lại."
                    }
                } else {
                    deleteFolderRequest = folder
                    actionNotice = "Thư mục hiện đã có nội dung. Hãy chọn nơi chuyển trước khi xóa."
                }
            }
            Button("Hủy", role: .cancel) {
                deleteEmptyFolderConfirm = nil
            }
        }
        .alert(
            "Không thể thực hiện",
            isPresented: Binding(
                get: { actionNotice != nil },
                set: { if !$0 { actionNotice = nil } }
            )
        ) {
            Button("Đóng", role: .cancel) { actionNotice = nil }
        } message: {
            Text(actionNotice ?? "")
        }
    }

    private func submitSearch() {
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let target = URLNormalizer.coerceInputToURL(trimmed, engine: store.searchEngine)
        queryText = ""
        Diagnostics.shared.usage(.homeNavigate, surface: .home)
        onNavigate(target)
    }
}

private struct BookmarkFolderSheetTarget: Identifiable {
    let id: UUID
}

private enum BookmarkMoveTarget: Identifiable {
    case bookmark(UUID)
    case folder(UUID)

    var id: String {
        switch self {
        case .bookmark(let id): return "bm-\(id.uuidString)"
        case .folder(let id): return "fl-\(id.uuidString)"
        }
    }
}

private struct BookmarkFolderTile: View {
    let folder: BookmarkFolder
    let count: Int

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 24))
                    .foregroundColor(.blue)
                    .frame(width: 54, height: 54)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .stroke(Color(.separator).opacity(0.35), lineWidth: 0.6)
                    )
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 9, weight: .bold))
                        .monospacedDigit()
                        .foregroundColor(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.blue.opacity(0.85), in: Capsule())
                        .offset(x: 3, y: 3)
                }
            }
            Text(folder.name)
                .font(.caption2)
                .foregroundColor(.primary)
                .lineLimit(1)
        }
    }
}

private struct BookmarkLinkTile: View {
    let item: BookmarkItem

    var body: some View {
        VStack(spacing: 6) {
            Text(item.shortLabel)
                .font(.headline.bold())
                .foregroundColor(.primary)
                .frame(width: 54, height: 54)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .stroke(Color(.separator).opacity(0.35), lineWidth: 0.6)
                )
            Text(item.title)
                .font(.caption2)
                .foregroundColor(.primary)
                .lineLimit(1)
        }
    }
}

private struct BookmarkFolderBrowserSheet: View {
    @ObservedObject var store: BrowserStore
    let initialFolderID: UUID
    var onNavigate: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var currentFolderID: UUID?
    @State private var searchQuery = ""

    @State private var showAddBookmark = false
    @State private var editingBookmark: BookmarkItem?
    @State private var bmTitle = ""
    @State private var bmURL = ""

    @State private var showFolderAlert = false
    @State private var renamingFolder: BookmarkFolder?
    @State private var folderNameDraft = ""

    @State private var moveTarget: BookmarkMoveTarget?
    @State private var deleteFolderRequest: BookmarkFolder?
    @State private var deleteEmptyConfirm: BookmarkFolder?
    @State private var actionNotice: String?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    init(store: BrowserStore, initialFolderID: UUID, onNavigate: @escaping (String) -> Void) {
        self.store = store
        self.initialFolderID = initialFolderID
        self.onNavigate = onNavigate
        _currentFolderID = State(initialValue: initialFolderID)
    }

    private var activeFolder: BookmarkFolder? {
        currentFolderID.flatMap { store.bookmarkFolder(withID: $0) }
    }

    var body: some View {
        NavigationStack {
            let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            let isSearching = !trimmedQuery.isEmpty
            let results = isSearching ? store.searchBookmarks(query: trimmedQuery) : (folders: [], bookmarks: [])
            let childFolders = isSearching ? results.folders : store.bookmarkFolders(in: currentFolderID)
            let childBookmarks = isSearching ? results.bookmarks : store.bookmarks(in: currentFolderID)
            let breadcrumb = store.bookmarkFolderPath(to: currentFolderID)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !isSearching && !breadcrumb.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                Button("Gốc") { currentFolderID = nil }
                                    .font(.caption.weight(.semibold))
                                ForEach(breadcrumb) { crumb in
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundColor(.secondary)
                                    Button(crumb.name) { currentFolderID = crumb.id }
                                        .font(.caption.weight(crumb.id == currentFolderID ? .bold : .regular))
                                        .foregroundColor(crumb.id == currentFolderID ? .primary : .blue)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }

                    if childFolders.isEmpty && childBookmarks.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: isSearching ? "magnifyingglass" : "folder")
                                .font(.largeTitle)
                                .foregroundColor(.secondary)
                            Text(isSearching ? "Không tìm thấy kết quả" : "Thư mục trống")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            if !isSearching {
                                HStack(spacing: 12) {
                                    Button("Thêm dấu trang") {
                                        editingBookmark = nil
                                        bmTitle = ""
                                        bmURL = ""
                                        showAddBookmark = true
                                    }
                                    .buttonStyle(.bordered)
                                    Button("Thêm thư mục con") {
                                        renamingFolder = nil
                                        folderNameDraft = ""
                                        showFolderAlert = true
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                    } else {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(childFolders) { folder in
                                Button {
                                    searchQuery = ""
                                    currentFolderID = folder.id
                                } label: {
                                    BookmarkFolderTile(
                                        folder: folder,
                                        count: store.bookmarkFolderChildCount(folder.id)
                                    )
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button {
                                        renamingFolder = folder
                                        folderNameDraft = folder.name
                                        showFolderAlert = true
                                    } label: {
                                        Label("Đổi tên thư mục", systemImage: "pencil")
                                    }
                                    Button {
                                        moveTarget = .folder(folder.id)
                                    } label: {
                                        Label("Di chuyển…", systemImage: "folder")
                                    }
                                    if !isSearching {
                                        Button {
                                            store.reorderBookmarkFolder(folder.id, by: -1)
                                        } label: {
                                            Label("Lên trước", systemImage: "arrow.left")
                                        }
                                        Button {
                                            store.reorderBookmarkFolder(folder.id, by: 1)
                                        } label: {
                                            Label("Xuống sau", systemImage: "arrow.right")
                                        }
                                    }
                                    Button(role: .destructive) {
                                        if store.isBookmarkFolderEmpty(folder.id) {
                                            deleteEmptyConfirm = folder
                                        } else {
                                            deleteFolderRequest = folder
                                        }
                                    } label: {
                                        Label("Xóa thư mục", systemImage: "trash")
                                    }
                                }
                            }

                            ForEach(childBookmarks) { item in
                                Button {
                                    onNavigate(item.urlString)
                                } label: {
                                    BookmarkLinkTile(item: item)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button {
                                        editingBookmark = item
                                        bmTitle = item.title
                                        bmURL = item.urlString
                                        showAddBookmark = true
                                    } label: {
                                        Label("Sửa dấu trang", systemImage: "pencil")
                                    }
                                    Button {
                                        moveTarget = .bookmark(item.id)
                                    } label: {
                                        Label("Di chuyển…", systemImage: "folder")
                                    }
                                    if !isSearching {
                                        Button {
                                            store.reorderBookmark(item.id, by: -1)
                                        } label: {
                                            Label("Lên trước", systemImage: "arrow.left")
                                        }
                                        Button {
                                            store.reorderBookmark(item.id, by: 1)
                                        } label: {
                                            Label("Xuống sau", systemImage: "arrow.right")
                                        }
                                    }
                                    Button(role: .destructive) {
                                        store.removeBookmark(item.id)
                                    } label: {
                                        Label("Xóa", systemImage: "trash")
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(activeFolder?.name ?? "Dấu trang")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchQuery, prompt: "Tìm thư mục hoặc dấu trang")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if let folder = activeFolder {
                        Button("Quay lại") {
                            currentFolderID = folder.parentID
                        }
                    } else {
                        Button("Xong") { dismiss() }
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        Button {
                            editingBookmark = nil
                            bmTitle = ""
                            bmURL = ""
                            showAddBookmark = true
                        } label: {
                            Label("Thêm dấu trang", systemImage: "plus")
                        }
                        Button {
                            renamingFolder = nil
                            folderNameDraft = ""
                            showFolderAlert = true
                        } label: {
                            Label("Thêm thư mục con", systemImage: "folder.badge.plus")
                        }
                        if let folder = activeFolder {
                            Divider()
                            Button {
                                renamingFolder = folder
                                folderNameDraft = folder.name
                                showFolderAlert = true
                            } label: {
                                Label("Đổi tên thư mục này", systemImage: "pencil")
                            }
                            Button {
                                moveTarget = .folder(folder.id)
                            } label: {
                                Label("Di chuyển thư mục này…", systemImage: "folder")
                            }
                            Button(role: .destructive) {
                                if store.isBookmarkFolderEmpty(folder.id) {
                                    deleteEmptyConfirm = folder
                                } else {
                                    deleteFolderRequest = folder
                                }
                            } label: {
                                Label("Xóa thư mục này", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    if activeFolder != nil {
                        Button("Xong") { dismiss() }
                    }
                }
            }
            .alert(editingBookmark == nil ? "Thêm dấu trang" : "Sửa dấu trang", isPresented: $showAddBookmark) {
                TextField("Tên hiển thị", text: $bmTitle)
                TextField("URL (ví dụ: https://...)", text: $bmURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                Button("Lưu") {
                    let ok: Bool
                    if let item = editingBookmark {
                        ok = store.updateBookmark(item, title: bmTitle, urlString: bmURL)
                    } else {
                        ok = store.addBookmark(title: bmTitle, urlString: bmURL, folderID: currentFolderID)
                    }
                    if !ok {
                        actionNotice = "Không thể lưu dấu trang. Hãy kiểm tra lại địa chỉ URL hoặc thư mục đích."
                    }
                    editingBookmark = nil
                }
                Button("Hủy", role: .cancel) { editingBookmark = nil }
            }
            .alert(renamingFolder == nil ? "Thêm thư mục" : "Đổi tên thư mục", isPresented: $showFolderAlert) {
                TextField("Tên thư mục", text: $folderNameDraft)
                Button("Lưu") {
                    let ok: Bool
                    if let folder = renamingFolder {
                        ok = store.renameBookmarkFolder(folder.id, to: folderNameDraft)
                    } else {
                        ok = store.addBookmarkFolder(name: folderNameDraft, parentID: currentFolderID) != nil
                    }
                    if !ok {
                        actionNotice = "Tên thư mục không hợp lệ hoặc thư mục không còn tồn tại."
                    }
                    renamingFolder = nil
                    folderNameDraft = ""
                }
                Button("Hủy", role: .cancel) {
                    renamingFolder = nil
                    folderNameDraft = ""
                }
            }
            .sheet(item: $moveTarget) { target in
                BookmarkMoveSheet(store: store, target: target)
            }
            .sheet(item: $deleteFolderRequest) { folder in
                BookmarkDeleteFolderSheet(store: store, folder: folder) {
                    if currentFolderID == folder.id { currentFolderID = folder.parentID }
                }
            }
            .confirmationDialog(
                "Xóa thư mục trống?",
                isPresented: Binding(
                    get: { deleteEmptyConfirm != nil },
                    set: { if !$0 { deleteEmptyConfirm = nil } }
                ),
                titleVisibility: .visible,
                presenting: deleteEmptyConfirm
            ) { folder in
                Button("Xóa thư mục", role: .destructive) {
                    deleteEmptyConfirm = nil
                    guard let liveFolder = store.bookmarkFolder(withID: folder.id) else {
                        actionNotice = "Thư mục này không còn tồn tại."
                        return
                    }
                    if store.isBookmarkFolderEmpty(liveFolder.id) {
                        let parent = liveFolder.parentID
                        if store.deleteBookmarkFolder(liveFolder.id, moveContentsTo: nil) {
                            if currentFolderID == liveFolder.id {
                                currentFolderID = parent
                            }
                        } else {
                            actionNotice = "Không thể xóa thư mục. Vui lòng thử lại."
                        }
                    } else {
                        deleteFolderRequest = liveFolder
                        actionNotice = "Thư mục hiện đã có nội dung. Hãy chọn nơi chuyển trước khi xóa."
                    }
                }
                Button("Hủy", role: .cancel) { deleteEmptyConfirm = nil }
            }
            .alert(
                "Không thể thực hiện",
                isPresented: Binding(
                    get: { actionNotice != nil },
                    set: { if !$0 { actionNotice = nil } }
                )
            ) {
                Button("Đóng", role: .cancel) { actionNotice = nil }
            } message: {
                Text(actionNotice ?? "")
            }
        }
    }
}

private struct BookmarkMoveSheet: View {
    @ObservedObject var store: BrowserStore
    let target: BookmarkMoveTarget
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            let excludeID: UUID? = {
                if case .folder(let id) = target { return id }
                return nil
            }()
            let targets = store.movableBookmarkFolderTargets(excluding: excludeID)
            List {
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }
                Button {
                    applyMove(to: nil)
                } label: {
                    Label("Thư mục gốc (Home)", systemImage: "house")
                }
                ForEach(targets) { folder in
                    Button {
                        applyMove(to: folder.id)
                    } label: {
                        Label(store.bookmarkFolderPathLabel(for: folder.id), systemImage: "folder")
                    }
                }
            }
            .navigationTitle("Chuyển đến")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { dismiss() }
                }
            }
        }
    }

    private func applyMove(to destinationID: UUID?) {
        let ok: Bool
        switch target {
        case .bookmark(let id):
            ok = store.moveBookmark(id, to: destinationID)
        case .folder(let id):
            ok = store.moveBookmarkFolder(id, to: destinationID)
        }
        if ok {
            dismiss()
        } else {
            errorMessage = "Không thể chuyển mục này. Mục hoặc thư mục đích không hợp lệ hoặc không còn tồn tại."
        }
    }
}

private struct BookmarkDeleteFolderSheet: View {
    @ObservedObject var store: BrowserStore
    let folder: BookmarkFolder
    var onDeleted: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var selectedDestination: UUID? = nil
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            let validDestinations = store.movableBookmarkFolderTargets(excluding: folder.id)
            List {
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }
                Section("Thư mục này có nội dung. Chọn nơi chuyển trước khi xóa (không xóa dấu trang):") {
                    Button {
                        selectedDestination = nil
                        errorMessage = nil
                    } label: {
                        HStack {
                            Label("Thư mục gốc (Home)", systemImage: "house")
                            Spacer()
                            if selectedDestination == nil { Image(systemName: "checkmark") }
                        }
                    }
                    ForEach(validDestinations) { dest in
                        Button {
                            selectedDestination = dest.id
                            errorMessage = nil
                        } label: {
                            HStack {
                                Label(store.bookmarkFolderPathLabel(for: dest.id), systemImage: "folder")
                                Spacer()
                                if selectedDestination == dest.id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
                Section {
                    Button("Chuyển nội dung & Xóa thư mục", role: .destructive) {
                        if store.deleteBookmarkFolder(folder.id, moveContentsTo: selectedDestination) {
                            onDeleted?()
                            dismiss()
                        } else {
                            errorMessage = "Không thể xóa thư mục. Thư mục đích hoặc thư mục cần xóa không còn hợp lệ."
                        }
                    }
                }
            }
            .navigationTitle("Xóa \"\(folder.name)\"")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { dismiss() }
                }
            }
        }
    }
}