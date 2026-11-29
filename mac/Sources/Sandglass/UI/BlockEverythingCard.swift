import SandglassAppCore
import SandglassCore
import SwiftUI

/// Blocking every group at once, for a while.
///
/// It lived in the menu bar popover and nowhere else, which made the hardest thing this app does
/// reachable only from a panel that closes when you look away. The popover is two items now, so
/// this is where it is — above the card that undoes it, against how often each is used. A page
/// that leads with its own escape hatch is an app that expects you to fail.
///
/// Named after its effect rather than after the engine's word for it. `RulesEngine` calls this a
/// focus session; a card called "Focus session" says what the code calls it, not what pressing it
/// does.
///
/// Two states and no third: one running, or none. There is deliberately no way to end one early —
/// that is the whole of what separates this from a break, and the only thing that lifts it is the
/// week's emergency pass, which is a row on the card below. The pass **lifts** it rather than
/// ending it: a four-hour block interrupted by an hour of relief still has three to run.
///
/// Through that hour the card says what the pass is holding off and when it comes back, rather
/// than either the running line (nothing is blocked) or the menu (which the pass disables anyway).
/// `AppState.focusSessionLine` is what is holding right now and goes quiet;
/// `heldFocusSessionLine` is what is waiting. Saying neither would keep a four-hour block secret
/// for an hour and then reimpose it out of nowhere.
@MainActor
struct BlockEverythingCard: View {
    let appState: AppState

    var body: some View {
        SettingsCard(
            "Block everything",
            help: "Every group at once, whatever each one's own budget and schedule say. It cannot be ended early and it ends a break that is running, so only the week's emergency pass lifts it — for that pass's hour, after which whatever is left of this goes on blocking. Blocking starts the moment you pick a length — including over whatever is in front of you right now."
        ) {
            // What is blocking, or what a pass is holding off until its hour is up. The menu is
            // dead through a pass either way — see `blockedReason` — so the held line stands in
            // its place rather than beside it.
            if let line = appState.focusSessionLine ?? appState.heldFocusSessionLine {
                SettingsStateRow(text: line)
            } else {
                BlockEverythingStarter(appState: appState, style: .card)
            }
        }
    }
}
