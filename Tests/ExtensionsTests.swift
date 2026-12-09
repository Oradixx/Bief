// Identité et points d’extension, sans compte réel ni application lancée.

import Foundation

@main @MainActor
enum ExtensionsTests {
    static func main() async throws {
        identity()
        precondition(ExtensionSlots.panelCards.isEmpty && ExtensionSlots.settingsSections.isEmpty
                     && ExtensionSlots.barAccessory == nil)
        AppExtensions.register()  // sans fichier ajouté : ne fait rien
        precondition(Provider.allCases.count == BuiltinProvider.allCases.count)
        print("OK · identité par défaut, emplacements vides")
        try await registry()
        print("OK · fournisseur déclaré : réglages, relevé, journal, relance, déconnexion, connexion, indisponibilité")
    }

    final class Fake: @unchecked Sendable {
        var available = false
        var result = ProbeResult.available(Reading(plan: "Essai", limits: [
            Quota(id: "week", title: "Semaine", used: 42, reset: Date().addingTimeInterval(3600), weekly: true),
        ]))
        var connections = 0
    }

    static func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<120 where !condition() { try await Task.sleep(nanoseconds: 50_000_000) }
        precondition(condition(), "délai dépassé")
    }

    static func registry() async throws {
        let builtins = ["claude", "codex", "copilot", "kiro", "antigravity", "mistral"]
        precondition(Provider.allCases.map(\.rawValue) == builtins && Provider(rawValue: "fake") == nil)

        let fake = Fake()
        let source = URL(fileURLWithPath: "/source/factice")
        let definition = ProviderDefinition(id: "fake", name: "Faux fournisseur", refreshInterval: 60,
                                            connect: { fake.connections += 1 },
                                            locate: { fake.available ? source : nil },
                                            probe: { url in url == source ? fake.result : .failed("adresse") })
        precondition(ProviderRegistry.register(definition))
        precondition(!ProviderRegistry.register(definition), "doublon refusé")
        for id in ["", "claude"] {
            precondition(!ProviderRegistry.register(ProviderDefinition(id: id, name: "x") { _ in .signedOut }),
                         "identifiant refusé")
        }
        // Sans `locate`, un fournisseur est toujours disponible.
        precondition(ProviderRegistry.register(ProviderDefinition(id: "plain", name: "Simple") { _ in .signedOut }))
        let added = Provider(rawValue: "fake")!, plain = Provider(rawValue: "plain")!
        precondition(Provider.allCases.map(\.rawValue) == builtins + ["fake", "plain"])
        precondition(added.name == "Faux fournisseur" && added.builtin == nil && added.installURL == nil
                     && added.canConnect && !plain.canConnect && added.refreshInterval == 60
                     && Provider.antigravity.refreshInterval == 1800 && Provider.claude.refreshInterval == 300
                     && Provider.claude.name == "Claude" && plain.executable() != nil)

        let suite = "Bief-extensions-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let journal = UsageJournal(directory: dir)
        // Aucun client réel n’est cherché.
        let lookup: (Provider, String?) -> URL? = { p, path in p.builtin == nil ? p.executable(customPath: path) : nil }

        // Réglages écrits par les versions précédentes : relus tels quels, identifiants inconnus ignorés.
        defaults.set(["claude", "mistral", "inconnu"], forKey: "providers")
        defaults.set("mistral", forKey: "primary")
        let previous = Accounts(defaults: defaults, journal: journal, locate: lookup)
        precondition(previous.enabled == [.claude, .mistral] && previous.primary == .mistral)
        defaults.removePersistentDomain(forName: suite)

        let accounts = Accounts(defaults: defaults, journal: journal, locate: lookup)
        precondition(accounts.status(added) == "Source indisponible")
        accounts.follow(added)
        guard case .failed("Source indisponible") = accounts.states[added] else { preconditionFailure("indisponible") }
        precondition(accounts.primary == added && accounts.currentQuota == nil)
        fake.available = true
        accounts.discover()
        accounts.refresh(added)
        try await wait { accounts.readings[added] != nil }
        precondition(accounts.currentQuota?.used == 42 && accounts.status(added) == "Essai")
        precondition(journal.series(for: added).map(\.quota) == ["week"] && journal.samples.first?.provider == "fake")
        precondition(defaults.stringArray(forKey: "providers") == ["fake"] && defaults.string(forKey: "primary") == "fake")
        let reopened = Accounts(defaults: defaults, journal: journal, locate: lookup)
        precondition(reopened.monitored == [added] && reopened.primary == added)

        fake.result = .signedOut
        accounts.refresh(added)
        try await wait { if case .signedOut = accounts.states[added] { true } else { false } }
        precondition(accounts.currentQuota == nil && accounts.readings[added] == nil)
        fake.result = .available(Reading(plan: nil, limits: []))
        accounts.connect(added)
        precondition(fake.connections == 1)
        accounts.returnedFromLogin()
        try await wait { accounts.readings[added] != nil }
        accounts.stop(added)
        precondition(accounts.monitored.isEmpty && accounts.primary == nil)
    }

    // Binaire sans bundle : les replis sont ceux de Bief, dont les données ne doivent pas changer de place.
    static func identity() {
        precondition(AppIdentity.name == "Bief")
        precondition(AppIdentity.dataDirectory.path
            == NSHomeDirectory() + "/Library/Application Support/io.github.oradixx.M5Bar")
    }
}
