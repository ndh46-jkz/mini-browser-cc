import Foundation
import WebKit

struct CCCLBCandidate: Decodable, Identifiable {
    var index: Int
    var playing: Bool?
    var initial: [String: Int]?
    var nested: Bool?
    var previous: Bool?
    var embedded: Bool { index >= 16 }
    let kind: String
    let duration: Double
    let width: Int
    let height: Int
    let evidence: String

    var id: Int { index }
    var available: Bool { kind == "MP4" || kind == "HLS" }
}

struct CCCLBSourceList {
    let rows: [CCCLBCandidate]
}

struct CCCLBInput {
    let ticket: CCCLBLifecycle.Ticket
    let sourcePage: ExactResourceURL
    let sourceTab: TabID?
    let preset: CCCLBPreset
    let mediaURL: String
    let kind: String
    let allowsSavingPage: Bool
    var playbackDocument: String?
}

@MainActor
final class CCCLBSourceReader {
    private struct Response: Decodable {
        let href: String
        let documentURL: String?
        let reused: Bool?
        let activation: String?
        let status: String?
        let rows: [CCCLBCandidate]?
        let url: String?
        let kind: String?
        let counts: [String: Int]?
    }

    var savedDirect: BrowserStore.Shelf?
    var forceRefresh = false
    var activeScan = false
    var previousURL = ""
    var observe: ((String) -> Void)?
    private let workspace: PersonalToolsWorkspace
    private let presentation: PersonalToolsPresentation
    private let currentSource: () -> PersonalToolsWorkspace.Source?
    private let blockedPatterns: () -> [String]
    private let mountedView: (TabID) -> WKWebView?
    private let mediaFrame: (TabID, WKWebView) -> WKFrameInfo?
    private var probedFrame: WKFrameInfo?
    private var inspectedFrameURL: ExactResourceURL?
    private weak var inspectedView: WKWebView?
    private var inspectedSource: PersonalToolsWorkspace.Source?
    private var readinessRetry: DispatchWorkItem?
    private var attestedDirect = false

    init(workspace: PersonalToolsWorkspace, presentation: PersonalToolsPresentation,
         currentSource: @escaping () -> PersonalToolsWorkspace.Source?,
         blockedPatterns: @escaping () -> [String],
         mountedView: @escaping (TabID) -> WKWebView?,
         mediaFrame: @escaping (TabID, WKWebView) -> WKFrameInfo? = { _, _ in nil }) {
        self.workspace = workspace
        self.presentation = presentation
        self.currentSource = currentSource
        self.blockedPatterns = blockedPatterns
        self.mountedView = mountedView
        self.mediaFrame = mediaFrame
    }

    var hasCurrentDocument: Bool {
        savedDirect != nil || workspace.validatedSource(against: currentSource()) != nil
    }

    func compare(previous: String, embedded: Bool, complete: @escaping (String) -> Void) {
        if savedDirect != nil { complete("same"); return }
        guard let page = workspace.validatedSource(against: currentSource()),
              let view = mountedView(page.tabID) else { complete("changed"); return }
        if previous.isEmpty || page.directMediaType != nil { complete("same"); return }
        MediaDiscovery.read(in: view, mode: "compare", frame: embedded ? mediaFrame(page.tabID, view) : nil,
                            blockedPatterns: blockedPatterns(), previousURL: previous) { [weak self, weak view] result in
            guard let self, let view, view === self.mountedView(page.tabID), page.matches(self.currentSource()) else {
                complete("changed")
                return
            }
            complete((try? result.get() as? String) ?? "empty")
        }
    }

    func accessProvider(for input: CCCLBInput) -> () async -> MediaAccess {
        let patterns = blockedPatterns()
        let page = input.playbackDocument.flatMap { URL(string: $0) }
        guard let page, let view = inspectedView, let bound = inspectedSource,
              bound.matches(currentSource()), mountedView(bound.tabID) === view else {
            return { MediaAccess(patterns: patterns) }
        }
        // Bind session evidence at confirmation. A later fallback never queries a new page.
        let context = Task { @MainActor [weak view, currentSource, mountedView] in
            guard let view, bound.matches(currentSource()), mountedView(bound.tabID) === view else {
                return MediaAccess(patterns: patterns)
            }
            let value = await MediaDiscovery.access(in: view, page: page, patterns: patterns)
            guard bound.matches(currentSource()), mountedView(bound.tabID) === view else {
                return MediaAccess(patterns: patterns)
            }
            return value
        }
        return { await context.value }
    }

