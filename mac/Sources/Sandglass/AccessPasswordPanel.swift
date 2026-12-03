import SandglassAppCore
import AppKit
import SwiftUI

/// The field a group that opens only with its password is opened with.
///
/// One view for both places it is typed: the pause screen in front of a blocked app, and the
/// small window a block page's "Enter password" raises. `submit` answers the line to show under
/// the field, or `nil` when there is nothing to say — usually because the group just opened and
/// whoever owns this view is about to take it away.
@MainActor
struct AccessPasswordField: View {
    let submit: (String) -> String?
    /// "Open without the password", where the group has a price. See `BypassOffer`.
    var bypass: BypassOffer?

    @State private var text = ""
    @State private var problem: String?
    @State private var confirmingBypass = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 10) {
            SecureField("Password", text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .focused($focused)
                .onSubmit(attempt)
            Button("Unlock", action: attempt)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(text.isEmpty)
            if let bypass {
                bypassControl(bypass)
            }
            if let problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { focused = true }
    }

    /// Two presses, so one stray click never runs up a debt: the first asks, the second pays.
    @ViewBuilder
    private func bypassControl(_ bypass: BypassOffer) -> some View {
        if confirmingBypass {
            VStack(spacing: 6) {
                Text("Add \(bypass.euros) € to the debt ledger and open?")
                    .font(.callout)
                HStack(spacing: 8) {
                    Button("Cancel") { confirmingBypass = false }
                    Button("Pay \(bypass.euros) € and open") {
                        confirmingBypass = false
                        problem = bypass.pay()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                }
            }
        } else {
            Button("Open without the password · \(bypass.euros) €") { confirmingBypass = true }
                .buttonStyle(.link)
        }
    }

    /// The field is emptied after every try, right or wrong: the typed password is not kept a
    /// moment longer than the one check it was typed for.
    private func attempt() {
        guard !text.isEmpty else { return }
        let typed = text
        text = ""
        problem = submit(typed)
    }
}

/// "Open without the password" for a group that has a price: what it costs, and what paying does.
/// `pay` answers the line to show under the field, or `nil` when the group opened.
struct BypassOffer {
    let euros: Int
    let pay: () -> String?
}

/// The small window a block page's "Enter password" button raises.
///
/// A window of the app's own rather than a field on the page, because whatever is typed into a
/// web page can end up in an address and the history. Small and ordinary rather than the full
/// pause screen: somebody asked for it by pressing a button, so it is a question, not a block.
/// One at a time — a second press replaces what the first one asked about.
///
/// The window's own close button is the Cancel button: it hands the keyboard back to the browser
/// the same way. And a window about a page that no longer needs its password is closed for it —
/// see `close(ifAbout:)`.
@MainActor
final class AccessPasswordPanel: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    /// The page the open prompt is about, and what leaving it does.
    private var asked: (target: String, cancel: () -> Void)?

    func show(
        name: String, target: String, bypass: BypassOffer? = nil,
        submit: @escaping (String) -> String?, cancel: @escaping () -> Void
    ) {
        let content = AccessPasswordPrompt(name: name, bypass: bypass, submit: submit, cancel: cancel)
        let window = panel ?? makePanel()
        window.contentView = NSHostingView(rootView: content)
        panel = window
        asked = (target, cancel)
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        asked = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
    }

    /// Closes the prompt when it is about `target`. The block it was asked under has ended or
    /// stopped asking for a password, and a field left standing would answer a question nobody is
    /// asking any more.
    func close(ifAbout target: String) {
        guard asked?.target == target else { return }
        close()
    }

    /// The red button. Left to itself it would hide the window and nothing else, with the browser
    /// still waiting behind it for the keyboard.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        asked?.cancel()
        close()
        return false
    }

    private func makePanel() -> NSPanel {
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 200),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.title = "Sandglass"
        // Above the browser it was asked from, which is the window somebody is looking at.
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.delegate = self
        return window
    }
}

/// What the panel shows: whose password it is, the field, and a way to leave.
@MainActor
private struct AccessPasswordPrompt: View {
    let name: String
    let bypass: BypassOffer?
    let submit: (String) -> String?
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text(name).font(.headline)
                Text("Opens only with its password.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            AccessPasswordField(submit: submit, bypass: bypass)
            Button("Cancel", role: .cancel, action: cancel)
                .keyboardShortcut(.cancelAction)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(width: 340)
    }
}
