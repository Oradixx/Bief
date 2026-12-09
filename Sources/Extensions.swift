// Points d’extension, tous vides dans Bief. Un fichier ajouté au module les remplit au démarrage :
//
//     extension AppExtensions {
//         @MainActor static func register() {
//             ProviderRegistry.register(ProviderDefinition(id: "exemple", name: "Exemple") { _ in
//                 .available(Reading(plan: nil, limits: []))
//             })
//             ExtensionSlots.panelCards.append { AnyView(Text("Une carte")) }
//         }
//     }

import SwiftUI

protocol DefaultAppExtensions {}

extension DefaultAppExtensions {
    @MainActor static func register() {}
}

/// Crochet de démarrage, appelé une fois par l’application avant toute lecture des réglages et des données. Un
/// `register()` écrit sur le type lui-même, comme ci-dessus, l’emporte à la compilation sur celui par défaut. Sa
/// signature doit être exactement celle-là : sinon il est ignoré sans erreur.
enum AppExtensions: DefaultAppExtensions {}

/// Élément affiché à droite de la jauge, dans la barre des menus.
struct BarAccessory {
    /// L’image de la barre est monochrome (modèle macOS) : seules la forme et l’opacité comptent. Hauteur utile : 22 pt.
    let view: AnyView
    /// Ajoutée à l’info-bulle et à la valeur d’accessibilité.
    var description: String? = nil
}

@MainActor
enum ExtensionSlots {
    /// Cartes du panneau, sous les fournisseurs. Chacune observe son propre état.
    static var panelCards: [@MainActor () -> AnyView] = []
    /// Sources de tokens ajoutées à la répartition des modèles, après les journaux lus par l’application.
    static var tokenSources: [TokenSource] = []
    /// Entrées ajoutées au catalogue des forfaits, par identifiant de fournisseur ou d’abonnement. Relues à chaque
    /// rechargement : `PlanCatalog.load(from:)` lit un fichier au même format que celui de l’application.
    static var planCatalogs: [@MainActor () -> [String: PlanList]] = []
    /// Sections de la fenêtre des fournisseurs, sous leur liste.
    static var settingsSections: [@MainActor () -> AnyView] = []
    /// Relue à chaque dessin de la barre ; `nil` : rien à afficher.
    static var barAccessory: (@MainActor () -> BarAccessory?)?

    /// Appelés à chaque ouverture du panneau, dans leur ordre d’ajout : de quoi relire l’état d’une carte.
    static var panelWillOpen: [@MainActor () -> Void] = []

    static func notifyPanelWillOpen() { panelWillOpen.forEach { $0() } }

    nonisolated static let barNeedsUpdate = Notification.Name("io.github.oradixx.bief.barNeedsUpdate")

    /// À appeler, depuis n’importe quel fil, quand l’élément de barre change, sans attendre le prochain relevé.
    nonisolated static func refreshBar() {
        NotificationCenter.default.post(name: barNeedsUpdate, object: nil)
    }
}
