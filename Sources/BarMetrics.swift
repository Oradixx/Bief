// Limites montrées dans la barre des menus (réglage « barMetrics », 3 au plus) : « auto » seul, « primary_max »,
// « max », ou « fournisseur/limite ». Le choix reçoit la date, pour des essais à dates fixes.

import Foundation

struct BarGauge: Identifiable, Equatable {
    let provider: Provider
    let quota: Quota
    var oldAge: String? = nil
    var id: String { provider.rawValue + "/" + quota.id }
    var summary: String {
        let usage = L10n.tr("\(provider.name) · \(quota.title) · \(barPercent(quota.used)) % consommés",
                            en: "\(provider.name) · \(quota.title) · \(barPercent(quota.used))% used")
        return oldAge.map { usage + L10n.tr(" · ancien relevé ", en: " · old reading ") + $0 } ?? usage
    }
}

enum BarMetrics {
    static let automatic = "auto"  // les limites qui risquent de s’épuiser ; exclusif
    static let primaryMax = "primary_max"  // la plus chargée du fournisseur principal
    static let highest = "max"  // la plus chargée de tous les fournisseurs
    static let maximum = 3
    static var modes: [(id: String, name: String)] {
        [(id: automatic, name: L10n.tr("Automatique · les plus à risque", en: "Automatic · most at risk")),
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
    static func risk(_ quota: Quota, now: Date) -> Double {
        let analysis = Forecast.analyze(quota, now: now)
        return analysis.projection?.atReset ?? analysis.used ?? 0
    }

    /// `candidates` : les limites en pourcentage affichables, dans l’ordre des cartes (principal en tête).
    static func pick(_ selection: [String], from candidates: [BarGauge], primary: Provider?, now: Date) -> [BarGauge] {
        func used(_ gauge: BarGauge) -> Double { Forecast.used(gauge.quota, now: now) ?? 0 }
        if selection.contains(automatic) {
            // Une limite épuisée ne prend pas de place tant qu’une autre ne l’est pas. Départage fixe (usage, puis ordre des cartes) : deux limites au
            // même risque ne permutent pas.
            let ranked = candidates.enumerated()
                .map { (gauge: $0.element, risk: risk($0.element.quota, now: now), used: used($0.element), rank: -$0.offset) }
                .filter { $0.used < 100 }
                .sorted { ($0.risk, $0.used, $0.rank) > ($1.risk, $1.used, $1.rank) }
            // Toutes épuisées : plutôt que l’icône générique, celles qui se renouvellent le plus tôt.
            if ranked.isEmpty {
                return candidates.enumerated().sorted {
                    ($0.element.quota.reset ?? .distantFuture, $0.offset) < ($1.element.quota.reset ?? .distantFuture, $1.offset)
                }.prefix(maximum).map(\.element)
            }
            // Celles dont le risque atteint 50 % ; à défaut, la plus risquée.
            let count = max(1, min(maximum, ranked.filter { $0.risk >= 50 }.count))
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
