// Répartition des tokens par modèle sur 1, 7 ou 30 jours, d’après les journaux que Claude Code, Codex et Mistral Vibe
// écrivent sur ce Mac. Ces journaux contiennent aussi les conversations : seuls les compteurs de tokens et le nom du modèle
// en sont retenus, en mémoire seulement. Rien n’est écrit ni envoyé. Lectures de cache exclues des tokens.

import SwiftUI

struct TokenCount: Sendable {
    let key: String  // « source/modèle », par exemple « claude/claude-opus-5-5 »
    let tokens: Int
    var name: String? = nil  // à défaut, tiré de la clé
    var color: Color? = nil
}

/// Source de tokens ajoutée par une extension (`ExtensionSlots.tokenSources`).
struct TokenSource: Sendable {
    let name: String  // citée dans l’aide de la carte
    /// Synchrone, hors du fil principal. `since` : début de la période ; `days` : sa durée, pour une source qui compte
    /// en jours calendaires.
    let tokens: @Sendable (_ since: Date, _ days: Int) -> [TokenCount]
}

/// Arithmétique des compteurs lus dans des journaux qui ne sont pas les nôtres : une valeur absurde ne doit ni faire
/// planter l’app ni fausser les totaux.
enum TokenMath {
    /// Au-delà, un compteur est tenu pour incohérent (mille milliards de tokens sur un seul message ou une session).
    static let limit = 1_000_000_000_000

    /// Entier de 0 à `limit` ; `nil` pour tout le reste (absent, négatif, décimal, booléen, trop grand).
    static func value(_ any: Any?) -> Int? {
        guard let number = any as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        if CFNumberIsFloatType(number) {
            let double = number.doubleValue
            guard double >= 0, double <= Double(limit), double == double.rounded() else { return nil }
            return Int(double)
        }
        let int = number.int64Value
        guard int >= 0, int <= Int64(limit), number.uint64Value == UInt64(int) else { return nil }
        return Int(int)
    }

    /// Somme saturée à `Int.max` plutôt qu’un dépassement.
    static func add(_ a: Int, _ b: Int) -> Int {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? (b < 0 ? Int.min : Int.max) : sum
    }

    static func sum<S: Sequence>(_ values: S) -> Int where S.Element == Int { values.reduce(0, add) }
}

struct ModelShares: Sendable {
    let days: Int
    let list: [TokenCount]  // le plus gros d’abord
    var claudeCost = 0.0  // journaux Claude au prix public de l’API, en dollars
    var unpriced: [String] = []  // modèles Claude sans prix connu, hors du total

    static let choices = [1, 7, 30]

    var total: Int { TokenMath.sum(list.map(\.tokens)) }
}

// MARK: - Prix de l’API Claude

// Dollars par million de tokens, modèle reconnu au début de son nom. Un abonnement ne facture pas ces montants : simple
// repère de grandeur.
enum ClaudePrices {
    static let date = "2026-11-03"
    private static let list: [(prefix: String, input: Double, output: Double, write5m: Double, write1h: Double, read: Double)] = [
        ("claude-opus-5-5", 4, 20, 5, 8, 0.20), ("claude-sonnet-5-5", 2, 10, 2.5, 4, 0.10),
        ("claude-haiku-5-5", 0.10, 0.50, 0.125, 0.20, 0.01), ("claude-fable-5-2", 8, 40, 10, 16, 0.20),
    ]

    /// Les cinq compteurs d’un champ « usage » : tous absents ou valides, sinon le relevé est incohérent.
    static func isConsistent(_ usage: [String: Any]) -> Bool {
        let detail = usage["cache_creation"] as? [String: Any] ?? [:]
        return (["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"].map { usage[$0] }
                + ["ephemeral_5m_input_tokens", "ephemeral_1h_input_tokens"].map { detail[$0] })
            .allSatisfy { $0 == nil || TokenMath.value($0) != nil }
    }

