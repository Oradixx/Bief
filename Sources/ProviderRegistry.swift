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
    var unavailableStatus = L10n.tr("Source indisponible", en: "Source unavailable")
    /// Si présent, remplace `unavailableStatus` et suit la langue choisie à chaque lecture.
    var unavailableText: (@Sendable () -> String)? = nil
    /// Action « Se connecter… », absente si `nil`. Le quota est relu au retour dans l’application.
    var connect: (@MainActor @Sendable () -> Void)? = nil
    /// Ce que lit la sonde (client, fichier, dossier) ; `nil` : indisponible. Appelée souvent sur le fil principal, elle
    /// doit être immédiate. Par défaut, toujours disponible : la sonde ignore alors l’adresse reçue.
    var locate: @Sendable () -> URL? = { Bundle.main.bundleURL }
    /// Synchrone, hors du fil principal ; reçoit l’adresse rendue par `locate` et borne elle-même sa durée.
    let probe: @Sendable (URL) -> ProbeResult
}

/// Complète un fournisseur intégré, sans le remplacer : autre source du quota, secours ou limites en plus.
struct ProviderSupplement: Sendable {
    /// Source disponible même sans client officiel ; `nil` : aucune. Même contrat que `ProviderDefinition.locate`.
    var locate: @Sendable () -> URL? = { nil }
    /// `official` : réponse du client officiel, `nil` s’il est absent. Typiquement : secours sur `.failed` ou `nil`,
    /// fusion des limites sur `.available`. Mêmes règles que `ProviderDefinition.probe`.
    let resolve: @Sendable (_ official: ProbeResult?, _ source: URL?) -> ProbeResult
    /// Cadence de relecture du complément, en secondes, quand elle est plus rapide que celle du client officiel (un
    /// fichier local, contre un client lancé à chaque fois) ; `nil` : celle du fournisseur. Plus courte, elle ne relance
    /// pas le client : sa dernière réponse est rejouée à `resolve`, avec pour `Reading.observedAt` l’heure où il a répondu.
    var refreshInterval: TimeInterval? = nil
}

