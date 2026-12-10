import Foundation

private enum ActivitySummaryFormat {
    static let quotedTextLimit = 120

    /// Truncates quoted text to `limit` characters, appending `…` when clipped.
    static func truncate(_ text: String, limit: Int = quotedTextLimit) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(max(0, limit - 1))) + "…"
    }

    static func count(_ value: Int, singular: String, plural: String) -> String {
        "\(value) \(value == 1 ? singular : plural)"
    }

    static func byteCount(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: bytes)
    }

    static func encodeResult<Value: Encodable>(_ value: Value) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

private extension WriteTarget {
    func resolvedConversation(using config: Config?) -> ConversationID? {
        (try? resolve(using: config))?.conversation
    }
}

private extension WriteResult {
    var preview: WritePreview? {
        guard case .dryRun(let preview) = self else { return nil }
        return preview
    }

    var receipt: Receipt? {
        guard case .completed(let receipt) = self else { return nil }
        return receipt
    }

    var encodedResultJSON: String? {
        ActivitySummaryFormat.encodeResult(self)
    }
}

extension ReadRequest {
    public func describe(_ output: ReadResult?, config: Config?) -> ActivityDescription {
        let summary: String
        if let thread {
            if let output {
                let items = ActivitySummaryFormat.count(output.messages.count, singular: "message", plural: "messages")
                summary = "Read thread \(thread) (\(items))"
            } else {
                summary = "Read thread \(thread)"
            }
        } else if let output {
            let items = ActivitySummaryFormat.count(output.messages.count, singular: "message", plural: "messages")
            summary = "Read \(items)"
        } else {
            summary = "Read messages"
        }
        return ActivityDescription(kind: .read, conversation: destination.conversation, summary: summary)
    }
}

extension SearchRequest {
    public func describe(_ output: SearchResult?, config: Config?) -> ActivityDescription {
        let quoted = ActivitySummaryFormat.truncate(query)
        let base = "Searched \(type.rawValue) for \"\(quoted)\""
        let summary: String
        if let output {
            let items = ActivitySummaryFormat.count(output.results.count, singular: "result", plural: "results")
            summary = "\(base) (\(items))"
        } else {
            summary = base
        }
        return ActivityDescription(kind: .read, conversation: channel, summary: summary)
    }
}

extension ChannelsRequest {
    public func describe(_ output: ChannelsResult?, config: Config?) -> ActivityDescription {
        let summary: String
        if let output {
            let items = ActivitySummaryFormat.count(output.channels.count, singular: "channel", plural: "channels")
            summary = "Listed \(items)"
        } else {
            summary = "Listed channels"
        }
        return ActivityDescription(kind: .read, summary: summary)
    }
}

extension MembersRequest {
    public func describe(_ output: MembersResult?, config: Config?) -> ActivityDescription {
        let summary: String
        if let output {
            let items = ActivitySummaryFormat.count(output.members.count, singular: "member", plural: "members")
            summary = "Listed \(items)"
        } else {
            summary = "Listed members"
        }
        return ActivityDescription(kind: .read, conversation: destination.conversation, summary: summary)
    }
}

extension PeopleRequest {
    public func describe(_ output: PeopleResult?, config: Config?) -> ActivityDescription {
        let summary: String
        if let output {
            let items = ActivitySummaryFormat.count(output.people.count, singular: "person", plural: "people")
            summary = "Listed \(items)"
        } else {
            summary = "Listed people"
        }
        return ActivityDescription(kind: .read, summary: summary)
    }
}

extension WatchRequest {
    public func describe(_ output: WatchSummary?, config: Config?) -> ActivityDescription {
        let conversation: ConversationID? = (!filter.hasBroadScope && filter.targets.count == 1)
            ? filter.targets[0].resolvedConversation(using: config)
            : nil
        let summary: String
        if let output {
            summary = "Watched events (\(output.matched) matched)"
        } else {
            summary = "Watched events"
        }
        return ActivityDescription(kind: .read, conversation: conversation, summary: summary)
    }
}

extension SendRequest {
    public func describe(_ output: WriteResult<MessageReceipt>?, config: Config?) -> ActivityDescription {
        let conversation = output?.preview?.conversation ?? output?.receipt?.conversation
            ?? target.resolvedConversation(using: config)
        let summary: String
        if dryRun {
            if let plan = output?.preview?.plan.first {
                summary = "Dry run: \(plan)"
            } else {
                summary = "Dry run: send"
            }
        } else {
            summary = "Posted: \"\(ActivitySummaryFormat.truncate(text))\""
        }
        return ActivityDescription(
            kind: .write,
            conversation: conversation,
            conversationName: output?.preview?.conversationName,
            summary: summary,
            resultJSON: output?.encodedResultJSON
        )
    }
}

extension ReplyRequest {
    public func describe(_ output: WriteResult<MessageReceipt>?, config: Config?) -> ActivityDescription {
        let conversation = output?.preview?.conversation ?? output?.receipt?.conversation
            ?? target.resolvedConversation(using: config)
        let summary: String
        if dryRun {
            if let plan = output?.preview?.plan.first {
                summary = "Dry run: \(plan)"
            } else {
                summary = "Dry run: reply"
            }
        } else {
            let suffix = alsoSendToChannel ? ", also to channel" : ""
            summary = "Replied in thread \(thread): \"\(ActivitySummaryFormat.truncate(text))\"\(suffix)"
        }
        return ActivityDescription(
            kind: .write,
            conversation: conversation,
            conversationName: output?.preview?.conversationName,
            summary: summary,
            resultJSON: output?.encodedResultJSON
        )
    }
}

