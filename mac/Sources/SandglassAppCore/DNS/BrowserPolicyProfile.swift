import Foundation

/// The configuration profile that keeps the browsers on the DNS filter.
///
/// Chrome, Edge, Brave and Firefox can each send lookups over their own encrypted DNS, past the
/// Mac's resolver and therefore past the filter. Each of them obeys a managed setting that
/// switches that off and greys the switch out in its own settings; a configuration profile is how
/// macOS hands such settings to an app. Safari has no such switch — it uses the Mac's resolver,
/// and the one way it can go around it, iCloud Private Relay, is closed by the filter itself
/// (see the bypass guard in `DNSFilterPolicy`).
///
/// **The same for everybody and every setting**, on purpose: the profile carries nothing that
/// changes with the filter's settings, so it never has to be reinstalled, and once it is seen
/// installed its going missing can be held against — see `DNSGuard`.
///
/// macOS installs a profile only with the user's own click in System Settings, and removes one
/// only with the Mac password. Sandglass writes the file and opens it; the rest is the user's.
public enum BrowserPolicyProfile {
    public static let identifier = "io.github.moritzthln.sandglass.browser-dns"

    /// The browsers the profile speaks to, as the preference domains their policies are read
    /// from.
    static let chromiumDomains = ["com.google.Chrome", "com.microsoft.Edge", "com.brave.Browser"]
    static let firefoxDomain = "org.mozilla.firefox"

    /// The profile as a property list, ready to write to a `.mobileconfig` file. UUIDs are
    /// derived from the identifiers, so writing it twice writes the same bytes.
    public static func document() throws -> Data {
        var payloads: [[String: Any]] = chromiumDomains.map { domain in
            payload(type: domain, name: domain, content: ["DnsOverHttpsMode": "off"])
        }
        payloads.append(
            payload(
                type: firefoxDomain, name: firefoxDomain,
                content: [
                    "EnterprisePoliciesEnabled": true,
                    "DNSOverHTTPS": ["Enabled": false, "Locked": true],
                ]
            )
        )
        let profile: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadVersion": 1,
            "PayloadIdentifier": identifier,
            "PayloadUUID": uuid(for: identifier),
            "PayloadDisplayName": "Sandglass – browsers use the DNS filter",
            "PayloadDescription": "Switches off the encrypted DNS built into Chrome, Edge, Brave "
                + "and Firefox, so their lookups go through Sandglass's DNS filter like every "
                + "other app's. Changes nothing else.",
            "PayloadOrganization": "Sandglass",
            "PayloadScope": "User",
            "PayloadRemovalDisallowed": false,
            "PayloadContent": payloads,
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }

    private static func payload(type: String, name: String, content: [String: Any]) -> [String: Any] {
        let id = identifier + "." + name
        var payload = content
        payload["PayloadType"] = type
        payload["PayloadVersion"] = 1
        payload["PayloadIdentifier"] = id
        payload["PayloadUUID"] = uuid(for: id)
        payload["PayloadDisplayName"] = name
        return payload
    }

    /// A stable UUID from a string: the first sixteen bytes of a simple 64-bit FNV-1a run twice,
    /// shaped as a version-4-looking UUID. Stability is all that matters here — macOS uses it to
    /// tell a reinstall of the same profile from a new one.
    static func uuid(for string: String) -> String {
        func fnv(_ seed: UInt64) -> UInt64 {
            var hash: UInt64 = 0xcbf29ce484222325 ^ seed
            for byte in string.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x100000001b3
            }
            return hash
        }
        var bytes = withUnsafeBytes(of: fnv(0).bigEndian, Array.init)
            + withUnsafeBytes(of: fnv(0x9e3779b97f4a7c15).bigEndian, Array.init)
        bytes[6] = (bytes[6] & 0x0f) | 0x40
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let hex = bytes.map { String(format: "%02X", $0) }.joined()
        let parts = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { range in
            String(hex[hex.index(hex.startIndex, offsetBy: range.lowerBound)..<hex.index(
                hex.startIndex, offsetBy: range.upperBound)])
        }
        return parts.joined(separator: "-")
    }

    /// Whether the profile is in force: Chrome's setting is managed and says off. Chrome is the
    /// one read because it is the browser the profile is mostly for; the profile sets all of
    /// them at once, so one being managed means the profile is installed.
    public static func isInstalled() -> Bool {
        let key = "DnsOverHttpsMode" as CFString
        let domain = "com.google.Chrome" as CFString
        guard CFPreferencesAppValueIsForced(key, domain) else { return false }
        return (CFPreferencesCopyAppValue(key, domain) as? String) == "off"
    }

    /// Writes the profile next to the settings and hands it to macOS, which files it under
    /// System Settings → Privacy & Security → Profiles for the user to install.
    public static func offerForInstall(in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("Sandglass-Browsers.mobileconfig")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try document().write(to: url, options: .atomic)
        return url
    }
}
