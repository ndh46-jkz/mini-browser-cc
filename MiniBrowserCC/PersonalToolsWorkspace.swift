import Foundation
#if canImport(Combine)
import Combine
#endif

struct PersonalToolsWorkspace: Identifiable {
    struct DocumentIdentity: Equatable {
        let webPageEpoch: UUID
        let exactLocationRevision: UUID?
        let webLocationRevision: UUID?
        let selectionRevision: UUID?
        let directMediaType: String?
    }

    struct Source: Equatable {
        let tabID: TabID
        let pageURL: ExactResourceURL
        let document: DocumentIdentity?
    }

    let id = UUID()
    let source: Source?

    // Re-read the currently presented source on demand. Matching the captured
    // value is a freshness check. WebKit access still requires the caller's own authorization.
    func validatedSource(against current: Source?) -> Source? {
        guard let source, source.document != nil, source == current else { return nil }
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
        if source?.document == nil { stopSourceWatch?() }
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
                             selectionRevision: UUID? = nil, directMediaType: String? = nil) -> PersonalToolsWorkspace.Source? {
        guard presentedTabID == tabID, !pendingDeletedIDs.contains(tabID),
              let tab = presentedTab, !tab.isHome else { return nil }
        let pageURL = livePageURL.map(ExactResourceURL.init) ?? tab.exactResourceURL
        let document = documentEpoch.flatMap { epoch -> PersonalToolsWorkspace.DocumentIdentity? in
            // A mismatch means the session projection has yet to catch up with WebKit.
            guard livePageURL != nil, pageURL == tab.exactResourceURL else { return nil }
            return .init(webPageEpoch: epoch, exactLocationRevision: exactLocationRevision(for: tabID),
                         webLocationRevision: webLocationRevision, selectionRevision: selectionRevision,
                         directMediaType: directMediaType)
        }
        return .init(tabID: tabID, pageURL: pageURL, document: document)
    }
}
