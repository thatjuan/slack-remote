import AppKit
import ServiceManagement
import SlackRemoteCore
import SlackRemoteWeb

@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    static let hasLaunchedKey = "hasLaunched"

    private final class WorkspaceAccessChoice: NSObject {
        let team: TeamID
        let access: AccessPolicy.WorkspaceAccess

        init(team: TeamID, access: AccessPolicy.WorkspaceAccess) {
            self.team = team
            self.access = access
        }
    }

    private let server: HelperServer
    private var pool: SessionPool?
    private let settings: SettingsStore?
    private let engine: Engine
    private let activation: AppActivation
    private let approvals: ApprovalCenter
    private let activityLog: ActivityLog?
    private let activityLogError: String?
    private let signInWindowID = UUID()
    private let settingsWindowID = UUID()
    private var isReady = false
    private var signIn: SignInWindowController?
    private var settingsWindow: SettingsWindowController?
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let login = SMAppService.mainApp
    private let menu = NSMenu()

    init(server: HelperServer, pool: SessionPool?, settings: SettingsStore?, engine: Engine,
         activation: AppActivation, approvals: ApprovalCenter,
         activityLog: ActivityLog? = nil, activityLogError: String? = nil) {
        self.server = server
        self.pool = pool
        self.settings = settings
        self.engine = engine
        self.activation = activation
        self.approvals = approvals
        self.activityLog = activityLog
        self.activityLogError = activityLogError
        super.init()
        menu.delegate = self
        statusItem.menu = menu

        let defaults = UserDefaults.standard
        let firstLaunch = defaults.object(forKey: Self.hasLaunchedKey) == nil
        if firstLaunch {
            if login.status == .notRegistered { setOpenAtLogin(true) }
            defaults.set(true, forKey: Self.hasLaunchedKey)
        }
        rebuild()
        pool?.onChange = { [weak self] in self?.rebuild() }
        settings?.onChange = { [weak self] in self?.rebuild() }
        approvals.onChange = { [weak self] in self?.rebuild() }
        Task { [weak self] in
            do {
                try await engine.waitUntilReady()
                self?.isReady = true
                self?.rebuild()
                if firstLaunch, pool?.records.isEmpty == true { _ = self?.openSignIn(.newAccount) }
            } catch {
                self?.pool = nil
                self?.rebuild()
            }
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        rebuild()
    }

    private func rebuild() {
        let symbol = settings?.safeMode == true ? "checkmark.shield" : "bubble.left.and.text.bubble.right"
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "SlackRemote")
        settingsWindow?.reloadWorkspaces(from: pool?.records ?? [])
        menu.removeAllItems()
        menu.autoenablesItems = false
        let pending = approvals.pendingCount
        if pending > 0 {
            addStatus("\(pending) \(pending == 1 ? "write" : "writes") awaiting approval", to: menu)
            menu.addItem(.separator())
        }
        if settings == nil {
            addStatus("Settings file unreadable", to: menu)
        }
        if let pool {
            if !isReady {
                addStatus("Loading Slack accounts…", to: menu)
            } else if pool.records.isEmpty {
                addStatus("No Slack accounts", to: menu)
            } else {
                for account in pool.records { addAccountRow(account) }
            }
        } else {
            addStatus("Accounts file unreadable", to: menu)
        }
        menu.addItem(.separator())
        let add = addAction("Add Slack Account…", action: #selector(chooseSignIn), to: menu)
        add.representedObject = SignInPurpose.newAccount
        add.isEnabled = pool != nil && isReady
        menu.addItem(.separator())
        if let command = server.lastCommand {
            let time = DateFormatter.localizedString(from: command.time, dateStyle: .none, timeStyle: .short)
            addStatus("Last command: \(command.name) · exit \(command.status) · \(time)", to: menu)
        } else {
            addStatus("Last command: none", to: menu)
        }
        let safeModeItem = addAction("Safe Mode", action: #selector(toggleSafeMode), to: menu)
        safeModeItem.state = settings?.safeMode == true ? .on : .off
        safeModeItem.isEnabled = settings != nil
        let activityItem = addAction("Activity Log…", action: #selector(openActivityLog), to: menu)
        activityItem.isEnabled = settings != nil
        let settingsItem = menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        settingsItem.isEnabled = settings != nil
        let syncItem = addAction(syncTitle, action: #selector(toggleSync), to: menu)
        switch engine.syncMenu?.menuSync {
        case .on:
            syncItem.state = .on
        case .off:
            syncItem.state = .off
        case .unavailable, .none:
            syncItem.isEnabled = false
        }
        let loginItem = addAction("Open at Login", action: #selector(toggleOpenAtLogin), to: menu)
        loginItem.state = isOpenAtLogin ? .on : .off
        let quit = menu.addItem(withTitle: "Quit SlackRemote", action: #selector(NSApplication.terminate(_:)),
                                keyEquivalent: "q")
        quit.target = NSApp
    }

    private func addAccountRow(_ account: AccountRecord) {
        guard let first = account.teams.first else { return }
        if account.state == .signedOut {
            let names = account.teams.map(\.name).joined(separator: ", ")
            let item = addAction("⚠ \(names) — Sign In Again…", action: #selector(chooseSignIn), to: menu)
            item.representedObject = SignInPurpose.signInAgain(account.id, first.id)
            return
        }
        let row = menu.addItem(withTitle: accountRowTitle(for: account), action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for team in account.teams { addWorkspaceSubmenu(for: team, to: submenu) }
        submenu.addItem(.separator())
        let add = addAction("Add Workspace…", action: #selector(chooseSignIn), to: submenu)
        add.representedObject = SignInPurpose.addWorkspace(account.id)
        let remove = addAction("Remove Account…", action: #selector(removeAccount), to: submenu)
        remove.representedObject = account.id
        row.submenu = submenu
    }

    private func accountRowTitle(for account: AccountRecord) -> String {
        guard let first = account.teams.first else { return "" }
        guard let settings else {
            let names = account.teams.map(\.name).joined(separator: ", ")
            return "\(names) — \(first.userName)"
        }
        if account.teams.count == 1 {
            let base = "\(first.name) — \(first.userName)"
            switch settings.workspaceAccess(for: first.id) {
            case .full: return base
            case .readOnly: return "\(base) — Read-only"
            case .locked: return "\(base) — Locked"
            }
        }
        let names = account.teams.map { team -> String in
            switch settings.workspaceAccess(for: team.id) {
            case .full: return team.name
            case .readOnly: return "\(team.name) (read-only)"
            case .locked: return "\(team.name) (locked)"
            }
        }.joined(separator: ", ")
        return "\(names) — \(first.userName)"
    }

    private func addWorkspaceSubmenu(for team: AccountRecord.Team, to menu: NSMenu) {
        let item = menu.addItem(withTitle: team.name, action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let current = settings?.workspaceAccess(for: team.id)
        let options: [(String, AccessPolicy.WorkspaceAccess)] = [
            ("Full Access", .full),
            ("Read-Only", .readOnly),
            ("Locked", .locked),
        ]
        for (title, access) in options {
            let choice = addAction(title, action: #selector(setWorkspaceAccess), to: submenu)
            choice.representedObject = WorkspaceAccessChoice(team: team.id, access: access)
            choice.state = current == access ? .on : .off
            choice.isEnabled = settings != nil
        }
        item.submenu = submenu
        item.isEnabled = settings != nil
    }

    @objc private func setWorkspaceAccess(_ sender: NSMenuItem) {
        guard let settings, let choice = sender.representedObject as? WorkspaceAccessChoice else { return }
        do {
            try settings.setWorkspaceAccess(choice.access, for: choice.team)
        } catch {
            let feedback = NSAlert()
            feedback.messageText = "SlackRemote could not save settings."
            feedback.runModal()
        }
    }

    @objc private func toggleSafeMode() {
        guard let settings else { return }
        do {
            try settings.setSafeMode(!settings.safeMode)
        } catch {
            let feedback = NSAlert()
            feedback.messageText = "SlackRemote could not save settings."
            feedback.runModal()
        }
    }

    @objc func openSettings() {
        openSettingsWindow(initialTab: .workspaces, switchToTab: nil)
    }

    @objc func openActivityLog() {
        openSettingsWindow(initialTab: .activity, switchToTab: .activity)
    }

    private func openSettingsWindow(initialTab: SettingsTab, switchToTab: SettingsTab?) {
        guard let settings else { return }
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(
                settings: settings,
                pool: pool,
                activityLog: activityLog,
                activityLogError: activityLogError,
                initialTab: initialTab,
                loadChannels: { [weak self] team in
                    guard let engine = self?.engine else { throw RemoteError.sessionUnavailable }
                    return try await engine.channels(for: team)
                },
                finished: { [weak self] in
                    self?.settingsWindow = nil
                    if let id = self?.settingsWindowID { self?.activation.release(id: id) }
                }
            )
        } else if let switchToTab {
            settingsWindow?.selectTab(switchToTab)
        }
        guard settingsWindow != nil else { return }
        activation.retain(id: settingsWindowID, deferToNextRunLoop: true) { [weak self] in
            self?.settingsWindow?.open()
        }
    }

    @objc private func chooseSignIn(_ sender: NSMenuItem) {
        if let purpose = sender.representedObject as? SignInPurpose { _ = openSignIn(purpose) }
    }

    private func openSignIn(_ purpose: SignInPurpose) -> SignInWindowController? {
        guard let pool else { return nil }
        if signIn == nil {
            signIn = SignInWindowController(purpose: purpose, pool: pool) { [weak self] in
                self?.signIn = nil
                if let id = self?.signInWindowID { self?.activation.release(id: id) }
            }
        }
        guard let signIn else { return nil }
        activation.retain(id: signInWindowID, deferToNextRunLoop: true) { [weak self] in
            self?.signIn?.open()
        }
        return signIn
    }

    /// Open the account sign-in window and optionally wait for its account record.
    func addAccount(wait: Bool, deadline: Date) async throws -> [TeamID]? {
        guard Date() < deadline else { throw RemoteError.timeout }
        guard let pool, signIn?.isAddingAccount != false, let window = openSignIn(.newAccount) else {
            throw RemoteError.sessionUnavailable
        }
        guard wait else { return nil }
        while true {
            try Task.checkCancellation()
            if let account = pool.records.first(where: { $0.id == window.accountID }) {
                return account.teams.map(\.id)
            }
            guard signIn === window else { throw RemoteError.signInCancelled }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw RemoteError.timeout }
            try await Task.sleep(for: .seconds(min(remaining, 0.15)))
        }
    }

    @objc private func removeAccount(_ sender: NSMenuItem) {
        guard let pool, let id = sender.representedObject as? AccountID,
              let record = pool.records.first(where: { $0.id == id }) else { return }
        let names = record.teams.map(\.name).joined(separator: ", ")
        let alert = NSAlert()
        alert.messageText = "Remove \(names)?"
        alert.informativeText = "SlackRemote signs out of these workspaces on this Mac."
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            do { try await removeAccount(id) }
            catch {
                let feedback = NSAlert()
                feedback.messageText = "SlackRemote could not finish removing this account."
                feedback.runModal()
            }
        }
    }

    /// Remove an account through the same profile cleanup used by the menu.
    func removeAccount(_ id: AccountID) async throws {
        guard let pool, let record = pool.records.first(where: { $0.id == id }) else {
            throw RemoteError.noAccount(team: nil)
        }
        let teams = record.teams.map(\.id)
        if signIn?.accountID == id { signIn?.close() }
        try await pool.remove(id)
        do {
            try settings?.removeWorkspaces(teams)
        } catch {
            NSLog("SlackRemote could not remove workspace settings: %@", error.localizedDescription)
        }
    }

    private func addStatus(_ title: String, to menu: NSMenu) {
        let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
    }

    @discardableResult
    private func addAction(_ title: String, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private var isOpenAtLogin: Bool { login.status == .enabled || login.status == .requiresApproval }

    func noteSyncChange() { rebuild() }

    private var syncTitle: String {
        guard let menuSync = engine.syncMenu?.menuSync, menuSync != .unavailable else {
            return "Sync Sessions with iCloud (unavailable)"
        }
        return "Sync Sessions with iCloud"
    }

    @objc private func toggleSync() {
        engine.syncMenu?.toggleEnabled()
    }

    @objc private func toggleOpenAtLogin() {
        setOpenAtLogin(!isOpenAtLogin)
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        do {
            if enabled { try login.register() }
            else { try login.unregister() }
        } catch {
            NSLog("SlackRemote could not update Open at Login: %@", error.localizedDescription)
        }
    }
}
