import AppKit
import Foundation
import SlackRemoteCore
import SwiftUI

/// Displays recorded CLI activity with filters, paging, live updates, detail inspector, and retention controls.
struct ActivityView: View {
    private static let pageSize = 200

    private static let retentionOptions: [(days: Int?, label: String)] = [
        (1, "1 day"),
        (7, "7 days"),
        (30, "30 days"),
        (90, "90 days"),
        (365, "1 year"),
        (nil, "Forever"),
    ]

    private struct TeamOption: Identifiable, Equatable {
        let id: TeamID
        let name: String
    }

    @ObservedObject var settings: SettingsStore
    let activityLog: ActivityLog?
    let loadFailureMessage: String?

    @State private var entries: [ActivityLog.Entry] = []
    @State private var teams: [TeamOption] = []
    @State private var selectedTeam: TeamID?
    @State private var selectedKind: ActivityDescription.Kind?
    @State private var searchText = ""
    @State private var appliedSearch = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var selectedEntryID: Int64?
    @State private var hasMore = false
    @State private var isPaged = false
    @State private var isLoading = false
    @State private var hasPendingNewActivity = false
    @State private var showingClearConfirmation = false
    @State private var errorMessage: String?
    @State private var saveError: String?

    private var selectedEntry: ActivityLog.Entry? {
        guard let selectedEntryID else { return nil }
        return entries.first { $0.id == selectedEntryID }
    }

    private var hasActiveFilter: Bool {
        selectedTeam != nil || selectedKind != nil || !appliedSearch.isEmpty
    }

    private var inspectorPresented: Binding<Bool> {
        Binding(
            get: { selectedEntry != nil },
            set: { isPresented in
                if !isPresented { selectedEntryID = nil }
            }
        )
    }

