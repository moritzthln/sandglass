import Foundation
import SandglassCore

/// The DNS filter's place in the app: kept in step with the settings every tick, its guard read
/// into the engine, and the two edits that also need the Mac password.
extension AppState {
    /// Hands the app its DNS filter. Separate from `init` because the filter owns a server and a
    /// network session that tests have no use for; they build an `AppState` without one.
    public func attachDNSFilter(_ filter: DNSFilterController) {
        dnsFilterAttach(filter)
        syncDNSFilter()
        finishMutation(forceRecheck: true)
    }

    /// Once a tick: the filter follows the settings, and a bypassed filter holds every group —
    /// the engine is told here and decides everything else from it, as it does for the clock.
    func syncDNSFilter() {
        guard let dnsFilter else {
            dnsFilterHolds(false)
            return
        }
        let status = dnsFilter.tick(settings: config.dnsFilter)
        dnsFilterHolds(status.holdsGroups)
    }

    /// Switches the filter on and points the Mac's DNS at it. On is a tightening, so no lock
    /// stands in the way; the Mac password dialog is the only thing that can say no, and a no
    /// leaves the filter on and waiting to be set up rather than off.
    public func switchDNSFilterOn() async -> String? {
        var proposed = config
        proposed.dnsFilter.enabled = true
        if let refusal = applyConfigEdit(proposed) { return refusal }
        syncDNSFilter()
        return await dnsFilter?.pointMacAtFilter()
    }

    /// Switches the filter off — an edit the locks hold, like every way out — and then gives the
    /// Mac its own DNS back. Should the Mac password be refused there, the filter goes on
    /// answering without filtering until it is entered, because the Mac's DNS still points here.
    public func switchDNSFilterOff() async -> String? {
        var proposed = config
        proposed.dnsFilter.enabled = false
        if let refusal = applyConfigEdit(proposed) { return refusal }
        syncDNSFilter()
        return await dnsFilter?.giveMacItsDNSBack()
    }

    /// Points the Mac at the filter again — after the first setup was cancelled, after a new
    /// network service appeared, or after somebody changed the DNS by hand. Never a loosening.
    public func repairDNSFilter() async -> String? {
        await dnsFilter?.pointMacAtFilter()
    }

    /// Gives the Mac its DNS back while the filter is already off. Never a loosening either: the
    /// switch that turned it off was the edit the locks judged.
    public func releaseDNSFilter() async -> String? {
        guard !config.dnsFilter.enabled else { return nil }
        return await dnsFilter?.giveMacItsDNSBack()
    }
}
