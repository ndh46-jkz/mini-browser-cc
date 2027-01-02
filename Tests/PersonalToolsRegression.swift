import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Combine)
import Combine
#endif

@main
struct PersonalToolsRegression {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = BrowserStore(documents: directory)
        let parent = BrowserTab(urlString: "https://example.test/parent", title: "Parent")
        let source = BrowserTab(urlString: "https://example.test/Watch?sig=%2f#A", title: "Video",
                                groupRootID: parent.id, groupTag: "Series")
        store.replaceTabs([parent, source])
        store.selectTab(source.id)
        store.flushSaveState()
        let snapshotFile = directory.appendingPathComponent("minibrowser_state.json")
        let before = try Data(contentsOf: snapshotFile)
        let tabs = store.tabs
        let projection = store.tabListSnapshot()
        let epoch = UUID()
        let pageURL = source.urlString
        let mediaURL = "https://cdn.example.test/asset.mp4"

        func currentSource(url: String? = nil, epoch: UUID? = nil) -> PersonalToolsWorkspace.Source? {
            store.personalToolsSource(tabID: source.id, livePageURL: url, documentEpoch: epoch)
        }

        #if canImport(Combine)
        var browserNotifications = 0
        let observation = store.objectWillChange.sink { _ in browserNotifications += 1 }
        #endif
        let presentation = PersonalToolsPresentation()
        presentation.open(source: nil)
        let home = presentation.workspace!
        precondition(home.source == nil && store.presentedTabID == source.id)
        precondition(presentation.validatedSource(for: home.id, against: currentSource(url: pageURL, epoch: epoch)) == nil)
        presentation.workspace = nil

