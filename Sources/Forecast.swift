// Prévisions et rythme d’un quota, d’après le seul relevé courant : on compare l’usage à la part de la fenêtre déjà
// écoulée. Les fonctions reçoivent la date et le calendrier, pour des essais à dates fixes.

import SwiftUI

/// Extrapolation linéaire depuis le début de la fenêtre.
struct Projection: Equatable {
    let used: Double
    let rate: Double  // points par seconde
    let left: TimeInterval  // jusqu’au renouvellement

    var atReset: Double { min(100, used + rate * left) }
    var secondsToLimit: TimeInterval { (100 - used) / rate }
}

enum Forecast {
    /// Fin et durée de la fenêtre ; `nil` sans date de renouvellement ou sans durée connue.
    static func period(_ quota: Quota, calendar: Calendar = .current) -> (end: Date, span: TimeInterval)? {
        guard let end = quota.reset else { return nil }
        let span: TimeInterval
        switch quota.window {
        case .duration(let seconds): span = seconds
        case .month:
            // Le mois se compte dans le fuseau du fournisseur, non dans celui du Mac.
            var provider = calendar
            if let zone = quota.timeZone { provider.timeZone = zone }
            guard let start = provider.date(byAdding: .month, value: -1, to: end) else { return nil }
            span = end.timeIntervalSince(start)
        case nil:
            guard quota.weekly else { return nil }
            span = 7 * 86400
        }
        return span > 0 ? (end, span) : nil
    }

    /// Une fenêtre dont le renouvellement est passé repart de 0 %, même si le relevé est plus ancien.
    /// `nil` : compteur sans pourcentage.
    static func used(_ quota: Quota, now: Date) -> Double? {
        guard let used = quota.used else { return nil }
        if let reset = quota.reset, reset <= now { return 0 }
        return used.isFinite ? min(100, max(0, used)) : 0
    }

    private static func elapsed(_ quota: Quota, now: Date, calendar: Calendar)
        -> (elapsed: TimeInterval, left: TimeInterval, span: TimeInterval)? {
        guard let period = period(quota, calendar: calendar), period.end > now else { return nil }
        let left = period.end.timeIntervalSince(now)
        return (period.span - min(left, period.span), left, period.span)
    }

    /// Trop tôt, la droite ne dit rien : 30 min pour 5 heures, 12 h pour une semaine, 2 jours au-delà.
    private static func minimumElapsed(_ span: TimeInterval) -> TimeInterval {
        if span <= 86400 { return max(900, span / 10) }
        return span <= 8 * 86400 ? 43200 : 2 * 86400
    }

    static func projection(_ quota: Quota, now: Date, calendar: Calendar = .current) -> Projection? {
        guard let time = elapsed(quota, now: now, calendar: calendar), time.elapsed >= minimumElapsed(time.span),
              let used = quota.used, used > 0, used < 100 else { return nil }
        return Projection(used: used, rate: used / time.elapsed, left: time.left)
    }

    /// Phrase « à ce rythme » ; `warn` quand la limite tombera avant le renouvellement.
    static func message(_ quota: Quota, now: Date, calendar: Calendar = .current) -> (text: String, warn: Bool)? {
        guard let projection = projection(quota, now: now, calendar: calendar) else { return nil }
        guard projection.secondsToLimit < projection.left else {
            return ("Au rythme actuel : ≈ \(Int(projection.atReset.rounded())) % au renouvellement", false)
        }
        let hit = now.addingTimeInterval(projection.secondsToLimit)
        let format = calendar.isDate(hit, inSameDayAs: now) ? "'vers' HH:mm"
            : hit.timeIntervalSince(now) < 6 * 86400 ? "EEEE 'vers' HH:mm" : "'le' d MMMM"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return ("Au rythme actuel : limite atteinte " + formatter.string(from: hit), true)
    }

    /// Où en serait un usage régulier à cet instant, de 0 à 1 : le repère dessiné sur la barre.
    static func paceMark(_ quota: Quota, now: Date, calendar: Calendar = .current) -> Double? {
        guard let used = quota.used, used < 100, let time = elapsed(quota, now: now, calendar: calendar),
              time.elapsed > max(60, time.span / 100) else { return nil }
        return time.elapsed / time.span
    }

