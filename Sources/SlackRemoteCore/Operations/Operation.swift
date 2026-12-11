import Foundation

/// How one CLI call appears in the local activity log.
public struct ActivityDescription: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        case read, write, account, system
    }

    public let kind: Kind
    public let conversation: ConversationID?
    public let conversationName: String?
    public let summary: String
    public let resultJSON: String?

    public init(kind: Kind, conversation: ConversationID? = nil, conversationName: String? = nil,
                summary: String, resultJSON: String? = nil) {
        self.kind = kind
        self.conversation = conversation
        self.conversationName = conversationName
        self.summary = summary
        self.resultJSON = resultJSON
    }
}

/// One CLI command's typed request, executed in the helper.
public protocol RemoteOperation: Codable, Sendable {
    associatedtype Output: Encodable & Sendable
    static var streamsOutput: Bool { get }
    func run(in context: OperationContext) async throws -> Output
    /// How this call appears in the activity log. `output` is nil when the call failed.
    func describe(_ output: Output?, config: Config?) -> ActivityDescription
}

public extension RemoteOperation {
    static var streamsOutput: Bool { false }
}

public enum Operation: Codable, Equatable, Sendable {
    case doctor(DoctorRequest)
    case whoami(WhoamiRequest)
    case accountsList(AccountsListRequest)
    case accountsAdd(AccountsAddRequest)
    case accountsRemove(AccountsRemoveRequest)
    case accountsSync(AccountsSyncRequest)
    case read(ReadRequest)
    case search(SearchRequest)
    case channels(ChannelsRequest)
    case members(MembersRequest)
    case people(PeopleRequest)
    case send(SendRequest)
    case reply(ReplyRequest)
    case react(ReactRequest)
    case upload(UploadRequest)
    case download(DownloadRequest)
    case watch(WatchRequest)

    public var body: any RemoteOperation {
        switch self {
        case .doctor(let request): return request
        case .whoami(let request): return request
        case .accountsList(let request): return request
        case .accountsAdd(let request): return request
        case .accountsRemove(let request): return request
        case .accountsSync(let request): return request
        case .read(let request): return request
        case .search(let request): return request
        case .channels(let request): return request
        case .members(let request): return request
        case .people(let request): return request
        case .send(let request): return request
        case .reply(let request): return request
        case .react(let request): return request
        case .upload(let request): return request
        case .download(let request): return request
        case .watch(let request): return request
        }
    }
}

/// The output an operation collected before failing.
public struct OperationFailure<Output: Encodable & Sendable>: Error {
    public let error: RemoteError
    public let result: Output

    public init(error: RemoteError, result: Output) {
        self.error = error
        self.result = result
    }
}

/// The account actions that need the helper's UI.
public struct AccountUI: Sendable {
    public let add: @Sendable (_ wait: Bool, _ deadline: Date) async throws -> [TeamID]?
    public let remove: @Sendable (AccountID) async throws -> Void

    public init(add: @escaping @Sendable (Bool, Date) async throws -> [TeamID]?,
                remove: @escaping @Sendable (AccountID) async throws -> Void) {
        self.add = add
        self.remove = remove
    }
}

/// Writes Slack's file bytes into the passed descriptor from the helper. Returns the number of bytes written.
public typealias FileDownload = @Sendable (_ team: TeamID, _ user: UserID, _ url: URL, _ file: FileHandle,
                                           _ maxSize: Int64, _ expectedMimetype: String?, _ deadline: Date) async throws -> Int64

/// Call-scoped dependencies for operations running in the helper.
public struct OperationContext: Sendable {
    public let deadline: Date
    public let config: Config?
    public let file: FileHandle?
    public let upload: FileUpload?
    public let download: FileDownload?
    public let helperVersion: String
    public let accounts: @Sendable () async -> [AccountRecord]
    public let allAccounts: @Sendable () async -> [AccountRecord]
    public let policy: @Sendable () -> AccessPolicy
    public let safeMode: SafeModeStatus
    /// Waits for the user's decision when safe mode is on. Returns the deadline for the write that follows.
    public let approve: @Sendable (ApprovalRequest) async throws -> Date
    public let api: @Sendable (TeamID?) async throws -> SlackAPI
    public let apiUntil: @Sendable (TeamID?, Date) async throws -> SlackAPI
    public let emit: (@Sendable (Data) throws -> Void)?
    let watch: @Sendable (TeamID) async throws -> EventSubscription
    let conversations: ConversationDirectory
    let sentMessages: SentMessages
    private let userDirectory: @Sendable (TeamID) async -> UserDirectory
    public let ui: AccountUI
    public let warn: @Sendable (String) -> Void
    /// Current iCloud sync status. Does not run a pass.
    public let syncStatus: @Sendable () async -> SyncReport
    /// Run the same pass the menu runs on its timer.
    public let syncNow: @Sendable () async -> SyncReport

    public init(deadline: Date, config: Config?, file: FileHandle? = nil, upload: FileUpload? = nil,
                download: FileDownload? = nil, helperVersion: String,
                accounts: @escaping @Sendable () async -> [AccountRecord],
                allAccounts: (@Sendable () async -> [AccountRecord])? = nil,
                policy: @escaping @Sendable () -> AccessPolicy = { AccessPolicy() },
                safeMode: SafeModeStatus = SafeModeStatus(),
                approve: (@Sendable (ApprovalRequest) async throws -> Date)? = nil,
                api: @escaping @Sendable (TeamID?) async throws -> SlackAPI,
                apiUntil: (@Sendable (TeamID?, Date) async throws -> SlackAPI)? = nil,
                users: @escaping @Sendable (TeamID) async -> UserDirectory = { _ in UserDirectory() },
                conversations: ConversationDirectory = ConversationDirectory(),
                watch: @escaping @Sendable (TeamID) async throws -> EventSubscription = { _ in
                    throw RemoteError.sessionUnavailable
                },
                emit: (@Sendable (Data) throws -> Void)? = nil,
                sentMessages: SentMessages = SentMessages(),
                ui: AccountUI,
                warn: @escaping @Sendable (String) -> Void,
                syncStatus: (@Sendable () async -> SyncReport)? = nil,
                syncNow: (@Sendable () async -> SyncReport)? = nil) {
        self.deadline = deadline
        self.config = config
        self.file = file
        self.upload = upload
        self.download = download
        self.helperVersion = helperVersion
        self.accounts = accounts
        self.allAccounts = allAccounts ?? accounts
        self.policy = policy
        self.safeMode = safeMode
        self.approve = approve ?? { _ in deadline }
        self.api = api
        self.apiUntil = apiUntil ?? { team, _ in try await api(team) }
        self.conversations = conversations
        self.watch = watch
        self.emit = emit
        self.sentMessages = sentMessages
        self.userDirectory = users
        self.ui = ui
        self.warn = warn
        self.syncStatus = syncStatus ?? { SyncReport.unavailable(SyncReport.noEntitlementDetail) }
        self.syncNow = syncNow ?? { SyncReport.unavailable(SyncReport.noEntitlementDetail) }
    }

    /// The helper's shared name cache for this workspace.
    public func users(_ team: TeamID) async -> UserDirectory {
        await userDirectory(team)
    }

    /// Tracks a pending CLI write until the receipt supplies its message timestamp.
    func recordSent<Result: Sendable>(_ destination: Destination,
                                      _ post: @Sendable () async throws -> (Result, String?)) async rethrows -> Result {
        try await sentMessages.track(destination, post)
    }
}
