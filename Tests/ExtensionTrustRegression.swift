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
        let firstPage = ExtensionDocument(origin: approved)
        let secondPage = ExtensionDocument(origin: approved)
        precondition(firstPage.permits(firstPage.id.uuidString, current: firstPage, trust: trust))
        precondition(!secondPage.permits(firstPage.id.uuidString, current: secondPage, trust: trust))
        precondition(!secondPage.permits(nil, current: secondPage, trust: trust))
        precondition(!firstPage.permits(firstPage.id.uuidString, current: secondPage, trust: trust))
        precondition(!firstPage.permits(firstPage.id.uuidString, current: nil, trust: trust))
        defaults.removePersistentDomain(forName: suite)
        precondition(!firstPage.permits(firstPage.id.uuidString, current: firstPage, trust: trust))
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

        // SITE_IDS_V1 manifest parsing & strict D01 exact-origin consent (fake fixture IDs only).
        let validOne = #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum-a"] */"# + "\n" + "console.log('ok');"
        guard case .success(.declaredSiteIDs(let one)) = ExtensionOriginManifest.parse(validOne) else {
            fatalError("Expected valid 1-site-ID LF manifest")
        }
        precondition(one == ["forum-a"])

        let validCRLF = #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum-a","forum-b"] */"# + "\r\n" + "console.log('crlf');"
        guard case .success(.declaredSiteIDs(let crlf)) = ExtensionOriginManifest.parse(validCRLF) else {
            fatalError("Expected valid 2-site-ID CRLF manifest")
        }
        precondition(crlf == ["forum-a", "forum-b"])

        let validThree = #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum-a","forum-b","forum-c"] */"# + "\n" + "(function(){})();"
        guard case .success(.declaredSiteIDs(let three)) = ExtensionOriginManifest.parse(validThree) else {
            fatalError("Expected valid 3-site-ID manifest")
        }
        precondition(three == ["forum-a", "forum-b", "forum-c"])

        // Same site ID with changed TLD passes eligibility, explicit :443 equals omitted.
        let forumATest = origin("https://forum-a.test/threads/123")!
        let forumAExample = origin("https://forum-a.example/threads/123")!
        let forumA443 = origin("https://FORUM-A.test:443/t/1")!
        precondition(forumA443 == forumATest)
        precondition(ExtensionOriginManifest.isEligible(origin: forumATest, manifest: .declaredSiteIDs(three), trust: trust))
        precondition(ExtensionOriginManifest.isEligible(origin: forumAExample, manifest: .declaredSiteIDs(three), trust: trust))
        precondition(ExtensionOriginManifest.isEligible(origin: forumA443, manifest: .declaredSiteIDs(three), trust: trust))

        // TLD change requires SEPARATE exact-origin user approval — old approval never transfers!
        trust.approve(forumATest)
        precondition(trust.allows(forumATest))
        precondition(!trust.allows(forumAExample))

        // Subdomains, lookalikes, multi-label suffixes, trailing dot, IPs, numeric TLDs, non-default ports, HTTP all fail.
        let rejectedURLs = [
            "https://forum-a-fake.test/",
            "https://forum-a.other.test/",
            "https://other.forum-a.test/",
            "https://forum-a.test./",
            "https://forum-a.test:8443/",
            "https://forum-a.t/",
            "https://forum-a.123/",
            "https://forum-a.xn--bcher/",
            "https://127.0.0.1/",
            "http://forum-a.test/",
            "https://user@forum-a.test/",
        ]
        for raw in rejectedURLs {
            if let candidate = origin(raw) {
                precondition(!ExtensionOriginManifest.isEligible(origin: candidate, manifest: .declaredSiteIDs(three), trust: trust),
                             "Expected rejection for \(raw)")
            }
        }

        // Invalid headers fail closed (incl. BOM, old ORIGINS_V1 marker, late marker, duplicate marker, >3 IDs, dots/wildcards/uppercase).
        let invalidCases = [
            "",
            "   \n\t  ",
            "\u{FEFF}" + validOne,
            #"/* MINICC_XENFORO_ORIGINS_V1 ["https://forum-a.test"] */"# + "\n" + "console.log('old');",
            "// comment\n" + #"/* MINICC_XENFORO_ORIGINS_V1 ["https://forum-a.test"] */"#,
            "// comment\n" + validOne,
            "const s = " + #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum-a"] */"#,
            " " + validOne,
            #"/*  MINICC_XENFORO_SITE_IDS_V1 ["forum-a"] */"# + "\n",
            #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum-a"]  */"# + "\n",
            #"/* MINICC_XENFORO_SITE_IDS_V1 [] */"#,
            #"/* MINICC_XENFORO_SITE_IDS_V1 ["a","b","c","d"] */"#,
            #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum-a","forum-a"] */"#,
            #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum-a.test"] */"#,
            #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum-*"] */"#,
            #"/* MINICC_XENFORO_SITE_IDS_V1 ["FORUM-A"] */"#,
            #"/* MINICC_XENFORO_SITE_IDS_V1 ["-forum"] */"#,
            #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum-"] */"#,
            #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum a"] */"#,
            #"/* MINICC_XENFORO_SITE_IDS_V1 not-json */"#,
            #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum-a"] */"# + "\n" + #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum-b"] */"#,
            #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum-a"] */"# + "\r\n" + #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum-b"] */"#,
        ]
        for sample in invalidCases {
            if case .success = ExtensionOriginManifest.parse(sample) {
                fatalError("Expected failure for invalid manifest: \(sample)")
            }
        }
        // Explicitly assert old ORIGINS_V1 marker returns .legacyMarkerRejected (never .legacyNoHeader).
        guard case .failure(.legacyMarkerRejected) = ExtensionOriginManifest.parse(
            #"/* MINICC_XENFORO_ORIGINS_V1 ["https://forum-a.test"] */"# + "\n"
        ) else {
            fatalError("Expected legacyMarkerRejected for ORIGINS_V1")
        }

        // Genuine headerless legacy bundle continues working ONLY on already-approved exact origins.
        guard case .success(.legacyNoHeader) = ExtensionOriginManifest.parse("console.log('legacy');") else {
            fatalError("Expected legacyNoHeader")
        }
        precondition(ExtensionOriginManifest.isEligible(origin: approved, manifest: .legacyNoHeader, trust: reopened))
        precondition(!ExtensionOriginManifest.isEligible(origin: forumAExample, manifest: .legacyNoHeader, trust: reopened))

        // Immutable InstalledExtensionBundle pairing tests (script + manifest + revision bound together).
        let scriptA = #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum-a"] */"# + "\n" + "window.__tag = 'A';"
        let scriptB = #"/* MINICC_XENFORO_SITE_IDS_V1 ["forum-b"] */"# + "\n" + "window.__tag = 'B';"
        guard case .success(let bundleA) = ExtensionOriginManifest.makeBundle(script: scriptA, revision: 10),
              case .success(let bundleB) = ExtensionOriginManifest.makeBundle(script: scriptB, revision: 11) else {
            fatalError("Expected valid immutable bundles")
        }
        precondition(bundleA.script == scriptA && bundleA.revision == 10)
        precondition(bundleB.script == scriptB && bundleB.revision == 11)
        let docBundleA = ExtensionDocument(origin: forumATest, bundleRevision: bundleA.revision)
        precondition(ExtensionOriginManifest.admits(document: docBundleA, bundle: bundleA, trust: trust))
        precondition(!ExtensionOriginManifest.admits(document: docBundleA, bundle: bundleB, trust: trust))
        guard case .success(let bundleA2) = ExtensionOriginManifest.makeBundle(script: scriptA, revision: 12) else {
            fatalError("Expected valid rev 12 bundle")
        }
        precondition(!ExtensionOriginManifest.admits(document: docBundleA, bundle: bundleA2, trust: trust))
        if case .success = ExtensionOriginManifest.makeBundle(script: "// tampered\n" + scriptA, revision: 13) {
            fatalError("Tampered bundle must fail closed")
        }

        print("Extension trust & SITE_IDS_V1 manifest regression passed")
    }
}
