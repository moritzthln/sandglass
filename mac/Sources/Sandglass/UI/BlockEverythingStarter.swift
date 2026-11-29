import SandglassAppCore
import SandglassCore
import SwiftUI

/// The control that starts blocking every group: a menu of lengths and a custom field.
///
/// Shared by the Block everything card and the settings door, because starting a block only
/// ever makes things stricter — it needs no passcode, so somebody standing at the locked door
/// can lock everything down without being let in. Ending one early is what the door guards, and
/// there is no way to do that here either.
@MainActor
struct BlockEverythingStarter: View {
    enum Style {
        /// The card's main action, filled.
        case card
        /// Under the door's Unlock, bordered, so Unlock stays the one filled button there.
        case door
    }

    let appState: AppState
    let style: Style

    @State private var showsCustom = false
    @State private var customMinutes = ""

    var body: some View {
        VStack(alignment: style == .door ? .center : .leading, spacing: 10) {
            menu
                .disabled(blockedReason != nil)
                .help(blockedReason ?? "Blocks every group until it ends")

            if showsCustom { customRow }
            if let blockedReason {
                SettingsStateRow(text: blockedReason, tone: .secondary)
            }
        }
    }

    @ViewBuilder private var menu: some View {
        switch style {
        case .card:
            PrimaryWideMenu(title: "Block everything for…") { items }
        case .door:
            Menu { items } label: { Text("Block everything for…") }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .fixedSize()
        }
    }

    @ViewBuilder private var items: some View {
        ForEach(Self.lengths, id: \.self) { minutes in
            Button(Self.label(minutes)) { start(minutes: minutes) }
        }
        Button("Custom…") { showsCustom = true }
    }

    /// The lengths a block is actually taken in, up to the four-hour ceiling, then any other.
    private static let lengths = [25, 50, 60, 120, 240]

    private static func label(_ minutes: Int) -> String {
        guard minutes >= 60, minutes % 60 == 0 else { return "\(minutes) minutes" }
        let hours = minutes / 60
        return hours == 1 ? "1 hour" : "\(hours) hours"
    }

    /// Why everything cannot be blocked right now, or `nil` when it can.
    ///
    /// Only the emergency pass stops one, and it stops one because starting a session *ends* a
    /// running pass while the week's pass stays spent — an hour bought once and lost to a misclick,
    /// with nothing left to buy it back with. Disabling the control says that before the fact; a
    /// confirmation dialogue would say it after, and cost a dialogue.
    private var blockedReason: String? {
        guard case .emergencyPass(let until) = appState.statusKind else { return nil }
        return "Emergency pass runs until \(appState.clockText(for: until))"
    }

    private var customRow: some View {
        HStack(spacing: 8) {
            TextField(Self.customPlaceholder, text: $customMinutes)
                .frame(width: 92)
                .onSubmit(startCustom)
            // The row outlives the menu that opened it, so a pass starting while it is on screen
            // has to close the same door the menu above is already holding shut.
            Button("Start", action: startCustom)
                .disabled(parsedCustomMinutes == nil || blockedReason != nil)
            Button("Cancel", action: dismissCustom)
        }
    }

    /// One minute to four hours.
    ///
    /// Blocking everything is the hardest thing this app does: it ends every running session and
    /// there is no way out but the week's emergency pass. So an unbounded field was a ten-hour lock
    /// two keystrokes away, bought by somebody who meant 60 and typed 600. Four hours is longer
    /// than any working block anybody sits through in one go, and short enough that a slip costs an
    /// afternoon rather than a day.
    private static let customRange = 1...240

    private static var customPlaceholder: String {
        "\(customRange.lowerBound)–\(customRange.upperBound) min"
    }

    /// `nil` disables Start, so a number outside the range is refused rather than quietly turned
    /// into one inside it: clamping 600 to 240 would start a block the user did not ask for, and
    /// this is not a control to be generous with.
    private var parsedCustomMinutes: Int? {
        guard let minutes = Int(customMinutes.trimmingCharacters(in: .whitespaces)),
              Self.customRange.contains(minutes) else { return nil }
        return minutes
    }

    private func startCustom() {
        guard let minutes = parsedCustomMinutes else { return }
        start(minutes: minutes)
    }

    private func start(minutes: Int) {
        appState.startFocusSession(minutes: minutes)
        dismissCustom()
    }

    private func dismissCustom() {
        showsCustom = false
        customMinutes = ""
    }
}
