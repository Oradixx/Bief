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

    /// Trop tôt, la droite ne dit rien : 30 min pour 5 heures, 12 h pour une semaine, 2 jours au-delà.
    private static func minimumElapsed(_ span: TimeInterval) -> TimeInterval {
        if span <= 86400 { return max(900, span / 10) }
        return span <= 8 * 86400 ? 43200 : 2 * 86400
    }

    struct Analysis {
        let used: Double?
        var projection: Projection?
        var paceMark: Double?
        var pace: Double?
        var useItOrLoseIt: String?
        var useItHelp: String?
    }

    /// `arbitrage` : l’indice « quota qui va se perdre » d’`Arbitrage` remplace l’ancien « repart à zéro ».
    static func analyze(_ quota: Quota, now: Date, calendar: Calendar = .current, arbitrage: Bool = false) -> Analysis {
        var analysis = Analysis(used: used(quota, now: now))
        guard let period = period(quota, calendar: calendar), period.end > now, let used = quota.used else {
            return analysis
        }
        let left = period.end.timeIntervalSince(now)
        let elapsed = period.span - min(left, period.span)
        if elapsed >= minimumElapsed(period.span), used > 0, used < 100 {
            analysis.projection = Projection(used: used, rate: used / elapsed, left: left)
        }
        if used < 100, elapsed > max(60, period.span / 100) {
            let mark = elapsed / period.span
            analysis.paceMark = mark
            if period.span > 86400 || elapsed >= min(1800, period.span / 10) {
                analysis.pace = used - 100 * mark
            }
        }
        if arbitrage {
            if let soon = Arbitrage.useSoon(quota, now: now, calendar: calendar) {
                analysis.useItOrLoseIt = soon.text(now: now)
                analysis.useItHelp = soon.help
            }
        } else if let used = analysis.used, used < 50, period.span > 86400, left < 86400 {
            let left = L10n.percent(Int((100 - used).rounded()))
            analysis.useItOrLoseIt = L10n.tr("Repart à zéro dans moins de 24 h : \(left) encore utilisables",
                                             en: "Resets in under 24 h: \(left) still usable")
        }
        return analysis
    }

    private static var time: Date.FormatString {
        L10n.isFrench
            ? "vers \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
            : "around \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
    }
    private static var weekday: Date.FormatString {
        L10n.isFrench
            ? "\(weekday: .wide) vers \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
            : "\(weekday: .wide) around \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
    }
    private static var monthDay: Date.FormatString {
        L10n.isFrench ? "le \(day: .defaultDigits) \(month: .wide)" : "\(month: .wide) \(day: .defaultDigits)"
    }

    struct Message {
        let text: String
        var compactWarning: String? = nil
        var warn: Bool { compactWarning != nil }
    }

    /// Phrase « à ce rythme » ; avertissement quand la limite tombera avant le renouvellement.
    static func message(_ projection: Projection?, now: Date, calendar: Calendar = .current) -> Message? {
        guard let projection else { return nil }
        guard projection.secondsToLimit < projection.left else {
            let atReset = L10n.percent(Int(projection.atReset.rounded()))
            return Message(text: L10n.tr("Au rythme actuel : ≈ \(atReset) au renouvellement",
                                         en: "At the current pace: ≈ \(atReset) at reset"))
        }
        let hit = now.addingTimeInterval(projection.secondsToLimit)
        let distant = hit.timeIntervalSince(now) >= 6 * 86400
        let format = calendar.isDate(hit, inSameDayAs: now) ? time : distant ? monthDay : weekday
        func formatted(_ format: Date.FormatString) -> String {
            hit.formatted(Date.VerbatimFormatStyle(format: format, locale: Values.locale,
                                                  timeZone: calendar.timeZone, calendar: calendar))
        }
        let when = formatted(format)
        let compact = distant ? when + " " + formatted(time) : when
        return Message(text: L10n.tr("Au rythme actuel : limite atteinte ", en: "At the current pace: limit reached ") + when,
                       compactWarning: L10n.tr("limite ", en: "limit ") + compact)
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
        let when = days <= 0 ? L10n.tr("aujourd’hui", en: "today") : L10n.tr("dans \(days) j", en: "in \(days) d")
        let left = L10n.percent(Int((100 - used).rounded()))
        return L10n.tr("\(quota.title) expire \(when) : \(left) encore utilisables",
                       en: "\(quota.title) expires \(when): \(left) still usable")
    }

    static func countdown(to reset: Date, now: Date) -> String {
        guard reset > now else { return L10n.tr("réinit.", en: "resets") }
        let minutes = Int(reset.timeIntervalSince(now) / 60)
        let hours = minutes / 60
        let days = hours / 24
        if hours == 0 { return "\(minutes) min" }
        if days == 0 {
            let rest = minutes % 60
            return rest == 0 ? "\(hours) h" : "\(hours) h \(String(format: "%02d", rest))"
        }
        let rest = hours % 24
        let d = L10n.tr("j", en: "d")
        return rest == 0 || days >= 7 ? "\(days) \(d)" : "\(days) \(d) \(rest) h"
    }

    /// Texte de l’info-bulle d’un quota.
    static func help(_ analysis: Analysis, message: String?) -> String {
        var lines: [String] = []
        if let pace = analysis.pace {
            let points = "\(pace >= 0 ? "+" : "−")\(Int(abs(pace).rounded()))"
            lines.append(L10n.tr("Rythme : \(points) points par rapport à un usage régulier",
                                 en: "Pace: \(points) pts vs. steady usage"))
        }
        if analysis.paceMark != nil {
            lines.append(L10n.tr("Trait : où en serait un usage régulier qui atteindrait 100 % au renouvellement",
                                 en: "Mark: where steady usage reaching 100% at reset would be"))
        }
        if let message { lines.append(message) }
        if let hint = analysis.useItHelp { lines.append(hint) }
        return lines.joined(separator: "\n")
    }
}

