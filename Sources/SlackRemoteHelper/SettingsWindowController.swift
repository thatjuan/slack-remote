import AppKit
import SlackRemoteCore
import SlackRemoteWeb
import SwiftUI

enum SettingsTab: Hashable {
    case workspaces
    case safeMode
    case activity
}

/// Hosts the SwiftUI Settings window and notifies the menu when closed so the app returns to `.accessory`.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let finished: () -> Void
    private let workspacesModel: WorkspacesModel
    private let tabSelection: SettingsTabSelection

    init(settings: SettingsStore, pool: SessionPool?,
         activityLog: ActivityLog?, activityLogError: String?,
         initialTab: SettingsTab = .workspaces,
         loadChannels: @escaping (TeamID) async throws -> [ChannelsResult.Row],
         finished: @escaping () -> Void) {
        self.finished = finished
        self.workspacesModel = WorkspacesModel(records: pool?.records ?? [])
        self.tabSelection = SettingsTabSelection(selected: initialTab)
        let rootView = SettingsView(
            settings: settings,
            workspaces: workspacesModel,
            tabSelection: tabSelection,
            activityLog: activityLog,
            activityLogError: activityLogError,
            loadChannels: loadChannels
        )
        let hosting = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hosting)
        window.title = "SlackRemote Settings"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 860, height: 520))
        window.contentMinSize = NSSize(width: 640, height: 400)
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { nil }

    func selectTab(_ tab: SettingsTab) {
        tabSelection.selected = tab
    }

    func reloadWorkspaces(from records: [AccountRecord]) {
        workspacesModel.update(records: records)
    }

    func open() {
        showWindow(nil)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        finished()
    }
}

@MainActor
private final class SettingsTabSelection: ObservableObject {
    @Published var selected: SettingsTab

    init(selected: SettingsTab) {
        self.selected = selected
    }
}

/// Bridges `SessionPool.records` into an observable list for the Settings window.
@MainActor
final class WorkspacesModel: ObservableObject {
    struct Item: Identifiable, Equatable {
        let id: TeamID
        let name: String
        let userName: String

        var label: String { "\(name) — \(userName)" }
    }

    @Published private(set) var items: [Item] = []

    init(records: [AccountRecord]) {
        update(records: records)
    }

    func update(records: [AccountRecord]) {
        let next = records.flatMap { account in
            account.teams.map { Item(id: $0.id, name: $0.name, userName: $0.userName) }
        }
        if next != items { items = next }
    }
}

private struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var workspaces: WorkspacesModel
    @ObservedObject var tabSelection: SettingsTabSelection
    let activityLog: ActivityLog?
    let activityLogError: String?
    let loadChannels: (TeamID) async throws -> [ChannelsResult.Row]

    var body: some View {
        TabView(selection: $tabSelection.selected) {
            WorkspacesSettingsTab(settings: settings, workspaces: workspaces, loadChannels: loadChannels)
                .tabItem {
                    Label("Workspaces", systemImage: "building.2")
                }
                .tag(SettingsTab.workspaces)
            SafeModeSettingsTab(settings: settings)
                .tabItem {
                    Label("Safe Mode", systemImage: "checkmark.shield")
                }
                .tag(SettingsTab.safeMode)
            ActivityView(settings: settings, activityLog: activityLog, loadFailureMessage: activityLogError)
                .tabItem {
                    Label("Activity", systemImage: "list.bullet.rectangle")
                }
                .tag(SettingsTab.activity)
        }
        .padding()
        .frame(minWidth: 640, minHeight: 400)
    }
}

private struct SafeModeSettingsTab: View {
    private static let timeoutOptions: [(seconds: Double, label: String)] = [
        (60, "1 minute"),
        (120, "2 minutes"),
        (300, "5 minutes"),
        (600, "10 minutes"),
        (1800, "30 minutes"),
    ]

    @ObservedObject var settings: SettingsStore
    @State private var saveError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Require approval for writes", isOn: safeModeBinding)

