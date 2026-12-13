// Prévisions et rythme à dates fixes : heure UTC, aucun compte.

import Foundation

@main
enum ForecastTests {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ name: String, line: UInt = #line) {
        if !condition {
            failures += 1
            print("ÉCHEC ligne \(line) : \(name)")
        }
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    static func help(_ quota: Quota, now: Date, calendar: Calendar = .current) -> String {
        let analysis = Forecast.analyze(quota, now: now, calendar: calendar)
        return Forecast.help(analysis, message: Forecast.message(analysis.projection, now: now, calendar: calendar)?.text)
    }

    static func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    static let now = date("2027-03-10T12:00:00Z")  // mercredi

    static func week(_ used: Double, left: TimeInterval) -> Quota {
        Quota(id: "week", title: "Semaine", used: used, reset: now.addingTimeInterval(left), weekly: true,
              window: .duration(7 * 86400))
    }

    static func hours(_ used: Double, left: TimeInterval) -> Quota {
        Quota(id: "five", title: "5 heures", used: used, reset: now.addingTimeInterval(left), weekly: false,
              window: .duration(5 * 3600))
    }

    static func main() {
        L10n.override = .fr
        let day: TimeInterval = 86400

        // Fenêtres
        expect(Forecast.period(week(1, left: day), calendar: calendar)?.span == 7 * day, "durée explicite")
        let untitled = Quota(id: "w", title: "Semaine", used: 1, reset: now, weekly: true)
        expect(Forecast.period(untitled, calendar: calendar)?.span == 7 * day, "hebdomadaire sans durée : 7 jours")
        let month = Quota(id: "m", title: "Mois", used: 1, reset: date("2027-04-01T00:00:00Z"), weekly: false, window: .month)
        expect(Forecast.period(month, calendar: calendar)?.span == 31 * day, "mois calendaire de mars")
        expect(Forecast.period(Quota(id: "b", title: "Bonus", used: 1, reset: now, weekly: false), calendar: calendar) == nil,
               "sans durée : pas de fenêtre")
        expect(Forecast.period(Quota(id: "b", title: "x", used: 1, reset: nil, weekly: true), calendar: calendar) == nil,
               "sans renouvellement : pas de fenêtre")

        // Projection : 3 jours écoulés sur 7
        let fast = week(60, left: 4 * day)
        let projection = Forecast.analyze(fast, now: now, calendar: calendar).projection
        expect(projection.map { abs($0.secondsToLimit - 2 * day) < 1 && $0.atReset == 100 } == true, "limite dans deux jours")
        let warning = Forecast.message(Forecast.analyze(fast, now: now, calendar: calendar).projection, now: now, calendar: calendar)
        expect(warning?.warn == true && warning?.text == "Au rythme actuel : limite atteinte vendredi vers 12:00", "alerte datée")
        let calm = Forecast.message(Forecast.analyze(week(30, left: 4 * day), now: now, calendar: calendar).projection, now: now, calendar: calendar)
        expect(calm?.warn == false && calm?.text == "Au rythme actuel : ≈ 70 % au renouvellement", "fin de période")
        let today = Forecast.message(Forecast.analyze(hours(80, left: 3 * 3600), now: now, calendar: calendar).projection, now: now, calendar: calendar)
        expect(today?.text == "Au rythme actuel : limite atteinte vers 12:30", "alerte le jour même")
        let later = Quota(id: "m", title: "Mois", used: 20, reset: date("2027-04-01T00:00:00Z"), weekly: false, window: .month)
        let early = Forecast.message(Forecast.analyze(later, now: date("2027-03-04T00:00:00Z"), calendar: calendar).projection, now: date("2027-03-04T00:00:00Z"), calendar: calendar)
        expect(early?.text == "Au rythme actuel : limite atteinte le 16 mars", "alerte lointaine : quantième")

        expect(today?.compactWarning == "limite vers 12:30", "alerte compacte le jour même")
        expect(warning?.compactWarning == "limite vendredi vers 12:00", "alerte compacte sur plusieurs jours")
        expect(early?.compactWarning == "limite le 16 mars vers 00:00", "alerte compacte lointaine avec heure")
        expect(calm?.compactWarning == nil, "pas d’alerte compacte lorsque le quota suffit")

        // Trop tôt, vide, épuisé ou passé : rien
        expect(Forecast.analyze(hours(10, left: 5 * 3600 - 1200), now: now, calendar: calendar).projection == nil, "20 min de 5 heures")
        expect(Forecast.analyze(week(10, left: 7 * day - 3600), now: now, calendar: calendar).projection == nil, "1 h de la semaine")
        expect(Forecast.analyze(week(0, left: day), now: now, calendar: calendar).projection == nil, "rien consommé")
        expect(Forecast.analyze(week(100, left: day), now: now, calendar: calendar).projection == nil, "limite atteinte")
        expect(Forecast.analyze(week(40, left: -day), now: now, calendar: calendar).projection == nil, "renouvellement passé")
        expect(Forecast.used(week(40, left: -day), now: now) == 0, "renouvelé : 0 %")
        expect(Forecast.used(week(140, left: day), now: now) == 100, "plafond à 100 %")
        // Crédits qui expirent : signalés à 3 jours au plus, tant qu’il en reste.
        func bonus(_ used: Double, _ days: Int?) -> String? {
            Forecast.expiry(Quota(id: "bonus", title: "Bonus essai", used: used, reset: nil, weekly: false, expiresIn: days), now: now)
        }
        expect(bonus(25, 3) == "Bonus essai expire dans 3 j : 75 % encore utilisables", "expiration proche")
        expect(bonus(25, 0)?.contains("aujourd’hui") == true, "expiration du jour")
        expect(bonus(25, 4) == nil && bonus(100, 1) == nil && bonus(25, nil) == nil, "rien à signaler")
        // Échéance absolue : décomptée depuis le relevé, retirée une fois passée.
        func bonus(_ used: Double, expiresIn days: Int, readAt: Date, now: Date) -> String? {
            let value = Reading(plan: nil, limits: [Quota(id: "bonus", title: "Bonus essai", used: used, reset: nil,
                                                          weekly: false, expiresIn: days)]).dated(at: readAt)
            return Forecast.expiry(value.limits[0], now: now)
        }
        let read = date("2027-03-01T12:00:00Z")
        expect(bonus(25, expiresIn: 3, readAt: read, now: read) == "Bonus essai expire dans 3 j : 75 % encore utilisables",
               "échéance au relevé")
        expect(bonus(25, expiresIn: 3, readAt: read, now: read.addingTimeInterval(day + 60))?.contains("dans 2 j") == true,
               "un jour plus tard : dans 2 j")
        expect(bonus(25, expiresIn: 2, readAt: read, now: read.addingTimeInterval(1.5 * day))?.contains("aujourd’hui") == true,
               "moins d’un jour : aujourd’hui")
        expect(bonus(25, expiresIn: 2, readAt: read, now: read.addingTimeInterval(2 * day + 1)) == nil, "échéance passée : rien")
        expect(bonus(25, expiresIn: 2, readAt: read, now: read.addingTimeInterval(30 * day)) == nil, "vieux relevé : rien")
        expect(bonus(25, expiresIn: 0, readAt: read, now: read.addingTimeInterval(3600))?.contains("aujourd’hui") == true,
               "expire aujourd’hui : annoncé le jour même")
        // Compteur sans plafond : ni pourcentage, ni rythme, ni prévision.
        let counter = Quota.counter(id: "requetes", title: "7 jours", value: "127 requêtes", detail: "dont 20 aujourd’hui",
                                    reset: now.addingTimeInterval(0.5 * day))
        expect(counter.used == nil && counter.value == "127 requêtes" && Forecast.used(counter, now: now) == nil, "compteur")
        expect(Forecast.analyze(counter, now: now).projection == nil && Forecast.analyze(counter, now: now).paceMark == nil
                   && Forecast.analyze(counter, now: now).pace == nil && Forecast.analyze(counter, now: now).useItOrLoseIt == nil
                   && help(counter, now: now).isEmpty, "compteur ignoré par les prévisions")

        // Rythme et repère : 3,5 jours sur 7
        let half = week(65, left: 3.5 * day)
        expect(Forecast.analyze(half, now: now, calendar: calendar).paceMark == 0.5, "repère au milieu")
        expect(Forecast.analyze(half, now: now, calendar: calendar).pace == 15, "15 points d’avance")
        expect(help(half, now: now, calendar: calendar).hasPrefix("Rythme : +15 points"), "info-bulle")
        expect(Forecast.analyze(week(100, left: day), now: now, calendar: calendar).paceMark == nil, "pas de repère à 100 %")
        expect(Forecast.analyze(week(1, left: 7 * day - 600), now: now, calendar: calendar).paceMark == nil, "tout début de semaine")
        expect(Forecast.analyze(hours(5, left: 5 * 3600 - 900), now: now, calendar: calendar).pace == nil, "15 min de 5 heures")
        expect(Forecast.analyze(hours(5, left: 5 * 3600 - 900), now: now, calendar: calendar).paceMark != nil, "repère déjà là")

        let weekly = Quota(id: "seven_day", title: "Semaine", used: 65, reset: half.reset, weekly: true)
        expect(Forecast.analyze(weekly, now: now, calendar: calendar).paceMark == 0.5,
               "repère uniforme : 100 % à la fin de la fenêtre")
        let monthly = Quota(id: "month", title: "Forfait Kiro Pro · mois", used: 25, reset: nil, weekly: false)
        expect(monthly.compactLabel.title == "Mois" && monthly.compactLabel.badge == "Pro", "forfait et période")
        let group = Quota(id: "gemini.weekly", title: "Gemini · semaine", used: 25, reset: nil, weekly: true)
        expect(group.compactLabel.title == group.title, "groupe gardé par Bief")

        // À utiliser avant le renouvellement (règle unifiée d’Arbitrage)
        expect(Forecast.analyze(week(30, left: day / 2), now: now, calendar: calendar).useItOrLoseIt
               == "70 % restants · reset dans 12 h", "reste à utiliser")
        expect(Forecast.analyze(week(60, left: day / 2), now: now, calendar: calendar).useItOrLoseIt != nil, "part perdue ≥ 30 pts")
        expect(Forecast.analyze(week(80, left: day / 2), now: now, calendar: calendar).useItOrLoseIt == nil, "peu de perte prévue")
        expect(Forecast.analyze(week(30, left: 4 * day), now: now, calendar: calendar).useItOrLoseIt == nil, "pas avant la seconde moitié")
        expect(Forecast.analyze(hours(10, left: 3600), now: now, calendar: calendar).useItOrLoseIt != nil, "fenêtre 5 h proche du reset")
        expect(Forecast.analyze(hours(10, left: 4 * 3600), now: now, calendar: calendar).useItOrLoseIt == nil, "fenêtre 5 h calme")
        expect(Forecast.analyze(week(30, left: day / 2), now: now, calendar: calendar, arbitrage: false).useItOrLoseIt == nil, "désactivé")

        // Mois d’un fournisseur en UTC : même durée quel que soit le fuseau du Mac, changements d’heure compris.
        let utc = TimeZone(identifier: "UTC")
        let months: [(reset: String, days: Int)] = [("2027-03-01T00:00:00Z", 28), ("2027-04-01T00:00:00Z", 31),
                                                    ("2027-11-01T00:00:00Z", 31), ("2028-03-01T00:00:00Z", 29),
                                                    ("2027-01-01T00:00:00Z", 31), ("2027-03-14T00:00:00Z", 28)]
        for zone in ["UTC", "America/Los_Angeles", "Europe/Paris", "Pacific/Auckland", "Asia/Kolkata", "Pacific/Kiritimati",
                     "America/St_Johns"] {
            var local = Calendar(identifier: .gregorian)
            local.timeZone = TimeZone(identifier: zone)!
            for month in months {
                let quota = Quota(id: "m", title: "Mois", used: 1, reset: date(month.reset), weekly: false, window: .month,
                                  timeZone: utc)
                let span = Forecast.period(quota, calendar: local)?.span
                expect(span == Double(month.days) * day, "mois \(month.reset) vu depuis \(zone) : \(String(describing: span))")
            }
        }
        var losAngeles = Calendar(identifier: .gregorian)
        losAngeles.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        // Sans fuseau du fournisseur (une date sans heure lue sur le Mac), le mois se compte dans le fuseau du Mac.
        let localReset = losAngeles.date(from: DateComponents(year: 2027, month: 3, day: 1))!
        expect(Forecast.period(Quota(id: "m", title: "Mois", used: 1, reset: localReset, weekly: false, window: .month),
                               calendar: losAngeles)?.span == 28 * day, "mois lu dans le fuseau du Mac")
        let delayed = Quota(id: "m", title: "Mois", used: 14, reset: date("2027-03-01T00:00:00Z"), weekly: false, window: .month,
                            timeZone: utc)
        let halfway = date("2027-02-15T00:00:00Z")
        expect(Forecast.analyze(delayed, now: halfway, calendar: losAngeles).paceMark == 0.5, "repère du mois indépendant du fuseau")

        let instant = Date(timeIntervalSince1970: 1_900_000_000)
        for (minutes, expected) in [(0, "réinit."), (45, "45 min"), (247, "4 h 07"), (3_180, "2 j 5 h"), (10_140, "7 j")] {
            expect(Forecast.countdown(to: instant.addingTimeInterval(Double(minutes * 60)), now: instant) == expected,
                   "renouvellement compact : \(expected)")
        }

        print(failures == 0 ? "Forecast : tous les tests passent" : "Forecast : \(failures) échec(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
