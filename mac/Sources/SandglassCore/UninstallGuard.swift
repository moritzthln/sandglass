import Foundation

/// The uninstall protection: a small root service that keeps Sandglass on the Mac, and lets it go
/// only a chosen while after somebody asks.
///
/// What it does, every few seconds, while it is installed:
///
/// - a deleted `Sandglass.app` comes back from a copy only root can change;
/// - a Sandglass that is not running is started again;
/// - a request to uninstall starts a countdown, and only when that runs out does the service
///   remove itself. Then Sandglass is an ordinary app again and goes like one.
///
/// It is friction, not a fortress: the administrator of a Mac can remove a root service by hand.
/// What it takes away is the impulsive route — dragging the app to the Bin, switching it off in
/// a weak minute — which is the one a blocker has to survive.
///
/// This file is the part with no side effects: where everything lives, what a request is, and
/// how a request and the passing of time change the service's state. `SandglassGuard` is the
/// service that acts on it; the app writes requests and reads the state.
public enum UninstallGuard {
    public static let label = "io.github.moritzthln.sandglass.guard"

    /// The shortest and longest wait. An hour at least, or the protection is a formality; a month
    /// at most, so a slip of the keyboard cannot lock the app onto a Mac for a year.
    public static let minimumWait: TimeInterval = 3600
    public static let maximumWait: TimeInterval = 30 * 86400

    /// How often the service looks. Short enough that a deleted app is back before anybody has
    /// emptied the Bin, long enough to cost nothing.
    public static let tickInterval: TimeInterval = 10

    /// How long the app may be missing, or not running, before the service steps in. The install
    /// script takes the app away for a moment on every update and starts it again seconds later;
    /// the service must not race it.
    public static let missingGrace: TimeInterval = 30
    public static let notRunningGrace: TimeInterval = 60

    public static let stateDirectory = "/Library/Application Support/Sandglass Guard"
    public static let stateFile = stateDirectory + "/state.json"
    public static let backupApp = stateDirectory + "/Sandglass.app"
    public static let helperPath = "/Library/PrivilegedHelperTools/" + label
    public static let daemonPlist = "/Library/LaunchDaemons/" + label + ".plist"
    /// The helper's name inside the app bundle, next to the app's own executable.
    public static let bundledHelperName = "SandglassGuard"

    /// Where the app leaves its requests: in the user's own folder, because the app cannot write
    /// anywhere root reads from. The service only ever reads this file.
    public static func requestFile(home: String) -> String {
        home + "/Library/Application Support/Sandglass/guard-request.json"
    }

    /// A wait inside the allowed range.
    public static func clampedWait(_ seconds: TimeInterval) -> TimeInterval {
        min(max(seconds, minimumWait), maximumWait)
    }
}

/// What the app asks of the service. Each carries a fresh id, and the service acts on an id once:
/// the file stays where it is, so reading it again must change nothing.
public struct GuardRequest: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Start the countdown to the service removing itself.
        case uninstall
        /// A new wait. Longer takes effect at once; shorter only once the current wait has run.
        case setWait
        /// Drop whatever countdown is running.
        case cancel
    }

    public var id: String
    public var kind: Kind
    public var wait: TimeInterval?

    public init(id: String = UUID().uuidString, kind: Kind, wait: TimeInterval? = nil) {
        self.id = id
        self.kind = kind
        self.wait = wait
    }
}

/// Everything the service knows. Written by root, readable by everybody, so the app can show it.
public struct GuardState: Codable, Equatable, Sendable {
    /// A change that waits for the countdown.
    public struct Pending: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case uninstall, shortenWait }
        public var kind: Kind
        /// The wait a `shortenWait` sets once it is due.
        public var newWait: TimeInterval?
        /// Seconds of the countdown still to run, as of `GuardState.updatedAt`. Counted down by
        /// time that actually passed rather than stored as a date, so moving the clock forward
        /// does not end it early.
        public var remaining: TimeInterval

        public init(kind: Kind, newWait: TimeInterval? = nil, remaining: TimeInterval) {
            self.kind = kind
            self.newWait = newWait
            self.remaining = remaining
        }
    }

    /// The user the service keeps Sandglass running for.
    public var uid: UInt32
    public var userName: String
    public var home: String
    /// Where Sandglass is installed, normally `/Applications/Sandglass.app`.
    public var appPath: String
    public var wait: TimeInterval
    public var pending: Pending?
    public var lastRequestID: String?
    /// When `pending.remaining` was last counted. For the app's display, and for the time the
    /// Mac spent switched off.
    public var updatedAt: Date

    public init(
        uid: UInt32, userName: String, home: String, appPath: String, wait: TimeInterval,
        pending: Pending? = nil, lastRequestID: String? = nil, updatedAt: Date
    ) {
        self.uid = uid
        self.userName = userName
        self.home = home
        self.appPath = appPath
        self.wait = UninstallGuard.clampedWait(wait)
        self.pending = pending
        self.lastRequestID = lastRequestID
        self.updatedAt = updatedAt
    }

    /// Acts on a request, once per id.
    public mutating func apply(_ request: GuardRequest) {
        guard request.id != lastRequestID else { return }
        lastRequestID = request.id
        switch request.kind {
        case .uninstall:
            // Asking twice does not restart the countdown; asking after a shorter wait was
            // queued replaces it, at the full current wait.
            if pending?.kind == .uninstall { return }
            pending = Pending(kind: .uninstall, remaining: wait)
        case .setWait:
            guard let asked = request.wait else { return }
            let next = UninstallGuard.clampedWait(asked)
            if next >= wait {
                wait = next
                if pending?.kind == .shortenWait { pending = nil }
            } else if pending?.kind != .uninstall {
                // A running uninstall countdown is not traded for a shorter wait: that would
                // start the same countdown over, which buys nothing and loses the place.
                pending = Pending(kind: .shortenWait, newWait: next, remaining: wait)
            }
        case .cancel:
            pending = nil
        }
    }

    /// Counts `elapsed` seconds off the countdown. Answers `true` when the service should remove
    /// itself now.
    public mutating func count(elapsed: TimeInterval, now: Date) -> Bool {
        updatedAt = now
        guard var running = pending else { return false }
        running.remaining -= max(0, elapsed)
        guard running.remaining <= 0 else {
            pending = running
            return false
        }
        pending = nil
        switch running.kind {
        case .uninstall:
            return true
        case .shortenWait:
            wait = UninstallGuard.clampedWait(running.newWait ?? wait)
            return false
        }
    }

    /// Seconds left on the countdown at `now`, as the app shows it.
    public func remaining(at now: Date) -> TimeInterval? {
        guard let pending else { return nil }
        return max(0, pending.remaining - max(0, now.timeIntervalSince(updatedAt)))
    }
}

/// A wait in the words the settings page uses: `1 hour`, `3 days`, `1 day 6 hours`, `25 min`.
public enum GuardWaitCopy {
    public static func text(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.up))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        func unit(_ value: Int, _ name: String) -> String {
            "\(value) \(name)\(value == 1 ? "" : "s")"
        }
        if days > 0 {
            return hours > 0 ? unit(days, "day") + " " + unit(hours, "hour") : unit(days, "day")
        }
        if hours > 0 {
            return minutes > 0 ? unit(hours, "hour") + " \(minutes) min" : unit(hours, "hour")
        }
        return "\(max(1, minutes)) min"
    }
}
