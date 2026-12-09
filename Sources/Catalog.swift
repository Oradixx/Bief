// Catalogue des forfaits : tarifs publics livrés avec l’application (Resources/tarifs.json), complétés par les
// extensions, et prix de Kiro et de GitHub Copilot revérifiés en ligne sur leurs pages publiques. Les noms, les textes et
// les liens ne viennent jamais du réseau : seuls des montants et la date de leur vérification.

import Foundation
import SwiftUI

struct PlanOffer: Codable, Equatable, Identifiable, Sendable {
    let id: String  // stable, propre au fournisseur
    let name: String
    var price: Double  // prix mensuel standard, sans promotion ni engagement annuel
    let currency: String  // ISO 4217, celle de la source : aucune conversion
    var student: Double? = nil
    var studentOnly: Bool? = nil
    var studentEnd: Date? = nil  // fin exclusive de la souscription à une promotion
    var condition: String? = nil  // condition du prix étudiant
    let perks: String

    enum CodingKeys: String, CodingKey {
        case id, condition
        case name = "nom", price = "montant", currency = "devise", student = "etudiant"
        case studentOnly = "reserveEtudiants", studentEnd = "finEtudiant", perks = "avantage"
    }
}

struct PlanList: Codable, Equatable, Sendable {
    var offers: [PlanOffer]  // niveaux croissants
    let source: String  // page officielle
    var verified: Date
    var name: String? = nil  // pour une entrée qui n’est pas un fournisseur de l’application

    enum CodingKeys: String, CodingKey {
        case offers = "offres", source, verified = "verification", name = "nom"
    }
}

/// Montants lus en ligne (`plan-prices.json`).
struct PriceReading: Codable, Equatable, Sendable {
    let amounts: [String: Double]  // par identifiant d’offre
    let verified: Date

    enum CodingKeys: String, CodingKey {
        case amounts = "montants", verified = "verification"
    }
}

enum PlanCatalog {
    static var embedded: URL? { Bundle.main.url(forResource: "tarifs", withExtension: "json") }

    /// Chaque fournisseur est lu à part : une entrée mal formée ou invalide n’écarte qu’elle-même. Un fichier illisible
    /// ne donne rien.
    static func load(from file: URL?, now: Date = Date()) -> [String: PlanList] {
        guard let file, let data = try? Data(contentsOf: file) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let lists = (try? decoder.decode([String: Lenient<PlanList>].self, from: data)) ?? [:]
        return lists.compactMapValues(\.value).filter { isValid($0.value, now: now) }
    }

    /// Valeur qui se décode ou, sinon, `nil` sans faire échouer ce qui l’entoure.
    private struct Lenient<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    static func isValid(_ list: PlanList, now: Date) -> Bool {
        let offers = list.offers
        return list.verified <= now.addingTimeInterval(300) && URL(string: list.source)?.scheme == "https"
            && !offers.isEmpty && Set(offers.map(\.id)).count == offers.count
            && offers.allSatisfy {
                !$0.id.isEmpty && !$0.name.isEmpty && $0.currency.count == 3 && $0.price.isFinite && $0.price >= 0
                    && ($0.student ?? 0) >= 0
            }
    }

    /// `base` (les tarifs livrés) puis les ajouts : pour une même clé, la vérification la plus récente l’emporte. Un relevé en ligne
    /// s’applique s’il est plus récent, et une offre étudiante échue disparaît.
    static func merged(_ base: [String: PlanList], adding: [[String: PlanList]] = [],
                       readings: [String: PriceReading] = [:], now: Date) -> [String: PlanList] {
        var catalog = base
        for lists in adding {
            catalog.merge(lists.filter { isValid($0.value, now: now) }) { old, new in
                new.verified >= old.verified ? new : old
            }
        }
        for (provider, reading) in readings where PriceCheck.providers.contains(provider) {
            guard var list = catalog[provider], reading.verified > list.verified,
                  reading.verified <= now.addingTimeInterval(300),
                  PriceCheck.isValid(provider, reading.amounts, catalog: catalog, shipped: base) else { continue }
            for index in list.offers.indices { list.offers[index].price = reading.amounts[list.offers[index].id]! }
            list.verified = reading.verified
            catalog[provider] = list
        }
        return catalog.mapValues { list in
            var list = list
            for index in list.offers.indices where list.offers[index].studentEnd.map({ now >= $0 }) == true {
                list.offers[index].student = nil
                list.offers[index].condition = nil
            }
            return list
        }
    }
}

// MARK: - Vérification en ligne

// Requêtes anonymes (ni compte, ni cookie, ni redirection suivie, aucune donnée du Mac) vers des pages publiques fixes.
// Au moindre changement inattendu d’une page, rien n’est mis à jour.
enum PriceCheck {
    static let providers = ["kiro", "copilot"]

    static func pages(for provider: String) -> [URL] {
        let addresses = switch provider {
        case "kiro": ["https://kiro.dev/pricing/", "https://kiro.dev/students/"]
        case "copilot": ["https://docs.github.com/api/article/body?pathname=/en/copilot/get-started/plans"]
        default: [String]()
        }
        return addresses.compactMap(URL.init(string:))
    }

