import AppKit
import SlackRemoteCore
import SwiftUI

/// Presents one floating approval panel per pending write and resumes each caller with the user's decision.
@MainActor
final class ApprovalCenter: NSObject, NSWindowDelegate {
    private struct PendingRequest {
        let panel: NSPanel
        let continuation: CheckedContinuation<ApprovalDecision, Never>
        let timeoutTask: Task<Void, Never>
    }

    private let activation: AppActivation
    private var pending: [UUID: PendingRequest] = [:]
    private var panelIDs: [ObjectIdentifier: UUID] = [:]
    private var nextCascadePoint: NSPoint = .zero
    var onChange: (() -> Void)?

    var pendingCount: Int { pending.count }

    init(activation: AppActivation) {
        self.activation = activation
        super.init()
    }

    /// Shows an approval panel for `request` and suspends until approved, denied, timed out, or cancelled.
    func decide(_ request: ApprovalRequest, timeout: Double) async -> ApprovalDecision {
        guard !Task.isCancelled else { return .cancelled }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .cancelled)
                    return
                }
                present(id: id, request: request, timeout: timeout, continuation: continuation)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resolve(id: id, with: .cancelled)
            }
        }
    }

    private func present(id: UUID, request: ApprovalRequest, timeout: Double,
                         continuation: CheckedContinuation<ApprovalDecision, Never>) {
        let boundedTimeout = max(0, timeout)
        let deadline = Date().addingTimeInterval(boundedTimeout)
        let view = ApprovalPanelView(request: request, deadline: deadline) { [weak self] decision in
            self?.resolve(id: id, with: decision)
        }
        let hostingView = NSHostingView(rootView: view)
        let fitting = hostingView.fittingSize
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: fitting),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Approve \(request.command)?"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace]
        panel.contentView = hostingView
        panel.defaultButtonCell = nil
        panel.delegate = self

        if pending.isEmpty || nextCascadePoint == .zero {
            panel.center()
            nextCascadePoint = panel.cascadeTopLeft(from: .zero)
        } else {
            nextCascadePoint = panel.cascadeTopLeft(from: nextCascadePoint)
        }

        let timeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(boundedTimeout))
                self?.resolve(id: id, with: .timedOut)
            } catch {}
        }

        pending[id] = PendingRequest(panel: panel, continuation: continuation, timeoutTask: timeoutTask)
        panelIDs[ObjectIdentifier(panel)] = id
        onChange?()

        activation.retain(id: id) { [weak panel] in
            NSApp.activate()
            panel?.makeKeyAndOrderFront(nil)
            panel?.orderFrontRegardless()
        }
    }

    private func resolve(id: UUID, with decision: ApprovalDecision, closePanel: Bool = true) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        panelIDs.removeValue(forKey: ObjectIdentifier(entry.panel))
        entry.timeoutTask.cancel()
        entry.panel.delegate = nil
        if closePanel {
            entry.panel.close()
        }
        if pending.isEmpty {
            nextCascadePoint = .zero
        }
        activation.release(id: id)
        onChange?()
        entry.continuation.resume(returning: decision)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let id = panelIDs[ObjectIdentifier(window)] else { return }
        resolve(id: id, with: .denied, closePanel: false)
    }
}

private struct ApprovalPanelView: View {
    private static let panelWidth: CGFloat = 460
    private static let contentPadding: CGFloat = 16
    private static let textBoxPadding: CGFloat = 8
    private static let minTextBoxHeight: CGFloat = 36
    private static let maxTextBoxHeight: CGFloat = 300

    let request: ApprovalRequest
    let deadline: Date
    let onDecide: (ApprovalDecision) -> Void

    private var location: String? {
        guard let conversation = request.conversation else { return nil }
        var line: String
        if let name = request.conversationName, !name.isEmpty {
            let prefix = conversation.kind == .directMessage ? "" : "#"
            line = "\(prefix)\(name) (\(conversation.rawValue))"
        } else {
            line = conversation.rawValue
        }
        if let thread = request.thread {
            line += ", thread \(thread)"
        }
        return line
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Approve \(request.command)?")
                .font(.headline)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    Text("As")
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                    Text("\(request.userName) in \(request.teamName)")
                        .textSelection(.enabled)
                }
                if let location {
                    GridRow {
                        Text("Where")
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                        Text(location)
                            .textSelection(.enabled)
                    }
                }
                GridRow {
                    Text("Action")
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                    Text(request.summary)
                        .textSelection(.enabled)
                }
            }

            if let previousText = request.previousText {
                textBox(previousText, label: "Current", maxHeight: Self.maxTextBoxHeight / 2)
            }
            if let text = request.text {
                if request.previousText != nil {
                    textBox(text, label: "New", maxHeight: Self.maxTextBoxHeight / 2)
                } else {
                    textBox(text)
                }
            }

            if let attachment = request.attachment {
                Label(attachment, systemImage: "paperclip")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            HStack {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("Denies automatically in \(Self.formatCountdown(until: deadline, from: context.date))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
                Button("Deny") {
                    onDecide(.denied)
                }
                .keyboardShortcut(.cancelAction)
                .help("Deny (Esc)")
                Button("Approve") {
                    onDecide(.approved)
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .help("Approve (⌘Return)")
            }
            .padding(.top, 4)
        }
        .padding(Self.contentPadding)
        .frame(width: Self.panelWidth)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func textBox(_ text: String, label: String? = nil, maxHeight: CGFloat = Self.maxTextBoxHeight) -> some View {
        if let label {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                scrollingText(text, maxHeight: maxHeight)
            }
        } else {
            scrollingText(text, maxHeight: maxHeight)
        }
    }

    private func scrollingText(_ text: String, maxHeight: CGFloat) -> some View {
        ScrollView {
            Text(text)
                .font(.system(.body, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(Self.textBoxPadding)
        }
        .frame(height: Self.textBoxHeight(for: text, maxHeight: maxHeight))
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
        )
    }

    private static func textBoxHeight(for text: String, maxHeight: CGFloat) -> CGFloat {
        let textWidth = panelWidth - (contentPadding + textBoxPadding) * 2
        let font = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let bounds = (text as NSString).boundingRect(
            with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        let height = ceil(bounds.height) + textBoxPadding * 2 + 4
        return min(maxHeight, max(minTextBoxHeight, height))
    }

    private static func formatCountdown(until deadline: Date, from now: Date) -> String {
        let remaining = max(0, Int(ceil(deadline.timeIntervalSince(now))))
        let minutes = remaining / 60
        let seconds = remaining % 60
        return "\(minutes):\(String(format: "%02d", seconds))"
    }
}
