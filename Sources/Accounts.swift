import AppKit
import SwiftUI

enum AccountState: Equatable {
    case idle, loading, ready, signedOut, failed(String)
}

enum RefreshCadence: String, CaseIterable, Identifiable {
    case minutes5 = "5m"
    case minutes15 = "15m"
    case minutes30 = "30m"
    case hour1 = "1h"
    case manual = "manual"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .minutes5: "5 min"
        case .minutes15: "15 min"
        case .minutes30: "30 min"
        case .hour1: "1 h"
        case .manual: L10n.tr("Manuel", en: "Manual")
        }
    }

    var interval: TimeInterval? {
        switch self {
        case .minutes5: 300
        case .minutes15: 900
        case .minutes30: 1800
        case .hour1: 3600
        case .manual: nil
        }
    }
}

enum CardOrderMode: String, CaseIterable, Identifiable {
    case custom = "custom"
    case highestUsage = "highest"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .custom: L10n.tr("Ordre personnalisé", en: "Custom order")
        case .highestUsage: L10n.tr("Limites les plus élevées", en: "Highest limits")
        }
    }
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
    /// Nombre maximal de jauges affichées en mode automatique (1 à `BarMetrics.maximum`).
    @Published var barAutomaticLimit: Int {
        didSet {
            let clamped = max(1, min(BarMetrics.maximum, barAutomaticLimit))
            if clamped != barAutomaticLimit { barAutomaticLimit = clamped; return }
            defaults.set(clamped, forKey: "barAutomaticLimit")
        }
    }
    /// Identifiants cochés pour l’onglet Essentiel (réglage « essentials ») ; `nil` : jamais touché.
    @Published private(set) var checked: Set<String>?
    /// Identifiants des cartes masquées (réglage « hiddenProviders ») : le suivi continue.
    @Published private(set) var hidden: Set<String>
    @Published var refreshCadence: RefreshCadence {
        didSet { defaults.set(refreshCadence.rawValue, forKey: "refreshCadence") }
    }
    @Published var cardOrderMode: CardOrderMode {
        didSet { defaults.set(cardOrderMode.rawValue, forKey: "cardOrderMode") }
    }
    @Published private(set) var customOrder: [String]?
    let journal: UsageJournal
    private let locate: (Provider, String?) -> URL?
    private let customProbe: (@Sendable (Provider, URL) -> ProbeResult)?

    private let defaults: UserDefaults
    private var paths: [String: String]
    private var awaitingLogin: Set<Provider> = []
    private var requests: [Provider: (id: UUID, start: TimeInterval)] = [:]  // départ en temps de fonctionnement
    private var lastAttempt: [Provider: Date] = [:]
    private var lastClientAttempt: [Provider: Date] = [:]

    init(defaults: UserDefaults = .standard, journal: UsageJournal? = nil,
         locate: @escaping (Provider, String?) -> URL? = { $0.executable(customPath: $1) },
         probe: (@Sendable (Provider, URL) -> ProbeResult)? = nil) {
        self.journal = journal ?? UsageJournal()
        self.locate = locate
        self.customProbe = probe
        self.defaults = defaults
        barMetrics = BarMetrics.load(defaults)
        let storedAutoLimit = defaults.integer(forKey: "barAutomaticLimit")
        barAutomaticLimit = (1...BarMetrics.maximum).contains(storedAutoLimit) ? storedAutoLimit : BarMetrics.maximum
        checked = defaults.stringArray(forKey: "essentials").map(Set.init)
        enabled = Set((defaults.stringArray(forKey: "providers") ?? []).compactMap(Provider.init(rawValue:)))
        hidden = Set(defaults.stringArray(forKey: "hiddenProviders") ?? [])
        primary = defaults.string(forKey: "primary").flatMap(Provider.init(rawValue:))
        refreshCadence = defaults.string(forKey: "refreshCadence").flatMap(RefreshCadence.init(rawValue:)) ?? .minutes15
        cardOrderMode = defaults.string(forKey: "cardOrderMode").flatMap(CardOrderMode.init(rawValue:)) ?? .custom
        customOrder = defaults.stringArray(forKey: "providerOrder")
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
        let base = ExtensionSlots.providerOrder + Provider.allCases.filter { !ExtensionSlots.providerOrder.contains($0) }
        guard let customOrder else { return base }
        var seen = Set<Provider>()
        var result: [Provider] = []
        for id in customOrder {
            if let p = Provider(rawValue: id), seen.insert(p).inserted { result.append(p) }
        }
        return result + base.filter { !seen.contains($0) }
    }

    func highestUsage(of p: Provider, now: Date = Date()) -> Double? {
        readings[p]?.value.limits.compactMap { Forecast.used($0, now: now) }.max()
    }

    func sortedForDisplay(_ providers: [Provider], now: Date = Date()) -> [Provider] {
        switch cardOrderMode {
        case .custom:
            guard customOrder == nil else { return providers }
            let head = primary.flatMap { providers.contains($0) ? $0 : nil }
            return (head.map { [$0] } ?? []) + providers.filter { $0 != head }
        case .highestUsage:
            let base = orderedProviders
            return providers.sorted { a, b in
                let ua = highestUsage(of: a, now: now)
                let ub = highestUsage(of: b, now: now)
                if (ua != nil) != (ub != nil) { return ua != nil }
                if let ua, let ub, ua != ub { return ua > ub }
                if (a == primary) != (b == primary) { return a == primary }
                return (base.firstIndex(of: a) ?? .max) < (base.firstIndex(of: b) ?? .max)
            }
        }
    }

    private func saveProviderOrder(enabledOrder: [Provider]) {
        var full = customOrder ?? orderedProviders.map(\.rawValue)
        for id in orderedProviders.map(\.rawValue) where !full.contains(id) { full.append(id) }
        let enabledSet = Set(enabled.map(\.rawValue))
        let nextEnabled = enabledOrder.map(\.rawValue)
        var updated: [String] = []
        var index = 0
        for id in full {
            if enabledSet.contains(id) {
                if index < nextEnabled.count {
                    updated.append(nextEnabled[index])
                    index += 1
                }
            } else if !updated.contains(id) {
                updated.append(id)
            }
        }
        while index < nextEnabled.count {
            let id = nextEnabled[index]
            if !updated.contains(id) { updated.append(id) }
            index += 1
        }
        customOrder = updated
        defaults.set(updated, forKey: "providerOrder")
        if cardOrderMode != .custom { cardOrderMode = .custom }
    }

    func moveProvider(_ provider: Provider, offset: Int) {
        var list = customOrder == nil ? monitored : orderedProviders.filter(enabled.contains)
        guard let from = list.firstIndex(of: provider) else { return }
        let to = max(0, min(list.count - 1, from + offset))
        guard to != from else { return }
        list.remove(at: from)
        list.insert(provider, at: to)
        saveProviderOrder(enabledOrder: list)
    }

    func moveProvider(id: String, before targetID: String) {
        guard id != targetID, let source = Provider(rawValue: id), let target = Provider(rawValue: targetID) else { return }
        var list = customOrder == nil ? monitored : orderedProviders.filter(enabled.contains)
        guard let from = list.firstIndex(of: source), let to = list.firstIndex(of: target) else { return }
        list.remove(at: from)
        list.insert(source, at: to)
        saveProviderOrder(enabledOrder: list)
    }

    func resetProviderOrder() {
        customOrder = nil
        defaults.removeObject(forKey: "providerOrder")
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
        sortedForDisplay(orderedProviders.filter(enabled.contains))
    }

    /// Fournisseurs suivis dont la carte et les jauges sont affichées.
    var shown: [Provider] { monitored.filter { !isHidden($0) } }
    var sections: (essential: [Provider], others: [Provider]) {
        let pinPrimary = cardOrderMode == .custom && customOrder == nil
        return Essentials.split(followed: shown, primary: primary, checked: checked, pinPrimary: pinPrimary)
    }

    /// Répartition en mode « quotas prioritaires » : Essentiel montre les fournisseurs ayant au moins une limite
    /// prioritaire (triés par urgence décroissante, sans fixer de principal) ; Abonnements garde les autres.
    func prioritySections(now: Date = Date(), calendar: Calendar = .current) -> (essential: [Provider], others: [Provider]) {
        let ranked = shown.enumerated().compactMap { offset, provider -> (provider: Provider, score: Double, isRisk: Int, used: Double, rank: Int)? in
            guard let rawLimits = readings[provider]?.value.limits else { return nil }
            let limits = Essentials.essentialLimits(for: provider, in: rawLimits)
            let prioritized = BarMetrics.priorityQuotas(in: limits, now: now, calendar: calendar)
            guard let top = prioritized.first, let p = BarMetrics.priority(top, now: now, calendar: calendar) else { return nil }
            return (provider, p.score, p.isRisk ? 1 : 0, Forecast.used(top, now: now) ?? 0, -offset)
        }
        .sorted { ($0.isRisk, $0.score, $0.used, $0.rank) > ($1.isRisk, $1.score, $1.used, $1.rank) }
        .map(\.provider)
        let prioritizedSet = Set(ranked)
        return (ranked, shown.filter { !prioritizedSet.contains($0) })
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
        picker.message = L10n.tr("Choisis l’exécutable \(p.executableName) installé sur ton Mac.",
                                 en: "Choose the \(p.executableName) executable installed on your Mac.")
        guard picker.runModal() == .OK, let url = picker.url else { return }
        guard url.lastPathComponent == p.executableName, FileManager.default.isExecutableFile(atPath: url.path),
              !url.hasDirectoryPath else {
            actionError = L10n.tr("Sélectionne le fichier exécutable \(p.executableName).",
                                  en: "Select the \(p.executableName) executable file.")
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
        lastClientAttempt[p] = nil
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

    func backgroundClientInterval(for p: Provider) -> TimeInterval? {
        refreshCadence.interval.map { max($0, p.clientInterval) }
    }

    func staleAge(for p: Provider) -> TimeInterval {
        guard let interval = backgroundClientInterval(for: p) else { return 3600 }
        return interval <= 900 ? 3600 : interval * 2 + 1800
    }

    func isStale(_ p: Provider, date: Date, now: Date = Date()) -> Bool {
        now.timeIntervalSince(date) > staleAge(for: p)
    }

    func refreshDue(discovering: Bool = true, now: Date = Date()) {
        if discovering { discover() }
        for p in monitored {
            if abandonIfTimedOut(p, now: now) { continue }
            if p.refreshInterval < p.clientInterval {
                let officialDue = lastClientAttempt[p] == nil
                    || backgroundClientInterval(for: p).map { now.timeIntervalSince(lastClientAttempt[p]!) >= $0 } == true
                if now.timeIntervalSince(lastAttempt[p] ?? .distantPast) >= p.refreshInterval {
                    start(p, quiet: !officialDue || readings[p] != nil, official: officialDue, now: now)
                }
            } else if lastAttempt[p] == nil {
                start(p, quiet: false, official: true, now: now)
            } else if let interval = backgroundClientInterval(for: p),
                      now.timeIntervalSince(lastAttempt[p] ?? .distantPast) >= interval {
                start(p, quiet: false, official: true, now: now)
            }
        }
    }

    /// Actualisation à l’ouverture du panneau, bornée par `debounce` entre deux relevés clients.
    func refreshOnOpen(debounce: TimeInterval = 60, now: Date = Date()) {
        discover()
        for p in monitored {
            if abandonIfTimedOut(p, now: now) { continue }
            guard now.timeIntervalSince(lastClientAttempt[p] ?? .distantPast) >= debounce else { continue }
            if requests[p] == nil { ProviderRegistry.forgetOfficial(p) }
            start(p, quiet: readings[p] != nil, official: true, now: now)
        }
    }

    /// Relecture demandée : le client officiel est relancé, même si un complément rapide rejouerait sa dernière réponse.
    func refresh(_ p: Provider) {
        guard enabled.contains(p) else { return }
        if requests[p] == nil { ProviderRegistry.forgetOfficial(p) }
        start(p, official: true)
    }

    private func isIdle(_ p: Provider) -> Bool {
        switch states[p] {
        case nil, .idle: true
        default: false
        }
    }

    private func abandonIfTimedOut(_ p: Provider, now: Date) -> Bool {
        guard let pending = requests[p] else { return false }
        let limit = min(p.clientInterval, 300)
        guard ProcessInfo.processInfo.systemUptime - pending.start >= limit else { return false }
        requests[p] = nil
        lastAttempt[p] = now
        lastClientAttempt[p] = now
        states[p] = .failed(L10n.tr("\(p.name) n’a pas répondu à temps.", en: "\(p.name) did not respond in time."))
        return true
    }

    private func start(_ p: Provider, quiet: Bool = false, official: Bool = true, now: Date = Date()) {
        guard enabled.contains(p) else { return }
        if requests[p] != nil {
            _ = abandonIfTimedOut(p, now: now)
            return
        }
        lastAttempt[p] = now
        if official { lastClientAttempt[p] = now }
        guard let executable = clients[p] else {
            states[p] = .failed(p.builtin == nil ? p.unavailableStatus : L10n.tr("Client introuvable. Vérifie son installation.", en: "Client not found. Check its installation."))
            return
        }
        let request = UUID()
        requests[p] = (request, ProcessInfo.processInfo.systemUptime)
        if !quiet || isIdle(p) { states[p] = .loading }
        let maxAge = backgroundClientInterval(for: p) ?? .infinity
        let customProbe = self.customProbe
        Task {
            let result = await Task.detached(priority: .utility) {
                if let customProbe { return customProbe(p, executable) }
                return p.probe(at: executable, officialMaxAge: maxAge)
            }.value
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

    /// Âge du plus ancien relevé parmi ces cartes ; `old` au-delà du seuil de la cadence. `nil` : aucune carte.
    func readingAge(of providers: [Provider], now: Date) -> (text: String, old: Bool)? {
        if providers.contains(where: { if case .loading = states[$0] { true } else { false } }) {
            return (L10n.tr("Actualisation…", en: "Refreshing…"), false)
        }
        guard !providers.isEmpty else { return nil }
        let dated = providers.compactMap { p in readings[p].map { (provider: p, date: $0.date) } }
        guard let oldest = dated.map(\.date).min() else { return (L10n.tr("Aucun relevé", en: "No reading"), false) }
        let age = now.timeIntervalSince(oldest)
        let old = dated.contains { isStale($0.provider, date: $0.date, now: now) }
        return (L10n.tr("Relevé ", en: "Read ") + Self.age(age), old)
    }

    nonisolated static func age(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        if minutes < 1 { return L10n.tr("à l’instant", en: "just now") }
        if minutes < 60 { return L10n.tr("il y a \(minutes) min", en: "\(minutes) min ago") }
        if minutes < 48 * 60 {
            let hours = minutes / 60, rest = String(format: "%02d", minutes % 60)
            return L10n.tr("il y a \(hours) h \(rest)", en: "\(hours) h \(rest) min ago")
        }
        return L10n.tr("il y a \(minutes / 1440) j", en: "\(minutes / 1440) d ago")
    }

    func status(_ p: Provider) -> String {
        guard let client = clients[p] else { return p.unavailableStatus }
        switch states[p] ?? .idle {
        case .idle: return p.builtin == nil || !p.isClient(client) ? L10n.tr("Source détectée", en: "Source detected") : L10n.tr("Client détecté", en: "Client detected")
        case .loading: return L10n.tr("Lecture du quota…", en: "Reading quota…")
        case .ready: return readings[p]?.value.plan ?? L10n.tr("Session reconnue", en: "Session recognized")
        case .signedOut: return L10n.tr("Connexion requise", en: "Sign-in required")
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
        let gauges = BarMetrics.pick(barMetrics, from: candidates, primary: primary, now: now,
                                     automaticLimit: barAutomaticLimit)
        // Quand la barre attend le quota du principal mais n’a aucun pourcentage à montrer, afficher son logo seul.
        if gauges.isEmpty, barMetrics.contains(BarMetrics.primaryMax), let primary, enabled.contains(primary) {
            return (gauges, primary)
        }
        return (gauges, nil)
    }

    private func gauges(of provider: Provider, now: Date) -> [BarGauge] {
        guard let sample = readings[provider] else { return [] }
        let age = now.timeIntervalSince(sample.date)
        let limit = staleAge(for: provider)
        if !ExtensionSlots.keepsOldBarReadings {
            guard clients[provider] != nil else { return [] }
            if refreshCadence != .manual, age >= limit { return [] }
            if case .failed = states[provider] { return [] }
        }
        let oldAge = age > limit ? Self.age(age) : nil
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
            .map { (id: $0, name: L10n.tr("\($0) (absente)", en: "\($0) (missing)")) }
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
            actionError = L10n.tr("Le client de connexion \(command) est introuvable à côté de \(client.lastPathComponent).",
                                  en: "The sign-in client \(command) was not found next to \(client.lastPathComponent).")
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
                actionError = L10n.tr("Terminal est introuvable.", en: "Terminal not found.")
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
