import Foundation
@testable import SlackRemoteCore
import Testing

struct ActivityLogTests {
    private static let teamA = TeamID("T0123ABCD")!
    private static let teamB = TeamID("T0999ZZZZ")!
    private static let userA = UserID("U0123ABCD")!
    private static let channel = ConversationID("C0123ABCD")!
    private static let dm = ConversationID("D0123ABCD")!

    // MARK: - ActivityLog SQLite storage

    @Test func recordReadBackOrderPagingAndReopen() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("activity.sqlite")

        let base = Date(timeIntervalSince1970: 1_700_000_000)
        do {
            let log = try ActivityLog(url: url)

            // File and WAL/SHM sidecars are created 0600.
            let dbMode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            #expect(dbMode == 0o600)

            for index in 1...5 {
                let entry = ActivityLog.Entry(
                    startedAt: base.addingTimeInterval(Double(index * 10)),
                    durationMs: index * 100,
                    clientName: "claude",
                    clientPID: Int32(48_000 + index),
                    command: index == 5 ? "reply" : "read",
                    kind: index == 5 ? .write : .read,
                    teamID: Self.teamA,
                    teamName: "Acme",
                    userID: Self.userA,
                    userName: "Ana Ruiz",
                    conversationID: Self.channel,
                    conversationName: "ops",
                    summary: "Entry \(index)",
                    approval: index == 5 ? .approved : nil,
                    status: index == 4 ? 16 : 0,
                    errorCode: index == 4 ? "policy_denied" : nil,
                    requestJSON: #"{"index":\#(index)}"#,
                    resultJSON: index == 5 ? #"{"sent":true}"# : nil
                )
                try await log.record(entry)
            }

            for suffix in ["-wal", "-shm"] {
                let sidecar = url.path + suffix
                if FileManager.default.fileExists(atPath: sidecar) {
                    let mode = try FileManager.default.attributesOfItem(atPath: sidecar)[.posixPermissions] as? Int
                    #expect(mode == 0o600, "Expected \(suffix) to be 0600")
                }
            }

            // Newest first and `before` cursor paging.
            let page1 = try await log.entries(.init(limit: 2))
            #expect(page1.map(\.summary) == ["Entry 5", "Entry 4"])
            #expect(page1[0].approval == .approved)
            #expect(page1[0].resultJSON == #"{"sent":true}"#)
            #expect(page1[0].clientName == "claude")
            #expect(page1[0].clientPID == 48_005)
            #expect(page1[1].status == 16)
            #expect(page1[1].errorCode == "policy_denied")
            #expect(page1[1].resultJSON == nil)

            let page2 = try await log.entries(.init(before: page1.last?.id, limit: 2))
            #expect(page2.map(\.summary) == ["Entry 3", "Entry 2"])

            let page3 = try await log.entries(.init(before: page2.last?.id, limit: 2))
            #expect(page3.map(\.summary) == ["Entry 1"])
        }

