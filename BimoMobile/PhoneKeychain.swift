import Foundation
import LocalAuthentication
import Security

/// The Mac this iPhone is paired with, including the key. Stays on this device: not in backups, not in iCloud.
enum PhoneKeychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "dev.desktopbuddy.BimoMobile",
        kSecAttrAccount as String: "pairing",
    ]

    static func read() -> RemotePairing? {
        var item: CFTypeRef?
        let search = query.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(RemotePairing.self, from: data)
    }

    static func save(_ pairing: RemotePairing?) -> Bool {
        guard let pairing else {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        guard let data = try? JSONEncoder().encode(pairing) else { return false }
        let values: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound { return SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil) == errSecSuccess }
        return status == errSecSuccess
    }
}

enum Owner {
    /// Face ID, or the passcode when Face ID does not work. Returns why not, or nil when it is the owner.
    static func confirm(_ reason: String) async -> String? {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return "Set a passcode on this iPhone to approve risky actions here, or answer on the Mac."
        }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) ? nil : "Not confirmed."
        } catch {
            return "Not confirmed, so nothing was approved."
        }
    }
}
