import Foundation

/// Reads and atomically replaces the helper's private account inventory.
public enum AccountStore {
    public enum InvalidFile: Error { case unreadable }

    public static var fileURL: URL {
        SupportDirectory.url.appendingPathComponent("accounts.json")
    }

    /// A missing file represents a fresh installation.
    public static func load(from url: URL = fileURL) throws -> AccountFile {
        let data: Data?
        do {
            data = try PrivateFile.read(from: url, permissions: .ownerReadWrite)
        } catch {
            throw InvalidFile.unreadable
        }
        guard let data else { return AccountFile() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let accounts = try decoder.decode(AccountFile.self, from: data)
            try validate(accounts)
            return accounts
        } catch {
            throw InvalidFile.unreadable
        }
    }

    /// Stage a private file beside the destination so readers see a complete snapshot.
    public static func save(_ accounts: AccountFile, to url: URL = fileURL) throws {
        try validate(accounts)
        _ = try load(from: url)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let payload = try encoder.encode(accounts) + Data([0x0a])
            try PrivateFile.write(payload, to: url, tempPrefix: "accounts", enforceDirectoryMode: true)
        } catch {
            throw InvalidFile.unreadable
        }
    }

    public struct Reconciliation: Equatable {
        public let orphanStores: Set<UUID>
        public let missingStores: Set<AccountID>
    }

    /// Identify abandoned sign-ins and accounts whose profile is missing without touching either store.
    public static func reconcile(_ file: AccountFile, storeIDs: Set<UUID>) -> Reconciliation {
        let recorded = Set(file.accounts.map(\.id))
        return Reconciliation(orphanStores: storeIDs.subtracting(recorded.map(\.rawValue)),
                              missingStores: recorded.filter { !storeIDs.contains($0.rawValue) })
    }

    private static func validate(_ file: AccountFile) throws {
        let teamIDs = file.accounts.flatMap { $0.teams.map(\.id) }
        let ids = Set(file.accounts.map(\.id))
        // WebKit rejects the all-zero profile identifier with an Objective-C exception.
        let zero = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        guard file.version == 1, ids.count == file.accounts.count, !ids.contains(AccountID(rawValue: zero)),
              Set(teamIDs).count == teamIDs.count, file.accounts.allSatisfy({ !$0.teams.isEmpty }) else {
            throw InvalidFile.unreadable
        }
    }
}
