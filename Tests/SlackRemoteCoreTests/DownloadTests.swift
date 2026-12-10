import Darwin
import Foundation
import os
@testable import slack_remote
@testable import SlackRemoteCore
import Testing

struct DownloadTests {
    private static let team = TeamID("T00000001")!
    private static let user = UserID("U00000001")!
    private static let channel = ConversationID("C00000001")!
    private static let blockedChannel = ConversationID("C00000002")!
    private static let privateGroup = ConversationID("G00000001")!
    private static let dmChannel = ConversationID("D00000001")!
    private static let fileID = "F012AB3CDE4"
    private static let downloadURL = "https://files.slack.com/files-pri/T00000001-F012AB3CDE4/download/report.pdf"

    private actor StubTransport: SlackTransport {
        private var responses: [Result<TransportResponse, TransportFailure>]
        private(set) var calls: [(method: String, params: [String: String])] = []

        init(_ responses: [Result<TransportResponse, TransportFailure>]) {
            self.responses = responses
        }

        func post(team: TeamID, method: String, params: [String: String]) throws -> TransportResponse {
            calls.append((method, params))
            guard !responses.isEmpty else { throw TransportFailure.notSent }
            return try responses.removeFirst().get()
        }
    }

    private func response(_ json: String, status: Int = 200) -> Result<TransportResponse, TransportFailure> {
        .success(.init(status: status, body: Data(json.utf8)))
    }

    private func context(
        _ transport: StubTransport,
        file: FileHandle? = nil,
        policy: AccessPolicy = AccessPolicy(),
        download: FileDownload? = nil,
        approve: (@Sendable (ApprovalRequest) async throws -> Date)? = nil
    ) -> OperationContext {
        let deadline = Date().addingTimeInterval(10)
        let record = AccountRecord(id: AccountID(), teams: [
            .init(id: Self.team, name: "Acme", url: URL(string: "https://acme.slack.com")!,
                  user: Self.user, userName: "Ada"),
        ], state: .active, addedAt: Date())
        let gate = SlackAPI.policyGate(team: Self.team, policy: { policy })
        return OperationContext(
            deadline: deadline,
            config: nil,
            file: file,
            download: download,
            helperVersion: "2.0.0",
            accounts: { [record] },
            policy: { policy },
            approve: approve,
            api: { requestedTeam in
                let selection = try AccountSelection.resolve(requestedTeam, in: [record], policy: policy)
                return SlackAPI(team: selection.team.id, user: selection.team.user, transport: transport,
                                deadline: deadline, gate: gate)
            },
            ui: AccountUI(add: { _, _ in nil }, remove: { _ in }),
            warn: { _ in }
        )
    }

    /// Creates an empty, writable regular file and keeps its descriptor open for the test body.
    private func withWritableFile(_ run: (FileHandle, URL) async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("download-test-\(UUID().uuidString)")
        let fd = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        try #require(fd >= 0)
        defer { try? FileManager.default.removeItem(at: url) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        try await run(handle, url)
    }

    // MARK: - DownloadRequest operation tests

    @Test func downloadsFileAndReturnsReceipt() async throws {
        let payload = Data("PDF-BYTES-12345".utf8)
        let json = """
            {"ok":true,"file":{"id":"\(Self.fileID)","name":"report.pdf","title":"Q3 report",
            "mimetype":"application/pdf","size":\(payload.count),"mode":"hosted","is_external":false,
            "channels":["\(Self.channel.rawValue)"],
            "url_private_download":"\(Self.downloadURL)"}}
            """
        let transport = StubTransport([response(json)])
        let capturedURL = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let capturedMimetype = OSAllocatedUnfairLock<String?>(initialState: nil)
        let approveCalled = OSAllocatedUnfairLock(initialState: false)

        try await withWritableFile { handle, url in
            let request = DownloadRequest(team: Self.team, fileId: Self.fileID, path: "/Users/me/project/report.pdf")
            let ctx = context(
                transport,
                file: handle,
                download: { team, user, downloadURL, target, _, expectedMimetype, _ in
                    #expect(team == Self.team && user == Self.user)
                    capturedURL.withLock { $0 = downloadURL }
                    capturedMimetype.withLock { $0 = expectedMimetype }
                    try target.write(contentsOf: payload)
                    return Int64(payload.count)
                },
                approve: { _ in
                    approveCalled.withLock { $0 = true }
                    throw RemoteError.approvalDenied(reason: .denied)
                }
            )
            let receipt = try await request.run(in: ctx)
            #expect(receipt == DownloadRequest.Receipt(
                team: Self.team,
                fileId: Self.fileID,
                name: "report.pdf",
                title: "Q3 report",
                mimetype: "application/pdf",
                size: Int64(payload.count),
                path: "/Users/me/project/report.pdf"
            ))
            #expect(capturedURL.withLock { $0 } == URL(string: Self.downloadURL))
            #expect(capturedMimetype.withLock { $0 } == "application/pdf")
            #expect(!approveCalled.withLock { $0 })
            #expect(try Data(contentsOf: url) == payload)
        }

