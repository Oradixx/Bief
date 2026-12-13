// Limites montrées dans la barre des menus (réglage « barMetrics », 3 au plus) : « auto » seul, « primary_max »,
// « max », ou « fournisseur/limite ». Le choix reçoit la date, pour des essais à dates fixes.

import Foundation

struct BarGauge: Identifiable, Equatable {
    let provider: Provider
    let quota: Quota
    var oldAge: String? = nil
    var priority: QuotaPriority? = nil
    var id: String { provider.rawValue + "/" + quota.id }
    var summary: String {
        var usage = L10n.tr("\(provider.name) · \(quota.title) · \(barPercent(quota.used)) % consommés",
                            en: "\(provider.name) · \(quota.title) · \(barPercent(quota.used))% used")
        if case .toFinish = priority {
            usage += L10n.tr(" · à finir avant renouvellement", en: " · use before reset")
        }
        return oldAge.map { usage + L10n.tr(" · ancien relevé ", en: " · old reading ") + $0 } ?? usage
    }
}

/// Raison pour laquelle une limite est prioritaire : risque d’épuisement ou quota à finir avant renouvellement/expiration.
enum QuotaPriority: Equatable {
    case atRisk(Double)
    case toFinish(Double)

    var score: Double {
        switch self {
        case .atRisk(let value), .toFinish(let value): value
        }
    }

    var isRisk: Bool {
        if case .atRisk = self { return true }
        return false
    }
}

enum BarMetrics {
    static let automatic = "auto"  // les limites prioritaires (à risque ou à finir) ; exclusif
    static let primaryMax = "primary_max"  // la plus chargée du fournisseur principal
    static let highest = "max"  // la plus chargée de tous les fournisseurs
    static let maximum = 3
    static var modes: [(id: String, name: String)] {
        [(id: automatic, name: L10n.tr("Automatique · prioritaires (à risque et à finir)", en: "Automatic · priority (at risk & to finish)")),
         (id: primaryMax, name: L10n.tr("Fournisseur principal · la plus chargée", en: "Main provider · highest usage")),
         (id: highest, name: L10n.tr("Tous les fournisseurs suivis · la plus chargée", en: "All tracked providers · highest usage"))]
    }

    /// Sans « barMetrics », l’ancien réglage « barSource » est repris tel quel, sans rien écrire.
    static func load(_ defaults: UserDefaults) -> [String] {
        defaults.stringArray(forKey: "barMetrics")
            ?? [defaults.string(forKey: "barSource") == "highest" ? highest : primaryMax]
    }

    static func toggle(_ id: String, in selection: [String]) -> [String] {
        if selection.contains(id) { return selection.filter { $0 != id } }
        if id == automatic { return [automatic] }
        let others = selection.filter { $0 != automatic }
        return others.count < maximum ? others + [id] : others
    }

    /// Usage prévu au renouvellement quand on sait extrapoler, sinon actuel.
    static func risk(_ quota: Quota, now: Date, calendar: Calendar = .current) -> Double {
        let analysis = Forecast.analyze(quota, now: now, calendar: calendar)
        return analysis.projection?.atReset ?? analysis.used ?? 0
    }

    /// Priorité d’une limite : à risque (≥ 50 % prévus ou consommés) ou à finir avant renouvellement/expiration.
    static func priority(_ quota: Quota, now: Date, calendar: Calendar = .current) -> QuotaPriority? {
        let analysis = Forecast.analyze(quota, now: now, calendar: calendar)
        let risk = analysis.projection?.atReset ?? analysis.used ?? 0
        if risk >= 50 { return .atRisk(risk) }
        guard let used = analysis.used, used < 100 else { return nil }
        if analysis.useItOrLoseIt != nil || Forecast.expiry(quota, now: now) != nil {
            return .toFinish(max(50, 100 - used))
        }
        return nil
    }

    /// Limites prioritaires d’une liste, triées de la plus urgente à la moins urgente (départage stable).
    static func priorityQuotas(in quotas: [Quota], now: Date, calendar: Calendar = .current) -> [Quota] {
        quotas.enumerated()
            .compactMap { offset, quota -> (quota: Quota, priority: QuotaPriority, used: Double, rank: Int)? in
                guard let priority = priority(quota, now: now, calendar: calendar) else { return nil }
                return (quota, priority, Forecast.used(quota, now: now) ?? 0, -offset)
            }
            .sorted {
                ($0.priority.isRisk ? 1 : 0, $0.priority.score, $0.used, $0.rank)
                    > ($1.priority.isRisk ? 1 : 0, $1.priority.score, $1.used, $1.rank)
            }
            .map(\.quota)
    }

    /// `candidates` : les limites en pourcentage affichables, dans l’ordre des cartes (principal en tête).
    static func pick(_ selection: [String], from candidates: [BarGauge], primary: Provider?, now: Date,
                     calendar: Calendar = .current, automaticLimit: Int = maximum) -> [BarGauge] {
        let maxAuto = max(1, min(maximum, automaticLimit))
        func used(_ gauge: BarGauge) -> Double { Forecast.used(gauge.quota, now: now) ?? 0 }
        if selection.contains(automatic) {
            // Une limite épuisée ne prend pas de place tant qu’une autre ne l’est pas. Départage fixe (score, risque
            // avant « à finir », usage, puis ordre des cartes) : deux limites de même priorité ne permutent pas.
            let ranked = candidates.enumerated()
                .map { offset, element -> (gauge: BarGauge, priority: QuotaPriority?, risk: Double, used: Double, rank: Int) in
                    let p = priority(element.quota, now: now, calendar: calendar)
                    var gauge = element
                    gauge.priority = p
                    return (gauge, p, risk(element.quota, now: now, calendar: calendar), used(element), -offset)
                }
                .filter { $0.used < 100 }
                .sorted { a, b in
                    let aKey = (a.priority != nil ? 1 : 0, a.priority?.isRisk ?? false ? 1 : 0, a.priority?.score ?? a.risk, a.used, a.rank)
                    let bKey = (b.priority != nil ? 1 : 0, b.priority?.isRisk ?? false ? 1 : 0, b.priority?.score ?? b.risk, b.used, b.rank)
                    return aKey > bKey
                }
            // Toutes épuisées : plutôt que l’icône générique, celles qui se renouvellent le plus tôt.
            if ranked.isEmpty {
                return candidates.enumerated().sorted {
                    ($0.element.quota.reset ?? .distantFuture, $0.offset) < ($1.element.quota.reset ?? .distantFuture, $1.offset)
                }.prefix(maxAuto).map(\.element)
            }
            // Celles qui sont prioritaires (à risque ou à finir) ; à défaut, la plus risquée.
            let count = max(1, min(maxAuto, ranked.filter { $0.priority != nil }.count))
            return ranked.prefix(count).map(\.gauge)
        }
        var picked: [BarGauge] = []
        for metric in selection {
            let found = switch metric {
            case primaryMax: candidates.filter { $0.provider == primary }.max { used($0) < used($1) }
            case highest: candidates.max { used($0) < used($1) }
            default: candidates.first { $0.id == metric }
            }
            if let found, picked.count < maximum, !picked.contains(where: { $0.id == found.id }) { picked.append(found) }
        }
        return picked
    }
}