    func discardDiscovery(ticket: CCCLBLifecycle.Ticket) {
        readinessRetry?.cancel()
        readinessRetry = nil
        if !attestedDirect, let view = inspectedView {
            MediaDiscovery.read(in: view, mode: "clear", token: ticket.job.uuidString) { _ in }
            if let probedFrame { MediaDiscovery.read(in: view, mode: "clear", frame: probedFrame, token: ticket.job.uuidString) { _ in } }
        }
        probedFrame = nil
        inspectedFrameURL = nil
        inspectedView = nil
        inspectedSource = nil
        attestedDirect = false
    }

    func releaseAuthority() {
        probedFrame = nil
        inspectedFrameURL = nil
        inspectedView = nil
        inspectedSource = nil
        attestedDirect = false
        presentation.releaseSourceWatch(for: workspace.id)
    }

    func discover(ticket: CCCLBLifecycle.Ticket, authority: @escaping () -> Bool,
                  completion: @escaping (Result<CCCLBSourceList, CCCLBStop>) -> Void) {
        if let row = savedDirect, let kind = row.directKind, authority() {
            let candidate = CCCLBCandidate(index: 0, previous: previousURL.utf8.elementsEqual(row.url.rawValue.utf8), kind: kind,
                                           duration: 0, width: 0, height: 0, evidence: "direct")
            completion(.success(.init(rows: [candidate])))
            return
        }
        awaitReadiness(ticket: ticket, attempts: 5, authority: authority) { [weak self] result in
            guard let self else { return }
            let source: PersonalToolsWorkspace.Source
            switch result {
            case .failure(let reason): completion(.failure(reason)); return
            case .success(let found): source = found
            }
            // Native media documents can be presented without an inspectable
            // page DOM. The committed response itself is evidence for this URL.
            if let kind = self.directKind(source), let view = self.mountedView(source.tabID) {
                self.inspectedView = view
                self.inspectedSource = source
                self.attestedDirect = true
                Diagnostics.shared.recordMediaCounts(["direct": 1])
                Diagnostics.shared.count(.ccclbDiscoverySuccess)
                let row = CCCLBCandidate(index: 0, previous: self.previousURL.utf8.elementsEqual(source.pageURL.rawValue.utf8), kind: kind, duration: 0, width: 0, height: 0, evidence: "direct")
                completion(.success(.init(rows: [row])))
                return
            }
            self.read(ticket: ticket, source: source, selection: -1, authority: authority) { result in
                if case .failure(.staleSource) = result { completion(.failure(.staleSource)); return }
                let primary = try? result.get().0
                // Keep both token-bound snapshots even when the top document
                // already has a strong match (e.g. a teaser).
                guard let view = self.inspectedView, let frame = self.mediaFrame(source.tabID, view) else {
                    completion(result.flatMap { self.discoveryList($0.0) })
                    return
                }
                self.probedFrame = frame
                self.read(ticket: ticket, source: source, selection: -1, frame: frame, authority: authority) { [weak view] embedded in
                    guard let view else { completion(.failure(.staleSource)); return }
                    if case .failure(.staleSource) = embedded { completion(.failure(.staleSource)); return }
                    if let response = try? embedded.get().0, let rows = response.rows, !rows.isEmpty {
                        self.inspectedFrameURL = ExactResourceURL(response.href)
                        let top = primary?.rows ?? []
                        let child = rows.map { row -> CCCLBCandidate in
                            var result = row
                            result.index += 16
                            return result
                        }
                        guard top.count <= 16, child.count <= 16 else { completion(.failure(.worker)); return }
                        completion(.success(.init(rows: (child + top).sorted { $0.playing == true && $1.playing != true })))
                    } else {
                        MediaDiscovery.read(in: view, mode: "clear", frame: frame, token: ticket.job.uuidString) { _ in }
                        self.probedFrame = nil
                        completion(result.flatMap { self.discoveryList($0.0) })
                    }
                }
            }
        }
    }

