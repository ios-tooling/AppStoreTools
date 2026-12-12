#if os(macOS)
    import Foundation
    import Security

    struct SavedSession: Codable, Sendable {
        let id: UUID
        let name: String
        let token: String

        // Skip expired tokens locally. App Store Connect still authenticates every restore.
        fileprivate var isCurrent: Bool {
            struct Claims: Decodable { let exp: Int }
            let parts = token.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }) else { return false }
            var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while !payload.utf8.count.isMultiple(of: 4) { payload += "=" }
            guard let data = Data(base64Encoded: payload),
                  let claims = try? JSONDecoder().decode(Claims.self, from: data) else { return false }
            return claims.exp > Int(Date().timeIntervalSince1970)
        }
    }

    actor SessionKeychain {
        static let shared = SessionKeychain(service: Bundle.main.bundleIdentifier! + ".session")

        private let query: [String: Any]

        init(service: String) {
            query = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: "Last connection",
                kSecAttrSynchronizable as String: false
            ]
        }

        func save(_ session: SavedSession) throws {
            let data = try JSONEncoder().encode(session)
            let changes = [kSecValueData as String: data]
            let status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
            if status == errSecItemNotFound {
                var item = query
                item[kSecValueData as String] = data
                try check(SecItemAdd(item as CFDictionary, nil))
            } else {
                try check(status)
            }
        }

        func load() throws -> SavedSession? {
            var request = query
            request[kSecReturnData as String] = true
            var result: CFTypeRef?
            let status = SecItemCopyMatching(request as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            try check(status)
            guard let data = result as? Data,
                  let session = try? JSONDecoder().decode(SavedSession.self, from: data),
                  session.isCurrent else {
                try delete()
                return nil
            }
            return session
        }

        func remove(id: UUID) throws {
            // Another window may have saved a different connection with the same label.
            if try load()?.id == id { try delete() }
        }

        private func delete() throws {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
        }

        private func check(_ status: OSStatus) throws {
            if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        }
    }
#endif
