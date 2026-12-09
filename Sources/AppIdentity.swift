// Identité de l’application, tirée du bundle : une édition compilée avec un autre Info.plist a son propre nom, son propre
// domaine de réglages (fixé par macOS d’après l’identifiant) et son propre dossier de données.

import Foundation

enum AppIdentity {
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Bief"

    /// Dossier des données dans Application Support, nommé d’après l’identifiant du bundle. Une édition peut le remplacer,
    /// au démarrage seulement : le journal d’usage le lit à sa création.
    @MainActor static var dataDirectory = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "io.github.oradixx.M5Bar", isDirectory: true)

    static func write<Value: Encodable>(_ value: Value, to file: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
