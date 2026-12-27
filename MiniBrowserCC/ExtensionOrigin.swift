import Foundation

/// A locally approved HTTPS origin. Path, query and fragment are not part of the grant.
struct ExtensionOrigin: Equatable {
    let address: String

    init?(url: URL) {
        guard url.user == nil, url.password == nil else { return nil }
        self.init(scheme: url.scheme ?? "", host: url.host ?? "", port: url.port)
    }

    init?(scheme: String, host: String, port: Int?) {
        let host = host.lowercased()
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard scheme.lowercased() == "https", !host.isEmpty,
              host.unicodeScalars.allSatisfy(allowed.contains),
              port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        let suffix = port.flatMap { $0 == 443 ? nil : ":\($0)" } ?? ""
        address = "https://\(host)\(suffix)"
    }
}

struct ExtensionDocument: Equatable, Identifiable {
    let id = UUID()
    let origin: ExtensionOrigin
    let bundleRevision: UInt64

    // A generation marker prevents cross-document delivery. Page scripts on
    // the approved origin still share authority, so it is not a secret.
    func permits(_ token: String?, current: ExtensionDocument?, trust: ExtensionTrust) -> Bool {
        current == self && token == id.uuidString && trust.allows(origin)
    }

    init(origin: ExtensionOrigin, bundleRevision: UInt64 = 0) {
        self.origin = origin
        self.bundleRevision = bundleRevision
    }
}

struct ExtensionTrust {
    private static let key = "minicc.extension.approvedOrigins"
    var defaults: UserDefaults = .standard

    func allows(_ origin: ExtensionOrigin) -> Bool {
        defaults.stringArray(forKey: Self.key)?.contains(origin.address) == true
    }

    func approve(_ origin: ExtensionOrigin) {
        var addresses = defaults.stringArray(forKey: Self.key) ?? []
        guard !addresses.contains(origin.address) else { return }
        addresses.append(origin.address)
        defaults.set(addresses, forKey: Self.key)
    }

    func approvedOrigins() -> [String] {
        defaults.stringArray(forKey: Self.key) ?? []
    }
}

enum ExtensionManifestError: Error, Equatable, LocalizedError {
    case invalidEncoding
    case emptyBundle
    case bomNotAllowed
    case duplicateHeader
    case legacyMarkerRejected
    case invalidHeader

    var errorDescription: String? {
        switch self {
        case .invalidEncoding:
            return "File extension không phải UTF-8 hợp lệ."
        case .emptyBundle:
            return "File extension rỗng."
        case .bomNotAllowed:
            return "File extension không được có UTF-8 BOM ở đầu file."
        case .duplicateHeader:
            return "Phát hiện nhiều hơn một header MINICC_XENFORO_SITE_IDS_V1."
        case .legacyMarkerRejected:
            return "Header cũ MINICC_XENFORO_ORIGINS_V1 không còn được chấp nhận; hãy dùng MINICC_XENFORO_SITE_IDS_V1."
        case .invalidHeader:
            return "Header dòng 1 MINICC_XENFORO_SITE_IDS_V1 không hợp lệ (cần đúng format /* MINICC_XENFORO_SITE_IDS_V1 [...] */ với 1–3 site ID DNS label chữ thường duy nhất)."
        }
    }
}

enum ExtensionManifestResult: Equatable {
    case declaredSiteIDs([String])
    case legacyNoHeader
}

/// Immutable snapshot binding validated script bytes, parsed manifest, and install revision.
/// Prevents TOCTOU mismatch when Documents files are edited externally outside in-app import.
struct InstalledExtensionBundle: Equatable {
    let revision: UInt64
    let script: String
    let manifest: ExtensionManifestResult
}

/// Strictly parses the single-line site ID declaration header at LINE 1 without executing JS.
/// Exact contract format: /* MINICC_XENFORO_SITE_IDS_V1 ["forum-a","forum-b"] */
/// Uses UTF-8 bytes to split line 1 so CRLF (\r\n) is handled unambiguously.
/// Rejects leading UTF-8 BOM, old MINICC_XENFORO_ORIGINS_V1 marker, late markers, and duplicates.
enum ExtensionOriginManifest {
    static let marker = "MINICC_XENFORO_SITE_IDS_V1"
    static let rejectedOldMarker = "MINICC_XENFORO_ORIGINS_V1"
    static let headerPrefix = "/* MINICC_XENFORO_SITE_IDS_V1 "
    static let headerSuffix = " */"
    static let maxSiteIDs = 3