    /// Coût d’un message d’après son champ « usage » ; `nil` : modèle sans prix.
    static func cost(_ model: String, _ usage: [String: Any]) -> Double? {
        guard let price = list.first(where: { model.hasPrefix($0.prefix) }) else { return nil }
        func count(_ object: [String: Any], _ key: String) -> Double { (object[key] as? NSNumber)?.doubleValue ?? 0 }
        let writes: Double
        if let detail = usage["cache_creation"] as? [String: Any] {  // écritures de cache détaillées par durée
            writes = count(detail, "ephemeral_5m_input_tokens") * price.write5m
                + count(detail, "ephemeral_1h_input_tokens") * price.write1h
        } else {
            writes = count(usage, "cache_creation_input_tokens") * price.write5m
        }
        return (count(usage, "input_tokens") * price.input + count(usage, "output_tokens") * price.output
                + count(usage, "cache_read_input_tokens") * price.read + writes) / 1e6
    }
}

// MARK: - Lecture des journaux

/// Garde d’un passage à l’autre ce qui est déjà lu : les journaux peuvent peser des centaines de mégaoctets.
final class TokenScanner: @unchecked Sendable {
    private let claudeRoot: URL
    private let codexRoots: [URL]
    private let vibeRoot: URL

    private let lock = NSLock()  // protège tout ce qui suit
    private var offsets: [String: UInt64] = [:]  // octets déjà lus par journal Claude
    private var messages: [String: (model: String, date: Date, tokens: Int, cost: Double?)] = [:]  // par message.id
    private var rollouts: [String: (stamp: String, model: String, tokens: Int)] = [:]  // journaux Codex déjà lus

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        claudeRoot = home.appendingPathComponent(".claude/projects")
        codexRoots = [home.appendingPathComponent(".codex/sessions"), home.appendingPathComponent(".codex/archived_sessions")]
        vibeRoot = home.appendingPathComponent(".vibe/logs/session/unified")
    }

    func shares(days: Int, now: Date, extra: [TokenSource] = []) -> ModelShares {
        let since = now.addingTimeInterval(-Double(days) * 86400)
        var counts: [String: TokenCount] = [:]
        func add(_ count: TokenCount) {
            let previous = counts[count.key]
            counts[count.key] = TokenCount(key: count.key, tokens: TokenMath.add(previous?.tokens ?? 0, count.tokens),
                                           name: count.name ?? previous?.name, color: count.color ?? previous?.color)
        }
        var cost = 0.0
        var unpriced = Set<String>()
        lock.lock()
        // Toujours lus sur la plus longue période : un changement de période ne relit rien.
        scanClaude(since: now.addingTimeInterval(-Double(ModelShares.choices.max()!) * 86400))
        for message in messages.values where message.date >= since {
            add(TokenCount(key: "claude/" + message.model, tokens: message.tokens))
            if let value = message.cost { cost += value } else if message.tokens > 0 { unpriced.insert(message.model) }
        }
        codex(since: since).forEach(add)
        lock.unlock()
        vibe(since: since).forEach(add)
        for source in extra { source.tokens(since, days).forEach(add) }
        let list = counts.values.filter { $0.tokens > 0 }
            .sorted { $0.tokens == $1.tokens ? $0.key < $1.key : $0.tokens > $1.tokens }
        return ModelShares(days: days, list: list, claudeCost: cost, unpriced: unpriced.sorted())
    }

    private func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private func journals(under root: URL) -> [URL] {
        guard let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        return all.compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }
    }

    // Claude Code écrit une ligne par bloc de réponse : le même message.id revient, et il est recopié dans les sessions
    // reprises, d’où le dédoublonnage. Seuls les octets ajoutés depuis le passage précédent sont lus.
    private func scanClaude(since: Date) {
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let marker = Data(#""usage""#.utf8)
        for url in journals(under: claudeRoot) {
            autoreleasepool {
                guard let date = modified(url), date >= since,
                      let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64 else { return }
                var offset = offsets[url.path] ?? 0
                if size < offset { offset = 0 }  // fichier réécrit
                guard size > offset, let handle = try? FileHandle(forReadingFrom: url) else { return }
                defer { try? handle.close() }
                try? handle.seek(toOffset: offset)
                var carry = Data()
                var more = true
                while more {
                    autoreleasepool {
                        guard let piece = try? handle.read(upToCount: 8 << 20), !piece.isEmpty else { more = false; return }
                        let data = carry + piece
                        guard let end = data.lastIndex(of: 0x0A) else { carry = data; return }
                        let chunk = data[data.startIndex...end]
                        offset += UInt64(chunk.count)
                        for line in chunk.split(separator: 0x0A) where line.range(of: marker) != nil {
                            guard let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                                  object["type"] as? String == "assistant",
                                  let message = object["message"] as? [String: Any],
                                  let model = message["model"] as? String, model.hasPrefix("claude"),
                                  let id = message["id"] as? String, let usage = message["usage"] as? [String: Any],
                                  let stamp = object["timestamp"] as? String,
                                  let date = precise.date(from: stamp) ?? plain.date(from: stamp), date >= since
                            else { continue }
                            guard ClaudePrices.isConsistent(usage) else { continue }  // relevé incohérent : écarté
                            let tokens = TokenMath.sum(["input_tokens", "cache_creation_input_tokens", "output_tokens"]
                                .map { TokenMath.value(usage[$0]) ?? 0 })
                            messages[id] = (model, date, tokens, ClaudePrices.cost(model, usage))
                        }
                        carry = Data(data[data.index(after: end)...])
                    }
                }
                offsets[url.path] = offset  // une dernière ligne incomplète sera relue
            }
        }
        messages = messages.filter { $0.value.date >= since }
    }

    // Codex : le dernier « total_token_usage » d’un journal est le cumul de sa session, comptée entière si elle a bougé
    // dans la période.
    private func codex(since: Date) -> [TokenCount] {
        var result: [TokenCount] = []
        for url in codexRoots.flatMap({ journals(under: $0) }) where url.lastPathComponent.hasPrefix("rollout-") {
            autoreleasepool {
                guard let date = modified(url), date >= since else { return }
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64 ?? 0
                let stamp = "\(date.timeIntervalSince1970)/\(size)"
                if rollouts[url.path]?.stamp != stamp {
                    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
                    let fields = Self.last(#""total_token_usage":\{([^}]*)\}"#, in: text) ?? ""
                    let tokens = Self.net(fields, input: "input_tokens", cached: "cached_input_tokens", output: "output_tokens")
                    rollouts[url.path] = (stamp, Self.last(#""model":"([^"]+)""#, in: text) ?? "?", tokens ?? 0)
                }
                if let rollout = rollouts[url.path] {
                    result.append(TokenCount(key: "codex/" + rollout.model, tokens: rollout.tokens))
                }
            }
        }
        return result
    }

    // Vibe : un dossier par session ; le dernier « tokenUsage » de son journal est le cumul, le modèle est dans meta.json.
    private func vibe(since: Date) -> [TokenCount] {
        let manager = FileManager.default
        return ((try? manager.contentsOfDirectory(atPath: vibeRoot.path)) ?? []).compactMap { session -> TokenCount? in
            autoreleasepool {
                let directory = vibeRoot.appendingPathComponent(session)
                let files = journals(under: directory.appendingPathComponent("journal")).sorted { $0.path < $1.path }
                guard let date = files.compactMap(modified).max(), date >= since else { return nil }
                var fields: String?
                for file in files {
                    guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                    fields = Self.last(#""tokenUsage":\{([^}]*)\}"#, in: text) ?? fields
                }
                guard let fields else { return nil }
                let meta = (try? Data(contentsOf: directory.appendingPathComponent("meta.json")))
                    .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
                var model = (meta?["config"] as? [String: Any])?["active_model"] as? String ?? "?"
                if model.hasPrefix("mistral-medium") { model = "mistral-medium-latest" }  // un même modèle sous deux noms
                guard let tokens = Self.net(fields, input: "inputTokens", cached: "cachedInputTokens", output: "outputTokens")
                else { return nil }  // relevé incohérent : écarté
                return TokenCount(key: "vibe/" + model, tokens: tokens)
            }
        }
    }

    private static func last(_ pattern: String, in text: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).last,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// Valeur d’un compteur : 0 si absent, `nil` si présent mais incohérent (hors de 0 à `TokenMath.limit`).
    private static func count(_ key: String, in fields: String) -> Int? {
        guard let digits = last("\"\(key)\":(\\d+)", in: fields) else { return 0 }
        return Int(digits).flatMap { $0 <= TokenMath.limit ? $0 : nil }
    }

    /// Tokens hors lectures de cache d’un relevé ; `nil` si l’un des compteurs est incohérent.
    private static func net(_ fields: String, input: String, cached: String, output: String) -> Int? {
        guard let input = count(input, in: fields), let cached = count(cached, in: fields),
              let output = count(output, in: fields) else { return nil }
        return max(0, input - cached) + output
    }
}

// MARK: - Présentation

enum ShareFormat {
    /// « claude/claude-opus-5-5 » → « Opus 5.5 » (date de version retirée) ; sinon le nom du modèle.
    static func name(_ count: TokenCount) -> String {
        if let name = count.name { return name }
        let parts = count.key.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return count.key }
        guard parts[0] == "claude" else { return parts[1] }
        var words = parts[1].replacingOccurrences(of: "claude-", with: "").split(separator: "-").map(String.init)
        if let last = words.last, last.count == 8, Int(last) != nil { words.removeLast() }
        guard let family = words.first else { return parts[1] }
        return family.capitalized + (words.count > 1 ? " " + words.dropFirst().joined(separator: ".") : "")
    }

    /// Couleur par famille, stable d’un relevé à l’autre ; les inconnus suivent leur rang.
    static func color(_ count: TokenCount, rank: Int) -> Color {
        if let color = count.color { return color }
        let families: [(String, Color)] = [
            ("opus", Color(red: 0.85, green: 0.45, blue: 0.32)), ("sonnet", Color(red: 0.95, green: 0.64, blue: 0.38)),
            ("haiku", Color(red: 0.86, green: 0.78, blue: 0.60)), ("fable", Color(red: 0.86, green: 0.45, blue: 0.62)),
            ("mistral", Color(red: 0.88, green: 0.28, blue: 0.22)), ("codex/", Color(white: 0.62)),
        ]
        return families.first { count.key.lowercased().contains($0.0) }?.1
            ?? [Color.indigo, .mint, .brown, .cyan, .pink][rank % 5]
    }

    static func tokens(_ count: Int) -> String {
        if count >= 1_000_000 { return String(format: "%.1f M", Double(count) / 1e6).replacingOccurrences(of: ".", with: ",") }
        return count >= 1000 ? "\(count / 1000) k" : "\(count)"
    }

    static func percent(_ value: Int, of total: Int) -> String {
        let percent = Double(value) / Double(max(total, 1)) * 100
        return percent > 0 && percent < 1 ? "< 1 %" : "\(Int(percent.rounded())) %"
    }

    /// Sans décimales à partir de 10 $, au centime ou plus fin en dessous.
    static func dollars(_ value: Double) -> String {
        if value == 0 { return "0 $" }
        let digits = value >= 10 ? 0 : value < 0.1 ? 4 : 2
        return value.formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: "fr_FR"))) + " $"
    }

    static func days(_ count: Int) -> String { "\(count) jour\(count > 1 ? "s" : "")" }
}

