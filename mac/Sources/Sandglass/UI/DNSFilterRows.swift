import AppKit
import SandglassAppCore
import SandglassCore
import SwiftUI

/// SafeSearch, YouTube, the browser profile and where lookups go.
@MainActor
struct DNSFilterSearchRows: View {
    let appState: AppState
    @State private var problem: String?
    @State private var upstreamDraft = ""

    private var settings: DNSFilterSettings { appState.config.dnsFilter }

    var body: some View {
        SettingsSubheading("Search and browsers")
        SettingsRow(
            "SafeSearch",
            help: "Google, Bing, DuckDuckGo and the other big engines answer with their safe version, whatever the engine's own setting says. Works in every browser and in private windows."
        ) {
            SettingsToggle(isOn: binding(\.safeSearch), label: "SafeSearch")
        }
        SettingsRow(
            "YouTube",
            help: "YouTube's Restricted Mode, set at the network: it cannot be switched off in YouTube itself while this is on."
        ) {
            SettingsSelect(selection: binding(\.youTube), options: [
                SelectOption(YouTubeRestriction.off, "Unrestricted"),
                SelectOption(YouTubeRestriction.moderate, "Moderate"),
                SelectOption(YouTubeRestriction.strict, "Strict"),
            ])
        }
        DNSFilterProfileRow(appState: appState)
        SettingsSubheading("Where lookups go")
        SettingsRow(
            "Service",
            help: "What the filter does not block is looked up here, encrypted. Cloudflare for Families blocks adult content and malware on its own as well. A NextDNS profile brings its own lists and logs — and only what the filter's memory cannot answer counts against its monthly limit."
        ) {
            SettingsSelect(selection: kindBinding, options: [
                SelectOption("cloudflareFamily", "Cloudflare for Families"),
                SelectOption("cloudflare", "Cloudflare"),
                SelectOption("quad9", "Quad9"),
                SelectOption("nextDNS", "NextDNS profile"),
                SelectOption("custom", "Other address"),
            ])
        }
        if let field = upstreamField {
            HStack(spacing: 8) {
                TextField(field.placeholder, text: $upstreamDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commitUpstreamDraft)
                SecondaryPillButton(title: "Use", action: commitUpstreamDraft)
                    .disabled(upstreamDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.vertical, 4)
            .onAppear { upstreamDraft = field.current }
        }
        if let problem { SettingsStateRow(text: problem, tone: .warning) }
    }

    private func binding<Value>(_ path: WritableKeyPath<DNSFilterSettings, Value>) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: path] },
            set: { value in problem = edit { $0[keyPath: path] = value } }
        )
    }

    // MARK: Upstream

    private static func kind(of upstream: DNSUpstream) -> String {
        switch upstream {
        case .cloudflareFamily: return "cloudflareFamily"
        case .cloudflare: return "cloudflare"
        case .quad9: return "quad9"
        case .nextDNS: return "nextDNS"
        case .custom: return "custom"
        }
    }

    /// Picking NextDNS or another address only shows its field; the upstream changes once the
    /// id or address is typed, so the filter never points at an empty one.
    @State private var pendingKind: String?

    private var kindBinding: Binding<String> {
        Binding(
            get: { pendingKind ?? Self.kind(of: settings.upstream) },
            set: { kind in
                switch kind {
                case "cloudflareFamily": pendingKind = nil; problem = edit { $0.upstream = .cloudflareFamily }
                case "cloudflare": pendingKind = nil; problem = edit { $0.upstream = .cloudflare }
                case "quad9": pendingKind = nil; problem = edit { $0.upstream = .quad9 }
                default:
                    pendingKind = kind == Self.kind(of: settings.upstream) ? nil : kind
                    upstreamDraft = kind == Self.kind(of: settings.upstream) ? (upstreamField?.current ?? "") : ""
                }
            }
        )
    }

    private var upstreamField: (placeholder: String, current: String)? {
        switch pendingKind ?? Self.kind(of: settings.upstream) {
        case "nextDNS":
            if case .nextDNS(let id) = settings.upstream { return ("Profile id, e.g. abc123", id) }
            return ("Profile id, e.g. abc123", "")
        case "custom":
            if case .custom(let url) = settings.upstream { return ("https://…/dns-query", url) }
            return ("https://…/dns-query", "")
        default:
            return nil
        }
    }

    private func commitUpstreamDraft() {
        let value = upstreamDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = pendingKind ?? Self.kind(of: settings.upstream)
        let upstream: DNSUpstream = kind == "nextDNS" ? .nextDNS(id: value) : .custom(url: value)
        guard upstream.isUsable else {
            problem = kind == "nextDNS"
                ? "A NextDNS profile id is letters and digits only — the part after dns.nextdns.io/."
                : "That is not an https address."
            return
        }
        problem = edit { $0.upstream = upstream }
        if problem == nil { pendingKind = nil }
    }

    private func edit(_ change: (inout DNSFilterSettings) -> Void) -> String? {
        var config = appState.config
        change(&config.dnsFilter)
        return appState.applyConfigEdit(config)
    }
}

/// The browser profile: browsers that bring their own encrypted DNS would look names up
/// past the filter, and the profile switches that off where the browser allows it to be.
@MainActor
struct DNSFilterProfileRow: View {
    let appState: AppState
    @State private var problem: String?
    @State private var lockingWithPassword = false

    private var installed: Bool { appState.dnsFilter?.snapshot.profileInstalled ?? false }

