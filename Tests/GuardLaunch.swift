import Foundation

// Détecte l'initialisation du journal avant que le reste de l'application ne démarre.
extension AppExtensions {
    @MainActor static func register() {
        AppIdentity.dataDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("essai-\(UUID().uuidString)", isDirectory: true)
        ProviderRegistry.register(ProviderDefinition(id: "temoin", name: "Témoin", locate: {
            exit(79)
        }) { _ in .signedOut })
    }
}
