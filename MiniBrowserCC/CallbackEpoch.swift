import Foundation

/// Each owner invalidates its own pending work when its lifetime changes.
struct CallbackEpoch {
    private(set) var value = UUID()

    mutating func invalidate() {
        value = UUID()
    }
}
