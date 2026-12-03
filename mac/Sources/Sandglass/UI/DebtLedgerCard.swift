import SandglassAppCore
import SandglassCore
import SwiftUI

/// What "Open without the password" has cost, and the one way to bring it down: the holder of the
/// settings passcode marks money as paid. Nothing here deletes or edits a line.
@MainActor
struct DebtLedgerCard: View {
    let appState: AppState

    @State private var ledger = DebtLedger()
    @State private var settling = false

    var body: some View {
        SettingsCard("Debt ledger") {
            SettingsRow(
                "Owed",
                help: "Every “Open without the password” adds its group's price here. Whoever holds"
                    + " the settings passcode is paid by hand and marks it here. Nothing in the app"
                    + " removes a line.",
                caption: "Charged in total: \(ledger.totalCharged) €"
            ) {
                Text("\(ledger.balance) €")
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
            }
            if ledger.balance > 0 {
                SettingsRow("Mark as paid", help: "Asks for the settings passcode when one is set.") {
                    SecondaryPillButton(title: "Mark as paid…") { settling = true }
                }
            }
            if ledger.unreadableLines > 0 {
                SettingsStateRow(
                    text: "\(ledger.unreadableLines) line(s) of the ledger could not be read, so the"
                        + " amount may be too low.",
                    tone: .warning
                )
            }
            if !recent.isEmpty {
                Divider().overlay(Palette.hairline).padding(.vertical, 6)
                ForEach(recent) { entry in
                    HStack {
                        Text(Self.when(entry.ts)).foregroundStyle(.secondary)
                        Text(entry.kind == .bypass ? (entry.groupName ?? "A group") : "Paid")
                        Spacer()
                        Text(entry.kind == .bypass ? "+\(entry.euros) €" : "−\(entry.euros) €")
                            .monospacedDigit()
                            .foregroundStyle(entry.kind == .bypass ? Color.orange : Color.green)
                    }
                    .font(.callout)
                    .padding(.vertical, 2)
                }
            }
        }
        .sheet(isPresented: $settling) {
            SettleDebtSheet(
                owed: ledger.balance,
                asksPasscode: appState.config.settingsLock.passcode != nil,
                submit: { euros, passcode in
                    let problem = appState.settleDebt(euros: euros, passcode: passcode)
                    if problem == nil { reload() }
                    return problem
                },
                dismiss: { settling = false }
            )
        }
        // A bypass taken while the window is open shows up within a few seconds.
        .task {
            while !Task.isCancelled {
                reload()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var recent: [DebtEntry] {
        Array(ledger.entries.sorted { $0.ts > $1.ts }.prefix(8))
    }

    private func reload() {
        ledger = appState.debtLedger()
    }

    private static func when(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}

/// How much was paid, and the passcode that vouches for it.
@MainActor
private struct SettleDebtSheet: View {
    let owed: Int
    let asksPasscode: Bool
    let submit: (Int, String) -> String?
    let dismiss: () -> Void

    @State private var amount = 0
    @State private var passcode = ""
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 14) {
            Text("Mark as paid").font(.headline)
            Text("Owed: \(owed) €").foregroundStyle(.secondary)
            Stepper(value: $amount, in: 1...max(1, owed)) {
                Text("Paid: \(amount) €").monospacedDigit()
            }
            .frame(width: 220)
            if asksPasscode {
                SecureField("Settings passcode", text: $passcode)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .onSubmit(save)
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("Cancel", role: .cancel, action: dismiss)
                    .keyboardShortcut(.cancelAction)
                Button("Mark as paid", action: save)
                    .buttonStyle(.borderedProminent)
                    .disabled(asksPasscode && passcode.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 320)
        .onAppear { amount = max(1, owed) }
    }

    private func save() {
        let typed = passcode
        passcode = ""
        problem = submit(amount, typed)
        if problem == nil { dismiss() }
    }
}
