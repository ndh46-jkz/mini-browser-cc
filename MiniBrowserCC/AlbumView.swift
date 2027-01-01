import SwiftUI
import UniformTypeIdentifiers

struct AlbumView: View {
    let parent: UUID?
    @ObservedObject private var store = AlbumStore.shared
    @StateObject private var intake = IntakePreview()
    @AppStorage("album.columns") private var columns = 3
    @State private var recursive = false
    @State private var uncompressed = false
    @State private var sort = "Mới nhất"
    @State private var name = ""
    @State private var raw = ""
    @State private var editing: ImageLibrary.Folder?
    @State private var deleting: ImageLibrary.Folder?
    @State private var selection = Set<UUID>()
    @State private var removal = Set<UUID>()
    @State private var viewing: ImageLibrary.Picture?
    @State private var pictures = [ImageLibrary.Picture]()
    @State private var sharing: AlbumExport?

    private func reload() {
        pictures = store.library.query(parent: parent, recursive: recursive, uncompressed: uncompressed, sort: sort, seed: store.seed)
        selection.formIntersection(pictures.map(\.mediaID))
    }

    var body: some View {
        List {
            Section {
                TextField("Link ảnh HTTPS", text: $raw).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: raw) { intake.probe($0, videos: false, access: MediaAccess()) }
                Button("Dán ảnh hoặc link ảnh") {
                    let board = UIPasteboard.general
                    if let image = board.itemProviders.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) {
                        intake.prepare([.paste(image)], videos: false)
                    } else if let text = board.url?.absoluteString ?? board.string {
                        if raw == text { intake.probe(text, videos: false, access: MediaAccess()) }
                        else { raw = text }
                    }
                }
                if !store.message.isEmpty { Text(store.message) }
            } footer: { Text("Ảnh riêng trên máy, ngoài bản sao lưu trình duyệt và Kho.") }
            IntakePanel(preview: intake, videos: false) { batch, failed, original, _ in
                store.add(batch, skipped: failed.count, to: parent, original: original)
                intake.clear()
                raw = ""
            }
            folders
            filters
            if !selection.isEmpty {
                Section("Đã chọn \(selection.count)") { actions(selection) }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: min(4, max(2, columns)))) {
                ForEach(pictures, id: \.mediaID) { picture in
                    tile(picture)
                }
            }
        }
        .disabled(store.busy)
        .navigationTitle(store.library.folders.first { $0.id == parent }?.name ?? "Ảnh riêng")
        .onAppear(perform: reload)
        .onChange(of: sort) { _ in reload() }
        .onChange(of: recursive) { _ in reload() }
        .onChange(of: store.seed) { _ in reload() }
        .onChange(of: uncompressed) { _ in reload() }
        .onReceive(store.$library) { _ in DispatchQueue.main.async { reload() } }
        .sheet(item: $sharing) { AlbumShare(export: $0) }
        .fullScreenCover(item: $viewing) { pic in
            AlbumPager(pictures: pictures, current: pic.mediaID, root: store.root)
        }
        .alert("Xóa vĩnh viễn \(removal.count) ảnh?", isPresented: Binding(
            get: { !removal.isEmpty }, set: { if !$0 { removal = [] } }), presenting: removal) { ids in
            Button("Xóa", role: .destructive) {
                store.change { $0.pictures.removeAll { ids.contains($0.mediaID) } }
            }
            Button("Hủy", role: .cancel) {}
        }
        .confirmationDialog("Xóa thư mục?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { folder in
            Button("Xóa vĩnh viễn cả nội dung", role: .destructive) { store.change { try $0.removeFolder(folder, dissolve: false) } }
            Button("Rã, giữ nội dung") { store.change { try $0.removeFolder(folder, dissolve: true) } }
            Button("Hủy", role: .cancel) {}
        }
    }

    private var filters: some View {
        Section("\(pictures.count) ảnh · \(pictures.reduce(0) { $0 + $1.bytes }) B") {
            Toggle("Xem tất cả ảnh trong cây", isOn: $recursive)
            Toggle("Chưa nén", isOn: $uncompressed)
            Picker("Cột", selection: $columns) { ForEach(2...4, id: \.self) { Text(String($0)) } }.pickerStyle(.segmented)
            Picker("Thứ tự", selection: $sort) {
                ForEach(["Mới nhất","Dung lượng","Ngẫu nhiên"], id: \.self) { Text($0) }
            }
            if sort == "Ngẫu nhiên" { Button("Xáo lại") { store.seed = UUID() } }
        }
    }

    private var folders: some View {
        Section {
            HStack {
                TextField("Tên thư mục", text: $name)
                Button(editing == nil ? "Tạo" : "Đổi tên") {
                    store.change { library in
                        if let editing, let i = library.folders.firstIndex(where: { $0.id == editing.id }) {
                            library.folders[i].name = name
                        } else { library.folders.append(.init(id: UUID(), parent: parent, name: name)) }
                    }
                    name = ""; editing = nil
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            ForEach(store.library.folders.filter { $0.parent == parent }) { folder in
                let info = store.summary[folder.id] ?? ImageLibrary.FolderSummary()
                NavigationLink { AlbumView(parent: folder.id) } label: {
                    HStack {
                        if info.covers.isEmpty { Image(systemName: "folder") }
                        ForEach(info.covers) { photo in
                            AlbumImage(file: store.file(photo.id), limit: 192).frame(width: 36, height: 42)
                        }
                        Text("\(folder.name) · \(info.count) ảnh · \(info.bytes) B")
                    }
                }.contextMenu {
                    Button("Đổi tên") { editing = folder; name = folder.name }
                    destinations { target in
                        store.change { library in
                            guard let i = library.folders.firstIndex(of: folder) else { throw ImageLibrary.Issue.missing }
                            library.folders[i].parent = target
                        }
                    }
                    Button("Rã hoặc xóa…", role: .destructive) { deleting = folder }
                }
            }
        }
    }

    private func tile(_ pic: ImageLibrary.Picture) -> some View {
        VStack {
            Button { viewing = pic } label: {
                AlbumImage(file: store.file(pic.id), limit: 420).frame(height: 108)
            }.buttonStyle(.borderless)
            Button {
                if !selection.insert(pic.mediaID).inserted { selection.remove(pic.mediaID) }
            } label: {
                Label(ByteCountFormatter.string(fromByteCount: Int64(pic.bytes), countStyle: .file),
                      systemImage: selection.contains(pic.mediaID) ? "checkmark.circle.fill" : "circle")
            }.font(.caption2).buttonStyle(.borderless)
        }
        .contextMenu {
            actions([pic.mediaID])
            Button("Sao chép ảnh") {
                if let image = UIImage(contentsOfFile: store.file(pic.id).path) { UIPasteboard.general.image = image }
            }
            if let owner = pic.parent {
                Button("Đặt bìa") {
                    store.change { library in
                        if let i = library.folders.firstIndex(where: { $0.id == owner }) { library.folders[i].cover = pic.mediaID }
                    }
                }
            }
        }
    }

    private func destinations(_ move: @escaping (UUID?) -> Void) -> some View {
        Menu("Chuyển") {
            Button("Gốc") { move(nil) }
            ForEach(store.library.folders) { folder in Button(folder.name) { move(folder.id) } }
        }
    }

    @ViewBuilder private func actions(_ ids: Set<UUID>) -> some View {
        destinations { store.move(ids, to: $0); selection = [] }
        Button("Nén") { store.compress(ids); selection = [] }
        Button("Chia sẻ") {
            let urls = pictures.filter { ids.contains($0.mediaID) }.map { store.file($0.id) }
            Task {
                do { sharing = try await Task.detached { try AlbumExport(urls) }.value }
                catch { store.message = "Không chuẩn bị được bản chia sẻ." }
            }
        }
        Button("Xóa", role: .destructive) { removal = ids }
    }
}

private struct AlbumPager: View {
    let pictures: [ImageLibrary.Picture]
    @State var current: UUID
    let root: URL
    var body: some View {
        TabView(selection: $current) {
            ForEach(pictures, id: \.mediaID) { picture in
                Group {
                    if current == picture.mediaID { ZoomFile(url: root.appendingPathComponent(picture.id.uuidString)) }
                    else { Color.black }
                }.tag(picture.mediaID)
            }
        }.tabViewStyle(.page(indexDisplayMode: .never))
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
