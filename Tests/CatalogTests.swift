// Catalogue des forfaits et budget : fichier livré, validation, fusion, lecture de pages factices. Aucun accès réseau.

import Foundation

@main
@MainActor
enum CatalogTests {
    static var failures = 0

    static func expect(_ condition: Bool, _ name: String, line: UInt = #line) {
        if !condition {
            failures += 1
            print("ÉCHEC ligne \(line) : \(name)")
        }
    }

    nonisolated static func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    static let now = date("2026-12-15T12:00:00Z")

    final class Requests: @unchecked Sendable {
        var urls: [String] = []
        var pages: [String: String] = [:]
    }

    static func kiroPage(pro: String = "20") -> String {
        func offer(_ name: String, _ price: String, _ credits: String) -> String {
            let detail = price == "0" ? "" : #","priceSpecification":{"billingDuration":"P1M","priceCurrency":"USD","price":"\#(price)"}"#
            return #"{"name":"\#(name)","category":"Individual","priceCurrency":"USD","price":"\#(price)","description":"\#(credits) credits. Texte"\#(detail)}"#
        }
        let offers = [offer("Kiro Free", "0", "50"), offer("Kiro Pro", pro, "1,000"), offer("Kiro Pro+", "40", "2,000"),
                      offer("Kiro Pro Max", "100", "5,000"), offer("Kiro Power", "200", "10,000")].joined(separator: ",")
        return #"<script type="application/ld+json">{"@type":"SoftwareApplication","offers":[\#(offers)]}</script>"#
    }

    static let students = "<p>1,000 credits per month free for one year</p>"

    static func copilotPage(pro: String = "$10 USD per month") -> String {
        """
        ## Copilot plans overview

        | Plan | Price | Credits |
        | --- | --- | --- |
        | Copilot Free | Free | - |
        | Copilot Student | Free | - |
        | Copilot Pro | \(pro) | Base: 1,000 |
        | Copilot Pro+ | $39 USD per month | Base: 3,900 |
        | Copilot Max | $100 USD per month | Base: 10,000 |
        | Copilot Business | $19 | - |
        | Copilot Enterprise | $39 | - |
        | Copilot access | - | - |

        ## Suite
        """
    }

