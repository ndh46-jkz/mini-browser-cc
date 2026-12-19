import Foundation
import WebKit

final class AdBlockManager {
    static let shared = AdBlockManager()
    private init() {}

    /// Cache trên RAM để đổi/mở tab mới dùng ngay (0ms), không đọc lại & compile lại file JSON lớn.
    private var memoryCache: [String: WKContentRuleList] = [:]
    private let cacheVersion = "v023"
    private var applyTokens: [ObjectIdentifier: Int] = [:]

    func fileNames(for mode: AdBlockMode) -> [String] {
        switch mode {
        case .off: return []
        case .light: return ["light", "extra"]
        case .medium: return ["medium", "extra"]
        case .heavy: return ["heavy", "extra"]
        }
    }

    func apply(mode: AdBlockMode, to controller: WKUserContentController, completion: @escaping () -> Void) {
        DispatchQueue.main.async {
            let key = ObjectIdentifier(controller)
            let token = (self.applyTokens[key] ?? 0) + 1
            self.applyTokens[key] = token

            let files = self.fileNames(for: mode)
            guard !files.isEmpty else {
                controller.removeAllContentRuleLists()
                completion()
                return
            }

            let group = DispatchGroup()
            var loaded: [(Int, WKContentRuleList)] = []
            let lock = NSLock()

            for (index, name) in files.enumerated() {
                let identifier = "cc_adblock_\(self.cacheVersion)_\(name)"
                if let cached = self.memoryCache[identifier] {
                    lock.lock()
                    loaded.append((index, cached))
                    lock.unlock()
                    continue
                }

                group.enter()
                WKContentRuleListStore.default().lookUpContentRuleList(forIdentifier: identifier) { [weak self] existing, _ in
                    if let existing = existing {
                        DispatchQueue.main.async {
                            self?.memoryCache[identifier] = existing
                        }
                        lock.lock()
                        loaded.append((index, existing))
                        lock.unlock()
                        group.leave()
                        return
                    }

                    guard let url = Bundle.main.url(forResource: name, withExtension: "txt"),
                          let json = try? String(contentsOf: url, encoding: .utf8) else {
                        group.leave()
                        return
                    }

                    WKContentRuleListStore.default().compileContentRuleList(
                        forIdentifier: identifier,
                        encodedContentRuleList: json
                    ) { [weak self] ruleList, _ in
                        if let ruleList = ruleList {
                            DispatchQueue.main.async {
                                self?.memoryCache[identifier] = ruleList
                            }
                            lock.lock()
                            loaded.append((index, ruleList))
                            lock.unlock()
                        }
                        group.leave()
                    }
                }
            }

            group.notify(queue: .main) {
                guard self.applyTokens[key] == token else { return }
                controller.removeAllContentRuleLists()
                let ordered = loaded.sorted { $0.0 < $1.0 }.map { $0.1 }
                for ruleList in ordered {
                    controller.add(ruleList)
                }
                completion()
            }
        }
    }
}