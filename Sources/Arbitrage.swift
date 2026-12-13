// Arbitrage : quel abonnement utiliser maintenant, et est-il rentable ? Fonctions pures (dates et données passées en
// paramètres), sans accès au réseau. Les montants sont des estimations : jamais présentés comme une facture.

import Foundation

enum Arbitrage {
    static let settingKey = "showArbitrage"

    // MARK: Quota qui va se perdre

    struct UseSoon: Equatable {
        let remaining: Int  // points encore disponibles
        let lost: Int  // points perdus au renouvellement, au rythme actuel
        let reset: Date
        func text(now: Date) -> String {
            let left = Forecast.countdown(to: reset, now: now)
            return L10n.tr("\(L10n.percent(remaining)) restants · reset dans \(left)",
                           en: "\(L10n.percent(remaining)) left · resets in \(left)")
        }
        var help: String {
            L10n.tr("Au rythme actuel, ≈ \(L10n.percent(lost)) de ce quota seront perdus au renouvellement",
                    en: "At the current pace, ≈ \(L10n.percent(lost)) of this quota will be lost at reset")
        }
    }

    /// Part de la fenêtre restante au-dessous de laquelle on signale, et perte minimale (points).
    static let windowShare = 0.5
    static let minimumLoss = 30.0

    /// Un quota à fenêtre connue dont une part notable sera perdue au renouvellement, qui approche.
    static func useSoon(_ quota: Quota, now: Date, calendar: Calendar = .current) -> UseSoon? {
        guard let used = Forecast.used(quota, now: now), used < 100,
              let period = Forecast.period(quota, calendar: calendar), period.end > now else { return nil }
        let left = period.end.timeIntervalSince(now)
        guard left <= period.span * windowShare else { return nil }
        let elapsed = period.span - left
        let loss: Double
        if used > 0, elapsed > 0 {
            loss = 100 - min(100, used + used / elapsed * left)
        } else {
            loss = 100 - used
        }
        guard loss >= minimumLoss else { return nil }
        return UseSoon(remaining: Int((100 - used).rounded()), lost: Int(loss.rounded()), reset: period.end)
    }

    // MARK: Abonnement inutilisé

    struct Idle: Equatable {
        let days: Int
        var text: String {
            L10n.tr("Aucune utilisation depuis au moins \(days) j", en: "No usage for at least \(days) d")
        }
        var help: String {
            L10n.tr("D’après les relevés conservés sur ce Mac : aucun quota n’a augmenté depuis cette durée.",
                    en: "From the readings kept on this Mac: no quota has increased for this long.")
        }
    }

    /// Jours minimum de relevés couverts avant de conclure, et durée minimale d’inactivité signalée.
    static let minimumIdleDays = 3

    /// Un abonnement payant dont aucun quota n’a augmenté depuis `minimumIdleDays` au moins. La durée est bornée par la
    /// couverture de l’historique (« au moins N j »). `nil` : pas assez de relevés, ou usage récent.
    static func idle(_ samples: [UsageJournal.Sample], now: Date) -> Idle? {
        guard let first = samples.map(\.date).min() else { return nil }
        let coverage = now.timeIntervalSince(first)
        guard coverage >= Double(minimumIdleDays) * 86400 else { return nil }
        var lastActivity: Date?
        for series in Dictionary(grouping: samples, by: \.quota).values {
            let ordered = series.sorted { $0.date < $1.date }
            for (index, sample) in ordered.enumerated() where sample.used > 0 {
                let previous = index > 0 ? ordered[index - 1] : nil
                let sameWindow = previous.map { Self.sameWindow($0.reset, sample.reset) } ?? false
                // Une hausse dans la même fenêtre, une nouvelle fenêtre déjà entamée, ou le plus ancien relevé entamé.
                if previous == nil || !sameWindow || sample.used > previous!.used {
                    lastActivity = max(lastActivity ?? sample.date, sample.date)
                }
            }
        }
        let since = lastActivity ?? first
        let days = Int(now.timeIntervalSince(since) / 86400)
        guard days >= minimumIdleDays else { return nil }
        return Idle(days: days)
    }

    private static func sameWindow(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return abs(a.timeIntervalSince(b)) < 60
        default: return false
        }
    }

    // MARK: Rentabilité

    struct Equivalent: Equatable {
        let api: Double  // dollars
        let paid: Double  // par mois
        let currency: String
        /// Rapport équivalent / prix, seulement quand les deux sont en dollars (aucune conversion).
        var ratio: Double? { currency == "USD" && paid > 0 ? api / paid : nil }

        var text: String {
            L10n.tr("≈ \(ShareFormat.dollars(api)) d’équivalent API (30 j, estimation)",
                    en: "≈ \(ShareFormat.dollars(api)) API equivalent (30 d, estimate)")
        }
        static func help(_ date: String) -> String {
            L10n.tr("Estimation au prix public de l’API (\(date)) des journaux de Claude Code sur ce Mac, 30 derniers jours, "
                    + "lectures de cache comprises. Ni claude.ai, ni les autres machines : plutôt un plancher. "
                    + "Un abonnement ne facture pas ces montants.",
                    en: "Estimate at the public API price (\(date)) of Claude Code logs on this Mac, last 30 days, "
                    + "cache reads included. Not claude.ai nor other machines: more of a floor. "
                    + "A subscription does not bill these amounts.")
        }
    }

    /// Équivalent API de Claude sur 30 jours face au paiement ; `nil` quand les données manquent ou sont incertaines :
    /// pas de paiement ou gratuit, période autre que 30 jours, journaux illisibles, modèle sans prix, aucun coût.
    static func equivalent(_ shares: ModelShares?, payment: UsageJournal.Payment?) -> Equivalent? {
        guard let shares, shares.days == 30, let payment, payment.monthly > 0,
              !shares.unpriced.contains(where: { $0.hasPrefix("claude/") }), shares.sourceIssues["Claude Code"] == nil,
              shares.claudeCost.isFinite, shares.claudeCost > 0 else { return nil }
        return Equivalent(api: shares.claudeCost, paid: payment.monthly, currency: payment.currency)
    }
}
