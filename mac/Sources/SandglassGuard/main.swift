import Darwin
import Foundation
import SandglassCore

// The uninstall protection's root service. See `UninstallGuard` for what it is for.
//
// Runs as root under launchd. Two rules keep it from being turned against the Mac:
//
// - Everything it does to places the user controls — putting the app back, moving a broken copy
//   aside, starting the app — it does *as the user*, through `sudo -u`, so a planted symlink can
//   never turn a root write into something else.
// - What it reads from places the user controls it reads as a small regular file, never through
//   a symlink, never a FIFO, and it trusts a new copy of the app only after copying it into its
//   own folder and checking it there, against the certificate the installed copy was signed with.

let fileManager = FileManager.default

func log(_ message: String) {
    FileHandle.standardError.write(Data(("sandglass-guard: " + message + "\n").utf8))
}

/// Runs a program and answers its exit status and standard output.
@discardableResult
func run(_ path: String, _ arguments: [String], output: Bool = false) -> (status: Int32, out: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = output ? pipe : FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return (-1, "") }
    let data = output ? pipe.fileHandleForReading.readDataToEndOfFile() : Data()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// Runs a command as the protected user rather than as root.
@discardableResult
func runAsUser(_ state: GuardState, _ path: String, _ arguments: [String]) -> Int32 {
    run("/usr/bin/sudo", ["-n", "-u", "#\(state.uid)", path] + arguments).status
}

/// A small regular file, read without following a symlink at the last step and without ever
/// blocking on a FIFO or a device. `owner`, when given, must own it.
func readSmallFile(_ path: String, limit: Int = 64 * 1024, owner: uid_t? = nil) -> Data? {
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, Int(info.st_size) <= limit,
          owner.map({ info.st_uid == $0 }) ?? true
    else { return nil }
    return try? handle.read(upToCount: limit)
}

func loadState() -> GuardState? {
    guard let data = readSmallFile(UninstallGuard.stateFile, owner: 0) else { return nil }
    return try? SandglassJSON.decoder.decode(GuardState.self, from: data)
}

func save(_ state: GuardState) {
    guard let data = try? SandglassJSON.encoder.encode(state) else { return }
    do {
        try data.write(to: URL(fileURLWithPath: UninstallGuard.stateFile), options: .atomic)
        chmod(UninstallGuard.stateFile, 0o644)
    } catch {
        log("could not save state: \(error)")
    }
}

/// The request the app left: the user's own small regular file, or nothing.
func readRequest(_ state: GuardState) -> GuardRequest? {
    guard let data = readSmallFile(
        UninstallGuard.requestFile(home: state.home), limit: 4096, owner: state.uid
    ) else { return nil }
    return try? SandglassJSON.decoder.decode(GuardRequest.self, from: data)
}

/// `true` for a real directory, `false` for anything else (a symlink included), `nil` for nothing.
func isDirectory(_ path: String) -> Bool? {
    var info = stat()
    guard lstat(path, &info) == 0 else { return nil }
    return (info.st_mode & S_IFMT) == S_IFDIR
}

func bundleInfo(_ appPath: String) -> (id: String, build: Int)? {
    guard let data = readSmallFile(appPath + "/Contents/Info.plist"),
          let info = try? PropertyListSerialization.propertyList(from: data, format: nil)
            as? [String: Any],
          let id = info["CFBundleIdentifier"] as? String,
          let build = Int(info["CFBundleVersion"] as? String ?? "")
    else { return nil }
    return (id, build)
}

func executable(_ appPath: String) -> String { appPath + "/Contents/MacOS/Sandglass" }

/// Whether the installed copy is a whole Sandglass: a real bundle, the right identifier, an
/// executable that is a regular file and can be run. A bundle with its insides taken out is as
/// gone as one that was deleted.
func installedCopyIsWhole(_ state: GuardState) -> Bool {
    guard isDirectory(state.appPath) == true,
          let installed = bundleInfo(state.appPath),
          installed.id == bundleInfo(UninstallGuard.backupApp)?.id
    else { return false }
    var info = stat()
    guard lstat(executable(state.appPath), &info) == 0 else { return false }
    return (info.st_mode & S_IFMT) == S_IFREG && (info.st_mode & 0o111) != 0
}

/// The requirement a new copy must meet: signed by the same certificate as the copy that was
/// installed with the Mac password. `nil` for an ad-hoc signed copy, which has no certificate to
/// hold a new one to — its kept copy then stays the version it was.
func signerRequirement() -> String? {
    let folder = NSTemporaryDirectory() + "sandglass-guard-certs-" + UUID().uuidString
    try? fileManager.createDirectory(atPath: folder, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(atPath: folder) }
    run("/usr/bin/codesign", ["-d", "--extract-certificates=\(folder)/cert", UninstallGuard.backupApp])
    guard let leaf = fileManager.contents(atPath: folder + "/cert0") else { return nil }
    let digest = run("/usr/bin/shasum", ["-a", "1", folder + "/cert0"], output: true).out
    guard !leaf.isEmpty, let hash = digest.split(separator: " ").first, hash.count == 40 else {
        return nil
    }
    return "certificate leaf = H\"\(hash)\""
}

