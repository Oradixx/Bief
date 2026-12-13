// Fournisseur OpenRouter : lecture de réponses JSON d’exemple, client et Trousseau. Aucun accès au réseau réel.

import Foundation

@main
@MainActor
enum OpenRouterTests {
    static var failures = 0

    static func expect(_ condition: Bool, _ name: String, line: UInt = #line) {
        if !condition {
            failures += 1
            print("ÉCHEC ligne \(line) : \(name)")
        }
    }

    static let now = ISO8601DateFormatter().date(from: "2026-11-20T12:00:00Z")!

    static let limited = """
    {"data":{"label":"sk-or-v1-abc...6ed","limit":500,"limit_reset":"weekly","limit_remaining":406.5,
    "effective_budget":{"scope":"key_limit","limit_usd":500,"spend_usd":93.5,"remaining_usd":406.5,
    "reset_interval":"weekly","resets_at":"2026-11-23T00:00:00.000Z"},
    "usage":420.006,"usage_daily":93.45,"usage_weekly":93.45,"usage_monthly":420.006,
    "byok_usage":0,"byok_usage_daily":0,"byok_usage_weekly":2.5,"byok_usage_monthly":2.5,
    "is_free_tier":false,"expires_at":null}}
    """

    static let unlimited = """
    {"data":{"limit":null,"limit_remaining":null,"usage":12.5,"usage_daily":0.0042,"usage_weekly":1.2,
    "usage_monthly":12.5,"is_free_tier":false}}
    """

    static let credits = #"{"data":{"total_credits":100.5,"total_usage":25.75}}"#

    static func quota(_ reading: Reading, _ id: String) -> Quota? { reading.limits.first { $0.id == id } }

    static func data(_ text: String) -> Data { Data(text.utf8) }

    static func main() {
        L10n.override = .fr
        parsing()
        reading()
        probe()
        client()
        keychain()
        L10n.override = .en
        english()
        if failures > 0 { print("\(failures) échec(s)"); exit(1) }
        print("OK · OpenRouter")
    }