        for _ in 0..<40 {
            let captured = currentSource(url: pageURL, epoch: epoch)!
            presentation.open(source: captured)
            let workspace = presentation.workspace!
            precondition(captured.tabID == source.id && captured.pageURL == ExactResourceURL(pageURL))
            precondition(captured.pageURL != ExactResourceURL(mediaURL) && captured.document?.webPageEpoch == epoch)
            precondition(presentation.validatedSource(for: workspace.id, against: captured) == captured)
            presentation.open(source: nil)
            precondition(presentation.workspace?.id == workspace.id)
            presentation.workspace = nil
            precondition(presentation.validatedSource(for: workspace.id, against: captured) == nil)
        }
        // The same data lease and intent used while preparing a preview are
        // read-only. In particular, an intent alone cannot create a Vault asset.
        for _ in 0..<3 {
            precondition(store.acquireCCCLBDataLease())
            precondition(!store.acquireCCCLBDataLease())
            do {
                let intent = store.vaultIntent(job: UUID(), tab: source.id, source: source.exactResourceURL)
                precondition(intent != nil && store.vaultRows().isEmpty)
            }
            store.releaseCCCLBDataLease()
        }
        let summary = store.dataSummary()
        precondition(summary.resources == 0 && summary.assets == 0 && summary.reservations == 0)
        precondition(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(VaultStorage.directoryName).path))
        #if canImport(Combine)
        precondition(browserNotifications == 0)
        observation.cancel()
        #endif
        store.flushSaveState()
        let after = try Data(contentsOf: snapshotFile)
        precondition(before == after)
        precondition(store.tabs == tabs && store.activeTabID == source.id)
        precondition(store.tabListSnapshot() === projection)
        precondition(store.smartBackParent(for: source) == parent.id)
        precondition(store.resourceReference(for: source.exactResourceURL) == nil)

        // The raw WebKit observation can catch A → B → A before coalesced model updates.
        let mediaURLWithFragment = URL(string: "https://fixture.example/clip.mp4?case=%2F#t=0")!
        var watch = ToolSourceLocation(mediaURLWithFragment)
        let originalRevision = watch.revision
        watch.observe(mediaURLWithFragment) // KVO can publish the already sampled handoff URL.
        precondition(watch.revision == originalRevision)
        watch.observe(URL(string: "https://fixture.example/clip.mp4?case=%2f#t=0"))
        precondition(watch.revision != originalRevision)
        let changedRevision = watch.revision
        watch.observe(mediaURLWithFragment)
        precondition(watch.revision != changedRevision && watch.revision != originalRevision)

        let observed = UUID()
        let beforeCoalescing = store.personalToolsSource(tabID: source.id, livePageURL: pageURL,
                                                        documentEpoch: epoch, webLocationRevision: observed)
        presentation.open(source: beforeCoalescing)
        let observedID = presentation.workspace!.id
        let afterCoalescing = store.personalToolsSource(tabID: source.id, livePageURL: pageURL,
                                                       documentEpoch: epoch, webLocationRevision: UUID())
        precondition(presentation.validatedSource(for: observedID, against: afterCoalescing) == nil)
        presentation.workspace = nil

        // MIME provenance is bound to the same document and raw URL as the
        // workspace. A response for a different location cannot supply it.
        let direct = store.personalToolsSource(tabID: source.id, livePageURL: pageURL,
                                               documentEpoch: epoch, webLocationRevision: observed,
                                               selectionRevision: observed, directMediaType: "video/mp4")!
        presentation.open(source: direct)
        let directID = presentation.workspace!.id
        precondition(presentation.validatedSource(for: directID, against: direct) == direct)
        let reselected = store.personalToolsSource(tabID: source.id, livePageURL: pageURL,
                                                   documentEpoch: epoch, webLocationRevision: observed,
                                                   selectionRevision: UUID(), directMediaType: "video/mp4")
        precondition(presentation.validatedSource(for: directID, against: reselected) == nil)
        precondition(presentation.validatedSource(for: directID, against: currentSource(url: pageURL, epoch: UUID())) == nil)
        presentation.workspace = nil

        var pendingWatchReleased = false
        let pending = store.personalToolsSource(tabID: source.id, livePageURL: pageURL,
                                                documentEpoch: epoch, webLocationRevision: observed,
                                                selectionRevision: observed, webReadiness: .navigation)!
        presentation.open(source: pending, stopSourceWatch: { pendingWatchReleased = true })
        precondition(!pendingWatchReleased)
        let pendingID = presentation.workspace!.id
        precondition(presentation.validatedSource(for: pendingID, against: pending) == nil)
        precondition(presentation.validatedSource(for: pendingID, against: direct) == direct)
        precondition(presentation.validatedSource(for: pendingID, against: reselected) == nil)
        let differentNavigation = store.personalToolsSource(tabID: source.id, livePageURL: pageURL,
                                                            documentEpoch: UUID(), webLocationRevision: observed,
                                                            selectionRevision: observed)
        precondition(presentation.validatedSource(for: pendingID, against: differentNavigation) == nil)
        presentation.workspace = nil
        precondition(pendingWatchReleased)

        let newURL = "https://example.test/flower.mp4?one=%2F#view"
        let behind = store.personalToolsSource(tabID: source.id, livePageURL: newURL,
                                               documentEpoch: epoch, webLocationRevision: observed,
                                               selectionRevision: observed, directMediaType: "video/mp4")!
        precondition(behind.readiness == .projection)
        let awaitingProjection = PersonalToolsWorkspace(source: behind)
        store.updateMetadata(tabID: source.id, url: newURL, title: source.title)
        let caughtUp = store.personalToolsSource(tabID: source.id, livePageURL: newURL,
                                                 documentEpoch: epoch, webLocationRevision: observed,
                                                 selectionRevision: observed, directMediaType: "video/mp4")
        precondition(awaitingProjection.validatedSource(against: caughtUp) == caughtUp)
        store.updateMetadata(tabID: source.id, url: pageURL, title: source.title)

        let mediaWithQuery = "https://cdn.example.test/clip.mp4?a=%2F#t=0"
        let videoResults = GetVideoResults(dom: [mediaWithQuery, mediaURL], expanded: [mediaWithQuery, "blob:opaque"])
        let merged = videoResults.filtered(using: ["ASSET.MP4"])
        precondition(merged.urls == [mediaWithQuery] && merged.status == .found)
        precondition(videoResults.filtered(using: ["cdn.example"]).status == .filtered)
        precondition(GetVideoResults(dom: [], expanded: []).filtered(using: []).status == .empty)
        precondition(GetVideoResults().filtered(using: []).status == .failed)
        precondition(GetVideoResults(dom: [mediaWithQuery]).filtered(using: []).status == .partial)
        precondition(GetVideoResults(dom: [mediaWithQuery]).filtered(using: [], timedOut: true).status == .partialTimeout)
        precondition(GetVideoResults().filtered(using: [], timedOut: true).status == .timedOut)

        var releasedWatches = 0
        presentation.open(source: beforeCoalescing, stopSourceWatch: { releasedWatches += 1 })
        let watchedID = presentation.workspace!.id
        presentation.releaseSourceWatch(for: observedID)
        precondition(releasedWatches == 0)
        presentation.releaseSourceWatch(for: watchedID)
        presentation.workspace = nil
        precondition(releasedWatches == 1)
        presentation.open(source: beforeCoalescing, stopSourceWatch: { releasedWatches += 1 })
        presentation.workspace = nil
        precondition(releasedWatches == 2)

        let captured = currentSource(url: pageURL, epoch: epoch)!
        precondition(captured.matches(currentSource(url: pageURL, epoch: epoch)))
        precondition(!captured.matches(nil))
        precondition(!captured.matches(currentSource(url: pageURL, epoch: UUID())))
        presentation.open(source: captured)
        let id = presentation.workspace!.id
        precondition(id != home.id)
        precondition(currentSource()?.document == nil) // No mounted document
        precondition(presentation.validatedSource(for: id, against: currentSource()) == nil)
        precondition(presentation.validatedSource(for: id, against: currentSource(url: pageURL, epoch: UUID())) == nil)
        let redirected = currentSource(url: "https://example.test/Other", epoch: epoch)!
        precondition(redirected.pageURL == ExactResourceURL("https://example.test/Other") && redirected.document == nil)
        precondition(presentation.validatedSource(for: id, against: redirected) == nil)

        // Same-document A → B → A can leave the WebKit page epoch unchanged.
        let changedURL = "https://example.test/Watch?sig=%2f#B"
        store.updateMetadata(tabID: source.id, url: changedURL, title: source.title)
        precondition(presentation.validatedSource(for: id, against: currentSource(url: changedURL, epoch: epoch)) == nil)
        store.updateMetadata(tabID: source.id, url: pageURL, title: source.title)
        precondition(presentation.validatedSource(for: id, against: currentSource(url: pageURL, epoch: epoch)) == nil)

        presentation.workspace = nil
        presentation.open(source: currentSource(url: pageURL, epoch: epoch))
        let beforeClose = presentation.workspace!
        precondition(presentation.validatedSource(for: beforeClose.id, against: currentSource(url: pageURL, epoch: epoch)) != nil)
        precondition(presentation.validatedSource(for: id, against: currentSource(url: pageURL, epoch: epoch)) == nil)
        _ = store.requestTabClose(source.id)
        precondition(store.tab(withID: source.id) == nil && store.activeTabID == parent.id)
        precondition(presentation.validatedSource(for: beforeClose.id, against: currentSource(url: pageURL, epoch: epoch)) == nil)
        let survivingSource = store.personalToolsSource(tabID: parent.id, livePageURL: parent.urlString,
                                                        documentEpoch: UUID())
        precondition(presentation.validatedSource(for: beforeClose.id, against: survivingSource) == nil)
        presentation.workspace = nil
        precondition(store.activeTabID == parent.id && store.tabs == [store.tab(withID: parent.id)!])

        let temporaryURL = "https://example.test/checked"
        store.checkedEntries = [CheckedEntry(normalizedURL: URLNormalizer.normalize(temporaryURL),
                                             displayURL: temporaryURL, note: "")]
        store.blockCheckedContent = true
        precondition(store.interceptCheckedOpen(temporaryURL))
        precondition(store.openTransient(store.checkedOpenPrompt!))
        let temporaryID = store.presentedTabID!
        precondition(temporaryID != parent.id && store.activeTabID == parent.id)
        func temporarySource() -> PersonalToolsWorkspace.Source? {
            store.personalToolsSource(tabID: temporaryID, livePageURL: temporaryURL, documentEpoch: epoch)
        }
        presentation.open(source: temporarySource())
        let temporaryWorkspace = presentation.workspace!
        precondition(presentation.validatedSource(for: temporaryWorkspace.id, against: temporarySource()) != nil)
        store.updateMetadata(tabID: temporaryID, url: temporaryURL + "#B", title: "Temporary")
        store.updateMetadata(tabID: temporaryID, url: temporaryURL, title: "Temporary")
        precondition(presentation.validatedSource(for: temporaryWorkspace.id, against: temporarySource()) == nil)
        presentation.workspace = nil
        precondition(store.presentedTabID == temporaryID && store.activeTabID == parent.id && store.tabs.count == 1)

        weak var released: PersonalToolsPresentation?
        do {
            let local = PersonalToolsPresentation()
            released = local
            local.open(source: captured)
            local.workspace = nil
        }
        precondition(released == nil)
        let origin = URL(string: "https://example.test/secret?a=b")!
        let access = MediaAccess(page: origin, cookies: [], patterns: ["blocked"])
        let cookie = HTTPCookie(properties: [.name: "fixture", .value: "ok", .domain: "example.test", .path: "/play"])!
        let scoped = MediaAccess(page: origin, cookies: [cookie])
        let signed = URL(string: "https://example.test/play?t=%2F&t=a")!
        precondition(scoped.request(signed)?.value(forHTTPHeaderField: "Cookie") == "fixture=ok")
        for raw in ["https://cdn.test/play", "https://example.test:8443/play", "https://example.test/player"] {
            precondition(scoped.request(URL(string: raw)!)?.value(forHTTPHeaderField: "Cookie") == nil)
        }
        precondition(access.request(signed)?.url == signed)
        precondition(access.request(signed)?.value(forHTTPHeaderField: "Referer") == "https://example.test/")
        precondition(access.request(URL(string: "https://cdn.test/")!)?.value(forHTTPHeaderField: "Referer") == "https://example.test/")
        precondition(access.request(URL(string: "http://example.test/")!) == nil)
        precondition(access.request(URL(string: "https://cdn.test/blocked")!) == nil)
        let foreign = URL(string: "https://cdn.test/play")!
        let cdn = HTTPCookie(properties: [.name:"edge", .value:"ok", .domain:"cdn.test", .path:"/play"])!
        let browser = MediaAccess(page: origin, cookies: [cookie, cdn], userAgent: "Fixture")
        precondition(browser.request(foreign)?.value(forHTTPHeaderField: "Cookie") == "edge=ok")
        precondition(browser.request(foreign)?.value(forHTTPHeaderField: "Origin") == "https://example.test")
        precondition(browser.request(foreign)?.value(forHTTPHeaderField: "User-Agent") == "Fixture")
        precondition(browser.request(signed)?.value(forHTTPHeaderField: "Cookie") == "fixture=ok")
        precondition(MediaAccess().request(foreign)?.value(forHTTPHeaderField: "Cookie") == nil)
        let master = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Tiếng, Việt",DEFAULT=YES,URI="audio.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=250000
        low.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=950000,CODECS="avc1.64001f,mp4a.40.2",AUDIO="a"
        https://cdn.test/high.m3u8?sig=%2F&t=1
        """
        let parsed = HLSPlaylist(master, base: origin)!
        precondition(parsed.variants.first?.group == "a" && parsed.audio["a"]?.path == "/audio.m3u8")
        precondition(parsed.variants.first?.url.absoluteString == "https://cdn.test/high.m3u8?sig=%2F&t=1")
        let ts = """
        #EXTM3U
        #EXTINF:2,
        #EXT-X-BYTERANGE:250@10
        movie.ts
        #EXTINF:2,
        #EXT-X-BYTERANGE:200
        movie.ts
        #EXT-X-ENDLIST
        """
        let segments = HLSPlaylist(ts, base: signed)!
        precondition(!segments.fragmented && segments.parts.last?.bytes == (260..<460))
        precondition(HLSPlaylist(ts.replacingOccurrences(of: "250@10", with: "250"), base: signed) == nil)
        precondition(HLSPlaylist(ts.replacingOccurrences(of: "#EXT-X-ENDLIST", with: ""), base: signed) == nil)
        let vod = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-MAP:URI="start.mp4"
        #EXTINF:2,
        one.m4s
        #EXT-X-ENDLIST
        """
        precondition(HLSPlaylist(vod, base: origin)?.parts.count == 2)
        let repeated = vod.replacingOccurrences(of: "#EXT-X-ENDLIST",
            with: "#EXT-X-MAP:URI=\"start.mp4\"\n#EXTINF:2,\ntwo.m4s\n#EXT-X-ENDLIST")
        precondition(HLSPlaylist(repeated, base: origin)?.parts.count == 3)
        let sameRange = repeated.replacingOccurrences(of: "URI=\"start.mp4\"", with: "URI=\"start.mp4\", BYTERANGE=\"64@0\"")
        precondition(HLSPlaylist(sameRange, base: origin)?.parts.count == 3)
        let confirmedAccess = MediaAccess(page: origin, confirmedPlayback: true)
        precondition(confirmedAccess.request(signed)?.value(forHTTPHeaderField: "Referer") == "https://example.test/secret")
        precondition(confirmedAccess.request(foreign)?.value(forHTTPHeaderField: "Referer") == "https://example.test/")
        let changedInit = repeated.replacingOccurrences(of: "start.mp4", with: "new.mp4", options: .backwards,
                                                        range: repeated.range(of: "start.mp4", options: .backwards))
        precondition(HLSPlaylist(changedInit, base: origin) == nil)
        let odd = "\u{feff}" + vod.replacingOccurrences(of: "#EXT-X-ENDLIST", with: "# comment")
            .replacingOccurrences(of: "#EXTINF:", with: "#EXT-X-ENDLIST\n#EXT-X-KEY:METHOD=NONE\n#EXTINF:")
        precondition(MediaAccess.playlistHeader(Data(odd.utf8)) && !MediaAccess.playlistHeader(Data("ftyp".utf8)))
        precondition(HLSPlaylist(odd, base: signed)?.parts.last?.url.path == "/one.m4s")
        precondition(HLSPlaylist(vod.replacingOccurrences(of: "one.m4s", with: "https://other.test/one"), base: origin)?.parts.last?.url.host == "other.test")
        for bad in ["#EXT-X-KEY:METHOD=AES-128", "#EXT-X-DISCONTINUITY", "file:///one"] {
            precondition(HLSPlaylist(vod.replacingOccurrences(of: "one.m4s", with: bad), base: origin) == nil)
        }
        print("Personal Tools model: exact source, stale rejection, repeated presentation and browser return passed")
    }
}
