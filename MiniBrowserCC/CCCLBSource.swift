import Foundation
import WebKit

struct CCCLBCandidate: Decodable, Identifiable {
    let index: Int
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
    let sourceTab: TabID
    let preset: CCCLBPreset
    let mediaURL: String
    let kind: String
    let allowsSavingPage: Bool
}

@MainActor
final class CCCLBSourceReader {
    private struct Response: Decodable {
        let href: String
        let status: String?
        let rows: [CCCLBCandidate]?
        let url: String?
        let kind: String?
    }

    private let workspace: PersonalToolsWorkspace
    private let presentation: PersonalToolsPresentation
    private let currentSource: () -> PersonalToolsWorkspace.Source?
    private let blockedPatterns: () -> [String]
    private let mountedView: (TabID) -> WKWebView?
    private weak var inspectedView: WKWebView?

    init(workspace: PersonalToolsWorkspace, presentation: PersonalToolsPresentation,
         currentSource: @escaping () -> PersonalToolsWorkspace.Source?,
         blockedPatterns: @escaping () -> [String],
         mountedView: @escaping (TabID) -> WKWebView?) {
        self.workspace = workspace
        self.presentation = presentation
        self.currentSource = currentSource
        self.blockedPatterns = blockedPatterns
        self.mountedView = mountedView
    }

    func discardDiscovery(ticket: CCCLBLifecycle.Ticket) {
        if let view = inspectedView {
            MediaDiscovery.read(in: view, mode: "clear", token: ticket.job.uuidString) { _ in }
        }
        inspectedView = nil
    }

    func releaseAuthority() {
        inspectedView = nil
        presentation.releaseSourceWatch(for: workspace.id)
    }

    func discover(ticket: CCCLBLifecycle.Ticket, authority: @escaping () -> Bool,
                  completion: @escaping (Result<CCCLBSourceList, CCCLBStop>) -> Void) {
        read(ticket: ticket, selection: -1, authority: authority) { result in
            completion(result.flatMap { response, _ in
                if response.status == "pending" { return .failure(.sourcePending) }
                guard let rows = response.rows, rows.count <= 16, rows.contains(where: \.available) else {
                    return .failure(.unsupported)
                }
                return .success(.init(rows: rows))
            })
        }
    }

    func confirm(ticket: CCCLBLifecycle.Ticket, candidate: CCCLBCandidate, preset: CCCLBPreset,
                 authority: @escaping () -> Bool,
                 completion: @escaping (Result<CCCLBInput, CCCLBStop>) -> Void) {
        read(ticket: ticket, selection: candidate.index, authority: authority) { result in
            completion(result.flatMap { response, source in
                guard let raw = response.url, MediaDiscovery.httpURL(raw) != nil,
                      let kind = response.kind, kind == candidate.kind else { return .failure(.staleSource) }
                // A directly opened locator can carry an opaque signature in
                // its path. Only a distinct source page is durable provenance.
                let isMediaPage = source.document?.directMediaType != nil || candidate.evidence == "direct" ||
                    ExactResourceURL(raw) == source.pageURL
                return .success(.init(ticket: ticket, sourcePage: source.pageURL, sourceTab: source.tabID,
                                      preset: preset, mediaURL: raw, kind: kind,
                                      allowsSavingPage: !isMediaPage))
            })
        }
    }

    private func read(ticket: CCCLBLifecycle.Ticket, selection: Int, authority: @escaping () -> Bool,
                      completion: @escaping (Result<(Response, PersonalToolsWorkspace.Source), CCCLBStop>) -> Void) {
        guard ticket.workspace == workspace.id, presentation.workspace?.id == workspace.id, authority() else {
            completion(.failure(.staleSource))
            return
        }
        let current = currentSource()
        if selection == -1, let original = workspace.source, original.document == nil,
           current?.tabID == original.tabID, current?.pageURL == original.pageURL {
            completion(.failure(.sourcePending))
            return
        }
        guard let source = presentation.validatedSource(for: workspace.id, against: current),
              let view = mountedView(source.tabID), selection == -1 || inspectedView === view else {
            completion(.failure(.staleSource))
            return
        }
        if selection == -1 { inspectedView = view }
        MediaDiscovery.read(in: view, mode: selection == -1 ? "capture" : "confirm",
                            directType: source.document?.directMediaType,
                            token: ticket.job.uuidString, selection: selection, blockedPatterns: blockedPatterns()) { [weak self, weak view] result in
            guard let self, authority() else { return }
            guard let view, self.mountedView(source.tabID) === view,
                  self.presentation.validatedSource(for: self.workspace.id, against: self.currentSource()) == source else {
                completion(.failure(.staleSource))
                return
            }
            guard case .success(let value) = result else {
                completion(.failure(.worker))
                return
            }
            guard let dictionary = value as? [String: Any],
                  JSONSerialization.isValidJSONObject(dictionary),
                  let data = try? JSONSerialization.data(withJSONObject: dictionary), data.count <= 16_384,
                  let response = try? JSONDecoder().decode(Response.self, from: data),
                  ExactResourceURL(response.href) == source.pageURL else {
                completion(.failure(.staleSource))
                return
            }
            completion(.success((response, source)))
        }
    }
}