    static func parsing() {
        let key = OpenRouterParser.parseKey(data(limited))
        expect(key?.limit == 500 && key?.limitRemaining == 406.5 && key?.limitReset == "weekly", "limite lue")
        expect(key?.monthly == 420.006 && key?.byokWeekly == 2.5, "consommation et BYOK lus")
        expect(key?.resetsAt != nil, "réinitialisation lue")
        expect(OpenRouterParser.parseKey(data(unlimited))?.limit == nil, "clé sans limite")
        expect(OpenRouterParser.parseKey(data("{}")) == nil, "objet vide refusé")
        expect(OpenRouterParser.parseKey(data("pas du JSON")) == nil, "JSON invalide refusé")
        expect(OpenRouterParser.parseKey(data(#"{"data":{"usage":"beaucoup"}}"#)) == nil, "texte à la place d’un nombre refusé")
        expect(OpenRouterParser.parseKey(data(#"{"data":{"usage":-3,"limit":-1}}"#)) == nil, "montants négatifs ignorés")
        expect(OpenRouterParser.parseKey(data(#"{"data":{"usage":true}}"#)) == nil, "booléen refusé comme nombre")
        // Budget effectif en l’absence de limite propre à la clé.
        let budget = OpenRouterParser.parseKey(data(#"{"data":{"usage":1,"effective_budget":{"scope":"member","limit_usd":50,"remaining_usd":17.5,"reset_interval":"monthly"}}}"#))
        expect(budget?.limit == 50 && budget?.limitRemaining == 17.5 && budget?.limitReset == "monthly", "budget effectif de repli")
        expect(OpenRouterParser.parseCredits(data(credits))?.remaining == 74.75, "solde")
        expect(OpenRouterParser.parseCredits(data(#"{"data":{"total_credits":1}}"#)) == nil, "solde incomplet refusé")
        expect(OpenRouterParser.parseCredits(data(#"{"data":{"total_credits":5,"total_usage":9}}"#))?.remaining == 0, "solde jamais négatif")
    }

    static func reading() {
        let info = OpenRouterParser.parseKey(data(limited))!
        let full = OpenRouterParser.reading(key: info, credits: OpenRouterParser.parseCredits(data(credits)), now: now)
        let limit = quota(full, "limit")
        expect(limit?.used.map { abs($0 - 18.7) < 0.01 } == true, "jauge = consommé sur la limite")
        expect(limit?.period == "sem." && limit?.weekly == true, "période hebdomadaire")
        expect(limit?.reset == ISO8601DateFormatter().date(from: "2026-11-23T00:00:00Z"), "réinitialisation de la limite")
        expect(limit?.value?.contains("406,50") == true && limit?.value?.contains("500") == true, "valeur restant / limite")
        expect(quota(full, "balance")?.value?.contains("74,75") == true, "solde affiché")
        expect(["day", "week", "month"].allSatisfy { quota(full, $0)?.used == nil }, "consommation sans jauge")
        expect(quota(full, "month")?.value?.contains("420,01") == true, "mois")
        expect(quota(full, "week")?.detail?.contains("2,50") == true, "BYOK en détail")
        expect(quota(full, "day")?.detail == nil, "BYOK nul ignoré")
        expect(quota(full, "total") == nil, "pas de total quand une limite existe")

        let free = OpenRouterParser.reading(key: OpenRouterParser.parseKey(data(unlimited))!, credits: nil, now: now)
        expect(quota(free, "limit") == nil && quota(free, "balance") == nil, "ni jauge ni solde sans limite ni crédit")
        expect(quota(free, "total")?.value?.contains("12,50") == true, "total consommé de repli")
        expect(quota(free, "day")?.value?.contains("0,0042") == true, "petits montants précis")

        // Limite épuisée, dépassée ou nulle.
        var empty = info
        empty.limitRemaining = 0
        expect(quota(OpenRouterParser.reading(key: empty, credits: nil, now: now), "limit")?.used == 100, "limite épuisée à 100 %")
        empty.limitRemaining = 9_999
        expect(quota(OpenRouterParser.reading(key: empty, credits: nil, now: now), "limit")?.used == 0, "reste supérieur à la limite borné")
        empty.limit = 0
        expect(quota(OpenRouterParser.reading(key: empty, credits: nil, now: now), "limit") == nil, "limite nulle sans jauge")
        var past = info
        past.resetsAt = now.addingTimeInterval(-60)
        expect(quota(OpenRouterParser.reading(key: past, credits: nil, now: now), "limit")?.reset == nil, "réinitialisation passée ignorée")
        var expiring = info
        expiring.expiresAt = now.addingTimeInterval(2.5 * 86_400)
        expect(quota(OpenRouterParser.reading(key: expiring, credits: nil, now: now), "limit")?.expiresIn == 3, "expiration de la clé")
        var monthly = info
        monthly.limitReset = "monthly"
        expect(quota(OpenRouterParser.reading(key: monthly, credits: nil, now: now), "limit")?.window == .month, "fenêtre mensuelle")
        expect(full.plan == nil, "aucun forfait déduit")
    }

    static func probe() {
        let ok: (String, String) -> Result<Data, OpenRouterClient.Failure> = { path, _ in
            .success(data(path == "key" ? limited : credits))
        }
        if case .available(let reading) = OpenRouterProvider.probe(key: "sk-or-v1-exemple", now: now, fetch: ok) {
            expect(quota(reading, "limit") != nil && quota(reading, "balance") != nil, "relevé complet")
        } else { expect(false, "sonde disponible") }
        expect(OpenRouterProvider.probe(key: nil, fetch: { _, _ in expect(false, "aucune requête sans clé"); return .failure(.network) }) == .signedOut,
               "sans clé : connexion requise")
        expect(OpenRouterProvider.probe(key: "sk-or-v1-exemple", fetch: { _, _ in .failure(.unauthorized) }) == .signedOut, "401 : connexion requise")
        let refused: (String, String) -> Result<Data, OpenRouterClient.Failure> = { path, _ in
            path == "key" ? .success(data(unlimited)) : .failure(.forbidden)
        }
        if case .available(let reading) = OpenRouterProvider.probe(key: "sk-or-v1-exemple", now: now, fetch: refused) {
            expect(quota(reading, "balance") == nil && quota(reading, "total") != nil, "/credits refusé : relevé sans solde")
        } else { expect(false, "/credits refusé n’invalide pas le relevé") }
        for failure: OpenRouterClient.Failure in [.network, .rateLimited, .http(500), .forbidden, .malformed] {
            let result = OpenRouterProvider.probe(key: "sk-or-v1-secret-value", fetch: { _, _ in .failure(failure) })
            if case .failed(let text) = result { expect(!text.contains("secret"), "message sans clé") }
            else { expect(false, "échec \(failure) rendu comme échec") }
        }
        if case .failed = OpenRouterProvider.probe(key: "sk-or-v1-exemple", fetch: { _, _ in .success(data("{}")) }) {} else { expect(false, "réponse inattendue") }
        expect(OpenRouterProvider.definition.id == "openrouter" && OpenRouterProvider.definition.connect != nil, "définition")
        expect(OpenRouterProvider.definition.locate() != nil, "toujours localisable : la sonde gère l’absence de clé")
    }

    final class RedirectProbe: @unchecked Sendable { var next: URLRequest? = URLRequest(url: URL(string: "https://x.invalid")!) }

    static func client() {
        let request = OpenRouterClient.request("key", key: "  sk-or-v1-exemple\n")
        expect(request?.url?.absoluteString == "https://openrouter.ai/api/v1/key", "adresse HTTPS fixe")
        expect(request?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-v1-exemple", "en-tête d’autorisation")
        expect(request?.httpShouldHandleCookies == false, "sans cookies")
        expect(OpenRouterClient.request("key", key: "clé avec espace") == nil, "clé avec espace refusée")
        expect(OpenRouterClient.request("key", key: "abc\r\nX-Evil: 1") == nil, "injection d’en-tête refusée")
        expect(OpenRouterClient.request("key", key: "court") == nil, "clé trop courte refusée")
        expect(OpenRouterClient.request("key", key: "é-clé-non-ascii-123") == nil, "clé non ASCII refusée")
        expect(OpenRouterClient.failure(forStatus: 200) == nil && OpenRouterClient.failure(forStatus: 401) == .unauthorized
               && OpenRouterClient.failure(forStatus: 403) == .forbidden && OpenRouterClient.failure(forStatus: 429) == .rateLimited
               && OpenRouterClient.failure(forStatus: 502) == .http(502), "codes HTTP")

        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: URL(string: "https://openrouter.ai/api/v1/key")!)
        let response = HTTPURLResponse(url: URL(string: "https://openrouter.ai/api/v1/key")!, statusCode: 302,
                                       httpVersion: nil, headerFields: ["Location": "https://autre.example/"])!
        let probe = RedirectProbe()
        OpenRouterClient.NoRedirect().urlSession(session, task: task, willPerformHTTPRedirection: response,
                                                 newRequest: URLRequest(url: URL(string: "https://autre.example/")!)) { probe.next = $0 }
        expect(probe.next == nil, "redirection refusée")
        task.cancel()
    }

    static func keychain() {
        let store = OpenRouterKeychain(service: "io.github.oradixx.bief.tests.openrouter.\(UUID().uuidString)")
        defer { store.delete() }
        expect(store.read() == nil, "Trousseau vide au départ")
        expect(!store.save("court"), "clé invalide non enregistrée")
        guard store.save("sk-or-v1-premiere-cle") else { print("Trousseau indisponible : essai ignoré"); return }
        expect(store.read() == "sk-or-v1-premiere-cle", "lecture après enregistrement")
        expect(store.save("  sk-or-v1-seconde-cle\n"), "remplacement")
        expect(store.read() == "sk-or-v1-seconde-cle", "clé remplacée et normalisée")
        expect(store.delete() && store.read() == nil, "suppression")
        expect(store.delete(), "suppression idempotente")
        let defaults = UserDefaults.standard.dictionaryRepresentation().description
        expect(!defaults.contains("sk-or-v1-"), "rien dans UserDefaults")
    }

    static func english() {
        let info = OpenRouterParser.parseKey(data(limited))!
        let reading = OpenRouterParser.reading(key: info, credits: OpenRouterParser.parseCredits(data(credits)), now: now)
        expect(quota(reading, "limit")?.title == "Key limit" && quota(reading, "limit")?.period == "wk", "titres anglais")
        expect(quota(reading, "limit")?.value?.contains("left of") == true, "valeur anglaise")
        expect(quota(reading, "day")?.title == "Today" && quota(reading, "balance")?.title == "Account balance", "compteurs anglais")
        expect(OpenRouterProvider.message(for: .network) == "OpenRouter is unreachable.", "message anglais")
        expect(OpenRouterParser.money(1234.5).contains("1,234.50"), "format anglais")
    }
}
