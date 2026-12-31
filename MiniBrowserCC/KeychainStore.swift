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
    private let service = "local.minibrowser.cc.lab777.ai"
    private init() {}

    static func updateOrAdd(update: () -> OSStatus, add: () -> OSStatus) -> OSStatus {
        let status = update()
        guard status == errSecItemNotFound else { return status }
        let added = add()
        return added == errSecDuplicateItem ? update() : added
    }

    func saveKey(_ key: String, for provider: AIProvider) -> OSStatus {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return errSecParam }
        let query = itemQuery(for: provider)
        let data = Data(trimmed.utf8)
        return Self.updateOrAdd {
            SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        } add: {
            var attrs = query
            attrs[kSecValueData as String] = data
            attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            return SecItemAdd(attrs as CFDictionary, nil)
        }
    }

    private func itemQuery(for provider: AIProvider) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue
        ]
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

    func deleteKey(for provider: AIProvider) -> OSStatus {
        let status = SecItemDelete(itemQuery(for: provider) as CFDictionary)
        return status == errSecItemNotFound ? errSecSuccess : status
    }

    func activeProviders() -> [String] {
        AIProvider.allCases.compactMap { provider in
            guard let k = getKey(for: provider), !k.isEmpty else { return nil }
            return provider.rawValue
        }
    }
}
