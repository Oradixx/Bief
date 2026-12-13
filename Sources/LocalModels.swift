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
    /// Identifiants des instances chargées (LM Studio les exige pour décharger).
    var instanceIDs: [String] = []
}

enum LocalServerStatus: Equatable, Sendable {
    case unknown
    case offline
    case idle
    case active([LocalModelItem])
    case invalidURL
}

enum LocalServerProbe {
    final class NoRedirect: NSObject, URLSessionTaskDelegate {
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

    static func inspect(_ config: LocalServerConfig) async -> LocalServerInfo {
        guard let base = normalizedBaseURL(config.baseURL) else { return .invalid }
        return await LocalServerControl.inspect(base: base, get: get)
    }

    static func probe(_ config: LocalServerConfig) async -> LocalServerStatus {
        await inspect(config).status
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
    @Published private(set) var infos: [UUID: LocalServerInfo] = [:]
    /// Modèles en cours de chargement ou de déchargement (`serveur|modèle`) : bloque le double clic.
    @Published private(set) var busy: Set<String> = []
    @Published private(set) var errors: [UUID: String] = [:]
    @Published var longLists: Set<UUID> = []
    private var lastKinds: [UUID: LocalServerKind] = [:]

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
            let results = await withTaskGroup(of: (UUID, LocalServerInfo).self) { group in
                for server in targets {
                    group.addTask { (server.id, await LocalServerProbe.inspect(server)) }
                }
                var map: [UUID: LocalServerInfo] = [:]
                for await (id, info) in group { map[id] = info }
                return map
            }
            for (id, info) in results where servers.contains(where: { $0.id == id }) { apply(info, to: id) }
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
        infos[id] = nil
        errors[id] = nil
        lastKinds[id] = nil
        persist()
    }

    func test(_ config: LocalServerConfig) async -> LocalServerStatus {
        let info = await LocalServerProbe.inspect(config)
        if servers.contains(where: { $0.id == config.id }) { apply(info, to: config.id) }
        return info.status
    }

    private func apply(_ info: LocalServerInfo, to id: UUID) {
        statuses[id] = info.status
        infos[id] = info
        if let kind = info.kind { lastKinds[id] = kind }
    }

    /// Modèles à afficher avec un interrupteur : chargés ou en cours d'abord, puis disponibles.
    func controllableModels(for server: LocalServerConfig) -> [LocalModelItem]? {
        guard let info = infos[server.id], let kind = info.kind, kind.canControl, !info.models.isEmpty else { return nil }
        return info.models.filter { $0.state != .available } + info.models.filter { $0.state == .available }
    }

    func isBusy(_ server: LocalServerConfig, _ item: LocalModelItem) -> Bool {
        busy.contains(server.id.uuidString + "|" + item.name)
    }

    func openableApp(for server: LocalServerConfig) -> (name: String, url: URL)? {
        LocalServerApp.installedURL(baseURL: server.baseURL, lastKind: lastKinds[server.id])
    }

    /// Charge ou décharge un modèle, puis relit l'état du serveur et rafraîchit la barre des menus.
    func setLoaded(_ server: LocalServerConfig, _ item: LocalModelItem, _ load: Bool) {
        let key = server.id.uuidString + "|" + item.name
        guard ExtensionSlots.usesBuiltinLocalModels, !busy.contains(key),
              let kind = infos[server.id]?.kind, let base = LocalServerProbe.normalizedBaseURL(server.baseURL),
              let requests = LocalServerControl.requests(kind: kind, base: base, model: item, load: load) else { return }
        busy.insert(key)
        errors[server.id] = nil
        Task {
            let message = await LocalServerControl.perform(requests, load: load, send: LocalServerControl.send)
            let info = await LocalServerProbe.inspect(server)
            busy.remove(key)
            if servers.contains(where: { $0.id == server.id }) {
                apply(info, to: server.id)
                errors[server.id] = message
            }
            ExtensionSlots.refreshBar()
            if message != nil {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                if errors[server.id] == message { errors[server.id] = nil }
            }
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(servers) {
            defaults.set(data, forKey: Self.serversKey)
        }
    }
}

// MARK: - Carte du panneau

struct LocalModelsCard: View {
    @ObservedObject private var languageStore = LanguageStore.shared
    @ObservedObject var model: LocalModelsStore
    let mac: MacStatus
    var compact = false
    var showMacStatus = true

