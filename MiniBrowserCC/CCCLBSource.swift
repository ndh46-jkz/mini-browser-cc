import Foundation
import WebKit

struct CCCLBCandidate: Decodable, Identifiable {
    let index: Int
    let kind: String
    let duration: Double
    let width: Int
    let height: Int

    var id: Int { index }
    var available: Bool { kind == "MP4" || kind == "HLS" }
}

struct CCCLBSourceList {
    let rows: [CCCLBCandidate]
    let hasFrames: Bool
}

struct CCCLBInput {
    let ticket: CCCLBLifecycle.Ticket
    let sourcePage: ExactResourceURL
    let sourceTab: TabID
    let document: PersonalToolsWorkspace.DocumentIdentity
    let preset: CCCLBPreset
    let mediaURL: String
    let kind: String
}

@MainActor
final class CCCLBSourceReader {
    private struct Response: Decodable {
        let href: String
        let tooMany: Bool?
        let rows: [CCCLBCandidate]?
        let hasFrames: Bool?
        let url: String?
        let kind: String?
    }

    private static let world = WKContentWorld.world(name: "MiniCC.CCCLB.Source")
    private let workspace: PersonalToolsWorkspace
    private let presentation: PersonalToolsPresentation
    private let currentSource: () -> PersonalToolsWorkspace.Source?
    private let mountedView: (TabID) -> WKWebView?
    private weak var inspectedView: WKWebView?

    init(workspace: PersonalToolsWorkspace, presentation: PersonalToolsPresentation,
         currentSource: @escaping () -> PersonalToolsWorkspace.Source?,
         mountedView: @escaping (TabID) -> WKWebView?) {
        self.workspace = workspace
        self.presentation = presentation
        self.currentSource = currentSource
        self.mountedView = mountedView
    }

    func releaseAuthority() {
        inspectedView = nil
        presentation.releaseSourceWatch(for: workspace.id)
    }

    func discover(ticket: CCCLBLifecycle.Ticket, authority: @escaping () -> Bool,
                  completion: @escaping (Result<CCCLBSourceList, CCCLBStop>) -> Void) {
        read(ticket: ticket, selection: -1, authority: authority) { result in
            completion(result.flatMap { response, _ in
                if response.tooMany == true { return .failure(.tooMany) }
                guard let rows = response.rows, rows.count <= 16, rows.contains(where: \.available) else {
                    return .failure(.unsupported)
                }
                return .success(.init(rows: rows, hasFrames: response.hasFrames == true))
            })
        }
    }

    func confirm(ticket: CCCLBLifecycle.Ticket, candidate: CCCLBCandidate, preset: CCCLBPreset,
                 authority: @escaping () -> Bool,
                 completion: @escaping (Result<CCCLBInput, CCCLBStop>) -> Void) {
        read(ticket: ticket, selection: candidate.index, authority: authority) { result in
            completion(result.flatMap { response, source in
                guard let document = source.document, let raw = response.url, raw.utf8.count <= 4096,
                      let parts = URLComponents(string: raw), let scheme = parts.scheme,
                      ["https", "http"].contains(scheme), parts.host?.isEmpty == false,
                      parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
                      let kind = response.kind, kind == candidate.kind else { return .failure(.staleSource) }
                return .success(.init(ticket: ticket, sourcePage: source.pageURL, sourceTab: source.tabID,
                                      document: document, preset: preset, mediaURL: raw, kind: kind))
            })
        }
    }

    private func read(ticket: CCCLBLifecycle.Ticket, selection: Int, authority: @escaping () -> Bool,
                      completion: @escaping (Result<(Response, PersonalToolsWorkspace.Source), CCCLBStop>) -> Void) {
        guard ticket.workspace == workspace.id, authority(),
              let source = presentation.validatedSource(for: workspace.id, against: currentSource()),
              let view = mountedView(source.tabID), selection == -1 || inspectedView === view else {
            completion(.failure(.staleSource))
            return
        }
        guard let scriptURL = Bundle.main.url(forResource: "CCCLBDiscovery", withExtension: "js"),
              let script = try? String(contentsOf: scriptURL, encoding: .utf8) else {
            completion(.failure(.worker))
            return
        }
        if selection == -1 { inspectedView = view }
        view.callAsyncJavaScript(script, arguments: ["token": ticket.job.uuidString, "selection": selection],
                                 in: nil, in: Self.world,
                                 completionHandler: { [weak self, weak view] (result: Result<Any, Error>) in
            guard let self, authority() else { return }
            guard let view, self.mountedView(source.tabID) === view,
                  self.presentation.validatedSource(for: self.workspace.id, against: self.currentSource()) == source,
                  case .success(let value) = result,
                  let dictionary = value as? [String: Any],
                  JSONSerialization.isValidJSONObject(dictionary),
                  let data = try? JSONSerialization.data(withJSONObject: dictionary), data.count <= 16_384,
                  let response = try? JSONDecoder().decode(Response.self, from: data),
                  ExactResourceURL(response.href) == source.pageURL else {
                completion(.failure(.staleSource))
                return
            }
            if selection != -1 { self.inspectedView = nil }
            completion(.success((response, source)))
        })
    }
}
