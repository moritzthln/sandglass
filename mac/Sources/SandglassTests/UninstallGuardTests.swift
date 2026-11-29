import Foundation
import SandglassAppCore
import SandglassCore

/// The uninstall protection's countdown: what a request does, and what time passing does.
func runUninstallGuardTests() {
    testAnUninstallRequestStartsTheFullWait()
    testTheServiceLetsGoOnlyOnceTheWaitHasRun()
    testTakingItBackStopsTheCountdown()
    testARequestIsActedOnOnce()
    testALongerWaitAppliesAtOnce()
    testAShorterWaitWaitsForTheCurrentOne()
    testAShorterWaitDoesNotReplaceARunningUninstall()
    testWaitsStayInsideTheirRange()
    testTheAppSeesTheTimeLeft()
    testTheStateSurvivesAFile()
    testTheWaitReadsLikeAWait()
    testALockedProfileCarriesItsPassword()
}

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func state(wait: TimeInterval = 24 * 3600) -> GuardState {
    GuardState(
        uid: 501, userName: "someone", home: "/Users/someone",
        appPath: "/Applications/Sandglass.app", wait: wait, updatedAt: start
    )
}

private func testAnUninstallRequestStartsTheFullWait() {
    var guardState = state()
    guardState.apply(GuardRequest(kind: .uninstall))
    expectEqual(guardState.pending?.kind, .uninstall, "asking to uninstall starts a countdown")
    expectEqual(guardState.pending?.remaining, 24 * 3600, "the countdown is the whole wait")
}

private func testTheServiceLetsGoOnlyOnceTheWaitHasRun() {
    var guardState = state(wait: 3600)
    guardState.apply(GuardRequest(kind: .uninstall))
    expect(!guardState.count(elapsed: 3599, now: start), "a second early, it holds")
    expect(guardState.count(elapsed: 1, now: start), "when the wait has run, it lets go")
    expectNil(guardState.pending, "and nothing is left pending")
}

private func testTakingItBackStopsTheCountdown() {
    var guardState = state(wait: 3600)
    guardState.apply(GuardRequest(kind: .uninstall))
    guardState.apply(GuardRequest(kind: .cancel))
    expectNil(guardState.pending, "taking the request back drops the countdown")
    expect(!guardState.count(elapsed: 10 * 3600, now: start), "and nothing comes due later")
}

private func testARequestIsActedOnOnce() {
    var guardState = state(wait: 3600)
    let ask = GuardRequest(kind: .uninstall)
    guardState.apply(ask)
    _ = guardState.count(elapsed: 1800, now: start)
    guardState.apply(ask)
    expectEqual(guardState.pending?.remaining, 1800, "reading the same request again changes nothing")
    guardState.apply(GuardRequest(kind: .uninstall))
    expectEqual(guardState.pending?.remaining, 1800, "asking again does not restart the countdown")
}

private func testALongerWaitAppliesAtOnce() {
    var guardState = state(wait: 3600)
    guardState.apply(GuardRequest(kind: .setWait, wait: 7 * 86400))
    expectEqual(guardState.wait, 7 * 86400, "a longer wait is stricter and applies at once")
    expectNil(guardState.pending, "with nothing to count down")
}

private func testAShorterWaitWaitsForTheCurrentOne() {
    var guardState = state(wait: 24 * 3600)
    guardState.apply(GuardRequest(kind: .setWait, wait: 3600))
    expectEqual(guardState.wait, 24 * 3600, "a shorter wait does not apply at once")
    expectEqual(guardState.pending?.kind, .shortenWait, "it waits its turn")
    expect(!guardState.count(elapsed: 24 * 3600, now: start), "coming due does not uninstall")
    expectEqual(guardState.wait, 3600, "once the old wait has run, the new one holds")

    var longerAfterwards = state(wait: 24 * 3600)
    longerAfterwards.apply(GuardRequest(kind: .setWait, wait: 3600))
    longerAfterwards.apply(GuardRequest(kind: .setWait, wait: 48 * 3600))
    expectNil(longerAfterwards.pending, "a longer wait drops a queued shorter one")
    expectEqual(longerAfterwards.wait, 48 * 3600, "and applies at once")
}