    var body: some View {
        Card(compact: compact) {
            if model.allOffline && !model.expanded {
                Button { model.expanded = true } label: {
                    header(title: compact ? L10n.tr("Modèles locaux", en: "Local Models") : L10n.tr("Modèles locaux · arrêtés", en: "Local Models · offline"),
                           badge: compact ? L10n.tr("Arrêtés", en: "Offline") : nil,
                           help: L10n.tr("Serveurs locaux arrêtés. Cliquer pour les afficher.", en: "Local servers are offline. Click to show them.")) {
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityValue(L10n.tr("Replié", en: "Collapsed"))
            } else {
                if model.allOffline {
                    Button { model.expanded = false } label: {
                        header(title: L10n.tr("Modèles locaux", en: "Local Models"), help: L10n.tr("Serveurs locaux configurés", en: "Configured local servers")) {
                            Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(L10n.tr("Déplié", en: "Expanded"))
                } else {
                    header(title: L10n.tr("Modèles locaux", en: "Local Models"), help: L10n.tr("Serveurs locaux configurés", en: "Configured local servers")) { EmptyView() }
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
                    .help(L10n.tr("État thermique de macOS : le Mac ralentit.", en: "macOS thermal state: the Mac is slowing down."))
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var freeMemory: some View {
        if showMacStatus {
            let pressure = MacStatus.pressureLabel(mac.pressure)
            let free = MacStatus.gigabytes(mac.free)
            HStack(spacing: 3) {
                if pressure != nil {
                    Image(systemName: "exclamationmark.triangle").font(.caption2).accessibilityHidden(true)
                }
                Text(L10n.tr("\(free) libres", en: "\(free) free")).font(.caption2.monospacedDigit()).fixedSize()
            }
            .foregroundStyle(MacStatus.pressureColor(mac.pressure))
            .help(L10n.tr("Mémoire libre selon macOS. Orange ou rouge : pression mémoire élevée ou critique.", en: "Free memory reported by macOS. Orange or red indicates high or critical memory pressure."))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(pressure.map {
                L10n.tr("\(free) de mémoire libre, pression \($0)", en: "\(free) of free memory, \($0) pressure")
            } ?? L10n.tr("\(free) de mémoire libre", en: "\(free) of free memory"))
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
            if let models = model.controllableModels(for: server) {
                controllableList(server, models)
            } else if case .active(let items) = status {
                ForEach(items.prefix(3), id: \.name) { item in
                    HStack(spacing: 4) {
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        if let bytes = item.memoryBytes {
                            Text("≈ \(MacStatus.gigabytes(bytes))").monospacedDigit()
                        } else if item.state == .loading {
                            Text(L10n.tr("chargement…", en: "loading…"))
                        }
                    }
                    .font(.caption2).foregroundStyle(.secondary).padding(.leading, 13)
                    .accessibilityElement(children: .combine)
                }
                if items.count > 3 {
                    let remaining = items.count - 3
                    let suffix = remaining > 1 ? "s" : ""
                    Text(L10n.tr("+ \(remaining) autre\(suffix)", en: "+ \(remaining) more"))
                        .font(.caption2).foregroundStyle(.secondary).padding(.leading, 13)
                }
            }
            if status == .offline, let app = model.openableApp(for: server) {
                Button(L10n.tr("Ouvrir \(app.name)", en: "Open \(app.name)")) {
                    NSWorkspace.shared.openApplication(at: app.url, configuration: .init()) { _, _ in
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 3_000_000_000)
                            model.refresh()
                        }
                    }
                }
                .controlSize(.small).padding(.leading, 13)
                .help(L10n.tr("Ouvrir \(app.name) pour démarrer le serveur", en: "Open \(app.name) to start the server"))
            }
        }
        .help(server.baseURL)
    }

    @ViewBuilder
    private func controllableList(_ server: LocalServerConfig, _ models: [LocalModelItem]) -> some View {
        let all = model.longLists.contains(server.id)
        ForEach(all ? models : Array(models.prefix(3)), id: \.name) { item in
            HStack(spacing: 4) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if let bytes = item.memoryBytes {
                    Text("≈ \(MacStatus.gigabytes(bytes))").monospacedDigit()
                } else if item.state == .loading {
                    Text(L10n.tr("chargement…", en: "loading…"))
                }
                if model.isBusy(server, item) {
                    ProgressView().controlSize(.mini).accessibilityLabel(L10n.tr("Opération en cours pour \(item.name)", en: "Operation in progress for \(item.name)"))
                } else {
                    Toggle("", isOn: Binding(get: { item.state != .available },
                                             set: { model.setLoaded(server, item, $0) }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        .disabled(item.state == .loading)
                        .accessibilityLabel(L10n.tr("Charger \(item.name)", en: "Load \(item.name)"))
                }
            }
            .font(.caption2).foregroundStyle(.secondary).padding(.leading, 13)
        }
        if models.count > 3 {
            let remaining = models.count - 3
            let suffix = remaining > 1 ? "s" : ""
            Button(all ? L10n.tr("Réduire", en: "Show less") : L10n.tr("+ \(remaining) autre\(suffix)", en: "+ \(remaining) more")) {
                if all { model.longLists.remove(server.id) } else { model.longLists.insert(server.id) }
            }
            .buttonStyle(.plain).font(.caption2).foregroundStyle(.secondary).padding(.leading, 13)
        }
        if let error = model.errors[server.id] {
            Text(error).font(.caption2).foregroundStyle(.red).padding(.leading, 13)
        }
    }

    private func statusBadge(_ status: LocalServerStatus) -> (String, Color) {
        switch status {
        case .unknown: return (L10n.tr("Vérification…", en: "Checking…"), .secondary)
        case .offline: return (L10n.tr("Arrêté", en: "Offline"), .secondary)
        case .idle: return (L10n.tr("En veille", en: "Idle"), .blue)
        case .invalidURL: return (L10n.tr("URL invalide", en: "Invalid URL"), .red)
        case .active(let items):
            if items.contains(where: { $0.state == .loading }) { return (L10n.tr("Chargement…", en: "Loading…"), .orange) }
            if items.contains(where: { $0.state == .loaded }) { return (L10n.tr("Actif", en: "Active"), .green) }
            return (L10n.tr("Prêt", en: "Ready"), .green)
        }
    }
}

// MARK: - Volet de réglages

@MainActor
private final class LocalServerDraft: ObservableObject {
    @Published var name = ""
    @Published var baseURL = ""
    @Published var invalidServer = false
    @Published var testingID: UUID?
    @Published var testStatuses: [UUID: LocalServerStatus] = [:]

    var canAdd: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && LocalServerProbe.normalizedBaseURL(baseURL) != nil
    }
}

struct LocalModelsSettings: View {
    @ObservedObject var store: LocalModelsStore
    @ObservedObject private var languageStore = LanguageStore.shared
    @StateObject private var draft = LocalServerDraft()

    var body: some View {
        Text(LocalizedStringKey(L10n.tr(
            "Ajoute des serveurs locaux compatibles OpenAI (`/v1/models`) ou Ollama (`/api/ps`) pour suivre leur état et la mémoire du Mac dans Essentiel.",
            en: "Add local servers compatible with OpenAI (`/v1/models`) or Ollama (`/api/ps`) to see their status and Mac memory in Essential."
        )))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Text(L10n.tr("Ajouts rapides", en: "Quick setup")).font(.headline)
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
        Text(L10n.tr("Serveur personnalisé", en: "Custom server")).font(.headline)
        Card {
            HStack(spacing: 8) {
                TextField(L10n.tr("Nom", en: "Name"), text: $draft.name).textFieldStyle(.roundedBorder).frame(width: 140)
                    .accessibilityLabel(L10n.tr("Nom du serveur", en: "Server name"))
                TextField("http://127.0.0.1:8080", text: $draft.baseURL).textFieldStyle(.roundedBorder)
                    .accessibilityLabel(L10n.tr("Adresse HTTP du serveur local", en: "Local server HTTP address"))
                Button(L10n.tr("Ajouter", en: "Add")) {
                    if store.add(name: draft.name, baseURL: draft.baseURL) {
                        draft.name = ""
                        draft.baseURL = ""
                        draft.invalidServer = false
                    } else {
                        draft.invalidServer = true
                    }
                }
                .disabled(!draft.canAdd)
            }
            if draft.invalidServer {
                Text(L10n.tr("Saisis un nom et une adresse HTTP locale valide.",
                             en: "Enter a name and a valid local HTTP address."))
                    .font(.caption).foregroundStyle(.red)
            }
        }
        Text(L10n.tr("Serveurs configurés", en: "Configured servers")).font(.headline)
        Card {
            if store.servers.isEmpty {
                Text(L10n.tr("Aucun serveur local configuré.", en: "No local servers configured.")).foregroundStyle(.secondary)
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
                        if let status = draft.testStatuses[server.id] {
                            let (label, color) = note(for: status)
                            Text(label).font(.caption).foregroundStyle(color)
                        }
                        Button(draft.testingID == server.id ? L10n.tr("Test…", en: "Testing…") : L10n.tr("Tester", en: "Test")) {
                            draft.testingID = server.id
                            Task {
                                let status = await store.test(server)
                                draft.testingID = nil
                                draft.testStatuses[server.id] = status
                            }
                        }
                        .disabled(draft.testingID != nil)
                        Button {
                            draft.testStatuses[server.id] = nil
                            store.remove(server.id)
                        } label: {
                            Image(systemName: "trash")
                                .frame(minWidth: 24, minHeight: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L10n.tr("Supprimer \(server.name)", en: "Remove \(server.name)"))
                    }
                }
            }
        }
    }

    private func note(for status: LocalServerStatus) -> (String, Color) {
        switch status {
        case .active(let items):
            let suffix = items.count > 1 ? "s" : ""
            return (L10n.tr("Actif · \(items.count) modèle\(suffix)", en: "Active · \(items.count) model\(suffix)"), .green)
        case .idle: return (L10n.tr("En veille", en: "Idle"), .blue)
        case .offline: return (L10n.tr("Arrêté", en: "Offline"), .secondary)
        case .invalidURL: return (L10n.tr("URL invalide", en: "Invalid URL"), .red)
        case .unknown: return (L10n.tr("Inconnu", en: "Unknown"), .secondary)
        }
    }
}
