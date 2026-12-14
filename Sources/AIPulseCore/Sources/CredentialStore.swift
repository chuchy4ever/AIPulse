import Foundation
import Security

public struct OAuthCredentials: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Double
    public var scopes: [String]?
    public var subscriptionType: String?
    public var rateLimitTier: String?
    public var refreshTokenExpiresAt: Double?
}

public protocol CredentialStore: Sendable {
    func load() throws -> OAuthCredentials?
    func save(_ credentials: OAuthCredentials) throws
    func delete() throws
}

public enum CredentialStoreError: Error, Equatable {
    case keychain(OSStatus)
    case unreadable
}

public struct KeychainCredentialStore: CredentialStore {
    private struct Record: Decodable {
        let claudeAiOauth: OAuthCredentials?
    }

    private let service: String
    private let account: String

    public init(service: String = "AIPulse-credentials", account: String = "aipulse") {
        self.service = service
        self.account = account
    }

    public func load() throws -> OAuthCredentials? {
        guard let data = try readData() else { return nil }
        return try JSONDecoder().decode(Record.self, from: data).claudeAiOauth
    }

    public func save(_ credentials: OAuthCredentials) throws {
        let existing = try readData()
        var record: [String: Any] = [:]
        if let existing {
            guard let object = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw CredentialStoreError.unreadable
            }
            record = object
        }
        record["claudeAiOauth"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(credentials))
        let payload = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])

        if existing == nil {
            var query = baseQuery()
            query[kSecValueData as String] = payload
            let status = SecItemAdd(query as CFDictionary, nil)
            guard status == errSecSuccess else { throw CredentialStoreError.keychain(status) }
        } else {
            let status = SecItemUpdate(baseQuery() as CFDictionary, [kSecValueData as String: payload] as CFDictionary)
            guard status == errSecSuccess else { throw CredentialStoreError.keychain(status) }
        }
    }

    public func delete() throws {
        guard let existing = try readData() else { return }
        guard var record = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
            throw CredentialStoreError.unreadable
        }
        record["claudeAiOauth"] = nil
        if record.isEmpty {
            let status = SecItemDelete(baseQuery() as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw CredentialStoreError.keychain(status) }
        } else {
            let payload = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
            let status = SecItemUpdate(baseQuery() as CFDictionary, [kSecValueData as String: payload] as CFDictionary)
            guard status == errSecSuccess else { throw CredentialStoreError.keychain(status) }
        }
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private func readData() throws -> Data? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw CredentialStoreError.keychain(status)
        }
        return data
    }
}

public final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var credentials: OAuthCredentials?

    public init(credentials: OAuthCredentials? = nil) {
        self.credentials = credentials
    }

    public func load() throws -> OAuthCredentials? {
        lock.withLock { credentials }
    }

    public func save(_ credentials: OAuthCredentials) throws {
        lock.withLock { self.credentials = credentials }
    }

    public func delete() throws {
        lock.withLock { credentials = nil }
    }
}
