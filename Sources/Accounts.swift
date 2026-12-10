import AppKit
import SwiftUI

enum AccountState: Equatable {
    case idle, loading, ready, signedOut, failed(String)
}

@MainActor
final class Accounts: ObservableObject {
    @Published private(set) var clients: [Provider: URL] = [:]
    @Published private(set) var enabled: Set<Provider>
    @Published private(set) var primary: Provider?
    @Published private(set) var states: [Provider: AccountState] = [:]
    @Published private(set) var readings: [Provider: (value: Reading, date: Date)] = [:]
    @Published var actionError: String?
    /// Limites choisies pour la barre (voir `BarMetrics`).
    @Published private(set) var barMetrics: [String]
    /// Identifiants cochés pour l’onglet Essentiel (réglage « essentials ») ; `nil` : jamais touché.
    @Published private(set) var checked: Set<String>?
    /// Identifiants des cartes masquées (réglage « hiddenProviders ») : le suivi continue.
    @Published private(set) var hidden: Set<String>
    let journal: UsageJournal
    private let locate: (Provider, String?) -> URL?
    private let probe: @Sendable (Provider, URL) -> ProbeResult

    private let defaults: UserDefaults
    private var paths: [String: String]
    private var awaitingLogin: Set<Provider> = []
    private var requests: [Provider: (id: UUID, start: TimeInterval)] = [:]  // départ en temps de fonctionnement
    private var lastAttempt: [Provider: Date] = [:]

    init(defaults: UserDefaults = .standard, journal: UsageJournal? = nil,
         locate: @escaping (Provider, String?) -> URL? = { $0.executable(customPath: $1) },
         probe: @escaping @Sendable (Provider, URL) -> ProbeResult = { $0.probe(at: $1) }) {
        self.journal = journal ?? UsageJournal()
        self.locate = locate
        self.probe = probe
        self.defaults = defaults
        barMetrics = BarMetrics.load(defaults)
        checked = defaults.stringArray(forKey: "essentials").map(Set.init)
        enabled = Set((defaults.stringArray(forKey: "providers") ?? []).compactMap(Provider.init(rawValue:)))
        hidden = Set(defaults.stringArray(forKey: "hiddenProviders") ?? [])
        primary = defaults.string(forKey: "primary").flatMap(Provider.init(rawValue:))
        paths = defaults.dictionary(forKey: "clientPaths") as? [String: String] ?? [:]
        // Repli d’affichage seulement : le réglage n’est pas réécrit.
        if primary.map(enabled.contains) != true { primary = fallBackChoice }
        discover()
    }

    // Les identifiants non enregistrés (autre édition, autre version) restent dans les réglages tels quels.
    private func saveEnabled() {
        let unknown = (defaults.stringArray(forKey: "providers") ?? []).filter { Provider(rawValue: $0) == nil }
        defaults.set(Provider.allCases.filter(enabled.contains).map(\.rawValue) + unknown, forKey: "providers")
    }

    var orderedProviders: [Provider] {
        let first = ExtensionSlots.providerOrder
        return first + Provider.allCases.filter { !first.contains($0) }
    }

    /// Premier fournisseur suivi dont la carte est affichée, à défaut le premier suivi.
    private var fallBackChoice: Provider? {
        let followed = orderedProviders.filter(enabled.contains)
        return followed.first { !hidden.contains($0.rawValue) } ?? followed.first
    }

    /// Choix automatique : il ne remplace pas un fournisseur principal inconnu, contrairement à `select`.
    private func fallBack(to p: Provider?) {
        if let stored = defaults.string(forKey: "primary"), Provider(rawValue: stored) == nil { primary = p }
        else { select(p) }
    }

    var monitored: [Provider] {
        orderedProviders.filter(enabled.contains).sorted { $0 == primary && $1 != primary }
    }

    /// Fournisseurs suivis dont la carte et les jauges sont affichées.
    var shown: [Provider] { monitored.filter { !isHidden($0) } }
    var sections: (essential: [Provider], others: [Provider]) {
        Essentials.split(followed: shown, primary: primary, checked: checked)
    }

