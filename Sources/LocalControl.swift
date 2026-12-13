// Pilotage des serveurs de modèles locaux : détection du type de serveur d'après ses réponses, liste des modèles
// disponibles ou chargés, requêtes de chargement et de déchargement. HTTP sur l'adresse locale seulement, sans
// redirection ; aucun processus n'est lancé.

import AppKit
import Foundation

enum LocalServerKind: String, Equatable, Sendable {
    case ollama, lmStudio, llamaRouter, openAI

    /// Un serveur qui sait charger et décharger un modèle ; un endpoint compatible OpenAI reste en lecture seule.
    var canControl: Bool { self != .openAI }
}

/// Ce que la sonde a compris d'un serveur : son type, tous ses modèles (chargés ou non) et l'état résumé.
struct LocalServerInfo: Equatable, Sendable {
    var kind: LocalServerKind?
    var models: [LocalModelItem]
    var status: LocalServerStatus

    static let offline = LocalServerInfo(kind: nil, models: [], status: .offline)
    static let invalid = LocalServerInfo(kind: nil, models: [], status: .invalidURL)
}

struct LocalControlRequest: Equatable, Sendable {
    let url: URL
    let body: Data
}

enum LocalServerControl {
    static let ollamaKeepAlive = "30m"

    /// Seules les adresses `http` sur la machine sont pilotables.
    static func isLocal(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "http", let host = url.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost"
    }

    // MARK: Analyse des réponses

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Ollama `/api/tags` : noms des modèles disponibles.
    static func parseOllamaTags(_ data: Data) -> [String]? {
        guard let models = object(data)?["models"] as? [[String: Any]] else { return nil }
        return models.compactMap { entry in
            let name = (entry["name"] as? String) ?? (entry["model"] as? String)
            guard let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return name
        }
    }

