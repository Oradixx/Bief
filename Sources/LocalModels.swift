// Serveurs de modèles locaux configurables (Ollama, LM Studio, llama-server ou endpoint OpenAI-compatible) :
// sonde HTTP locale en lecture seule, carte du panneau (onglet Essentiel) et volet de réglages.

import SwiftUI

struct LocalServerConfig: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var baseURL: String
    var enabled: Bool

    init(id: UUID = UUID(), name: String, baseURL: String, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.enabled = enabled
    }

    static let presets: [(name: String, baseURL: String)] = [
        ("Ollama", "http://127.0.0.1:11434"),
        ("LM Studio", "http://127.0.0.1:1234"),
        ("llama-server", "http://127.0.0.1:8080"),
    ]
}

struct LocalModelItem: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case loaded, loading, available
    }

    let name: String
    let state: State
    var memoryBytes: UInt64? = nil
}

enum LocalServerStatus: Equatable, Sendable {
    case unknown
    case offline
    case idle
    case active([LocalModelItem])
    case invalidURL
}

enum LocalServerProbe {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 3
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func normalizedBaseURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty else { return nil }
        components.query = nil
        components.fragment = nil
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        let lower = path.lowercased()
        for suffix in ["/v1/models", "/api/ps", "/v1"] {
            if lower.hasSuffix(suffix) {
                path.removeLast(suffix.count)
                break
            }
        }
        while path.hasSuffix("/") { path.removeLast() }
        components.path = path
        return components.url
    }

    static func parseOllamaPS(_ data: Data) -> [LocalModelItem]? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let models = object["models"] as? [[String: Any]] else { return nil }
        return models.compactMap { entry in
            let name = (entry["name"] as? String) ?? (entry["model"] as? String)
            guard let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let vram = Values.number(entry["size_vram"]).flatMap { $0 > 0 ? UInt64($0) : nil }
            let size = Values.number(entry["size"]).flatMap { $0 > 0 ? UInt64($0) : nil }
            return LocalModelItem(name: name, state: .loaded, memoryBytes: vram ?? size)
        }
    }

    static func parseOpenAIModels(_ data: Data) -> LocalServerStatus? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = object["data"] as? [[String: Any]] else { return nil }
        let hasStatus = items.contains { ($0["status"] as? [String: Any])?["value"] is String }
        if hasStatus {
            let active: [LocalModelItem] = items.compactMap { item in
                guard let id = item["id"] as? String, !id.isEmpty,
                      let value = (item["status"] as? [String: Any])?["value"] as? String else { return nil }
                let state: LocalModelItem.State
                switch value {
                case "loaded": state = .loaded
                case "loading": state = .loading
                default: return nil
                }
                return LocalModelItem(name: id, state: state)
            }
            return active.isEmpty ? .idle : .active(active)
        }
        let available = items.compactMap { item -> LocalModelItem? in
            guard let id = item["id"] as? String, !id.isEmpty else { return nil }
            return LocalModelItem(name: id, state: .available)
        }
        return available.isEmpty ? .idle : .active(available)
    }

    private static func get(_ url: URL) async -> Data? {
        await withCheckedContinuation { continuation in
            session.dataTask(with: url) { data, response, _ in
                let ok = (response as? HTTPURLResponse)?.statusCode == 200
                continuation.resume(returning: ok ? data : nil)
            }.resume()
        }
    }

    static func probe(_ config: LocalServerConfig) async -> LocalServerStatus {
        guard let base = normalizedBaseURL(config.baseURL) else { return .invalidURL }
        if let data = await get(base.appendingPathComponent("api/ps")),
           let models = parseOllamaPS(data) {
            return models.isEmpty ? .idle : .active(models)
        }
        if let data = await get(base.appendingPathComponent("v1/models")),
           let status = parseOpenAIModels(data) {
            return status
        }
        return .offline
    }
}

@MainActor
final class LocalModelsStore: ObservableObject {
    static let shared = LocalModelsStore()

    private static let serversKey = "localServers"
    private static let showCardKey = "showLocalModelsCard"

    @Published private(set) var servers: [LocalServerConfig]
    @Published private(set) var statuses: [UUID: LocalServerStatus] = [:]
    @Published var showCard: Bool {
        didSet { defaults.set(showCard, forKey: Self.showCardKey) }
    }
    @Published var expanded = false

