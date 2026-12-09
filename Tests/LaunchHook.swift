// Fichier ajouté au module pour l’essai de Tests/check.sh : il remplit chaque point d’extension, puis quitte avant que
// l’application ne s’ouvre.

import SwiftUI

extension AppExtensions {
    @MainActor static func register() {
        ProviderRegistry.register(ProviderDefinition(id: "essai", name: "Essai", logo: .image { nil }) { _ in
            .signedOut
        })
        AppIdentity.dataDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("essai")
        ExtensionSlots.panelCards.append { _ in AnyView(Text("Carte")) }
        ExtensionSlots.settingsSections.append(SettingsSection(title: "Volet") { AnyView(Text("Section")) })
        ExtensionSlots.barAccessory = { BarAccessory(view: AnyView(Circle().frame(width: 6, height: 6))) }
        ExtensionSlots.panelWillOpen.append {}
        ExtensionSlots.refreshBar()
        print("OK · crochet de démarrage")
        exit(0)
    }
}