    private func discoveryList(_ response: Response) -> Result<CCCLBSourceList, CCCLBStop> {
        Diagnostics.shared.recordMediaCounts(response.counts)
        if response.status == "pending" {
            Diagnostics.shared.count(.ccclbDiscoveryPending)
            return .failure(.sourcePending)
        }
        guard let rows = response.rows, rows.count <= 16, rows.contains(where: \.available) else {
            Diagnostics.shared.count(.ccclbDiscoveryEmpty)
            return .failure(.unsupported)
        }
        Diagnostics.shared.count(.ccclbDiscoverySuccess)
        return .success(.init(rows: rows))
    }

    // Retrieve only the selected display value. This never authorizes a
    // capture and never enters candidate telemetry or persisted reports.
    func displayLocator(_ ticket: CCCLBLifecycle.Ticket, row: CCCLBCandidate, show: @escaping (String) -> Void) {
        if let savedDirect { show(savedDirect.url.rawValue); return }
        guard let view = inspectedView, let source = inspectedSource, let current = currentSource(),
              source.matches(current), ticket.workspace == workspace.id else { return }
        if attestedDirect { show(source.pageURL.rawValue); return }
        MediaDiscovery.read(in: view, mode: "locator", frame: row.embedded ? probedFrame : nil,
                            token: ticket.job.uuidString, selection: row.index % 16) { [weak self, weak view] result in
            guard let self, let view, self.inspectedView === view, let current = self.currentSource(),
                  source.matches(current), case .success(let value) = result,
                  let raw = value as? String, MediaDiscovery.httpURL(raw) != nil else { return }
            show(raw)
        }
    }

    func confirm(ticket: CCCLBLifecycle.Ticket, candidate: CCCLBCandidate, preset: CCCLBPreset,
                 authority: @escaping () -> Bool,
                 completion: @escaping (Result<CCCLBInput, CCCLBStop>) -> Void) {
        if let row = savedDirect, let kind = row.directKind, candidate.kind == kind, authority() {
            guard MediaDiscovery.httpURL(row.url.rawValue) != nil,
                  !blockedPatterns().contains(where: { !$0.isEmpty && row.url.rawValue.localizedCaseInsensitiveContains($0) })
            else { completion(.failure(.unsupported)); return }
            completion(.success(.init(ticket: ticket, sourcePage: row.url, sourceTab: nil, preset: preset,
                                      mediaURL: row.url.rawValue, kind: kind, allowsSavingPage: true)))
            return
        }
        guard let inspectedSource else { completion(.failure(.staleSource)); return }
        if attestedDirect {
            guard authority() else { return }
            guard ticket.workspace == workspace.id, presentation.workspace?.id == workspace.id,
                  let current = currentSource(), inspectedSource.matches(current),
                  let view = mountedView(current.tabID), inspectedView === view,
                  candidate.index == 0, directKind(current) == candidate.kind else {
                Diagnostics.shared.count(.ccclbSourceStale)
                completion(.failure(.staleSource))
                return
            }
            completion(.success(.init(ticket: ticket, sourcePage: current.pageURL, sourceTab: current.tabID,
                                      preset: preset, mediaURL: current.pageURL.rawValue, kind: candidate.kind,
                                      allowsSavingPage: true, playbackDocument: current.pageURL.rawValue)))
            return
        }
        read(ticket: ticket, source: inspectedSource, selection: candidate.index % 16, frame: candidate.embedded ? probedFrame : nil, authority: authority) { result in
            completion(result.flatMap { response, source in
                guard let raw = response.url, MediaDiscovery.httpURL(raw) != nil,
                      let kind = response.kind, kind == candidate.kind else { return .failure(.staleSource) }
                return .success(.init(ticket: ticket, sourcePage: source.pageURL, sourceTab: source.tabID,
                                      preset: preset, mediaURL: raw, kind: kind,
                                      allowsSavingPage: true, playbackDocument: response.documentURL))
            })
        }
    }

    private func directKind(_ source: PersonalToolsWorkspace.Source) -> String? {
        let raw = source.pageURL.rawValue
        let lower = raw.lowercased()
        guard let mime = source.directMediaType, MediaDiscovery.httpURL(raw) != nil,
              !blockedPatterns().contains(where: { !$0.isEmpty && lower.contains($0.lowercased()) }) else { return nil }
        return mime == "video/mp4" ? "MP4" : "HLS"
    }

