// Tests synthétiques, sans XCTest. À compiler depuis la racine du dépôt :
// Voir Tests/check.sh.

import Foundation

@main
@MainActor
enum HistoryBudgetTests {
    static let now = Date(timeIntervalSince1970: 2_000_000_000)
    static let day: TimeInterval = 86400
    static var failures = 0

    static func expect(_ condition: Bool, _ name: String, line: UInt = #line) {
        if !condition {
            failures += 1
            print("ÉCHEC ligne \(line) : \(name)")
        }
    }

    static func sample(_ used: Double, resetAgo: Double, hoursBefore: Double = 1, jitter: Double = 0,
                       weekly: Bool = true) -> UsageJournal.Sample {
        let reset = now.addingTimeInterval(-resetAgo * day + jitter)
        return .init(provider: "claude", quota: "week", date: reset.addingTimeInterval(-hoursBefore * 3600),
                     used: used, reset: reset, weekly: weekly)
    }

    static func reading(_ used: Double, reset: Date?, weekly: Bool = true) -> Reading {
        Reading(plan: nil, limits: [Quota(id: "week", title: "Semaine", used: used, reset: reset, weekly: weekly)])
    }

    static func main() throws {
        typealias Peak = UsageJournal.Peak
        let peak = { UsageJournal.weeklyPeak($0, now: now) }

        let short = Quota(id: "short", title: "5 heures", used: 40, reset: nil, weekly: false)
        let weekly = Quota(id: "week", title: "Semaine", used: 20, reset: nil, weekly: true)
        let model = Quota(id: "model", title: "Semaine · modèle", used: 10, reset: nil, weekly: true)
        expect(TrendDisclosure.anchor(in: [short, weekly, model]) == weekly, "tendance sous le quota hebdomadaire principal")
        expect(TrendDisclosure.anchor(in: [short]) == nil, "tendance en fin de carte sans quota hebdomadaire")

        expect(peak([]) == Peak(percent: nil, covered: 0), "aucun relevé")
        expect(peak([sample(40, resetAgo: 1), sample(50, resetAgo: 8)]) == Peak(percent: nil, covered: 2),
               "deux semaines ne suffisent pas")
        let three = [sample(40, resetAgo: 1), sample(70, resetAgo: 8), sample(20, resetAgo: 15)]
        expect(peak(three) == Peak(percent: 70, covered: 3), "pic sur trois semaines")
        expect(peak(three + [sample(90, resetAgo: 22, hoursBefore: 48)]) == Peak(percent: 90, covered: 3),
               "une semaine non couverte compte dans le pic")
        expect(peak(three + [sample(100, resetAgo: 22, hoursBefore: 48)]) == Peak(percent: 100, covered: 4),
               "100 % couvre la semaine")
        expect(peak(three + [sample(99, resetAgo: 29), sample(99, resetAgo: -2, hoursBefore: 72),
                             sample(99, resetAgo: 1, weekly: false), sample(99, resetAgo: 8, hoursBefore: 200)])
               == Peak(percent: 70, covered: 3), "hors fenêtre, semaine en cours et quota non hebdomadaire exclus")
        expect(peak([sample(10, resetAgo: 1), sample(30, resetAgo: 1, jitter: 3), sample(20, resetAgo: 8)]).covered == 2,
               "variation de quelques secondes : une seule semaine")

        let history = UsageJournal.weekPeaks(three + [sample(55, resetAgo: -2, hoursBefore: 72),
                                                      sample(80, resetAgo: 1, hoursBefore: 30, jitter: 3),
                                                      sample(99, resetAgo: 1, weekly: false)], now: now)
        expect(history.map(\.peak) == [55, 80, 70, 20], "une ligne par semaine, la plus récente d’abord")
        expect(history.map(\.current) == [true, false, false, false], "semaine en cours distinguée")
        expect(history.map(\.covered) == [false, true, true, true], "couverture par semaine")
        let lastReset = now.addingTimeInterval(-day)
        expect(UsageJournal.weekCurve(three + [sample(10, resetAgo: 1, hoursBefore: 50, jitter: 3)], reset: lastReset)
               .map(\.used) == [10, 40], "courbe d’une semaine, dans l’ordre")
        expect(UsageJournal.weekCurve(three, reset: lastReset.addingTimeInterval(-7 * day)).map(\.used) == [70],
               "semaine précédente")

        // Renouvellement décalé de plus d’une heure : la semaine précédente reste trouvée, décalée de l’écart réel.
        let offsets: [Double] = [0, 600, 3 * 3600, -3 * 3600, 20 * 3600]
        for offset in offsets {
            let moved = [sample(55, resetAgo: -3, hoursBefore: 72), sample(40, resetAgo: 4, hoursBefore: 30, jitter: offset),
                         sample(70, resetAgo: 11, hoursBefore: 30, jitter: offset)]
            let peaks = UsageJournal.weekPeaks(moved, now: now)
            let comparison = UsageJournal.weekComparison(moved, weeks: peaks)
            expect(comparison?.current.map(\.used) == [55], "semaine en cours (décalage \(offset) s)")
            expect(comparison?.previous.map(\.used) == [40], "semaine précédente retrouvée (décalage \(offset) s)")
            expect(comparison?.shift == 7 * day - offset, "décalage de la courbe : l’écart réel (\(offset) s)")
        }
        // Renouvellement décalé en cours de semaine : deux entrées « en cours », la précédente est la suivante close.
        let shifted = [sample(55, resetAgo: -3, hoursBefore: 72), sample(57, resetAgo: -3, hoursBefore: 30, jitter: 2 * 3600),
                       sample(40, resetAgo: 4, hoursBefore: 30)]
        let shiftedPeaks = UsageJournal.weekPeaks(shifted, now: now)
        let midWeek = UsageJournal.weekComparison(shifted, weeks: shiftedPeaks)
        expect(shiftedPeaks.filter(\.current).count == 2, "deux entrées en cours après un décalage")
        expect(midWeek?.previous.map(\.used) == [40] && midWeek?.shift == 7 * day + 2 * 3600, "décalage en cours de semaine")
        let gap = [sample(55, resetAgo: -3, hoursBefore: 72), sample(70, resetAgo: 11, hoursBefore: 30)]
        let sparse = UsageJournal.weekComparison(gap, weeks: UsageJournal.weekPeaks(gap, now: now))
        expect(sparse?.previous.isEmpty == true && sparse?.shift == 7 * day, "semaine sans relevé : pas de précédente")
        expect(UsageJournal.weekComparison([], weeks: []) == nil, "aucune semaine")

        let recent = sample(45, resetAgo: 0, weekly: false)
        let older = sample(25, resetAgo: 0, hoursBefore: 2, weekly: false)
        let stale = sample(90, resetAgo: 8, weekly: false)
        let future = sample(55, resetAgo: -1, weekly: false)
        let visible = UsageJournal.recentSamples([stale, recent, future], now: now)
        expect(visible == [recent], "seuls les points dans la fenêtre du graphique sont visibles")
        expect(!UsageJournal.hasTrend([]), "aucun graphique sans relevé")
        expect(!UsageJournal.hasTrend(visible), "un relevé récent reste un texte")
        expect(!UsageJournal.hasTrend([recent, recent]), "deux points à la même date ne font pas une courbe")
        expect(UsageJournal.hasTrend([older, recent]), "deux dates distinctes font une courbe")

        typealias Payment = UsageJournal.Payment
        expect(Payment.amount(from: "12,50") == 12.5, "virgule")
        expect(Payment.amount(from: " 1 200 ") == 1200, "espaces")
        expect(Payment.amount(from: "0") == 0, "gratuit")
        for invalid in ["", "-3", "abc", "1.234", "1e3", "nan"] {
            expect(Payment.amount(from: invalid) == nil, "refus de « \(invalid) »")
        }
        expect(Payment(amount: 120, currency: "EUR", annual: true).monthly == 10, "annuel ramené au mois")

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bief-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("usage-history.json")

        let journal = UsageJournal(directory: directory)
        expect(journal.samples.isEmpty && journal.payments.isEmpty, "rien de prérempli")
        let start = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
        let reset = start.addingTimeInterval(3 * day)
        journal.record(reading(30, reset: reset), for: .claude, at: start)
        func weeks(at date: Date) -> [UsageJournal.WeekPeak] {
            journal.weeks(for: "claude", quota: "week", recent: journal.samples, now: date)
        }
        expect(weeks(at: start).map(\.peak) == [30], "premier pic en cache")
        journal.record(reading(40, reset: reset), for: .claude, at: start)
        expect(weeks(at: start).map(\.peak) == [40], "un relevé à la même date invalide le cache")
        expect(weeks(at: reset).map(\.current) == [false], "le renouvellement ferme la semaine en cache")
        journal.record(reading(50, reset: reset.addingTimeInterval(2)), for: .claude, at: start.addingTimeInterval(60))
        journal.record(reading(45, reset: reset), for: .claude, at: start.addingTimeInterval(120))
        expect(journal.samples.map(\.used) == [50], "un point par heure, au maximum")
        expect(UsageJournal(directory: directory).samples.map(\.used) == [30], "écritures espacées")
        journal.flush()
        expect(UsageJournal(directory: directory).samples == journal.samples, "aller-retour disque")
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        expect(permissions == 0o600, "fichier en 0600")
        let text = try String(contentsOf: file, encoding: .utf8)
        expect(!text.contains("Semaine"), "libellés non écrits")

        journal.record(Reading(plan: nil, limits: [
            Quota(id: "bad", title: "x", used: .nan, reset: nil, weekly: false),
            Quota(id: "over", title: "x", used: 140, reset: nil, weekly: false),
        ]), for: .codex, at: start)
        expect(journal.series(for: .codex).map(\.quota) == ["over"], "valeur non finie ignorée")
        expect(journal.series(for: .codex).first?.samples.first?.used == 100, "plafond à 100")

        journal.record(reading(10, reset: nil), for: .claude, at: start.addingTimeInterval(8 * day))
        expect(journal.series(for: .codex).isEmpty, "quota court purgé après 7 jours")
        expect(journal.series(for: .claude).first?.samples.count == 2, "hebdomadaire conservé")
        journal.record(reading(10, reset: nil), for: .claude, at: start.addingTimeInterval(55 * day))
        expect(journal.samples.count == 3, "hebdomadaire conservé 8 semaines")
        journal.record(reading(10, reset: nil), for: .claude, at: start.addingTimeInterval(120 * day))
        expect(journal.samples.count == 1, "hebdomadaire purgé après 8 semaines")

        // Dix séries hebdomadaires pleines sur 8 semaines tiennent sous la limite globale.
        let full = directory.appendingPathComponent("plein", isDirectory: true)
        try FileManager.default.createDirectory(at: full, withIntermediateDirectories: true)
        let stored = (0..<10).flatMap { series in
            (0..<(55 * 24)).map { hour in
                UsageJournal.Sample(provider: "claude", quota: "serie\(series)",
                                    date: start.addingTimeInterval(Double(hour) * 3600), used: 10, reset: nil, weekly: true)
            }
        }
        try JSONEncoder().encode(stored).write(to: full.appendingPathComponent("usage-history.json"))
        let large = UsageJournal(directory: full)
        large.record(reading(10, reset: nil), for: .codex, at: start.addingTimeInterval(55 * day))
        expect(large.samples.count == stored.count + 1, "aucune semaine rognée par la limite de taille")

        journal.setPayment(Payment(amount: 18, currency: "CHF", annual: false), for: .kiro)
        expect(UsageJournal(directory: directory).payment(for: .kiro)?.currency == "CHF", "paiement relu")
        journal.setPayment(nil, for: .kiro)
        expect(UsageJournal(directory: directory).payment(for: .kiro) == nil, "paiement effacé")

        let multiJournal = UsageJournal(directory: directory.appendingPathComponent("multi-pics", isDirectory: true))
        for ago in [1.0, 8.0, 15.0] {
            let r = now.addingTimeInterval(-ago * day)
            let sampleDate = r.addingTimeInterval(-3600)
            multiJournal.record(reading(35 + ago, reset: r), for: .claude, at: sampleDate)
            multiJournal.record(reading(20 + ago, reset: r), for: .codex, at: sampleDate)
        }
        let multiPeaks = multiJournal.subscriptionPeaks(for: ["claude", "codex"], now: now)
        expect(multiPeaks["claude"] == Peak(percent: 50, covered: 3)
               && multiPeaks["codex"] == Peak(percent: 35, covered: 3),
               "pics hebdomadaires calculés pour tout fournisseur payant (Claude et Codex)")

        try Data("pas du JSON".utf8).write(to: file)
        expect(UsageJournal(directory: directory).samples.isEmpty, "fichier corrompu : journal vide")
        expect(FileManager.default.fileExists(atPath: file.appendingPathExtension("unreadable").path),
               "fichier corrompu mis de côté")

        print(failures == 0 ? "HistoryBudget : tous les tests passent" : "HistoryBudget : \(failures) échec(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