/// Calcule la répartition à la demande, hors du fil principal. Réglages : « showPie » (carte affichée, non par défaut) et
/// « pieDays » (1, 7 ou 30).
@MainActor
final class SharesModel: ObservableObject {
    @Published private(set) var shares: ModelShares?
    @Published var shown: Bool {
        didSet { defaults.set(shown, forKey: "showPie"); if shown { refresh() } }
    }
    @Published var days: Int {
        didSet { defaults.set(days, forKey: "pieDays"); refresh() }
    }

    private let defaults: UserDefaults
    private let scanner: TokenScanner
    private var running = false
    private var computed: Date?

    init(defaults: UserDefaults = .standard, scanner: TokenScanner = TokenScanner()) {
        self.defaults = defaults
        self.scanner = scanner
        shown = defaults.bool(forKey: "showPie")
        let stored = defaults.integer(forKey: "pieDays")
        days = ModelShares.choices.contains(stored) ? stored : 7
    }

    /// Au plus une lecture par minute pour une même période.
    func refresh(now: Date = Date()) {
        guard shown, !running else { return }
        if shares?.days == days, let computed, now.timeIntervalSince(computed) < 60 { return }
        running = true
        let days = days, scanner = scanner, extra = ExtensionSlots.tokenSources
        Task {
            let result = await Task.detached(priority: .utility) { scanner.shares(days: days, now: now, extra: extra) }.value
            running = false
            shares = result
            computed = now
            if self.days != days { refresh() }  // période changée pendant la lecture
        }
    }
}

