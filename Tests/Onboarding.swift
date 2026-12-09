import Foundation

@main @MainActor
enum OnboardingChecks {
    static func main() async throws {
        let suite = "Bief-check-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let journal = UsageJournal(directory: dir)
        let gh = dir.appendingPathComponent("gh")
        let marker = dir.appendingPathComponent("invoked")
        let response = #"{"access_type_sku":"free","quota_snapshots":{"premium_interactions":{"unlimited":false,"entitlement":100,"quota_remaining":88}}}"#
        let fixture = "#!/bin/sh\n/usr/bin/touch \"$(/usr/bin/dirname \"$0\")/invoked\"\n" +
            "case \"$1\" in api) echo '" + response + "';; *) exit 0;; esac\n"
        try fixture.write(to: gh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: gh.path)
        var installed = false
        let lookup: (Provider, String?) -> URL? = { p, _ in p == .copilot && installed ? gh : nil }
        let accounts = Accounts(defaults: defaults, journal: journal, locate: lookup)
        precondition(accounts.monitored.isEmpty && accounts.clients.isEmpty && accounts.barPresentation.gauges.isEmpty)
        installed = true
        accounts.discover()
        accounts.refreshDue()
        precondition(accounts.clients[.copilot] == gh && !FileManager.default.fileExists(atPath: marker.path))
        accounts.follow(.copilot)
        for _ in 0..<120 where accounts.readings[.copilot] == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        precondition(accounts.barPresentation.gauges.first?.quota.used == 12 && accounts.primary == .copilot)
        let reopened = Accounts(defaults: defaults, journal: journal, locate: lookup)
        precondition(reopened.monitored == [.copilot] && reopened.primary == .copilot)
        try "#!/bin/sh\nexit 4\n".write(to: gh, atomically: false, encoding: .utf8)
        accounts.refresh(.copilot)
        for _ in 0..<120 {
            if case .signedOut = accounts.states[.copilot] { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard case .signedOut = accounts.states[.copilot] else { preconditionFailure("Connexion requise attendue") }
        precondition(accounts.readings[.copilot] == nil && accounts.barPresentation.gauges.isEmpty)
        try fixture.write(to: gh, atomically: false, encoding: .utf8)
        accounts.refresh(.copilot)
        for _ in 0..<120 where accounts.readings[.copilot] == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        precondition(accounts.barPresentation.gauges.first?.quota.used == 12)
        installed = false
        accounts.discover()
        accounts.refresh(.copilot)
        precondition(accounts.barPresentation.gauges.isEmpty && accounts.readings[.copilot] != nil)
        accounts.stop(.copilot)
        precondition(accounts.monitored.isEmpty && accounts.primary == nil && accounts.readings.isEmpty)
        print("OK · Mac vierge, détection sans exécution, activation, quota, relance, déconnexion, reconnexion, client absent et arrêt")
    }
}
