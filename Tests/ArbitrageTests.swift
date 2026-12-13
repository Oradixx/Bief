// Arbitrage : quota qui va se perdre, abonnement inutilisé, équivalent API. Dates fixes, aucun compte.

import Foundation

@main
enum ArbitrageTests {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ name: String, line: UInt = #line) {
        if !condition {
            failures += 1
            print("ÉCHEC ligne \(line) : \(name)")
        }
    }

    static func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    static let now = date("2027-03-10T12:00:00Z")
    static let day = 86400.0

    static func hours(_ used: Double, left: TimeInterval) -> Quota {
        Quota(id: "five", title: "5 heures", used: used, reset: now.addingTimeInterval(left), weekly: false,
              window: .duration(5 * 3600))
    }

    static func week(_ used: Double, left: TimeInterval) -> Quota {
        Quota(id: "week", title: "Semaine", used: used, reset: now.addingTimeInterval(left), weekly: true,
              window: .duration(7 * day))
    }

    static func sample(_ daysAgo: Double, _ used: Double, reset: Double = 1) -> UsageJournal.Sample {
        UsageJournal.Sample(provider: "claude", quota: "week", date: now.addingTimeInterval(-daysAgo * day), used: used,
                            reset: now.addingTimeInterval(reset * day), weekly: true)
    }

    static func main() {
        for language in [ResolvedLanguage.fr, .en] {
            L10n.override = language
            let fr = language == .fr

            // Quota qui va se perdre : 5 h, il reste 2 h, 10 % utilisés (3 h écoulées) → ≈ 83 % perdus.
            let soon = Arbitrage.useSoon(hours(10, left: 2 * 3600), now: now)
            expect(soon?.remaining == 90 && soon?.lost == 83, "5 h peu utilisées")
            expect(soon?.text(now: now) == (fr ? "90 % restants · reset dans 2 h" : "90% left · resets in 2 h"), "texte 5 h")
            expect(soon?.help.contains(fr ? "83 %" : "83%") == true, "info-bulle")
            // Rythme suffisant : tout sera consommé, rien à signaler.
            expect(Arbitrage.useSoon(hours(60, left: 2 * 3600), now: now) == nil, "rythme qui suffit")
            // Trop tôt dans la fenêtre : pas d’indice.
            expect(Arbitrage.useSoon(hours(10, left: 4 * 3600), now: now) == nil, "reset encore loin")
            expect(Arbitrage.useSoon(hours(100, left: 3600), now: now) == nil, "épuisé")
            // Semaine : 30 % utilisés, un demi-jour restant.
            expect(Arbitrage.useSoon(week(30, left: day / 2), now: now)?.remaining == 70, "semaine entamée")
            expect(Arbitrage.useSoon(week(30, left: 4 * day), now: now) == nil, "semaine : reset à plus de la moitié")
            // Fenêtre passée : repart de 0 %, mais plus de renouvellement à venir.
            expect(Arbitrage.useSoon(hours(10, left: -60), now: now) == nil, "fenêtre échue")
            // Compteur sans pourcentage ou sans date de renouvellement.
            expect(Arbitrage.useSoon(Quota.counter(id: "c", title: "C", value: "12"), now: now) == nil, "compteur")
            // Sans usage du tout (0 %) à l’approche du reset.
            expect(Arbitrage.useSoon(hours(0, left: 3600), now: now)?.lost == 100, "0 % à une heure du reset")
            // Intégration à Forecast.analyze : actif par défaut, désactivable explicitement.
            expect(Forecast.analyze(hours(10, left: 2 * 3600), now: now, arbitrage: false).useItOrLoseIt == nil, "désactivé : rien pour 5 h")
            expect(Forecast.analyze(hours(10, left: 2 * 3600), now: now).useItOrLoseIt
                   == (fr ? "90 % restants · reset dans 2 h" : "90% left · resets in 2 h"), "actif par défaut : indice 5 h")
            expect(Forecast.analyze(week(30, left: day / 2), now: now).useItHelp != nil, "aide présente")

            // Abonnement inutilisé.
            expect(Arbitrage.idle([], now: now) == nil, "aucun relevé")
            expect(Arbitrage.idle([sample(1, 0), sample(0, 0)], now: now) == nil, "historique trop court")
            let idle = Arbitrage.idle([sample(6, 0), sample(4, 0), sample(0.1, 0)], now: now)
            expect(idle?.days == 6, "aucune hausse depuis 6 j")
            expect(idle?.text == (fr ? "Aucune utilisation depuis au moins 6 j" : "No usage for at least 6 d"), "texte inutilisé")
            expect(Arbitrage.idle([sample(6, 10), sample(4, 10), sample(0.1, 10)], now: now)?.days == 6, "premier relevé entamé, stable")
            expect(Arbitrage.idle([sample(6, 0), sample(4, 20), sample(0.1, 20)], now: now)?.days == 4, "hausse il y a 4 j")
            expect(Arbitrage.idle([sample(6, 0), sample(4, 20), sample(1, 25)], now: now) == nil, "hausse récente")
            expect(Arbitrage.idle([sample(6, 40, reset: -2), sample(4, 5, reset: 3)], now: now)?.days == 4,
                   "nouvelle fenêtre entamée = usage")

            // Équivalent API.
            let payment = UsageJournal.Payment(amount: 20, currency: "USD", annual: false)
            let shares = ModelShares(days: 30, list: [], claudeCost: 65)
            let equivalent = Arbitrage.equivalent(shares, payment: payment)
            expect(equivalent?.api == 65 && equivalent?.ratio == 3.25, "équivalent et rapport")
            expect(equivalent?.text == (fr ? "≈ 65 $ d’équivalent API (30 j, estimation)" : "≈ $65 API equivalent (30 d, estimate)"), "texte équivalent")
            expect(Arbitrage.Equivalent.help("2026-11-03").contains("2026-11-03"), "date des tarifs")
            let yearly = UsageJournal.Payment(amount: 240, currency: "USD", annual: true)
            expect(Arbitrage.equivalent(shares, payment: yearly)?.paid == 20, "abonnement annuel ramené au mois")
            expect(Arbitrage.equivalent(shares, payment: UsageJournal.Payment(amount: 20, currency: "EUR", annual: false))?.ratio == nil,
                   "autre devise : pas de rapport")
            expect(Arbitrage.equivalent(nil, payment: payment) == nil, "pas de répartition")
            expect(Arbitrage.equivalent(shares, payment: nil) == nil, "pas de paiement")
            expect(Arbitrage.equivalent(shares, payment: UsageJournal.Payment(amount: 0, currency: "USD", annual: false)) == nil, "gratuit")
            expect(Arbitrage.equivalent(ModelShares(days: 7, list: [], claudeCost: 65), payment: payment) == nil, "autre période")
            expect(Arbitrage.equivalent(ModelShares(days: 30, list: [], claudeCost: 0), payment: payment) == nil, "aucun coût")
            expect(Arbitrage.equivalent(ModelShares(days: 30, list: [], claudeCost: 65, unpriced: ["claude/x"]), payment: payment) == nil,
                   "modèle sans prix : total faux")
            expect(Arbitrage.equivalent(ModelShares(days: 30, list: [], claudeCost: 65, unpriced: ["codex/x"],
                                                    otherApiCost: 25), payment: payment)?.api == 65,
                   "l’équivalent Claude est indépendant des autres fournisseurs")
            expect(Arbitrage.equivalent(ModelShares(days: 30, list: [], claudeCost: 65, sourceIssues: ["Claude Code": [.unreadable]]),
                                        payment: payment) == nil, "journaux illisibles")
        }
        L10n.override = nil
        if failures == 0 { print("OK · arbitrage") } else { exit(1) }
    }
}