        let calls = await transport.calls
        #expect(calls.count == 1)
        #expect(calls[0].method == "files.info")
        #expect(calls[0].params == ["file": Self.fileID])
    }

    @Test func receiptEncodesNullOptionalFields() throws {
        let receipt = DownloadRequest.Receipt(
            team: Self.team, fileId: Self.fileID, name: nil, title: nil, mimetype: nil, size: 10, path: "/tmp/out"
        )
        let json = try String(decoding: JSONEncoder().encode(receipt), as: UTF8.self)
        #expect(json.contains(#""name":null"#))
        #expect(json.contains(#""title":null"#))
        #expect(json.contains(#""mimetype":null"#))
    }

    @Test func mapsSlackFileNotFoundError() async throws {
        let transport = StubTransport([response(#"{"ok":false,"error":"file_not_found"}"#)])
        try await withWritableFile { handle, _ in
            let request = DownloadRequest(team: Self.team, fileId: Self.fileID, path: "/tmp/out")
            await #expect(throws: RemoteError.fileNotFound) {
                _ = try await request.run(in: context(transport, file: handle))
            }
        }
        #expect(RemoteError.fileNotFound.code == "file_not_found")
        #expect(RemoteError.fileNotFound.exitStatus == 13)
    }

    @Test(arguments: [
        #"{"ok":true,"file":{"id":"F012AB3CDE4","is_external":true,"url_private_download":"https://files.slack.com/x"}}"#,
        #"{"ok":true,"file":{"id":"F012AB3CDE4","mode":"tombstone","url_private_download":"https://files.slack.com/x"}}"#,
        #"{"ok":true,"file":{"id":"F012AB3CDE4","mode":"external","url_private_download":"https://files.slack.com/x"}}"#,
        #"{"ok":true,"file":{"id":"F012AB3CDE4","mode":"hidden_by_limit","url_private_download":"https://files.slack.com/x"}}"#,
        #"{"ok":true,"file":{"id":"F012AB3CDE4","mode":"quip","url_private_download":"https://files.slack.com/x"}}"#,
        #"{"ok":true,"file":{"id":"F012AB3CDE4","mode":"canvas","url_private_download":"https://files.slack.com/x"}}"#,
        #"{"ok":true,"file":{"id":"F012AB3CDE4","mode":"post","url_private_download":"https://files.slack.com/x"}}"#,
        #"{"ok":true,"file":{"id":"F012AB3CDE4","mode":"hosted"}}"#,
    ])
    func rejectsNonDownloadableFilesBeforeCallingStub(_ json: String) async throws {
        let transport = StubTransport([response(json)])
        let stubCalled = OSAllocatedUnfairLock(initialState: false)
        try await withWritableFile { handle, _ in
            let request = DownloadRequest(team: Self.team, fileId: Self.fileID, path: "/tmp/out")
            let ctx = context(transport, file: handle, download: { _, _, _, _, _, _, _ in
                stubCalled.withLock { $0 = true }
                return 0
            })
            await #expect(throws: RemoteError.fileRejected(reason: "not_downloadable")) {
                _ = try await request.run(in: ctx)
            }
        }
        #expect(!stubCalled.withLock { $0 })
    }

    @Test func rejectsOversizedFileBeforeCallingStub() async throws {
        let json = """
            {"ok":true,"file":{"id":"\(Self.fileID)","name":"big.bin","size":1025,
            "url_private_download":"\(Self.downloadURL)"}}
            """
        let transport = StubTransport([response(json)])
        let stubCalled = OSAllocatedUnfairLock(initialState: false)
        try await withWritableFile { handle, _ in
            let request = DownloadRequest(team: Self.team, fileId: Self.fileID, path: "/tmp/big.bin", maxSize: 1024)
            let ctx = context(transport, file: handle, download: { _, _, _, _, _, _, _ in
                stubCalled.withLock { $0 = true }
                return 0
            })
            await #expect(throws: RemoteError.fileRejected(reason: "too_large")) {
                _ = try await request.run(in: ctx)
            }
        }
        #expect(!stubCalled.withLock { $0 })
    }

    @Test(arguments: [
        #"{"ok":true,"file":{"id":"F012AB3CDE4","channels":["C00000001","C00000002"],"url_private_download":"https://files.slack.com/x"}}"#,
        #"{"ok":true,"file":{"id":"F012AB3CDE4","groups":["G00000001"],"url_private_download":"https://files.slack.com/x"}}"#,
        #"{"ok":true,"file":{"id":"F012AB3CDE4","ims":["D00000001"],"url_private_download":"https://files.slack.com/x"}}"#,
        #"{"ok":true,"file":{"id":"F012AB3CDE4","shares":{"public":{"C00000002":[{"ts":"1700000000.000100"}]}},"url_private_download":"https://files.slack.com/x"}}"#,
        #"{"ok":true,"file":{"id":"F012AB3CDE4","shares":{"private":{"G00000001":[{"ts":"1700000000.000100"}]}},"url_private_download":"https://files.slack.com/x"}}"#,
    ])
    func deniesFileSharedInBlockedConversation(_ json: String) async throws {
        let policy = AccessPolicy(workspaces: [
            Self.team: .init(access: .full, conversations: [
                Self.blockedChannel: .init(access: .blocked),
                Self.privateGroup: .init(access: .blocked),
                Self.dmChannel: .init(access: .blocked),
            ]),
        ])
        let transport = StubTransport([response(json)])
        let stubCalled = OSAllocatedUnfairLock(initialState: false)
        try await withWritableFile { handle, _ in
            let request = DownloadRequest(team: Self.team, fileId: Self.fileID, path: "/tmp/secret.pdf")
            let ctx = context(transport, file: handle, policy: policy, download: { _, _, _, _, _, _, _ in
                stubCalled.withLock { $0 = true }
                return 0
            })
            do {
                _ = try await request.run(in: ctx)
                Issue.record("Expected policy_denied")
            } catch let error as RemoteError {
                guard case .policyDenied(let reason, let team, let conversation) = error else {
                    Issue.record("Unexpected error: \(error)")
                    return
                }
                #expect(reason == .conversationBlocked)
                #expect(team == Self.team)
                #expect(conversation != nil)
            }
        }
        #expect(!stubCalled.withLock { $0 })
    }

    @Test func allowsFileSharedOnlyInReadOnlyConversation() async throws {
        let policy = AccessPolicy(workspaces: [
            Self.team: .init(access: .readOnly, conversations: [
                Self.channel: .init(access: .readOnly),
            ]),
        ])
        let json = """
            {"ok":true,"file":{"id":"\(Self.fileID)","name":"report.pdf","size":4,
            "channels":["\(Self.channel.rawValue)"],"url_private_download":"\(Self.downloadURL)"}}
            """
        let transport = StubTransport([response(json)])
        try await withWritableFile { handle, _ in
            let request = DownloadRequest(team: Self.team, fileId: Self.fileID, path: "/tmp/report.pdf")
            let receipt = try await request.run(in: context(transport, file: handle, policy: policy,
                                                            download: { _, _, _, target, _, _, _ in
                try target.write(contentsOf: Data("abcd".utf8))
                return 4
            }))
            #expect(receipt.size == 4)
        }
    }

    @Test func deniesLockedWorkspaceBeforeCallingSlack() async throws {
        let policy = AccessPolicy(workspaces: [Self.team: .init(access: .locked)])
        let transport = StubTransport([])
        let stubCalled = OSAllocatedUnfairLock(initialState: false)
        try await withWritableFile { handle, _ in
            let request = DownloadRequest(team: Self.team, fileId: Self.fileID, path: "/tmp/out")
            let ctx = context(transport, file: handle, policy: policy, download: { _, _, _, _, _, _, _ in
                stubCalled.withLock { $0 = true }
                return 0
            })
            await #expect(throws: RemoteError.policyDenied(reason: .workspaceLocked, team: Self.team, conversation: nil)) {
                _ = try await request.run(in: ctx)
            }
        }
        #expect(await transport.calls.isEmpty)
        #expect(!stubCalled.withLock { $0 })
    }

    @Test func rejectsReadOnlyDescriptorBeforeCallingSlack() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("download-ro-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: url.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: url) }
        let readOnly = try FileHandle(forReadingFrom: url)
        defer { try? readOnly.close() }

        let transport = StubTransport([])
        let request = DownloadRequest(team: Self.team, fileId: Self.fileID, path: "/tmp/out")
        await #expect(throws: RemoteError.fileRejected(reason: "unwritable")) {
            _ = try await request.run(in: context(transport, file: readOnly))
        }
        #expect(await transport.calls.isEmpty)
    }

    @Test(arguments: ["", "F", "F1", "C0123ABCD", "f0123abcd", "F0123\n", "F0123-ABC"])
    func rejectsInvalidFileID(_ badID: String) async throws {
        let transport = StubTransport([])
        try await withWritableFile { handle, _ in
            let request = DownloadRequest(team: Self.team, fileId: badID, path: "/tmp/out")
            await #expect(throws: RemoteError.fileRejected(reason: "invalid_id")) {
                _ = try await request.run(in: context(transport, file: handle))
            }
        }
        #expect(await transport.calls.isEmpty)
    }

    @Test func describesDownloadActivityForSuccessAndFailure() {
        let request = DownloadRequest(team: Self.team, fileId: Self.fileID, path: "/tmp/report.pdf")
        let receipt = DownloadRequest.Receipt(
            team: Self.team, fileId: Self.fileID, name: "report.pdf", title: "Q3 report",
            mimetype: "application/pdf", size: 24_000, path: "/tmp/report.pdf"
        )
        let ok = request.describe(receipt, config: nil)
        #expect(ok.kind == .read)
        #expect(ok.conversation == nil)
        #expect(ok.summary == "Downloaded report.pdf (24 KB)")
        #expect(ok.resultJSON?.contains(#""fileId":"F012AB3CDE4""#) == true)

        let failed = request.describe(nil, config: nil)
        #expect(failed == ActivityDescription(kind: .read, conversation: nil, summary: "Download \(Self.fileID)"))
    }

    // MARK: - CLI destination and atomic placement tests

    @Test func destinationChecksExistDirectoryMissingParentAndSymlink() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("download-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Directory is always rejected, even with --force.
        #expect(throws: RemoteError.fileRejected(reason: "is_directory")) {
            _ = try DownloadDestination.prepare(path: dir.path, force: false)
        }
        #expect(throws: RemoteError.fileRejected(reason: "is_directory")) {
            _ = try DownloadDestination.prepare(path: dir.path, force: true)
        }

        // Missing parent directory is rejected.
        let missingParent = dir.appendingPathComponent("missing/report.pdf").path
        #expect(throws: RemoteError.fileRejected(reason: "unwritable")) {
            _ = try DownloadDestination.prepare(path: missingParent, force: false)
        }

        // Existing file without --force fails with exists and is untouched.
        let existing = dir.appendingPathComponent("existing.txt")
        try Data("original".utf8).write(to: existing)
        #expect(throws: RemoteError.fileRejected(reason: "exists")) {
            _ = try DownloadDestination.prepare(path: existing.path, force: false)
        }
        #expect(try Data(contentsOf: existing) == Data("original".utf8))

        // Existing file with --force is replaced atomically.
        let preparedForce = try DownloadDestination.prepare(path: existing.path, force: true)
        let forceName = URL(fileURLWithPath: preparedForce.tempPath).lastPathComponent
        #expect(forceName.hasPrefix(".slack-remote-download."))
        let forceHandle = FileHandle(fileDescriptor: preparedForce.descriptor, closeOnDealloc: true)
        try forceHandle.write(contentsOf: Data("replaced".utf8))
        try DownloadDestination.commit(descriptor: preparedForce.descriptor, tempPath: preparedForce.tempPath,
                                       destination: existing.path, force: true)
        try forceHandle.close()
        #expect(try Data(contentsOf: existing) == Data("replaced".utf8))
        #expect(!FileManager.default.fileExists(atPath: preparedForce.tempPath))

        // Symlink counts as existing without --force, and is replaced (not followed) with --force.
        let targetFile = dir.appendingPathComponent("target.txt")
        try Data("keep-me".utf8).write(to: targetFile)
        let link = dir.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: targetFile)
        #expect(throws: RemoteError.fileRejected(reason: "exists")) {
            _ = try DownloadDestination.prepare(path: link.path, force: false)
        }
        let preparedLink = try DownloadDestination.prepare(path: link.path, force: true)
        let linkHandle = FileHandle(fileDescriptor: preparedLink.descriptor, closeOnDealloc: true)
        try linkHandle.write(contentsOf: Data("new-file".utf8))
        try DownloadDestination.commit(descriptor: preparedLink.descriptor, tempPath: preparedLink.tempPath,
                                       destination: link.path, force: true)
        try linkHandle.close()
        var linkStat = stat()
        #expect(lstat(link.path, &linkStat) == 0 && linkStat.st_mode & S_IFMT == S_IFREG)
        #expect(try Data(contentsOf: link) == Data("new-file".utf8))
        #expect(try Data(contentsOf: targetFile) == Data("keep-me".utf8))
    }

    @Test func commitWithoutForceRefusesConcurrentFileCreation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("download-race-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let destination = dir.appendingPathComponent("race.pdf")
        let prepared = try DownloadDestination.prepare(path: destination.path, force: false)
        defer {
            close(prepared.descriptor)
            unlink(prepared.tempPath)
        }
        // Simulate another process creating the destination mid-download.
        try Data("competitor".utf8).write(to: destination)

        #expect(throws: RemoteError.fileRejected(reason: "exists")) {
            try DownloadDestination.commit(descriptor: prepared.descriptor, tempPath: prepared.tempPath,
                                           destination: destination.path, force: false)
        }
        #expect(try Data(contentsOf: destination) == Data("competitor".utf8))
    }
}