    private let defaults: UserDefaults
    private var refreshing = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.serversKey),
           let decoded = try? JSONDecoder().decode([LocalServerConfig].self, from: data) {
            servers = decoded
        } else {
            servers = []
        }
        showCard = defaults.object(forKey: Self.showCardKey) as? Bool ?? true
    }

    var enabledServers: [LocalServerConfig] { servers.filter(\.enabled) }

    var shouldShowCard: Bool {
        ExtensionSlots.usesBuiltinLocalModels && showCard && !enabledServers.isEmpty
    }

    var allOffline: Bool {
        guard !enabledServers.isEmpty else { return false }
        return enabledServers.allSatisfy { server in
            switch statuses[server.id] {
            case .offline, .invalidURL: true
            default: false
            }
        }
    }

    func status(for server: LocalServerConfig) -> LocalServerStatus {
        statuses[server.id] ?? .unknown
    }

    func refresh() {
        guard ExtensionSlots.usesBuiltinLocalModels, !enabledServers.isEmpty, !refreshing else { return }
        refreshing = true
        let targets = enabledServers
        Task {
            let results = await withTaskGroup(of: (UUID, LocalServerStatus).self) { group in
                for server in targets {
                    group.addTask { (server.id, await LocalServerProbe.probe(server)) }
                }
                var map: [UUID: LocalServerStatus] = [:]
                for await (id, status) in group { map[id] = status }
                return map
            }
            for (id, status) in results { statuses[id] = status }
            refreshing = false
        }
    }

    @discardableResult
    func add(name: String, baseURL: String, refresh: Bool = true) -> Bool {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, let normalized = LocalServerProbe.normalizedBaseURL(baseURL) else { return false }
        let normalizedString = normalized.absoluteString
        if let index = servers.firstIndex(where: {
            LocalServerProbe.normalizedBaseURL($0.baseURL)?.absoluteString == normalizedString
        }) {
            servers[index].name = cleanName
            servers[index].enabled = true
        } else {
            servers.append(LocalServerConfig(name: cleanName, baseURL: normalizedString))
        }
        persist()
        if refresh { self.refresh() }
        return true
    }

    func setEnabled(_ id: UUID, _ on: Bool) {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        servers[index].enabled = on
        persist()
        if on { refresh() }
    }

    func remove(_ id: UUID) {
        servers.removeAll { $0.id == id }
        statuses[id] = nil
        persist()
    }

    func test(_ config: LocalServerConfig) async -> LocalServerStatus {
        let status = await LocalServerProbe.probe(config)
        if servers.contains(where: { $0.id == config.id }) {
            statuses[config.id] = status
        }
        return status
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(servers) {
            defaults.set(data, forKey: Self.serversKey)
        }
    }
}

// MARK: - Carte du panneau

struct LocalModelsCard: View {
    @ObservedObject var model: LocalModelsStore
    let mac: MacStatus
    var compact = false
    var showMacStatus = true

