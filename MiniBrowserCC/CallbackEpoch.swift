import Foundation

/// Each owner invalidates its own pending work when its lifetime changes.
struct CallbackEpoch {
    private(set) var value = UUID()

    mutating func invalidate() {
        value = UUID()
    }
}

// An entry belongs to one WebView lifetime. Matching URLs do not prove entry identity.
struct InitialChildHistory<Item: AnyObject> {
    var item: Item?

    func contains(_ current: Item?, isLoading: Bool) -> Bool {
        guard !isLoading, let item else { return false }
        return current === item
    }
}

struct PiPSource: Hashable {
    let tabID: UUID
    let document: String
    let video: Int
}

struct PiPOwnership {
    private(set) var source: PiPSource?

    mutating func update(_ candidate: PiPSource, active: Bool) {
        if active {
            source = candidate
        } else if source == candidate {
            source = nil
        }
    }

    mutating func clear(tabID: UUID) {
        if source?.tabID == tabID { source = nil }
    }
}
