import Foundation
import SandglassCore

/// "Open without the password" and the debt ledger it writes to.
///
/// A group with a price (`GroupSettings.bypassEuros`) can be opened without its password; the
/// price is written to `debts.jsonl` first and the group opens only once it is on disk. Only the
/// holder of the settings passcode marks money as paid, and nothing in the app removes a line.
extension AppState {

    /// What skipping the password of the app in front costs, or `nil` where it cannot be skipped.
    public func bypassQuote(targetID: String) -> BypassQuote? {
        ledger.bypassQuote(targetID: targetID)
    }

    /// The same for a page in a browser.
    public func bypassQuote(forURL url: String) -> BypassQuote? {
        ledger.bypassQuote(url: url)
    }

    /// Skips the password for the quoted price. Answers the attempt, or `nil` when the debt could
    /// not be written — then nothing opened. Finishes the mutation like a password does, so every
    /// tab parked on the block page is re-decided on the spot.
    public func openWithoutPassword(_ quote: BypassQuote) -> AccessAttempt? {
        let result = try? ledger.openWithoutPassword(quote)
        finishMutation()
        return result
    }

    /// Everything the ledger holds, read from disk.
    public func debtLedger() -> DebtLedger {
        ledger.debtBook.load()
    }

    /// Marks `euros` as paid. Asks for the settings passcode when one is set, through the same
    /// counter as every other place it is typed. `nil` means it was written; anything else is the
    /// line to show.
    public func settleDebt(euros: Int, passcode: String) -> String? {
        guard euros > 0 else { return "Enter an amount above zero." }
        switch ledger.verifySettingsPasscode(passcode) {
        case nil, .noSettingsPasscode?:
            break
        case let failed?:
            finishMutation()
            return AccessCopy.problem(after: failed) ?? "That passcode doesn't match."
        }
        do {
            try ledger.debtBook.append(DebtEntry(ts: clock.now, kind: .settled, euros: euros))
        } catch {
            return "Could not write it down: " + error.localizedDescription
        }
        finishMutation()
        return nil
    }
}

/// What the screens say about paying instead of the password.
public enum BypassCopy {
    /// The debt could not be written, so nothing opened.
    public static let notWritten =
        "Could not write the debt down, so nothing opened. Try again, or use the password."
}