    /// Le fournisseur principal ne se masque pas : il reste en tête d’Essentiel.
    func isHidden(_ p: Provider) -> Bool { p != primary && hidden.contains(p.rawValue) }

    // Les identifiants non enregistrés restent masqués.
    func setHidden(_ p: Provider, _ on: Bool) {
        guard on != hidden.contains(p.rawValue), !on || p != primary else { return }
        if on { hidden.insert(p.rawValue) } else { hidden.remove(p.rawValue) }
        defaults.set(hidden.sorted(), forKey: "hiddenProviders")
    }

    func isChecked(_ p: Provider) -> Bool { checked?.contains(p.rawValue) ?? true }

    // Les identifiants non enregistrés restent cochés : ils reviennent avec leur fournisseur.
    func setEssential(_ p: Provider, _ on: Bool) {
        var set = checked ?? Set(enabled.map(\.rawValue))
        if on { set.insert(p.rawValue) } else { set.remove(p.rawValue) }
        checked = set
        defaults.set(set.sorted(), forKey: "essentials")
    }

    func isUnused(_ p: Provider, now: Date) -> Bool {
        guard case .ready = states[p], let sample = readings[p] else { return false }
        return Essentials.isUnused(p, sample.value, now: now)
    }

    func discover() {
        var found: [Provider: URL] = [:]
        for p in Provider.allCases { found[p] = locate(p, paths[p.rawValue]) }
        if found != clients { clients = found }
    }

    func choosePath(for p: Provider) {
        guard p.builtin != nil else { return }
        let picker = NSOpenPanel()
        picker.message = "Choisis l’exécutable \(p.executableName) installé sur ton Mac."
        guard picker.runModal() == .OK, let url = picker.url else { return }
        guard url.lastPathComponent == p.executableName, FileManager.default.isExecutableFile(atPath: url.path),
              !url.hasDirectoryPath else {
            actionError = "Sélectionne le fichier exécutable \(p.executableName)."
            return
        }
        paths[p.rawValue] = url.path
        defaults.set(paths, forKey: "clientPaths")
        requests[p] = nil
        states[p] = nil
        readings[p] = nil
        discover()
        if enabled.contains(p) { refresh(p) }
    }

    /// Un fournisseur suivi après coup arrive dans Essentiel, même si les cartes cochées ont déjà été choisies.
    func follow(_ p: Provider) {
        enabled.insert(p)
        saveEnabled()
        if checked != nil { setEssential(p, true) }
        if primary == nil { fallBack(to: p) }
        refresh(p)
    }

    func stop(_ p: Provider) {
        enabled.remove(p)
        saveEnabled()
        setHidden(p, false)  // un nouveau suivi repart avec sa carte
        requests[p] = nil
        states[p] = nil
        readings[p] = nil
        lastAttempt[p] = nil
        if primary == p { fallBack(to: fallBackChoice) }
    }

    func select(_ p: Provider?) {
        guard p.map(enabled.contains) != false else { return }
        // L’ancien principal reste dans Essentiel, parmi les autres.
        if checked != nil, let previous = primary, previous != p, enabled.contains(previous) { setEssential(previous, true) }
        if let p { setHidden(p, false) }
        primary = p
        defaults.set(p?.rawValue, forKey: "primary")
    }

    /// Battement de l’application : une minute, plus court seulement si un complément se relit plus vite (au plus 1 s).
    static func heartbeat(for providers: [Provider] = Provider.allCases) -> TimeInterval {
        min(60, max(1, providers.map(\.refreshInterval).min() ?? 60))
    }

    func refreshDue(discovering: Bool = true) {
        if discovering { discover() }
        for p in monitored {
            // Un fournisseur relu souvent reste sans clignotement pendant la relecture.
            if Date().timeIntervalSince(lastAttempt[p] ?? .distantPast) >= p.refreshInterval {
                start(p, quiet: p.refreshInterval < p.clientInterval)
            }
        }
    }