    var body: some View {
        SettingsRow(
            "Browser profile",
            help: "Chrome, Edge, Brave and Firefox can send lookups over their own encrypted DNS, past this filter. The profile turns that off in each of them, the way a school or company would. macOS asks you to approve it once in System Settings → General → Device Management. Removing it later holds every group until it is back.",
            caption: installed ? "Installed." : "Not installed: browsers may look names up on their own."
        ) {
            HStack(spacing: 8) {
                if !installed {
                    SecondaryPillButton(title: "Install…") {
                        problem = DNSFilterProfileButton.install(appState: appState)
                    }
                }
                SecondaryPillButton(title: "Lock with a password…") { lockingWithPassword = true }
                    .help("Installs the profile so that macOS asks for a password before it can be removed")
            }
            .sheet(isPresented: $lockingWithPassword) {
                ProfilePasswordSheet { password in
                    lockingWithPassword = false
                    problem = DNSFilterProfileButton.install(appState: appState, removalPassword: password)
                } cancel: {
                    lockingWithPassword = false
                }
            }
        }
        if let problem { SettingsStateRow(text: problem, tone: .warning) }
    }
}

/// The removal password for the browser profile, typed twice. Meant for somebody else's hands:
/// Sandglass keeps it nowhere, and macOS asks for it before the profile can be removed.
@MainActor
private struct ProfilePasswordSheet: View {
    let submit: (String) -> Void
    let cancel: () -> Void

    @State private var password = ""
    @State private var repeated = ""

    private var acceptable: Bool { password.count >= 4 && password == repeated }

    var body: some View {
        VStack(spacing: 14) {
            Text("Lock the browser profile").font(.headline)
            Text("Let someone you trust type a password here, and don't keep it yourself. macOS asks for it before the profile can be removed. Sandglass stores it nowhere; the profile file is deleted two minutes after it is handed to System Settings.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
            SecureField("Repeat it", text: $repeated)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .onSubmit { if acceptable { submit(password) } }
            if !repeated.isEmpty, password != repeated {
                Text("The two don't match.").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Install locked profile") { submit(password) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!acceptable)
            }
            Text("Then approve it in System Settings → General → Device Management. An unlocked profile that is already installed is replaced.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(width: 380)
    }
}

/// Writes the profile and hands it to System Settings.
@MainActor
enum DNSFilterProfileButton {
    /// Answers nil when the profile was handed over, or the sentence to show.
    static func install(appState: AppState, removalPassword: String? = nil) -> String? {
        guard let controller = appState.dnsFilter else { return "The filter is not running." }
        do {
            let file = try controller.browserProfileFile(removalPassword: removalPassword)
            NSWorkspace.shared.open(file)
            if removalPassword != nil {
                // A locked profile's file holds the password: gone once System Settings has had
                // time to take it in, whether or not the DNS filter is ticking.
                Task {
                    try? await Task.sleep(for: .seconds(BrowserPolicyProfile.offerLifetimeSeconds))
                    BrowserPolicyProfile.removeOffer(in: file.deletingLastPathComponent(), now: .distantFuture)
                }
            }
            return nil
        } catch {
            return "Could not write the profile: " + error.localizedDescription
        }
    }
}

/// The domains of the user's own: blocked always, or allowed in spite of the lists.
@MainActor
struct DNSFilterDomainRows: View {
    let appState: AppState

    private var settings: DNSFilterSettings { appState.config.dnsFilter }

    var body: some View {
        SettingsSubheading("Your own domains")
        SettingsRow(
            "Always blocked",
            help: "Blocked with every subdomain, whatever the lists say. Adding one is never held by the lock."
        ) { EmptyView() }
        DNSEntryList(
            entries: settings.blockedDomains,
            placeholder: "example.com",
            normalize: Self.domain,
            commit: { domains in edit { $0.blockedDomains = domains } }
        )
        SettingsRow(
            "Always allowed",
            help: "Let through with every subdomain even when a list blocks it — for a site a list has wrong. Allowing one is a way out, so the settings lock holds it."
        ) { EmptyView() }
        DNSEntryList(
            entries: settings.allowedDomains,
            placeholder: "example.com",
            normalize: Self.domain,
            commit: { domains in
                edit {
                    $0.allowedDomains = domains
                    $0.allowedWithoutCode = $0.allowedWithoutCode.filter(domains.contains)
                }
            }
        )
        let quick = settings.allowedWithoutCode.filter(settings.allowedDomains.contains)
        if !quick.isEmpty {
            SettingsStateRow(
                text: "Added without the passcode, with scripts/sandglass-allow: "
                    + quick.joined(separator: ", ") + ".",
                tone: .secondary
            )
        }
    }

    /// A host name as typed, or pasted as an address, reduced to the domain the filter keeps.
    static func domain(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let host = URL(string: value)?.host, value.contains("://") { value = host }
        if value.hasPrefix("*.") { value.removeFirst(2) }
        let normalized = DNSFilterSettings.normalized(value)
        let labels = normalized.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, normalized.count <= 253,
              labels.allSatisfy({ label in
                  !label.isEmpty && label.count <= 63
                      && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
              })
        else { return nil }
        return normalized
    }

    private func edit(_ change: (inout DNSFilterSettings) -> Void) -> String? {
        var config = appState.config
        change(&config.dnsFilter)
        return appState.applyConfigEdit(config)
    }
}
