import Foundation
import CryptoKit
import WebKit

final class AdBlockManager {
    static let shared = AdBlockManager()
    private init() {}

    private final class ApplyState: NSObject {
        var request = UUID()
        var installed: [WKContentRuleList] = []
    }

    // Main-queue state. Controllers are weak keys so eviction releases their request state.
    private let states = NSMapTable<WKUserContentController, ApplyState>.weakToStrongObjects()
    private var memoryCache: [String: WKContentRuleList] = [:]
    private var pending: [String: [(WKContentRuleList?) -> Void]] = [:]
    private let resourceQueue = DispatchQueue(label: "minicc.adblock.resources", qos: .userInitiated)

    func fileNames(for mode: AdBlockMode) -> [String] {
        switch mode {
        case .off: return []
        case .light: return ["light", "extra"]
        case .medium: return ["medium", "extra"]
        case .heavy: return ["heavy", "extra"]
        }
    }

    func apply(mode: AdBlockMode, to controller: WKUserContentController, metric: Diagnostics.Timing?, completion: @escaping (Bool) -> Void) {
        DispatchQueue.main.async { [weak controller] in
            guard let controller else { return }
            let state = self.states.object(forKey: controller) ?? ApplyState()
            self.states.setObject(state, forKey: controller)
            let request = UUID()
            state.request = request
            let files = self.fileNames(for: mode)
            let group = DispatchGroup()
            var loaded = [WKContentRuleList?](repeating: nil, count: files.count)
            for (index, name) in files.enumerated() {
                group.enter()
                self.load(name, metric: metric) { list in
                    loaded[index] = list
                    group.leave()
                }
            }
            group.notify(queue: .main) { [weak controller] in
                guard let controller, state.request == request else { return }
                let ordered = loaded.compactMap { $0 }
                // On failure keep the last complete set. A new controller retains the
                // existing fallback of applying any rules that were available.
                if ordered.count == files.count || state.installed.isEmpty {
                    let attachment = Diagnostics.shared.begin(in: metric)
                    defer { Diagnostics.shared.end(.adBlockAttach, attachment) }
                    controller.removeAllContentRuleLists()
                    for list in ordered { controller.add(list) }
                    state.installed = ordered
                }
                completion(ordered.count == files.count)
            }
        }
    }

    private func load(_ name: String, metric: Diagnostics.Timing?, completion: @escaping (WKContentRuleList?) -> Void) {
        if let cached = memoryCache[name] {
            Diagnostics.shared.count(.adBlockCacheHit)
            completion(cached)
            return
        }
        Diagnostics.shared.count(.adBlockCacheMiss)
        if pending[name] != nil { pending[name]?.append(completion); return }
        pending[name] = [completion]
        resourceQueue.async {
            guard let url = Bundle.main.url(forResource: name, withExtension: "txt"),
                  let data = try? Data(contentsOf: url), let json = String(data: data, encoding: .utf8) else {
                self.finish(name, list: nil)
                return
            }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let identifier = "cc_adblock_v1_\(name)_\(digest)"
            DispatchQueue.main.async {
                let defaultStore: WKContentRuleListStore? = WKContentRuleListStore.default()
                guard let store = defaultStore else {
                    self.finish(name, list: nil)
                    return
                }
                let lookup = Diagnostics.shared.begin(in: metric)
                store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in
                    Diagnostics.shared.end(.adBlockLookup, lookup)
                    if let list {
                        self.finish(name, list: list)
                    } else {
                        let compile = Diagnostics.shared.begin(in: metric)
                        store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { list, _ in
                            Diagnostics.shared.end(.adBlockCompile, compile)
                            self.finish(name, list: list)
                        }
                    }
                }
                if store == nil { self.finish(name, list: nil) }
            }
        }
    }

    private func finish(_ name: String, list: WKContentRuleList?) {
        DispatchQueue.main.async {
            if let list { self.memoryCache[name] = list }
            else { NSLog("MiniCC AdBlock could not load rule resource %@", name) }
            let completions = self.pending.removeValue(forKey: name) ?? []
            for completion in completions { completion(list) }
        }
    }
}
