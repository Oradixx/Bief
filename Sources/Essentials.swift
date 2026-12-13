// Répartition des fournisseurs suivis entre les onglets du panneau.

import Foundation

enum Essentials {
    /// Essentiel : le principal en tête (si `pinPrimary`), puis les fournisseurs cochés ; Abonnements : les autres.
    /// `checked` à `nil` (réglage jamais touché) : tous les fournisseurs suivis restent dans Essentiel.
    static func split(followed: [Provider], primary: Provider?, checked: Set<String>?, pinPrimary: Bool = true)
        -> (essential: [Provider], others: [Provider]) {
        if !pinPrimary {
            let essential = followed.filter { $0 == primary || (checked?.contains($0.rawValue) ?? true) }
            let others = followed.filter { !essential.contains($0) }
            return (essential, others)
        }
        let head = primary.flatMap { followed.contains($0) ? $0 : nil }
        let rest = followed.filter { $0 != head }
        let essential = rest.filter { checked?.contains($0.rawValue) ?? true }
        return ((head.map { [$0] } ?? []) + essential, rest.filter { !essential.contains($0) })
    }

    /// Toutes les limites sont à 0 % : rangé dans la carte des inutilisés. Un compteur garde la carte, comme Claude,
    /// pour que son historique reste accessible après un renouvellement.
    static func isUnused(_ provider: Provider, _ reading: Reading, now: Date) -> Bool {
        provider != .claude && !reading.limits.isEmpty
            && reading.limits.allSatisfy { Forecast.used($0, now: now).map { $0 < 0.5 } ?? false }
    }

    /// Pour Antigravity, les limites « Claude et GPT » sont déplacées vers l’onglet Abonnements lorsque la carte est
    /// dans Essentiel, afin de garder Essentiel léger. S’il n’y a que ces limites, elles restent affichées.
    static func essentialLimits(for provider: Provider, in limits: [Quota]) -> [Quota] {
        guard provider == .antigravity else { return limits }
        let kept = limits.filter { !$0.id.hasPrefix("claude-et-gpt.") }
        return kept.isEmpty ? limits : kept
    }

    static func subscriptionOverflowLimits(for provider: Provider, in limits: [Quota]) -> [Quota] {
        guard provider == .antigravity else { return [] }
        let kept = limits.filter { !$0.id.hasPrefix("claude-et-gpt.") }
        guard !kept.isEmpty else { return [] }
        return limits.filter { $0.id.hasPrefix("claude-et-gpt.") }
    }
}
