// Répartition des tokens par modèle sur 1, 7 ou 30 jours, d’après les journaux que Claude Code, Codex et Mistral Vibe
// écrivent sur ce Mac. Ces journaux contiennent aussi les conversations : seuls les compteurs de tokens et le nom du modèle
// en sont retenus, en mémoire seulement. Rien n’est écrit ni envoyé. Lectures de cache exclues des tokens.

import AppKit
import SwiftUI

struct TokenCount: Sendable {
    let key: String  // « source/modèle », par exemple « claude/claude-opus-5-5 »
    let tokens: Int
    var name: String? = nil  // à défaut, tiré de la clé
    var color: Color? = nil
    var inputTokens: Int? = nil  // hors cache
    var outputTokens: Int? = nil
    var cacheWriteTokens: Int? = nil
    var reasoningTokens: Int? = nil  // si le journal les distingue des tokens de sortie

    func adding(_ previous: TokenCount?) -> TokenCount {
        func sum(_ a: Int?, _ b: Int?) -> Int? {
            guard let a, let b else { return a ?? b }
            return TokenMath.add(a, b)
        }
        return TokenCount(key: key, tokens: TokenMath.add(previous?.tokens ?? 0, tokens),
                          name: name ?? previous?.name, color: color ?? previous?.color,
                          inputTokens: sum(inputTokens, previous?.inputTokens),
                          outputTokens: sum(outputTokens, previous?.outputTokens),
                          cacheWriteTokens: sum(cacheWriteTokens, previous?.cacheWriteTokens),
                          reasoningTokens: sum(reasoningTokens, previous?.reasoningTokens))
    }
}

enum TokenSourceIssue: Hashable, Sendable {
    case unreadable, approximate
}

struct TokenSourceReading: Sendable {
    var counts: [TokenCount] = []
    var issues: Set<TokenSourceIssue> = []
}

/// Source de tokens ajoutée par une extension (`ExtensionSlots.tokenSources`).
struct TokenSource: Sendable {
    let name: String
    /// Hors du fil principal. Une source absente renvoie un relevé vide sans anomalie.
    let read: @Sendable (_ since: Date, _ days: Int) -> TokenSourceReading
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
    var unpriced: [String] = []  // clés des modèles sans prix connu
    var sourceIssues: [String: Set<TokenSourceIssue>] = [:]
    var otherApiCost = 0.0
    var missingTokenDetails: [String] = []

    var apiCost: Double { claudeCost + otherApiCost }

    func sources(with issue: TokenSourceIssue) -> [String] {
        sourceIssues.keys.filter { sourceIssues[$0]?.contains(issue) == true }.sorted()
    }

    static let choices = [1, 7, 30]

    var total: Int { TokenMath.sum(list.map(\.tokens)) }
}

// MARK: - Prix publics des API

// Dollars par million de tokens. Tarif standard texte, tranche de contexte de base,
// dernier tarif publié pour les anciens modèles.
enum ApiPrices {
    static let date = "2026-12-13"
    static let claudeDate = "2026-11-03"
    private typealias Rate = (input: Double, output: Double)
    // https://platform.claude.com/docs/en/about-claude/pricing
    private static let claude: [String: (input: Double, output: Double, write5m: Double, write1h: Double, read: Double)] = [
        "claude-opus-5-5": (4, 20, 5, 8, 0.20), "claude-sonnet-5-5": (2, 10, 2.5, 4, 0.10),
        "claude-haiku-5-5": (0.10, 0.50, 0.125, 0.20, 0.01), "claude-fable-5-2": (8, 40, 10, 16, 0.20),
    ]
    // https://developers.openai.com/api/docs/pricing et fiches des modèles dépréciés.
    private static let openAI: [String: Rate] = [
        "gpt-6.3-astra": (8, 40), "gpt-6.2-sol": (2, 10), "gpt-6.1-terra": (1, 5),
        "gpt-5.5": (5, 30), "gpt-5.4": (2.5, 15), "gpt-5.4-mini": (0.75, 4.5),
        "gpt-5.3-codex": (1.75, 14), "gpt-5.2-codex": (1.75, 14), "gpt-5.2": (1.75, 14),
        "gpt-5.1": (1.25, 10), "gpt-5.1-codex": (1.25, 10), "gpt-5.1-codex-max": (1.25, 10),
        "gpt-5.1-codex-mini": (0.25, 2), "gpt-5-codex": (1.25, 10),
        "gpt-5": (1.25, 10), "gpt-5-mini": (0.25, 2), "gpt-5-nano": (0.05, 0.4), "gpt-5-pro": (15, 120),
        "gpt-4.1": (2, 8), "gpt-4.1-mini": (0.4, 1.6), "gpt-4.1-nano": (0.1, 0.4),
        "gpt-4o": (2.5, 10), "gpt-4o-mini": (0.15, 0.6),
        "o3": (2, 8), "o3-pro": (20, 80), "o4-mini": (1.1, 4.4), "codex-mini-latest": (1.5, 6),
    ]
    // https://aistudio.google.com/docs/pricing
    private static let gemini: [String: Rate] = [
        "gemini-2.5-pro": (1.25, 10), "gemini-2.5-flash": (0.3, 2.5), "gemini-2.5-flash-lite": (0.1, 0.4),
        "gemini-3-pro-preview": (2, 12), "gemini-3-flash-preview": (0.5, 3),
        "gemini-3.1-pro-preview": (2, 12), "gemini-3.1-flash-lite": (0.25, 1.5),
        "gemini-3.8-flash": (0.75, 3.75), // tarif publié jusqu’au 2026-12-31
        "gemini-4-hydrogen": (1.5, 7.5), "gemini-4-neon": (3, 15), "gemini-4-argon": (4, 20), "gemini-4-carbon": (4, 20),
        "gemini-flash-worker-agy": (1.5, 7.5), "gemini-pro-orchestrator-neon": (3, 15),
    ]
    // https://docs.mistral.ai/inference/pricing et https://mistral.ai/news/mistral-vibe-2-0/
    private static let mistral: [String: Rate] = [
        "mistral-large-latest": (0.7, 2.1), "mistral-large-4": (0.7, 2.1), "mistral-large-4-0": (0.7, 2.1),
        "mistral-medium-latest": (1.5, 7.5), "mistral-medium-3-5": (1.5, 7.5),
        "mistral-medium-3": (0.4, 2), "mistral-medium-2505": (0.4, 2), "mistral-medium-2508": (0.4, 2),
        "mistral-small-latest": (0.15, 0.6), "mistral-small-4": (0.15, 0.6), "mistral-small-2603": (0.15, 0.6),
        "codestral-latest": (0.3, 0.9), "codestral-2508": (0.3, 0.9),
        "devstral-latest": (0.4, 2), "devstral-medium-latest": (0.4, 2),
        "devstral-2-25-12": (0.4, 2), "devstral-2512": (0.4, 2), "devstral-medium-2507": (0.4, 2),
        "devstral-small-latest": (0.1, 0.3), "devstral-small-2507": (0.1, 0.3), "labs-devstral-small-2512": (0.1, 0.3),
    ]

