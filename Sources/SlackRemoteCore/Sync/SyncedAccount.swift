import CryptoKit
import Foundation

/// SHA-256 hex of a cookie value. Logs, errors, and command output never include the value or this digest.
public enum CookieDigest {
    public static func sha256Hex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public static func dCookie(in cookies: [SyncedCookie]) -> String? {
        cookies.first { $0.name == "d" }.map { sha256Hex($0.value) }
    }
}

/// One Slack cookie stored in an iCloud Keychain item. Only `slack.com` cookies are eligible.
public struct SyncedCookie: Codable, Equatable, Sendable {
    public let name: String
    public let value: String
    public let domain: String
    public let path: String
    /// Nil is a session cookie.
    public let expires: Date?
    public let secure: Bool
    public let httpOnly: Bool
    /// `HTTPCookie.sameSitePolicy` raw value.
    public let sameSite: String?

    public init(name: String, value: String, domain: String, path: String, expires: Date?, secure: Bool,
                httpOnly: Bool, sameSite: String?) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expires = expires
        self.secure = secure
        self.httpOnly = httpOnly
        self.sameSite = sameSite
    }

    /// `slack.com` and any host under it. A leading dot is ignored.
    public static func isSlackDomain(_ domain: String) -> Bool {
        let host = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return host == "slack.com" || host.hasSuffix(".slack.com")
    }

    /// A cookie worth copying to another Mac: Slack domain, and not already expired.
    public static func exported(from cookie: HTTPCookie, now: Date = Date()) -> SyncedCookie? {
        guard isSlackDomain(cookie.domain) else { return nil }
        if let expires = cookie.expiresDate, expires <= now { return nil }
        return SyncedCookie(name: cookie.name, value: cookie.value, domain: cookie.domain, path: cookie.path,
                            expires: cookie.expiresDate, secure: cookie.isSecure, httpOnly: cookie.isHTTPOnly,
                            sameSite: cookie.sameSitePolicy?.rawValue)
    }

    public func httpCookie() -> HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: path,
        ]
        if let expires { properties[.expires] = expires }
        if secure { properties[.secure] = "TRUE" }
        if httpOnly { properties[HTTPCookiePropertyKey(rawValue: "HttpOnly")] = "TRUE" }
        if let sameSite { properties[.sameSitePolicy] = HTTPCookieStringPolicy(rawValue: sameSite) }
        return HTTPCookie(properties: properties)
    }
}

/// One account as stored in iCloud Keychain. Version 1.
public struct SyncedAccount: Codable, Equatable, Sendable {
    public var version: Int
    public let account: AccountID
    public var teams: [AccountRecord.Team]
    public let addedAt: Date
    /// Last sign-in or Sign In Again on any Mac. Decides which copy wins a conflict.
    public var signedInAt: Date
    /// Last write of this item.
    public var updatedAt: Date
    /// Non-nil is a tombstone. `cookies` is then empty.
    public var removedAt: Date?
    public var cookies: [SyncedCookie]

    public init(version: Int = 1, account: AccountID, teams: [AccountRecord.Team], addedAt: Date,
                signedInAt: Date, updatedAt: Date, removedAt: Date? = nil, cookies: [SyncedCookie]) {
        self.version = version
        self.account = account
        self.teams = teams
        self.addedAt = addedAt
        self.signedInAt = signedInAt
        self.updatedAt = updatedAt
        self.removedAt = removedAt
        self.cookies = cookies
    }

    public enum Rejection: String, Equatable, Error {
        case invalidJSON
        case wrongVersion
        case foreignDomain
        case emptyTeams
        case accountMismatch
    }

    /// Decode a keychain payload. A rejected item is left in the keychain.
    public static func decode(_ data: Data, accountKey: String) -> Result<SyncedAccount, Rejection> {
        let item: SyncedAccount
        do {
            item = try SyncCoding.decoder().decode(SyncedAccount.self, from: data)
        } catch {
            return .failure(.invalidJSON)
        }
        guard item.version == 1 else { return .failure(.wrongVersion) }
        guard let key = UUID(uuidString: accountKey), key == item.account.rawValue else {
            return .failure(.accountMismatch)
        }
        if item.removedAt == nil, item.teams.isEmpty { return .failure(.emptyTeams) }
        guard item.cookies.allSatisfy({ isSlackDomain($0.domain) }) else { return .failure(.foreignDomain) }
        return .success(item)
    }

    public func encoded() throws -> Data {
        try SyncCoding.encoder().encode(self)
    }

    private static func isSlackDomain(_ domain: String) -> Bool {
        SyncedCookie.isSlackDomain(domain)
    }
}

enum SyncCoding {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
