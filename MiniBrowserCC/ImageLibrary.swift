import Foundation

// No page, locator, browser object or shared vault inode in this catalog.
// Only catalog UUIDs are used for disk names, never folder names.
struct ImageLibrary: Codable {
    struct Folder: Codable, Identifiable, Equatable {
        let id: UUID
        var parent: UUID?
        let name: String
    }
    struct Picture: Codable, Identifiable, Equatable {
        let id: UUID
        var parent: UUID?
        let bytes: Int
    }
    var folders = [Folder]()
    var pictures = [Picture]()
    // Confirmed retirements only. Never sweep a directory for unknown files.
    var retired: Set<UUID>? = nil
    enum Issue: Error { case invalid, missing }

    func validate() throws {
        let ids = folders.map(\.id) + pictures.map(\.id)
        guard Set(ids).count == ids.count, Set(ids).isDisjoint(with: retired ?? []) else { throw Issue.invalid }
        let parents = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.parent) })
        for folder in folders {
            var seen = Set<UUID>()
            var id: UUID? = folder.id
            while let current = id {
                guard let parent = parents[current], seen.insert(current).inserted, seen.count <= 64 else { throw Issue.invalid }
                id = parent
            }
        }
        for picture in pictures {
            guard picture.bytes > 0, picture.parent.map({ parents.keys.contains($0) }) ?? true else { throw Issue.invalid }
        }
    }

    func folderPaths() -> [UUID: String] {
        let lookup = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        var paths: [UUID: String] = [:]
        var counts: [String: Int] = [:]
        for item in folders {
            var current: Folder? = item, names = [String]()
            while let folder = current, names.count < 64 {
                names.append(folder.name)
                current = folder.parent.flatMap { lookup[$0] }
            }
            let path = names.reversed().joined(separator: " › ")
            paths[item.id] = path
            counts[path, default: 0] += 1
        }
        for (id, path) in paths where counts[path, default: 0] > 1 {
            paths[id] = path + " · " + id.uuidString.prefix(6)
        }
        return paths
    }

    mutating func movePictures(_ ids: Set<UUID>, from source: UUID?, to target: UUID?) throws {
        guard !ids.isEmpty, target == nil || folders.contains(where: { $0.id == target }) else { throw Issue.missing }
        let indices = pictures.indices.filter { ids.contains(pictures[$0].id) && pictures[$0].parent == source }
        guard indices.count == ids.count else { throw Issue.missing }
        for i in indices { pictures[i].parent = target }
    }

    mutating func removeFolder(_ folder: Folder, dissolve: Bool) throws {
        guard folders.contains(folder) else { throw Issue.missing }
        if dissolve {
            for i in pictures.indices where pictures[i].parent == folder.id { pictures[i].parent = folder.parent }
            for i in folders.indices where folders[i].parent == folder.id { folders[i].parent = folder.parent }
            folders.removeAll { $0.id == folder.id }
        } else {
            var subtree: Set<UUID> = [folder.id]
            var count = 0
            while count != subtree.count {
                count = subtree.count
                for child in folders where child.parent.map(subtree.contains) == true { subtree.insert(child.id) }
            }
            pictures.removeAll { $0.parent.map(subtree.contains) == true }
            folders.removeAll { subtree.contains($0.id) }
        }
    }

    static func load(_ directory: URL) throws -> ImageLibrary {
        let file = directory.appendingPathComponent("album.json")
        if !FileManager.default.fileExists(atPath: file.path) {
            guard try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty else { throw Issue.missing }
            return ImageLibrary()
        }
        let library = try JSONDecoder().decode(ImageLibrary.self, from: Data(contentsOf: file))
        try library.validate()
        return library
    }

    func save(_ directory: URL) throws {
        try validate()
        try JSONEncoder().encode(self).write(to: directory.appendingPathComponent("album.json"), options: .atomic)
    }
}

#if canImport(UIKit)
import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

