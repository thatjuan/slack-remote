import Foundation

/// Safe mode settings captured for read-only reporting and synchronous checks.
public struct SafeModeStatus: Equatable, Sendable {
    public let enabled: Bool
    public let timeout: Double

    public init(enabled: Bool = false, timeout: Double = 300) {
        self.enabled = enabled
        self.timeout = timeout
    }
}

/// What the user sees before deciding on a write.
public struct ApprovalRequest: Sendable, Equatable {
    public let command: String
    public let team: TeamID
    public let teamName: String
    public let userName: String
    public let conversation: ConversationID?
    public let conversationName: String?
    public let thread: String?
    public let summary: String
    public let text: String?
    public let previousText: String?
    public let attachment: String?

    public init(command: String, team: TeamID, teamName: String, userName: String,
                conversation: ConversationID? = nil, conversationName: String? = nil,
                thread: String? = nil, summary: String, text: String? = nil, previousText: String? = nil,
                attachment: String? = nil) {
        self.command = command
        self.team = team
        self.teamName = teamName
        self.userName = userName
        self.conversation = conversation
        self.conversationName = conversationName
        self.thread = thread
        self.summary = summary
        self.text = text
        self.previousText = previousText
        self.attachment = attachment
    }
}

/// Outcome of a safe-mode approval prompt.
public enum ApprovalDecision: String, Sendable, Equatable {
    case approved
    case denied
    case timedOut = "timeout"
    case cancelled
}
