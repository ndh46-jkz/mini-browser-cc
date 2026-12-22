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
}