    private func awaitReadiness(ticket: CCCLBLifecycle.Ticket, attempts: Int, authority: @escaping () -> Bool,
                                completion: @escaping (Result<PersonalToolsWorkspace.Source, CCCLBStop>) -> Void) {
        guard authority() else { return }
        guard ticket.workspace == workspace.id, presentation.workspace?.id == workspace.id else {
            Diagnostics.shared.count(.ccclbSourceStale)
            completion(.failure(.staleSource))
            return
        }
        switch workspace.resolve(against: currentSource()) {
        case .ready(let source):
            readinessRetry = nil
            Diagnostics.shared.quantity(.ccclbReadiness, PersonalToolsWorkspace.Readiness.ready.rawValue)
            completion(.success(source))
        case .stale:
            Diagnostics.shared.count(.ccclbSourceStale)
            completion(.failure(.staleSource))
        case .pending(let reason):
            guard attempts > 0, reason == .navigation || reason == .projection else {
                readinessRetry = nil
                Diagnostics.shared.quantity(.ccclbReadiness, reason.rawValue)
                switch reason {
                case .httpFailure: completion(.failure(.sourceHTTPFailure))
                case .unmounted: completion(.failure(.sourceUnanchored))
                default: completion(.failure(.sourcePending))
                }
                return
            }
            let retry = DispatchWorkItem { [weak self] in
                self?.awaitReadiness(ticket: ticket, attempts: attempts - 1, authority: authority, completion: completion)
            }
            readinessRetry = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: retry)
        }
    }

    private func read(ticket: CCCLBLifecycle.Ticket, source: PersonalToolsWorkspace.Source, selection: Int,
                      frame: WKFrameInfo? = nil, authority: @escaping () -> Bool,
                      completion: @escaping (Result<(Response, PersonalToolsWorkspace.Source), CCCLBStop>) -> Void) {
        guard authority() else { return }
        guard presentation.workspace?.id == workspace.id,
              let current = currentSource(), source.matches(current),
              let view = mountedView(source.tabID), selection == -1 || inspectedView === view else {
            Diagnostics.shared.count(.ccclbSourceStale)
            completion(.failure(.staleSource))
            return
        }
        if selection == -1 {
            inspectedView = view
            inspectedSource = source
        }
        MediaDiscovery.read(in: view, mode: selection == -1 ? "capture" : "confirm",
                            directType: frame == nil ? source.directMediaType : nil, frame: frame,
                            token: ticket.job.uuidString, selection: selection, blockedPatterns: blockedPatterns(),
                            activeScan: activeScan, previousURL: previousURL, allowReuse: !forceRefresh) { [weak self, weak view] result in
            guard let self, authority() else { return }
            guard let view, self.mountedView(source.tabID) === view,
                  self.presentation.workspace?.id == self.workspace.id,
                  let current = self.currentSource(), source.matches(current) else {
                Diagnostics.shared.count(.ccclbSourceStale)
                completion(.failure(.staleSource))
                return
            }
            guard case .success(let value) = result else {
                Diagnostics.shared.count(.ccclbDiscoveryError)
                completion(.failure(.worker))
                return
            }
            if value is NSNull {
                Diagnostics.shared.count(.ccclbSourceStale)
                completion(.failure(frame != nil && selection == -1 ? .unsupported : .staleSource))
                return
            }
            guard let dictionary = value as? [String: Any],
                  JSONSerialization.isValidJSONObject(dictionary),
                  let data = try? JSONSerialization.data(withJSONObject: dictionary), data.count <= 16_384,
                  let response = try? JSONDecoder().decode(Response.self, from: data) else {
                Diagnostics.shared.count(.ccclbDiscoveryError)
                completion(.failure(.worker))
                return
            }
            let expected = frame == nil ? source.pageURL : self.inspectedFrameURL
            guard MediaDiscovery.httpURL(response.href) != nil,
                  expected == nil || ExactResourceURL(response.href) == expected else {
                Diagnostics.shared.count(.ccclbSourceStale)
                completion(.failure(.staleSource))
                return
            }
            if selection == -1 {
                if response.reused == true { self.observe?("reuse GetMedia") }
                let reportedActivation = response.activation ?? ""
                let activation = ["off", "played", "rejected", "requested", "skipped"].contains(reportedActivation)
                    ? reportedActivation : "unknown"
                self.observe?("scan frame=\(frame != nil) rows=\(response.rows?.count ?? 0) activation=\(activation)")
            }
            completion(.success((response, current)))
        }
    }
}
