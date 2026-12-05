import Foundation
import Security

/// the person's own openai api key for read aloud, kept in the keychain on this device only.
@MainActor
enum SpeechKeyStore {

    static let productionOpenAIService = OrbitRuntimeScope.productionBundleIdentifier + ".voices.openai"

    /// same scoping as the assist key: only the installed browser reaches the real key.
    static let openAIService: String = {
        switch OrbitRuntimeScope.current {
        case .production: return productionOpenAIService
        case .development: return productionOpenAIService + ".development"
        case .test: return productionOpenAIService + ".test"
        }
    }()

    private static let openAIAccount = "api-key"

    static var openAIKey: String? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let string = String(data: data, encoding: .utf8),
              !string.isEmpty
        else { return nil }
        return string
    }

    static var hasOpenAIKey: Bool { openAIKey != nil }

    /// an empty or whitespace-only value removes the key.
    static func setOpenAIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            removeOpenAIKey()
            return
        }
        let data = Data(trimmed.utf8)
        let query = baseQuery()
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            insert[kSecAttrSynchronizable as String] = false
            SecItemAdd(insert as CFDictionary, nil)
        }
    }

    static func removeOpenAIKey() {
        SecItemDelete(baseQuery() as CFDictionary)
    }

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: openAIService,
            kSecAttrAccount as String: openAIAccount,
            kSecAttrSynchronizable as String: false,
        ]
    }
}