enum AlbumCodec {
    static func decode(_ url: URL, limit: Int) throws -> CGImage {
        guard try VaultEngine.size(url) <= 100_000_000,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let type = CGImageSourceGetType(source) as String?, UTType(type)?.conforms(to: .image) == true,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 120_000_000 / h,
              let frame = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: limit
              ] as CFDictionary) else { throw MediaIssue.image }
        return frame
    }

    static func compress(_ file: URL) throws -> Data {
        let frame = try decode(file, limit: 1920)
        let alpha = [.first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly].contains(frame.alphaInfo)
        func encode(_ type: UTType, _ quality: Double) throws -> Data {
            let bytes = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil) else { throw MediaIssue.image }
            CGImageDestinationAddImage(writer, frame, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(writer) else { throw MediaIssue.image }
            return bytes as Data
        }
        guard let input = CGImageSourceCreateWithURL(file as CFURL, nil),
              let source = CGImageSourceGetType(input) as String? else { throw MediaIssue.image }
        let size = try VaultEngine.size(file)
        // decode() already verified a single complete image. Keep a smaller
        // supported original, especially text screenshots and indexed PNGs.
        let supported = [UTType.png, .jpeg, .heic].contains { $0.identifier == source }
        func original() throws -> Data {
            let handle = try DataBackup.regularFile(file)
            defer { try? handle.close() }
            guard let data = try handle.read(upToCount: size + 1), data.count == size else { throw MediaIssue.image }
            return data
        }
        if alpha {
            let png = try encode(.png, 1)
            if supported && size <= png.count { return try original() }
            return png
        }
        let type: UTType = source == UTType.heic.identifier ? .heic : .jpeg
        guard var best = try? encode(type, 0.45) else {
            if supported { return try original() }
            throw MediaIssue.image
        }
        let target = best.count * 4 / 5
        for quality in [0.36, 0.30, 0.24] {
            if supported && size <= target { return try original() }
            guard let candidate = try? encode(type, quality) else { break }
            if candidate.count < best.count { best = candidate }
            if best.count <= target { break }
        }
        if supported && size <= best.count { return try original() }
        return best
    }
}

@MainActor
final class AlbumStore: ObservableObject {
    static let shared = AlbumStore()
    let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MiniCC-Pictures", isDirectory: true)
    @Published private(set) var library = ImageLibrary()
    @Published var message = ""
    @Published private(set) var busy = false
    private var ready = false

    init() {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            library = try ImageLibrary.load(root)
            if !FileManager.default.fileExists(atPath: root.appendingPathComponent("album.json").path) {
                try library.save(root)
            }
            ready = true
            finishRetirements()
        } catch { message = "Không đọc được danh sách ảnh. Đã khóa ghi để bảo toàn dữ liệu." }
    }

    func file(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }

    @discardableResult
    func change(_ mutation: (inout ImageLibrary) throws -> Void) -> Bool {
        guard ready, !busy else { return false }
        do {
            var next = library
            try mutation(&next)
            try commit(next)
            return true
        } catch ImageLibrary.Issue.missing {
            message = "Thư mục hoặc ảnh đã thay đổi. Chưa chuyển ảnh nào."
        } catch { message = "Không cập nhật được thư viện. Hãy kiểm tra dung lượng." }
        return false
    }

    private func commit(_ next: ImageLibrary) throws {
        let removed = Set(library.pictures.map(\.id)).subtracting(next.pictures.map(\.id))
        var updated = next
        updated.retired = (library.retired ?? []).union(removed)
        try updated.save(root)
        library = updated
        message = ""
        finishRetirements()
    }

    private func finishRetirements() {
        guard let pending = library.retired, !pending.isEmpty else { return }
        var remaining = pending
        for id in pending {
            do {
                if FileManager.default.fileExists(atPath: file(id).path) { try FileManager.default.removeItem(at: file(id)) }
                remaining.remove(id)
            } catch { message = "Chưa xóa được một số tệp trên đĩa. Sẽ thử lại khi mở thư viện." }
        }
        var cleaned = library
        cleaned.retired = remaining
        do {
            try cleaned.save(root)
            library = cleaned
        } catch {
            // Keep the last committed retirement list. Removal is idempotent.
            message = "Chưa ghi được kết quả dọn tệp. Sẽ thử lại khi mở thư viện."
        }
    }

    enum Source { case paste(NSItemProvider), photo(PhotosPickerItem), file(URL), web(URL) }

    func add(_ sources: [Source], to folder: UUID?) {
        guard ready, !busy, !sources.isEmpty else { return }
        busy = true
        Task {
            defer { busy = false }
            var failed = 0
            for (i, source) in sources.enumerated() {
                message = "Đang nhập \(i + 1)/\(sources.count)"
                let id = UUID(), dest = file(id)
                do {
                    let bytes = try await Self.process(source, dest)
                    var next = library
                    next.pictures.insert(.init(id: id, parent: folder, bytes: bytes), at: 0)
                    try commit(next)
                } catch {
                    try? FileManager.default.removeItem(at: dest)
                    failed += 1
                }
            }
            message = "Đã nhập \(sources.count - failed) ảnh. Lỗi \(failed)."
        }
    }

    nonisolated static func process(_ source: Source, _ dest: URL) async throws -> Int {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let output: Data
        switch source {
        case .paste(let provider):
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                let identifier = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true }
                provider.loadFileRepresentation(forTypeIdentifier: identifier ?? UTType.image.identifier) { source, _ in
                    do {
                        guard let source, try VaultEngine.size(source) <= 100_000_000 else { throw MediaIssue.image }
                        try FileManager.default.copyItem(at: source, to: tmp)
                        done.resume()
                    } catch { done.resume(throwing: error) }
                }
            }
            output = try AlbumCodec.compress(tmp)
        case .photo(let item):
            guard let copy = try await item.loadTransferable(type: ImportedPhoto.self) else { throw MediaIssue.image }
            defer { try? FileManager.default.removeItem(at: copy.url) }
            output = try AlbumCodec.compress(copy.url)
        case .file(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            output = try DataBackup.coordinatedRead(url) { try AlbumCodec.compress($0) }
        case .web(let url):
            try await DirectDownload(progress: { _,_ in }).fetch(url, to: tmp, byteLimit: 100_000_000)
            output = try AlbumCodec.compress(tmp)
        }
        try output.write(to: dest, options: .withoutOverwriting)
        _ = try AlbumCodec.decode(dest, limit: 1920)
        return output.count
    }
}

