import SandglassAppCore
import SandglassCore
import SwiftUI

/// The uninstall protection: on with a chosen wait, and from then on a wait before Sandglass can
/// be removed.
///
/// Turning it on needs the Mac password once and nothing else, because it only makes things
/// stricter. Everything that loosens it — asking to uninstall, a shorter wait — is a request the
/// service counts down before it acts, so there is nothing here for the settings lock to hold.
@MainActor
struct UninstallProtectionCard: View {
    @State private var problem: String?
    @State private var busy = false
    /// The request just sent, until the service says it has read it.
    @State private var sentRequestID: String?
    @State private var custom: CustomTarget?
    @State private var customHours = ""

    private enum CustomTarget { case install, change }

    var body: some View {
        SettingsCard("Uninstall protection", help: Self.help) {
            TimelineView(.periodic(from: .now, by: 5)) { context in
                rows(state: UninstallGuardClient.state(), now: context.date)
            }
        }
    }

    static let help = "A small service with administrator rights keeps Sandglass on this Mac. A deleted copy comes back within a minute, and a Sandglass that stopped is started again.\n\nTo remove Sandglass, ask here first. After the wait you chose, the service takes itself away and Sandglass can be deleted like any other app. Until then you can take the request back.\n\nA longer wait applies at once; a shorter one only once the current wait has passed. Updates keep working. A newer Sandglass signed with the same certificate replaces the kept copy, and the service with it; a downloaded release is signed ad hoc, so its kept copy stays the version the protection was turned on with.\n\nThis is friction, not a fortress: whoever knows the Mac's administrator password can remove the service in Terminal. It is there for the weak minute, not for a determined administrator."

    @ViewBuilder private func rows(state: GuardState?, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let state, UninstallGuardClient.isInstalled() {
                installedRows(state: state, now: now)
            } else {
                SettingsRow(
                    "Protect Sandglass from being uninstalled",
                    caption: "Off. Sandglass can be deleted like any app."
                ) {
                    waitMenu(title: "Turn on with a wait of…", target: .install)
                        .disabled(busy)
                }
            }
            if custom != nil { customRow }
            if let sentRequestID, state?.lastRequestID != sentRequestID, state != nil {
                SettingsStateRow(text: "Passing that on to the protection…", tone: .secondary)
            }
            if let problem { SettingsStateRow(text: problem, tone: .warning) }
        }
    }

    @ViewBuilder private func installedRows(state: GuardState, now: Date) -> some View {
        SettingsRow(
            "Protect Sandglass from being uninstalled",
            caption: "On. Removing Sandglass takes \(GuardWaitCopy.text(state.wait)) after you ask."
        ) { EmptyView() }
        if let pending = state.pending, let left = state.remaining(at: now) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                SettingsStateRow(text: pendingLine(pending, left: left), tone: .warning)
                SecondaryPillButton(title: "Take it back") { send(.init(kind: .cancel)) }
            }
        } else {
            SettingsRow("Wait before uninstalling") {
                waitMenu(title: GuardWaitCopy.text(state.wait), target: .change)
            }
            SettingsRow(
                "Uninstall Sandglass",
                caption: "Starts the wait. When it is over the protection removes itself."
            ) {
                SecondaryPillButton(title: "Ask to uninstall") { send(.init(kind: .uninstall)) }
            }
        }
    }

    private func pendingLine(_ pending: GuardState.Pending, left: TimeInterval) -> String {
        let time = GuardWaitCopy.text(left)
        switch pending.kind {
        case .uninstall:
            return "Uninstall asked for. The protection ends in \(time); then Sandglass can be "
                + "deleted like any app."
        case .shortenWait:
            return "The wait becomes \(GuardWaitCopy.text(pending.newWait ?? 0)) in \(time)."
        }
    }

    // MARK: - Choosing a wait

    /// The waits people actually pick, then any other in hours.
    private static let hours = [1, 6, 24, 72, 168]
    private static let customRange = 1...720

    private func waitMenu(title: String, target: CustomTarget) -> some View {
        Menu {
            ForEach(Self.hours, id: \.self) { hours in
                Button(GuardWaitCopy.text(TimeInterval(hours) * 3600)) {
                    choose(TimeInterval(hours) * 3600, for: target)
                }
            }
            Button("Custom…") { custom = target }
        } label: {
            Text(title)
        }
        .menuStyle(.button)
        .fixedSize()
    }

    private var customRow: some View {
        HStack(spacing: 8) {
            TextField("\(Self.customRange.lowerBound)–\(Self.customRange.upperBound) hours", text: $customHours)
                .frame(width: 110)
                .onSubmit(chooseCustom)
            Button("Set", action: chooseCustom).disabled(parsedHours == nil)
            Button("Cancel") { dismissCustom() }
        }
        .padding(.vertical, 4)
    }

    private var parsedHours: Int? {
        guard let hours = Int(customHours.trimmingCharacters(in: .whitespaces)),
              Self.customRange.contains(hours) else { return nil }
        return hours
    }

    private func chooseCustom() {
        guard let hours = parsedHours, let target = custom else { return }
        choose(TimeInterval(hours) * 3600, for: target)
    }

    private func dismissCustom() {
        custom = nil
        customHours = ""
    }

    private func choose(_ wait: TimeInterval, for target: CustomTarget) {
        dismissCustom()
        switch target {
        case .install: install(wait: wait)
        case .change: send(.init(kind: .setWait, wait: wait))
        }
    }

    // MARK: - Acting

    private func install(wait: TimeInterval) {
        busy = true
        problem = nil
        Task {
            do {
                try await UninstallGuardClient.install(wait: wait)
            } catch {
                problem = error.localizedDescription
            }
            busy = false
        }
    }

    private func send(_ request: GuardRequest) {
        do {
            try UninstallGuardClient.send(request)
            sentRequestID = request.id
            problem = nil
        } catch {
            problem = "Could not pass that on: " + error.localizedDescription
        }
    }
}