struct SharesCard: View {
    @ObservedObject var model: SharesModel
    /// Rendu destiné à être partagé : sans montant.
    var shared = false

    /// Le coût au prix de l’API, ou `nil` : rien à montrer, ou image partagée (jamais de montant).
    static func showsCost(_ shares: ModelShares?, shared: Bool) -> Bool {
        guard !shared, let shares else { return false }
        return shares.claudeCost > 0 || !shares.unpriced.isEmpty
    }

    var body: some View {
        // Période changée : l’ancien résultat n’est pas montré sous le nouveau titre.
        let shares = model.shares.flatMap { $0.days == model.days ? $0 : nil }
        Card {
            HStack {
                Label("Répartition · \(ShareFormat.days(model.days))", systemImage: "chart.pie").font(.headline)
                Spacer(minLength: 4)
                CapsulePicker(options: ModelShares.choices.map { (value: $0, label: "\($0) j") }, selection: $model.days)
            }
            .help("Tokens hors lectures de cache, d’après les journaux de ce Mac : "
                  + (["Claude Code", "Codex", "Mistral Vibe"] + ExtensionSlots.tokenSources.map(\.name)).joined(separator: ", ")
                  + ".")
            if let shares, !shares.list.isEmpty {
                Pie(shares: shares)
            } else {
                Text(shares == nil ? "Calcul en cours…" : "Aucun token compté sur \(ShareFormat.days(model.days))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let shares, Self.showsCost(shares, shared: shared) {
                Text("Claude au prix de l’API : ≈ \(ShareFormat.dollars(shares.claudeCost))")
                    .font(.caption).monospacedDigit()
                    .help("Estimation au prix public du \(ClaudePrices.date), lectures de cache comprises. Un abonnement ne "
                          + "facture pas ces montants."
                          + (shares.unpriced.isEmpty ? "" : "\nSans prix connu : " + shares.unpriced.joined(separator: ", ")))
            }
        }
    }
}

// Les 5 premiers modèles (6 s’il n’y en a pas davantage), le reste en « Autres ».
private struct Pie: View {
    let shares: ModelShares

