import AppStoreTools
import Foundation
import Security

struct SavedSession: Codable, Sendable {
    let id: UUID
    let name: String
    let keyID: String
    let issuerID: String?
    let privateKeyPEM: String

    func makeProvider() throws -> AppStoreTokenProvider {
        let kind: AppStoreTokenProvider.Kind = issuerID.map { .team(issuerID: $0) } ?? .individual
        return try AppStoreTokenProvider(keyID: keyID, kind: kind, privateKeyPEM: privateKeyPEM)
    }
}

actor SessionKeychain {
    static let shared = SessionKeychain(service: Bundle.main.bundleIdentifier! + ".session")

    private let query: [String: Any]

    init(service: String) {
        query = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false
        ]
    }

    func save(_ session: SavedSession) throws {
        let saved = try load()
        guard !saved.contains(where: { $0.name.localizedCaseInsensitiveCompare(session.name) == .orderedSame }) else {
            throw AppStoreError.invalidInput
        }
        var item = query
        item[kSecAttrAccount as String] = session.id.uuidString
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String] = try JSONEncoder().encode(session)
        try check(SecItemAdd(item as CFDictionary, nil))
    }

    func load() throws -> [SavedSession] {
        var request = query
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try check(status)
        guard let records = result as? [[String: Any]] else { throw AppStoreError.invalidResponse }
        // Password items require a single-account lookup to return secret data.
        var sessions = [SavedSession]()
        for record in records {
            guard let account = record[kSecAttrAccount as String] as? String else { continue }
            var item = query
            item[kSecAttrAccount as String] = account
            item[kSecReturnData as String] = true
            var value: CFTypeRef?
            let code = SecItemCopyMatching(item as CFDictionary, &value)
            if code == errSecItemNotFound { continue }
            try check(code)
            guard let data = value as? Data else { throw AppStoreError.invalidResponse }
            // Legacy macOS signing-key entries have the same schema. Ignore expired JWT-only entries.
            if let session = try? JSONDecoder().decode(SavedSession.self, from: data) {
                sessions.append(session)
            }
        }
        return sessions.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func remove(id: UUID) throws {
        var item = query
        item[kSecAttrAccount as String] = id.uuidString
        let status = SecItemDelete(item as CFDictionary)
        if status != errSecItemNotFound { return try check(status) }
        item[kSecAttrAccount as String] = "Last connection"
        var request = item
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let legacy = SecItemCopyMatching(request as CFDictionary, &result)
        if legacy == errSecItemNotFound { return }
        try check(legacy)
        if let data = result as? Data, (try? JSONDecoder().decode(SavedSession.self, from: data))?.id == id {
            try check(SecItemDelete(item as CFDictionary))
        }
    }

    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
