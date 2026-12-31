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
