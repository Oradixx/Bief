// Fournisseurs ouverts. `BuiltinProvider` regroupe ceux que l’application livre ; un fichier ajouté au module en déclare
// d’autres avec `ProviderRegistry.register`, au démarrage. `Provider` désigne les uns comme les autres par un identifiant,
// qui sert aussi de clé dans les réglages et dans le journal d’usage.

import AppKit

enum ProviderLogoSource: Sendable {
    case svg(String)  // nom d’un fichier de Resources/logos, sans extension
    case image(@MainActor @Sendable () -> NSImage?)
}

struct ProviderDefinition: Sendable {
    let id: String
    let name: String
    var logo: ProviderLogoSource? = nil  // à défaut : Resources/logos/<id>.svg
    var symbol = "circle.dashed"  // symbole SF si le logo manque
    var gaugeScale: CGFloat = 1  // taille optique du logo dans la barre
    var refreshInterval: TimeInterval = 300
    var installURL: URL? = nil  // lien « Installer le client », absent sans adresse
    var unavailableStatus = "Source indisponible"
    /// Action « Se connecter… », absente si `nil`. Le quota est relu au retour dans l’application.
    var connect: (@MainActor @Sendable () -> Void)? = nil
    /// Ce que lit la sonde (client, fichier, dossier) ; `nil` : indisponible. Appelée souvent sur le fil principal, elle
    /// doit être immédiate. Par défaut, toujours disponible : la sonde ignore alors l’adresse reçue.
    var locate: @Sendable () -> URL? = { Bundle.main.bundleURL }
    /// Synchrone, hors du fil principal ; reçoit l’adresse rendue par `locate` et borne elle-même sa durée.
    let probe: @Sendable (URL) -> ProbeResult
}

enum ProviderRegistry {
    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var definitions: [ProviderDefinition] = []
    }

    private static let store = Store()

    /// À appeler au démarrage, sans condition : les réglages d’un fournisseur non déclaré sont oubliés. La disponibilité
    /// se règle avec `locate`. Refuse un identifiant vide, déjà pris ou celui d’un fournisseur intégré.
    @discardableResult
    static func register(_ definition: ProviderDefinition) -> Bool {
        store.lock.lock()
        defer { store.lock.unlock() }
        guard !definition.id.isEmpty, BuiltinProvider(rawValue: definition.id) == nil,
              !store.definitions.contains(where: { $0.id == definition.id }) else { return false }
        store.definitions.append(definition)
        return true
    }

    static var definitions: [ProviderDefinition] {
        store.lock.lock()
        defer { store.lock.unlock() }
        return store.definitions
    }
}

struct Provider: Hashable, Identifiable, Sendable {
    let rawValue: String
    var id: String { rawValue }

    private init(id: String) { rawValue = id }
    init(_ builtin: BuiltinProvider) { rawValue = builtin.rawValue }

    init?(rawValue: String) {
        guard BuiltinProvider(rawValue: rawValue) != nil
                || ProviderRegistry.definitions.contains(where: { $0.id == rawValue }) else { return nil }
        self.rawValue = rawValue
    }

    static let claude = Provider(.claude)
    static let codex = Provider(.codex)
    static let copilot = Provider(.copilot)
    static let kiro = Provider(.kiro)
    static let antigravity = Provider(.antigravity)
    static let mistral = Provider(.mistral)

    /// Les fournisseurs intégrés, puis les fournisseurs déclarés dans leur ordre d’enregistrement.
    static var allCases: [Provider] {
        BuiltinProvider.allCases.map { Provider($0) } + ProviderRegistry.definitions.map { Provider(id: $0.id) }
    }

    private enum Kind {
        case builtin(BuiltinProvider)
        case added(ProviderDefinition)
    }

    // Un fournisseur n’existe que s’il est intégré ou enregistré, et rien ne se désenregistre.
    private var kind: Kind {
        if let builtin { return .builtin(builtin) }
        return .added(ProviderRegistry.definitions.first { $0.id == rawValue }!)
    }

    var builtin: BuiltinProvider? { BuiltinProvider(rawValue: rawValue) }

    var name: String {
        switch kind {
        case .builtin(let provider): provider.name
        case .added(let definition): definition.name
        }
    }

    var installURL: URL? {
        switch kind {
        case .builtin(let provider): provider.installURL
        case .added(let definition): definition.installURL
        }
    }

    var executableName: String { builtin?.executableName ?? "" }  // vide : pas d’exécutable à choisir
    var loginCommand: [String] { builtin?.loginCommand ?? [] }

    var canConnect: Bool {
        switch kind {
        case .builtin: true
        case .added(let definition): definition.connect != nil
        }
    }

    @MainActor func runConnect() {
        if case .added(let definition) = kind { definition.connect?() }
    }

    var refreshInterval: TimeInterval {
        switch kind {
        case .builtin(let provider): provider == .antigravity ? 1800 : 300
        case .added(let definition): definition.refreshInterval
        }
    }

    var unavailableStatus: String {
        switch kind {
        case .builtin: "Client à installer"
        case .added(let definition): definition.unavailableStatus
        }
    }

    var symbol: String {
        switch kind {
        case .builtin(let provider): provider == .kiro ? "k.square" : "circle.dashed"
        case .added(let definition): definition.symbol
        }
    }

    var addedGaugeScale: CGFloat? {
        if case .added(let definition) = kind { return definition.gaugeScale }
        return nil
    }

    @MainActor var logo: NSImage? {
        var file = rawValue
        if case .added(let definition) = kind {
            switch definition.logo {
            case .image(let make): return make()
            case .svg(let name): file = name
            case nil: break
            }
        }
        return Bundle.main.url(forResource: file, withExtension: "svg", subdirectory: "logos")
            .flatMap(NSImage.init(contentsOf:))
    }

    func executable(customPath: String? = nil) -> URL? {
        switch kind {
        case .builtin(let provider): provider.executable(customPath: customPath)
        case .added(let definition): definition.locate()
        }
    }

    func probe(at executable: URL) -> ProbeResult {
        switch kind {
        case .builtin(let provider): provider.probe(at: executable)
        case .added(let definition): definition.probe(executable)
        }
    }

    /// Le délai ne vaut que pour les fournisseurs intégrés : une sonde déclarée borne elle-même sa durée.
    func probe(at executable: URL, timeout: TimeInterval) -> ProbeResult {
        switch kind {
        case .builtin(let provider): provider.probe(at: executable, timeout: timeout)
        case .added(let definition): definition.probe(executable)
        }
    }
}