enum ProviderRegistry {
    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var definitions: [ProviderDefinition] = []
        var customDefinitions: [ProviderDefinition] = []
        var supplements: [BuiltinProvider: ProviderSupplement] = [:]
        var officials: [BuiltinProvider: (date: Date, result: ProbeResult)] = [:]
        var sealed = false
    }

    private static let store = Store()

    /// À appeler au démarrage, sans condition : un fournisseur non déclaré n’est pas affiché, même si ses réglages sont
    /// conservés. La disponibilité se règle avec `locate`. Refuse un identifiant vide, déjà pris ou celui d’un fournisseur
    /// intégré, et tout ajout après `seal`.
    @discardableResult
    static func register(_ definition: ProviderDefinition) -> Bool {
        store.lock.lock()
        defer { store.lock.unlock() }
        guard !store.sealed, !definition.id.isEmpty, BuiltinProvider(rawValue: definition.id) == nil,
              !store.definitions.contains(where: { $0.id == definition.id }) else {
            assertionFailure("Fournisseur refusé : « \(definition.id) »")
            return false
        }
        store.definitions.append(definition)
        return true
    }

    /// Fournisseur public par défaut enregistré au démarrage ; cède sans erreur si une extension l’a déjà déclaré.
    @discardableResult
    static func registerDefault(_ definition: ProviderDefinition) -> Bool {
        store.lock.lock()
        defer { store.lock.unlock() }
        guard !store.sealed, !definition.id.isEmpty, !definition.id.hasPrefix("custom."),
              BuiltinProvider(rawValue: definition.id) == nil,
              !store.definitions.contains(where: { $0.id == definition.id }) else {
            return false
        }
        store.definitions.append(definition)
        return true
    }

    /// Met à jour les fournisseurs personnalisés ajoutés par l’utilisateur (identifiants « custom.* »), y compris après `seal()`.
    static func setCustomDefinitions(_ definitions: [ProviderDefinition]) {
        store.lock.lock()
        defer { store.lock.unlock() }
        var seen = Set<String>()
        var valid: [ProviderDefinition] = []
        for def in definitions {
            guard def.id.hasPrefix("custom."), def.id.count > 7,
                  BuiltinProvider(rawValue: def.id) == nil,
                  !store.definitions.contains(where: { $0.id == def.id }),
                  seen.insert(def.id).inserted else { continue }
            valid.append(def)
        }
        store.customDefinitions = valid
    }

    static var definitions: [ProviderDefinition] {
        store.lock.lock()
        defer { store.lock.unlock() }
        return store.definitions
    }

    static var customDefinitions: [ProviderDefinition] {
        store.lock.lock()
        defer { store.lock.unlock() }
        return store.customDefinitions
    }

    /// À appeler au démarrage. Un seul complément par fournisseur intégré : les suivants sont refusés.
    @discardableResult
    static func supplement(_ provider: BuiltinProvider, with supplement: ProviderSupplement) -> Bool {
        store.lock.lock()
        defer { store.lock.unlock() }
        guard !store.sealed, store.supplements[provider] == nil else {
            assertionFailure("Complément refusé : « \(provider.rawValue) »")
            return false
        }
        store.supplements[provider] = supplement
        return true
    }

    /// Ferme le registre, une fois les ajouts du démarrage faits : les réglages sont ensuite lus d’après une liste fixe.
    static func seal() {
        store.lock.lock()
        defer { store.lock.unlock() }
        store.sealed = true
    }

    static func supplement(for provider: BuiltinProvider) -> ProviderSupplement? {
        store.lock.lock()
        defer { store.lock.unlock() }
        return store.supplements[provider]
    }

    /// Réponse du client officiel, relue seulement si la précédente a plus de `maxAge` secondes ; sinon rejouée, datée de
    /// sa lecture. Le client n’est jamais lancé sous le verrou.
    static func official(_ provider: BuiltinProvider, maxAge: TimeInterval, now: Date = Date(),
                         read: () -> ProbeResult) -> ProbeResult {
        store.lock.lock()
        let cached = store.officials[provider]
        store.lock.unlock()
        if let cached, now.timeIntervalSince(cached.date) >= 0, now.timeIntervalSince(cached.date) < maxAge {
            guard case .available(var reading) = cached.result else { return cached.result }
            reading.observedAt = reading.observedAt ?? cached.date
            return .available(reading)
        }
        let result = read()
        store.lock.lock()
        store.officials[provider] = (now, result)
        store.lock.unlock()
        return result
    }

    /// Une relecture demandée (bouton, retour de connexion) ne se contente pas de la réponse mémorisée du client.
    static func forgetOfficial(_ provider: Provider) {
        guard let builtin = provider.builtin else { return }
        store.lock.lock()
        store.officials[builtin] = nil
        store.lock.unlock()
    }
}

// Dessin source par fournisseur, sans teinte ni recadrage.
@MainActor private var imageLogos: [String: NSImage] = [:]

struct Provider: Hashable, Identifiable, Sendable {
    let rawValue: String
    var id: String { rawValue }

    private init(id: String) { rawValue = id }
    init(_ builtin: BuiltinProvider) { rawValue = builtin.rawValue }

    init?(rawValue: String) {
        guard BuiltinProvider(rawValue: rawValue) != nil
                || ProviderRegistry.definitions.contains(where: { $0.id == rawValue })
                || ProviderRegistry.customDefinitions.contains(where: { $0.id == rawValue }) else { return nil }
        self.rawValue = rawValue
    }

    static let claude = Provider(.claude)
    static let codex = Provider(.codex)
    static let copilot = Provider(.copilot)
    static let kiro = Provider(.kiro)
    static let antigravity = Provider(.antigravity)
    static let mistral = Provider(.mistral)

    /// Les fournisseurs intégrés, puis les fournisseurs déclarés, puis les fournisseurs personnalisés.
    static var allCases: [Provider] {
        BuiltinProvider.allCases.map { Provider($0) }
            + ProviderRegistry.definitions.map { Provider(id: $0.id) }
            + ProviderRegistry.customDefinitions.map { Provider(id: $0.id) }
    }

    private enum Kind {
        case builtin(BuiltinProvider)
        case added(ProviderDefinition)
    }

