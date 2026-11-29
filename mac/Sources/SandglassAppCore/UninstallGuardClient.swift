import Foundation
import SandglassCore

/// The app's side of the uninstall protection: putting the service in place once, with the Mac
/// password, and from then on leaving it requests and reading what it says.
///
/// The app never removes the service. Only the service does that, when the wait it was asked to
/// count has run out — which is the whole point of it.
public enum UninstallGuardClient {

    public enum Problem: Error, LocalizedError, Equatable {
        case alreadyInstalled
        case notInApplications
        case noHelperInBundle
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .alreadyInstalled:
                return "The protection is already on."
            case .notInApplications:
                return "Move Sandglass to /Applications first: that is the copy the protection "
                    + "keeps."
            case .noHelperInBundle:
                return "This copy of Sandglass has no protection service in it. Install a "
                    + "release build, or build it with scripts/build-app.sh."
            case .failed(let detail):
                return detail
            }
        }
    }

    public static let installedAppPath = "/Applications/Sandglass.app"

    /// Whether the service is in place.
    public static func isInstalled() -> Bool {
        FileManager.default.fileExists(atPath: UninstallGuard.daemonPlist)
    }

    /// What the service last wrote, or `nil` when it is not there.
    public static func state() -> GuardState? {
        guard let data = FileManager.default.contents(atPath: UninstallGuard.stateFile) else {
            return nil
        }
        return try? SandglassJSON.decoder.decode(GuardState.self, from: data)
    }

    /// Leaves a request for the service, which picks it up within seconds.
    public static func send(_ request: GuardRequest, home: String = NSHomeDirectory()) throws {
        let url = URL(fileURLWithPath: UninstallGuard.requestFile(home: home))
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try SandglassJSON.encoder.encode(request).write(to: url, options: .atomic)
    }

    /// Puts the service in place with `wait`, asking for the Mac password in the system's own
    /// dialog. Refuses while one is installed: putting it in again would reset its countdown and
    /// its wait, which is a way round both.
    public static func install(
        wait: TimeInterval, appPath: String = Bundle.main.bundlePath
    ) async throws {
        guard !isInstalled() else { throw Problem.alreadyInstalled }
        // A copy started from Downloads runs from a random, read-only place macOS moves it to;
        // protecting that would protect nothing and leave the real one unguarded.
        guard appPath == installedAppPath else { throw Problem.notInApplications }
        let helper = appPath + "/Contents/MacOS/" + UninstallGuard.bundledHelperName
        guard FileManager.default.isExecutableFile(atPath: helper) else {
            throw Problem.noHelperInBundle
        }

        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("sandglass-guard-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let state = GuardState(
            uid: getuid(), userName: NSUserName(), home: NSHomeDirectory(), appPath: appPath,
            wait: wait, updatedAt: Date()
        )
        let stateFile = staging.appendingPathComponent("state.json")
        try SandglassJSON.encoder.encode(state).write(to: stateFile)
        let plistFile = staging.appendingPathComponent("guard.plist")
        try daemonPlist().write(to: plistFile)

        let q = MacSystemDNS.shellQuoted
        let commands = [
            "/bin/mkdir -p \(q(UninstallGuard.stateDirectory)) /Library/PrivilegedHelperTools",
            "/usr/sbin/chown root:wheel \(q(UninstallGuard.stateDirectory))",
            "/bin/chmod 755 \(q(UninstallGuard.stateDirectory))",
            "/bin/rm -rf \(q(UninstallGuard.backupApp))",
            "/usr/bin/ditto \(q(appPath)) \(q(UninstallGuard.backupApp))",
            "/usr/bin/install -o root -g wheel -m 755 \(q(helper)) \(q(UninstallGuard.helperPath))",
            "/usr/bin/install -o root -g wheel -m 644 \(q(stateFile.path)) \(q(UninstallGuard.stateFile))",
            "/usr/bin/install -o root -g wheel -m 644 \(q(plistFile.path)) \(q(UninstallGuard.daemonPlist))",
            "/bin/launchctl bootstrap system \(q(UninstallGuard.daemonPlist))",
        ]
        do {
            try await MacSystemDNS.runAsAdministrator(
                commands, prompt: "Sandglass wants to protect itself from being uninstalled."
            )
        } catch let error as SystemDNSError {
            throw Problem.failed(error.localizedDescription)
        }
    }

    /// The launchd job: started at boot, and started again if it ever stops other than by
    /// finishing its own job. Its last words go to a log beside its state.
    static func daemonPlist() throws -> Data {
        let plist: [String: Any] = [
            "Label": UninstallGuard.label,
            "ProgramArguments": [UninstallGuard.helperPath],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "StandardErrorPath": UninstallGuard.stateDirectory + "/guard.log",
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }
}
