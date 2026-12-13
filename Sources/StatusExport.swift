// Export `status.json` : l’état des relevés, lisible par un script ou un agent, sans serveur ni démon.
//
// Le fichier est écrit à chaque relevé dans le dossier de l’application (Application Support, d’après l’identifiant du
// bundle : chaque édition a le sien). Il ne contient ni clé, ni jeton, ni chemin, ni adresse de serveur, ni message
// d’erreur. Les montants du budget et l’état des modèles locaux n’y sont qu’avec l’accord de la personne.
// Les champs inconnus sont absents (jamais `null`) ; `version` change quand le schéma casse.

import Foundation

struct StatusSnapshot: Codable, Equatable {
    struct Window: Codable, Equatable {
        var id: String
        var title: String
        /// Pourcentage de 0 à 100 ; absent pour un compteur sans plafond.
        var usedPercent: Double?
        var resetsAt: Date?
        var weekly: Bool
    }

    struct ProviderStatus: Codable, Equatable {
        var id: String
        var name: String
        /// `ready`, `signedOut`, `failed`, `loading` ou `idle`.
        var state: String
        var plan: String?
        var readAt: Date?
        var windows: [Window]
    }

    struct LocalServer: Codable, Equatable {
        var name: String
        /// `unknown`, `offline`, `idle`, `active` ou `invalid`.
        var state: String
        var models: [String]
    }

    struct Payment: Codable, Equatable {
        var id: String
        /// Montant mensuel (un paiement annuel est divisé par 12).
        var monthly: Double
        var currency: String
    }

    struct Budget: Codable, Equatable {
        var payments: [Payment]
    }

    static let currentVersion = 1

    var version: Int = StatusSnapshot.currentVersion
    var app: String
    var generatedAt: Date
    var providers: [ProviderStatus]
    var localModels: [LocalServer]?
    var budget: Budget?
}

/// Ce que la personne autorise à écrire (Réglages → Affichage).
struct StatusOptions: Equatable {
    static let enabledKey = "statusJSON"
    static let budgetKey = "statusJSONBudget"
    static let localModelsKey = "statusJSONLocalModels"

    var enabled = true
    var includeBudget = false
    var includeLocalModels = false

    init(enabled: Bool = true, includeBudget: Bool = false, includeLocalModels: Bool = false) {
        self.enabled = enabled
        self.includeBudget = includeBudget
        self.includeLocalModels = includeLocalModels
    }

    init(_ defaults: UserDefaults = .standard) {
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        includeBudget = defaults.bool(forKey: Self.budgetKey)
        includeLocalModels = defaults.bool(forKey: Self.localModelsKey)
    }
}

enum StatusExport {
    static let fileName = "status.json"

    static func state(_ state: AccountState?) -> String {
        switch state {
        case .ready: "ready"
        case .signedOut: "signedOut"
        case .failed: "failed"
        case .loading: "loading"
        case .idle, nil: "idle"
        }
    }

    static func state(_ status: LocalServerStatus) -> String {
        switch status {
        case .unknown: "unknown"
        case .offline: "offline"
        case .idle: "idle"
        case .active: "active"
        case .invalidURL: "invalid"
        }
    }

    static func windows(of reading: Reading) -> [StatusSnapshot.Window] {
        reading.limits.map {
            StatusSnapshot.Window(id: $0.id, title: $0.title, usedPercent: $0.used.flatMap { $0.isFinite ? $0 : nil },
                                  resetsAt: $0.reset, weekly: $0.weekly)
        }
    }

    static func localServers(_ servers: [(config: LocalServerConfig, status: LocalServerStatus)]) -> [StatusSnapshot.LocalServer] {
        servers.map { server in
            var models: [String] = []
            if case .active(let items) = server.status { models = items.map(\.name) }
            return StatusSnapshot.LocalServer(name: server.config.name, state: state(server.status), models: models)
        }
    }

    static func budget(_ payments: [String: UsageJournal.Payment]) -> StatusSnapshot.Budget {
        StatusSnapshot.Budget(payments: payments.sorted { $0.key < $1.key }.map {
            StatusSnapshot.Payment(id: $0.key, monthly: $0.value.monthly, currency: $0.value.currency)
        })
    }

    static func encode(_ snapshot: StatusSnapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(snapshot)
    }

    static func decode(_ data: Data) throws -> StatusSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(StatusSnapshot.self, from: data)
    }

    /// Écriture atomique : fichier temporaire créé en `0600` dans le même dossier, puis renommage. Le fichier final n’a
    /// jamais existé avec d’autres permissions, et un lecteur ne voit jamais un fichier à moitié écrit.
    static func write(_ data: Data, to file: URL) throws {
        let files = FileManager.default
        let directory = file.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(".\(fileName).\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            guard rename(temporary.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            try? files.removeItem(at: temporary)
            throw error
        }
    }

    /// Dernier fichier écrit, tel quel, pour `--json`.
    static func read(from file: URL) -> Data? {
        guard let data = try? Data(contentsOf: file), (try? decode(data)) != nil else { return nil }
        return data
    }
}

@MainActor
extension Accounts {
    /// Relevés actuels des fournisseurs suivis.
    func statusSnapshot(app: String, options: StatusOptions, payments: [String: UsageJournal.Payment],
                        localServers: [(config: LocalServerConfig, status: LocalServerStatus)], now: Date = Date())
        -> StatusSnapshot {
        let providers = monitored.map { provider in
            StatusSnapshot.ProviderStatus(
                id: provider.rawValue, name: provider.name, state: StatusExport.state(states[provider]),
                plan: readings[provider]?.value.plan, readAt: readings[provider]?.date,
                windows: readings[provider].map { StatusExport.windows(of: $0.value) } ?? [])
        }
        return StatusSnapshot(
            app: app, generatedAt: now, providers: providers,
            localModels: options.includeLocalModels ? StatusExport.localServers(localServers) : nil,
            budget: options.includeBudget ? StatusExport.budget(payments) : nil)
    }
}

/// Écrit `status.json` après les changements, regroupés, hors du fil principal.
@MainActor
final class StatusWriter {
    private let file: URL
    private var pending = false
    private let queue = DispatchQueue(label: "bief.status", qos: .utility)

    init(file: URL) { self.file = file }

    func schedule(_ makeSnapshot: @escaping @MainActor () -> StatusSnapshot?) {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
            pending = false
            guard let snapshot = makeSnapshot(), let data = try? StatusExport.encode(snapshot) else { return }
            let file = file
            queue.async { try? StatusExport.write(data, to: file) }
        }
    }
}

/// Mode ligne de commande : `Bief --json [--refresh]`.
enum StatusCommand {
    /// `true` si les arguments demandent le mode ligne de commande.
    static func requested(_ arguments: [String]) -> Bool { arguments.contains("--json") }

    /// Texte à écrire sur la sortie standard, ou le message d’erreur et le code de sortie.
    static func output(file: URL) -> (data: Data?, error: String?, code: Int32) {
        if let data = StatusExport.read(from: file) { return (data, nil, 0) }
        return (nil, "Aucun \(StatusExport.fileName) lisible : lance l’application d’abord (ou ajoute --refresh).\n"
            + "No readable \(StatusExport.fileName): launch the app first (or add --refresh).\n", 1)
    }
}