                Picker("Approval timeout", selection: timeoutBinding) {
                    ForEach(Self.timeoutOptions, id: \.seconds) { option in
                        Text(option.label).tag(option.seconds)
                    }
                    if !Self.timeoutOptions.contains(where: { $0.seconds == settings.approvalTimeout }) {
                        Text("\(Int(settings.approvalTimeout.rounded())) seconds")
                            .tag(settings.approvalTimeout)
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("When safe mode is on, writes wait for your approval in SlackRemote and are denied automatically when the timeout passes.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if let saveError {
                        Text(saveError)
                            .foregroundStyle(.red)
                            .font(.callout)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var safeModeBinding: Binding<Bool> {
        Binding(
            get: { settings.safeMode },
            set: { next in save { try settings.setSafeMode(next) } }
        )
    }

    private var timeoutBinding: Binding<Double> {
        Binding(
            get: { settings.approvalTimeout },
            set: { next in save { try settings.setApprovalTimeout(next) } }
        )
    }

    private func save(_ operation: () throws -> Void) {
        do {
            try operation()
            saveError = nil
        } catch {
            saveError = "SlackRemote could not save settings."
        }
    }
}

private struct ConversationRuleRow: Identifiable, Equatable {
    let id: ConversationID
    let name: String?
    let access: AccessPolicy.ConversationAccess
}

private struct WorkspacesSettingsTab: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var workspaces: WorkspacesModel
    let loadChannels: (TeamID) async throws -> [ChannelsResult.Row]

    @State private var selectedTeam: TeamID?
    @State private var showingAddSheet = false
    @State private var saveError: String?

    private var selectedWorkspace: WorkspacesModel.Item? {
        workspaces.items.first { $0.id == selectedTeam }
    }

    var body: some View {
        HSplitView {
            List(workspaces.items, selection: $selectedTeam) { workspace in
                Text(workspace.label)
                    .tag(workspace.id)
            }
            .listStyle(.sidebar)
            .frame(minWidth: 180, idealWidth: 210, maxWidth: 280)

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.leading, 12)
        }
        .onAppear { ensureSelection() }
        .onChange(of: workspaces.items) { ensureSelection() }
        .sheet(isPresented: $showingAddSheet) {
            if let team = selectedTeam {
                AddConversationSheet(
                    team: team,
                    existingIDs: Set(settings.access.workspaces[team]?.conversations.keys.map { $0 } ?? []),
                    loadChannels: loadChannels,
                    onSelect: { id, name in
                        save {
                            try settings.setConversationRule(.init(access: .readOnly, name: name), for: id, in: team)
                        }
                    }
                )
            }
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let workspace = selectedWorkspace {
            let rules = conversationRules(for: workspace.id)
            VStack(alignment: .leading, spacing: 12) {
                Text(workspace.label)
                    .font(.headline)

                Picker("Workspace Access", selection: workspaceAccessBinding(for: workspace.id)) {
                    Text("Full Access").tag(AccessPolicy.WorkspaceAccess.full)
                    Text("Read-Only").tag(AccessPolicy.WorkspaceAccess.readOnly)
                    Text("Locked").tag(AccessPolicy.WorkspaceAccess.locked)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                HStack {
                    Text("Conversation rules")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Add Conversation…") {
                        showingAddSheet = true
                    }
                }

                Table(rules) {
                    TableColumn("Name") { row in
                        Text(row.name ?? "")
                    }
                    TableColumn("ID") { row in
                        Text(row.id.rawValue)
                            .monospaced()
                    }
                    TableColumn("Access") { row in
                        Picker("", selection: conversationAccessBinding(for: row, in: workspace.id)) {
                            Text("Read-Only").tag(AccessPolicy.ConversationAccess.readOnly)
                            Text("Blocked").tag(AccessPolicy.ConversationAccess.blocked)
                        }
                        .labelsHidden()
                    }
                    .width(min: 100, ideal: 115, max: 140)
                    TableColumn("") { row in
                        Button(role: .destructive) {
                            save { try settings.removeConversationRule(for: row.id, in: workspace.id) }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove rule")
                    }
                    .width(28)
                }

                if let saveError {
                    Text(saveError)
                        .foregroundStyle(.red)
                        .font(.callout)
                }
            }
        } else {
            ContentUnavailableView("No Workspaces", systemImage: "building.2",
                                   description: Text("Add a Slack account from the SlackRemote menu."))
        }
    }

    private func ensureSelection() {
        if let selectedTeam, workspaces.items.contains(where: { $0.id == selectedTeam }) {
            return
        }
        selectedTeam = workspaces.items.first?.id
    }

    private func conversationRules(for team: TeamID) -> [ConversationRuleRow] {
        let map = settings.access.workspaces[team]?.conversations ?? [:]
        return map.map { ConversationRuleRow(id: $0.key, name: $0.value.name, access: $0.value.access) }
            .sorted { lhs, rhs in
                let leftName = (lhs.name ?? "").lowercased()
                let rightName = (rhs.name ?? "").lowercased()
                if leftName != rightName { return leftName < rightName }
                return lhs.id.rawValue < rhs.id.rawValue
            }
    }

    private func workspaceAccessBinding(for team: TeamID) -> Binding<AccessPolicy.WorkspaceAccess> {
        Binding(
            get: { settings.workspaceAccess(for: team) },
            set: { next in save { try settings.setWorkspaceAccess(next, for: team) } }
        )
    }

    private func conversationAccessBinding(for row: ConversationRuleRow,
                                           in team: TeamID) -> Binding<AccessPolicy.ConversationAccess> {
        Binding(
            get: { settings.access.workspaces[team]?.conversations[row.id]?.access ?? row.access },
            set: { next in
                save {
                    let name = settings.access.workspaces[team]?.conversations[row.id]?.name ?? row.name
                    try settings.setConversationRule(.init(access: next, name: name), for: row.id, in: team)
                }
            }
        )
    }

    private func save(_ operation: () throws -> Void) {
        do {
            try operation()
            saveError = nil
        } catch {
            saveError = "SlackRemote could not save settings."
        }
    }
}

private struct AddConversationSheet: View {
    let team: TeamID
    let existingIDs: Set<ConversationID>
    let loadChannels: (TeamID) async throws -> [ChannelsResult.Row]
    let onSelect: (ConversationID, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var channels: [ChannelsResult.Row] = []
    @State private var isLoading = true
    @State private var loadError: String?

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var pastedID: ConversationID? {
        ConversationID(trimmedQuery)
    }

    private var filteredChannels: [ChannelsResult.Row] {
        let term = trimmedQuery.lowercased()
        let available = channels.filter { !existingIDs.contains($0.id) }
        guard !term.isEmpty else { return available }
        return available.filter { row in
            row.id.rawValue.lowercased().contains(term) ||
                (row.name?.lowercased().contains(term) == true)
        }
    }

    private var canAddPastedID: Bool {
        guard let pastedID else { return false }
        return !existingIDs.contains(pastedID) && !filteredChannels.contains(where: { $0.id == pastedID })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Conversation")
                .font(.headline)

            TextField("Search conversations or paste a conversation ID…", text: $query)
                .textFieldStyle(.roundedBorder)

            Group {
                if isLoading {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Loading conversations…")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        if let pastedID, canAddPastedID {
                            Button {
                                let name = channels.first(where: { $0.id == pastedID })?.name
                                onSelect(pastedID, name)
                                dismiss()
                            } label: {
                                HStack {
                                    Text("Add \(pastedID.rawValue)")
                                        .monospaced()
                                    Spacer()
                                    Text("Read-Only")
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }

                        ForEach(filteredChannels, id: \.id) { channel in
                            Button {
                                onSelect(channel.id, channel.name)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(channel.name ?? channel.id.rawValue)
                                    Spacer()
                                    Text(channel.id.rawValue)
                                        .monospaced()
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(minHeight: 240)

            if let loadError {
                Text(loadError)
                    .foregroundStyle(.red)
                    .font(.callout)
            }

            HStack {
                if let pastedID, existingIDs.contains(pastedID) {
                    Text("\(pastedID.rawValue) already has a rule.")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding()
        .frame(width: 420, height: 380)
        .task {
            isLoading = true
            loadError = nil
            do {
                channels = try await loadChannels(team)
            } catch let error as RemoteError {
                loadError = error.message
            } catch {
                loadError = error.localizedDescription
            }
            isLoading = false
        }
    }
}
