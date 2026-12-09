import AppKit
import ServiceManagement
import SlackRemoteCore
import SlackRemoteWeb

MainActor.assumeIsolated {
    if CommandLine.arguments.dropFirst() == ["--unregister"] {
        let login = SMAppService.mainApp
        do {
            if login.status == .enabled || login.status == .requiresApproval {
                try login.unregister()
            }
            UserDefaults.standard.removeObject(forKey: StatusMenu.hasLaunchedKey)
        } catch {
            NSLog("SlackRemote could not unregister Open at Login: %@", error.localizedDescription)
            exit(EXIT_FAILURE)
        }
    } else {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let activation = AppActivation()
        let approvals = ApprovalCenter(activation: activation)
        let pool = (try? AccountStore.load()).map { SessionPool(file: $0) }
        let settings = (try? AppSettings.load()).map { SettingsStore(settings: $0) }
        let activityLog: ActivityLog?
        let activityLogError: String?
        do {
            activityLog = try ActivityLog()
            activityLogError = nil
        } catch {
            NSLog("SlackRemote could not open activity log: %@", error.localizedDescription)
            activityLog = nil
            activityLogError = error.localizedDescription
        }
        let engine = Engine(pool: pool, settings: settings, approvals: approvals, activityLog: activityLog)
        if let server = try? HelperServer(callHandler: { call, file, client, _, emit in
            await engine.perform(call, file: file, client: client, emit: emit)
        }) {
            let statusMenu = StatusMenu(server: server, pool: pool, settings: settings, engine: engine,
                                        activation: activation, approvals: approvals,
                                        activityLog: activityLog, activityLogError: activityLogError)
            installMainMenu(settingsTarget: statusMenu, settingsAction: #selector(StatusMenu.openSettings),
                            settingsEnabled: settings != nil)
            engine.useMenu(statusMenu)
            withExtendedLifetime(statusMenu) { app.run() }
        }
    }
}
