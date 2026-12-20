import Foundation
import Security

enum AIProvider: String, CaseIterable, Identifiable {
    case openrouter = "openrouter"
    case googleAIStudio = "google_ai_studio"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openrouter: return "OpenRouter"
        case .googleAIStudio: return "Google AI Studio"
        }
    }

    var placeholder: String {
        switch self {
        case .openrouter: return "sk-or-v1-..."
        case .googleAIStudio: return "AIza..."
        }
    }
}

final class KeychainStore {
    static let shared = KeychainStore()
    private let service = "local.minibrowser.cc.ai"
    private init() {}

    func saveKey(_ key: String, for provider: AIProvider) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            deleteKey(for: provider)
            return
        }
        guard let data = trimmed.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(attrs as CFDictionary, nil)
        if status != errSecSuccess {
            print("[KeychainStore] SecItemAdd failed: \(status)")
        }
    }

    func getKey(for provider: AIProvider) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func deleteKey(for provider: AIProvider) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue
        ]
        SecItemDelete(query as CFDictionary)
    }

    func activeProviders() -> [String] {
        AIProvider.allCases.compactMap { provider in
            guard let k = getKey(for: provider), !k.isEmpty else { return nil }
            return provider.rawValue
        }
    }
}
