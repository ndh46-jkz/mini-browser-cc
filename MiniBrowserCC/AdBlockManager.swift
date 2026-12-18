import Foundation
import WebKit

final class AdBlockManager {
    static let shared = AdBlockManager()
    private init() {}

    func apply(mode: AdBlockMode, to controller: WKUserContentController, completion: @escaping () -> Void) {
        controller.removeAllContentRuleLists()
        guard mode != .off else {
            completion()
            return
        }

        let files: [String] = (mode == .heavy) ? ["heavy", "extra"] : ["light", "extra"]
        let group = DispatchGroup()

        for name in files {
            guard let url = Bundle.main.url(forResource: name, withExtension: "txt"),
                  let json = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let identifier = "cc_adblock_\(name)"
            group.enter()
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: json
            ) { ruleList, _ in
                if let ruleList = ruleList {
                    DispatchQueue.main.async {
                        controller.add(ruleList)
                    }
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            completion()
        }
    }
}