    var body: some View {
        Card(compact: compact) {
            if model.allOffline && !model.expanded {
                Button { model.expanded = true } label: {
                    header(title: compact ? "Modèles locaux" : "Modèles locaux · arrêtés",
                           badge: compact ? "Arrêtés" : nil,
                           help: "Serveurs locaux arrêtés. Cliquer pour les afficher.") {
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityValue("Replié")
            } else {
                if model.allOffline {
                    Button { model.expanded = false } label: {
                        header(title: "Modèles locaux", help: "Serveurs locaux configurés") {
                            Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue("Déplié")
                } else {
                    header(title: "Modèles locaux", help: "Serveurs locaux configurés") { EmptyView() }
                }
                ForEach(model.enabledServers) { server in
                    serverRow(server)
                }
            }
        }
    }

    private func header(title: String, badge: String? = nil, help: String, @ViewBuilder trailing: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if compact {
                    CardHeader(title: title, badge: badge) { PanelSymbol(name: "cpu") } trailing: {
                        freeMemory
                        trailing()
                    }
                } else {
                    HStack(spacing: 7) {
                        Image(systemName: "cpu").frame(width: 18).panelLogoStyle().accessibilityHidden(true)
                        Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 4)
                        freeMemory
                        trailing()
                    }
                }
            }
            .help(help)
            if showMacStatus, let warning = MacStatus.thermalWarning(mac.thermal) {
                Label(warning.text, systemImage: "thermometer.medium").font(.caption2).foregroundStyle(warning.color)
                    .help("État thermique de macOS : le Mac ralentit.")
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var freeMemory: some View {
        if showMacStatus {
            let pressure = MacStatus.pressureLabel(mac.pressure)
            HStack(spacing: 3) {
                if pressure != nil {
                    Image(systemName: "exclamationmark.triangle").font(.caption2).accessibilityHidden(true)
                }
                Text("\(MacStatus.gigabytes(mac.free)) libres").font(.caption2.monospacedDigit()).fixedSize()
            }
            .foregroundStyle(MacStatus.pressureColor(mac.pressure))
            .help("Mémoire libre selon macOS. Orange ou rouge : pression mémoire élevée ou critique.")
            .accessibilityElement(children: .combine)
            .accessibilityLabel(pressure.map { "\(MacStatus.gigabytes(mac.free)) de mémoire libre, pression \($0)" }
                                ?? "\(MacStatus.gigabytes(mac.free)) de mémoire libre")
        }
    }

    private func serverRow(_ server: LocalServerConfig) -> some View {
        let status = model.status(for: server)
        let (label, color) = statusBadge(status)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(server.name).font(.callout.weight(.medium)).lineLimit(1)
                Spacer(minLength: 4)
                Text(label).font(.caption).foregroundStyle(color).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(server.baseURL)
            if case .active(let items) = status {
                ForEach(items.prefix(3), id: \.name) { item in
                    HStack(spacing: 4) {
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        if let bytes = item.memoryBytes {
                            Text("≈ \(MacStatus.gigabytes(bytes))").monospacedDigit()
                        } else if item.state == .loading {
                            Text("chargement…")
                        }
                    }
                    .font(.caption2).foregroundStyle(.secondary).padding(.leading, 13)
                    .accessibilityElement(children: .combine)
                }
                if items.count > 3 {
                    Text("+ \(items.count - 3) autre\(items.count - 3 > 1 ? "s" : "")")
                        .font(.caption2).foregroundStyle(.secondary).padding(.leading, 13)
                }
            }
        }
        .help(server.baseURL)
    }

    private func statusBadge(_ status: LocalServerStatus) -> (String, Color) {
        switch status {
        case .unknown: return ("Vérification…", .secondary)
        case .offline: return ("Arrêté", .secondary)
        case .idle: return ("En veille", .blue)
        case .invalidURL: return ("URL invalide", .red)
        case .active(let items):
            if items.contains(where: { $0.state == .loading }) { return ("Chargement…", .orange) }
            if items.contains(where: { $0.state == .loaded }) { return ("Actif", .green) }
            return ("Prêt", .green)
        }
    }
}

// MARK: - Volet de réglages

@MainActor
private final class LocalServerDraft: ObservableObject {
    @Published var name = ""
    @Published var baseURL = ""
    @Published var error: String?
    @Published var testingID: UUID?
    @Published var testNotes: [UUID: (text: String, color: Color)] = [:]

    var canAdd: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && LocalServerProbe.normalizedBaseURL(baseURL) != nil
    }
}

struct LocalModelsSettings: View {
    @ObservedObject var store: LocalModelsStore
    @StateObject private var draft = LocalServerDraft()

    var body: some View {
        Text("Ajoute des serveurs locaux compatibles OpenAI (`/v1/models`) ou Ollama (`/api/ps`) pour suivre leur état et la mémoire du Mac dans Essentiel.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Text("Ajouts rapides").font(.headline)
        HStack(spacing: 8) {
            ForEach(LocalServerConfig.presets, id: \.baseURL) { preset in
                let targetURL = LocalServerProbe.normalizedBaseURL(preset.baseURL)?.absoluteString ?? preset.baseURL
                let alreadyAdded = store.servers.contains {
                    (LocalServerProbe.normalizedBaseURL($0.baseURL)?.absoluteString ?? $0.baseURL) == targetURL
                }
                Button {
                    _ = store.add(name: preset.name, baseURL: preset.baseURL)
                } label: {
                    Label(preset.name, systemImage: alreadyAdded ? "checkmark" : "plus")
                }
                .disabled(alreadyAdded)
            }
        }
        Text("Serveur personnalisé").font(.headline)
        Card {
            HStack(spacing: 8) {
                TextField("Nom", text: $draft.name).textFieldStyle(.roundedBorder).frame(width: 140)
                    .accessibilityLabel("Nom du serveur")
                TextField("http://127.0.0.1:8080", text: $draft.baseURL).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Adresse HTTP du serveur local")
                Button("Ajouter") {
                    if store.add(name: draft.name, baseURL: draft.baseURL) {
                        draft.name = ""
                        draft.baseURL = ""
                        draft.error = nil
                    } else {
                        draft.error = "Saisis un nom et une adresse HTTP locale valide."
                    }
                }
                .disabled(!draft.canAdd)
            }
            if let error = draft.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        Text("Serveurs configurés").font(.headline)
        Card {
            if store.servers.isEmpty {
                Text("Aucun serveur local configuré.").foregroundStyle(.secondary)
            } else {
                ForEach(store.servers) { server in
                    HStack(spacing: 8) {
                        Toggle(isOn: Binding(get: { server.enabled }, set: { store.setEnabled(server.id, $0) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.name).fontWeight(.medium).lineLimit(1)
                                Text(server.baseURL).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.switch).controlSize(.small)
                        if let note = draft.testNotes[server.id] {
                            Text(note.text).font(.caption).foregroundStyle(note.color)
                        }
                        Button(draft.testingID == server.id ? "Test…" : "Tester") {
                            draft.testingID = server.id
                            Task {
                                let status = await store.test(server)
                                draft.testingID = nil
                                draft.testNotes[server.id] = note(for: status)
                            }
                        }
                        .disabled(draft.testingID != nil)
                        Button {
                            draft.testNotes[server.id] = nil
                            store.remove(server.id)
                        } label: {
                            Image(systemName: "trash")
                                .frame(minWidth: 24, minHeight: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Supprimer \(server.name)")
                    }
                }
            }
        }
    }

    private func note(for status: LocalServerStatus) -> (String, Color) {
        switch status {
        case .active(let items): ("Actif · \(items.count) modèle\(items.count > 1 ? "s" : "")", .green)
        case .idle: ("En veille", .blue)
        case .offline: ("Arrêté", .secondary)
        case .invalidURL: ("URL invalide", .red)
        case .unknown: ("Inconnu", .secondary)
        }
    }
}