struct AlbumView: View {
    let parent: UUID?
    @ObservedObject private var store = AlbumStore.shared
    @State private var photos = [PhotosPickerItem]()
    @State private var files = false
    @State private var name = ""
    @State private var deleting: ImageLibrary.Folder?
    @State private var removing: ImageLibrary.Picture?
    @State private var viewing: ImageLibrary.Picture?
    @State private var selecting = false
    @State private var selected = Set<UUID>()
    @State private var choosingDestination = false
    @State private var destinationQuery = ""
    @State private var lastMove: (ids: Set<UUID>, target: UUID?)?

    private var pictures: [ImageLibrary.Picture] { store.library.pictures.filter { $0.parent == parent } }

    var body: some View {
        List {
            Section {
                Button("Dán ảnh") {
                    let board = UIPasteboard.general
                    if let image = board.itemProviders.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) {
                        store.add([.paste(image)], to: parent)
                    } else if let url = board.url ?? board.string.flatMap({ URL(string: $0) }), url.scheme?.lowercased() == "https" {
                        store.add([.web(url)], to: parent)
                    } else { store.message = "Hãy sao chép ảnh hoặc URL ảnh HTTPS trực tiếp." }
                }
                PhotosPicker("Photos", selection: $photos, maxSelectionCount: 50, matching: .images)
                    .onChange(of: photos) { items in
                        photos = []
                        store.add(items.map(AlbumStore.Source.photo), to: parent)
                    }
                Button("Tệp") { files = true }
                HStack {
                    TextField("Thư mục mới", text: $name)
                    Button("Tạo") {
                        if store.change({ $0.folders.append(.init(id: UUID(), parent: parent, name: name)) }) {
                            name = ""
                        }
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if !store.message.isEmpty { Text(store.message) }
            } footer: { Text("Ảnh riêng trên máy, ngoài bản sao lưu trình duyệt và Kho.") }
            ForEach(store.library.folders.filter { $0.parent == parent }) { folder in
                NavigationLink { AlbumView(parent: folder.id) } label: { Label(folder.name, systemImage: "folder") }
                    .disabled(selecting)
                    .swipeActions { Button("Xóa", role: .destructive) { deleting = folder } }
            }
            Section {
                ForEach(pictures) { pic in
                    HStack {
                        Button {
                            if selecting {
                                if !selected.insert(pic.id).inserted { selected.remove(pic.id) }
                            } else { viewing = pic }
                        } label: {
                            HStack {
                                if selecting {
                                    Image(systemName: selected.contains(pic.id) ? "checkmark.circle.fill" : "circle")
                                }
                                AlbumImage(file: store.file(pic.id), limit: 192).frame(width: 88, height: 80)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(pic.bytes), countStyle: .file))
                                Spacer()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.borderless)
                        if !selecting {
                            Button("Chuyển") { selected = [pic.id]; choosingDestination = true }
                                .buttonStyle(.borderless)
                        }
                    }.swipeActions {
                        if !selecting { Button("Xóa", role: .destructive) { removing = pic } }
                    }
                }
            } header: { Text("\(pictures.count) ảnh") }
        }
        .safeAreaInset(edge: .bottom) { selectionBar }
        .sheet(isPresented: $choosingDestination) { destinationPicker }
        .disabled(store.busy)
        .navigationTitle(store.library.folders.first { $0.id == parent }?.name ?? "Ảnh riêng")
        .fileImporter(isPresented: $files, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { store.add(urls.map(AlbumStore.Source.file), to: parent) }
        }
        .sheet(item: $viewing) { pic in
            AlbumReader(store: store, photos: pictures, index: pictures.firstIndex(of: pic) ?? 0)
        }
        .alert("Xóa vĩnh viễn ảnh?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { pic in
            Button("Xóa", role: .destructive) { store.change { $0.pictures.removeAll { $0 == pic } } }
            Button("Hủy", role: .cancel) {}
        }
        .confirmationDialog("Xóa thư mục?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { folder in
            Button("Xóa cả nội dung", role: .destructive) { store.change { try $0.removeFolder(folder, dissolve: false) } }
            Button("Giải tán, giữ nội dung") { store.change { try $0.removeFolder(folder, dissolve: true) } }
            Button("Hủy", role: .cancel) {}
        }
    }