    private var kind: Kind {
        if let builtin { return .builtin(builtin) }
        if let added = ProviderRegistry.definitions.first(where: { $0.id == rawValue })
            ?? ProviderRegistry.customDefinitions.first(where: { $0.id == rawValue }) {
            return .added(added)
        }
        return .added(ProviderDefinition(id: rawValue, name: rawValue) { _ in .failed(L10n.tr("Fournisseur supprimé", en: "Provider removed")) })
    }

    var builtin: BuiltinProvider? { BuiltinProvider(rawValue: rawValue) }
    var isCustom: Bool { rawValue.hasPrefix("custom.") }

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

    /// Cadence de relecture : celle du complément quand il en demande une, sinon celle du client.
    var refreshInterval: TimeInterval {
        builtin.flatMap { ProviderRegistry.supplement(for: $0)?.refreshInterval } ?? clientInterval
    }

    /// Cadence du client officiel (ou de la sonde d’un fournisseur déclaré) ; aussi le délai après lequel une lecture qui
    /// ne revient pas est abandonnée.
    var clientInterval: TimeInterval {
        switch kind {
        case .builtin(let provider): provider == .antigravity ? 1800 : 300
        case .added(let definition): definition.refreshInterval
        }
    }

    var unavailableStatus: String {
        switch kind {
        case .builtin: L10n.tr("Client à installer", en: "Client to install")
        case .added(let definition): definition.unavailableText?() ?? definition.unavailableStatus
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
        if let image = imageLogos[rawValue] { return image }
        let source: ProviderLogoSource?
        if case .added(let definition) = kind { source = definition.logo }
        else { source = nil }
        let image: NSImage?
        if case .image(let make) = source {
            image = make()
        } else {
            let file: String
            if case .svg(let name) = source { file = name }
            else { file = rawValue }
            image = Bundle.main.url(forResource: file, withExtension: "svg", subdirectory: "logos")
                .flatMap(NSImage.init(contentsOf:))
        }
        imageLogos[rawValue] = image
        return image
    }

    /// Client officiel d’un fournisseur intégré, à défaut la source de son complément.
    func executable(customPath: String? = nil) -> URL? {
        switch kind {
        case .builtin(let provider):
            provider.executable(customPath: customPath) ?? ProviderRegistry.supplement(for: provider)?.locate()
        case .added(let definition): definition.locate()
        }
    }

    /// Faux seulement quand l’adresse d’un fournisseur intégré complété n’est pas son exécutable officiel : on ne la lance
    /// pas et on n’y propose pas de connexion.
    func isClient(_ url: URL) -> Bool {
        guard let builtin, ProviderRegistry.supplement(for: builtin) != nil else { return true }
        var directory: ObjCBool = false
        return url.lastPathComponent == builtin.executableName
            && FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && !directory.boolValue
            && FileManager.default.isExecutableFile(atPath: url.path)
    }

    private func probe(_ provider: BuiltinProvider, at url: URL, officialMaxAge: TimeInterval? = nil,
                       official: () -> ProbeResult) -> ProbeResult {
        guard let supplement = ProviderRegistry.supplement(for: provider) else { return official() }
        guard isClient(url) else { return supplement.resolve(nil, supplement.locate()) }
        // Un complément relu plus vite que le client ne le relance pas à chaque fois.
        let maxAge = officialMaxAge ?? clientInterval
        if let faster = supplement.refreshInterval, faster < maxAge {
            return supplement.resolve(ProviderRegistry.official(provider, maxAge: maxAge, read: official),
                                      supplement.locate())
        }
        return supplement.resolve(official(), supplement.locate())
    }

    func probe(at executable: URL, officialMaxAge: TimeInterval? = nil) -> ProbeResult {
        switch kind {
        case .builtin(let provider):
            probe(provider, at: executable, officialMaxAge: officialMaxAge) { provider.probe(at: executable) }
        case .added(let definition): definition.probe(executable)
        }
    }

    /// Le délai ne vaut que pour les fournisseurs intégrés : une sonde déclarée borne elle-même sa durée.
    func probe(at executable: URL, timeout: TimeInterval) -> ProbeResult {
        switch kind {
        case .builtin(let provider):
            probe(provider, at: executable) { provider.probe(at: executable, timeout: timeout) }
        case .added(let definition): definition.probe(executable)
        }
    }
}
