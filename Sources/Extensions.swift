// Points d’extension, tous vides dans Bief. Un fichier ajouté au module les remplit au démarrage :
//
//     extension AppExtensions {
//         @MainActor static func register() {
//             ProviderRegistry.register(ProviderDefinition(id: "exemple", name: "Exemple") { _ in
//                 .available(Reading(plan: nil, limits: []))
//             })
//             ExtensionSlots.panelCards.append { context in
//                 context.shared ? AnyView(EmptyView()) : AnyView(Card { Text("Une carte") })
//             }
//             ExtensionSlots.settingsSections.append(SettingsSection(title: "Exemple") { AnyView(Text("Un volet")) })
//         }
//     }

import SwiftUI

protocol DefaultAppExtensions {}

extension DefaultAppExtensions {
    @MainActor static func register() {}
}

/// Crochet de démarrage, appelé une fois par l’application avant toute lecture des réglages et des données. Un
/// `register()` écrit sur le type lui-même, comme ci-dessus, l’emporte à la compilation sur celui par défaut. Sa
/// signature doit être exactement celle-là : sinon il est ignoré. En mode `BIEF_CHECK_EXTENSIONS`, le crochet
/// confirme sa présence par une sortie à 0 avant tout accès aux données. S'il revient, le point d'entrée quitte en erreur.
enum AppExtensions: DefaultAppExtensions {}

/// Élément affiché à côté des jauges, dans la barre des menus.
struct BarAccessory {
    /// L’image de la barre est monochrome (modèle macOS) : seules la forme et l’opacité comptent. Hauteur utile : 22 pt.
    let view: AnyView
    /// Ajoutée à l’info-bulle et à la valeur d’accessibilité.
    var description: String? = nil
    var leading = false
}

/// Ce que le panneau dit à une carte ajoutée au moment de la dessiner.
struct PanelCardContext: Equatable {
    /// Image destinée à être partagée (« Copier une image du panneau ») : la carte se masque, ou cache ses montants et ses
    /// données personnelles, comme le font les cartes de l’application.
    let shared: Bool
    var compact = false
    var showMacStatus = true
}

/// Volet ajouté à la fenêtre des réglages.
struct SettingsSection {
    let title: String
    var symbol = "puzzlepiece.extension"  // symbole SF
    let view: @MainActor () -> AnyView

    init(title: String, symbol: String = "puzzlepiece.extension", view: @escaping @MainActor () -> AnyView) {
        self.title = title
        self.symbol = symbol
        self.view = view
    }
}

@MainActor
enum ExtensionSlots {
    /// Cartes de l’onglet Essentiel, sous les fournisseurs. Chacune observe son propre état et reçoit le mode du rendu ;
    /// `EmptyView` : pas de carte.
    static var panelCards: [@MainActor (PanelCardContext) -> AnyView] = []
    /// Présentation de la ligne Mac pour le panneau interactif. Le rendu partagé garde la ligne standard.
    static var panelMacStatus: (@MainActor (MacStatus) -> AnyView)?
    /// Sources de tokens ajoutées à la répartition des modèles, après les journaux lus par l’application.
    static var tokenSources: [TokenSource] = []
    /// Entrées ajoutées au catalogue des forfaits, par identifiant de fournisseur ou d’abonnement. Relues à chaque
    /// rechargement : `PlanCatalog.load(from:)` lit un fichier au même format que celui de l’application.
    static var planCatalogs: [@MainActor () -> [String: PlanList]] = []
    /// Réglages d’affichage des cartes ajoutées.
    static var displaySettings: [@MainActor () -> AnyView] = []
    /// Volets de la fenêtre des réglages, après ceux de l’application.
    static var settingsSections: [SettingsSection] = []
    /// Applications que le panneau propose d’ouvrir quand elles sont installées mais pas lancées.
    static var launchers: [(bundleID: String, name: String)] = []
    /// Fournisseurs à présenter en premier, avant ceux dans l’ordre du registre.
    static var providerOrder: [Provider] = []
    /// Garder dans la barre un relevé encore exploitable après une heure ou un échec du client.
    static var keepsOldBarReadings = false
    /// Réglages d’apparence ajoutés au volet Barre de menus.
    static var barSettings: [@MainActor () -> AnyView] = []
    /// Relue à chaque dessin de la barre ; `nil` : rien à afficher.
    static var barAccessory: (@MainActor () -> BarAccessory?)?
    /// Mis à `true` par une extension qui fournit sa propre carte et ses réglages de modèles locaux.
    static var handlesLocalModels = false

    static var usesBuiltinLocalModels: Bool {
        !handlesLocalModels && !settingsSections.contains {
            $0.title == "Modèles locaux" || $0.title == "Local Models"
        }
    }

    /// Appelés à chaque ouverture du panneau, dans leur ordre d’ajout : de quoi relire l’état d’une carte.
    static var panelWillOpen: [@MainActor () -> Void] = []

    static func notifyPanelWillOpen() { panelWillOpen.forEach { $0() } }

    /// Appelés une fois, dans leur ordre d’ajout, quand la personne choisit « Quitter » dans le panneau, juste avant que
    /// l’application s’arrête. Pas à chaque arrêt : remplacer l’application, un redémarrage ou une session qui se ferme ne
    /// passent pas par là.
    static var willQuit: [@MainActor () -> Void] = []

    /// Travail asynchrone à terminer entre les crochets synchrones et l'arrêt de l'application.
    static var willQuitAsync: (@MainActor () async -> Void)?
    private static var quitting = false

    /// Action « Quitter » du panneau : les crochets, puis l’arrêt (`terminate`, remplaçable pour un essai).
    static func quit(terminate: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }) {
        guard !quitting else { return }
        quitting = true
        willQuit.forEach { $0() }
        guard let willQuitAsync else {
            quitting = false
            terminate()
            return
        }
        Task {
            await willQuitAsync()
            quitting = false
            terminate()
        }
    }

    nonisolated static let barNeedsUpdate = Notification.Name("io.github.oradixx.bief.barNeedsUpdate")

    /// À appeler, depuis n’importe quel fil, quand l’élément de barre change, sans attendre le prochain relevé.
    nonisolated static func refreshBar() {
        NotificationCenter.default.post(name: barNeedsUpdate, object: nil)
    }
}