    static func parse(_ script: String) -> Result<ExtensionManifestResult, ExtensionManifestError> {
        let bytes = Array(script.utf8)
        // Reject UTF-8 BOM (EF BB BF) explicitly so line 1 byte contract is unambiguous.
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            return .failure(.bomNotAllowed)
        }
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.emptyBundle)
        }
        // Never silently treat old fixed-origin marker bundles as headerless legacy.
        if script.contains(rejectedOldMarker) {
            return .failure(.legacyMarkerRejected)
        }
        // Split strictly at the first LF (0x0A) or CR (0x0D) byte.
        let lineEndIdx = bytes.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) ?? bytes.endIndex
        let line1 = String(decoding: bytes[..<lineEndIdx], as: UTF8.self)
        let restStart: Int
        if lineEndIdx < bytes.endIndex {
            if bytes[lineEndIdx] == 0x0D, lineEndIdx + 1 < bytes.endIndex, bytes[lineEndIdx + 1] == 0x0A {
                restStart = lineEndIdx + 2
            } else {
                restStart = lineEndIdx + 1
            }
        } else {
            restStart = bytes.endIndex
        }
        let rest = String(decoding: bytes[restStart...], as: UTF8.self)

        let line1HasMarker = line1.contains(marker)
        let restHasMarker = rest.contains(marker)

        if !line1HasMarker {
            // Absent from line 1: reject if marker appears later (late/spoofed header or string),
            // otherwise treat as genuine headerless legacy bundle (already-approved exact origins only).
            return restHasMarker ? .failure(.invalidHeader) : .success(.legacyNoHeader)
        }
        // Reject duplicate marker anywhere after line 1.
        if restHasMarker {
            return .failure(.duplicateHeader)
        }
        // Enforce exact single-line contract shape: ^/\* MINICC_XENFORO_SITE_IDS_V1 (\[.*\]) \*/$
        guard line1.hasPrefix(headerPrefix), line1.hasSuffix(headerSuffix) else {
            return .failure(.invalidHeader)
        }
        let jsonSlice = line1.dropFirst(headerPrefix.count).dropLast(headerSuffix.count)
        let jsonText = String(jsonSlice)
        guard jsonText.hasPrefix("["), jsonText.hasSuffix("]"),
              let jsonData = jsonText.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: jsonData, options: []),
              let entries = raw as? [String],
              (1...maxSiteIDs).contains(entries.count) else {
            return .failure(.invalidHeader)
        }
        var seen = Set<String>()
        var parsed: [String] = []
        for entry in entries {
            guard isValidSiteID(entry), seen.insert(entry).inserted else {
                return .failure(.invalidHeader)
            }
            parsed.append(entry)
        }
        return .success(.declaredSiteIDs(parsed))
    }

    /// Valid single lowercase ASCII DNS label (1...63 chars, [a-z0-9-], no leading/trailing '-').
    static func isValidSiteID(_ raw: String) -> Bool {
        let scalars = Array(raw.unicodeScalars)
        guard (1...63).contains(scalars.count),
              scalars.first?.value != 0x2D,
              scalars.last?.value != 0x2D else { return false }
        return scalars.allSatisfy { s in
            let v = s.value
            return (0x61...0x7A).contains(v) || (0x30...0x39).contains(v) || v == 0x2D
        }
    }

    /// Valid ordinary alphabetic ASCII TLD (2...63 chars, [a-z] only; rejects IPs/digits/punycode).
    static func isValidAlphabeticTLD(_ raw: String) -> Bool {
        let scalars = Array(raw.unicodeScalars)
        guard (2...63).contains(scalars.count) else { return false }
        return scalars.allSatisfy { (0x61...0x7A).contains($0.value) }
    }

    /// Checks whether a canonical HTTPS origin has exactly TWO DNS labels: <declared-site-id>.<alpha-tld>,
    /// default port only (443 or omitted), no trailing dot, no subdomain, no lookalike.
    static func matchesDeclaredSiteID(origin: ExtensionOrigin, siteIDs: [String]) -> Bool {
        let prefix = "https://"
        guard origin.address.hasPrefix(prefix) else { return false }
        let host = String(origin.address.dropFirst(prefix.count))
        // Default port only: canonical address omits :443, so any remaining ':' indicates a non-default port.
        guard !host.isEmpty, !host.contains(":"), !host.hasSuffix(".") else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 2 else { return false }
        let siteID = String(labels[0])
        let tld = String(labels[1])
        return isValidAlphabeticTLD(tld) && siteIDs.contains(siteID)
    }

    /// Evaluates whether an origin may participate in the extension flow for the given manifest.
    /// Does NOT grant trust — caller must still check `trust.allows(origin)` before injection.
    static func isEligible(origin: ExtensionOrigin, manifest: ExtensionManifestResult, trust: ExtensionTrust) -> Bool {
        switch manifest {
        case .declaredSiteIDs(let siteIDs):
            return matchesDeclaredSiteID(origin: origin, siteIDs: siteIDs)
        case .legacyNoHeader:
            // Legacy bundles without header only continue working on already user-approved exact origins.
            return trust.allows(origin)
        }
    }

    /// Validates script text once and pairs it atomically with its parsed manifest and revision.
    static func makeBundle(script: String, revision: UInt64) -> Result<InstalledExtensionBundle, ExtensionManifestError> {
        parse(script).map { manifest in
            InstalledExtensionBundle(revision: revision, script: script, manifest: manifest)
        }
    }

    /// Verifies that an existing document belongs to the current installed bundle revision and
    /// remains eligible under the current manifest (blocks stale prompts/bridges after import).
    static func admits(document: ExtensionDocument, currentRevision: UInt64,
                       manifest: ExtensionManifestResult, trust: ExtensionTrust) -> Bool {
        document.bundleRevision == currentRevision &&
            isEligible(origin: document.origin, manifest: manifest, trust: trust)
    }

    /// Verifies that an existing document matches the exact immutable installed bundle snapshot.
    static func admits(document: ExtensionDocument, bundle: InstalledExtensionBundle, trust: ExtensionTrust) -> Bool {
        admits(document: document, currentRevision: bundle.revision, manifest: bundle.manifest, trust: trust)
    }
}