    private var selectionBar: some View {
        HStack {
            if let lastMove, !selecting {
                Button("Hoàn tác chuyển \(lastMove.ids.count) ảnh") {
                    if store.change({ try $0.movePictures(lastMove.ids, from: lastMove.target, to: parent) }) {
                        self.lastMove = nil
                    }
                }
                Button { self.lastMove = nil } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                    .accessibilityLabel("Bỏ qua hoàn tác")
            }
            Spacer()
            if selecting {
                Button("Tất cả") { selected = Set(pictures.map(\.id)) }
                Button("Chuyển \(selected.count)") { choosingDestination = true }
                    .disabled(selected.isEmpty).buttonStyle(.borderedProminent)
            }
            Button(selecting ? "Hủy" : "Chọn ảnh") {
                selecting.toggle()
                selected.removeAll()
            }.disabled(!selecting && pictures.isEmpty)
        }
        .frame(minHeight: 48).padding(.horizontal).background(.bar)
    }

    private var destinationPicker: some View {
        let paths = store.library.folderPaths()
        let query = LocalSearch.fold(destinationQuery)
        let targets = store.library.folders.filter {
            $0.id != parent && (query.isEmpty || LocalSearch.fold(paths[$0.id] ?? "").contains(query))
        }
        return NavigationStack {
            List {
                if parent != nil { Button("Gốc") { move(to: nil) } }
                ForEach(targets) { folder in
                    Button(paths[folder.id] ?? folder.name) { move(to: folder.id) }
                }
                if targets.isEmpty && parent == nil { Text("Không có thư mục phù hợp. Có thể tạo thư mục ở màn hình trước.") }
            }
            .searchable(text: $destinationQuery, prompt: "Tìm theo đường dẫn")
            .navigationTitle("Chuyển \(selected.count) ảnh")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Hủy") { choosingDestination = false } } }
        }
    }

    private func move(to target: UUID?) {
        choosingDestination = false
        destinationQuery = ""
        guard store.change({ try $0.movePictures(selected, from: parent, to: target) }) else { return }
        lastMove = (selected, target)
        selecting = false
        selected.removeAll()
    }
}

private struct AlbumReader: View {
    let store: AlbumStore
    let photos: [ImageLibrary.Picture]
    @State var index: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack {
            if photos.indices.contains(index) {
                AlbumImage(file: store.file(photos[index].id), limit: 1920)
                    .id(photos[index].id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 30).onEnded { drag in
                        let delta = drag.translation
                        guard abs(delta.width) > abs(delta.height) else { return }
                        index = min(photos.count - 1, max(0, index + (delta.width < 0 ? 1 : -1)))
                    })
            }
            HStack {
                Button { index -= 1 } label: { Image(systemName: "chevron.left").frame(width: 48, height: 48) }
                    .disabled(index <= 0).accessibilityLabel("Ảnh trước")
                Text("\(index + 1)/\(photos.count)").monospacedDigit()
                Button { index += 1 } label: { Image(systemName: "chevron.right").frame(width: 48, height: 48) }
                    .disabled(index + 1 >= photos.count).accessibilityLabel("Ảnh sau")
                Spacer()
                Button("Xong") { dismiss() }
            }.padding(.horizontal)
        }
    }
}

private struct AlbumImage: View {
    let file: URL
    let limit: Int
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else { Image(systemName: "photo") }
        }.task(id: file) {
            let source = file, size = limit
            let frame = await Task.detached { try? AlbumCodec.decode(source, limit: size) }.value
            if !Task.isCancelled, let frame { image = UIImage(cgImage: frame) }
        }
    }
}
#endif