    static func read(_ provider: String, pages: [String], catalog: [String: PlanList],
                     shipped: [String: PlanList]? = nil) -> [String: Double]? {
        switch provider {
        case "kiro": pages.count == 2 ? readKiro(pages[0], students: pages[1], catalog: catalog, shipped: shipped) : nil
        case "copilot": pages.count == 1 ? readCopilot(pages[0], catalog: catalog, shipped: shipped) : nil
        default: nil
        }
    }

    /// Mêmes offres que le catalogue, en dollars, croissantes, gratuites et payantes aux mêmes places. Un montant doit
    /// rester de 0,5 à 3 fois le prix livré avec l’application (`shipped`, à défaut le catalogue) pour la même offre ;
    /// une offre qu’il ne connaît pas est refusée.
    static func isValid(_ provider: String, _ amounts: [String: Double], catalog: [String: PlanList],
                        shipped: [String: PlanList]? = nil) -> Bool {
        guard let offers = catalog[provider]?.offers, offers.allSatisfy({ $0.currency == "USD" }),
              Set(amounts.keys) == Set(offers.map(\.id)) else { return false }
        let reference = (shipped ?? catalog)[provider]?.offers ?? []
        var previous = 0.0
        for offer in offers {
            guard let amount = amounts[offer.id], amount.isFinite, amount >= previous,
                  (amount == 0) == (offer.price == 0),
                  let delivered = reference.first(where: { $0.id == offer.id && $0.currency == "USD" })?.price,
                  amount >= delivered / 2, amount <= delivered * 3 else { return false }
            previous = amount
        }
        return true
    }

    // Offres « Individual » du JSON-LD de la page de prix, et offre étudiante inchangée.
    static func readKiro(_ page: String, students: String, catalog: [String: PlanList],
                         shipped: [String: PlanList]? = nil) -> [String: Double]? {
        let expected = ["Kiro Free": ("free", "50"), "Kiro Pro": ("pro", "1,000"), "Kiro Pro+": ("pro-plus", "2,000"),
                        "Kiro Pro Max": ("pro-max", "5,000"), "Kiro Power": ("power", "10,000")]
        guard students.contains("1,000 credits per month free for one year"),
              let scripts = try? NSRegularExpression(
                  pattern: #"<script[^>]*type="application/ld\+json"[^>]*>(.*?)</script>"#,
                  options: .dotMatchesLineSeparators) else { return nil }
        let blocks = scripts.matches(in: page, range: NSRange(page.startIndex..., in: page)).compactMap { match -> [String: Any]? in
            guard let range = Range(match.range(at: 1), in: page) else { return nil }
            return (try? JSONSerialization.jsonObject(with: Data(page[range].utf8))) as? [String: Any]
        }
        guard let offers = blocks.first(where: { $0["@type"] as? String == "SoftwareApplication" })?["offers"]
            as? [[String: Any]] else { return nil }
        let individual = offers.filter { $0["category"] as? String == "Individual" }
        guard individual.count == expected.count else { return nil }
        var amounts = ["student": 0.0]
        for offer in individual {
            guard let name = offer["name"] as? String, let (id, credits) = expected[name], amounts[id] == nil,
                  offer["priceCurrency"] as? String == "USD", let price = (offer["price"] as? String).flatMap(Double.init),
                  (offer["description"] as? String)?.hasPrefix(credits + " credits.") == true else { return nil }
            if id != "free" {
                guard let detail = offer["priceSpecification"] as? [String: Any],
                      detail["billingDuration"] as? String == "P1M", detail["priceCurrency"] as? String == "USD",
                      (detail["price"] as? String).flatMap(Double.init) == price else { return nil }
            }
            amounts[id] = price
        }
        return isValid("kiro", amounts, catalog: catalog, shipped: shipped) ? amounts : nil
    }