/// Vert sous 50 %, orange jusqu’à 80 %, rouge au-delà.
func usageColor(_ used: Double) -> Color { used < 50 ? .green : used < 80 ? .orange : .red }

// Barre de consommation avec son repère de rythme. En dessous de 0,5 %, affiché « 0 % », aucun remplissage.
struct QuotaBar: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let used: Double  // de 0 à 100
    var mark: Double? = nil  // de 0 à 1
    var compact = false

    private var height: CGFloat { compact ? 10 : 6 }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(contrast == .increased ? 0.34 : 0.2))
                if used >= 0.5 {
                    let color = usageColor(used)
                    Group {
                        if compact {
                            Capsule().fill(color.gradient)
                        } else {
                            Capsule().fill(color)
                        }
                    }
                    .frame(width: max(6, proxy.size.width * min(used, 100) / 100))
                }
            }
            .frame(height: height)
            .overlay {
                if contrast == .increased {
                    Capsule().strokeBorder(Color.primary.opacity(0.35), lineWidth: 0.5)
                }
            }
            .overlay(alignment: .leading) {
                if let mark {
                    RoundedRectangle(cornerRadius: 1).fill(Color.primary.opacity(0.75)).frame(width: 2, height: 10)
                        .offset(x: min(max(0, proxy.size.width * mark - 1), proxy.size.width - 2))
                }
            }
        }
        .frame(height: height)
    }
}

extension Quota {
    var compactLabel: (title: String, badge: String?) {
        var label = title
        var badge: String?
        var shorten = false
        let planPrefix = ["Forfait ", "Plan "].first { label.hasPrefix($0) }
        if let planPrefix, let separator = label.range(of: " · ") {
            badge = String(label[..<separator.lowerBound].dropFirst(planPrefix.count)).replacingOccurrences(of: "Kiro ", with: "")
            label = String(label[separator.upperBound...])
            shorten = true
        }
        if let week = [" · 7 jours", " · 7 days"].first(where: { label.hasSuffix($0) }) {
            label.removeLast(week.count)
            badge = L10n.tr("7 jours", en: "7 days")
        }
        return (shorten ? label.prefix(1).uppercased() + label.dropFirst() : label, badge)
    }
}

struct QuotaRow: View {
    let quota: Quota
    var arbitrage = false
    var compact = false
    var showWarningIcon = true
    var compactTitle: String? = nil

    var body: some View {
        let now = Date()
        let analysis = Forecast.analyze(quota, now: now, arbitrage: arbitrage)
        let message = Forecast.message(analysis.projection, now: now)
        if compact {
            compactRow(analysis, message: message, now: now)
        } else {
            detailedRow(analysis, message: message, now: now)
        }
    }

