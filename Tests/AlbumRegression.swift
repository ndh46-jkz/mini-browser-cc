import Foundation

@main struct AlbumRegression {
    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = ImageLibrary.Folder(id: UUID(), parent: nil, name: "../A")
        let b = ImageLibrary.Folder(id: UUID(), parent: a.id, name: "B")
        var library = ImageLibrary(folders: [a,b], pictures: [
            .init(id: UUID(), parent: b.id, bytes: 8), .init(id: UUID(), parent: a.id, bytes: 20)])
        try library.save(dir)
        library = try ImageLibrary.load(dir)
        var flat = library
        let child = library.pictures[0].mediaID
        let seed = UUID()
        func selection(_ value: ImageLibrary, recursive: Bool = true, uncompressed: Bool = false) -> [UUID] {
            value.query(parent: a.id, recursive: recursive, uncompressed: uncompressed, sort: "Ngẫu nhiên", seed: seed).map(\.mediaID)
        }
        let order = selection(flat)
        precondition(order.count == 2 && selection(flat, recursive: false) == [library.pictures[1].id])
        precondition(flat.summaries()[a.id]?.bytes == 28 && flat.summaries()[a.id]?.covers.count == 2)
        flat.folders[0].cover = child
        flat.normalizeCovers()
        precondition(flat.summaries()[a.id]?.covers.count == 1)
        precondition(flat.pictures[0].originalBytes == nil)
        flat.folders[1].cover = child
        flat.pictures[0] = .init(id: UUID(), parent: b.id, bytes: 5, logicalID: child, compressed: true)
        flat.pictures[1].compressed = false
        try flat.validate()
        precondition(selection(flat) == order && selection(flat, uncompressed: true) == order.filter { $0 != child })
        precondition(flat.summaries()[b.id]?.covers.first?.mediaID == child)
        flat.pictures[0].parent = a.id
        flat.normalizeCovers()
        precondition(flat.folders[1].cover == nil && flat.summaries()[b.id] == nil)
        var invalid = library
        invalid.folders[0].parent = b.id
        do { try invalid.save(dir); fatalError("cycle") } catch ImageLibrary.Issue.invalid {}
        invalid = library
        invalid.pictures[0].parent = UUID()
        do { try invalid.save(dir); fatalError("orphan") } catch ImageLibrary.Issue.invalid {}
        let good = try ImageLibrary.load(dir)
        precondition(good.folders == library.folders && good.pictures == library.pictures)
        try library.removeFolder(a, dissolve: true)
        precondition(library.folders[0].parent == nil && library.pictures[1].parent == nil)
        try library.removeFolder(library.folders[0], dissolve: false)
        precondition(library.pictures.count == 1 && library.pictures[0].bytes == 20)
        print("Independent album save, move, dissolution, subtree removal, malformed graph passed")
    }
}
