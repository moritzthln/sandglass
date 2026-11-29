import Darwin
import Foundation
import SandglassCore

// The uninstall protection's root service. See `UninstallGuard` for what it is for.
//
// Runs as root under launchd. Everything it does to the user's files — putting the app back,
// starting it — it does *as the user*, through `sudo -u`, so a symlink planted in a folder the
// user owns can never turn a root write into something else. The only things it writes as root
// are its own state and its own copy of the app, in a folder only root can change.

let fileManager = FileManager.default

func log(_ message: String) {
    FileHandle.standardError.write(Data(("sandglass-guard: " + message + "\n").utf8))
}

@discardableResult
func run(_ path: String, _ arguments: [String]) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return -1 }
    process.waitUntilExit()
    return process.terminationStatus
}

/// Runs a command as the protected user rather than as root.
@discardableResult
func runAsUser(_ state: GuardState, _ path: String, _ arguments: [String]) -> Int32 {
    run("/usr/bin/sudo", ["-n", "-u", "#\(state.uid)", path] + arguments)
}

func loadState() -> GuardState? {
    guard let data = fileManager.contents(atPath: UninstallGuard.stateFile) else { return nil }
    return try? SandglassJSON.decoder.decode(GuardState.self, from: data)
}

func save(_ state: GuardState) {
    guard let data = try? SandglassJSON.encoder.encode(state) else { return }
    let url = URL(fileURLWithPath: UninstallGuard.stateFile)
    do {
        try data.write(to: url, options: .atomic)
        chmod(UninstallGuard.stateFile, 0o644)
    } catch {
        log("could not save state: \(error)")
    }
}

/// The request the app left, read without following a symlink and only if it is small.
func readRequest(_ state: GuardState) -> GuardRequest? {
    let path = UninstallGuard.requestFile(home: state.home)
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    guard let data = try? handle.read(upToCount: 4096), !data.isEmpty else { return nil }
    return try? SandglassJSON.decoder.decode(GuardRequest.self, from: data)
}

/// `true` for a real directory, `false` for nothing or anything else (a symlink included).
func isDirectory(_ path: String) -> Bool? {
    var info = stat()
    guard lstat(path, &info) == 0 else { return nil }
    return (info.st_mode & S_IFMT) == S_IFDIR
}

func bundleInfo(_ appPath: String) -> (id: String, build: Int)? {
    guard let info = NSDictionary(contentsOfFile: appPath + "/Contents/Info.plist"),
          let id = info["CFBundleIdentifier"] as? String,
          let build = Int(info["CFBundleVersion"] as? String ?? "")
    else { return nil }
    return (id, build)
}

/// Keeps the root copy current: a newer, properly signed Sandglass in place of the installed one
/// replaces the copy, so an update is what comes back after a deletion, not the old version.
func refreshBackup(_ state: GuardState) {
    guard isDirectory(state.appPath) == true,
          let installed = bundleInfo(state.appPath),
          let kept = bundleInfo(UninstallGuard.backupApp),
          installed.id == kept.id, installed.build > kept.build,
          run("/usr/bin/codesign", ["--verify", "--deep", "--strict", state.appPath]) == 0
    else { return }
    let incoming = UninstallGuard.backupApp + ".incoming"
    try? fileManager.removeItem(atPath: incoming)
    guard run("/usr/bin/ditto", [state.appPath, incoming]) == 0 else { return }
    try? fileManager.removeItem(atPath: UninstallGuard.backupApp)
    if (try? fileManager.moveItem(atPath: incoming, toPath: UninstallGuard.backupApp)) != nil {
        log("kept copy updated to build \(installed.build)")
    }
}

/// The user sitting at the Mac, if it is the protected one: an app is only started into a
/// session that is actually there.
func protectedUserIsAtTheMac(_ state: GuardState) -> Bool {
    var info = stat()
    guard stat("/dev/console", &info) == 0 else { return false }
    return info.st_uid == state.uid
}

func sandglassIsRunning(_ state: GuardState) -> Bool {
    run("/usr/bin/pgrep", ["-u", "\(state.uid)", "-x", "Sandglass"]) == 0
}

/// Takes the service off the Mac: its copy, its state, its program and its launchd entry.
/// launchd stops the process at the last step.
func removeSelf() {
    log("the wait is over; removing the uninstall protection")
    try? fileManager.removeItem(atPath: UninstallGuard.stateDirectory)
    try? fileManager.removeItem(atPath: UninstallGuard.daemonPlist)
    try? fileManager.removeItem(atPath: UninstallGuard.helperPath)
    run("/bin/launchctl", ["bootout", "system/" + UninstallGuard.label])
    exit(0)
}

/// Seconds that have passed since the last look. Within one run of the service the monotonic
/// clock decides, which a changed system clock does not move. Across a restart — a reboot, most
/// often — there is nothing but the wall clock, and time spent switched off counts.
struct Elapsed {
    private var lastMonotonic: UInt64?

    mutating func next(since updatedAt: Date, now: Date) -> TimeInterval {
        let monotonic = clock_gettime_nsec_np(CLOCK_MONOTONIC)
        defer { lastMonotonic = monotonic }
        guard let lastMonotonic else { return max(0, now.timeIntervalSince(updatedAt)) }
        return Double(monotonic &- lastMonotonic) / 1_000_000_000
    }
}

guard getuid() == 0 else {
    log("must run as root")
    exit(1)
}
guard var state = loadState() else {
    log("no state at \(UninstallGuard.stateFile); nothing to protect")
    exit(0)
}

var elapsed = Elapsed()
var missingFor: TimeInterval = 0
var notRunningFor: TimeInterval = 0

while true {
    let now = Date()
    let passed = elapsed.next(since: state.updatedAt, now: now)
    if let request = readRequest(state) { state.apply(request) }
    if state.count(elapsed: passed, now: now) { removeSelf() }
    save(state)

    if isDirectory(state.appPath) == nil {
        missingFor += UninstallGuard.tickInterval
        if missingFor >= UninstallGuard.missingGrace,
           isDirectory(UninstallGuard.backupApp) == true {
            log("Sandglass is gone from \(state.appPath); putting it back")
            runAsUser(state, "/usr/bin/ditto", [UninstallGuard.backupApp, state.appPath])
        }
    } else {
        missingFor = 0
        refreshBackup(state)
    }

    if protectedUserIsAtTheMac(state), !sandglassIsRunning(state) {
        notRunningFor += UninstallGuard.tickInterval
        if notRunningFor >= UninstallGuard.notRunningGrace, isDirectory(state.appPath) == true {
            log("Sandglass is not running; starting it")
            run("/bin/launchctl", [
                "asuser", "\(state.uid)", "/usr/bin/sudo", "-n", "-u", "#\(state.uid)",
                "/usr/bin/open", "-g", "-a", state.appPath,
            ])
            notRunningFor = 0
        }
    } else {
        notRunningFor = 0
    }

    Thread.sleep(forTimeInterval: UninstallGuard.tickInterval)
}
