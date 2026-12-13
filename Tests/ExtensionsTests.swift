// Identité et points d’extension, sans compte réel ni application lancée.

import AppKit

@main @MainActor
enum ExtensionsTests {
    static func main() async throws {
        L10n.override = .fr
        identity()
        precondition(ExtensionSlots.panelCards.isEmpty && ExtensionSlots.settingsSections.isEmpty
                     && ExtensionSlots.panelMacStatus == nil && ExtensionSlots.barAccessory == nil && ExtensionSlots.panelWillOpen.isEmpty
                     && ExtensionSlots.willQuit.isEmpty)
        panelOpening()
        await quitting()
        AppExtensions.register()  // sans fichier ajouté : ne fait rien
        precondition(Provider.allCases.count == BuiltinProvider.allCases.count)
        print("OK · identité par défaut, emplacements vides")
        try await registry()
        print("OK · fournisseur déclaré : réglages, relevé, journal, relance, déconnexion, connexion, indisponibilité")
        try await supplement()
        print("OK · complément d’un fournisseur intégré : source seule, secours, fusion, sans complément inchangé")
        try await datedReadings()
        print("OK · relevé daté (Reading.observedAt), cadence d’un complément, client relancé seulement à son rythme")
        try await stuckProbeAndLogo()
        print("OK · sonde bloquée abandonnée, logo fabriqué une seule fois")
        registerDefaultsTest()
        print("OK · fournisseur public par défaut cède devant une extension")
        seal()  // en dernier : le registre est commun à tout le processus
        print("OK · registre scellé et fournisseurs personnalisés")
    }

    static func panelOpening() {
        var calls: [Int] = []
        ExtensionSlots.notifyPanelWillOpen()  // sans abonné
        ExtensionSlots.panelWillOpen = [{ calls.append(1) }, { calls.append(2) }]
        ExtensionSlots.notifyPanelWillOpen()
        ExtensionSlots.notifyPanelWillOpen()
        precondition(calls == [1, 2, 1, 2])
        ExtensionSlots.panelWillOpen = []
    }

    // Les crochets de fermeture ne partent que par « Quitter », avant l'arrêt, dans leur ordre.
    static func quitting() async {
        var calls: [String] = []
        ExtensionSlots.notifyPanelWillOpen()
        ExtensionSlots.quit { calls.append("arrêt") }  // sans abonné : seulement l'arrêt
        precondition(calls == ["arrêt"])
        calls = []
        ExtensionSlots.willQuit = [{ calls.append("un") }, { calls.append("deux") }]
        precondition(calls.isEmpty, "rien avant l'action")
        ExtensionSlots.quit { calls.append("arrêt") }
        precondition(calls == ["un", "deux", "arrêt"])
        ExtensionSlots.willQuit = []

        calls = []
        ExtensionSlots.willQuitAsync = {
            calls.append("début")
            await Task.yield()
            calls.append("fin")
        }
        await withCheckedContinuation { continuation in
            ExtensionSlots.quit {
                calls.append("arrêt")
                continuation.resume()
            }
            precondition(calls.isEmpty, "l'action rend la main au panneau")
            ExtensionSlots.quit { preconditionFailure("deuxième arrêt") }
        }
        precondition(calls == ["début", "fin", "arrêt"])
        ExtensionSlots.willQuitAsync = nil
    }

