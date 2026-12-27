// Test-only. No observation emulation or security-scoped bookmark access.
#if os(Linux)
import Foundation

protocol ObservableObject: AnyObject {}
@propertyWrapper struct Published<T> { var wrappedValue: T }
struct NoopChanges { func send() {} }
extension ObservableObject { var objectWillChange: NoopChanges { NoopChanges() } }

// Pre-Organizer builds used SwiftUI animations around toast changes.
enum Animation {
    case spring(response: Double, dampingFraction: Double)
    case easeOut(duration: Double)
}
func withAnimation(_ animation: Animation, _ body: () -> Void) { body() }

@_silgen_name("SHA256")
private func digest(_ bytes: UnsafeRawPointer?, _ count: Int,
                    _ hash: UnsafeMutablePointer<UInt8>) -> UnsafeMutablePointer<UInt8>?

enum SHA256 {
    static func hash(data: Data) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 32)
        _ = data.withUnsafeBytes { digest($0.baseAddress, $0.count, &out) }
        return out
    }
}

extension URL {
    func startAccessingSecurityScopedResource() -> Bool { false }
    func stopAccessingSecurityScopedResource() {}
    func bookmarkData(options: [Int], includingResourceValuesForKeys: [String]?,
                      relativeTo: URL?) throws -> Data { fatalError() }
    init(resolvingBookmarkData: Data, options: [Int], relativeTo: URL?,
         bookmarkDataIsStale: inout Bool) throws { fatalError() }
}
#endif