    private func compactRow(_ analysis: Forecast.Analysis, message: Forecast.Message?, now: Date) -> some View {
        let expiry = Forecast.expiry(quota, now: now)
        let reset = resetText(now: now)
        let forecast = Forecast.help(analysis, message: message?.text)
        let help = [quota.title, quota.detail, reset, forecast, expiry, analysis.useItOrLoseIt]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        let valueDescription = quota.value ?? analysis.used.map { L10n.tr("\(Int($0.rounded())) % consommés", en: "\(Int($0.rounded()))% used") }
        let accessibleValue = [valueDescription, quota.detail, reset]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(compactTitle ?? quota.compactLabel.title).lineLimit(1)
                    .frame(minWidth: analysis.used == nil ? nil : 64,
                           idealWidth: analysis.used == nil ? nil : 78,
                           maxWidth: analysis.used == nil ? nil : 92, alignment: .leading)
                if let used = analysis.used {
                    QuotaBar(used: used, mark: analysis.paceMark, compact: true)
                        .frame(minWidth: 48, maxWidth: .infinity).accessibilityHidden(true)
                    if quota.value != nil, quota.reset == nil {
                        amount(used).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.8)
                            .fixedSize(horizontal: true, vertical: false).layoutPriority(1)
                            .frame(minWidth: 50, alignment: .trailing)
                    } else {
                        amount(used).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.8)
                            .foregroundStyle(quota.value == nil ? usageColor(used) : Color.primary)
                            .fixedSize(horizontal: true, vertical: false).layoutPriority(1)
                            .frame(minWidth: 36, alignment: .trailing)
                        Text(quota.reset.map { Forecast.countdown(to: $0, now: now) } ?? "")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false).layoutPriority(1)
                            .frame(minWidth: 44, alignment: .trailing)
                    }
                } else {
                    Spacer(minLength: 6)
                    amount(nil).fontWeight(.semibold).lineLimit(1).fixedSize()
                }
            }
            .font(.callout)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(quota.title)
            .accessibilityValue(accessibleValue)
            .accessibilityHint(forecast)
            if let warning = message?.compactWarning {
                warningText(warning)
            }
            if let hint = analysis.useItOrLoseIt {
                Text(hint).font(.caption2).foregroundStyle(.blue).fixedSize(horizontal: false, vertical: true)
            }
            if let expiry { warningText(expiry) }
        }
        .contentShape(Rectangle())
        .help(help)
    }

    private func warningText(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if showWarningIcon { Image(systemName: "exclamationmark.triangle").accessibilityHidden(true) }
            Text(message).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption2).foregroundStyle(.orange)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(showWarningIcon ? message : L10n.tr("Avertissement : \(message)", en: "Warning: \(message)"))
    }

    @ViewBuilder private func amount(_ used: Double?) -> some View {
        if let value = quota.value {
            Text(value).monospacedDigit()
        } else if let used {
            if compact {
                Text(L10n.percent(Int(used.rounded()))).monospacedDigit()
            } else {
                Text(L10n.percent(Int(used.rounded()))).monospacedDigit()
            }
        }
    }

    private func resetText(now: Date) -> String? {
        quota.reset.map { reset in
            let date = reset.formatted(.dateTime.day().month(.abbreviated).year().hour().minute().locale(Values.locale))
            return reset <= now ? L10n.tr("Renouvelé depuis le relevé", en: "Renewed since the reading")
                : L10n.tr("Renouvellement \(date)", en: "Renews \(date)")
        }
    }

    private func detailedRow(_ analysis: Forecast.Analysis, message: Forecast.Message?, now: Date) -> some View {
        let forecastHelp = Forecast.help(analysis, message: message?.text)
        return VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(quota.title)
                    Spacer()
                    amount(analysis.used)
                }
                if let used = analysis.used {
                    QuotaBar(used: used, mark: analysis.paceMark)
                        .accessibilityElement()
                        .accessibilityLabel(quota.title)
                        .accessibilityValue(L10n.tr("\(Int(used.rounded())) % consommés", en: "\(Int(used.rounded()))% used"))
                        .accessibilityHint(forecastHelp)
                }
                if let detail = quota.detail {
                    Text(detail).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let text = resetText(now: now) {
                    Text(text)
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .help(forecastHelp)
            if let message, message.warn {
                warningText(message.text)
            }
            if let expiry = Forecast.expiry(quota, now: now) {
                warningText(expiry)
            }
            if let hint = analysis.useItOrLoseIt {
                Text(hint).font(.caption2).foregroundStyle(.blue).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