extension ReactRequest {
    public func describe(_ output: WriteResult<ReactRequest.Receipt>?, config: Config?) -> ActivityDescription {
        let conversation = output?.preview?.conversation ?? output?.receipt?.conversation
            ?? target.resolvedConversation(using: config)
        let summary: String
        if dryRun {
            if let plan = output?.preview?.plan.first {
                summary = "Dry run: \(plan)"
            } else {
                summary = "Dry run: react"
            }
        } else {
            summary = "Reacted :\(emoji): to \(ts)"
        }
        return ActivityDescription(
            kind: .write,
            conversation: conversation,
            conversationName: output?.preview?.conversationName,
            summary: summary,
            resultJSON: output?.encodedResultJSON
        )
    }
}

extension EditRequest {
    public func describe(_ output: WriteResult<EditRequest.Receipt>?, config: Config?) -> ActivityDescription {
        let conversation = output?.preview?.conversation ?? output?.receipt?.conversation
            ?? target.resolvedConversation(using: config)
        let summary = dryRun
            ? "Dry run: \(output?.preview?.plan.first ?? "edit")"
            : "Edited \(ts): \"\(ActivitySummaryFormat.truncate(text))\""
        return ActivityDescription(
            kind: .write,
            conversation: conversation,
            conversationName: output?.preview?.conversationName,
            summary: summary,
            resultJSON: output?.encodedResultJSON
        )
    }
}

extension DeleteRequest {
    public func describe(_ output: WriteResult<DeleteRequest.Receipt>?, config: Config?) -> ActivityDescription {
        let conversation = output?.preview?.conversation ?? output?.receipt?.conversation
            ?? target.resolvedConversation(using: config)
        let summary = dryRun
            ? "Dry run: \(output?.preview?.plan.first ?? "delete")"
            : "Deleted message \(ts)"
        return ActivityDescription(
            kind: .write,
            conversation: conversation,
            conversationName: output?.preview?.conversationName,
            summary: summary,
            resultJSON: output?.encodedResultJSON
        )
    }
}

extension UploadRequest {
    public func describe(_ output: WriteResult<UploadRequest.Receipt>?, config: Config?) -> ActivityDescription {
        let conversation = output?.preview?.conversation ?? output?.receipt?.conversation
            ?? target.resolvedConversation(using: config)
        let summary: String
        if dryRun {
            if let plan = output?.preview?.plan.first {
                summary = "Dry run: \(plan)"
            } else {
                summary = "Dry run: upload"
            }
        } else if let receipt = output?.receipt {
            summary = "Uploaded \(fileName) (\(ActivitySummaryFormat.byteCount(receipt.size)))"
        } else {
            summary = "Uploaded \(fileName)"
        }
        return ActivityDescription(
            kind: .write,
            conversation: conversation,
            conversationName: output?.preview?.conversationName,
            summary: summary,
            resultJSON: output?.encodedResultJSON
        )
    }
}

extension CreateChannelRequest {
    public func describe(_ output: WriteResult<Receipt>?, config: Config?) -> ActivityDescription {
        let receipt = output?.receipt
        let summary: String
        if dryRun {
            summary = "Dry run: \(output?.preview?.plan.first ?? "create-channel")"
        } else if let receipt {
            let channel = receipt.private ? "private channel" : "channel"
            summary = "Created \(channel) #\(receipt.name)"
        } else {
            summary = "Create channel"
        }
        return ActivityDescription(
            kind: .write,
            conversation: receipt?.conversation,
            conversationName: receipt?.name,
            summary: summary,
            resultJSON: output?.encodedResultJSON
        )
    }
}

extension DownloadRequest {
    public func describe(_ output: DownloadRequest.Receipt?, config: Config?) -> ActivityDescription {
        let summary: String
        if let output {
            let label = output.name.flatMap { $0.isEmpty ? nil : $0 } ?? output.fileId
            summary = "Downloaded \(label) (\(ActivitySummaryFormat.byteCount(output.size)))"
        } else {
            summary = "Download \(fileId)"
        }
        return ActivityDescription(
            kind: .read,
            conversation: nil,
            summary: summary,
            resultJSON: output.flatMap(ActivitySummaryFormat.encodeResult)
        )
    }
}

extension AccountsAddRequest {
    public func describe(_ output: AccountsAddRequest.Output?, config: Config?) -> ActivityDescription {
        let summary: String
        if let added = output?.added, !added.isEmpty {
            let list = added.map(\.rawValue).joined(separator: ", ")
            summary = "Added \(added.count == 1 ? "workspace" : "workspaces") \(list)"
        } else {
            summary = "Added account"
        }
        return ActivityDescription(kind: .account, summary: summary)
    }
}

extension AccountsRemoveRequest {
    public func describe(_ output: AccountsRemoveRequest.Output?, config: Config?) -> ActivityDescription {
        ActivityDescription(kind: .account, summary: "Removed account")
    }
}

extension AccountsListRequest {
    public func describe(_ output: AccountsListRequest.Output?, config: Config?) -> ActivityDescription {
        ActivityDescription(kind: .account, summary: "Listed accounts")
    }
}

extension WhoamiRequest {
    public func describe(_ output: WhoamiRequest.Output?, config: Config?) -> ActivityDescription {
        ActivityDescription(kind: .system, summary: "Checked identity")
    }
}

extension DoctorRequest {
    public func describe(_ output: DoctorRequest.Output?, config: Config?) -> ActivityDescription {
        ActivityDescription(kind: .system, summary: "Ran doctor")
    }
}
