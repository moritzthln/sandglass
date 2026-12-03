import Foundation
import SandglassCore

// "Open without the password": a group's password skipped for its price, written to the debt
// ledger before anything opens.
//
// Shared fixtures (FakeClock, noon, august, officeHours, makeEngine) live in EngineFixtures.swift.

func runPaidBypassTests() {
    testAGroupWithoutAPriceCannotBeSkipped()
    testAPriceOpensThePasswordGroupForOneSession()
    testAFailedWriteOpensNothing()
    testAStalePriceOpensNothing()
    testAStrictWindowIsNotForSale()
    testPriceEditsMoveLikeThePassword()
    testThePriceSurvivesTheFile()
    testTheLedgerAddsUpAndNeverGoesNegative()
    testTheBookAppendsAndReadsBack()
}

private let password = "drive-2026"

private func pricedSettings(_ base: GroupSettings = .standard, euros: Int? = 10) -> GroupSettings {
    var settings = base
    settings.sessionMinutes = 5
    settings.accessPassword = PasscodeHash.make(password).map(AccessPassword.custom)
    settings.bypassEuros = euros
    return settings
}

private struct WriteFailed: Error {}

private func testAGroupWithoutAPriceCannotBeSkipped() {
    let (engine, target) = makeEngine(settings: pricedSettings(euros: nil), clock: FakeClock(noon))
    expect(engine.bypassQuote(targetID: target.id) == nil, "no price, no way past the password")
    var plain = GroupSettings.standard
    plain.bypassEuros = 10
    let (ordinary, site) = makeEngine(settings: plain, clock: FakeClock(noon))
    expect(ordinary.bypassQuote(targetID: site.id) == nil, "a price on a group with no password offers nothing")
}

private func testAPriceOpensThePasswordGroupForOneSession() {
    let (engine, target) = makeEngine(settings: pricedSettings(), clock: FakeClock(noon))
    guard let quote = engine.bypassQuote(targetID: target.id) else {
        return expect(false, "a priced password group is quoted")
    }
    expectEqual(quote.euros, 10, "at its price")
    expectEqual(quote.groupID, youtubeGroup, "for its group")
    var written: [BypassQuote] = []
    let result = engine.openPaidBypass(quote) { written.append($0) }
    expectEqual(result, .unlocked(sessionSeconds: 300), "it opens for the session the password would")
    expectEqual(written, [quote], "and the debt was written once")
    expect(engine.bypassQuote(targetID: target.id) == nil, "an open group is not quoted again")
}

private func testAFailedWriteOpensNothing() {
    let (engine, target) = makeEngine(settings: pricedSettings(), clock: FakeClock(noon))
    guard let quote = engine.bypassQuote(targetID: target.id) else {
        return expect(false, "quoted")
    }
    let result = try? engine.openPaidBypass(quote) { _ in throw WriteFailed() }
    expect(result == nil, "the write's failure reaches the caller")
    expectEqual(
        engine.decision(targetID: target.id),
        .blocked(reason: .passwordRequired, untilText: "Opens with its password"),
        "and the group stayed shut"
    )
}

private func testAStalePriceOpensNothing() {
    let (engine, target) = makeEngine(settings: pricedSettings(euros: 10), clock: FakeClock(noon))
    guard let quote = engine.bypassQuote(targetID: target.id) else { return expect(false, "quoted") }
    var raised = engine.config
    raised.groupSettings[youtubeGroup]?.bypassEuros = 20
    engine.updateConfig(raised)
    var written = 0
    let result = engine.openPaidBypass(quote) { _ in written += 1 }
    expect(result != .unlocked(sessionSeconds: 300), "a quote made before the price rose opens nothing")
    expectEqual(written, 0, "and writes nothing")
}

private func testAStrictWindowIsNotForSale() {
    let clock = FakeClock(august(10, 10))   // Monday, inside office hours
    let (engine, target) = makeEngine(
        settings: pricedSettings(standardSettings(windows: [officeHours])), clock: clock
    )
    expect(engine.bypassQuote(targetID: target.id) == nil, "a strict window the password cannot open, money cannot either")
    clock.now = august(10, 17)
    expect(engine.bypassQuote(targetID: target.id) != nil, "once the window ends the price is offered again")
}

private func testPriceEditsMoveLikeThePassword() {
    expect(!EditDirection.bypassHolds(5, against: nil), "setting a price is a way past the password")
    expect(!EditDirection.bypassHolds(5, against: 10), "and so is lowering it")
    expect(EditDirection.bypassHolds(20, against: 10), "raising it is a tightening")
    expect(EditDirection.bypassHolds(nil, against: 10), "and so is taking it away")
    expect(EditDirection.bypassHolds(nil, against: nil), "no price stays no price")
    var before = webConfig()
    before.groupSettings[youtubeGroup] = pricedSettings(euros: nil)
    var after = before
    after.groupSettings[youtubeGroup]?.bypassEuros = 5
    expect(
        EditDirection.loosens(group: youtubeGroup, from: before, to: after, onDay: "2026-08-10"),
        "the lock holds a new price"
    )
    expect(
        !EditDirection.loosens(group: youtubeGroup, from: after, to: before, onDay: "2026-08-10"),
        "and lets its removal through"
    )
}

private func testThePriceSurvivesTheFile() {
    let settings = pricedSettings(euros: 15)
    let data = (try? SandglassJSON.encoder.encode(settings)) ?? Data()
    let back = try? SandglassJSON.decoder.decode(GroupSettings.self, from: data)
    expectEqual(back?.bypassEuros, 15, "the price is written and read back")
    let plain = (try? SandglassJSON.encoder.encode(GroupSettings.standard)) ?? Data()
    expect(!(String(data: plain, encoding: .utf8) ?? "").contains("bypassEuros"), "no price, no key")
    var zero = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    zero["bypassEuros"] = 0
    let zeroData = (try? JSONSerialization.data(withJSONObject: zero)) ?? Data()
    expect(
        (try? SandglassJSON.decoder.decode(GroupSettings.self, from: zeroData))?.bypassEuros == nil,
        "a price of nothing reads as no price"
    )
}

private func testTheLedgerAddsUpAndNeverGoesNegative() {
    let ledger = DebtLedger(entries: [
        DebtEntry(ts: august(10, 9), kind: .bypass, groupID: "a", euros: 10),
        DebtEntry(ts: august(10, 10), kind: .settled, euros: 25),
        DebtEntry(ts: august(10, 11), kind: .bypass, groupID: "a", euros: 5),
    ])
    expectEqual(ledger.balance, 5, "paying ahead buys no free bypass later")
    expectEqual(ledger.totalCharged, 15, "everything charged, paid or not")
    let parsed = DebtLedger.parse(Data("not json\n\n".utf8))
    expectEqual(parsed.unreadableLines, 1, "a line that cannot be read is counted, blank lines are not")
}

private func testTheBookAppendsAndReadsBack() {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("sandglass-debts-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let book = DebtBook(directory: folder)
    expectEqual(book.load().balance, 0, "no file is an honest zero")
    do {
        try book.append(DebtEntry(ts: noon, kind: .bypass, groupID: "a", groupName: "A", euros: 7))
        try book.append(DebtEntry(ts: noon.addingTimeInterval(60), kind: .bypass, groupID: "a", euros: 3))
    } catch {
        return expect(false, "appending works: \(error)")
    }
    let loaded = book.load()
    expectEqual(loaded.entries.count, 2, "both lines are there")
    expectEqual(loaded.balance, 10, "and add up")
    expectEqual(loaded.entries.first?.groupName, "A", "with the group's name kept")
}