    // Tableau « Copilot plans overview » de la documentation, rendue en Markdown : lignes attendues exactement, prix
    // mensuels en dollars, crédits inchangés.
    static func readCopilot(_ page: String, catalog: [String: PlanList], shipped: [String: PlanList]? = nil) -> [String: Double]? {
        guard let title = page.range(of: "## Copilot plans overview") else { return nil }
        let rest = page[title.upperBound...]
        let section = rest[..<(rest.range(of: "\n## ")?.lowerBound ?? rest.endIndex)]
        var rows: [String: (price: String, credits: String)] = [:]
        for line in section.split(separator: "\n") where line.hasPrefix("|") {
            let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 3, cells[0] != "Plan", !cells[0].hasPrefix("-") else { continue }
            guard rows[cells[0]] == nil else { return nil }
            rows[cells[0]] = (cells[1], cells[2])
        }
        let others = ["Copilot Business", "Copilot Enterprise", "Copilot access"]  // hors abonnements individuels
        let free = [("free", "Copilot Free"), ("student", "Copilot Student")]
        let paid = [("pro", "Copilot Pro", "1,000"), ("pro-plus", "Copilot Pro+", "3,900"), ("max", "Copilot Max", "10,000")]
        guard Set(rows.keys) == Set(others + free.map { $0.1 } + paid.map { $0.1 }) else { return nil }
        var amounts: [String: Double] = [:]
        for (id, name) in free {
            guard rows[name]?.price == "Free" else { return nil }
            amounts[id] = 0
        }
        for (id, name, credits) in paid {
            guard let row = rows[name], row.credits == "Base: " + credits,
                  row.price.range(of: #"^\$[0-9]+(\.[0-9]{2})? USD per month\.?(<br>\(free for some users\))?$"#,
                                  options: .regularExpression) != nil,
                  let price = Double(row.price.dropFirst().prefix { $0.isNumber || $0 == "." }) else { return nil }
            amounts[id] = price
        }
        return isValid("copilot", amounts, catalog: catalog, shipped: shipped) ? amounts : nil
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// Nom fixe, le même pour toutes les éditions : un autre nom d’application ne se retrouve pas sur ces serveurs.
    static let userAgent = "Bief"
    static let headers = ["User-Agent": userAgent, "Accept-Language": "en"]

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.httpAdditionalHeaders = headers
        return URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }()

    @Sendable static func download(_ url: URL) async -> String? {
        await withCheckedContinuation { continuation in
            session.dataTask(with: url) { data, response, _ in
                let ok = (response as? HTTPURLResponse)?.statusCode == 200
                continuation.resume(returning: ok ? data.flatMap {
                    $0.count < 4_000_000 ? String(data: $0, encoding: .utf8) : nil
                } : nil)
            }.resume()
        }
    }
}

// MARK: - Catalogue courant

/// Réglages « onlinePrices » (vérification en ligne, désactivée tant que l’utilisateur ne l’a pas demandée) et
/// « plansNextCheck » (prochaine vérification de chaque fournisseur).
@MainActor
final class PlanStore: ObservableObject {
    @Published private(set) var catalog: [String: PlanList] = [:]
    /// Relire les prix sur les pages publiques de Kiro et de GitHub Copilot. Désactivé : aucune requête, et seuls les
    /// tarifs livrés servent, même si un relevé en ligne est resté sur le disque.
    @Published var online: Bool {
        didSet {
            defaults.set(online, forKey: "onlinePrices")
            reload()
        }
    }

    private let file: URL
    private let defaults: UserDefaults
    private let embedded: URL?
    private let fetch: @Sendable (URL) async -> String?
    private var readings: [String: PriceReading] = [:]
    private var checking = false

    init(directory: URL? = nil, defaults: UserDefaults = .standard, embedded: URL? = PlanCatalog.embedded,
         now: Date = Date(), fetch: @escaping @Sendable (URL) async -> String? = PriceCheck.download) {
        file = (directory ?? AppIdentity.dataDirectory).appendingPathComponent("plan-prices.json")
        self.defaults = defaults
        self.embedded = embedded
        self.fetch = fetch
        online = defaults.bool(forKey: "onlinePrices")  // absent, y compris après une mise à jour : désactivé
        readings = (try? Data(contentsOf: file))
            .flatMap { try? JSONDecoder().decode([String: PriceReading].self, from: $0) } ?? [:]
        reload(now: now)
    }

    func reload(now: Date = Date()) {
        catalog = PlanCatalog.merged(PlanCatalog.load(from: embedded, now: now),
                                     adding: ExtensionSlots.planCatalogs.map { $0() }, readings: online ? readings : [:],
                                     now: now)
    }

    /// Une fois par semaine après un succès, le lendemain après un échec ; seulement pour les fournisseurs demandés dont
    /// les prix se lisent en ligne.
    func refreshIfDue(for wanted: Set<String>, now: Date = Date()) async {
        guard online else { return }
        var next = defaults.dictionary(forKey: "plansNextCheck") as? [String: Double] ?? [:]
        let time = now.timeIntervalSince1970
        // Une échéance à plus d'une semaine vient d'une horloge déréglée : due aussi.
        let due = PriceCheck.providers.filter { provider in
            guard wanted.contains(provider) else { return false }
            let planned = next[provider] ?? 0
            return time >= planned || planned - time > 7 * 86400
        }
        guard !checking, !due.isEmpty else { return }
        checking = true
        defer { checking = false }
        for provider in due {
            var pages: [String] = []
            for url in PriceCheck.pages(for: provider) {
                if let page = await fetch(url) { pages.append(page) }
            }
            let amounts = PriceCheck.read(provider, pages: pages, catalog: catalog,
                                          shipped: PlanCatalog.load(from: embedded, now: now))
            if let amounts { readings[provider] = PriceReading(amounts: amounts, verified: now) }
            next[provider] = time + (amounts == nil ? 1 : 7) * 86400
        }
        defaults.set(next, forKey: "plansNextCheck")
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        if (try? JSONEncoder().encode(readings).write(to: file, options: .atomic)) != nil {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)  // comme les autres
        }
        reload(now: now)
    }
}