    /// LM Studio `/api/v1/models` : un élément par modèle, avec les identifiants de ses instances chargées.
    static func parseLMStudio(_ data: Data) -> [LocalModelItem]? {
        guard let models = object(data)?["models"] as? [[String: Any]],
              models.isEmpty || models.contains(where: { $0["loaded_instances"] is [Any] }) else { return nil }
        return models.compactMap { entry in
            guard let key = entry["key"] as? String, !key.isEmpty else { return nil }
            let type = entry["type"] as? String ?? "llm"
            guard type == "llm" || type == "embedding" else { return nil }
            let instances = (entry["loaded_instances"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            let size = Values.number(entry["size_bytes"]).flatMap { $0 > 0 ? UInt64($0) : nil }
            return LocalModelItem(name: key, state: instances.isEmpty ? .available : .loaded,
                                  memoryBytes: instances.isEmpty ? nil : size, instanceIDs: instances)
        }
    }

    /// `llama-server` en mode routeur, `/models` : l'état de chaque modèle est dans `status.value`.
    static func parseRouter(_ data: Data) -> [LocalModelItem]? {
        guard let items = object(data)?["data"] as? [[String: Any]],
              items.contains(where: { ($0["status"] as? [String: Any])?["value"] is String }) else { return nil }
        return items.compactMap { item in
            guard let id = item["id"] as? String, !id.isEmpty,
                  let value = (item["status"] as? [String: Any])?["value"] as? String else { return nil }
            switch value {
            case "loaded", "sleeping": return LocalModelItem(name: id, state: .loaded)
            case "loading": return LocalModelItem(name: id, state: .loading)
            case "unloaded": return LocalModelItem(name: id, state: .available)
            default: return nil  // téléchargement en cours ou incomplet : rien à piloter
            }
        }
    }

    static func status(of kind: LocalServerKind, models: [LocalModelItem]) -> LocalServerStatus {
        let active = models.filter { $0.state != .available }
        return active.isEmpty ? .idle : .active(active)
    }

    // MARK: Détection

    /// Détecte le type du serveur d'après ses réponses, pas d'après son nom. `get` rend le corps d'une réponse 200.
    static func inspect(base: URL, get: (URL) async -> Data?) async -> LocalServerInfo {
        func url(_ path: String) -> URL { base.appendingPathComponent(path) }
        if let data = await get(url("api/ps")), let loaded = LocalServerProbe.parseOllamaPS(data) {
            var models = loaded
            if let tags = await get(url("api/tags")).flatMap(parseOllamaTags) {
                let known = Set(loaded.map(\.name))
                models += tags.filter { !known.contains($0) }.map { LocalModelItem(name: $0, state: .available) }
            }
            return LocalServerInfo(kind: .ollama, models: models, status: status(of: .ollama, models: models))
        }
        if let data = await get(url("api/v1/models")), let models = parseLMStudio(data) {
            return LocalServerInfo(kind: .lmStudio, models: models, status: status(of: .lmStudio, models: models))
        }
        if let data = await get(url("models")), let models = parseRouter(data) {
            return LocalServerInfo(kind: .llamaRouter, models: models, status: status(of: .llamaRouter, models: models))
        }
        if let data = await get(url("v1/models")), let status = LocalServerProbe.parseOpenAIModels(data) {
            var models: [LocalModelItem] = []
            if case .active(let items) = status { models = items }
            return LocalServerInfo(kind: .openAI, models: models, status: status)
        }
        return .offline
    }

    // MARK: Requêtes

    private static func json(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Requêtes à envoyer, dans l'ordre, pour charger ou décharger un modèle ; `nil` si le serveur n'est pas pilotable
    /// ou si l'adresse n'est pas locale.
    static func requests(kind: LocalServerKind, base: URL, model: LocalModelItem, load: Bool) -> [LocalControlRequest]? {
        guard kind.canControl, isLocal(base) else { return nil }
        func make(_ path: String, _ body: [String: Any], query: [URLQueryItem] = []) -> LocalControlRequest? {
            guard var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false),
                  let data = json(body) else { return nil }
            if !query.isEmpty { components.queryItems = query }
            guard let url = components.url, isLocal(url) else { return nil }
            return LocalControlRequest(url: url, body: data)
        }
        switch kind {
        case .ollama:
            let keepAlive: Any = load ? ollamaKeepAlive : 0
            return make("api/generate", ["model": model.name, "keep_alive": keepAlive]).map { [$0] }
        case .lmStudio:
            if load { return make("api/v1/models/load", ["model": model.name]).map { [$0] } }
            let unloads = model.instanceIDs.compactMap { make("api/v1/models/unload", ["instance_id": $0]) }
            return unloads.isEmpty || unloads.count != model.instanceIDs.count ? nil : unloads
        case .llamaRouter:
            let path = load ? "models/load" : "models/unload"
            let query = load ? [] : [URLQueryItem(name: "wait", value: "1")]
            return make(path, ["model": model.name], query: query).map { [$0] }
        case .openAI:
            return nil
        }
    }

    /// Envoie les requêtes l'une après l'autre. `send` rend le code HTTP, ou `nil` si le serveur est injoignable.
    /// Rend un message court en cas d'échec, `nil` si tout a réussi.
    static func perform(_ requests: [LocalControlRequest], load: Bool,
                        send: (LocalControlRequest) async -> Int?) async -> String? {
        for request in requests {
            guard let code = await send(request) else { return L10n.tr("Serveur injoignable", en: "Server unreachable") }
            if code == 401 || code == 403 { return L10n.tr("Accès refusé par le serveur", en: "Access denied by server") }
            if !(200..<300).contains(code) {
                return load
                    ? L10n.tr("Échec du chargement", en: "Failed to load")
                    : L10n.tr("Échec du déchargement", en: "Failed to unload")
            }
        }
        return nil
    }

    // MARK: Réseau

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 120  // le chargement d'un gros modèle prend du temps
        config.timeoutIntervalForResource = 180
        return URLSession(configuration: config, delegate: LocalServerProbe.NoRedirect(), delegateQueue: nil)
    }()

    static func send(_ request: LocalControlRequest) async -> Int? {
        guard isLocal(request.url) else { return nil }
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = request.body
        return await withCheckedContinuation { continuation in
            session.dataTask(with: urlRequest) { _, response, _ in
                continuation.resume(returning: (response as? HTTPURLResponse)?.statusCode)
            }.resume()
        }
    }
}

/// Application à proposer d'ouvrir quand son serveur est arrêté.
enum LocalServerApp {
    static let ollama = (name: "Ollama", bundleID: "com.electron.ollama")
    static let lmStudio = (name: "LM Studio", bundleID: "ai.elementlabs.lmstudio")

    /// Le type vu la dernière fois, sinon le port par défaut de l'application.
    static func guess(baseURL: String, lastKind: LocalServerKind?) -> (name: String, bundleID: String)? {
        switch lastKind {
        case .ollama: return ollama
        case .lmStudio: return lmStudio
        case .llamaRouter, .openAI: return nil
        case nil:
            switch LocalServerProbe.normalizedBaseURL(baseURL)?.port {
            case 11434: return ollama
            case 1234: return lmStudio
            default: return nil
            }
        }
    }

    static func installedURL(baseURL: String, lastKind: LocalServerKind?,
                             locate: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) })
        -> (name: String, url: URL)? {
        guard let app = guess(baseURL: baseURL, lastKind: lastKind), let url = locate(app.bundleID) else { return nil }
        return (app.name, url)
    }
}
