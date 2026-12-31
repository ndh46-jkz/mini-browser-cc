import Foundation
@main struct AlbumBatch {
    static func main() throws {
        let a = ImageLibrary.Folder(id: UUID(), parent: nil, name: "2026")
        let b = ImageLibrary.Folder(id: UUID(), parent: a.id, name: "Chọn")
        let c = ImageLibrary.Folder(id: UUID(), parent: nil, name: "Chọn")
        let d = ImageLibrary.Folder(id: UUID(), parent: nil, name: "Chọn")
        var library = ImageLibrary(folders: [a,b,c,d], pictures: (1...500).map {
            ImageLibrary.Picture(id: UUID(), parent: nil, bytes: $0)
        })
        let paths = library.folderPaths()
        precondition(paths[b.id] == "2026 › Chọn" && paths[c.id] != paths[d.id])
        let before = library.pictures
        let ids = Set(before.prefix(350).map(\.id))
        try library.movePictures(ids, from: nil, to: b.id)
        try library.validate()
        precondition(library.pictures.filter { $0.parent == b.id }.count == 350)
        let moved = library.pictures
        do {
            try library.movePictures(ids.union([before.last!.id]), from: b.id, to: a.id)
            preconditionFailure("partial stale move")
        } catch ImageLibrary.Issue.missing {}
        precondition(library.pictures == moved)
        try library.movePictures(ids, from: b.id, to: nil)
        precondition(library.pictures == before)
        print("PASS 350/500 pictures, duplicate paths, all-or-none stale move and exact undo")
    }
}
