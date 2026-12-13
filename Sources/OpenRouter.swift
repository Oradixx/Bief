// Fournisseur OpenRouter : crédit restant, limite de la clé et consommation (jour, semaine, mois).
//
// La clé API est saisie dans les Réglages et gardée uniquement dans le Trousseau macOS : ni `UserDefaults`, ni fichier,
// ni journal. Elle ne part que vers openrouter.ai en HTTPS, et aucune redirection n’est suivie.
//
// API (https://openrouter.ai/docs/api-reference/limits) :
//   GET /api/v1/key      limite, reste, réinitialisation et consommation de la clé (USD)
//   GET /api/v1/credits  solde du compte ; peut être refusé à une clé ordinaire, il reste donc facultatif.

import Combine
import Security
import SwiftUI

// MARK: - Clé dans le Trousseau

struct OpenRouterKeychain: Sendable {
    let service: String
    private let account = "api-key"

    static let shared = OpenRouterKeychain(
        service: (Bundle.main.bundleIdentifier ?? "io.github.oradixx.M5Bar") + ".openrouter")

    /// Une clé tient sur une ligne, en ASCII imprimable : refuser le reste évite d’injecter un en-tête HTTP.
    static func normalized(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (8...512).contains(key.count),
              key.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }) else { return nil }
        return key
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func read() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let text = String(data: data, encoding: .utf8) else { return nil }
        return Self.normalized(text)
    }

    @discardableResult
    func save(_ raw: String) -> Bool {
        guard let key = Self.normalized(raw) else { return false }
        let data = Data(key.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    func delete() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

// MARK: - Réseau

enum OpenRouterClient {
    enum Failure: Error, Equatable {
        case unauthorized, forbidden, rateLimited, http(Int), network, malformed
    }

    static let host = "openrouter.ai"
    static let maxBytes = 1 << 18  // 256 Ko

    /// Ne suit aucune redirection : la clé ne quitte jamais openrouter.ai.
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
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    /// `path` : « key » ou « credits ». Toujours HTTPS vers l’hôte fixe.
    static func request(_ path: String, key: String) -> URLRequest? {
        guard let key = OpenRouterKeychain.normalized(key),
              let url = URL(string: "https://\(host)/api/v1/\(path)") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    static func failure(forStatus status: Int) -> Failure? {
        switch status {
        case 200..<300: nil
        case 401: .unauthorized
        case 403: .forbidden
        case 429: .rateLimited
        default: .http(status)
        }
    }

    /// Synchrone, à appeler hors du fil principal.
    static func fetch(_ path: String, key: String) -> Result<Data, Failure> {
        guard let request = request(path, key: key) else { return .failure(.malformed) }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var outcome: Result<Data, Failure> = .failure(.network)
        let task = session.dataTask(with: request) { data, response, error in
            defer { done.signal() }
            guard error == nil, let http = response as? HTTPURLResponse, http.url?.host == host,
                  http.url?.scheme == "https" else { return }
            if let failure = failure(forStatus: http.statusCode) { outcome = .failure(failure); return }
            guard let data, data.count <= maxBytes else { outcome = .failure(.malformed); return }
            outcome = .success(data)
        }
        task.resume()
        if done.wait(timeout: .now() + 20) == .timedOut {
            task.cancel()
            return .failure(.network)
        }
        return outcome
    }
}

// MARK: - Lecture des réponses

enum OpenRouterParser {
    struct KeyInfo: Equatable {
        var limit: Double?
        var limitRemaining: Double?
        var limitReset: String?
        var resetsAt: Date?  // réinitialisation de la limite de la clé
        var usage: Double?
        var daily: Double?
        var weekly: Double?
        var monthly: Double?
        var byokDaily: Double?
        var byokWeekly: Double?
        var byokMonthly: Double?
        var byokTotal: Double?
        var isFreeTier = false
        var expiresAt: Date?
    }

    struct Credits: Equatable {
        let total: Double
        let used: Double
        var remaining: Double { max(0, total - used) }
    }

    private static func amount(_ value: Any?) -> Double? {
        Values.number(value).flatMap { $0 >= 0 ? $0 : nil }
    }

    private static func date(_ value: Any?) -> Date? {
        (value as? String).flatMap(Values.timestamp)
    }

    static func parseKey(_ data: Data) -> KeyInfo? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let object = root["data"] as? [String: Any] else { return nil }
        var info = KeyInfo()
        info.limit = amount(object["limit"])
        info.limitRemaining = amount(object["limit_remaining"])
        info.limitReset = (object["limit_reset"] as? String)?.lowercased()
        info.usage = amount(object["usage"])
        info.daily = amount(object["usage_daily"])
        info.weekly = amount(object["usage_weekly"])
        info.monthly = amount(object["usage_monthly"])
        info.byokTotal = amount(object["byok_usage"])
        info.byokDaily = amount(object["byok_usage_daily"])
        info.byokWeekly = amount(object["byok_usage_weekly"])
        info.byokMonthly = amount(object["byok_usage_monthly"])
        info.isFreeTier = object["is_free_tier"] as? Bool ?? false
        info.expiresAt = date(object["expires_at"])
        // Sans limite propre à la clé, un budget effectif (garde-fou) en tient lieu.
        if let budget = object["effective_budget"] as? [String: Any] {
            if info.limit == nil, let limit = amount(budget["limit_usd"]) {
                info.limit = limit
                info.limitRemaining = amount(budget["remaining_usd"])
                    ?? amount(budget["spend_usd"]).map { max(0, limit - $0) }
                info.limitReset = (budget["reset_interval"] as? String)?.lowercased()
            }
            if info.limit != nil { info.resetsAt = date(budget["resets_at"]) }
        }
        let known = [info.limit, info.usage, info.daily, info.weekly, info.monthly]
        return known.contains { $0 != nil } ? info : nil
    }

    static func parseCredits(_ data: Data) -> Credits? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let object = root["data"] as? [String: Any],
              let total = amount(object["total_credits"]), let used = amount(object["total_usage"]) else { return nil }
        return Credits(total: total, used: used)
    }

    static func money(_ value: Double) -> String {
        let digits: ClosedRange<Int> = value.rounded() == value ? 0...0 : (value < 1 ? 2...4 : 2...2)
        return value.formatted(.currency(code: "USD").locale(Values.locale).precision(.fractionLength(digits)))
    }

    private static func period(_ reset: String?) -> (window: QuotaWindow, label: String, weekly: Bool)? {
        switch reset {
        case "daily": (.duration(86_400), L10n.tr("jour", en: "day"), false)
        case "weekly": (.duration(7 * 86_400), L10n.tr("sem.", en: "wk"), true)
        case "monthly": (.month, L10n.tr("mois", en: "month"), false)
        default: nil
        }
    }

    static func reading(key: KeyInfo, credits: Credits?, now: Date = Date()) -> Reading {
        var limits: [Quota] = []
        if let limit = key.limit, limit > 0 {
            let remaining = min(limit, max(0, key.limitRemaining ?? max(0, limit - (key.usage ?? 0))))
            let cycle = period(key.limitReset)
            var quota = Quota(
                id: "limit", title: L10n.tr("Limite de la clé", en: "Key limit"),
                used: Values.clamp((limit - remaining) / limit * 100),
                reset: cycle == nil ? nil : key.resetsAt.flatMap { $0 > now ? $0 : nil },
                weekly: cycle?.weekly ?? false, window: cycle?.window, period: cycle?.label,
                value: L10n.tr("\(money(remaining)) restants sur \(money(limit))",
                               en: "\(money(remaining)) left of \(money(limit))"))
            quota.timeZone = TimeZone(identifier: "UTC")
            if let expires = key.expiresAt, expires > now {
                quota.expiresIn = Int(ceil(expires.timeIntervalSince(now) / 86_400))
            }
            limits.append(quota)
        }
        if let credits {
            limits.append(Quota.counter(
                id: "balance", title: L10n.tr("Solde du compte", en: "Account balance"),
                value: L10n.tr("\(money(credits.remaining)) restants", en: "\(money(credits.remaining)) left"),
                detail: L10n.tr("\(money(credits.used)) consommés sur \(money(credits.total))",
                                en: "\(money(credits.used)) used of \(money(credits.total))")))
        }
        let spans: [(String, String, Double?, Double?)] = [
            ("day", L10n.tr("Aujourd’hui", en: "Today"), key.daily, key.byokDaily),
            ("week", L10n.tr("Semaine", en: "Week"), key.weekly, key.byokWeekly),
            ("month", L10n.tr("Mois", en: "Month"), key.monthly, key.byokMonthly),
        ]
        for (id, title, spent, byok) in spans {
            guard let spent else { continue }
            limits.append(Quota.counter(id: id, title: title, value: money(spent), detail: byokDetail(byok)))
        }
        // Rien d’autre à montrer du compte : au moins la consommation totale.
        if credits == nil, key.limit == nil || key.limit == 0, let total = key.usage {
            limits.append(Quota.counter(id: "total", title: L10n.tr("Total consommé", en: "Total used"),
                                        value: money(total), detail: byokDetail(key.byokTotal)))
        }
        if limits.isEmpty, let total = key.usage {
            limits.append(Quota.counter(id: "total", title: L10n.tr("Total consommé", en: "Total used"), value: money(total)))
        }
        return Reading(plan: nil, limits: limits, source: "OpenRouter")
    }

    private static func byokDetail(_ byok: Double?) -> String? {
        guard let byok, byok > 0 else { return nil }
        return L10n.tr("BYOK en plus : \(money(byok))", en: "BYOK on top: \(money(byok))")
    }
}

// MARK: - Fournisseur

enum OpenRouterProvider {
    static let id = "openrouter"

    static let definition = ProviderDefinition(
        id: id,
        name: "OpenRouter",
        logo: .svg("openrouter"),
        symbol: "arrow.triangle.branch",
        refreshInterval: 600,
        installURL: URL(string: "https://openrouter.ai/settings/keys"),
        unavailableText: { L10n.tr("Clé API à saisir", en: "API key required") },
        connect: { OpenRouterKeyPrompt.shared.request() },
        // Aucune ressource locale : la sonde lit la clé elle-même, et sans clé répond « connexion requise ».
        probe: { _ in probe(key: OpenRouterKeychain.shared.read()) }
    )

    static func message(for failure: OpenRouterClient.Failure) -> String {
        switch failure {
        case .unauthorized, .forbidden: L10n.tr("Clé API refusée par OpenRouter.", en: "API key rejected by OpenRouter.")
        case .rateLimited: L10n.tr("OpenRouter limite les requêtes : nouvel essai plus tard.", en: "OpenRouter is rate limiting: retrying later.")
        case .http(let status): L10n.tr("OpenRouter a répondu \(status).", en: "OpenRouter responded \(status).")
        case .network: L10n.tr("OpenRouter est injoignable.", en: "OpenRouter is unreachable.")
        case .malformed: L10n.tr("Réponse OpenRouter inattendue.", en: "Unexpected OpenRouter response.")
        }
    }

    /// `fetch` est injecté pour les essais : aucun accès réseau réel.
    static func probe(key: String?, now: Date = Date(),
                      fetch: (String, String) -> Result<Data, OpenRouterClient.Failure> = OpenRouterClient.fetch) -> ProbeResult {
        guard let key else { return .signedOut }
        switch fetch("key", key) {
        case .failure(.unauthorized): return .signedOut
        case .failure(let failure): return .failed(message(for: failure))
        case .success(let data):
            guard let info = OpenRouterParser.parseKey(data) else { return .failed(message(for: .malformed)) }
            var credits: OpenRouterParser.Credits?
            if case .success(let body) = fetch("credits", key) { credits = OpenRouterParser.parseCredits(body) }
            return .available(OpenRouterParser.reading(key: info, credits: credits, now: now))
        }
    }
}

// MARK: - Saisie de la clé

extension Notification.Name {
    /// Demande d’ouvrir les Réglages (volet Fournisseurs) pour saisir la clé OpenRouter.
    nonisolated static let openRouterKeyRequested = Notification.Name("io.github.oradixx.bief.openRouterKeyRequested")
}

@MainActor
final class OpenRouterKeyPrompt: ObservableObject {
    static let shared = OpenRouterKeyPrompt()
    @Published var requested = false

    func request() {
        requested = true
        NotificationCenter.default.post(name: .openRouterKeyRequested, object: nil)
    }
}

@MainActor
private final class OpenRouterKeyDraft: ObservableObject {
    @Published var key = ""
    @Published var testing = false
    @Published var message: String?
    @Published var ok = false
    @Published var stored = OpenRouterKeychain.shared.read() != nil

    var candidate: String? { OpenRouterKeychain.normalized(key) }

    func test() {
        guard let key = candidate, !testing else { return }
        testing = true
        message = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) { OpenRouterProvider.probe(key: key) }.value
            testing = false
            switch result {
            case .available(let reading):
                let count = reading.limits.count
                ok = true
                message = L10n.tr("OK · \(count) limite\(count > 1 ? "s" : "")", en: "OK · \(count) limit\(count > 1 ? "s" : "")")
            case .signedOut, .signedOutKeepingReading:
                ok = false
                message = OpenRouterProvider.message(for: .unauthorized)
            case .failed(let text):
                ok = false
                message = text
            }
        }
    }
}

