// Préférences de l’onglet Essentiel, inutilisés, limite de la barre et état du Mac, avec de faux relevés.

import Foundation

@main
@MainActor
enum PanelTests {
    static var failures = 0

    static func expect(_ condition: Bool, _ name: String, line: UInt = #line) {
        if !condition {
            failures += 1
            print("ÉCHEC ligne \(line) : \(name)")
        }
    }

    nonisolated static func reading(_ used: Double, reset: Date? = nil) -> Reading {
        Reading(plan: nil, limits: [Quota(id: "mois", title: "Mois", used: used, reset: reset, weekly: false)])
    }

    static func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<120 where !condition() { try await Task.sleep(nanoseconds: 50_000_000) }
        expect(condition(), "délai dépassé")
    }

    static func main() async throws {
        let all: [Provider] = [.claude, .codex, .kiro]
        func split(_ primary: Provider?, _ checked: Set<String>?) -> [[Provider]] {
            let result = Essentials.split(followed: all, primary: primary, checked: checked)
            return [result.essential, result.others]
        }
        expect(split(.kiro, nil) == [[.kiro, .claude, .codex], []], "jamais réglé : tout dans Essentiel, principal en tête")
        expect(split(.codex, []) == [[.codex], [.claude, .kiro]], "principal seul")
        expect(split(.codex, ["kiro", "codex", "inconnu"]) == [[.codex, .kiro], [.claude]], "cochés sous le principal")
        expect(split(.mistral, ["claude"]) == [[.claude], [.codex, .kiro]], "principal non suivi ignoré")

        let now = Date(timeIntervalSince1970: 1_900_000_000)
        expect(Essentials.isUnused(.kiro, reading(0.2), now: now), "affiché 0 %")
        expect(!Essentials.isUnused(.kiro, reading(1), now: now), "utilisé")
        expect(Essentials.isUnused(.kiro, reading(80, reset: now.addingTimeInterval(-1)), now: now), "renouvelé depuis")
        expect(!Essentials.isUnused(.claude, reading(0), now: now), "Claude garde sa carte")
        expect(!Essentials.isUnused(.kiro, Reading(plan: "Pro", limits: []), now: now), "sans limite chiffrée")

        let counter = Quota.counter(id: "requetes", title: "7 jours", value: "127 requêtes")
        expect(!Essentials.isUnused(.kiro, Reading(plan: nil, limits: [counter]), now: now), "compteurs seuls : pas inutilisé")
        expect(!Essentials.isUnused(.kiro, Reading(plan: nil, limits: reading(0).limits + [counter]), now: now),
               "compteur à côté d’un quota à 0 % : la carte reste")

        let suite = "Bief-panneau-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        defaults.set(["claude", "codex", "kiro"], forKey: "providers")
        defaults.set("codex", forKey: "primary")
        let used: [Provider: Double] = [.claude: 40, .codex: 25, .kiro: 0]
        func open() -> Accounts {
            Accounts(defaults: defaults, journal: UsageJournal(directory: directory),
                     locate: { _, _ in URL(fileURLWithPath: "/source/factice") },
                     probe: { provider, _ in .available(reading(used[provider] ?? 0)) })
        }
        let accounts = open()
        expect(accounts.checked == nil && accounts.essential == [.codex, .claude, .kiro] && accounts.others.isEmpty,
               "réglages existants : rien ne change")
        expect(defaults.object(forKey: "essentials") == nil && defaults.object(forKey: "barSource") == nil,
               "aucune clé écrite sans geste")
        accounts.refreshDue()
        try await wait { accounts.readings.count == 3 }
        expect(accounts.barGauge?.provider == .codex && accounts.currentQuota?.used == 25, "barre : le principal")
        accounts.barSource = .highest
        expect(accounts.barGauge?.provider == .claude && accounts.barGauge?.quota.used == 40, "barre : la plus chargée de tous")
        expect(accounts.currentQuota?.used == 25, "quota du principal inchangé")
        expect(accounts.isUnused(.kiro, now: Date()) && !accounts.isUnused(.codex, now: Date()), "inutilisés")

        accounts.setEssential(.claude, false)
        expect(accounts.essential == [.codex, .kiro] && accounts.others == [.claude], "décoché")
        accounts.select(.claude)
        expect(accounts.essential == [.claude, .codex, .kiro], "l’ancien principal reste dans Essentiel")
        accounts.setEssential(.codex, false)
        let reopened = open()
        expect(reopened.essential == [.claude, .kiro] && reopened.others == [.codex] && reopened.barSource == .highest,
               "préférences relues")
        defaults.set(["inconnu", "kiro"], forKey: "essentials")
        let other = open()
        other.setEssential(.codex, true)
        expect(defaults.stringArray(forKey: "essentials") == ["codex", "inconnu", "kiro"], "identifiant inconnu conservé")

        let counted = Accounts(defaults: defaults, journal: UsageJournal(directory: directory.appendingPathComponent("compteurs")),
                               locate: { _, _ in URL(fileURLWithPath: "/source/factice") },
                               probe: { _, _ in .available(Reading(plan: nil, limits: [counter])) })
        counted.refreshDue()
        try await wait { counted.readings.count == 3 }
        expect(counted.barGauge == nil && counted.currentQuota == nil, "compteurs : aucune jauge")
        expect(counted.journal.samples.isEmpty, "compteurs : rien au journal")

        let panel = PanelModel(defaults: defaults)
        expect(panel.tab == .essential && panel.showMacStatus, "valeurs par défaut du panneau")
        panel.tab = .subscriptions
        panel.showMacStatus = false
        let again = PanelModel(defaults: defaults)
        expect(again.tab == .subscriptions && !again.showMacStatus, "onglet et état du Mac relus")

        expect(MacStatus.gigabytes(4_187_593_114) == "3,9 Go", "mémoire en Go")
        expect(MacStatus.thermalWarning(.nominal) == nil && MacStatus.thermalWarning(.serious)?.text == "Mac ralenti (chaleur)",
               "température")
        let mac = MacStatus.current()
        expect(mac.free > 0 && [1, 2, 4].contains(mac.pressure), "valeurs lues sur ce Mac")

        print(failures == 0 ? "Panel : tous les tests passent" : "Panel : \(failures) échec(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