    var body: some View {
        Group {
            if let activityLog {
                mainContent(using: activityLog)
            } else {
                ContentUnavailableView(
                    "Activity Log Unavailable",
                    systemImage: "exclamationmark.triangle",
                    description: Text(loadFailureMessage ?? "SlackRemote could not open the activity log.")
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func mainContent(using log: ActivityLog) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            toolbar(using: log)

            Group {
                if let errorMessage {
                    ContentUnavailableView(
                        "Could Not Read Activity Log",
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage)
                    )
                } else if !isLoading && entries.isEmpty {
                    if hasActiveFilter {
                        ContentUnavailableView(
                            "No Matching Activity",
                            systemImage: "magnifyingglass",
                            description: Text("Try clearing the filters or search text.")
                        )
                    } else {
                        ContentUnavailableView(
                            "No Activity",
                            systemImage: "clock.arrow.circlepath",
                            description: Text("No activity yet. Commands run with slack-remote appear here.")
                        )
                    }
                } else {
                    VStack(spacing: 0) {
                        activityTable
                        if hasMore {
                            HStack {
                                Spacer()
                                Button("Load More") {
                                    loadMore(from: log)
                                }
                                .disabled(isLoading)
                                Spacer()
                            }
                            .padding(.vertical, 8)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            footer
        }
        .inspector(isPresented: inspectorPresented) {
            if let entry = selectedEntry {
                ActivityInspectorView(entry: entry)
                    .inspectorColumnWidth(min: 280, ideal: 340, max: 480)
            }
        }
        .alert("Clear the activity log?", isPresented: $showingClearConfirmation) {
            Button("Clear", role: .destructive) {
                clearLog(log)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes every entry on this Mac.")
        }
        .task {
            await reloadFirstPage(from: log, refreshTeams: true)
        }
        .onChange(of: selectedTeam) {
            Task { await reloadFirstPage(from: log, refreshTeams: false) }
        }
        .onChange(of: selectedKind) {
            Task { await reloadFirstPage(from: log, refreshTeams: false) }
        }
        .onChange(of: searchText) {
            searchDebounceTask?.cancel()
            let nextText = searchText
            searchDebounceTask = Task {
                do {
                    try await Task.sleep(for: .milliseconds(250))
                } catch {
                    return
                }
                let trimmed = nextText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed != appliedSearch else { return }
                appliedSearch = trimmed
                await reloadFirstPage(from: log, refreshTeams: false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ActivityLog.didChangeNotification)) { _ in
            if !isPaged && selectedEntryID == nil {
                Task { await reloadFirstPage(from: log, refreshTeams: true) }
            } else {
                hasPendingNewActivity = true
            }
        }
        .onDisappear {
            searchDebounceTask?.cancel()
        }
    }

    private func toolbar(using log: ActivityLog) -> some View {
        HStack(spacing: 8) {
            Picker("Workspace", selection: $selectedTeam) {
                Text("All Workspaces").tag(TeamID?.none)
                ForEach(teams) { team in
                    Text(team.name).tag(TeamID?.some(team.id))
                }
            }
            .labelsHidden()
            .frame(maxWidth: 180)

            Picker("Kind", selection: $selectedKind) {
                Text("All").tag(ActivityDescription.Kind?.none)
                Text("Reads").tag(ActivityDescription.Kind?.some(.read))
                Text("Writes").tag(ActivityDescription.Kind?.some(.write))
                Text("Accounts").tag(ActivityDescription.Kind?.some(.account))
                Text("System").tag(ActivityDescription.Kind?.some(.system))
            }
            .labelsHidden()
            .frame(maxWidth: 120)

            TextField("Search…", text: $searchText)
                .textFieldStyle(.roundedBorder)

            if hasPendingNewActivity {
                Button("New activity") {
                    selectedEntryID = nil
                    Task { await reloadFirstPage(from: log, refreshTeams: true) }
                }
            }

            Button("Clear Log…") {
                showingClearConfirmation = true
            }
        }
    }

    private var activityTable: some View {
        Table(entries, selection: $selectedEntryID) {
            TableColumn("Time") { entry in
                Text(Self.formatShortTime(entry.startedAt))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .width(min: 110, ideal: 135, max: 165)

            TableColumn("Client") { entry in
                Text(entry.clientName ?? "—")
                    .lineLimit(1)
                    .help(Self.formatClient(entry))
            }
            .width(min: 70, ideal: 95, max: 140)

            TableColumn("Account") { entry in
                Text(Self.formatAccount(entry))
                    .lineLimit(1)
            }
            .width(min: 110, ideal: 150, max: 220)

            TableColumn("Command") { entry in
                Text(entry.command)
                    .monospaced()
                    .lineLimit(1)
            }
            .width(min: 70, ideal: 95, max: 140)

            TableColumn("Conversation") { entry in
                Text(Self.formatConversation(entry))
                    .lineLimit(1)
            }
            .width(min: 90, ideal: 120, max: 180)

            TableColumn("Summary") { entry in
                Text(entry.summary)
                    .lineLimit(1)
                    .help(entry.summary)
            }
            .width(min: 160, ideal: 260)

            TableColumn("Result") { entry in
                HStack(spacing: 6) {
                    if entry.status == 0 {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .accessibilityLabel("Succeeded")
                    } else {
                        let code = entry.errorCode ?? "exit \(entry.status)"
                        Text(code)
                            .monospaced()
                            .lineLimit(1)
                            .foregroundStyle(Self.isDenialCode(entry.errorCode) ? .red : .secondary)
                    }
                    if let approval = entry.approval {
                        Text(approval.rawValue)
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                }
            }
            .width(min: 100, ideal: 145, max: 220)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text("Keep activity for")
                .foregroundStyle(.secondary)
            Picker("Keep activity for", selection: retentionBinding) {
                ForEach(Self.retentionOptions, id: \.days) { option in
                    Text(option.label).tag(option.days)
                }
                if let custom = settings.activityRetentionDays,
                   !Self.retentionOptions.contains(where: { $0.days == custom }) {
                    Text("\(custom) \(custom == 1 ? "day" : "days")").tag(Int?.some(custom))
                }
            }
            .labelsHidden()
            .frame(maxWidth: 120)

            Spacer()

            if let saveError {
                Text(saveError)
                    .foregroundStyle(.red)
                    .font(.callout)
            }
        }
    }

    private var retentionBinding: Binding<Int?> {
        Binding(
            get: { settings.activityRetentionDays },
            set: { next in
                do {
                    try settings.setActivityRetentionDays(next)
                    saveError = nil
                } catch {
                    saveError = "SlackRemote could not save settings."
                }
            }
        )
    }

    private func currentQuery(before: Int64? = nil) -> ActivityLog.Query {
        ActivityLog.Query(
            team: selectedTeam,
            kind: selectedKind,
            text: appliedSearch.isEmpty ? nil : appliedSearch,
            before: before,
            limit: Self.pageSize + 1
        )
    }

    private func reloadFirstPage(from log: ActivityLog, refreshTeams: Bool) async {
        isLoading = true
        defer { isLoading = false }
        do {
            if refreshTeams {
                let loadedTeams = try await log.teams().map { TeamOption(id: $0.id, name: $0.name) }
                teams = loadedTeams
                if let selectedTeam, !loadedTeams.contains(where: { $0.id == selectedTeam }) {
                    self.selectedTeam = nil
                }
            }
            let fetched = try await log.entries(currentQuery())
            hasMore = fetched.count > Self.pageSize
            entries = Array(fetched.prefix(Self.pageSize))
            isPaged = false
            hasPendingNewActivity = false
            errorMessage = nil
            if let selectedEntryID, !entries.contains(where: { $0.id == selectedEntryID }) {
                self.selectedEntryID = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadMore(from log: ActivityLog) {
        guard let cursor = entries.last?.id else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                let fetched = try await log.entries(currentQuery(before: cursor))
                hasMore = fetched.count > Self.pageSize
                entries.append(contentsOf: fetched.prefix(Self.pageSize))
                isPaged = true
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func clearLog(_ log: ActivityLog) {
        Task {
            do {
                try await log.clear()
                selectedEntryID = nil
                await reloadFirstPage(from: log, refreshTeams: true)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private static func isDenialCode(_ code: String?) -> Bool {
        code == "policy_denied" || code == "approval_denied"
    }

    private static func formatShortTime(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .standard)
    }

    private static func formatClient(_ entry: ActivityLog.Entry) -> String {
        switch (entry.clientName, entry.clientPID) {
        case (let name?, let pid?): return "\(name) (pid \(pid))"
        case (let name?, nil): return name
        case (nil, let pid?): return "pid \(pid)"
        case (nil, nil): return "—"
        }
    }

    private static func formatAccount(_ entry: ActivityLog.Entry) -> String {
        switch (entry.teamName, entry.userName) {
        case (let team?, let user?) where !team.isEmpty && !user.isEmpty:
            return "\(team) · \(user)"
        case (let team?, _) where !team.isEmpty:
            return team
        default:
            return entry.teamID?.rawValue ?? "—"
        }
    }

    private static func formatConversation(_ entry: ActivityLog.Entry) -> String {
        if let name = entry.conversationName, !name.isEmpty {
            if entry.conversationID?.kind == .directMessage || name.hasPrefix("#") {
                return name
            }
            return "#\(name)"
        }
        return entry.conversationID?.rawValue ?? "—"
    }
}

private struct ActivityInspectorView: View {
    let entry: ActivityLog.Entry
    @State private var slackOpenFailed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(entry.command)
                        .font(.headline)
                        .monospaced()
                    Spacer()
                    if let slackURL = entry.slackURL {
                        Link("Open in Slack", destination: slackURL)
                            .environment(\.openURL, OpenURLAction { url in
                                let opened = NSWorkspace.shared.open(url)
                                slackOpenFailed = !opened
                                return opened ? .handled : .discarded
                            })
                    }
                }
                if slackOpenFailed {
                    Text("Couldn’t open Slack. Check that the Slack desktop app is installed.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                    row("Time", entry.startedAt.formatted(date: .long, time: .standard))
                    row("Duration", "\(entry.durationMs) ms")
                    row("Client", formattedClient)
                    row("Kind", entry.kind.rawValue)
                    row("Account", formattedAccount)
                    row("Conversation", formattedConversation)
                    row("Summary", entry.summary)
                    if let approval = entry.approval {
                        row("Approval", approval.rawValue)
                    }
                    row("Status", "\(entry.status)")
                    if let errorCode = entry.errorCode {
                        row("Error", errorCode)
                    }
                }
                .textSelection(.enabled)

                jsonSection(title: "Request", rawJSON: entry.requestJSON)

                if let resultJSON = entry.resultJSON {
                    jsonSection(title: "Result", rawJSON: resultJSON)
                }
            }
            .padding()
        }
        .onChange(of: entry.id) { slackOpenFailed = false }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
            Text(value)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func jsonSection(title: String, rawJSON: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
            Text(Self.prettyPrintJSON(rawJSON))
                .font(.system(.caption, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                )
        }
    }

    private var formattedClient: String {
        switch (entry.clientName, entry.clientPID) {
        case (let name?, let pid?): return "\(name) (pid \(pid))"
        case (let name?, nil): return name
        case (nil, let pid?): return "pid \(pid)"
        case (nil, nil): return "—"
        }
    }

    private var formattedAccount: String {
        var parts: [String] = []
        if let team = entry.teamName, !team.isEmpty {
            if let user = entry.userName, !user.isEmpty {
                parts.append("\(team) · \(user)")
            } else {
                parts.append(team)
            }
        }
        let ids = [entry.teamID?.rawValue, entry.userID?.rawValue].compactMap { $0 }
        if !ids.isEmpty {
            let idText = ids.joined(separator: ", ")
            if parts.isEmpty {
                parts.append(idText)
            } else {
                parts.append("(\(idText))")
            }
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " ")
    }

    private var formattedConversation: String {
        switch (entry.conversationName, entry.conversationID) {
        case (let name?, let id?) where !name.isEmpty:
            let prefix = (id.kind == .directMessage || name.hasPrefix("#")) ? "" : "#"
            return "\(prefix)\(name) (\(id.rawValue))"
        case (let name?, nil) where !name.isEmpty:
            return name
        case (_, let id?):
            return id.rawValue
        default:
            return "—"
        }
    }

    private static func prettyPrintJSON(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ) else {
            return raw
        }
        return String(decoding: pretty, as: UTF8.self)
    }
}