        // Reopening a version 1 database keeps all rows.
        let reopened = try ActivityLog(url: url)
        let all = try await reopened.entries()
        #expect(all.count == 5)
        #expect(all.first?.summary == "Entry 5")
        #expect(all.last?.summary == "Entry 1")
    }

    @Test func filtersByTeamKindAndEscapedTextAndListsDistinctTeams() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = try ActivityLog(url: dir.appendingPathComponent("activity.sqlite"))
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        try await log.record(.init(
            startedAt: now,
            durationMs: 50,
            clientName: "codex",
            clientPID: 1001,
            command: "send",
            kind: .write,
            teamID: Self.teamA,
            teamName: "Acme Old",
            userID: Self.userA,
            userName: "Ana",
            conversationID: Self.channel,
            conversationName: "deploy_alerts",
            summary: #"Posted: "100% done""#,
            status: 0,
            requestJSON: #"{"send":{"text":"100% done"}}"#
        ))
        try await log.record(.init(
            startedAt: now.addingTimeInterval(10),
            durationMs: 30,
            clientName: "claude",
            clientPID: 1002,
            command: "read",
            kind: .read,
            teamID: Self.teamA,
            teamName: "Acme",
            userID: Self.userA,
            userName: "Ana",
            conversationID: Self.channel,
            conversationName: "general",
            summary: "Read 20 messages",
            status: 0,
            requestJSON: #"{"read":{"limit":20}}"#
        ))
        try await log.record(.init(
            startedAt: now.addingTimeInterval(20),
            durationMs: 40,
            clientName: "Terminal",
            clientPID: 1003,
            command: "channels",
            kind: .read,
            teamID: Self.teamB,
            teamName: "Beta",
            userID: Self.userA,
            userName: "Ana",
            summary: "Listed 10 channels",
            status: 0,
            requestJSON: #"{"channels":{"source":"member"}}"#
        ))

        // Distinct teams list uses latest team name and sorts alphabetically.
        let teams = try await log.teams()
        #expect(teams.count == 2)
        #expect(teams[0].id == Self.teamA && teams[0].name == "Acme")
        #expect(teams[1].id == Self.teamB && teams[1].name == "Beta")

        // Filter by team and kind.
        let teamAReads = try await log.entries(.init(team: Self.teamA, kind: .read))
        #expect(teamAReads.map(\.command) == ["read"])

        // Filter by text with SQL LIKE wildcards `%` and `_` escaped.
        let percentMatches = try await log.entries(.init(text: "100%"))
        #expect(percentMatches.map(\.command) == ["send"])

        let underscoreMatches = try await log.entries(.init(text: "deploy_alerts"))
        #expect(underscoreMatches.map(\.command) == ["send"])

        // Ensure `_` does not act as a single-character wildcard matching `deployXalerts` or `general`.
        let literalUnderscore = try await log.entries(.init(text: "_"))
        #expect(literalUnderscore.map(\.command) == ["send"])

        // Matches client_name and request_json too.
        #expect(try await log.entries(.init(text: "codex")).map(\.command) == ["send"])
        #expect(try await log.entries(.init(text: #""source":"member""#)).map(\.command) == ["channels"])
    }

    @Test func pruneRemovesOnlyOldRowsAndClearWipesDatabaseAndWAL() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("activity.sqlite")
        let log = try ActivityLog(url: url)

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let canary = "UNIQUE_CLEAR_CANARY_PAYLOAD_987654321"

        try await log.record(.init(
            startedAt: now.addingTimeInterval(-10 * 86_400),
            durationMs: 10,
            command: "send",
            kind: .write,
            summary: "Old entry",
            status: 0,
            requestJSON: #"{"text":"old"}"#
        ))
        try await log.record(.init(
            startedAt: now,
            durationMs: 15,
            command: "send",
            kind: .write,
            summary: #"Posted: "\#(canary)""#,
            status: 0,
            requestJSON: #"{"text":"\#(canary)"}"#,
            resultJSON: #"{"ts":"1700000000.000100"}"#
        ))

        try await log.prune(olderThan: now.addingTimeInterval(-5 * 86_400))
        let afterPrune = try await log.entries()
        #expect(afterPrune.count == 1)
        #expect(afterPrune[0].summary.contains(canary))

        try await log.clear()
        #expect(try await log.entries().isEmpty)

        // Verify neither the main SQLite file nor the WAL still holds the cleared canary bytes.
        let canaryBytes = Data(canary.utf8)
        let dbBytes = try Data(contentsOf: url)
        #expect(dbBytes.range(of: canaryBytes) == nil)
        let walURL = URL(fileURLWithPath: url.path + "-wal")
        if FileManager.default.fileExists(atPath: walURL.path) {
            let walBytes = try Data(contentsOf: walURL)
            #expect(walBytes.range(of: canaryBytes) == nil)
        }
    }

    @Test func rejectsLoosePermissionsAndSymlinks() throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("activity.sqlite")

        _ = try ActivityLog(url: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        #expect(throws: ActivityLog.Failure.invalidPermissions) {
            _ = try ActivityLog(url: url)
        }

        let symlinkURL = dir.appendingPathComponent("link.sqlite")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: url)
        #expect(throws: ActivityLog.Failure.invalidPermissions) {
            _ = try ActivityLog(url: symlinkURL)
        }
    }

    // MARK: - Slack destinations

    @Test func slackURLUsesRecordedDestinationAndTargetsThePostedMessage() throws {
        let sent = SendRequest(target: .named("renamed-destination"), text: "Updated")
        let sentReceipt = MessageReceipt(team: Self.teamA, conversation: Self.channel,
                                         thread: nil, ts: "1700000000.000100")
        let sendEntry = try loggedEntry(.send(sent), command: "send",
                                        resultJSON: sent.describe(.completed(sentReceipt), config: nil).resultJSON)
        #expect(sendEntry.slackURL?.absoluteString ==
                "slack://channel?team=T0123ABCD&id=C0123ABCD&message=1700000000.000100")

        let reply = ReplyRequest(target: sent.target, thread: sentReceipt.ts, text: "Done")
        let replyReceipt = MessageReceipt(team: Self.teamA, conversation: Self.channel,
                                          thread: reply.thread, ts: "1700000005.000200")
        let replyEntry = try loggedEntry(.reply(reply), command: "reply",
                                         resultJSON: reply.describe(.completed(replyReceipt), config: nil).resultJSON)
        #expect(replyEntry.slackURL?.absoluteString ==
                "slack://channel?team=T0123ABCD&id=C0123ABCD&message=1700000005.000200&thread_ts=1700000000.000100")
    }

    @Test func slackURLTargetsTheReactedMessage() throws {
        let destination = Destination(team: Self.teamA, conversation: Self.channel)
        let reaction = ReactRequest(target: .explicit(destination), ts: "1700000005.000200", emoji: "tada")
        let receipt = ReactRequest.Receipt(team: Self.teamA, conversation: Self.channel,
                                           ts: reaction.ts, emoji: reaction.emoji, alreadyReacted: false)
        let entry = try loggedEntry(.react(reaction), command: "react",
                                    resultJSON: reaction.describe(.completed(receipt), config: nil).resultJSON)
        #expect(entry.slackURL?.absoluteString ==
                "slack://channel?team=T0123ABCD&id=C0123ABCD&message=1700000005.000200")
    }

    @Test(arguments: ["1700000005.000200", nil] as [String?])
    func slackURLTargetsTheUploadShareOrItsThread(shareTimestamp: String?) throws {
        let destination = Destination(team: Self.teamA, conversation: Self.channel)
        let upload = UploadRequest(target: .explicit(destination), fileName: "report.pdf", thread: "1700000000.000100")
        let receipt = UploadRequest.Receipt(team: Self.teamA, conversation: Self.channel, thread: upload.thread,
                                            fileId: "F0123", fileName: upload.fileName, size: 120_000, ts: shareTimestamp)
        let entry = try loggedEntry(.upload(upload), command: "upload",
                                    resultJSON: upload.describe(.completed(receipt), config: nil).resultJSON)
        let message = shareTimestamp.map { "&message=\($0)" } ?? ""
        #expect(entry.slackURL?.absoluteString ==
                "slack://channel?team=T0123ABCD&id=C0123ABCD\(message)&thread_ts=1700000000.000100")
    }

    @Test func slackURLTargetsTheConversationOrReadThread() throws {
        let channel = Destination(team: Self.teamA, conversation: Self.channel)
        let channelEntry = try loggedEntry(.read(.init(destination: channel)), command: "read")
        #expect(channelEntry.slackURL?.absoluteString == "slack://channel?team=T0123ABCD&id=C0123ABCD")

        let dm = Destination(team: Self.teamB, conversation: Self.dm)
        let dmEntry = try loggedEntry(.read(.init(destination: dm)), command: "read", team: dm.team,
                                      conversation: dm.conversation)
        #expect(dmEntry.slackURL?.absoluteString == "slack://channel?team=T0999ZZZZ&id=D0123ABCD")

        let thread = ReadRequest(destination: channel, thread: "1700000000.000100")
        let threadEntry = try loggedEntry(.read(thread), command: "read")
        #expect(threadEntry.slackURL?.absoluteString ==
                "slack://channel?team=T0123ABCD&id=C0123ABCD&thread_ts=1700000000.000100")

        let invalidThread = ReadRequest(destination: channel, thread: "1700000000")
        let invalidEntry = try loggedEntry(.read(invalidThread), command: "read")
        #expect(invalidEntry.slackURL == channelEntry.slackURL)
    }

    @Test func slackURLFallsBackForPreviewsFailuresAndMissingOrMalformedReceipts() throws {
        let destination = Destination(team: Self.teamA, conversation: Self.channel)
        let reply = ReplyRequest(target: .explicit(destination), thread: "1700000000.000100", text: "Done")
        let dryRun = ReplyRequest(target: reply.target, thread: reply.thread, text: reply.text, dryRun: true)
        let preview = WritePreview(team: Self.teamA, conversation: Self.channel, conversationName: "ops",
                                   account: .init(user: Self.userA, userName: "Ana"), plan: ["Post a reply"])
        let receipt = MessageReceipt(team: Self.teamA, conversation: Self.channel,
                                     thread: reply.thread, ts: "1700000005.000200")
        let invalidReceipt = MessageReceipt(team: Self.teamA, conversation: Self.channel,
                                            thread: reply.thread, ts: "1700000005")
        let entries = try [
            loggedEntry(.reply(dryRun), command: "reply",
                        resultJSON: dryRun.describe(.dryRun(preview), config: nil).resultJSON),
            loggedEntry(.reply(reply), command: "reply", status: 1,
                        resultJSON: reply.describe(.completed(receipt), config: nil).resultJSON),
            loggedEntry(.reply(reply), command: "reply"),
            loggedEntry(.reply(reply), command: "reply", resultJSON: #"{"ts":[]}"#),
            loggedEntry(.reply(reply), command: "reply",
                        resultJSON: reply.describe(.completed(invalidReceipt), config: nil).resultJSON),
        ]
        for entry in entries {
            #expect(entry.slackURL?.absoluteString == "slack://channel?team=T0123ABCD&id=C0123ABCD")
        }
    }

    @Test func slackURLRequiresBothRecordedIDs() throws {
        let request = SlackRemoteCore.Operation.read(.init(destination: .init(team: Self.teamA, conversation: Self.channel)))
        #expect(try loggedEntry(request, command: "read", team: nil).slackURL == nil)
        #expect(try loggedEntry(request, command: "read", conversation: nil).slackURL == nil)
    }

    private func loggedEntry(_ request: SlackRemoteCore.Operation, command: String, team: TeamID? = ActivityLogTests.teamA,
                             conversation: ConversationID? = ActivityLogTests.channel, status: Int32 = 0,
                             resultJSON: String? = nil) throws -> ActivityLog.Entry {
        let requestJSON = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        return ActivityLog.Entry(startedAt: Date(), durationMs: 10, command: command,
                                 kind: command == "read" ? .read : .write, teamID: team, conversationID: conversation,
                                 summary: "Thread 1700000000.000100", status: status, requestJSON: requestJSON,
                                 resultJSON: resultJSON)
    }

    // MARK: - Operation descriptions

    @Test func describesEveryOperationForSuccessAndFailure() throws {
        let dest = Destination(team: Self.teamA, conversation: Self.channel)
        var config = Config()
        config.destinations["notes"] = dest
        let threadTs = "1700000400.000100"
        let longText = String(repeating: "a", count: 140)
        let truncated120 = String(repeating: "a", count: 119) + "…"
        #expect(truncated120.count == 120)

        // read (channel & thread) — no message text, no resultJSON
        let rawMessage = try JSONDecoder().decode(
            SlackMessage.self,
            from: Data(#"{"ts":"1700000400.000100","text":"SECRET_READ_TEXT"}"#.utf8)
        )
        let sampleMessage = Message(rawMessage, names: [:], viewer: Self.userA)
        let readResult = ReadResult(
            team: Self.teamA, conversation: Self.channel, thread: nil, complete: true,
            stopReason: .endOfList, pages: 1, oldestTs: threadTs, newestTs: threadTs,
            readAt: "2026-01-01T00:00:00Z", messages: [sampleMessage, sampleMessage]
        )
        let readOp = ReadRequest(destination: dest)
        let readOK = readOp.describe(readResult, config: config)
        #expect(readOK == ActivityDescription(kind: .read, conversation: Self.channel, summary: "Read 2 messages"))
        #expect(!readOK.summary.contains("SECRET_READ_TEXT"))
        #expect(readOK.resultJSON == nil)
        #expect(readOp.describe(nil, config: config) ==
            ActivityDescription(kind: .read, conversation: Self.channel, summary: "Read messages"))

        let threadOp = ReadRequest(destination: dest, thread: threadTs)
        #expect(threadOp.describe(readResult, config: config).summary == "Read thread \(threadTs) (2 messages)")
        #expect(threadOp.describe(nil, config: config).summary == "Read thread \(threadTs)")

        // search (messages & files, truncated query)
        let searchOp = SearchRequest(query: longText, type: .messages, team: Self.teamA, channel: Self.channel)
        let searchResult = SearchResult(
            team: Self.teamA, type: .messages, query: longText, total: 1, complete: true,
            stopReason: .endOfList, pages: 1, results: []
        )
        let searchOK = searchOp.describe(searchResult, config: config)
        #expect(searchOK.kind == .read)
        #expect(searchOK.conversation == Self.channel)
        #expect(searchOK.summary == #"Searched messages for "\#(truncated120)" (0 results)"#)
        #expect(searchOK.resultJSON == nil)
        #expect(searchOp.describe(nil, config: config).summary == #"Searched messages for "\#(truncated120)""#)

        let fileSearch = SearchRequest(query: "deploy", type: .files)
        #expect(fileSearch.describe(nil, config: config).summary == #"Searched files for "deploy""#)

        // channels, members, people
        let channelsResult = ChannelsResult(team: Self.teamA, source: .member, complete: true,
                                            stopReason: .endOfList, pages: 1, channels: [])
        #expect(ChannelsRequest().describe(channelsResult, config: config) ==
            ActivityDescription(kind: .read, summary: "Listed 0 channels"))
        #expect(ChannelsRequest().describe(nil, config: config) ==
            ActivityDescription(kind: .read, summary: "Listed channels"))

        let membersResult = MembersResult(team: Self.teamA, conversation: Self.channel, complete: true,
                                          stopReason: .endOfList, pages: 1,
                                          members: [.init(user: Self.userA, name: "Ana")])
        #expect(MembersRequest(destination: dest).describe(membersResult, config: config) ==
            ActivityDescription(kind: .read, conversation: Self.channel, summary: "Listed 1 member"))
        #expect(MembersRequest(destination: dest).describe(nil, config: config) ==
            ActivityDescription(kind: .read, conversation: Self.channel, summary: "Listed members"))

        let peopleResult = PeopleResult(team: Self.teamA, complete: true, stopReason: .endOfList, pages: 1, people: [])
        #expect(PeopleRequest().describe(peopleResult, config: config) ==
            ActivityDescription(kind: .read, summary: "Listed 0 people"))
        #expect(PeopleRequest().describe(nil, config: config) ==
            ActivityDescription(kind: .read, summary: "Listed people"))

        // watch
        let watchSingle = WatchRequest(filter: .init(targets: [.named("notes")]))
        #expect(watchSingle.describe(WatchSummary(matched: 14), config: config) ==
            ActivityDescription(kind: .read, conversation: Self.channel, summary: "Watched events (14 matched)"))
        #expect(watchSingle.describe(nil, config: config) ==
            ActivityDescription(kind: .read, conversation: Self.channel, summary: "Watched events"))
        let watchBroad = WatchRequest(filter: .init(dm: true))
        #expect(watchBroad.describe(WatchSummary(matched: 0), config: config).conversation == nil)

        // send (normal, truncation, dry run)
        let sendReceipt = MessageReceipt(team: Self.teamA, conversation: Self.channel, thread: nil, ts: threadTs)
        let sendOp = SendRequest(target: .named("notes"), text: longText)
        let sendOK = sendOp.describe(.completed(sendReceipt), config: config)
        #expect(sendOK.kind == .write)
        #expect(sendOK.conversation == Self.channel)
        #expect(sendOK.summary == #"Posted: "\#(truncated120)""#)
        #expect(sendOK.resultJSON?.contains(threadTs) == true)
        let sendFail = sendOp.describe(nil, config: config)
        #expect(sendFail.summary == sendOK.summary)
        #expect(sendFail.conversation == Self.channel)
        #expect(sendFail.resultJSON == nil)

        let preview = WritePreview(
            team: Self.teamA,
            conversation: Self.channel,
            conversationName: "notes",
            account: .init(user: Self.userA, userName: "Ana"),
            plan: ["post message (2 characters)"]
        )
        let sendDry = SendRequest(target: .named("notes"), text: "hi", dryRun: true)
        let sendDryOK = sendDry.describe(.dryRun(preview), config: config)
        #expect(sendDryOK.summary == "Dry run: post message (2 characters)")
        #expect(sendDryOK.conversationName == "notes")
        #expect(sendDryOK.resultJSON?.contains(#""dryRun":true"#) == true)
        #expect(sendDry.describe(nil, config: config).summary == "Dry run: send")

        // reply (with and without broadcast, dry run)
        let replyOp = ReplyRequest(target: .explicit(dest), thread: threadTs, text: "Deploy finished",
                                   alsoSendToChannel: true)
        #expect(replyOp.describe(nil, config: config).summary ==
            #"Replied in thread \#(threadTs): "Deploy finished", also to channel"#)
        let replyPlain = ReplyRequest(target: .explicit(dest), thread: threadTs, text: "Deploy finished")
        #expect(replyPlain.describe(nil, config: config).summary ==
            #"Replied in thread \#(threadTs): "Deploy finished""#)
        #expect(ReplyRequest(target: .explicit(dest), thread: threadTs, text: "hi", dryRun: true)
            .describe(nil, config: config).summary == "Dry run: reply")

        // react (normal & dry run)
        let reactOp = ReactRequest(target: .explicit(dest), ts: threadTs, emoji: "tada")
        let reactReceipt = ReactRequest.Receipt(team: Self.teamA, conversation: Self.channel,
                                                ts: threadTs, emoji: "tada", alreadyReacted: false)
        let reactOK = reactOp.describe(.completed(reactReceipt), config: config)
        #expect(reactOK.summary == "Reacted :tada: to \(threadTs)")
        #expect(reactOK.resultJSON?.contains(#""emoji":"tada""#) == true)
        #expect(reactOp.describe(nil, config: config).summary == "Reacted :tada: to \(threadTs)")
        #expect(ReactRequest(target: .explicit(dest), ts: threadTs, emoji: "tada", dryRun: true)
            .describe(nil, config: config).summary == "Dry run: react")

        // upload (normal & dry run)
        let uploadOp = UploadRequest(target: .explicit(dest), fileName: "report.pdf")
        let uploadReceipt = UploadRequest.Receipt(team: Self.teamA, conversation: Self.channel, thread: nil,
                                                  fileId: "F0123", fileName: "report.pdf", size: 120_000, ts: threadTs)
        let uploadOK = uploadOp.describe(.completed(uploadReceipt), config: config)
        #expect(uploadOK.summary == "Uploaded report.pdf (120 KB)")
        #expect(uploadOK.resultJSON?.contains(#""fileId":"F0123""#) == true)
        #expect(uploadOp.describe(nil, config: config).summary == "Uploaded report.pdf")
        #expect(UploadRequest(target: .explicit(dest), fileName: "report.pdf", dryRun: true)
            .describe(nil, config: config).summary == "Dry run: upload")

        // accounts
        #expect(AccountsAddRequest(wait: true).describe(.init(opened: true, added: [Self.teamA, Self.teamB]), config: nil) ==
            ActivityDescription(kind: .account, summary: "Added workspaces T0123ABCD, T0999ZZZZ"))
        #expect(AccountsAddRequest(wait: true).describe(.init(opened: true, added: [Self.teamA]), config: nil) ==
            ActivityDescription(kind: .account, summary: "Added workspace T0123ABCD"))
        #expect(AccountsAddRequest().describe(nil, config: nil) ==
            ActivityDescription(kind: .account, summary: "Added account"))
        #expect(AccountsRemoveRequest(id: AccountID()).describe(nil, config: nil) ==
            ActivityDescription(kind: .account, summary: "Removed account"))
        #expect(AccountsListRequest().describe(nil, config: nil) ==
            ActivityDescription(kind: .account, summary: "Listed accounts"))

        // system
        #expect(WhoamiRequest().describe(nil, config: nil) ==
            ActivityDescription(kind: .system, summary: "Checked identity"))
        #expect(DoctorRequest().describe(nil, config: nil) ==
            ActivityDescription(kind: .system, summary: "Ran doctor"))
    }

    // MARK: - Client process resolution

    @Test func clientProcessSkipsShellsAndStopsAfterSixLevels() {
        let parents: [Int32: Int32] = [
            100: 99,  // slack-remote -> zsh
            99: 98,   // zsh -> env
            98: 97,   // env -> timeout
            97: 96,   // timeout -> claude
            96: 1,    // claude -> launchd
        ]
        let names: [Int32: String] = [
            100: "slack-remote",
            99: "zsh",
            98: "env",
            97: "timeout",
            96: "claude",
            1: "launchd",
        ]
        let resolved = ClientProcess.resolve(peerPID: 100, parentOf: { parents[$0] }, nameOf: { names[$0] })
        #expect(resolved == ClientProcess(pid: 96, name: "claude"))

        // Direct non-skipped caller is returned immediately.
        let direct = ClientProcess.resolve(peerPID: 96, parentOf: { parents[$0] }, nameOf: { names[$0] })
        #expect(direct == ClientProcess(pid: 96, name: "claude"))

        // Chain deeper than 6 levels of shells stops before reaching level 7.
        let deepParents: [Int32: Int32] = [10: 9, 9: 8, 8: 7, 7: 6, 6: 5, 5: 4, 4: 3, 3: 2]
        let deepNames: [Int32: String] = [
            10: "slack-remote", 9: "sh", 8: "bash", 7: "zsh", 6: "fish", 5: "dash", 4: "xargs", 3: "codex",
        ]
        let capped = ClientProcess.resolve(peerPID: 10, parentOf: { deepParents[$0] }, nameOf: { deepNames[$0] })
        #expect(capped == ClientProcess(pid: 4, name: "xargs"))

        // Invalid or unresolvable PID returns nil.
        #expect(ClientProcess.resolve(peerPID: 0, parentOf: { _ in nil }, nameOf: { _ in nil }) == nil)
        #expect(ClientProcess.resolve(peerPID: 42, parentOf: { _ in nil }, nameOf: { _ in nil }) == nil)
    }

    // MARK: - Retention settings

    @Test func retentionSettingsDecodeDefaultAndPersistForever() throws {
        // Older settings.json without activityRetentionDays defaults to 30 days.
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"version":1}"#.utf8))
        #expect(legacy.activityRetentionDays == 30)

        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("settings.json")

        // Explicit nil ("Forever") persists as null and decodes back as nil, not 30.
        let forever = AppSettings(activityRetentionDays: nil)
        try forever.save(to: url)
        let loadedForever = try AppSettings.load(from: url)
        #expect(loadedForever.activityRetentionDays == nil)
        #expect(loadedForever == forever)

        // Positive integer round-trips.
        let sevenDays = AppSettings(activityRetentionDays: 7)
        try sevenDays.save(to: url)
        #expect(try AppSettings.load(from: url).activityRetentionDays == 7)

        // Non-positive retention fails closed.
        #expect(throws: RemoteError.configInvalid) {
            try AppSettings(activityRetentionDays: 0).save(to: url)
        }
        #expect(throws: RemoteError.configInvalid) {
            try AppSettings(activityRetentionDays: -5).save(to: url)
        }
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("activity-log-\(UUID().uuidString)", isDirectory: true)
    }
}