    /// Relecture demandée : le client officiel est relancé, même si un complément rapide rejouerait sa dernière réponse.
    func refresh(_ p: Provider) {
        guard enabled.contains(p) else { return }
        if requests[p] == nil { ProviderRegistry.forgetOfficial(p) }
        start(p)
    }

    private func isIdle(_ p: Provider) -> Bool {
        switch states[p] {
        case nil, .idle: true
        default: false
        }
    }

    private func start(_ p: Provider, quiet: Bool = false) {
        guard enabled.contains(p) else { return }
        if let pending = requests[p] {
            // Sonde jamais revenue : abandonnée sans en relancer une aussitôt ; sa réponse tardive sera ignorée.
            // Comme le délai des sondes, la durée ne compte pas la mise en veille du Mac.
            if ProcessInfo.processInfo.systemUptime - pending.start >= p.clientInterval {
                requests[p] = nil
                lastAttempt[p] = Date()
                states[p] = .failed("\(p.name) n’a pas répondu à temps.")
            }
            return
        }
        lastAttempt[p] = Date()
        guard let executable = clients[p] else {
            states[p] = .failed(p.builtin == nil ? p.unavailableStatus : "Client introuvable. Vérifie son installation.")
            return
        }
        let request = UUID()
        requests[p] = (request, ProcessInfo.processInfo.systemUptime)
        if !quiet || isIdle(p) { states[p] = .loading }
        Task { [probe] in
            let result = await Task.detached(priority: .utility) { probe(p, executable) }.value
            guard requests[p]?.id == request else { return }
            requests[p] = nil
            switch result {
            case .available(let value):
                saveReading(value, for: p)
                if states[p] != .ready { states[p] = .ready }
            case .signedOut:
                if readings[p] != nil { readings[p] = nil }
                if states[p] != .signedOut { states[p] = .signedOut }
            case .signedOutKeepingReading(let fallback):
                if let fallback { saveReading(fallback, for: p) }
                if states[p] != .signedOut { states[p] = .signedOut }
            case .failed(let reason):
                if states[p] != .failed(reason) { states[p] = .failed(reason) }
            }
        }
    }

    private func saveReading(_ value: Reading, for provider: Provider) {
        let date = value.date(readAt: Date())
        // Une relecture datée ne remplace le relevé que si elle est plus récente.
        if value.observedAt != nil, let shown = readings[provider], date <= shown.date { return }
        let reading = value.dated(at: date)
        readings[provider] = (reading, date)
        journal.record(reading, for: provider, at: date)
    }

    func isReady(_ p: Provider) -> Bool {
        if case .ready = states[p] { true } else { false }
    }

    /// Âge du plus ancien relevé parmi ces cartes ; `old` au-delà d’une heure. `nil` : aucune carte.
    func readingAge(of providers: [Provider], now: Date) -> (text: String, old: Bool)? {
        if providers.contains(where: { if case .loading = states[$0] { true } else { false } }) {
            return ("Actualisation…", false)
        }
        guard !providers.isEmpty else { return nil }
        guard let oldest = providers.compactMap({ readings[$0]?.date }).min() else { return ("Aucun relevé", false) }
        let age = now.timeIntervalSince(oldest)
        return ("Relevé " + Self.age(age), age > 3600)
    }

    nonisolated static func age(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        if minutes < 1 { return "à l’instant" }
        if minutes < 60 { return "il y a \(minutes) min" }
        if minutes < 48 * 60 { return "il y a \(minutes / 60) h \(String(format: "%02d", minutes % 60))" }
        return "il y a \(minutes / 1440) j"
    }

    func status(_ p: Provider) -> String {
        guard let client = clients[p] else { return p.unavailableStatus }
        switch states[p] ?? .idle {
        case .idle: return p.builtin == nil || !p.isClient(client) ? "Source détectée" : "Client détecté"
        case .loading: return "Lecture du quota…"
        case .ready: return readings[p]?.value.plan ?? "Session reconnue"
        case .signedOut: return "Connexion requise"
        case .failed(let message): return message
        }
    }

