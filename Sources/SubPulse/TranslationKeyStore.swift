import Foundation
import Security

/// Local login keychain, scoped to SubPulse's single compatible-API configuration.
struct TranslationKeyStore {
    let read: () throws -> String?
    let write: (String) throws -> Void

    static func keychain(service: String) -> Self {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "translation-api-key"
        ]
        func check(_ status: OSStatus) throws {
            guard status == errSecSuccess else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
            }
        }
        return Self(read: {
            var lookup = query
            lookup[kSecReturnData as String] = true
            lookup[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(lookup as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            try check(status)
            guard let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return key
        }, write: { key in
            if key.isEmpty {
                let status = SecItemDelete(query as CFDictionary)
                if status != errSecItemNotFound { try check(status) }
                return
            }
            let data = Data(key.utf8)
            let value = [kSecValueData as String: data]
            let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
            if status == errSecItemNotFound {
                var item = query
                item[kSecValueData as String] = data
                try check(SecItemAdd(item as CFDictionary, nil))
            } else {
                try check(status)
            }
        })
    }

    static func appStore() -> Self {
        #if PIPELINE_TESTS
        // Test harnesses must never access the installed application's credentials.
        var value: String?
        return Self(read: { value }, write: { value = $0.isEmpty ? nil : $0 })
        #else
        return keychain(service: "com.subpulse.mac.translation")
        #endif
    }

    func restore(from defaults: UserDefaults) -> (key: String, warning: String?) {
        let legacy = defaults.string(forKey: "apiKey") ?? ""
        do {
            if !legacy.isEmpty {
                // Keep the only existing copy until the saved value can be read back.
                try write(legacy)
                guard try read() == legacy else { throw CocoaError(.fileReadCorruptFile) }
                defaults.removeObject(forKey: "apiKey")
                return (legacy, nil)
            }
            return (try read() ?? "", nil)
        } catch {
            return (legacy, legacy.isEmpty ? "无法读取钥匙串，请检查访问权限。"
                    : "API Key 未能迁移到钥匙串，已保留原配置，下次启动时重试。")
        }
    }
}
