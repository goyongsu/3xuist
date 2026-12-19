import Foundation
import Security
enum Secrets {
    private static let service = "ru.koensu.3xuist"
    static func get(_ key: String) -> String? {
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service, kSecAttrAccount as String:key, kSecReturnData as String:true, kSecMatchLimit as String:kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let d = item as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func store(_ value: String, key: String) throws {
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service, kSecAttrAccount as String:key]
        let changes: [String:Any] = [kSecValueData as String:Data(value.utf8)]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query; add[kSecValueData as String] = Data(value.utf8)
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AppError.message("Не удалось сохранить данные в Keychain (\(status)).") }
    }
    static func remove(_ key: String) {
        SecItemDelete([kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service, kSecAttrAccount as String:key] as CFDictionary)
    }
    static func sessionKey(_ id: UUID) -> String { "panel."+id.uuidString+".session" }
    static func key(_ profile: ServerProfile) -> String { "panel."+profile.id.uuidString+"."+profile.auth.rawValue }
}
