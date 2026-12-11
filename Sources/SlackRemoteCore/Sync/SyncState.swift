import Foundation

/// This Mac's memory of which keychain versions it has already applied. Stored in `sync.json`, not `accounts.json`.
public struct SyncState: Codable, Equatable, Sendable {
    public var version: Int
    public var enabled: Bool
    /// Per account: the `updatedAt` last imported or exported, and the SHA-256 hex of the `d` cookie then.
    public var accounts: [AccountID: Entry]

    public struct Entry: Codable, Equatable, Sendable {
        public var itemUpdatedAt: Date
        public var cookieDigest: String

        public init(itemUpdatedAt: Date, cookieDigest: String) {
            self.itemUpdatedAt = itemUpdatedAt
            self.cookieDigest = cookieDigest
        }
    }

    public init(version: Int = 1, enabled: Bool = true, accounts: [AccountID: Entry] = [:]) {
        self.version = version
        self.enabled = enabled
        self.accounts = accounts
    }

    private enum CodingKeys: String, CodingKey { case version, enabled, accounts }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        let raw = try container.decodeIfPresent([String: Entry].self, forKey: .accounts) ?? [:]
        var accounts: [AccountID: Entry] = [:]
        for (key, entry) in raw {
            guard let uuid = UUID(uuidString: key) else { throw DecodingError.dataCorruptedError(
                forKey: .accounts, in: container, debugDescription: "account key") }
            accounts[AccountID(rawValue: uuid)] = entry
        }
        self.accounts = accounts
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(enabled, forKey: .enabled)
        let raw = Dictionary(uniqueKeysWithValues: accounts.map { ($0.key.rawValue.uuidString, $0.value) })
        try container.encode(raw, forKey: .accounts)
    }
}

/// Reads and atomically replaces `SupportDirectory/sync.json`.
public enum SyncStateStore {
    public enum InvalidFile: Error { case unreadable }

    public static var fileURL: URL {
        SupportDirectory.url.appendingPathComponent("sync.json")
    }

    /// A missing file is a fresh install with sync on.
    public static func load(from url: URL = fileURL) throws -> SyncState {
        let data: Data?
        do {
            data = try PrivateFile.read(from: url, permissions: .ownerReadWrite)
        } catch {
            throw InvalidFile.unreadable
        }
        guard let data else { return SyncState() }
        do {
            let state = try SyncCoding.decoder().decode(SyncState.self, from: data)
            guard state.version == 1 else { throw InvalidFile.unreadable }
            return state
        } catch {
            throw InvalidFile.unreadable
        }
    }

    /// Stage a private file beside the destination so readers see a complete snapshot.
    public static func save(_ state: SyncState, to url: URL = fileURL) throws {
        guard state.version == 1 else { throw InvalidFile.unreadable }
        _ = try load(from: url)
        do {
            let payload = try SyncCoding.encoder().encode(state) + Data([0x0a])
            try PrivateFile.write(payload, to: url, tempPrefix: "sync", enforceDirectoryMode: true)
        } catch {
            throw InvalidFile.unreadable
        }
    }
}