    /// Écart en points avec cet usage régulier ; positif : en avance, donc trop vite. Rien au tout début d’une fenêtre
    /// courte, qui s’ouvre au premier message.
    static func pace(_ quota: Quota, now: Date, calendar: Calendar = .current) -> Double? {
        guard let used = quota.used, let mark = paceMark(quota, now: now, calendar: calendar),
              let time = elapsed(quota, now: now, calendar: calendar),
              time.span > 86400 || time.elapsed >= min(1800, time.span / 10) else { return nil }
        return used - 100 * mark
    }

    /// Fenêtre de plus d’un jour qui repart à zéro dans moins de 24 h avec plus de la moitié inutilisée.
    static func useItOrLoseIt(_ quota: Quota, now: Date, calendar: Calendar = .current) -> String? {
        guard let used = used(quota, now: now), used < 50,
              let period = period(quota, calendar: calendar), period.span > 86400, period.end > now,
              period.end.timeIntervalSince(now) < 86400 else { return nil }
        return "Repart à zéro dans moins de 24 h : \(Int((100 - used).rounded())) % encore utilisables"
    }

    /// Crédits encore utilisables qui expirent dans 3 jours au plus ; plus rien une fois l’échéance passée.
    static func expiry(_ quota: Quota, now: Date) -> String? {
        let days: Int
        if let expires = quota.expires {
            guard expires > now else { return nil }
            let left = expires.timeIntervalSince(now)
            days = left < 86400 ? 0 : Int((left / 86400).rounded(.up))
        } else if let relative = quota.expiresIn {
            days = relative  // sans date du relevé : tel qu’annoncé
        } else {
            return nil
        }
        guard days <= 3, let used = used(quota, now: now), used < 100 else { return nil }
        let when = days <= 0 ? "aujourd’hui" : "dans \(days) j"
        return "\(quota.title) expire \(when) : \(Int((100 - used).rounded())) % encore utilisables"
    }

    /// Texte de l’info-bulle d’un quota.
    static func help(_ quota: Quota, now: Date, calendar: Calendar = .current) -> String {
        var lines: [String] = []
        if let pace = pace(quota, now: now, calendar: calendar) {
            lines.append("Rythme : \(pace >= 0 ? "+" : "−")\(Int(abs(pace).rounded())) points par rapport à un usage régulier")
        }
        if paceMark(quota, now: now, calendar: calendar) != nil {
            lines.append("Trait : où en serait un usage régulier qui atteindrait 100 % au renouvellement")
        }
        if let message = message(quota, now: now, calendar: calendar) { lines.append(message.text) }
        return lines.joined(separator: "\n")
    }
}

/// Vert sous 50 %, orange jusqu’à 80 %, rouge au-delà.
func usageColor(_ used: Double) -> Color { used < 50 ? .green : used < 80 ? .orange : .red }

// Barre de consommation avec son repère de rythme. En dessous de 0,5 %, affiché « 0 % », aucun remplissage.
struct QuotaBar: View {
    let used: Double  // de 0 à 100
    var mark: Double? = nil  // de 0 à 1

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                if used >= 0.5 {
                    Capsule().fill(usageColor(used)).frame(width: max(6, proxy.size.width * min(used, 100) / 100))
                }
                if let mark {
                    RoundedRectangle(cornerRadius: 1).fill(Color.primary.opacity(0.75)).frame(width: 2, height: 10)
                        .offset(x: min(max(0, proxy.size.width * mark - 1), proxy.size.width - 2))
                }
            }
        }
        .frame(height: 6)
    }
}

struct QuotaRow: View {
    let quota: Quota

    var body: some View {
        let now = Date()
        let used = Forecast.used(quota, now: now)
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(quota.title)
                    Spacer()
                    if let value = quota.value {
                        Text(value).monospacedDigit()
                    } else if let used {
                        Text(used / 100, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    }
                }
                if let used {
                    QuotaBar(used: used, mark: Forecast.paceMark(quota, now: now))
                        .accessibilityElement()
                        .accessibilityLabel(quota.title)
                        .accessibilityValue("\(Int(used.rounded())) % consommés")
                }
                if let detail = quota.detail {
                    Text(detail).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let reset = quota.reset {
                    Text(reset <= now ? "Renouvelé depuis le relevé"
                         : "Renouvellement \(reset.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .help(Forecast.help(quota, now: now))
            if let message = Forecast.message(quota, now: now), message.warn {
                Label(message.text, systemImage: "exclamationmark.triangle")
                    .font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let expiry = Forecast.expiry(quota, now: now) {
                Label(expiry, systemImage: "exclamationmark.triangle")
                    .font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let hint = Forecast.useItOrLoseIt(quota, now: now) {
                Text(hint).font(.caption2).foregroundStyle(.blue).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
