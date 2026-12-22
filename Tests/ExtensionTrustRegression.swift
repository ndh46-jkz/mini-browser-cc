import Foundation

@main
struct ExtensionTrustRegression {
    static func main() {
        let suite = "MiniCC.ExtensionTrustTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let trust = ExtensionTrust(defaults: defaults)

        func origin(_ url: String) -> ExtensionOrigin? {
            ExtensionOrigin(url: URL(string: url)!)
        }

        let approved = origin("https://EXAMPLE.org:443/page?private=1#section")!
        precondition(approved.address == "https://example.org")
        precondition(!trust.allows(approved))
        trust.approve(approved)
        trust.approve(approved)
        let reopened = ExtensionTrust(defaults: UserDefaults(suiteName: suite)!)
        precondition(reopened.allows(origin("https://example.org/elsewhere")!))
        precondition(!reopened.allows(origin("https://example.org:8443")!))
        precondition(!reopened.allows(origin("https://example.org.evil.example")!))
        precondition(!reopened.allows(origin("https://sub.example.org")!))
        precondition(origin("http://example.org") == nil)
        precondition(origin("https://user@example.org") == nil)
        precondition(origin("file:///tmp/example.org") == nil)
        precondition(ExtensionOrigin(scheme: "https", host: "example.org", port: 65536) == nil)
        precondition(ExtensionOrigin(scheme: "https", host: "example.org", port: nil) == approved)
        precondition(ExtensionOrigin(scheme: "https", host: "EXAMPLE.org", port: 443) == approved)
        precondition(ExtensionDocument(origin: approved) != ExtensionDocument(origin: approved))
        print("Extension trust regression passed")
    }
}
