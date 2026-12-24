import Foundation

/// Each owner invalidates its own pending work when its lifetime changes.
struct CallbackEpoch {
    private(set) var value = UUID()

    mutating func invalidate() {
        value = UUID()
    }
}

// An entry belongs to one WebView lifetime. Matching URLs do not prove entry identity,
// and any subsequent navigation revokes auto-close privilege permanently for this lifetime.
struct InitialChildHistory<Item: AnyObject> {
    var item: Item?
    private(set) var isRevoked = false

    mutating func recordInitial(_ newItem: Item?) {
        guard !isRevoked else { return }
        item = newItem
    }

    mutating func revoke() {
        item = nil
        isRevoked = true
    }

    func contains(_ current: Item?, isLoading: Bool) -> Bool {
        guard !isRevoked, !isLoading, let item else { return false }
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

    private var nextRequest: UInt64 = 0
    private var lastAcceptedRequest: UInt64 = 0

    mutating func beginVerification() -> UInt64 {
        nextRequest += 1
        return nextRequest
    }

    mutating func accept(_ candidate: PiPSource, request: UInt64) {
        guard request > lastAcceptedRequest else { return }
        lastAcceptedRequest = request
        source = candidate
    }

    mutating func leave(_ candidate: PiPSource) {
        if source == candidate { source = nil }
    }

    mutating func clear(tabID: UUID) {
        if source?.tabID == tabID { source = nil }
    }
}
