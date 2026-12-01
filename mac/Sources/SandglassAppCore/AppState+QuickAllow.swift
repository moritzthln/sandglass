import Foundation
import SandglassCore

/// The app's side of `QuickAllow`: once every few seconds it looks for a request left by
/// `scripts/sandglass-allow`, checks it, allows the domain without the passcode when the check
/// lets it, and leaves the answer beside the request.
///
/// The request file is read and removed before anything else, so a request is acted on once,
/// and a second one arriving while the first is being checked waits for the next look.
extension AppState {
    /// Called from the tick. Cheap when there is nothing: one file-exists check every 3 seconds.
    func pickUpQuickAllowRequest(tick: Int) {
        guard tick % 3 == 0, let dnsFilter, !quickAllowBusy else { return }
        let folder = dnsFilter.directory
        let requestURL = folder.appendingPathComponent(QuickAllowRequest.fileName)
        guard let data = try? Data(contentsOf: requestURL) else { return }
        try? FileManager.default.removeItem(at: requestURL)
        guard data.count <= 4096,
              let request = try? JSONDecoder().decode(QuickAllowRequest.self, from: data)
        else { return }
        quickAllowBusy = true
        Task { @MainActor in
            let result = await allowWithoutCode(request)
            if let encoded = try? JSONEncoder().encode(result) {
                try? encoded.write(
                    to: folder.appendingPathComponent(QuickAllowResult.fileName), options: .atomic
                )
            }
            quickAllowBusy = false
        }
    }

    /// Checks the domain and, when it passes, adds it to the allowed domains without asking any
    /// lock: what `QuickAllow` lets through is fixed, so there is nothing left for a lock to judge.
    public func allowWithoutCode(_ request: QuickAllowRequest) async -> QuickAllowResult {
        func answer(_ allowed: Bool, _ domain: String, _ message: String) -> QuickAllowResult {
            QuickAllowResult(id: request.id, domain: domain, allowed: allowed, message: message)
        }
        guard config.dnsFilter.enabled else {
            return answer(false, request.domain, "The DNS filter is off; nothing to allow.")
        }
        let groupDomains = config.targets.filter { $0.kind == .domain }.map { target in
            (domain: target.value, group: config.groupSettings[target.groupID]?.name ?? target.groupID)
        }
        // The list check is the one slow step; the rest is decided against the config as it is
        // once the lists have answered, so an edit in between is not lost.
        let candidate = QuickAllow.normalized(request.domain) ?? request.domain
        let listed = await dnsFilter?.protectedListsCover(candidate) ?? true
        let verdict = QuickAllow.check(
            request.domain, settings: config.dnsFilter, groupDomains: groupDomains,
            protectedListsCover: { _ in listed }
        )
        switch verdict {
        case .failure(let refusal):
            return answer(false, candidate, refusal.sentence)
        case .success(let domain):
            var proposed = config
            proposed.dnsFilter.allowedDomains.append(domain)
            proposed.dnsFilter.allowedWithoutCode.append(domain)
            if let problem = saveEdit(proposed) { return answer(false, domain, problem) }
            return answer(true, domain, "Allowed. It may take a minute for the browser to stop using its cached answer.")
        }
    }
}
