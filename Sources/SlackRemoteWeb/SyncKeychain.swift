import Foundation
import Security

/// iCloud Keychain is missing from this build, or the keychain cannot be used right now.
enum SyncUnavailable: Error, Equatable {
    case noEntitlement
    case keychainUnavailable
}

/// Generic-password items for one Slack account, synced through iCloud Keychain.
@MainActor
public protocol SyncKeychain: AnyObject {
    /// Account attribute and modification date, without the secret payload.
    func list() throws -> [(account: String, modified: Date)]
    func read(_ account: String) throws -> Data?
    func write(_ account: String, label: String, data: Data) throws
    func delete(_ account: String) throws
}

/// The data-protection keychain. Callers other than the helper must not construct this in tests.
@MainActor
public final class SecItemSyncKeychain: SyncKeychain {
    static let accessGroup = "D6X5HPDXAG.com.thatjuan.slack-remote"
    static let service = "com.thatjuan.slack-remote.session"

    public init() {}

    public func list() throws -> [(account: String, modified: Date)] {
        var query = base(account: nil)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try check(status)
        guard let rows = result as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let account = row[kSecAttrAccount as String] as? String,
                  let modified = row[kSecAttrModificationDate as String] as? Date else { return nil }
            return (account, modified)
        }
    }

    public func read(_ account: String) throws -> Data? {
        var query = base(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return result as? Data
    }

    public func write(_ account: String, label: String, data: Data) throws {
        let deleted = SecItemDelete(base(account: account) as CFDictionary)
        if deleted != errSecSuccess && deleted != errSecItemNotFound { try check(deleted) }
        var query = base(account: account)
        query[kSecAttrLabel as String] = label
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        query[kSecValueData as String] = data
        try check(SecItemAdd(query as CFDictionary, nil))
    }

    public func delete(_ account: String) throws {
        let status = SecItemDelete(base(account: account) as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound { return }
        try check(status)
    }

    /// Maps the status codes the sync pass treats as "this Mac cannot sync".
    static func failure(for status: OSStatus) -> Error {
        switch status {
        case errSecMissingEntitlement:
            return SyncUnavailable.noEntitlement
        case errSecNotAvailable, errSecInteractionNotAllowed:
            return SyncUnavailable.keychainUnavailable
        default:
            return SyncKeychainStatus(status: status)
        }
    }

    private func check(_ status: OSStatus) throws {
        if status == errSecSuccess { return }
        throw Self.failure(for: status)
    }

    private func base(account: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: true,
            kSecAttrAccessGroup as String: Self.accessGroup,
            kSecAttrService as String: Self.service,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        return query
    }
}

struct SyncKeychainStatus: Error {
    let status: OSStatus
}

/// Keychain stand-in for tests. It never talks to the system keychain.
@MainActor
final class InMemorySyncKeychain: SyncKeychain {
    struct Item {
        var label: String
        var data: Data
        var modified: Date
    }

    private var items: [String: Item] = [:]
    private(set) var writeCount = 0
    var listError: Error?

    func seed(account: String, data: Data, modified: Date, label: String = "SlackRemote") {
        items[account] = Item(label: label, data: data, modified: modified)
    }

    func list() throws -> [(account: String, modified: Date)] {
        if let listError { throw listError }
        return items.map { ($0.key, $0.value.modified) }.sorted { $0.account < $1.account }
    }

    func read(_ account: String) throws -> Data? {
        if let listError { throw listError }
        return items[account]?.data
    }

    func write(_ account: String, label: String, data: Data) throws {
        if let listError { throw listError }
        writeCount += 1
        items[account] = Item(label: label, data: data, modified: Date())
    }

    func delete(_ account: String) throws {
        if let listError { throw listError }
        items[account] = nil
    }
}
