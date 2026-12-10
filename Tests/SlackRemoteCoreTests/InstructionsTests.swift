import ArgumentParser
import Foundation
@testable import slack_remote
import SlackRemoteCore
import Testing

struct InstructionsTests {
    private static let ids = ["start", "model", "ids", "output", "find", "read",
                              "search", "write", "watch", "accounts", "recipes"]

    @Test func sectionIDsAreValidAndInGuideOrder() {
        let ids = Guide.sections.map(\.id)
        #expect(ids == Self.ids)
        #expect(Set(ids).count == ids.count)
        #expect(ids.allSatisfy { $0.wholeMatch(of: #/[a-z]+/#) != nil })
    }

    @Test func topicParsing() throws {
        let watch = try Instructions.parse(["watch"])
        #expect(watch.topic == "watch")

        do {
            _ = try Instructions.parse(["nope"])
            Issue.record("Expected an unknown topic to fail")
        } catch {
            let topics = Self.ids.joined(separator: ", ")
            #expect(Instructions.message(for: error) == "Unknown topic \"nope\". Topics: \(topics).")
        }

        #expect(throws: (any Error).self) {
            try Instructions.parse(["--list", "watch"])
        }
    }

    @Test func guideCoversEveryCommandAndOption() {
        let guide = Guide.render(Guide.sections)
        let documentedOptions = Set(guide.matches(of: #/--[a-z][a-z-]*/#).map { String($0.0) })

        func check(_ commands: [ParsableCommand.Type]) {
            for command in commands where command != Instructions.self {
                let usage = SlackRemote.usageString(for: command)
                guard let firstLine = usage.split(separator: "\n").first else {
                    Issue.record("Could not get usage for \(command)")
                    continue
                }
                let commandName = firstLine.split(separator: " ").dropFirst()
                    .prefix { !$0.hasPrefix("[") && !$0.hasPrefix("<") && !$0.hasPrefix("--") }
                    .joined(separator: " ")
                #expect(!commandName.isEmpty && guide.contains("slack-remote \(commandName)"),
                        "Missing command \(commandName)")
                if command.configuration.subcommands.isEmpty {
                    let help = SlackRemote.helpMessage(for: command, includeHidden: false)
                    let options = Set(help.matches(of: #/--[a-z][a-z-]*/#).map { String($0.0) })
                    for option in options.subtracting(["--help", "--version"]).sorted() {
                        #expect(documentedOptions.contains(option), "Missing \(option) for \(commandName)")
                    }
                } else {
                    check(command.configuration.subcommands)
                }
            }
        }

        check(SlackRemote.configuration.subcommands)
    }

    @Test func outputCoversEveryErrorCode() {
        let errors: [RemoteError] = [
            .internalError(operation: "test"), .helperVersionMismatch, .destinationUnreachable,
            .destinationUnavailable(reason: .archived), .unsafeText(reason: "test"), .sendUnconfirmed,
            .timeout, .notImplemented, .unsupportedDestination, .writeNotAllowed, .fileRejected(reason: "test"),
            .reactionUnconfirmed, .editUnconfirmed, .deleteUnconfirmed, .uploadUnconfirmed, .createUnconfirmed, .interrupted,
            .partialResult, .accountMismatch,
            .accountUnverified, .configInvalid, .noAccount(team: nil), .teamRequired(teams: []),
            .accountSignedOut(team: "Example Workspace"), .sessionExpired, .sessionUnavailable, .networkUnavailable,
            .rateLimited(retryAfter: 30), .messageNotFound, .notMessageAuthor, .fileNotFound,
            .slackAPI(method: "test", error: "test"),
            .helperUnavailable, .signInCancelled,
            .policyDenied(reason: .workspaceLocked, team: TeamID("T0123ABCD")!, conversation: nil),
            .approvalDenied(reason: .denied),
        ]

        for error in errors {
            #expect(Guide.outputSection.body.contains("`\(error.code)`"), "Missing \(error.code)")
        }
    }

    @Test func guideFitsInOneRead() {
        #expect(Guide.render(Guide.sections).count < 45_000)
        #expect(Guide.sections.allSatisfy { !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }

    @Test func rendersSingleTopicAndFullGuide() {
        let watch = Guide.watchSection
        let full = Guide.render(Guide.sections)
        #expect(Guide.render([watch]) == "## \(watch.title)\n\n\(watch.body)\n")
        #expect(full.hasPrefix("# slack-remote \(SlackRemoteVersion.current)\n"))
        #expect(full.hasSuffix("\n"))
        #expect(!full.hasSuffix("\n\n"))
    }
}