private func testAShorterWaitDoesNotReplaceARunningUninstall() {
    var guardState = state(wait: 24 * 3600)
    guardState.apply(GuardRequest(kind: .uninstall))
    _ = guardState.count(elapsed: 3600, now: start)
    guardState.apply(GuardRequest(kind: .setWait, wait: 3600))
    expectEqual(guardState.pending?.kind, .uninstall, "the uninstall countdown keeps running")
    expectEqual(guardState.pending?.remaining, 23 * 3600, "and keeps its place")
}

private func testWaitsStayInsideTheirRange() {
    expectEqual(state(wait: 60).wait, UninstallGuard.minimumWait, "an hour at least")
    var guardState = state(wait: 3600)
    guardState.apply(GuardRequest(kind: .setWait, wait: 365 * 86400))
    expectEqual(guardState.wait, UninstallGuard.maximumWait, "a month at most")
}

private func testTheAppSeesTheTimeLeft() {
    var guardState = state(wait: 3600)
    expectNil(guardState.remaining(at: start), "no countdown, no time left")
    guardState.apply(GuardRequest(kind: .uninstall))
    _ = guardState.count(elapsed: 600, now: start)
    expectEqual(guardState.remaining(at: start.addingTimeInterval(60)), 2940, "counted from the last write")
    expectEqual(guardState.remaining(at: start.addingTimeInterval(9999)), 0, "never below nothing")
}

private func testTheStateSurvivesAFile() {
    var guardState = state()
    guardState.apply(GuardRequest(id: "a", kind: .setWait, wait: 3600))
    let data = try? SandglassJSON.encoder.encode(guardState)
    let back = data.flatMap { try? SandglassJSON.decoder.decode(GuardState.self, from: $0) }
    expectEqual(back, guardState, "what root writes is what the app reads")
}

private func testTheWaitReadsLikeAWait() {
    expectEqual(GuardWaitCopy.text(3600), "1 hour", "one hour")
    expectEqual(GuardWaitCopy.text(6 * 3600), "6 hours", "hours")
    expectEqual(GuardWaitCopy.text(3 * 86400), "3 days", "days")
    expectEqual(GuardWaitCopy.text(86400 + 6 * 3600), "1 day 6 hours", "a day and some")
    expectEqual(GuardWaitCopy.text(2 * 3600 + 900), "2 hours 15 min", "hours and minutes")
    expectEqual(GuardWaitCopy.text(20), "1 min", "the last minute still reads as one")
}

private func testALockedProfileCarriesItsPassword() {
    func payloadTypes(_ password: String?) -> [String] {
        guard let data = try? BrowserPolicyProfile.document(removalPassword: password),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any],
              let payloads = plist["PayloadContent"] as? [[String: Any]]
        else { return [] }
        return payloads.compactMap { $0["PayloadType"] as? String }
    }
    let removal = "com.apple.profileRemovalPassword"
    expect(!payloadTypes(nil).contains(removal), "an unlocked profile has no removal password")
    expect(!payloadTypes("").contains(removal), "nor does an empty password")
    expect(payloadTypes("secret").contains(removal), "a locked one does")

    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("sandglass-profile-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    guard let url = try? BrowserPolicyProfile.offerForInstall(in: directory, removalPassword: "secret")
    else { return expect(false, "the locked profile is written") }
    let mode = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int
    expectEqual(mode, 0o600, "readable by the user alone")
    BrowserPolicyProfile.removeOffer(in: directory, now: Date())
    expect(FileManager.default.fileExists(atPath: url.path), "kept while System Settings takes it in")
    BrowserPolicyProfile.removeOffer(in: directory, now: Date().addingTimeInterval(3600))
    expect(!FileManager.default.fileExists(atPath: url.path), "deleted once it is old")
}