    static func main() async throws {
        L10n.override = .fr
        let file = URL(fileURLWithPath: "Resources/tarifs.json")
        let base = PlanCatalog.load(from: file, now: now)
        expect(Set(base.keys) == Set(BuiltinProvider.allCases.map(\.rawValue)),
               "catalogue livré : les fournisseurs intégrés, tous valides, et eux seuls")
        expect(PriceCheck.providers.allSatisfy { base[$0]?.offers.allSatisfy { $0.currency == "USD" } == true },
               "prix revérifiables en dollars")

        // Validation
        let offer = PlanOffer(id: "a", name: "A", price: 5, currency: "EUR", perks: "x")
        func list(_ offers: [PlanOffer], source: String = "https://exemple.invalid",
                  verified: Date = date("2026-12-01T00:00:00Z")) -> PlanList {
            PlanList(offers: offers, source: source, verified: verified)
        }
        expect(PlanCatalog.isValid(list([offer]), now: now), "entrée valide")
        for (invalid, name) in [(list([]), "sans offre"), (list([offer, offer]), "identifiant répété"),
                                (list([offer], source: "http://exemple.invalid"), "source non chiffrée"),
                                (list([offer], verified: now.addingTimeInterval(3600)), "vérification future"),
                                (list([PlanOffer(id: "a", name: "A", price: -1, currency: "EUR", perks: "")]), "prix négatif"),
                                (list([PlanOffer(id: "a", name: "A", price: 1, currency: "E", perks: "")]), "devise")] {
            expect(!PlanCatalog.isValid(invalid, now: now), "refus : \(name)")
        }

        // Fichier livré : une offre mal formée n’écarte que son fournisseur.
        let tolerant = FileManager.default.temporaryDirectory.appendingPathComponent("bief-tarifs-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tolerant) }
        let good = #"{"verification":"2026-12-01T00:00:00Z","source":"https://exemple.invalid","offres":[{"id":"a","nom":"A","montant":5,"devise":"EUR","avantage":"x"}]}"#
        let broken = #"{"verification":"2026-12-01T00:00:00Z","source":"https://exemple.invalid","offres":[{"id":"a","nom":"A","montant":"cinq","devise":"EUR","avantage":"x"}]}"#
        try Data(#"{"bon":\#(good),"casse":\#(broken),"vide":42,"autre":\#(good)}"#.utf8).write(to: tolerant)
        expect(Set(PlanCatalog.load(from: tolerant, now: now).keys) == ["bon", "autre"], "entrée mal formée : seule écartée")
        try Data("pas du JSON".utf8).write(to: tolerant)
        expect(PlanCatalog.load(from: tolerant, now: now).isEmpty, "fichier illisible : rien")

        // Fusion
        let custom = list([offer], verified: date("2026-12-10T00:00:00Z"))
        let older = list([offer], verified: date("2020-01-01T00:00:00Z"))
        let merged = PlanCatalog.merged(base, adding: [["autre": custom, "claude": older], ["autre": older]], now: now)
        expect(merged["autre"] == custom, "entrée ajoutée, la plus récente gardée")
        expect(merged["claude"] == base["claude"], "un ajout plus ancien n’écrase rien")
        expect(PlanCatalog.merged(base, adding: [["claude": custom]], now: now)["claude"] == custom, "ajout plus récent")
        expect(PlanCatalog.merged(base, adding: [["vide": list([])]], now: now)["vide"] == nil, "ajout invalide ignoré")
        func plus(_ catalog: [String: PlanList]) -> PlanOffer? { catalog["antigravity"]?.offers.first { $0.id == "ai-plus" } }
        expect(plus(PlanCatalog.merged(base, now: now))?.student == 0, "offre étudiante en cours")
        let after = plus(PlanCatalog.merged(base, now: date("2027-02-01T00:00:00Z")))
        expect(after?.student == nil && after?.condition == nil && after?.price == 4.99, "offre étudiante échue retirée")

        // Pages de prix
        let amounts = PriceCheck.readKiro(kiroPage(pro: "25"), students: students, catalog: base)
        expect(amounts?["pro"] == 25 && amounts?["free"] == 0 && amounts?["student"] == 0, "page Kiro")
        expect(PriceCheck.readKiro(kiroPage(), students: "offre changée", catalog: base) == nil, "offre étudiante modifiée")
        expect(PriceCheck.readKiro(kiroPage(pro: "45"), students: students, catalog: base) == nil, "niveaux désordonnés")
        expect(PriceCheck.readCopilot(copilotPage(pro: "$12 USD per month"), catalog: base)?["pro"] == 12, "page Copilot")
        expect(PriceCheck.readCopilot(copilotPage(pro: "$12 a year"), catalog: base) == nil, "autre période")
        expect(PriceCheck.readCopilot("autre page", catalog: base) == nil, "page méconnaissable")
        // Un montant ne s’écarte pas du prix livré de plus d’un facteur 3 (ni de moitié), même en restant croissant.
        expect(PriceCheck.readCopilot(copilotPage(pro: "$38 USD per month"), catalog: base) == nil, "plus de 3 fois le prix livré")
        expect(PriceCheck.readCopilot(copilotPage(pro: "$4 USD per month"), catalog: base) == nil, "moins de la moitié du prix livré")
        expect(PriceCheck.readCopilot(copilotPage(pro: "$30 USD per month"), catalog: base)?["pro"] == 30, "3 fois le prix livré")
        expect(PriceCheck.readCopilot(copilotPage(pro: "$5 USD per month"), catalog: base)?["pro"] == 5, "moitié du prix livré")
        expect(!PriceCheck.isValid("kiro", amounts!, catalog: base, shipped: [:]), "offre inconnue du tarif livré : refus")
        var shippedKiro = base
        shippedKiro["kiro"]?.offers.removeAll { $0.id == "power" }
        expect(!PriceCheck.isValid("kiro", amounts!, catalog: base, shipped: shippedKiro), "une offre absente du tarif livré : refus")
        var copilotAmounts = PriceCheck.readCopilot(copilotPage(), catalog: base)!
        copilotAmounts["pro-plus"] = 39
        copilotAmounts["pro"] = 38
        expect(PlanCatalog.merged(base, readings: ["copilot": PriceReading(amounts: copilotAmounts, verified: date("2026-12-14T00:00:00Z"))],
                                  now: now)["copilot"] == base["copilot"], "relevé enregistré hors bornes : ignoré")
        let reading = PriceReading(amounts: amounts!, verified: date("2026-12-14T00:00:00Z"))
        let updated = PlanCatalog.merged(base, readings: ["kiro": reading, "claude": reading], now: now)
        expect(updated["kiro"]?.offers.first { $0.id == "pro" }?.price == 25 && updated["kiro"]?.verified == reading.verified,
               "relevé appliqué")
        expect(updated["claude"] == PlanCatalog.merged(base, now: now)["claude"], "relevé limité aux pages connues")
        let stale = PriceReading(amounts: amounts!, verified: date("2020-01-01T00:00:00Z"))
        expect(PlanCatalog.merged(base, readings: ["kiro": stale], now: now)["kiro"] == base["kiro"], "relevé périmé ignoré")

        // Vérification périodique, avec de fausses pages
        let suite = "Bief-catalogue-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let requests = Requests()
        // Réglage absent, comme après une mise à jour depuis 0.2.2 (échéances déjà enregistrées) : aucune requête, tarifs
        // livrés, même avec un relevé en ligne resté sur le disque.
        defaults.set(["copilot": 0.0], forKey: "plansNextCheck")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(["copilot": PriceReading(amounts: ["free": 0, "student": 0, "pro": 12, "pro-plus": 39, "max": 100],
                                                          verified: date("2026-12-08T00:00:00Z"))])
            .write(to: directory.appendingPathComponent("plan-prices.json"))
        func makeStore(now: Date) -> PlanStore {
            PlanStore(directory: directory, defaults: defaults, embedded: file, now: now) { url in
                requests.urls.append(url.absoluteString)
                return requests.pages[url.host ?? ""]
            }
        }
        let store = makeStore(now: now)
        expect(!store.online && defaults.object(forKey: "onlinePrices") == nil, "vérification désactivée par défaut")
        expect(store.catalog["copilot"] == base["copilot"], "désactivée : tarifs livrés, relevé du disque ignoré")
        await store.refreshIfDue(for: ["copilot", "kiro"], now: now)
        await store.refreshIfDue(for: ["copilot", "kiro"], now: now.addingTimeInterval(30 * 86400))
        expect(requests.urls.isEmpty, "désactivée : aucune requête")
        store.online = true
        expect(defaults.bool(forKey: "onlinePrices") && store.catalog["copilot"]?.offers.first { $0.id == "pro" }?.price == 12,
               "activée : relevé du disque appliqué")
        store.online = false
        expect(store.catalog["copilot"] == base["copilot"] && !makeStore(now: now).online, "désactivée de nouveau")
        try FileManager.default.removeItem(at: directory.appendingPathComponent("plan-prices.json"))
        defaults.removeObject(forKey: "plansNextCheck")
        store.online = true
        expect(PriceCheck.userAgent == "Bief" && PriceCheck.headers["User-Agent"] == "Bief", "nom de requête constant")
        await store.refreshIfDue(for: ["claude", "codex"], now: now)
        expect(requests.urls.isEmpty, "aucune requête sans abonnement concerné")
        await store.refreshIfDue(for: ["copilot"], now: now)
        expect(requests.urls.count == 1 && requests.urls[0].hasPrefix("https://docs.github.com/"), "une seule page")
        await store.refreshIfDue(for: ["copilot"], now: now.addingTimeInterval(3600))
        expect(requests.urls.count == 1, "échec : pas de nouvel essai avant un jour")
        requests.pages["docs.github.com"] = copilotPage(pro: "$12 USD per month")
        await store.refreshIfDue(for: ["copilot"], now: now.addingTimeInterval(90_000))
        expect(store.catalog["copilot"]?.offers.first { $0.id == "pro" }?.price == 12, "prix relu")
        let permissions = (try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("plan-prices.json").path))?[.posixPermissions] as? Int
        expect(permissions == 0o600, "plan-prices.json lisible par son propriétaire seulement")
        await store.refreshIfDue(for: ["copilot"], now: now.addingTimeInterval(3 * 86400))
        expect(requests.urls.count == 2, "succès : pas avant une semaine")
        let reopened = PlanStore(directory: directory, defaults: defaults, embedded: file,
                                 now: now.addingTimeInterval(4 * 86400)) { _ in nil }
        expect(reopened.catalog["copilot"]?.offers.first { $0.id == "pro" }?.price == 12, "relevé relu du disque")

        // Extensions
        ExtensionSlots.planCatalogs = [{ ["autre": custom] }]
        store.reload(now: now)
        expect(store.catalog["autre"] == custom, "entrée d’une extension")
        ExtensionSlots.planCatalogs = []

        // Budget
        expect(Budget.planKey("Kiro Pro+") == "proplus" && Budget.planKey("pro-plus") == "proplus", "noms comparables")
        expect(Budget.planKey("Codex Pro") == Budget.planKey("ChatGPT Pro")
                   && Budget.planKey("Codex Plus") == Budget.planKey("ChatGPT Plus"), "Codex et ChatGPT : préfixes interchangeables")
        expect(Budget.planKey("Antigravity AI Pro") == Budget.planKey("Google AI Pro"), "Antigravity et Google : préfixes interchangeables")
        expect(Budget.offer(named: "Kiro Pro+", in: base["kiro"])?.id == "pro-plus", "forfait reconnu")
        expect(Budget.offer(named: "Student", in: base["copilot"])?.id == "student", "formule étudiante distincte")
        expect(Budget.offer(named: "Pro (étudiant)", in: base["mistral"])?.id == "pro", "mention étudiante retirée")
        expect(Budget.offer(named: "Inconnu", in: base["kiro"]) == nil && Budget.offer(named: nil, in: base["kiro"]) == nil,
               "forfait inconnu")
        let kiro = base["kiro"]!
        expect(!Budget.compared(kiro, students: false, current: nil).contains { $0.id == "student" }, "sans les étudiantes")
        expect(Budget.compared(kiro, students: true, current: nil).map(\.id) == ["student"], "offres étudiantes")
        expect(Budget.compared(kiro, students: false, current: kiro.offers[1]).contains { $0.id == "student" },
               "forfait actuel toujours visible")
        typealias Payment = UsageJournal.Payment
        let paid = Payment(amount: 120, currency: "EUR", annual: true)
        let spaces = { (text: String?) in text?.replacingOccurrences(of: "\u{202f}", with: " ")
            .replacingOccurrences(of: "\u{a0}", with: " ") }
        expect(spaces(Budget.gap(22, "EUR", paid: paid, free: false)) == "+12 €/mois", "écart avec le montant payé")
        expect(Budget.gap(10, "EUR", paid: paid, free: false) == "Sans surcoût mensuel", "même prix")
        expect(Budget.gap(20, "USD", paid: paid, free: false) == nil, "pas de conversion")
        expect(spaces(Budget.gap(0, "USD", paid: paid, free: false)) == "−10 €/mois", "gratuit : dans la devise payée")
        expect(Budget.gap(20, "USD", paid: nil, free: false) == nil, "rien à comparer")
        expect(Budget.total([]) == "À configurer", "aucun paiement")
        expect(Budget.total([Payment(amount: 0, currency: "EUR", annual: false)]) == "Gratuit", "offres gratuites")
        expect(spaces(Budget.total([paid, Payment(amount: 5, currency: "EUR", annual: false),
                                    Payment(amount: 20, currency: "USD", annual: false)]))?.hasPrefix("15 €/mois · 20") == true,
               "une somme par devise")
        expect(Budget.name(of: "codex", in: base) == "ChatGPT" && Budget.name(of: "custom/Radio", in: base) == "Radio",
               "noms commerciaux")
        expect(Budget.currency(setting: nil, region: "EUR") == "EUR", "devise : région dans la liste")
        expect(Budget.currency(setting: nil, region: "JPY") == "EUR", "devise : région hors liste, euro")
        expect(Budget.currency(setting: "XXX", region: "USD") == "USD", "devise : clé inconnue, région")
        expect(Budget.currency(setting: "CHF", region: "EUR") == "CHF", "devise : réglage prioritaire")

        // Paiements : ancien fichier relu tel quel, nouveaux champs conservés
        let old = #"{"kiro":{"amount":18,"currency":"CHF","annual":false}}"#
        try Data(old.utf8).write(to: directory.appendingPathComponent("payments.json"))
        let journal = UsageJournal(directory: directory)
        expect(journal.payment(for: .kiro) == Payment(amount: 18, currency: "CHF", annual: false), "paiement existant")
        defaults.set("EUR", forKey: "preferredCurrency")
        let model = BudgetModel(journal: journal, plans: store, defaults: defaults)
        model.detectedPlan = { $0 == "kiro" ? "Kiro Pro" : nil }
        model.startEditing("claude")
        expect(model.draft.amount.isEmpty && model.draft.currency == "EUR" && !model.canSave,
               "nouveau paiement dans la devise choisie, sans montant prérempli")
        model.choose(base["claude"]!.offers.first { $0.id == "pro" }!, for: "claude")
        expect(model.draft.value == nil && model.draft.currency == "EUR",
               "offre en USD : montant laissé vide, devise inchangée")
        model.choose(base["claude"]!.offers.first { $0.id == "free" }!, for: "claude")
        expect(model.draft.value == 0 && model.draft.currency == "EUR",
               "offre gratuite : zéro prérempli dans la devise choisie")
        model.choose(base["claude"]!.offers.first { $0.id == "pro" }!, for: "claude")
        expect(model.draft.value == nil && model.draft.currency == "EUR",
               "passage d’une offre gratuite à une offre USD : zéro retiré")
        model.suggest(20, "USD")
        model.choose(base["claude"]!.offers.first { $0.id == "max" }!, for: "claude")
        expect(model.draft.value == 100 && model.draft.currency == "USD",
               "changement de forfait après suggestion catalogue : montant mis à jour")
        model.preferredCurrency = "USD"
        model.startEditing("kiro")
        expect(model.draft.plan == "Kiro Pro" && model.draft.amount == "18" && model.draft.currency == "CHF", "reprise")
        model.draft.due = now
        model.save()
        let saved = UsageJournal(directory: directory).payment(for: .kiro)
        expect(saved?.plan == "Kiro Pro" && saved?.publicPrice == 20 && saved?.publicCurrency == "USD" && saved?.due == now
               && saved?.detected == "Kiro Pro", "paiement enrichi relu")
        model.startEditing(BudgetModel.new)
        model.customName = "kiro"
        model.draft.amount = "3,5"
        expect(model.customKey == nil && !model.canSave, "nom déjà pris")
        model.customName = " Radio "
        expect(model.save() == "custom/Radio" && journal.payments["custom/Radio"]?.amount == 3.5, "abonnement libre")
        expect(model.keys.contains("custom/Radio"), "abonnement libre listé")
        model.remove("custom/Radio")
        expect(journal.payments["custom/Radio"] == nil && !model.keys.contains("custom/Radio"), "abonnement retiré")
        model.following = { ["sans-tarif"] }
        expect(model.keys.contains("sans-tarif"), "fournisseur suivi sans tarif proposé")
        journal.setPayment(Payment(amount: 10, currency: "USD", annual: false), forKey: "copilot")
        model.startEditing("copilot")
        expect(model.draft.amount == "10" && model.draft.currency == "USD", "paiement existant en USD inchangé")
        model.remove("copilot")
        model.startEditing("kiro")
        model.draft.amount = ""
        model.choose(kiro.offers.first { $0.id == "power" }!, for: "kiro")
        expect(model.draft.value == 200 && model.draft.currency == "USD", "le choix d’un forfait remplit un montant vide")
        model.draft.amount = "150"
        model.choose(kiro.offers.first { $0.id == "pro" }!, for: "kiro")
        expect(model.draft.value == 150, "un montant saisi n’est pas remplacé")

        var ending = Payment(amount: 1, currency: "EUR", annual: false)
        ending.offerEnd = now
        expect(!ending.isOfferOver(now: now), "dernier jour compris")
        expect(ending.isOfferOver(now: now.addingTimeInterval(2 * 86400)), "offre terminée")

        print(failures == 0 ? "Catalog : tous les tests passent" : "Catalog : \(failures) échec(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
