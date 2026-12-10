import Darwin
import Foundation

/// Writes one Slack file into the descriptor passed by the CLI.
public struct DownloadRequest: RemoteOperation, Equatable {
    private static let nonDownloadableModes: Set<String> = [
        "external", "tombstone", "hidden_by_limit", "quip", "canvas", "post",
    ]

    public struct Receipt: Encodable, Equatable, Sendable {
        public let team: TeamID
        public let fileId: String
        public let name: String?
        public let title: String?
        public let mimetype: String?
        public let size: Int64
        public let path: String

        public init(team: TeamID, fileId: String, name: String?, title: String?, mimetype: String?,
                    size: Int64, path: String) {
            self.team = team
            self.fileId = fileId
            self.name = name
            self.title = title
            self.mimetype = mimetype
            self.size = size
            self.path = path
        }

        private enum CodingKeys: String, CodingKey {
            case team, fileId, name, title, mimetype, size, path
        }

        public func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(team, forKey: .team)
            try fields.encode(fileId, forKey: .fileId)
            try fields.encode(name, forKey: .name)
            try fields.encode(title, forKey: .title)
            try fields.encode(mimetype, forKey: .mimetype)
            try fields.encode(size, forKey: .size)
            try fields.encode(path, forKey: .path)
        }
    }

    private struct FileInfoResponse: Decodable {
        let file: SlackFile
    }

    public let team: TeamID?
    public let fileId: String
    /// Absolute output path, reported in the receipt and activity log only.
    public let path: String
    public let maxSize: Int64

    public init(team: TeamID? = nil, fileId: String, path: String, maxSize: Int64 = UploadRequest.defaultMaxSize) {
        self.team = team
        self.fileId = fileId
        self.path = path
        self.maxSize = maxSize
    }

    /// Checks Slack's file identifier syntax (`^F[A-Z0-9]{2,}$`).
    public static func isValidFileID(_ raw: String) -> Bool {
        raw.range(of: #"\AF[A-Z0-9]{2,}\z"#, options: .regularExpression) != nil
    }

    public func run(in context: OperationContext) async throws -> Receipt {
        guard Self.isValidFileID(fileId) else {
            throw RemoteError.fileRejected(reason: "invalid_id")
        }
        guard (1...UploadRequest.maximumMaxSize).contains(maxSize) else {
            throw RemoteError.fileRejected(reason: "too_large")
        }
        guard let file = context.file else {
            throw RemoteError.fileRejected(reason: "unwritable")
        }
        try validateOutputFile(file)

        let api = try await context.api(team)
        try context.policy().check(.read, team: api.team)
        let response = try await api.call("files.info", ["file": fileId], as: FileInfoResponse.self)
        let metadata = response.file

        let policy = context.policy()
        try policy.check(.read, team: api.team)
        for conversation in metadata.sharedConversations {
            try policy.check(.read, team: api.team, conversation: conversation)
        }

        let downloadURL = try resolveDownloadURL(from: metadata)
        if let reportedSize = metadata.size, Int64(reportedSize) > maxSize {
            throw RemoteError.fileRejected(reason: "too_large")
        }

        guard let download = context.download else { throw RemoteError.sessionUnavailable }
        let written = try await download(api.team, api.user, downloadURL, file, maxSize,
                                         metadata.mimetype, context.deadline)
        return Receipt(team: api.team, fileId: metadata.id, name: metadata.name, title: metadata.title,
                       mimetype: metadata.mimetype, size: written, path: path)
    }

    /// Verifies the descriptor passed by the CLI is an empty, writable regular file.
    private func validateOutputFile(_ file: FileHandle) throws {
        let fd = file.fileDescriptor
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == 0 else {
            throw RemoteError.fileRejected(reason: "unwritable")
        }
        let flags = fcntl(fd, F_GETFL)
        guard flags != -1 else {
            throw RemoteError.fileRejected(reason: "unwritable")
        }
        let accessMode = flags & O_ACCMODE
        guard accessMode == O_WRONLY || accessMode == O_RDWR else {
            throw RemoteError.fileRejected(reason: "unwritable")
        }
    }

    /// Rejects non-downloadable Slack file kinds and parses the private download URL.
    private func resolveDownloadURL(from file: SlackFile) throws -> URL {
        guard file.isExternal != true else {
            throw RemoteError.fileRejected(reason: "not_downloadable")
        }
        if let mode = file.mode?.lowercased(), Self.nonDownloadableModes.contains(mode) {
            throw RemoteError.fileRejected(reason: "not_downloadable")
        }
        guard let rawURL = file.urlPrivateDownload, !rawURL.isEmpty else {
            throw RemoteError.fileRejected(reason: "not_downloadable")
        }
        guard let url = URL(string: rawURL) else {
            throw RemoteError.slackAPI(method: "files.info", error: "invalid_download_url")
        }
        return url
    }
}