    func toggleBarMetric(_ id: String) {
        barMetrics = BarMetrics.toggle(id, in: barMetrics)
        defaults.set(barMetrics, forKey: "barMetrics")
    }

    /// Ce que montre la barre ; à égalité, le principal l’emporte.
    var barPresentation: (gauges: [BarGauge], fallback: Provider?) {
        let now = Date()
        let candidates = shown.flatMap { gauges(of: $0, now: now) }
        let gauges = BarMetrics.pick(barMetrics, from: candidates, primary: primary, now: now)
        // Quand la barre attend le quota du principal mais n’a aucun pourcentage à montrer, afficher son logo seul.
        if gauges.isEmpty, barMetrics.contains(BarMetrics.primaryMax), let primary, enabled.contains(primary) {
            return (gauges, primary)
        }
        return (gauges, nil)
    }

    private func gauges(of provider: Provider, now: Date) -> [BarGauge] {
        guard let sample = readings[provider] else { return [] }
        let age = now.timeIntervalSince(sample.date)
        if !ExtensionSlots.keepsOldBarReadings {
            guard clients[provider] != nil, age < 3600 else { return [] }
            if case .failed = states[provider] { return [] }
        }
        let oldAge = age > 3600 ? Self.age(age) : nil
        return sample.value.limits.filter { $0.used?.isFinite == true && ($0.reset ?? .distantFuture) > now }
            .map { BarGauge(provider: provider, quota: $0, oldAge: oldAge) }
    }

    /// Choix du volet Barre de menus : les modes, chaque limite en pourcentage relevée, puis les choix devenus absents,
    /// pour qu’ils restent décochables.
    var barOptions: [(id: String, name: String)] {
        let limits = shown.flatMap { p in
            (readings[p]?.value.limits ?? []).filter { $0.used != nil }
                .map { (id: BarGauge(provider: p, quota: $0).id, name: "\(p.name) · \($0.title)") }
        }
        let options = BarMetrics.modes + limits
        return options + barMetrics.filter { id in !options.contains { $0.id == id } }
            .map { (id: $0, name: "\($0) (absente)") }
    }

    func returnedFromLogin() {
        let pending = awaitingLogin
        awaitingLogin.removeAll()
        discover()
        for p in pending where enabled.contains(p) { refresh(p) }
    }

    /// La connexion d’un fournisseur intégré passe par son client : la source d’un complément ne suffit pas.
    func canConnect(_ p: Provider) -> Bool {
        p.canConnect && clients[p].map(p.isClient) != false
    }

    func connect(_ p: Provider) {
        if p.builtin == nil {
            guard p.canConnect else { return }
            awaitingLogin.insert(p)
            p.runConnect()
            return
        }
        guard let client = clients[p], p.isClient(client), let command = p.loginCommand.first else { return }
        let login = command == client.lastPathComponent ? client : client.deletingLastPathComponent().appendingPathComponent(command)
        guard FileManager.default.isExecutableFile(atPath: login.path) else {
            actionError = "Le client de connexion \(command) est introuvable à côté de \(client.lastPathComponent)."
            return
        }
        do {
            // Terminal runs only the chosen executable and the provider’s fixed login arguments.
            func quote(_ word: String) -> String { "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            // Le nom du bundle ne doit pas ouvrir un sous-dossier.
            let prefix = AppIdentity.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            let script = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString).command")
            let path = login.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            let args = ([login.path] + Array(p.loginCommand.dropFirst())).map(quote).joined(separator: " ")
            let body = "#!/bin/sh\n/bin/rm -f -- \"$0\"\ncd \"$HOME\" || exit 1\nexport PATH=" + quote(path) + "\nexec " + args + "\n"
            try body.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                try? FileManager.default.removeItem(at: script)
                actionError = "Terminal est introuvable."
                return
            }
            awaitingLogin.insert(p)
            NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: .init()) { _, error in
                if let error {
                    try? FileManager.default.removeItem(at: script)
                    Task { @MainActor in self.actionError = error.localizedDescription }
                }
            }
        } catch { actionError = error.localizedDescription }
    }
}
