import Foundation
#if canImport(Combine)
import Combine
#endif

// Seed the watch from the URL we actually read. A delayed KVO notification
// for that same URL is not a new location. Subsequent changes, including
// A → B → A, still revoke the previous revision.
struct ToolSourceLocation {
    private var url: ExactResourceURL?
    private(set) var revision = UUID()

    init(_ url: URL?) { self.url = url.map { ExactResourceURL($0.absoluteString) } }

    mutating func observe(_ newURL: URL?) {
        let next = newURL.map { ExactResourceURL($0.absoluteString) }
        guard url != next else { return }
        url = next
        revision = UUID()
    }
}

struct PersonalToolsWorkspace: Identifiable {
    struct DocumentIdentity: Equatable {
        let webPageEpoch: UUID
        let exactLocationRevision: UUID?
        let projectionWasCurrent: Bool
        let webLocationRevision: UUID?
        let selectionRevision: UUID?

        func canResolve(to current: Self) -> Bool {
            webPageEpoch == current.webPageEpoch &&
                webLocationRevision == current.webLocationRevision &&
                selectionRevision == current.selectionRevision &&
                (!projectionWasCurrent || exactLocationRevision == current.exactLocationRevision)
        }
    }

    enum Readiness: UInt64 {
        case ready, unmounted, navigation, projection, httpFailure
    }

    struct Source: Equatable {
        let tabID: TabID
        let pageURL: ExactResourceURL
        let identity: DocumentIdentity?
        let readiness: Readiness
        let directMediaType: String?

        var document: DocumentIdentity? { readiness == .ready ? identity : nil }

        func matches(_ other: Self?) -> Bool {
            guard let other else { return false }
            return tabID == other.tabID && pageURL == other.pageURL && document != nil && document == other.document
        }
    }

    enum Resolution {
        case ready(Source), pending(Readiness), stale
    }

    let id = UUID()
    let source: Source?

    func resolve(against current: Source?) -> Resolution {
        guard let source, let current, source.tabID == current.tabID, source.pageURL == current.pageURL else {
            return source?.identity == nil && current == nil ? .pending(.unmounted) : .stale
        }
        guard let original = source.identity else { return .pending(.unmounted) }
        guard let next = current.identity, original.canResolve(to: next) else { return .stale }
        if let document = source.document, document != next { return .stale }
        return current.document != nil ? .ready(current) : .pending(current.readiness)
    }

    func validatedSource(against current: Source?) -> Source? {
        guard case .ready(let source) = resolve(against: current) else { return nil }
        return source
    }
}

final class PersonalToolsPresentation: ObservableObject {
    @Published var workspace: PersonalToolsWorkspace? {
        didSet { if workspace == nil { releaseSourceWatch() } }
    }
    private var stopSourceWatch: (() -> Void)?

    deinit { stopSourceWatch?() }

    var isPresented: Bool { workspace != nil }

    func open(source: PersonalToolsWorkspace.Source?, stopSourceWatch: (() -> Void)? = nil) {
        guard !isPresented else { stopSourceWatch?(); return }
        if source?.identity == nil { stopSourceWatch?() }
        else { self.stopSourceWatch = stopSourceWatch }
        workspace = PersonalToolsWorkspace(source: source)
    }

    func releaseSourceWatch(for workspaceID: UUID) {
        guard workspace?.id == workspaceID else { return }
        releaseSourceWatch()
    }

    private func releaseSourceWatch() {
        stopSourceWatch?()
        stopSourceWatch = nil
    }

    func validatedSource(for workspaceID: UUID,
                         against current: @autoclosure () -> PersonalToolsWorkspace.Source?) -> PersonalToolsWorkspace.Source? {
        guard let workspace, workspace.id == workspaceID else { return nil }
        return workspace.validatedSource(against: current())
    }
}

extension BrowserStore {
    func personalToolsSource(tabID: TabID, livePageURL: String?,
                             documentEpoch: UUID?, webLocationRevision: UUID? = nil,
                             selectionRevision: UUID? = nil, directMediaType: String? = nil,
                             webReadiness: PersonalToolsWorkspace.Readiness = .ready) -> PersonalToolsWorkspace.Source? {
        guard presentedTabID == tabID, !pendingDeletedIDs.contains(tabID),
              let tab = presentedTab, !tab.isHome else { return nil }
        let pageURL = livePageURL.map(ExactResourceURL.init) ?? tab.exactResourceURL
        let projected = pageURL == tab.exactResourceURL
        let identity = documentEpoch.flatMap { epoch -> PersonalToolsWorkspace.DocumentIdentity? in
            guard livePageURL != nil else { return nil }
            return .init(webPageEpoch: epoch,
                         exactLocationRevision: projected ? exactLocationRevision(for: tabID) : nil,
                         projectionWasCurrent: projected,
                         webLocationRevision: webLocationRevision, selectionRevision: selectionRevision)
        }
        let readiness: PersonalToolsWorkspace.Readiness = identity == nil ? .unmounted :
            webReadiness != .ready ? webReadiness : projected ? .ready : .projection
        return .init(tabID: tabID, pageURL: pageURL, identity: identity, readiness: readiness,
                     directMediaType: directMediaType)
    }
}
