import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// This namespace never leaves the container. No URL dictionary is stored.
struct LabIdentity {
    private let key: SymmetricKey
    static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("CCCLB-identity-v1")

    init(file: URL = Self.file, reset: Bool = false) throws {
        let fm = FileManager.default
        if reset || !fm.fileExists(atPath: file.path) {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            try bytes.write(to: file, options: .atomic)
        }
        let data = try Data(contentsOf: file)
        guard data.count == 32 else { throw CocoaError(.fileReadCorruptFile) }
        key = SymmetricKey(data: data)
    }

    private func id(_ scope: String, _ value: String) -> String {
        let tag = HMAC<SHA256>.authenticationCode(for: Data((scope + "\0" + value).utf8), using: key)
        return tag.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    // Only a research grouping. Never used for permission, retry or combining frames.
    private func family(_ raw: String) -> String {
        guard var parts = URLComponents(string: raw), let query = parts.percentEncodedQuery else { return raw }
        let volatile = ["token", "access_token", "signature", "sig", "expires", "expiry", "policy",
                        "x-amz-signature", "x-amz-date", "x-amz-expires", "x-amz-security-token"]
        let stable = query.split(separator: "&", omittingEmptySubsequences: false).filter {
            !volatile.contains($0.prefix(while: { $0 != "=" }).lowercased())
        }
        parts.percentEncodedQuery = stable.isEmpty ? nil : stable.joined(separator: "&")
        return parts.string ?? raw
    }

    func identifiers(page: String, document: String?, media: String, kind: String) -> [String: String] {
        var result = ["page": id("page", page), "source": id("source", media),
                      "family": id("family", family(media))]
        if let host = URLComponents(string: page)?.host { result["site"] = id("site", host.lowercased()) }
        if let host = URLComponents(string: media)?.host { result["mediaHost"] = id("mediaHost", host.lowercased()) }
        if let document, !document.isEmpty { result["document"] = id("document", document) }
        result["candidate"] = id("candidate", [page, document ?? "", kind, media].joined(separator: "\0"))
        return result
    }
}