    static func stuckProbeAndLogo() async throws {
        let release = DispatchSemaphore(value: 0)
        var made = 0
        let image = NSImage(size: NSSize(width: 4, height: 4))
        precondition(ProviderRegistry.register(ProviderDefinition(
            id: "lent", name: "Lent", logo: .image { made += 1; return made == 1 ? nil : image },
            refreshInterval: 0.2) { _ in
                release.wait()
                return .signedOut
            }))
        let slow = Provider(rawValue: "lent")!
        precondition(slow.logo == nil && slow.logo === image && slow.logo === image && made == 2)

        let suite = "Bief-lent-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let accounts = Accounts(defaults: defaults, journal: UsageJournal(directory: dir),
                                locate: { p, _ in p.builtin == nil ? p.executable() : nil })
        accounts.follow(slow)
        accounts.refresh(slow)  // avant l’échéance : la sonde en cours est attendue
        guard case .loading = accounts.states[slow] else { preconditionFailure("relevé en cours") }
        try await Task.sleep(nanoseconds: 300_000_000)
        accounts.refreshDue()
        guard case .failed("Lent n’a pas répondu à temps.") = accounts.states[slow] else {
            preconditionFailure("sonde abandonnée")
        }
        release.signal()  // la réponse tardive ne change rien
        try await Task.sleep(nanoseconds: 300_000_000)
        guard case .failed = accounts.states[slow] else { preconditionFailure("réponse tardive ignorée") }
        accounts.refresh(slow)
        release.signal()
        try await wait { if case .signedOut = accounts.states[slow] { true } else { false } }
    }

    // Sans date ni cadence, rien ne change ; avec elles, le relevé porte la date de la source et le client n'est pas relancé.
    static func datedReadings() async throws {
        let now = Date()
        let plain = Reading(plan: "P", limits: [])
        precondition(plain.observedAt == nil && plain == Reading(plan: "P", limits: [], observedAt: nil))
        precondition(plain.date(readAt: now) == now)
        let old = now.addingTimeInterval(-7200)
        precondition(Reading(plan: nil, limits: [], observedAt: old).date(readAt: now) == old)
        precondition(Reading(plan: nil, limits: [], observedAt: now.addingTimeInterval(500)).date(readAt: now) == now,
                     "une date future est ramenée à maintenant")
        precondition(Reading(plan: nil, limits: [], observedAt: old).dated(at: old).observedAt == old)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Bief-date-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        let suite = dir.lastPathComponent
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let tool = dir.appendingPathComponent("codex"), runs = dir.appendingPathComponent("runs")
        try "#!/bin/sh\necho x >> '\(runs.path)'\nexit 1\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)

        final class Seen: @unchecked Sendable { var officials: [ProbeResult?] = [] }
        let seen = Seen()
        let limit = Quota(id: "five_hour", title: "5 heures", used: 33, reset: now.addingTimeInterval(3600), weekly: false)
        let supplement = ProviderSupplement(locate: { tool }, resolve: { official, _ in
            seen.officials.append(official)
            return .available(Reading(plan: "Daté", limits: [limit], observedAt: old))
        }, refreshInterval: 0.3)
        precondition(ProviderRegistry.supplement(.codex, with: supplement))
        let codex = Provider.codex
        precondition(codex.refreshInterval == 0.3 && codex.clientInterval == 300
                     && Provider.claude.refreshInterval == 300 && Accounts.heartbeat(for: [.claude]) == 60
                     && Accounts.heartbeat(for: [.claude, codex]) == 1 && Accounts.heartbeat(for: []) == 60)

        // Le client officiel ne tourne qu'une fois dans sa cadence ; le complément, lui, est relu à chaque fois.
        for _ in 0..<3 { _ = codex.probe(at: tool) }
        precondition(((try? String(contentsOf: runs, encoding: .utf8)) ?? "").split(separator: "\n").count == 1
                     && seen.officials.count == 3, "client relancé seulement à son rythme")
        ProviderRegistry.forgetOfficial(codex)
        _ = codex.probe(at: tool)
        precondition(((try? String(contentsOf: runs, encoding: .utf8)) ?? "").split(separator: "\n").count == 2,
                     "relecture demandée : client relancé")
        // Réponse rejouée : datée de sa lecture, jamais de maintenant.
        let first = Date(timeIntervalSince1970: 1_000_000)
        var reads = 0
        let read = { reads += 1; return ProbeResult.available(Reading(plan: "C", limits: [])) }
        precondition(ProviderRegistry.official(.kiro, maxAge: 300, now: first, read: read)
                     == .available(Reading(plan: "C", limits: [])) && reads == 1)
        precondition(ProviderRegistry.official(.kiro, maxAge: 300, now: first.addingTimeInterval(200), read: read)
                     == .available(Reading(plan: "C", limits: [], observedAt: first)) && reads == 1)
        precondition(ProviderRegistry.official(.kiro, maxAge: 300, now: first.addingTimeInterval(300), read: read)
                     == .available(Reading(plan: "C", limits: [])) && reads == 2)
        ProviderRegistry.forgetOfficial(.kiro)
        precondition(ProviderRegistry.official(.kiro, maxAge: 300, now: first.addingTimeInterval(10), read: read)
                     == .available(Reading(plan: "C", limits: [])) && reads == 3, "relecture demandée")
        ProviderRegistry.forgetOfficial(.kiro)

        // Date du relevé, âge en tête de panneau et journal d'usage : ceux de la source.
        let accounts = Accounts(defaults: defaults, journal: UsageJournal(directory: dir),
                                locate: { p, _ in p == .codex ? tool : nil })
        accounts.follow(codex)
        try await wait { accounts.readings[codex] != nil }
        precondition(accounts.readings[codex]?.date == old && accounts.readings[codex]?.value.observedAt == old)
        precondition(accounts.readingAge(of: [codex], now: now)?.text == "Relevé il y a 2 h 00"
                     && accounts.readingAge(of: [codex], now: now)?.old == true)
        precondition(accounts.journal.samples.contains { $0.provider == "codex" && $0.date == old && $0.used == 33 })
        precondition(accounts.barPresentation.gauges.isEmpty, "un relevé de plus d’une heure ne dessine pas la barre")
        ExtensionSlots.keepsOldBarReadings = true
        let oldGauge = accounts.barPresentation.gauges.first
        precondition(oldGauge?.quota.used == 33 && oldGauge?.oldAge != nil
                     && oldGauge?.summary.contains("ancien relevé") == true, "option : ancienne jauge datée")
        ExtensionSlots.keepsOldBarReadings = false

        // Relecture échue d'un complément rapide : l'état reste « prêt », et un relevé qui ne remonte pas le temps ne remplace rien.
        try await Task.sleep(nanoseconds: 400_000_000)
        accounts.refreshDue()
        guard case .ready = accounts.states[codex] else { preconditionFailure("relecture silencieuse") }
        try await wait { seen.officials.count > 4 }
        guard case .ready = accounts.states[codex] else { preconditionFailure("toujours prêt") }
        precondition(accounts.readings[codex]?.date == old, "relevé identique : rien ne change")

        final class Replies: @unchecked Sendable {
            var next: [ProbeResult] = []
            func pop() -> ProbeResult { next.removeFirst() }
        }
        let replies = Replies()
        let other = UserDefaults(suiteName: suite + "-bis")!
        defer { other.removePersistentDomain(forName: suite + "-bis") }
        final class Counter: @unchecked Sendable { var count = 0 }
        let locateCounter = Counter()
        let ordered = Accounts(defaults: other, journal: UsageJournal(directory: dir.appendingPathComponent("bis")),
                               locate: { p, _ in locateCounter.count += 1; return p == .codex ? tool : nil },
                               probe: { _, _ in replies.pop() })
        func reply(_ age: TimeInterval, _ used: Double) -> ProbeResult {
            .available(Reading(plan: "Daté", limits: [Quota(id: "five_hour", title: "5 heures", used: used, reset: nil, weekly: false)],
                               observedAt: now.addingTimeInterval(-age)))
        }
        replies.next = [reply(100, 10)]
        ordered.follow(codex)
        try await wait { ordered.readings[codex] != nil }
        for (age, used, expected) in [(200.0, 99.0, 10.0), (100, 98, 10), (50, 20, 20)] {
            replies.next = [reply(age, used)]
            ordered.refresh(codex)
            try await wait { if case .ready = ordered.states[codex] { true } else { false } }
            precondition(ordered.readings[codex]?.value.limits.first?.used == expected, "relevé \(age) s : \(expected)")
        }
        precondition(ordered.readings[codex]?.date == now.addingTimeInterval(-50))

        // Relecture silencieuse sans discover ni clignotement sur état déconnecté ou en échec.
        let beforeRefresh = locateCounter.count
        replies.next = [.signedOutKeepingReading(nil)]
        ordered.refresh(codex)
        try await wait { ordered.states[codex] == .signedOut }
        try await Task.sleep(nanoseconds: 350_000_000)
        replies.next = [.failed("hors ligne")]
        ordered.refreshDue(discovering: false)
        precondition(locateCounter.count == beforeRefresh, "refreshDue(discovering: false) ne relance pas discover")
        precondition(ordered.states[codex] == .signedOut, "relecture silencieuse depuis signedOut sans clignotement")
        try await wait { ordered.states[codex] == .failed("hors ligne") }
        try await Task.sleep(nanoseconds: 350_000_000)
        replies.next = [.signedOutKeepingReading(nil)]
        ordered.refreshDue(discovering: false)
        precondition(ordered.states[codex] == .failed("hors ligne"), "relecture silencieuse depuis failed sans clignotement")
        try await wait { ordered.states[codex] == .signedOut }

        ExtensionSlots.providerOrder = [.kiro, .claude]
        precondition(ordered.orderedProviders.prefix(2) == [.kiro, .claude] && ordered.orderedProviders.contains(.codex),
                     "orderedProviders suit ExtensionSlots.providerOrder")
        ExtensionSlots.providerOrder = []
    }

    static func registerDefaultsTest() {
        precondition(!ProviderRegistry.registerDefault(ProviderDefinition(id: "fake", name: "Doublon") { _ in .signedOut }),
                     "registerDefault cède sans erreur si déjà enregistré")
        precondition(ProviderRegistry.registerDefault(ProviderDefinition(id: "defaut", name: "Défaut") { _ in .signedOut }),
                     "registerDefault accepte un identifiant libre")
    }

    static func seal() {
        let again = ProviderSupplement { _, _ in .signedOut }
        precondition(!ProviderRegistry.supplement(.copilot, with: again), "second complément refusé")
        let before = Provider.allCases
        ProviderRegistry.seal()
        precondition(!ProviderRegistry.register(ProviderDefinition(id: "tard", name: "Tard") { _ in .signedOut }))
        precondition(!ProviderRegistry.registerDefault(ProviderDefinition(id: "tard-def", name: "Tard") { _ in .signedOut }))
        precondition(!ProviderRegistry.supplement(.kiro, with: again))
        precondition(Provider.allCases == before && Provider(rawValue: "tard") == nil)
        if ProviderRegistry.supplement(for: .kiro) != nil { preconditionFailure("complément accepté après scellement") }

        ProviderRegistry.setCustomDefinitions([
            ProviderDefinition(id: "mauvais", name: "Mauvais") { _ in .signedOut },
            ProviderDefinition(id: "claude", name: "Doublon") { _ in .signedOut },
            ProviderDefinition(id: "custom.", name: "Vide") { _ in .signedOut },
            ProviderDefinition(id: "custom.essai", name: "Essai") { _ in .signedOut },
        ])
        precondition(Provider(rawValue: "mauvais") == nil && Provider(rawValue: "custom.") == nil
                     && Provider(rawValue: "custom.essai") != nil,
                     "fournisseurs personnalisés après scellement : préfixe custom. exigé")
        ProviderRegistry.setCustomDefinitions([])
        precondition(Provider.allCases == before && Provider(rawValue: "custom.essai") == nil,
                     "suppression à chaud")
    }

    // Aucun client réel n’est lancé : un chemin choisi invalide vaut client absent, un script factice vaut client présent.
    static func supplement() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Bief-complement-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        let suite = dir.lastPathComponent
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let gh = dir.appendingPathComponent("gh"), source = dir.appendingPathComponent("source")
        let absent = dir.appendingPathComponent("absent/gh").path
        let response = #"{"access_type_sku":"free","quota_snapshots":{"premium_interactions":{"unlimited":false,"entitlement":100,"quota_remaining":88}}}"#
        try ("#!/bin/sh\necho '" + response + "'\n").write(to: gh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: gh.path)

        let copilot = Provider.copilot
        precondition(copilot.executable(customPath: absent) == nil && copilot.isClient(source))
        let extra = Quota(id: "extra", title: "Mois", used: 77, reset: nil, weekly: false)
        let supplement = ProviderSupplement(locate: { source }, resolve: { official, found in
            precondition(found == source)
            guard case .available(let reading) = official else {
                return .available(Reading(plan: official == nil ? "Secours sans client" : "Secours", limits: [extra]))
            }
            return .available(Reading(plan: reading.plan, limits: reading.limits + [extra]))
        })
        precondition(ProviderRegistry.supplement(.copilot, with: supplement))
        precondition(Provider.allCases.filter { $0.rawValue == "copilot" }.count == 1)

        precondition(copilot.executable(customPath: gh.path) == gh && copilot.isClient(gh))
        precondition(copilot.executable(customPath: absent) == source && !copilot.isClient(source))
        guard case .available(let merged) = copilot.probe(at: gh) else { preconditionFailure("fusion") }
        precondition(merged.plan == "Free" && merged.limits.map(\.used) == [12, 77])
        precondition(copilot.probe(at: gh, timeout: 20) == .available(merged))
        guard case .available(let alone) = copilot.probe(at: source) else { preconditionFailure("source seule") }
        precondition(alone.plan == "Secours sans client")
        try "#!/bin/sh\nexit 1\n".write(to: gh, atomically: false, encoding: .utf8)
        guard case .available(let fallback) = copilot.probe(at: gh) else { preconditionFailure("secours") }
        precondition(fallback.plan == "Secours")

        let accounts = Accounts(defaults: defaults, journal: UsageJournal(directory: dir),
                                locate: { p, _ in p == .copilot ? p.executable(customPath: absent) : nil })
        precondition(accounts.status(copilot) == "Source détectée" && !accounts.canConnect(copilot))
        accounts.follow(copilot)
        try await wait { accounts.readings[copilot] != nil }
        precondition(accounts.barPresentation.gauges.first?.quota.used == 77 && accounts.status(copilot) == "Secours sans client")
        accounts.connect(copilot)  // sans client : ni Terminal ni erreur
        precondition(accounts.actionError == nil)

        // Un fournisseur sans complément ne change pas.
        precondition(Provider.kiro.executable(customPath: absent) == nil && Provider.kiro.isClient(source))
        precondition(Provider.kiro.probe(at: source) == BuiltinProvider.kiro.probe(at: source))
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

        // Réglages écrits par les versions précédentes : relus tels quels, identifiants inconnus non affichés.
        defaults.set(["claude", "mistral", "inconnu"], forKey: "providers")
        defaults.set("mistral", forKey: "primary")
        let previous = Accounts(defaults: defaults, journal: journal, locate: lookup)
        precondition(previous.enabled == [.claude, .mistral] && previous.primary == .mistral)
        defaults.removePersistentDomain(forName: suite)

        // Identifiants inconnus : réécrits tels quels, et le principal inconnu survit aux choix automatiques.
        defaults.set(["inconnu", "claude", "autre"], forKey: "providers")
        defaults.set("inconnu", forKey: "primary")
        let other = Accounts(defaults: defaults, journal: journal, locate: lookup)
        func stored() -> [String] { defaults.stringArray(forKey: "providers") ?? [] }
        precondition(other.primary == .claude && defaults.string(forKey: "primary") == "inconnu")
        other.follow(.codex)
        precondition(stored() == ["claude", "codex", "inconnu", "autre"] && defaults.string(forKey: "primary") == "inconnu")
        other.stop(.claude)  // le principal affiché change, pas le réglage
        precondition(other.primary == .codex && defaults.string(forKey: "primary") == "inconnu")
        other.stop(.codex)
        precondition(other.primary == nil && stored() == ["inconnu", "autre"]
                     && defaults.string(forKey: "primary") == "inconnu")
        other.follow(.kiro)
        precondition(other.primary == .kiro && defaults.string(forKey: "primary") == "inconnu")
        other.select(.kiro)  // choix explicite de la personne : enregistré
        precondition(defaults.string(forKey: "primary") == "kiro" && stored() == ["kiro", "inconnu", "autre"])
        defaults.removePersistentDomain(forName: suite)

        let accounts = Accounts(defaults: defaults, journal: journal, locate: lookup)
        precondition(accounts.status(added) == "Source indisponible")
        accounts.follow(added)
        guard case .failed("Source indisponible") = accounts.states[added] else { preconditionFailure("indisponible") }
        precondition(accounts.primary == added && accounts.barPresentation.gauges.isEmpty)
        fake.available = true
        accounts.discover()
        accounts.refresh(added)
        try await wait { accounts.readings[added] != nil }
        precondition(accounts.barPresentation.gauges.first?.quota.used == 42 && accounts.status(added) == "Essai")
        precondition(journal.series(for: added).map(\.quota) == ["week"] && journal.samples.first?.provider == "fake")
        precondition(defaults.stringArray(forKey: "providers") == ["fake"] && defaults.string(forKey: "primary") == "fake")
        let reopened = Accounts(defaults: defaults, journal: journal, locate: lookup)
        precondition(reopened.monitored == [added] && reopened.primary == added)

        fake.result = .signedOut
        accounts.refresh(added)
        try await wait { if case .signedOut = accounts.states[added] { true } else { false } }
        precondition(accounts.barPresentation.gauges.isEmpty && accounts.readings[added] == nil)

        fake.result = .signedOutKeepingReading(Reading(plan: "Secours", limits: [Quota(
            id: "mois", title: "Mois", used: 31, reset: nil, weekly: false)], observedAt: Date()))
        accounts.refresh(added)
        try await wait { if case .signedOut = accounts.states[added] { true } else { false } }
        precondition(accounts.readings[added]?.value.limits.first?.used == 31, "déconnexion avec relevé de secours")
        fake.result = .signedOutKeepingReading(nil)
        accounts.refresh(added)
        try await wait { if case .signedOut = accounts.states[added] { true } else { false } }
        precondition(accounts.readings[added]?.value.limits.first?.used == 31, "déconnexion sans effacer le dernier relevé")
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
