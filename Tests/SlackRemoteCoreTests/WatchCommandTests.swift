import ArgumentParser
import Foundation
@testable import slack_remote
import Testing

struct WatchCommandTests {
    private static let since = "1700000000.000000"

    @Test(arguments: [["--dm"], ["--mentions"], ["--all"], ["--dest", "inbox", "--dm"], ["--dest", "inbox", "--mentions"]])
    func rejectsSinceWithBroadScopes(_ scope: [String]) {
        do {
            _ = try Watch.parse(scope + ["--since", Self.since])
            Issue.record("Expected --since to reject a broad scope")
        } catch {
            #expect(Watch.message(for: error).contains("--since requires"))
        }
    }

    @Test func acceptsSinceInANamedThread() throws {
        let watch = try Watch.parse(["--dest", "inbox", "--since", Self.since, "--thread", Self.since])
        #expect(watch.since == Self.since)
    }

    @Test func handlerGetsTheOriginalLineAndOnlyEventMetadataInEnvironment() throws {
        let json = #"{"type":"message","team":"T012345678","conversation":"C012345678","ts":"1700000000.000001","threadTs":"1700000000.000000","user":"U012345678","text":"hi\nthere"}"#
        let line = Data((json + "\n").utf8)
        let input = try WatchCommandInput(line: line)
        #expect(input.line == line)
        #expect(input.environment == [
            "SLACK_REMOTE_EVENT_TYPE": "message",
            "SLACK_REMOTE_TEAM": "T012345678",
            "SLACK_REMOTE_CONVERSATION": "C012345678",
            "SLACK_REMOTE_TS": "1700000000.000001",
            "SLACK_REMOTE_THREAD_TS": Self.since,
            "SLACK_REMOTE_USER": "U012345678",
        ])
    }

    @Test func handlerGetsEmptyValuesForMissingAndNullFields() throws {
        let line = Data(#"{"type":"gap","team":"T012345678","reason":"overflow","since":null,"user":null}"#.utf8)
        let input = try WatchCommandInput(line: line)
        #expect(input.environment == [
            "SLACK_REMOTE_EVENT_TYPE": "gap",
            "SLACK_REMOTE_TEAM": "T012345678",
            "SLACK_REMOTE_CONVERSATION": "",
            "SLACK_REMOTE_TS": "",
            "SLACK_REMOTE_THREAD_TS": "",
            "SLACK_REMOTE_USER": "",
        ])
    }
}
