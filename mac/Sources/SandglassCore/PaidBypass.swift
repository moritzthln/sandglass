import Foundation

/// What skipping a group's password costs right now.
public struct BypassQuote: Equatable, Sendable {
    public let groupID: String
    public let groupName: String
    public let euros: Int
}

// MARK: - The engine's half

/// "Open without the password": the group's password skipped for the price its settings name.
///
/// Offered only where the password is the one thing in the way — the same rung `tryAccess` asks
/// for — so a price never opens a strict window the password does not, a dated block or "Block
/// everything". What it opens is what the password would have: one access session.
///
/// The engine only quotes and opens. Writing the debt down comes in between and belongs to the
/// caller (`AppState.openWithoutPassword`), which opens nothing unless the write succeeded.
extension RulesEngine {

    public func bypassQuote(targetID: String) -> BypassQuote? {
        advanceToNow()
        return lookup.managed(targetID: targetID).flatMap(quote)
    }

    public func bypassQuote(url: String) -> BypassQuote? {
        advanceToNow()
        return lookup.managed(url: url).flatMap(quote)
    }

    /// Opens the group for one access session if `quote` still stands: same group, same price,
    /// and the password still the one thing in the way. Anything else is refused untouched and
    /// `record` is not called.
    ///
    /// `record` writes the debt down and runs **before** the session starts: when it throws,
    /// nothing opens and the error goes to the caller. A bypass nobody wrote down would be free.
    public func openPaidBypass(
        _ quote: BypassQuote, record: (BypassQuote) throws -> Void
    ) rethrows -> AccessAttempt {
        advanceToNow()
        guard let settings = config.activeSettings(forGroup: quote.groupID) else {
            return .refused(.notManaged)
        }
        let managed = GroupLookup.Managed(groupID: quote.groupID, settings: settings)
        guard self.quote(managed) == quote else { return .refused(decision(for: managed)) }
        try record(quote)
        return .unlocked(sessionSeconds: startAccessSession(managed))
    }

    private func quote(_ managed: GroupLookup.Managed) -> BypassQuote? {
        guard let euros = managed.settings.bypassEuros, euros > 0,
              managed.settings.accessPassword != nil,
              case .blocked(.passwordRequired, _) = decision(for: managed) else { return nil }
        return BypassQuote(
            groupID: managed.groupID, groupName: managed.settings.name ?? managed.groupID, euros: euros
        )
    }
}