struct OpenRouterKeySheet: View {
    @StateObject private var draft = OpenRouterKeyDraft()
    let saved: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("Clé API OpenRouter", en: "OpenRouter API key")).font(.title3.bold())
            Text(L10n.tr(
                "Crée une clé sur openrouter.ai/settings/keys. Elle est gardée dans le Trousseau macOS uniquement, et "
                    + "n’est envoyée qu’à openrouter.ai.",
                en: "Create a key at openrouter.ai/settings/keys. It is kept in the macOS Keychain only and is sent "
                    + "only to openrouter.ai."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SecureField(draft.stored ? L10n.tr("Clé enregistrée · saisir pour la remplacer", en: "Key saved · type to replace it")
                                     : "sk-or-…",
                        text: Binding(get: { draft.key }, set: { draft.key = $0; draft.message = nil }))
                .textFieldStyle(.roundedBorder)
            if let message = draft.message {
                Text(message).font(.caption).foregroundStyle(draft.ok ? Color.green : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if draft.stored {
                    Button(L10n.tr("Supprimer la clé", en: "Remove key"), role: .destructive) {
                        OpenRouterKeychain.shared.delete()
                        draft.stored = false
                        saved()
                        close()
                    }
                }
                Spacer()
                if draft.testing { ProgressView().controlSize(.small) }
                Button(L10n.tr("Tester", en: "Test")) { draft.test() }
                    .disabled(draft.candidate == nil || draft.testing)
                Button(L10n.tr("Annuler", en: "Cancel"), action: close).keyboardShortcut(.cancelAction)
                Button(L10n.tr("Enregistrer", en: "Save")) {
                    guard let key = draft.candidate else { return }
                    if OpenRouterKeychain.shared.save(key) {
                        draft.key = ""
                        saved()
                        close()
                    } else {
                        draft.ok = false
                        draft.message = L10n.tr("Le Trousseau a refusé l’enregistrement.", en: "The Keychain refused to save the key.")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.candidate == nil)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
