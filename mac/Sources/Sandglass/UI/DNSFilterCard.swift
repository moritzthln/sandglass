import AppKit
import SandglassAppCore
import SandglassCore
import SwiftUI

/// The DNS filter's settings: on or off, where it stands, which lists it blocks, SafeSearch,
/// where lookups go, and the domains of the user's own.
///
/// Every edit goes through `applyConfigEdit`, so the settings lock and "Block everything" hold
/// the ways out here exactly as they hold them everywhere else. Switching on and off goes through
/// `AppState`'s own two calls, because each is an edit and a Mac-password step in one.
@MainActor
struct DNSFilterCard: View {
    let appState: AppState
    @State private var problem: String?
    @State private var busy = false

    private var settings: DNSFilterSettings { appState.config.dnsFilter }
    private var snapshot: DNSFilterController.Snapshot? { appState.dnsFilter?.snapshot }

    var body: some View {
        SettingsCard("DNS filter", help: Self.help) {
            SettingsRow(
                "Filter DNS on this Mac",
                help: "On: every app and browser on this Mac looks names up through Sandglass, which blocks what the lists below name. Switching it on asks once for your Mac password, to point the Mac's DNS here; switching it off asks again to give it back.",
                caption: settings.enabled ? nil : "Off. Nothing about the Mac's network is touched."
            ) {
                SettingsToggle(isOn: enabledBinding, label: "Filter DNS on this Mac")
                    .disabled(busy || snapshot?.working == true)
            }
            if let problem { SettingsStateRow(text: problem, tone: .warning) }
            if let snapshot { DNSFilterStatusRows(appState: appState, snapshot: snapshot) }
            if settings.enabled {
                DNSFilterListRows(appState: appState, snapshot: snapshot)
                DNSFilterSearchRows(appState: appState)
                DNSFilterDomainRows(appState: appState)
            }
        }
    }

    static let help = "A second layer under the groups: blocks whole categories of sites — adult content first of all — for every app and browser, in every window, private ones included.\n\nIt runs inside Sandglass, on this Mac; nothing goes through a server of ours, because there is none. What it lets through is looked up over encrypted DNS at the service you choose, and kept for a while so the same name is not asked twice.\n\nWhile it is on and set up, pointing the Mac's DNS somewhere else holds every group until it is put back. Switching it off, unticking a list or allowing a domain is held by the settings lock like every other way out."

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { settings.enabled },
            set: { isOn in
                busy = true
                Task {
                    problem = isOn
                        ? await appState.switchDNSFilterOn()
                        : await appState.switchDNSFilterOff()
                    busy = false
                }
            }
        )
    }
}

/// Where the filter stands this second, with the one button each state needs.
@MainActor
private struct DNSFilterStatusRows: View {
    let appState: AppState
    let snapshot: DNSFilterController.Snapshot
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let serverProblem = snapshot.serverProblem {
                SettingsStateRow(text: serverProblem, tone: .warning)
            }
            statusRow
            if let problem { SettingsStateRow(text: problem, tone: .warning) }
        }
    }

    @ViewBuilder private var statusRow: some View {
        switch snapshot.status {
        case .off:
            EmptyView()
        case .needsSetup:
            action(
                "Not running yet: the Mac's DNS has to be pointed here once.", tone: .warning,
                button: "Set up…", run: appState.repairDNSFilter
            )
        case .active:
            SettingsStateRow(text: activeLine, tone: .secondary)
        case .bypassed(.dnsChanged(let servers)):
            action(
                "The Mac's DNS goes to \(servers.joined(separator: ", ")) instead of the filter. "
                    + "Every group is held until it comes back.",
                tone: .warning, button: "Repair…", run: appState.repairDNSFilter
            )
        case .bypassed(.profileRemoved):
            action(
                "The browser profile was removed, so browsers could look names up on their own. "
                    + "Every group is held until it is installed again.",
                tone: .warning, button: "Install…", run: installProfile
            )
        case .bypassed(.lookupsGoElsewhere):
            action(
                "The Mac's DNS points here, but lookups never arrive: an encrypted DNS profile, "
                    + "a VPN or a DNS app sends them elsewhere. Every group is held until it is "
                    + "removed — look under Device Management and under Network → VPN & Filters.",
                tone: .warning, button: "Open Device Management", run: openDeviceManagement
            )
        case .releasing:
            action(
                "Off. The Mac's DNS still points here, so the filter passes everything through "
                    + "until it is given back.",
                tone: .secondary, button: "Give it back…", run: appState.releaseDNSFilter
            )
        }
    }

    private var activeLine: String {
        let counters = snapshot.counters
        var line = "Running. \(snapshot.blockedDomainCount.formatted()) domains on the lists"
        if counters.queries > 0 {
            line += " · \(counters.queries.formatted()) lookups since launch, "
                + "\(counters.blocked.formatted()) blocked, \(counters.fromCache.formatted()) from memory"
        }
        if snapshot.loadingLists { line += " · updating lists" }
        return line
    }

    private func action(
        _ text: String, tone: SettingsStateRow.Tone, button: String,
        run: @escaping () async -> String?
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            SettingsStateRow(text: text, tone: tone)
            SecondaryPillButton(title: button) {
                Task { problem = await run() }
            }
            .disabled(snapshot.working)
        }
    }

    private func openDeviceManagement() async -> String? {
        let pane = URL(string: "x-apple.systempreferences:com.apple.Profiles-Settings.extension")
        if let pane { NSWorkspace.shared.open(pane) }
        return nil
    }

    private func installProfile() async -> String? {
        DNSFilterProfileButton.install(appState: appState)
    }
}

/// The lists, one switch each, with what each holds and when it last came down.
@MainActor
private struct DNSFilterListRows: View {
    let appState: AppState
    let snapshot: DNSFilterController.Snapshot?
    @State private var problem: String?

    var body: some View {
        SettingsSubheading("Lists")
        ForEach(DNSBlocklist.catalogue) { list in
            SettingsRow(list.name, caption: caption(for: list)) {
                SettingsToggle(isOn: binding(for: list.id), label: list.name)
            }
        }
        SettingsRow(
            "Lists of your own",
            help: "The address of any blocklist in domain, hosts or adblock format. Downloaded once a day, like the lists above."
        ) { EmptyView() }
        DNSEntryList(
            entries: appState.config.dnsFilter.customListURLs,
            placeholder: "https://example.com/blocklist.txt",
            normalize: { text in
                let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let url = URL(string: value), url.scheme == "https", url.host != nil else {
                    return nil
                }
                return value
            },
            commit: { urls in edit { $0.customListURLs = urls } }
        )
        if let problem { SettingsStateRow(text: problem, tone: .warning) }
    }

    private func caption(for list: DNSBlocklist) -> String {
        guard let entry = snapshot?.lists[list.id] else { return list.summary }
        if let issue = entry.problem { return list.summary + " " + issue }
        var line = list.summary + " \(entry.domains.formatted()) domains"
        if let updated = entry.updatedAt {
            line += ", updated " + updated.formatted(.relative(presentation: .named))
        }
        return line + "."
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { appState.config.dnsFilter.lists.contains(id) },
            set: { isOn in
                problem = edit { settings in
                    settings.lists.removeAll { $0 == id }
                    if isOn { settings.lists.append(id) }
                }
            }
        )
    }

    private func edit(_ change: (inout DNSFilterSettings) -> Void) -> String? {
        var config = appState.config
        change(&config.dnsFilter)
        return appState.applyConfigEdit(config)
    }
}
