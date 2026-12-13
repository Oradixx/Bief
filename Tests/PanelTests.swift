// Préférences de l’onglet Essentiel, inutilisés, limite de la barre et état du Mac, avec de faux relevés.

import AppKit
import SwiftUI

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
        L10n.override = .fr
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

        // Mode automatique : le risque est l’usage prévu au renouvellement.
        func gauge(_ provider: Provider, _ id: String, _ used: Double, left: TimeInterval? = nil) -> BarGauge {
            BarGauge(provider: provider, quota: Quota(id: id, title: id, used: used, reset: left.map(now.addingTimeInterval),
                                                      weekly: false, window: left.map { _ in .duration(18_000) }))
        }
        func auto(_ candidates: [BarGauge]) -> [String] {
            BarMetrics.pick(["auto"], from: candidates, primary: .claude, now: now).map(\.quota.id)
        }
        expect(BarMetrics.risk(gauge(.claude, "vite", 40, left: 14_400).quota, now: now) == 100, "40 % en 1 h : épuisé avant")
        expect(auto([gauge(.claude, "haut", 60), gauge(.codex, "vite", 40, left: 14_400), gauge(.kiro, "bas", 10)])
                   == ["vite", "haut"], "seuls les risques d’au moins 50 %, les plus forts d’abord")
        expect(auto([gauge(.claude, "a", 10), gauge(.codex, "b", 30)]) == ["b"], "à défaut, la plus risquée")
        expect(auto([gauge(.claude, "plein", 100), gauge(.codex, "b", 30)]) == ["b"], "limite épuisée écartée")
        expect(auto((1...5).map { gauge(.claude, "q\($0)", 70) }) == ["q1", "q2", "q3"], "trois au plus, ordre stable")
        expect(auto([]).isEmpty, "rien à montrer")
        let soon = gauge(.claude, "tot", 100, left: 3600), afterwards = gauge(.codex, "tard", 100, left: 7200)
        expect(auto([afterwards, soon]) == ["tot", "tard"], "toutes épuisées : les limites épuisées, la plus proche du renouvellement d’abord")
        expect(auto([gauge(.claude, "a", 100), gauge(.codex, "b", 100)]) == ["a", "b"], "toutes épuisées sans date : ordre des cartes")
        expect(BarMetrics.pick(["max", "claude/a", "codex/b"], from: [gauge(.claude, "a", 70), gauge(.codex, "b", 30)],
                               primary: .claude, now: now).map(\.quota.id) == ["a", "b"], "une limite n’apparaît qu’une fois")

        // Prioritaires : à risque + à finir (use-it-or-lose-it et crédits expirant bientôt).
        let day: TimeInterval = 86_400
        let toFinishWeekly = BarGauge(provider: .codex, quota: Quota(id: "semaine", title: "7 jours", used: 20,
                                                                     reset: now.addingTimeInterval(day / 2), weekly: true))
        let toFinishZero = BarGauge(provider: .kiro, quota: Quota(id: "zero", title: "7 jours", used: 0,
                                                                  reset: now.addingTimeInterval(day / 3), weekly: true))
        let expiringSoon = BarGauge(provider: .kiro, quota: Quota(id: "bonus", title: "Bonus", used: 30, reset: nil,
                                                                  weekly: false, expiresIn: 2))
        let shortCalm = gauge(.claude, "court", 5, left: 14_400)
        let shortToFinish = gauge(.claude, "court_fin", 10, left: 3600)
        expect(BarMetrics.priority(toFinishWeekly.quota, now: now) == .toFinish(80), "hebdo < 50 % sous 24 h : à finir (80)")
        expect(BarMetrics.priority(expiringSoon.quota, now: now) == .toFinish(70), "crédit expirant sous 3 j : à finir (70)")
        expect(BarMetrics.priority(shortCalm.quota, now: now) == nil, "fenêtre 5 h calme (> 50 % temps restant) : pas à finir")
        expect(BarMetrics.priority(shortToFinish.quota, now: now) == .toFinish(90), "fenêtre 5 h proche du reset : à finir (90)")
        let pickedMixed = BarMetrics.pick(["auto"], from: [gauge(.claude, "haut", 60), toFinishWeekly, shortCalm,
                                                           gauge(.codex, "vite", 40, left: 14_400)],
                                          primary: .claude, now: now)
        expect(pickedMixed.map(\.quota.id) == ["vite", "haut", "semaine"],
               "mode auto : les risques d’épuisement passent avant « à finir », calme écarté")
        expect(BarMetrics.pick(["auto"], from: [gauge(.claude, "haut", 60), toFinishWeekly, shortCalm,
                                                gauge(.codex, "vite", 40, left: 14_400)],
                               primary: .claude, now: now, automaticLimit: 1).map(\.quota.id) == ["vite"],
               "mode auto limité à 1 jauge : seule la plus prioritaire")
        expect(pickedMixed[2].summary.contains("à finir avant renouvellement"),
               "info-bulle barre : signale le quota à finir")
        expect(auto([toFinishZero, gauge(.claude, "haut", 60)]) == ["haut", "zero"],
               "un risque d’épuisement passe toujours devant un quota « à finir »")
        expect(BarMetrics.priorityQuotas(in: [shortCalm.quota, gauge(.claude, "haut", 60).quota, toFinishWeekly.quota],
                                         now: now).map(\.id) == ["haut", "semaine"],
               "priorityQuotas filtre les calmes et place les risques avant « à finir »")

        let prioSuite = "Bief-prio-" + UUID().uuidString
        let prioDefaults = UserDefaults(suiteName: prioSuite)!
        let prioDir = FileManager.default.temporaryDirectory.appendingPathComponent(prioSuite)
        defer { prioDefaults.removePersistentDomain(forName: prioSuite); try? FileManager.default.removeItem(at: prioDir) }
        prioDefaults.set(["claude", "codex", "kiro"], forKey: "providers")
        prioDefaults.set("claude", forKey: "primary")
        let prioReadings: [Provider: Reading] = [
            .claude: Reading(plan: nil, limits: [shortCalm.quota]),
            .codex: Reading(plan: nil, limits: [shortCalm.quota, toFinishWeekly.quota]),
            .kiro: Reading(plan: nil, limits: [gauge(.kiro, "haut", 60).quota]),
        ]
        let prioAccounts = Accounts(defaults: prioDefaults, journal: UsageJournal(directory: prioDir),
                                    locate: { _, _ in URL(fileURLWithPath: "/source/factice") },
                                    probe: { p, _ in .available(prioReadings[p]!) })
        prioAccounts.refreshDue()
        try await wait { prioAccounts.readings.count == 3 }
        let prioSplit = prioAccounts.prioritySections(now: now)
        expect(prioSplit.essential == [.kiro, .codex] && prioSplit.others == [.claude],
               "mode prioritaires panneau : risque avant à finir, principal calme hors Essentiel")
        let prioPanel = PanelModel(defaults: prioDefaults, closedApps: { [] })
        expect(!prioPanel.priorityOnly, "priorityOnly désactivé par défaut")
        prioPanel.priorityOnly = true
        expect(PanelModel(defaults: prioDefaults, closedApps: { [] }).priorityOnly, "priorityOnly persisté")
        expect(prioAccounts.barAutomaticLimit == 3, "barAutomaticLimit par défaut à 3")
        prioAccounts.barAutomaticLimit = 1
        expect(Accounts(defaults: prioDefaults, journal: UsageJournal(directory: prioDir),
                        locate: { _, _ in URL(fileURLWithPath: "/source/factice") },
                        probe: { p, _ in .available(prioReadings[p]!) }).barAutomaticLimit == 1,
               "barAutomaticLimit persisté à 1")

        let counter = Quota.counter(id: "requetes", title: "7 jours", value: "127 requêtes")
        expect(!Essentials.isUnused(.kiro, Reading(plan: nil, limits: [counter]), now: now), "compteurs seuls : pas inutilisé")

        let agyLimits = [
            Quota(id: "gemini.5-heures", title: "Gemini · 5 heures", used: 12, reset: nil, weekly: false),
            Quota(id: "gemini.semaine", title: "Gemini · semaine", used: 71, reset: nil, weekly: true),
            Quota(id: "claude-et-gpt.5-heures", title: "Claude et GPT · 5 heures", used: 0, reset: nil, weekly: false),
            Quota(id: "claude-et-gpt.semaine", title: "Claude et GPT · semaine", used: 67, reset: nil, weekly: true),
        ]
        expect(Essentials.essentialLimits(for: .antigravity, in: agyLimits).map(\.id) == ["gemini.5-heures", "gemini.semaine"],
               "Antigravity Essentiel : uniquement Gemini")
        expect(Essentials.subscriptionOverflowLimits(for: .antigravity, in: agyLimits).map(\.id) == ["claude-et-gpt.5-heures", "claude-et-gpt.semaine"],
               "Antigravity Abonnements : Claude et GPT")
        let onlyCG = Array(agyLimits.suffix(2))
        expect(Essentials.essentialLimits(for: .antigravity, in: onlyCG).count == 2
               && Essentials.subscriptionOverflowLimits(for: .antigravity, in: onlyCG).isEmpty,
               "Antigravity sans Gemini : Claude et GPT restent dans Essentiel")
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
        expect(accounts.checked == nil && accounts.sections.essential == [.codex, .claude, .kiro] && accounts.sections.others.isEmpty,
               "réglages existants : rien ne change")
        expect(defaults.object(forKey: "essentials") == nil && defaults.object(forKey: "barMetrics") == nil,
               "aucune clé écrite sans geste")
        accounts.refreshDue()
        try await wait { accounts.readings.count == 3 }
        expect(accounts.barMetrics == ["primary_max"] && accounts.barPresentation.gauges.map(\.provider) == [.codex]
                   && accounts.barPresentation.gauges.first?.quota.used == 25, "barre par défaut : une jauge du principal")
        defaults.set("highest", forKey: "barSource")
        expect(BarMetrics.load(defaults) == ["max"], "ancien réglage repris")
        accounts.toggleBarMetric("max")
        accounts.toggleBarMetric("primary_max")
        expect(accounts.barMetrics == ["max"] && accounts.barPresentation.gauges.map(\.provider) == [.claude]
                   && accounts.barPresentation.gauges.first?.quota.used == 40, "barre : la plus chargée de tous")
        expect(accounts.barOptions.map(\.id) == ["auto", "primary_max", "max", "codex/mois", "claude/mois", "kiro/mois"],
               "choix proposés, principal d’abord")
        accounts.toggleBarMetric("kiro/mois")
        accounts.toggleBarMetric("disparu/mois")
        accounts.toggleBarMetric("codex/mois")
        expect(accounts.barMetrics == ["max", "kiro/mois", "disparu/mois"], "trois choix au plus")
        expect(accounts.barPresentation.gauges.map(\.id) == ["claude/mois", "kiro/mois"], "limite absente ignorée")
        expect(accounts.barOptions.last?.name == "disparu/mois (absente)", "choix absent décochable")
        accounts.toggleBarMetric("auto")
        expect(accounts.barMetrics == ["auto"], "automatique exclusif")
        accounts.toggleBarMetric("max")
        expect(accounts.barMetrics == ["max"], "automatique retiré par un autre choix")
        expect(accounts.readings[accounts.primary!]?.value.limits.first?.used == 25, "quota du principal inchangé")
        expect(accounts.isUnused(.kiro, now: Date()) && !accounts.isUnused(.codex, now: Date()), "inutilisés")

        accounts.setEssential(.claude, false)
        expect(accounts.sections.essential == [.codex, .kiro] && accounts.sections.others == [.claude], "décoché")
        accounts.select(.claude)
        expect(accounts.sections.essential == [.claude, .codex, .kiro], "l’ancien principal reste dans Essentiel")
        accounts.setEssential(.codex, false)
        let reopened = open()
        expect(reopened.sections.essential == [.claude, .kiro] && reopened.sections.others == [.codex] && reopened.barMetrics == ["max"],
               "préférences relues")
        defaults.set(["inconnu", "kiro"], forKey: "essentials")
        let other = open()
        other.setEssential(.codex, true)
        expect(defaults.stringArray(forKey: "essentials") == ["codex", "inconnu", "kiro"], "identifiant inconnu conservé")

        // Bonus qui expire : « dans 2 jours » est daté du relevé, il disparaît passé ce délai.
        let bonusAccounts = Accounts(defaults: defaults, journal: UsageJournal(directory: directory.appendingPathComponent("bonus")),
                                     locate: { _, _ in URL(fileURLWithPath: "/source/factice") },
                                     probe: { _, _ in .available(Reading(plan: nil, limits: [Quota(
                                         id: "bonus", title: "Bonus", used: 25, reset: nil, weekly: false, expiresIn: 2)])) })
        bonusAccounts.refreshDue()
        try await wait { bonusAccounts.readings.count == 3 }
        let bonusSample = bonusAccounts.readings[.kiro]!
        expect(Forecast.expiry(bonusSample.value.limits[0], now: bonusSample.date)?.contains("dans 2 j") == true, "bonus annoncé")
        expect(Forecast.expiry(bonusSample.value.limits[0], now: bonusSample.date.addingTimeInterval(3 * 86400)) == nil,
               "vieux relevé : plus de mention après l’échéance")

        // Fournisseur suivi après coup : dans Essentiel, même quand les cartes cochées sont déjà choisies.
        let lateSuite = "Bief-suivi-" + UUID().uuidString
        let late = UserDefaults(suiteName: lateSuite)!
        defer { late.removePersistentDomain(forName: lateSuite) }
        late.set(["claude", "codex"], forKey: "providers")
        late.set(["claude"], forKey: "essentials")
        late.set("claude", forKey: "primary")
        let lateAccounts = Accounts(defaults: late, journal: UsageJournal(directory: directory.appendingPathComponent("suivi")),
                                    locate: { _, _ in URL(fileURLWithPath: "/source/factice") },
                                    probe: { provider, _ in .available(reading(used[provider] ?? 0)) })
        expect(lateAccounts.sections.essential == [.claude] && lateAccounts.sections.others == [.codex], "avant : codex décoché, dans Abonnements")
        lateAccounts.follow(.kiro)
        expect(lateAccounts.sections.essential == [.claude, .kiro] && lateAccounts.sections.others == [.codex], "suivi après coup : Essentiel")
        expect(late.stringArray(forKey: "essentials") == ["claude", "kiro"], "choix enregistré")

        let counted = Accounts(defaults: defaults, journal: UsageJournal(directory: directory.appendingPathComponent("compteurs")),
                               locate: { _, _ in URL(fileURLWithPath: "/source/factice") },
                               probe: { _, _ in .available(Reading(plan: nil, limits: [counter])) })
        counted.refreshDue()
        try await wait { counted.readings.count == 3 }
        expect(counted.barPresentation.gauges.isEmpty, "compteurs : aucune jauge")
        expect(counted.journal.samples.isEmpty, "compteurs : rien au journal")
        // Sans pourcentage, la barre montre le logo du principal plutôt que l'icône générique.
        let chosen = counted.barMetrics
        if !chosen.contains("primary_max") { counted.toggleBarMetric("primary_max") }
        expect(counted.primary != nil && counted.barPresentation.fallback == counted.primary, "barre : logo du principal sans jauge")
        counted.toggleBarMetric("primary_max")
        expect(counted.barPresentation.fallback == nil, "barre : autre choix que le principal, icône générique")
        defaults.set(chosen, forKey: "barMetrics")
        expect(accounts.barPresentation.fallback == nil, "barre : une jauge, pas de logo seul")
        expect(barPercent(99.6) == 99 && barPercent(99.4) == 99 && barPercent(100) == 100 && barPercent(180) == 100
                   && barPercent(0.4) == 0 && barPercent(42.5) == 43 && barPercent(-3) == 0 && barPercent(nil) == 0,
               "pourcentage de la barre plafonné à 99 tant que la limite n'est pas atteinte")
        expect(ImageRenderer(content: BarLogo(provider: .claude)).nsImage?.size.height == 22, "logo seul dessiné")

        func inkHeight(mark: Double?, column: Int) -> Int {
            let renderer = ImageRenderer(content: QuotaBar(used: 50, mark: mark).frame(width: 80).padding(4))
            guard let image = renderer.cgImage else { return 0 }
            let bitmap = NSBitmapImageRep(cgImage: image)
            return (0..<bitmap.pixelsHigh).count { (bitmap.colorAt(x: column, y: $0)?.alphaComponent ?? 0) > 0.1 }
        }
        expect(inkHeight(mark: nil, column: 25) == 6 && inkHeight(mark: 0.5, column: 25) == 6
                   && inkHeight(mark: 0.5, column: 44) == 10, "le repère dépasse sans épaissir la piste")

        // Cartes masquées : le suivi continue, le principal reste en tête d’Essentiel.
        defaults.removeObject(forKey: "essentials")
        defaults.set(["autre-edition"], forKey: "hiddenProviders")
        let masked = open()
        masked.select(.codex)
        masked.refreshDue()
        try await wait { masked.readings.count == 3 }
        masked.toggleBarMetric("max")
        masked.toggleBarMetric("auto")
        masked.setHidden(.claude, true)
        masked.setHidden(.codex, true)
        expect(!masked.isHidden(.codex) && masked.sections.essential.first == .codex, "le principal ne se masque pas")
        expect(masked.sections.essential == [.codex, .kiro] && masked.sections.others.isEmpty && masked.monitored.contains(.claude),
               "carte masquée, quota toujours suivi")
        expect(masked.barPresentation.gauges.allSatisfy { $0.provider != .claude } && !masked.barOptions.contains { $0.id == "claude/mois" },
               "carte masquée : pas de jauge")
        expect(defaults.stringArray(forKey: "hiddenProviders") == ["autre-edition", "claude"], "identifiant inconnu conservé")
        expect(open().isHidden(.claude), "masquage relu")
        masked.select(.claude)
        expect(!masked.isHidden(.claude) && masked.sections.essential.first == .claude, "choisi comme principal : réaffiché, en tête")
        masked.select(.kiro)
        expect(masked.sections.essential.first == .kiro, "le principal passe en tête")
        masked.setHidden(.claude, true)
        masked.stop(.kiro)
        expect(masked.primary == .codex, "repli sur une carte affichée")
        masked.stop(.claude)
        expect(defaults.stringArray(forKey: "hiddenProviders") == ["autre-edition"], "arrêt du suivi : masquage oublié")

        // Âge du plus ancien relevé affiché.
        let later = Date().addingTimeInterval(2 * 3600)
        expect(masked.readingAge(of: [.codex], now: later)?.old == true
                   && masked.readingAge(of: [.codex], now: later)?.text == "Relevé il y a 2 h 00", "relevé ancien")
        expect(masked.readingAge(of: [.codex], now: Date())?.text == "Relevé à l’instant", "relevé récent")
        expect(masked.readingAge(of: [.mistral], now: later)?.text == "Aucun relevé" && masked.readingAge(of: [], now: later) == nil,
               "sans relevé")
        expect(Accounts.age(12 * 60) == "il y a 12 min" && Accounts.age(3 * 86_400) == "il y a 3 j", "âges")

        // Image partagée : la répartition Claude n’affiche pas son coût en dollars.
        let priced = ModelShares(days: 7, list: [TokenCount(key: "claude/claude-opus-5-5", tokens: 100)], claudeCost: 8)
        expect(SharesCard.showsCost(priced, shared: false), "coût montré dans le panneau")
        expect(!SharesCard.showsCost(priced, shared: true), "coût absent de l’image partagée")
        expect(!SharesCard.showsCost(nil, shared: false), "pas de répartition : pas de coût")

        // Image du panneau : sur un presse-papiers à part.
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let budget = BudgetModel(journal: masked.journal, plans: PlanStore(directory: directory, defaults: defaults) { _ in nil },
                                 defaults: defaults)
        let view = QuotasPanel(accounts: masked, shares: SharesModel(defaults: defaults), budget: budget,
                               panel: PanelModel(defaults: defaults), open: { _ in }, shared: true)
        expect(PanelPicture.copy(view, appearance: NSAppearance(named: .aqua)!, to: board), "image copiée")
        let picture = board.readObjects(forClasses: [NSImage.self])?.first as? NSImage
        expect(picture?.size.width == 360 && (picture?.size.height ?? 0) > 100, "image à la largeur du panneau")

        // Cartes ajoutées : elles savent si le rendu est destiné à être partagé, et peuvent alors se masquer.
        var contexts: [PanelCardContext] = []
        let amount = AnyView(Text("Montant").frame(height: 80))
        ExtensionSlots.panelCards = [{ context in
            contexts.append(context)
            return context.shared ? AnyView(EmptyView()) : amount
        }]
        let own = QuotasPanel(accounts: masked, shares: SharesModel(defaults: defaults), budget: budget,
                              panel: PanelModel(defaults: defaults), open: { _ in })
        let hidden = PanelPicture.image(of: view, appearance: NSAppearance(named: .aqua)!)
        _ = PanelPicture.image(of: own, appearance: NSAppearance(named: .aqua)!)
        expect(contexts.contains(PanelCardContext(shared: true)) && contexts.contains(PanelCardContext(shared: false)),
               "la carte reçoit le mode du rendu")
        own.panel.showMacStatus = false
        _ = PanelPicture.image(of: own, appearance: NSAppearance(named: .aqua)!)
        expect(contexts.contains(PanelCardContext(shared: false, showMacStatus: false)),
               "la carte reçoit le réglage de visibilité de l’état du Mac")
        own.panel.showMacStatus = true
        ExtensionSlots.panelCards = [{ _ in amount }]
        let shown = PanelPicture.image(of: view, appearance: NSAppearance(named: .aqua)!)
        expect((shown?.size.height ?? 0) >= (hidden?.size.height ?? 0) + 70, "carte masquée dans l’image partagée")
        ExtensionSlots.panelCards = []

        // Boutons d’ouverture : applications installées, cochées et fermées.
        expect(ExtensionSlots.launchers.isEmpty
                   && ClosedApp.current(defaults: defaults, locate: { _ in nil }, isRunning: { _ in false }).isEmpty,
               "aucun bouton sans application installée")
        let launchers = [(bundleID: "org.exemple.ferme", name: "Fermée"), (bundleID: "org.exemple.lance", name: "Lancée"),
                         (bundleID: "org.exemple.absent", name: "Absente")]
        var running: Set<String> = ["org.exemple.lance"]
        let launcherModel = PanelModel(defaults: defaults) {
            ClosedApp.find(launchers, locate: { $0.hasSuffix("absent") ? nil : URL(fileURLWithPath: "/Applications/" + $0) },
                           isRunning: running.contains)
        }
        expect(launcherModel.closedApps.map(\.name) == ["Fermée"], "installée et fermée seulement")
        running.insert("org.exemple.ferme")
        launcherModel.refresh()
        expect(launcherModel.closedApps.isEmpty, "bouton retiré une fois l’application lancée")

        let panel = PanelModel(defaults: defaults)
        expect(!panel.compact && defaults.object(forKey: "compactPanel") == nil, "affichage détaillé par défaut")
        expect(panel.logoContrast == .strong && defaults.object(forKey: "panelLogoContrast") == nil,
               "contraste fort par défaut")
        panel.logoContrast = .discreet
        expect(PanelModel(defaults: defaults).logoContrast == .discreet, "contraste discret conservé")
        defaults.set("inconnu", forKey: "panelLogoContrast")
        expect(PanelModel(defaults: defaults).logoContrast == .strong, "contraste inconnu : réglage par défaut")
        panel.compact = true
        expect(PanelModel(defaults: defaults).compact, "choix Compact conservé")
        expect(panel.showBudget && defaults.object(forKey: "showBudget") == nil, "carte budget visible par défaut")
        panel.showBudget = false
        expect(!PanelModel(defaults: defaults).showBudget, "choix de masquer le budget conservé")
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

        // Cadence de relevés, seuil d’âge et anti-rebond à l’ouverture.
        let cadenceSuite = "Bief-cadence-" + UUID().uuidString
        let cadenceDefaults = UserDefaults(suiteName: cadenceSuite)!
        let cadenceDir = FileManager.default.temporaryDirectory.appendingPathComponent(cadenceSuite)
        defer { cadenceDefaults.removePersistentDomain(forName: cadenceSuite); try? FileManager.default.removeItem(at: cadenceDir) }
        cadenceDefaults.set(["claude", "antigravity"], forKey: "providers")
        cadenceDefaults.set("claude", forKey: "primary")
        final class ProbeCounter: @unchecked Sendable { var count = 0 }
        let probes = ProbeCounter()
        let cadenceAccounts = Accounts(defaults: cadenceDefaults, journal: UsageJournal(directory: cadenceDir),
                                       locate: { _, _ in URL(fileURLWithPath: "/source/factice") },
                                       probe: { _, _ in probes.count += 1; return .available(reading(40)) })
        expect(cadenceAccounts.refreshCadence == .minutes15 && cadenceDefaults.object(forKey: "refreshCadence") == nil,
               "cadence par défaut 15 min non écrite")
        expect(cadenceAccounts.staleAge(for: .claude) == 3600 && cadenceAccounts.staleAge(for: .antigravity) == 5400,
               "seuil d’âge adapté au fournisseur")
        cadenceAccounts.refreshCadence = .hour1
        expect(cadenceAccounts.staleAge(for: .claude) == 9000, "seuil d’âge 1 h : 2 h 30")
        cadenceAccounts.refreshCadence = .manual
        let t0 = Date(timeIntervalSince1970: 1_900_000_000)
        cadenceAccounts.refreshDue(discovering: false, now: t0)
        try await wait { probes.count == 2 }
        cadenceAccounts.refreshDue(discovering: false, now: t0.addingTimeInterval(3600))
        try await Task.sleep(nanoseconds: 100_000_000)
        expect(probes.count == 2, "mode Manuel : pas de relevé périodique après le relevé initial")
        cadenceAccounts.refreshOnOpen(debounce: 60, now: t0.addingTimeInterval(30))
        try await Task.sleep(nanoseconds: 100_000_000)
        expect(probes.count == 2, "ouverture avant anti-rebond : pas de relance")
        cadenceAccounts.refreshOnOpen(debounce: 60, now: t0.addingTimeInterval(61))
        try await wait { probes.count == 4 }

        // Complément rapide : refreshDue ne bloque pas refreshOnOpen.
        let fastSup = ProviderSupplement(locate: { URL(fileURLWithPath: "/source/secours") },
                                         resolve: { _, _ in .available(reading(12)) },
                                         refreshInterval: 0.2)
        expect(ProviderRegistry.supplement(.mistral, with: fastSup), "complément rapide enregistré")
        cadenceDefaults.set(["mistral"], forKey: "providers")
        cadenceDefaults.set("mistral", forKey: "primary")
        let mistralProbes = ProbeCounter()
        let fastAccounts = Accounts(defaults: cadenceDefaults, journal: UsageJournal(directory: cadenceDir.appendingPathComponent("fast")),
                                    locate: { p, _ in p == .mistral ? URL(fileURLWithPath: "/source/factice") : nil },
                                    probe: { _, _ in mistralProbes.count += 1; return .available(reading(12)) })
        fastAccounts.refreshCadence = .minutes15
        fastAccounts.refreshDue(discovering: false, now: t0)
        try await wait { mistralProbes.count == 1 }
        fastAccounts.refreshDue(discovering: false, now: t0.addingTimeInterval(5))
        try await wait { mistralProbes.count == 2 }
        fastAccounts.refreshOnOpen(debounce: 60, now: t0.addingTimeInterval(30))
        try await Task.sleep(nanoseconds: 100_000_000)
        expect(mistralProbes.count == 2, "ouverture avant 60 s bloquée même après relecture rapide")
        fastAccounts.refreshOnOpen(debounce: 60, now: t0.addingTimeInterval(65))
        try await wait { mistralProbes.count == 3 }

        // Réorganisation des cartes et tri par limites les plus élevées.
        let orderSuite = "Bief-ordre-" + UUID().uuidString
        let orderDefaults = UserDefaults(suiteName: orderSuite)!
        let orderDir = FileManager.default.temporaryDirectory.appendingPathComponent(orderSuite)
        defer { orderDefaults.removePersistentDomain(forName: orderSuite); try? FileManager.default.removeItem(at: orderDir) }
        orderDefaults.set(["claude", "codex", "kiro"], forKey: "providers")
        orderDefaults.set("codex", forKey: "primary")
        orderDefaults.set(["inconnu", "claude", "codex", "kiro"], forKey: "providerOrder")
        let orderUsed: [Provider: Double] = [.claude: 20, .codex: 10, .kiro: 75]
        let orderAccounts = Accounts(defaults: orderDefaults, journal: UsageJournal(directory: orderDir),
                                     locate: { _, _ in URL(fileURLWithPath: "/source/factice") },
                                     probe: { p, _ in .available(reading(orderUsed[p] ?? 0)) })
        orderAccounts.refreshDue()
        try await wait { orderAccounts.readings.count == 3 }
        expect(orderAccounts.sections.essential == [.claude, .codex, .kiro], "ordre personnalisé respecté même pour le principal")
        orderAccounts.moveProvider(.claude, offset: 1)
        expect(orderAccounts.sections.essential == [.codex, .claude, .kiro], "déplacement vers le bas")
        expect(orderDefaults.stringArray(forKey: "providerOrder")?.first == "inconnu", "identifiant inconnu conservé")
        orderAccounts.moveProvider(id: "kiro", before: "codex")
        expect(orderAccounts.sections.essential == [.kiro, .codex, .claude], "glisser-déposer vers le haut")
        orderAccounts.cardOrderMode = .highestUsage
        expect(orderAccounts.sections.essential == [.kiro, .claude, .codex], "tri automatique par limite la plus élevée")
        orderAccounts.resetProviderOrder()
        orderAccounts.cardOrderMode = .custom
        expect(orderAccounts.sections.essential == [.codex, .claude, .kiro], "réinitialisation : principal en tête")

        // Lanceurs rapides configurables.
        let launcherSuite = "Bief-lanceurs-" + UUID().uuidString
        let launcherDefaults = UserDefaults(suiteName: launcherSuite)!
        defer { launcherDefaults.removePersistentDomain(forName: launcherSuite) }
        let installedIDs: Set<String> = ["com.anthropic.claudefordesktop", "com.apple.Terminal", "com.google.antigravity-ide"]
        let closedDefault = ClosedApp.current(
            defaults: launcherDefaults,
            locate: { installedIDs.contains($0) ? URL(fileURLWithPath: "/Applications/\($0).app") : nil },
            isRunning: { _ in false }
        )
        expect(closedDefault.map(\.name) == ["Claude", "Antigravity"],
               "apps IA pré-cochées, Terminal décoché par défaut")
        LauncherCatalog.setEnabled("com.apple.Terminal", true, defaults: launcherDefaults)
        LauncherCatalog.setEnabled("com.anthropic.claudefordesktop", false, defaults: launcherDefaults)
        let closedCustom = ClosedApp.current(
            defaults: launcherDefaults,
            locate: { installedIDs.contains($0) ? URL(fileURLWithPath: "/Applications/\($0).app") : nil },
            isRunning: { _ in false }
        )
        expect(closedCustom.map(\.name) == ["Antigravity", "Terminal"], "lanceurs configurés filtrés")
        launcherDefaults.removeObject(forKey: LauncherCatalog.defaultsKey)
        let extLaunchers = [("com.google.GeminiMacOS", "Gemini")]
        let closedExt = ClosedApp.current(
            defaults: launcherDefaults,
            extensionLaunchers: extLaunchers,
            locate: { (installedIDs.union(["com.google.GeminiMacOS"])).contains($0) ? URL(fileURLWithPath: "/Applications/\($0).app") : nil },
            isRunning: { _ in false }
        )
        expect(closedExt.map(\.name) == ["Gemini"], "extension avec lanceurs : comportement préservé")

        // Modèles locaux configurables et compatibilité extension.
        expect(LocalServerProbe.normalizedBaseURL("http://127.0.0.1:11434/v1/models/")?.absoluteString == "http://127.0.0.1:11434",
               "normalisation URL locale")
        expect(LocalServerProbe.normalizedBaseURL("ftp://127.0.0.1") == nil, "schéma non HTTP refusé")
        let ollamaPS = #"{"models":[{"name":"qwen:8b","size_vram":4294967296}]}"#
        let ollamaItems = LocalServerProbe.parseOllamaPS(Data(ollamaPS.utf8))
        expect(ollamaItems?.count == 1 && ollamaItems?.first?.state == .loaded && ollamaItems?.first?.memoryBytes == 4_294_967_296,
               "parse Ollama /api/ps")
        let llamaModels = #"{"data":[{"id":"m1","status":{"value":"loaded"}},{"id":"m2","status":{"value":"unloaded"}}]}"#
        expect(LocalServerProbe.parseOpenAIModels(Data(llamaModels.utf8))
                == .active([LocalModelItem(name: "m1", state: .loaded)]),
               "parse llama-server /v1/models")
        let idleLlama = #"{"data":[{"id":"m1","status":{"value":"unloaded"}}]}"#
        expect(LocalServerProbe.parseOpenAIModels(Data(idleLlama.utf8)) == .idle, "llama-server en veille")
        let lmModels = #"{"data":[{"id":"lm-model"}]}"#
        expect(LocalServerProbe.parseOpenAIModels(Data(lmModels.utf8))
                == .active([LocalModelItem(name: "lm-model", state: .available)]),
               "parse OpenAI /v1/models")

        let localSuite = "Bief-local-" + UUID().uuidString
        let localDefaults = UserDefaults(suiteName: localSuite)!
        defer { localDefaults.removePersistentDomain(forName: localSuite) }
        let localStore = LocalModelsStore(defaults: localDefaults)
        expect(!localStore.shouldShowCard && localStore.add(name: "Ollama", baseURL: "http://127.0.0.1:11434/v1", refresh: false),
               "ajout serveur local")
        expect(!localStore.add(name: "Ollama", baseURL: "http://127.0.0.1:11434", refresh: false) || localStore.servers.count == 1,
               "serveur dédupliqué par URL")
        expect(localStore.shouldShowCard && ExtensionSlots.usesBuiltinLocalModels, "carte locale affichée")
        ExtensionSlots.handlesLocalModels = true
        expect(!ExtensionSlots.usesBuiltinLocalModels && !localStore.shouldShowCard, "masquée si extension gère le local")
        ExtensionSlots.handlesLocalModels = false
        ExtensionSlots.settingsSections = [SettingsSection(title: "Modèles locaux") { AnyView(EmptyView()) }]
        expect(!ExtensionSlots.usesBuiltinLocalModels && !localStore.shouldShowCard,
               "masquée si section Modèles locaux déclarée")
        ExtensionSlots.settingsSections = []

        print(failures == 0 ? "Panel : tous les tests passent" : "Panel : \(failures) échec(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