    private static func modelID(_ name: String) -> String {
        name.lowercased()
            .replacingOccurrences(of: #"-(?:\d{8}|\d{4}-\d{2}-\d{2})$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"-(?:tiered-)?(?:low|medium|high|xhigh|max|none)$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(claude-(?:opus|sonnet|haiku|fable)-\d+)\.(\d+)$"#, with: "$1-$2", options: .regularExpression)
    }

    /// La clé d’un relevé OpenCode commence par le fournisseur. Les fournisseurs locaux et les variantes
    /// gratuites n’héritent pas du tarif d’un modèle public homonyme.
    static func rate(for key: String) -> (input: Double, output: Double, write: Double)? {
        let parts = key.split(separator: "/", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let model = modelID(String(parts[1]))
        if ["claude", "anthropic", "antigravity", "opencode"].contains(parts[0]), let price = claude[model] {
            return (price.input, price.output, price.write5m)
        }
        let price: Rate?
        switch parts[0] {
        case "codex", "openai": price = openAI[model]
        case "antigravity", "google": price = gemini[model]
        case "vibe", "mistral": price = mistral[model]
        case "opencode": price = openAI[model] ?? gemini[model] ?? mistral[model]
        default: price = nil
        }
        return price.map { ($0.input, $0.output, $0.input) }
    }

    /// Chaque compteur du champ « usage » est absent ou valide, sinon le relevé est incohérent.
    static func isConsistent(_ usage: [String: Any]) -> Bool {
        let detail = usage["cache_creation"] as? [String: Any] ?? [:]
        return (["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"].map { usage[$0] }
                + ["ephemeral_5m_input_tokens", "ephemeral_1h_input_tokens"].map { detail[$0] })
            .allSatisfy { $0 == nil || TokenMath.value($0) != nil }
    }

    /// Coût d’un message d’après son champ « usage » ; `nil` : modèle sans prix.
    static func claudeCost(_ model: String, _ usage: [String: Any]) -> Double? {
        guard let price = claude[model] ?? claude[modelID(model)] else { return nil }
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

/// Où en est la lecture d’un journal : octets déjà traités, ligne géante en cours d’abandon, début du fichier lu.
struct Cursor {
    var offset: UInt64 = 0
    var skipping = false  // le reste de la ligne en cours (trop longue) est ignoré jusqu’au prochain saut de ligne
    var head = Data()  // premiers octets du fichier : un fichier remplacé n’a plus le même début
    static let headSize = 256
}

/// Lecture d’un journal par blocs, ligne par ligne, sans jamais le charger en entier.
enum LineReader {
    /// Appelle `body` pour chaque ligne terminée de `handle` à partir de `cursor`, qui avance. Une ligne de plus de
    /// `maxLine` octets est ignorée, sans que la mémoire dépasse environ `maxLine + chunk` ; une dernière ligne
    /// incomplète qui tient dans cette limite n’est pas consommée et sera relue. Rend le nombre d’octets lus.
    @discardableResult
    static func lines(of handle: FileHandle, cursor: inout Cursor, maxLine: Int = .max, chunk: Int = 8 << 20,
                      onError: () -> Void = {}, body: (Data) -> Void) -> Int {
        do { try handle.seek(toOffset: cursor.offset) } catch { onError(); return 0 }
        var carry = Data()
        var read = 0
        var more = true
        while more {
            autoreleasepool {
                let next: Data?
                do { next = try handle.read(upToCount: chunk) } catch { onError(); more = false; return }
                guard let piece = next, !piece.isEmpty else { more = false; return }
                read += piece.count
                let data = carry + piece
                var start = data.startIndex
                while let newline = data[start...].firstIndex(of: 0x0A) {
                    if cursor.skipping { cursor.skipping = false }
                    else if newline > start, newline - start <= maxLine { body(Data(data[start..<newline])) }
                    start = data.index(after: newline)
                }
                let tail = data.endIndex - start
                cursor.offset += UInt64(start - data.startIndex)
                if cursor.skipping || tail > maxLine {
                    cursor.skipping = true
                    cursor.offset += UInt64(tail)
                    carry = Data()
                } else {
                    carry = Data(data[start...])
                }
            }
        }
        return read
    }
}

/// Garde d’un passage à l’autre ce qui est déjà lu : les journaux peuvent peser des centaines de mégaoctets.
final class TokenScanner: @unchecked Sendable {
    private let claudeRoot: URL
    private let codexRoots: [URL]
    private let vibeRoot: URL

    private let lock = NSLock()  // protège tout ce qui suit
    private var cursors: [String: Cursor] = [:]  // lecture des journaux Claude
    private var messages: [String: (date: Date, count: TokenCount, cost: Double?)] = [:]  // par message.id
    private var unreadableSources = Set<String>()
    private var streams: [String: TokenStream] = [:]  // cumuls Codex (un journal) et Vibe (une session) déjà lus

    private let maxLine: Int  // une ligne plus longue est ignorée
    private(set) var bytesRead = 0  // octets lus depuis la création, pour vérifier que seul l’ajout est relu
    var trackedJournals: Int { lock.lock(); defer { lock.unlock() }; return cursors.count + streams.count }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, maxLine: Int = 16 << 20) {
        self.maxLine = maxLine
        claudeRoot = home.appendingPathComponent(".claude/projects")
        codexRoots = [home.appendingPathComponent(".codex/sessions"), home.appendingPathComponent(".codex/archived_sessions")]
        vibeRoot = home.appendingPathComponent(".vibe/logs/session/unified")
    }

    func shares(days: Int, now: Date, extra: [TokenSource] = [], claudeOnly: Bool = false) -> ModelShares {
        let since = now.addingTimeInterval(-Double(days) * 86400)
        var counts: [String: TokenCount] = [:]
        var claudeCost = 0.0, otherApiCost = 0.0
        var unpriced = Set<String>(), missingTokenDetails = Set<String>()
        var rates: [String: (input: Double, output: Double, write: Double)?] = [:]
        func add(_ count: TokenCount) {
            counts[count.key] = count.adding(counts[count.key])
        }
        func estimate(_ count: TokenCount, key: String) {
            guard count.tokens > 0 else { return }
            let rate = rates[key] ?? ApiPrices.rate(for: key)
            rates[key] = .some(rate)
            guard let rate else { unpriced.insert(key); return }
            guard let input = count.inputTokens, let output = count.outputTokens else {
                missingTokenDetails.insert(key)
                return
            }
            otherApiCost += (Double(input) * rate.input + (Double(output) + Double(count.reasoningTokens ?? 0)) * rate.output
                             + Double(count.cacheWriteTokens ?? 0) * rate.write) / 1e6
        }
        lock.lock()
        unreadableSources.removeAll()
        // Toujours lus sur la plus longue période : un changement de période ne relit rien.
        scanClaude(since: now.addingTimeInterval(-Double(ModelShares.choices.max()!) * 86400))
        for message in messages.values where message.date >= since {
            add(message.count)
            if let value = message.cost { claudeCost += value }
            else if message.count.tokens > 0 { unpriced.insert(message.count.key) }
        }
        if !claudeOnly {
            scanCumulative(horizon: now.addingTimeInterval(-Double(ModelShares.choices.max()!) * 86400))
            // Un événement recopié dans une session reprise (même instant, mêmes cumuls) n’est compté qu’une fois.
            var counted = Set<EventKey>()
            for (_, stream) in streams.sorted(by: { $0.key < $1.key }) {
                for event in stream.events where event.date >= since && counted.insert(event.key).inserted {
                    add(event.count)
                    estimate(event.count, key: event.priceKey)
                }
            }
        }
        var issues = Dictionary(uniqueKeysWithValues: unreadableSources.map { ($0, Set([TokenSourceIssue.unreadable])) })
        lock.unlock()
        if !claudeOnly {
            for source in extra {
                let reading = source.read(since, days)
                for count in reading.counts {
                    add(count)
                    estimate(count, key: count.key)
                }
                if !reading.issues.isEmpty { issues[source.name, default: []].formUnion(reading.issues) }
            }
        }
        let list = counts.values.filter { $0.tokens > 0 }
            .sorted { $0.tokens == $1.tokens ? $0.key < $1.key : $0.tokens > $1.tokens }
        return ModelShares(days: days, list: list, claudeCost: claudeCost, unpriced: unpriced.sorted(), sourceIssues: issues,
                           otherApiCost: otherApiCost, missingTokenDetails: missingTokenDetails.sorted())
    }

    private func recordReadError(_ error: Error, source: String) {
        let failure = error as NSError
        if failure.domain == NSCocoaErrorDomain,
           [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(failure.code) { return }
        unreadableSources.insert(source)
    }

    private func readFile<T>(source: String, _ read: () throws -> T) -> T? {
        do { return try read() } catch { recordReadError(error, source: source); return nil }
    }

    private func attributes(of url: URL, source: String) -> [FileAttributeKey: Any]? {
        readFile(source: source) { try FileManager.default.attributesOfItem(atPath: url.path) }
    }

    private func modified(_ url: URL, source: String) -> Date? {
        attributes(of: url, source: source)?[.modificationDate] as? Date
    }

    private func journals(under root: URL, source: String) -> [URL] {
        guard let attributes = attributes(of: root, source: source) else { return [] }
        guard attributes[.type] as? FileAttributeType != .typeRegular else {
            unreadableSources.insert(source)
            return []
        }
        let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, errorHandler: { _, error in
            self.recordReadError(error, source: source)
            return true
        })
        return all?.compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" } ?? []
    }

    /// Lit ce qui a été ajouté à un journal depuis `cursor`. Fichier plus court que la lecture précédente, ou qui ne
    /// commence plus pareil : c’est un autre fichier, `reset` efface ce qu’on en avait tiré et la lecture repart du début.
    private func advance(_ url: URL, source: String, _ cursor: inout Cursor, reset: () -> Void, body: (Data) -> Void) {
        guard let size = attributes(of: url, source: source)?[.size] as? UInt64, size != cursor.offset || cursor.skipping,
              let handle = readFile(source: source, { try FileHandle(forReadingFrom: url) }) else { return }
        defer { try? handle.close() }
        if cursor.offset > 0 {
            try? handle.seek(toOffset: 0)
            if size < cursor.offset || (try? handle.read(upToCount: cursor.head.count)) != cursor.head {
                reset()
                cursor = Cursor()
            }
        }
        bytesRead += LineReader.lines(of: handle, cursor: &cursor, maxLine: maxLine, onError: {
            self.unreadableSources.insert(source)
        }, body: body)
        try? handle.seek(toOffset: 0)
        cursor.head = (try? handle.read(upToCount: Cursor.headSize)) ?? Data()
    }

    // Claude Code écrit une ligne par bloc de réponse : le même message.id revient, et il est recopié dans les sessions
    // reprises, d’où le dédoublonnage. Seuls les octets ajoutés depuis le passage précédent sont lus.
    private func scanClaude(since: Date) {
        let marker = Data(#""usage""#.utf8)
        var live = Set<String>()
        let source = "Claude Code"
        for url in journals(under: claudeRoot, source: source) {
            autoreleasepool {
                guard let date = modified(url, source: source), date >= since else { return }
                live.insert(url.path)
                var cursor = cursors[url.path] ?? Cursor()
                advance(url, source: source, &cursor, reset: {}) { line in  // un message relu garde son identifiant : rien à effacer
                    guard line.range(of: marker) != nil,
                          let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                          object["type"] as? String == "assistant",
                          let message = object["message"] as? [String: Any],
                          let model = message["model"] as? String, model.hasPrefix("claude"),
                          let id = message["id"] as? String, let usage = message["usage"] as? [String: Any],
                          let stamp = object["timestamp"] as? String,
                          let date = Values.timestamp(stamp), date >= since,
                          ApiPrices.isConsistent(usage)  // relevé incohérent : écarté
                    else { return }
                    let input = TokenMath.value(usage["input_tokens"]) ?? 0
                    let output = TokenMath.value(usage["output_tokens"]) ?? 0
                    let detail = usage["cache_creation"] as? [String: Any]
                    let writes = TokenMath.value(usage["cache_creation_input_tokens"])
                        ?? TokenMath.sum(["ephemeral_5m_input_tokens", "ephemeral_1h_input_tokens"].map {
                            TokenMath.value(detail?[$0]) ?? 0
                        })
                    let count = TokenCount(key: "claude/" + model, tokens: TokenMath.sum([input, output, writes]),
                                           inputTokens: input, outputTokens: output, cacheWriteTokens: writes)
                    messages[id] = (date, count, ApiPrices.claudeCost(model, usage))
                }
                cursors[url.path] = cursor
            }
        }
        cursors = cursors.filter { live.contains($0.key) }  // journaux disparus ou trop anciens
        messages = messages.filter { $0.value.date >= since }
    }

    // Codex et Vibe écrivent des cumuls de session horodatés : chaque relevé vaut la différence avec le précédent, au
    // modèle actif à cet instant. Une période compte les différences qui y tombent, et une session qui a commencé avant
    // elle n’est pas comptée entière.
    private func scanCumulative(horizon: Date) {
        var live = Set<String>()
        for url in codexRoots.flatMap({ journals(under: $0, source: "Codex") }) where url.lastPathComponent.hasPrefix("rollout-") {
            autoreleasepool {
                guard let date = modified(url, source: "Codex"), date >= horizon else { return }
                live.insert("codex:" + url.path)
                update("codex:" + url.path, source: "codex", files: [url], horizon: horizon, defaultModel: nil,
                       fallback: date, line: codexReading)
            }
        }
        let manager = FileManager.default
        for session in readFile(source: "Mistral Vibe", { try manager.contentsOfDirectory(atPath: vibeRoot.path) }) ?? [] {
            autoreleasepool {
                let directory = vibeRoot.appendingPathComponent(session)
                guard attributes(of: directory, source: "Mistral Vibe")?[.type] as? FileAttributeType == .typeDirectory else { return }
                let files = journals(under: directory.appendingPathComponent("journal"), source: "Mistral Vibe").sorted { $0.path < $1.path }
                guard let date = files.compactMap({ modified($0, source: "Mistral Vibe") }).max(), date >= horizon else { return }
                live.insert("vibe:" + directory.path)
                let meta = (try? Data(contentsOf: directory.appendingPathComponent("meta.json")))
                    .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
                let model = (meta?["config"] as? [String: Any])?["active_model"] as? String
                update("vibe:" + directory.path, source: "vibe", files: files, horizon: horizon,
                       defaultModel: model, fallback: date, line: vibeReading)
            }
        }
        streams = streams.filter { live.contains($0.key) }  // journaux disparus ou trop anciens
        for stream in streams.values { stream.events.removeAll { $0.date < horizon } }
    }

    private func update(_ id: String, source: String, files: [URL], horizon: Date, defaultModel: String?,
                        fallback: Date, line: (Data, TokenStream, Date) -> CumulativeReading?) {
        let stream = streams[id] ?? TokenStream(source: source)
        streams[id] = stream
        stream.defaultModel = defaultModel
        repeat {
            stream.restart = false
            for url in files {
                var cursor = stream.cursors[url.path] ?? Cursor()
                advance(url, source: source == "codex" ? "Codex" : "Mistral Vibe", &cursor, reset: { stream.restart = true }) { data in
                    if let reading = line(data, stream, fallback) { stream.ingest(reading, horizon: horizon) }
                }
                if stream.restart { break }
                stream.cursors[url.path] = cursor
            }
            // Un journal remplacé change tout le cumul de la session : elle est relue depuis le début.
            if stream.restart { stream.reset() }
        } while stream.restart
    }

    // Codex : « turn_context » donne le modèle actif ; « token_count » le cumul de la session (« total_token_usage »).
    private func codexReading(_ line: Data, _ stream: TokenStream, _ fallback: Date) -> CumulativeReading? {
        guard line.range(of: Data("token_count".utf8)) != nil || line.range(of: Data("turn_context".utf8)) != nil,
              let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let payload = object["payload"] as? [String: Any] else { return nil }
        switch object["type"] as? String {
        case "turn_context":
            if let model = payload["model"] as? String, !model.isEmpty { stream.model = model }
            return nil
        case "event_msg":
            guard payload["type"] as? String == "token_count", let info = payload["info"] as? [String: Any],
                  let total = info["total_token_usage"] as? [String: Any], let stamp = object["timestamp"] as? String,
                  let date = Values.timestamp(stamp),
                  let input = TokenMath.value(total["input_tokens"]), let output = TokenMath.value(total["output_tokens"]),
                  let cached = total["cached_input_tokens"] == nil ? 0 : TokenMath.value(total["cached_input_tokens"])
            else { return nil }  // absent ou incohérent : écarté
            let key = EventKey(source: "codex", milliseconds: Int64(date.timeIntervalSince1970 * 1000), input: input,
                               cached: cached, output: output)
            return CumulativeReading(date: date, key: key)
        default:
            return nil
        }
    }

    // Vibe : le journal d’une session répète son état ; « tokenUsage » (cumul) est suivi de « updatedAt » (millisecondes),
    // et « completion » donne le modèle. Lecture sur les octets : certaines lignes pèsent des centaines de kilo-octets.
    private func vibeReading(_ line: Data, _ stream: TokenStream, _ fallback: Date) -> CumulativeReading? {
        if let model = Self.text(after: #""completion":{"#, before: #""model":""#, in: line) {
            stream.model = model
        }
        guard let marker = line.range(of: Data(#""tokenUsage":{"#.utf8), options: .backwards) else { return nil }
        let rest = line[marker.upperBound...].prefix(400)
        guard let close = rest.firstIndex(of: UInt8(ascii: "}")) else { return nil }
        let fields = rest[rest.startIndex..<close]
        guard case let .some(input?) = Self.integer(after: #""inputTokens":"#, in: fields),
              case let .some(output?) = Self.integer(after: #""outputTokens":"#, in: fields) else { return nil }
        var cached = 0
        if let value = Self.integer(after: #""cachedInputTokens":"#, in: fields) {
            guard let value else { return nil }
            cached = value
        }
        var date = fallback
        if case let .some(milliseconds?) = Self.integer(after: #","updatedAt":"#, in: rest[close...].prefix(40),
                                                 limit: 100_000_000_000_000) {  // millisecondes : jusqu’à l’an 5138
            date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        }
        let key = EventKey(source: "vibe", milliseconds: Int64(date.timeIntervalSince1970 * 1000), input: input,
                           cached: cached, output: output)
        return CumulativeReading(date: date, key: key)
    }

    /// Texte entre guillemets après `marker` puis `key` (cherché dans les 1 000 octets suivants).
    private static func text(after marker: String, before key: String, in line: Data) -> String? {
        guard let start = line.range(of: Data(marker.utf8)) else { return nil }
        let window = line[start.upperBound...].prefix(1000)
        guard let found = window.range(of: Data(key.utf8)) else { return nil }
        let value = window[found.upperBound...]
        guard let end = value.firstIndex(of: UInt8(ascii: "\"")), end > value.startIndex else { return nil }
        return String(decoding: value[value.startIndex..<end], as: UTF8.self)
    }

    /// Entier qui suit `key` : `nil` si la clé est absente, `.some(nil)` s’il est incohérent (hors de 0 à `limit`).
    private static func integer(after key: String, in bytes: Data.SubSequence, limit: Int = TokenMath.limit) -> Int?? {
        guard let found = bytes.range(of: Data(key.utf8)) else { return nil }
        var value = 0, digits = 0
        for byte in bytes[found.upperBound...] {
            guard byte >= 0x30, byte <= 0x39 else { break }
            digits += 1
            guard digits <= 15 else { return .some(nil) }
            value = value * 10 + Int(byte - 0x30)
        }
        guard digits > 0, value <= limit else { return .some(nil) }
        return .some(value)
    }
}

/// Relevé cumulatif d’une session.
private struct CumulativeReading {
    let date: Date
    let key: EventKey
}

/// Identité d’un événement : le même instant et les mêmes cumuls dans deux journaux sont un seul événement recopié.
private struct EventKey: Hashable {
    let source: String
    let milliseconds: Int64
    let input: Int
    let cached: Int
    let output: Int

    var uncached: Int { max(0, input - cached) }
}

/// Cumul d’une session Codex (un journal) ou Vibe (un dossier), converti en différences horodatées.
private final class TokenStream {
    struct Event {
        let date: Date
        let count: TokenCount
        let priceKey: String
        let key: EventKey
    }

    let source: String  // « codex » ou « vibe »
    var cursors: [String: Cursor] = [:]  // lecture de chacun de ses journaux
    var defaultModel: String?  // à défaut de modèle dans le journal
    var model: String?  // modèle actif à la ligne lue
    var last: EventKey?  // dernier cumul lu
    var events: [Event] = []
    var restart = false  // un journal a été remplacé : tout relire

    init(source: String) { self.source = source }

    func reset() {
        cursors = [:]
        model = nil
        last = nil
        events = []
    }

    /// Ajoute la différence avec le cumul précédent. Un cumul qui recule (compteur repris à zéro) devient la nouvelle
    /// base sans rien compter. Seuls les événements de la fenêtre lue sont gardés.
    func ingest(_ reading: CumulativeReading, horizon: Date) {
        defer { last = reading.key }
        let input = reading.key.uncached - (last?.uncached ?? 0)
        let output = reading.key.output - (last?.output ?? 0)
        let delta = input + output
        guard delta > 0, reading.date >= horizon else { return }
        let active = model ?? defaultModel ?? "?"
        let displayed = source == "vibe" && active.hasPrefix("mistral-medium") ? "mistral-medium-latest" : active
        let count = TokenCount(key: source + "/" + displayed, tokens: delta,
                               inputTokens: input >= 0 ? input : nil, outputTokens: output >= 0 ? output : nil)
        events.append(Event(date: reading.date, count: count, priceKey: source + "/" + active, key: reading.key))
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

    private static func adaptive(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }

    /// Couleur par famille, stable d’un relevé à l’autre et contrastée dans les deux apparences ; les inconnus suivent leur rang.
    static func color(_ count: TokenCount, rank: Int) -> Color {
        if let color = count.color { return color }
        let families: [(String, Color)] = [
            ("opus", adaptive(light: (0.76, 0.34, 0.22), dark: (0.88, 0.48, 0.35))),
            ("sonnet", adaptive(light: (0.78, 0.45, 0.12), dark: (0.95, 0.65, 0.36))),
            ("haiku", adaptive(light: (0.62, 0.51, 0.22), dark: (0.86, 0.77, 0.54))),
            ("fable", adaptive(light: (0.74, 0.28, 0.48), dark: (0.88, 0.48, 0.65))),
            ("mistral", adaptive(light: (0.80, 0.22, 0.17), dark: (0.92, 0.35, 0.29))),
            ("codex/", adaptive(light: (0.36, 0.42, 0.50), dark: (0.58, 0.65, 0.74))),
            ("gemini", adaptive(light: (0.18, 0.45, 0.84), dark: (0.42, 0.68, 1.00))),
        ]
        return families.first { count.key.lowercased().contains($0.0) }?.1
            ?? [Color.indigo, .mint, .brown, .cyan, .pink][rank % 5]
    }

    static func percent(_ value: Int, of total: Int) -> String {
        let percent = Double(value) / Double(max(total, 1)) * 100
        return percent > 0 && percent < 1 ? L10n.lessThanOnePercent() : L10n.percent(Int(percent.rounded()))
    }

    /// Distribue les points restant après la troncature aux plus grands restes. À égalité, la première part l’emporte.
    static func apportionedPercentages(_ weights: [Int]) -> [Int] {
        let total = weights.reduce(0.0) { $0 + Double($1) }
        guard total > 0 else { return weights.map { _ in 0 } }
        let exact = weights.map { Double($0) * 100 / total }
        var whole = exact.map(Int.init)
        let remaining = 100 - whole.reduce(0, +)
        let ranked = exact.indices.sorted {
            let left = exact[$0] - Double(whole[$0]), right = exact[$1] - Double(whole[$1])
            return left == right ? $0 < $1 : left > right
        }
        for index in ranked.prefix(remaining) { whole[index] += 1 }
        return whole
    }

    /// Sans décimales à partir de 10 $, au centime ou plus fin en dessous.
    static func dollars(_ value: Double) -> String {
        if value == 0 { return L10n.isFrench ? "0 $" : "$0" }
        let digits = value >= 10 ? 0 : value < 0.1 ? 4 : 2
        let number = value.formatted(.number.precision(.fractionLength(digits)).locale(Values.locale))
        return L10n.isFrench ? number + " $" : "$" + number
    }

    static func days(_ count: Int) -> String {
        L10n.tr("\(count) jour\(count > 1 ? "s" : "")", en: "\(count) day\(count > 1 ? "s" : "")")
    }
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
    /// Répartition sur 30 jours pour l’équivalent API d’`Arbitrage` : indépendante de la carte, calculée seulement si
    /// `wantsMonthly` le demande.
    @Published private(set) var monthly: ModelShares?
    var wantsMonthly: () -> Bool = { false }
    private var monthlyRunning = false
    private var monthlyComputed: Date?
    private var computed: Date?

    init(defaults: UserDefaults = .standard, scanner: TokenScanner = TokenScanner()) {
        self.defaults = defaults
        self.scanner = scanner
        shown = defaults.bool(forKey: "showPie")
        let stored = defaults.integer(forKey: "pieDays")
        days = ModelShares.choices.contains(stored) ? stored : 7
    }

    static var effectiveTokenSources: [TokenSource] {
        let extra = ExtensionSlots.tokenSources
        var builtIn: [TokenSource] = []
        if !extra.contains(where: { $0.name.caseInsensitiveCompare("Antigravity") == .orderedSame }) {
            builtIn.append(AntigravityShares.tokenSource)
        }
        if !extra.contains(where: { $0.name.caseInsensitiveCompare("OpenCode") == .orderedSame }) {
            builtIn.append(OpenCodeProvider.tokenSource)
        }
        return builtIn + extra
    }

    /// Au plus une lecture par minute pour une même période.
    func refresh(now: Date = Date()) {
        refreshMonthly(now: now)
        guard shown, !running else { return }
        if shares?.days == days, let computed, now.timeIntervalSince(computed) < 60 { return }
        running = true
        let days = days, scanner = scanner, extra = Self.effectiveTokenSources
        Task {
            let result = await Task.detached(priority: .utility) { scanner.shares(days: days, now: now, extra: extra) }.value
            running = false
            shares = result
            computed = now
            if self.days != days { refresh() }  // période changée pendant la lecture
        }
    }
}

extension SharesModel {
    /// Au plus une lecture toutes les 10 minutes ; le résultat est effacé quand l’équivalent n’est plus demandé.
    func refreshMonthly(now: Date = Date()) {
        guard wantsMonthly() else {
            if monthly != nil { monthly = nil }
            return
        }
        guard !monthlyRunning else { return }
        if monthly != nil, let monthlyComputed, now.timeIntervalSince(monthlyComputed) < 600 { return }
        if let shares, shares.days == 30, let computed, now.timeIntervalSince(computed) < 600 {
            monthly = shares
            monthlyComputed = computed
            return
        }
        monthlyRunning = true
        let scanner = scanner
        Task {
            // Seul le coût de Claude compte ici : ne lit pas les journaux Codex ni Vibe.
            let result = await Task.detached(priority: .utility) { scanner.shares(days: 30, now: now, claudeOnly: true) }.value
            monthlyRunning = false
            guard wantsMonthly() else { return }
            monthly = result
            monthlyComputed = now
        }
    }
}

struct SharesCard: View {
    @ObservedObject var model: SharesModel
    /// Rendu destiné à être partagé : sans montant.
    var shared = false
    var compact = false

    /// Le coût au prix de l’API, ou `nil` : rien à montrer, ou image partagée (jamais de montant).
    static func showsCost(_ shares: ModelShares?, shared: Bool) -> Bool {
        guard !shared, let shares else { return false }
        return shares.apiCost > 0 || !shares.unpriced.isEmpty || !shares.missingTokenDetails.isEmpty
    }

    static func costText(_ shares: ModelShares) -> String {
        guard shares.apiCost > 0 else {
            return L10n.tr("Équivalent API indisponible", en: "API equivalent unavailable")
        }
        let total = ShareFormat.dollars(shares.apiCost)
        return L10n.tr("≈ \(total) au prix public de l’API", en: "≈ \(total) at public API prices")
    }

    static func costHelp(_ shares: ModelShares) -> String {
        var lines = [L10n.tr(
            "Estimation au tarif standard des tokens de texte (\(ApiPrices.date), Claude \(ApiPrices.claudeDate)). Lectures de cache incluses pour Claude Code. Les abonnements sont facturés séparément.",
            en: "Estimate at standard text token rates (\(ApiPrices.date), Claude \(ApiPrices.claudeDate)). Includes cache reads for Claude Code. Subscriptions are billed separately."
        )]
        if !shares.unpriced.isEmpty {
            let models = shares.unpriced.joined(separator: ", ")
            lines.append(L10n.tr("Sans tarif public connu, hors estimation · \(models)",
                                 en: "Excluded for lack of known public pricing · \(models)"))
        }
        if !shares.missingTokenDetails.isEmpty {
            let models = shares.missingTokenDetails.joined(separator: ", ")
            lines.append(L10n.tr("Relevés exclus faute de détail entrée/sortie · \(models)",
                                 en: "Readings excluded for lack of input/output counts · \(models)"))
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        // Période changée : l’ancien résultat n’est pas montré sous le nouveau titre.
        let shares = model.shares.flatMap { $0.days == model.days ? $0 : nil }
        Card(compact: compact) {
            Group {
                let title = L10n.tr("Répartition · \(ShareFormat.days(model.days))", en: "Breakdown · \(ShareFormat.days(model.days))")
                let picker = CapsulePicker(options: ModelShares.choices.map { (value: $0, label: L10n.tr("\($0) j", en: "\($0) d")) }, selection: $model.days)
                if compact {
                    CardHeader(title: title) { PanelSymbol(name: "chart.pie") } trailing: { picker }
                } else {
                    HStack {
                        Label { Text(title) } icon: { Image(systemName: "chart.pie").panelLogoStyle() }.font(.headline)
                        Spacer(minLength: 4)
                        picker
                    }
                }
            }
            .help(L10n.tr("Tokens hors lectures de cache, d’après les journaux de ce Mac : ", en: "Tokens excluding cache reads, from this Mac’s logs: ")
                  + (["Claude Code", "Codex", "Mistral Vibe"] + SharesModel.effectiveTokenSources.map(\.name)).joined(separator: ", ")
                  + ".")
            if let shares, !shares.list.isEmpty {
                Pie(shares: shares)
            } else {
                Text(shares == nil ? L10n.tr("Calcul en cours…", en: "Calculating…")
                        : L10n.tr("Aucun token compté sur \(ShareFormat.days(model.days))", en: "No tokens counted over \(ShareFormat.days(model.days))"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let shares {
                let unreadable = shares.sources(with: .unreadable)
                let approximate = shares.sources(with: .approximate)
                if !unreadable.isEmpty {
                    Text(L10n.tr("Total partiel : " + unreadable.joined(separator: ", ") + " illisible" + (unreadable.count == 1 ? "" : "s"),
                                 en: "Partial total: " + unreadable.joined(separator: ", ") + " unreadable"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if !approximate.isEmpty {
                    Text(L10n.tr("Total approché : ", en: "Approximate total: ") + approximate.joined(separator: ", "))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            if let shares, Self.showsCost(shares, shared: shared) {
                Text(Self.costText(shares))
                    .font(.caption).monospacedDigit()
                    .help(Self.costHelp(shares))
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
        } + (rest > 0 ? [(name: L10n.tr("Autres (\(list.count - top.count))", en: "Others (\(list.count - top.count))"), tokens: rest, color: Color.secondary.opacity(0.5))] : [])
        let percentages = ShareFormat.apportionedPercentages(slices.map(\.tokens))
        let starts = slices.indices.map { i in Double(TokenMath.sum(slices[..<i].map(\.tokens))) / Double(max(total, 1)) }
        HStack(spacing: 14) {
            ZStack {
                ForEach(slices.indices, id: \.self) { i in
                    let end = i + 1 < slices.count ? starts[i + 1] : 1
                    Ring(start: starts[i], end: slices.count > 1 ? max(starts[i], end - 0.004) : end).fill(slices[i].color)
                        .help(L10n.tr("\(slices[i].name) : \(Values.tokens(slices[i].tokens)) tokens", en: "\(slices[i].name): \(Values.tokens(slices[i].tokens)) tokens"))
                        .accessibilityHidden(true)
                }
                VStack(spacing: 0) {
                    Text(Values.tokens(total)).font(.caption.weight(.semibold)).monospacedDigit()
                    Text("tokens").font(.caption2).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(L10n.tr("Total : \(Values.tokens(total)) tokens", en: "Total: \(Values.tokens(total)) tokens"))
            }
            .frame(width: 86, height: 86)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(slices.indices, id: \.self) { i in
                    HStack(spacing: 6) {
                        Circle().fill(slices[i].color).frame(width: 7, height: 7).accessibilityHidden(true)
                        Text(slices[i].name).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(ShareFormat.percent(percentages[i], of: 100)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    .help(L10n.tr("\(slices[i].name) : \(Values.tokens(slices[i].tokens)) tokens", en: "\(slices[i].name): \(Values.tokens(slices[i].tokens)) tokens"))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(slices[i].name), \(ShareFormat.percent(percentages[i], of: 100)), \(Values.tokens(slices[i].tokens)) tokens")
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