/// Keeps the root copy current: a newer Sandglass signed by the same certificate replaces it, so
/// an update is what comes back after a deletion. The new copy is checked only once it sits in
/// root's own folder, where it can no longer change between the check and its use.
func refreshBackup(_ state: GuardState) {
    guard let installed = bundleInfo(state.appPath),
          let kept = bundleInfo(UninstallGuard.backupApp),
          installed.id == kept.id, installed.build > kept.build,
          let requirement = signerRequirement()
    else { return }
    let incoming = UninstallGuard.backupApp + ".incoming"
    try? fileManager.removeItem(atPath: incoming)
    defer { try? fileManager.removeItem(atPath: incoming) }
    guard run("/usr/bin/ditto", [state.appPath, incoming]).status == 0,
          bundleInfo(incoming).map({ $0.id == kept.id && $0.build > kept.build }) == true,
          run("/usr/bin/codesign", [
              "--verify", "--deep", "--strict", "-R=" + requirement, incoming,
          ]).status == 0
    else { return }
    try? fileManager.removeItem(atPath: UninstallGuard.backupApp)
    guard (try? fileManager.moveItem(atPath: incoming, toPath: UninstallGuard.backupApp)) != nil
    else { return }
    log("kept copy updated to build \(bundleInfo(UninstallGuard.backupApp)?.build ?? 0)")
    updateHelperIfNewer()
}

/// The service updates itself from the kept copy, which has just passed the signer check: a fix
/// to the service ships with the app like everything else. launchd starts the new one, because
/// an exit with a failure status is one `KeepAlive` answers.
func updateHelperIfNewer() {
    let bundled = UninstallGuard.backupApp + "/Contents/MacOS/" + UninstallGuard.bundledHelperName
    guard let fresh = fileManager.contents(atPath: bundled),
          fresh != fileManager.contents(atPath: UninstallGuard.helperPath)
    else { return }
    let staged = UninstallGuard.helperPath + ".incoming"
    guard fileManager.createFile(atPath: staged, contents: fresh, attributes: [.posixPermissions: 0o755]),
          rename(staged, UninstallGuard.helperPath) == 0
    else { return }
    log("service updated from the kept copy; restarting")
    exit(1)
}

/// Puts the kept copy back, as the user. Whatever stands at the app's place is moved aside first,
/// so a broken copy is kept for its owner rather than deleted.
func restore(_ state: GuardState) {
    if isDirectory(state.appPath) != nil {
        let aside = state.appPath + ".broken-" + String(Int(Date().timeIntervalSince1970))
        runAsUser(state, "/bin/mv", [state.appPath, aside])
    }
    runAsUser(state, "/usr/bin/ditto", [UninstallGuard.backupApp, state.appPath])
}

/// The user sitting at the Mac, if it is the protected one: an app is only started into a
/// session that is actually there.
func protectedUserIsAtTheMac(_ state: GuardState) -> Bool {
    var info = stat()
    guard stat("/dev/console", &info) == 0 else { return false }
    return info.st_uid == state.uid
}

/// Whether Sandglass itself is running: a process of the user's whose executable is the one in
/// the protected bundle. A name alone can be borrowed by any program.
func sandglassIsRunning(_ state: GuardState) -> Bool {
    let listed = run("/bin/ps", ["-x", "-U", "\(state.uid)", "-o", "comm="], output: true).out
    let wanted = executable(state.appPath)
    return listed.split(whereSeparator: \.isNewline).contains { $0 == wanted }
}

/// Takes the service off the Mac: its copy, its state, its program and its launchd entry.
/// launchd stops the process at the last step.
func removeSelf() -> Never {
    log("the wait is over; removing the uninstall protection")
    try? fileManager.removeItem(atPath: UninstallGuard.stateDirectory)
    try? fileManager.removeItem(atPath: UninstallGuard.daemonPlist)
    try? fileManager.removeItem(atPath: UninstallGuard.helperPath)
    run("/bin/launchctl", ["bootout", "system/" + UninstallGuard.label])
    exit(0)
}

/// Seconds that have passed since the last look. Within one run of the service the monotonic
/// clock decides, which keeps counting through sleep and which a changed system clock does not
/// move. Across a restart — a reboot, most often — there is nothing but the wall clock, and time
/// spent switched off counts.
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
var brokenFor: TimeInterval = 0
var notRunningFor: TimeInterval = 0

while true {
    let now = Date()
    let passed = elapsed.next(since: state.updatedAt, now: now)
    if let request = readRequest(state) { state.apply(request) }
    if state.count(elapsed: passed, now: now) { removeSelf() }
    save(state)

    if installedCopyIsWhole(state) {
        brokenFor = 0
        refreshBackup(state)
    } else {
        brokenFor += UninstallGuard.tickInterval
        if brokenFor >= UninstallGuard.missingGrace, isDirectory(UninstallGuard.backupApp) == true {
            log("Sandglass at \(state.appPath) is gone or broken; putting it back")
            restore(state)
            brokenFor = 0
        }
    }

    if protectedUserIsAtTheMac(state), !sandglassIsRunning(state) {
        notRunningFor += UninstallGuard.tickInterval
        if notRunningFor >= UninstallGuard.notRunningGrace, installedCopyIsWhole(state) {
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
