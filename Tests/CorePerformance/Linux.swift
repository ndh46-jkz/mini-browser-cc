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

struct SHA256 {
    private var ctx = [UInt64](repeating: 0, count: 32)
    init() { _ = shaInit(&ctx) }
    mutating func update(data: Data) { _ = data.withUnsafeBytes { shaUpdate(&ctx, $0.baseAddress, $0.count) } }
    mutating func finalize() -> [UInt8] { var out = [UInt8](repeating: 0, count: 32); _ = shaFinal(&out, &ctx); return out }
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
#if os(Linux)
@_silgen_name("SHA256_Init") private func shaInit(_ ctx: UnsafeMutableRawPointer) -> Int32
@_silgen_name("SHA256_Update") private func shaUpdate(_ ctx: UnsafeMutableRawPointer, _ data: UnsafeRawPointer?, _ count: Int) -> Int32
@_silgen_name("SHA256_Final") private func shaFinal(_ out: UnsafeMutablePointer<UInt8>, _ ctx: UnsafeMutableRawPointer) -> Int32
#endif
