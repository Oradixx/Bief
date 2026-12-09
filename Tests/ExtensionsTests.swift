// Identité et points d’extension, sans compte réel ni application lancée.

import Foundation

@main @MainActor
enum ExtensionsTests {
    static func main() async throws {
        identity()
        print("OK · identité par défaut")
    }

    // Binaire sans bundle : les replis sont ceux de Bief, dont les données ne doivent pas changer de place.
    static func identity() {
        precondition(AppIdentity.name == "Bief")
        precondition(AppIdentity.dataDirectory.path
            == NSHomeDirectory() + "/Library/Application Support/io.github.oradixx.M5Bar")
    }
}