    var body: some View {
        let list = shares.list, total = shares.total
        let top = Array(list.prefix(list.count > 6 ? 5 : 6))
        let rest = TokenMath.sum(list.dropFirst(top.count).map(\.tokens))
        let slices = top.enumerated().map {
            (name: ShareFormat.name($1), tokens: $1.tokens, color: ShareFormat.color($1, rank: $0))
        } + (rest > 0 ? [(name: "Autres (\(list.count - top.count))", tokens: rest, color: Color.secondary.opacity(0.5))] : [])
        let starts = slices.indices.map { i in Double(TokenMath.sum(slices[..<i].map(\.tokens))) / Double(max(total, 1)) }
        HStack(spacing: 14) {
            ZStack {
                ForEach(slices.indices, id: \.self) { i in
                    let end = i + 1 < slices.count ? starts[i + 1] : 1
                    Ring(start: starts[i], end: slices.count > 1 ? max(starts[i], end - 0.004) : end).fill(slices[i].color)
                        .help("\(slices[i].name) : \(ShareFormat.tokens(slices[i].tokens)) tokens")
                }
                VStack(spacing: 0) {
                    Text(ShareFormat.tokens(total)).font(.caption.weight(.semibold)).monospacedDigit()
                    Text("tokens").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 86, height: 86)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(slices.indices, id: \.self) { i in
                    HStack(spacing: 6) {
                        Circle().fill(slices[i].color).frame(width: 7, height: 7)
                        Text(slices[i].name).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(ShareFormat.percent(slices[i].tokens, of: total)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    .help("\(slices[i].name) : \(ShareFormat.tokens(slices[i].tokens)) tokens")
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

// Secteur d’anneau, en fractions de tour depuis midi.
private struct Ring: Shape {
    let start: Double
    let end: Double

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2, inner = outer * 0.62
        let from = Angle.degrees(-90 + 360 * start), to = Angle.degrees(-90 + 360 * end)
        var path = Path()
        path.addArc(center: center, radius: outer, startAngle: from, endAngle: to, clockwise: false)
        path.addArc(center: center, radius: inner, startAngle: to, endAngle: from, clockwise: true)
        path.closeSubpath()
        return path
    }
}
