import AppKit

/// Tracks open helper windows so the app becomes `.regular` while any window is visible and returns to `.accessory` when all close.
@MainActor
final class AppActivation {
    private var activeWindows: Set<UUID> = []

    /// Registers an open window and activates the app so its window can take focus.
    func retain(id: UUID, deferToNextRunLoop: Bool = false, show: @escaping @MainActor () -> Void) {
        activeWindows.insert(id)
        NSApp.setActivationPolicy(.regular)
        let present: @MainActor () -> Void = { [weak self] in
            guard self?.activeWindows.contains(id) == true else { return }
            show()
            if !NSApp.isActive, Bundle.main.bundleURL.pathExtension == "app" {
                // Reopening the running app lets Launch Services activate its key window.
                NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: .init())
            }
        }
        if deferToNextRunLoop {
            // Wait for the status menu to finish closing before requesting activation.
            DispatchQueue.main.async { MainActor.assumeIsolated { present() } }
        } else {
            present()
        }
    }

    /// Unregisters a closed window and returns to `.accessory` once no tracked windows remain.
    func release(id: UUID) {
        activeWindows.remove(id)
        if activeWindows.isEmpty {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
