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
        var id = name.lowercased()
        func digits(_ part: Substring) -> Bool {
            !part.isEmpty && part.unicodeScalars.allSatisfy { $0.properties.numericType == .decimal }
        }
        let date = id.suffix(11)
        if date.count == 11, date.first == "-", date.dropFirst(5).first == "-", date.dropFirst(8).first == "-",
           digits(date.dropFirst().prefix(4)), digits(date.dropFirst(6).prefix(2)), digits(date.suffix(2)) {
            id.removeLast(11)
        } else if id.suffix(9).first == "-", id.suffix(9).count == 9, digits(id.suffix(8)) {
            id.removeLast(9)
        }
        if let dash = id.lastIndex(of: "-") {
            switch id[id.index(after: dash)...] {
            case "low", "medium", "high", "xhigh", "max", "none":
                id.removeSubrange(dash...)
                if id.hasSuffix("-tiered") { id.removeLast(7) }
            default: break
            }
        }
        if id.hasPrefix("claude-"), let dot = id.firstIndex(of: "."), let dash = id.lastIndex(of: "-"), dash < dot,
           digits(id[id.index(after: dash)..<dot]), digits(id[id.index(after: dot)...]) {
            switch id[..<dash] {
            case "claude-opus", "claude-sonnet", "claude-haiku", "claude-fable": id.replaceSubrange(dot...dot, with: "-")
            default: break
            }
        }
        return id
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
        let detail = usage["cache_creation"] as? [String: Any]
        func valid(_ value: Any?) -> Bool { value == nil || TokenMath.value(value) != nil }
        return valid(usage["input_tokens"]) && valid(usage["output_tokens"])
            && valid(usage["cache_read_input_tokens"]) && valid(usage["cache_creation_input_tokens"])
            && valid(detail?["ephemeral_5m_input_tokens"]) && valid(detail?["ephemeral_1h_input_tokens"])
    }

    static func claudeCost(_ model: String, _ usage: [String: Any]) -> Double? {
        func count(_ object: [String: Any], _ key: String) -> Double { (object[key] as? NSNumber)?.doubleValue ?? 0 }
        let detail = usage["cache_creation"] as? [String: Any]
        return claudeCost(model, input: count(usage, "input_tokens"), output: count(usage, "output_tokens"),
                          read: count(usage, "cache_read_input_tokens"), writes: count(usage, "cache_creation_input_tokens"),
                          detail: detail.map { (count($0, "ephemeral_5m_input_tokens"), count($0, "ephemeral_1h_input_tokens")) })
    }

    /// Les écritures détaillées priment pour le prix, le total explicite pour le nombre de tokens.
    static func claudeCost(_ model: String, input: Double, output: Double, read: Double, writes: Double,
                           detail: (short: Double, long: Double)?) -> Double? {
        guard let price = claude[model] ?? claude[modelID(model)] else { return nil }
        let cost = detail.map { $0.short * price.write5m + $0.long * price.write1h }
            ?? writes * price.write5m
        return (input * price.input + output * price.output + read * price.read + cost) / 1e6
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
        scanLines(of: handle, cursor: &cursor, maxLine: maxLine, chunk: chunk, onError: onError) { body(Data(buffer: $0)) }
    }

    /// Le tampon n’est valide que pendant l’appel. Seules les lignes à cheval sur deux blocs sont recopiées.
    @discardableResult
    static func scanLines(of handle: FileHandle, cursor: inout Cursor, maxLine: Int = .max, chunk: Int = 8 << 20,
                          onError: () -> Void = {}, body: (UnsafeBufferPointer<UInt8>) -> Void) -> Int {
        do { try handle.seek(toOffset: cursor.offset) } catch { onError(); return 0 }
        var carry = [UInt8]()
        var read = 0
        var more = true
        while more {
            autoreleasepool {
                let next: Data?
                do { next = try handle.read(upToCount: chunk) } catch { onError(); more = false; return }
                guard let piece = next, !piece.isEmpty else { more = false; return }
                read += piece.count
                piece.withUnsafeBytes { raw in
                    let bytes = raw.bindMemory(to: UInt8.self)
                    var start = 0
                    while start < bytes.count {
                        let rest = Bytes(rebasing: bytes[start...])
                        let newline = rest.firstByte(10)
                        let length = newline ?? rest.count
                        let size = carry.count + length
                        if cursor.skipping || size > maxLine {
                            cursor.skipping = newline == nil
                        } else if newline == nil {
                            carry.append(contentsOf: rest)
                            break
                        } else if !carry.isEmpty {
                            carry.append(contentsOf: rest.prefix(length))
                            carry.withUnsafeBufferPointer(body)
                        } else if length > 0 {
                            body(Bytes(rebasing: rest.prefix(length)))
                        }
                        let delimiter = newline == nil ? 0 : 1
                        cursor.offset += UInt64(size + delimiter)
                        start += length + delimiter
                        carry.removeAll(keepingCapacity: true)
                    }
                }
            }
        }
        return read
    }
}

private typealias Bytes = UnsafeBufferPointer<UInt8>

private extension UnsafeBufferPointer where Element == UInt8 {
    func firstByte(_ byte: UInt8) -> Int? {
        guard let baseAddress, let match = memchr(baseAddress, Int32(byte), count) else { return nil }
        return match - UnsafeMutableRawPointer(mutating: baseAddress)
    }

    func after(_ needle: StaticString) -> Bytes? {
        guard let baseAddress, let match = memmem(baseAddress, count, needle.utf8Start, needle.utf8CodeUnitCount) else { return nil }
        let end = match - UnsafeMutableRawPointer(mutating: baseAddress) + needle.utf8CodeUnitCount
        return Bytes(rebasing: self[end...])
    }

    func matches(_ key: StaticString) -> Bool {
        count == key.utf8CodeUnitCount && memcmp(baseAddress!, key.utf8Start, count) == 0
    }
}

/// Garde d’un passage à l’autre ce qui est déjà lu : les journaux peuvent peser des centaines de mégaoctets.
final class TokenScanner: @unchecked Sendable {
    private let claudeRoot: URL
    private let codexRoots: [URL]
    private let vibeRoot: URL

    private let lock = NSLock()  // protège tout ce qui suit
    private let errorLock = NSLock()  // erreurs concurrentes pendant l’énumération des répertoires
    private var cursors: [String: Cursor] = [:]  // lecture des journaux Claude
    private var messages: [String: Message] = [:]  // par message.id
    private var unreadableSources = Set<String>()
    private var streams: [String: TokenStream] = [:]  // cumuls Codex (un journal) et Vibe (une session) déjà lus

    private let maxLine: Int  // une ligne plus longue est ignorée
    private var totalBytes = 0  // octets lus depuis la création, pour vérifier que seul l’ajout est relu
    var bytesRead: Int { lock.withLock { totalBytes } }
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
            counted.reserveCapacity(streams.values.reduce(0) { $0 + $1.events.count })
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

    private static func missing(_ error: Error) -> Bool {
        let failure = error as NSError
        return failure.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(failure.code)
    }

    private func recordReadError(_ error: Error, source: String) {
        if Self.missing(error) { return }
        _ = errorLock.withLock { unreadableSources.insert(source) }
    }

    private func readFile<T>(source: String, _ read: () throws -> T) -> T? {
        do { return try read() } catch { recordReadError(error, source: source); return nil }
    }

    private struct Journal {
        let url: URL
        let path: String
        let size: UInt64
        let modified: Date
    }

    private static let journalKeys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]

    /// L’énumérateur précharge les deux attributs, y compris au changement de période.
    private func journals(under root: URL, source: String, byProject: Bool = false) -> [Journal] {
        let manager = FileManager.default
        let keys = Self.journalKeys
        let options: FileManager.DirectoryEnumerationOptions = byProject ? [.skipsSubdirectoryDescendants] : []
        guard let all = manager.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: options,
                                           errorHandler: { _, error in
            self.recordReadError(error, source: source)
            return true
        }) else { return [] }
        func journal(_ url: URL) -> Journal? {
            guard url.pathExtension == "jsonl",
                  let meta = readFile(source: source, { try url.resourceValues(forKeys: keys) }),
                  let date = meta.contentModificationDate, let size = meta.fileSize else { return nil }
            return Journal(url: url, path: url.path, size: UInt64(size), modified: date)
        }
        if byProject {
            // Le parcours séquentiel des projets domine le coût d’un changement de période.
            let projects = all.compactMap { $0 as? URL }
            return parallelMap(projects) { url -> [Journal] in
                if url.hasDirectoryPath { return journals(under: url, source: source) }
                return journal(url).map { [$0] } ?? []
            }.flatMap { $0 }
        }
        var result = [Journal]()
        for case let url as URL in all {
            if let file = journal(url) { result.append(file) }
        }
        return result
    }

    /// Une tâche par journal Claude ou session cumulative. Le verrou de shares interdit deux passages
    /// simultanés. Chaque tâche garde ses erreurs et ses compteurs jusqu’à la fusion dans l’ordre initial.
    private func parallelMap<Input, Output>(_ jobs: [Input], size: ((Input) -> UInt64)? = nil,
                                           _ run: (Input) -> Output) -> [Output] {
        guard jobs.count > 1 else { return jobs.map { job in autoreleasepool { run(job) } } }
        let merge = NSLock()
        var results = [Output?](repeating: nil, count: jobs.count)
        // Les plus gros d’abord pour ne pas finir avec un seul cœur occupé.
        let order = size.map { size in jobs.indices.sorted { size(jobs[$0]) > size(jobs[$1]) } }
        DispatchQueue.concurrentPerform(iterations: jobs.count) { index in
            let i = order?[index] ?? index
            autoreleasepool {
                let result = run(jobs[i])
                merge.withLock { results[i] = result }
            }
        }
        return results.map { $0! }
    }

    private struct ReadStats {
        var bytes = 0
        var unreadable = false
    }

    private func merge(_ stats: ReadStats, source: String) {
        totalBytes += stats.bytes
        if stats.unreadable { unreadableSources.insert(source) }
    }

    /// Une troncature ou un changement d’en-tête impose de repartir du début.
    private func advance(_ file: Journal, _ cursor: inout Cursor, stats: inout ReadStats,
                         reset: () -> Void, body: (Bytes) -> Void) {
        guard file.size != cursor.offset || cursor.skipping else { return }
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: file.url) }
        catch {
            if !Self.missing(error) { stats.unreadable = true }
            return
        }
        defer { try? handle.close() }
        if cursor.offset > 0, file.size < cursor.offset || (try? handle.read(upToCount: cursor.head.count)) != cursor.head {
            reset()
            cursor = Cursor()
        }
        let bytes = LineReader.scanLines(of: handle, cursor: &cursor, maxLine: maxLine, onError: {
            stats.unreadable = true
        }, body: body)
        stats.bytes += bytes
        try? handle.seek(toOffset: 0)
        cursor.head = (try? handle.read(upToCount: Cursor.headSize)) ?? Data()
    }

    private typealias Message = (date: Date, count: TokenCount, cost: Double?)

    private static func claudeMessage(_ line: Bytes, since: Date) -> (String, Message)? {
        guard line.after(#""usage""#) != nil, let entry = try? JournalEntry(line, claude: true),
              entry.type == "assistant", let model = entry.model, model.hasPrefix("claude"),
              let id = entry.id, let date = entry.date, date >= since, let usage = entry.usage,
              let input = usage.input, let output = usage.output, let cached = usage.cached,
              let short = usage.short, let long = usage.long else { return nil }
        // Chaque compteur est déjà borné à TokenMath.limit.
        let writes = usage.writes ?? (short + long)
        let count = TokenCount(key: "claude/" + model, tokens: input + output + writes,
                               inputTokens: input, outputTokens: output, cacheWriteTokens: writes)
        let cost = ApiPrices.claudeCost(model, input: Double(input), output: Double(output), read: Double(cached),
                                       writes: Double(writes), detail: usage.detailed ? (Double(short), Double(long)) : nil)
        return (id, (date, count, cost))
    }

    // Le même message.id revient sur plusieurs blocs, parfois dans des sessions reprises.
    private func scanClaude(since: Date) {
        let source = "Claude Code"
        var live = Dictionary<String, Cursor>(minimumCapacity: cursors.count)
        var jobs = [(Journal, Cursor)]()
        for file in journals(under: claudeRoot, source: source, byProject: true) where file.modified >= since {
            let cursor = cursors[file.path] ?? Cursor()
            if file.size == cursor.offset && !cursor.skipping { live[file.path] = cursor }
            else { jobs.append((file, cursor)) }
        }
        let results = parallelMap(jobs, size: { $0.0.size }) { file, previous in
            var cursor = previous, stats = ReadStats()
            var updates = [(String, Message)]()
            advance(file, &cursor, stats: &stats, reset: {}) { line in
                if let message = Self.claudeMessage(line, since: since) { updates.append(message) }
            }
            return (file.path, cursor, stats, updates)
        }
        for (path, cursor, stats, updates) in results {
            merge(stats, source: source)
            live[path] = cursor
            for (id, message) in updates { messages[id] = message }
        }
        cursors = live
        if messages.values.contains(where: { $0.date < since }) {
            messages = messages.filter { $0.value.date >= since }
        }
    }

    private struct Session {
        let stream: TokenStream
        let files: [Journal]
        let fallback: Date
        let meta: URL?
    }

    // Un journal par session Codex, plusieurs journaux ordonnés par session Vibe.
    private func scanCumulative(horizon: Date) {
        var live = Dictionary<String, TokenStream>(minimumCapacity: streams.count)
        var jobs = [Session]()
        func register(_ id: String, files: [Journal], fallback: Date, meta: URL? = nil) {
            let stream = streams[id] ?? TokenStream(source: meta == nil ? "codex" : "vibe")
            live[id] = stream
            if files.contains(where: { file in
                guard let cursor = stream.cursors[file.path] else { return true }
                return file.size != cursor.offset || cursor.skipping
            }) {
                jobs.append(Session(stream: stream, files: files, fallback: fallback, meta: meta))
            }
        }
        for root in codexRoots {
            for file in journals(under: root, source: "Codex")
                where file.modified >= horizon && file.url.lastPathComponent.hasPrefix("rollout-") {
                register("codex:" + file.path, files: [file], fallback: file.modified)
            }
        }
        let directories = readFile(source: "Mistral Vibe") {
            try FileManager.default.contentsOfDirectory(at: vibeRoot, includingPropertiesForKeys: [.isDirectoryKey])
        }
        let sessions = parallelMap(directories ?? []) { directory -> (URL, [Journal]) in
            guard directory.hasDirectoryPath else { return (directory, []) }
            let files = journals(under: directory.appendingPathComponent("journal", isDirectory: true), source: "Mistral Vibe")
                .sorted { $0.path < $1.path }
            return (directory, files)
        }
        for (directory, files) in sessions {
            guard let date = files.lazy.map(\.modified).max(), date >= horizon else { continue }
            register("vibe:" + directory.path, files: files, fallback: date, meta: directory.appendingPathComponent("meta.json", isDirectory: false))
        }
        let results = parallelMap(jobs, size: { $0.files.reduce(0) { $0 + $1.size } }) { update($0, horizon: horizon) }
        for (job, stats) in zip(jobs, results) { merge(stats, source: job.meta == nil ? "Codex" : "Mistral Vibe") }
        streams = live
        for stream in streams.values { stream.events.removeAll { $0.date < horizon } }
    }

    private func update(_ session: Session, horizon: Date) -> ReadStats {
        var stats = ReadStats()
        let stream = session.stream
        if let url = session.meta {
            let meta = (try? Data(contentsOf: url)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
            stream.defaultModel = (meta?["config"] as? [String: Any])?["active_model"] as? String
        }
        repeat {
            stream.restart = false
            for file in session.files {
                var cursor = stream.cursors[file.path] ?? Cursor()
                advance(file, &cursor, stats: &stats, reset: { stream.restart = true }) { line in
                    let reading = session.meta == nil ? codexReading(line, stream) : vibeReading(line, stream, session.fallback)
                    if let reading { stream.ingest(reading, horizon: horizon) }
                }
                if stream.restart { break }
                stream.cursors[file.path] = cursor
            }
            // Un journal remplacé change tout le cumul de la session : elle est relue depuis le début.
            if stream.restart { stream.reset() }
        } while stream.restart
        return stats
    }

    private func codexReading(_ line: Bytes, _ stream: TokenStream) -> CumulativeReading? {
        guard line.after("token_count") != nil || line.after("turn_context") != nil,
              let entry = try? JournalEntry(line, claude: false) else { return nil }
        if entry.type == "turn_context", let model = entry.model, !model.isEmpty { stream.model = model }
        guard entry.type == "event_msg", entry.payloadType == "token_count", let date = entry.date,
              let total = entry.usage, let input = total.input, let output = total.output, let cached = total.cached
        else { return nil }
        let key = EventKey(source: "codex", milliseconds: Int64(date.timeIntervalSince1970 * 1000), input: input,
                           cached: cached, output: output)
        return CumulativeReading(date: date, key: key)
    }

    // Vibe répète son état : conserver le dernier tokenUsage et le premier modèle de la ligne.
    private func vibeReading(_ line: Bytes, _ stream: TokenStream, _ fallback: Date) -> CumulativeReading? {
        if let completion = line.after(#""completion":{"#),
           let value = Bytes(rebasing: completion.prefix(1000)).after(#""model":""#),
           let end = value.firstByte(34), end > 0 {
            stream.model = String(decoding: value.prefix(end), as: UTF8.self)
        }
        guard var last = line.after(#""tokenUsage":{"#) else { return nil }
        while let next = last.after(#""tokenUsage":{"#) { last = next }
        let rest = Bytes(rebasing: last.prefix(400))
        guard let close = rest.firstByte(125) else { return nil }
        let fields = Bytes(rebasing: rest.prefix(close))
        guard case let .some(input?) = Self.integer(after: #""inputTokens":"#, in: fields),
              case let .some(output?) = Self.integer(after: #""outputTokens":"#, in: fields) else { return nil }
        var cached = 0
        if let value = Self.integer(after: #""cachedInputTokens":"#, in: fields) {
            guard let value else { return nil }
            cached = value
        }
        var date = fallback
        if case let .some(milliseconds?) = Self.integer(after: #","updatedAt":"#, in: Bytes(rebasing: rest[close...].prefix(40)),
                                                       limit: 100_000_000_000_000) {
            date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        }
        let key = EventKey(source: "vibe", milliseconds: Int64(date.timeIntervalSince1970 * 1000), input: input,
                           cached: cached, output: output)
        return CumulativeReading(date: date, key: key)
    }

    /// Entier qui suit la clé : nil si absente, .some(nil) si incohérent.
    private static func integer(after key: StaticString, in bytes: Bytes, limit: Int = TokenMath.limit) -> Int?? {
        guard let rest = bytes.after(key) else { return nil }
        var value = 0, digits = 0
        for byte in rest {
            guard byte >= 0x30, byte <= 0x39 else { break }
            digits += 1
            guard digits <= 15 else { return .some(nil) }
            value = value * 10 + Int(byte - 0x30)
        }
        guard digits > 0, value <= limit else { return .some(nil) }
        return .some(value)
    }
}

/// Lecteur JSON à usage unique. Les clés et les valeurs ne quittent pas le tampon de la ligne.
/// Les champs ignorés restent validés, même après le dernier compteur utile.
private struct JournalJSON {
    enum Failure: Error { case invalid, duplicate }
    let bytes: Bytes
    var i = 0

    private var current: UInt8 { i < bytes.count ? bytes[i] : 0 }

    private mutating func take(_ byte: UInt8) -> Bool {
        guard current == byte else { return false }
        i += 1
        return true
    }

    private mutating func space() {
        while current == 32 || current == 9 || current == 13 || current == 10 { i += 1 }
    }

    mutating func finish() throws {
        space()
        guard i == bytes.count else { throw Failure.invalid }
    }

    /// Une chaîne échappée n’est décodée par Foundation que si on en a besoin.
    private mutating func string<T>(_ consume: (Bytes, inout JournalJSON) throws -> T) throws -> T {
        let start = i
        let escaped = try skipString()
        if !escaped {
            let value = Bytes(rebasing: bytes[(start + 1)..<(i - 1)])
            return try consume(value, &self)
        }
        let data = Data(buffer: Bytes(rebasing: bytes[start..<i]))
        guard var text = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? String
        else { throw Failure.invalid }
        return try text.withUTF8 { try consume($0, &self) }
    }

    mutating func text() throws -> String? {
        guard current == 34 else { try skip(); return nil }
        return try string { value, _ in String(decoding: value, as: UTF8.self) }
    }

    mutating func timestamp() throws -> Date? {
        guard current == 34 else { try skip(); return nil }
        return try string { value, _ in Values.timestamp(value) }
    }

    /// Numéro unique par clé utile pour repérer les doublons sans dictionnaire.
    enum Key: Int {
        case type, timestamp, message, payload, model, id, usage, info, total
        case input, output, cached, read, writes, creation, short, long

        init?(_ name: Bytes) {
            if name.matches("type") { self = .type }
            else if name.matches("timestamp") { self = .timestamp }
            else if name.matches("message") { self = .message }
            else if name.matches("payload") { self = .payload }
            else if name.matches("model") { self = .model }
            else if name.matches("id") { self = .id }
            else if name.matches("usage") { self = .usage }
            else if name.matches("info") { self = .info }
            else if name.matches("total_token_usage") { self = .total }
            else if name.matches("input_tokens") { self = .input }
            else if name.matches("output_tokens") { self = .output }
            else if name.matches("cached_input_tokens") { self = .cached }
            else if name.matches("cache_read_input_tokens") { self = .read }
            else if name.matches("cache_creation_input_tokens") { self = .writes }
            else if name.matches("cache_creation") { self = .creation }
            else if name.matches("ephemeral_5m_input_tokens") { self = .short }
            else if name.matches("ephemeral_1h_input_tokens") { self = .long }
            else { return nil }
        }
    }

    /// Renvoie faux pour une valeur JSON d’un autre type.
    @discardableResult
    mutating func object(_ field: (Key, inout JournalJSON) throws -> Void) throws -> Bool {
        space()
        guard take(123) else { try skip(); return false }
        space()
        if take(125) { return true }
        var seen = 0
        repeat {
            space()
            try string { key, json in
                json.space()
                guard json.take(58) else { throw Failure.invalid }
                json.space()
                guard let name = Key(key) else { try json.skip(); return }
                let bit = 1 << name.rawValue
                guard seen & bit == 0 else { throw Failure.duplicate }
                seen |= bit
                try field(name, &json)
            }
            space()
        } while take(44)
        guard take(125) else { throw Failure.invalid }
        return true
    }

    /// Entiers usuels sans NSNumber. Pour les décimales et exposants, garder les arrondis de TokenMath.
    mutating func count() throws -> Int? {
        guard current == 45 || current &- 48 < 10 else { try skip(); return nil }
        let start = i
        let integer = try number()
        if integer && bytes[start] != 45 {
            guard i - start <= 13 else { return nil }
            var value = 0
            for b in bytes[start..<i] { value = value * 10 + Int(b - 48) }
            return value <= TokenMath.limit ? value : nil
        }
        let data = Data(buffer: Bytes(rebasing: bytes[start..<i]))
        return TokenMath.value(try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed))
    }

    private mutating func digits() throws {
        guard current &- 48 < 10 else { throw Failure.invalid }
        repeat { i += 1 } while current &- 48 < 10
    }

    private mutating func number() throws -> Bool {
        _ = take(45)
        if !take(48) { try digits() }
        var integer = true
        if take(46) { integer = false; try digits() }
        if take(101) || take(69) {
            integer = false
            if !take(43) { _ = take(45) }
            try digits()
        }
        return integer
    }

    private mutating func hexUnit() throws -> Int {
        var value = 0
        for _ in 0..<4 {
            let b = current, lower = b | 32
            if b &- 48 < 10 { value = value * 16 + Int(b - 48) }
            else if lower &- 97 < 6 { value = value * 16 + Int(lower - 87) }
            else { throw Failure.invalid }
            i += 1
        }
        return value
    }

    private mutating func skipString() throws -> Bool {
        guard take(34) else { throw Failure.invalid }
        var escaped = false
        while i < bytes.count {
            // Les longs fragments ASCII sans échappement se parcourent par groupes de 16 octets.
            while bytes.count - i >= 16 {
                let v = UnsafeRawPointer(bytes.baseAddress! + i).loadUnaligned(as: SIMD16<UInt8>.self)
                let special = (v .== 34) .| (v .== 92) .| ((v &- 32) .>= 96)
                let lanes = SIMD16<UInt8>(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15)
                let n = SIMD16<UInt8>(repeating: 16).replacing(with: lanes, where: special).min()
                i += Int(n)
                if n != 16 { break }
            }
            guard i < bytes.count else { break }
            let b = bytes[i]
            i += 1
            switch b {
            case 34: return escaped
            case 92:
                escaped = true
                switch current {
                case 34, 47, 92, 98, 102, 110, 114, 116: i += 1
                case 117:
                    i += 1
                    let unit = try hexUnit()
                    if (0xd800...0xdbff).contains(unit) {
                        guard take(92), take(117), (0xdc00...0xdfff).contains(try hexUnit()) else { throw Failure.invalid }
                    } else if (0xdc00...0xdfff).contains(unit) { throw Failure.invalid }
                default: throw Failure.invalid
                }
            case 32...127: break
            case 0xc2...0xf4:
                // UTF-8 canonique, sans substitut UTF-16 ni point au-delà de U+10FFFF.
                let second = current
                guard !(b == 0xe0 && second < 0xa0 || b == 0xed && second >= 0xa0 ||
                        b == 0xf0 && second < 0x90 || b == 0xf4 && second >= 0x90) else { throw Failure.invalid }
                for _ in 0..<(b < 0xe0 ? 1 : b < 0xf0 ? 2 : 3) {
                    guard current & 0xc0 == 0x80 else { throw Failure.invalid }
                    i += 1
                }
            default: throw Failure.invalid
            }
        }
        throw Failure.invalid
    }

    mutating func skip(depth: Int = 0) throws {
        guard depth < 512 else { throw Failure.invalid }
        switch current {
        case 34: _ = try skipString()
        case 123, 91:
            let object = current == 123
            let close: UInt8 = object ? 125 : 93
            i += 1
            space()
            if take(close) { return }
            repeat {
                space()
                if object {
                    _ = try skipString()
                    space()
                    guard take(58) else { throw Failure.invalid }
                    space()
                }
                try skip(depth: depth + 1)
                space()
            } while take(44)
            guard take(close) else { throw Failure.invalid }
        case 116, 102, 110:
            let literal: StaticString = current == 116 ? "true" : current == 102 ? "false" : "null"
            let end = i + literal.utf8CodeUnitCount
            guard end <= bytes.count, Bytes(rebasing: bytes[i..<end]).matches(literal) else { throw Failure.invalid }
            i = end
        default: _ = try number()
        }
    }
}

private struct JournalUsage {
    var input: Int?, output: Int?
    var cached: Int? = 0
    var writes: Int?
    var short: Int? = 0, long: Int? = 0
    var detailed = false

    static func read(_ json: inout JournalJSON, claude: Bool) throws -> Self? {
        var usage = Self(input: claude ? 0 : nil, output: claude ? 0 : nil)
        let found = try json.object { key, value in
            switch key {
            case .input: usage.input = try value.count()
            case .output: usage.output = try value.count()
            case .read where claude, .cached where !claude: usage.cached = try value.count()
            case .writes where claude:
                guard let count = try value.count() else { throw JournalJSON.Failure.invalid }
                usage.writes = count
            case .creation where claude:
                usage.detailed = try value.object { name, count in
                    switch name {
                    case .short: usage.short = try count.count()
                    case .long: usage.long = try count.count()
                    default: try count.skip()
                    }
                }
            default: try value.skip()
            }
        }
        return found ? usage : nil
    }
}

private struct JournalEntry {
    var type: String?, payloadType: String?, model: String?, id: String?
    var date: Date?
    var usage: JournalUsage?

    private init() {}

    init(_ bytes: Bytes, claude: Bool) throws {
        do {
            try parse(bytes, claude: claude)
        } catch JournalJSON.Failure.duplicate {
            // Les clés en double sont ambiguës. Garder la valeur retenue par Foundation sur ce système.
            let object = try JSONSerialization.jsonObject(with: Data(buffer: bytes))
            let normalized = try JSONSerialization.data(withJSONObject: object)
            self = JournalEntry()
            try normalized.withUnsafeBytes { try parse($0.bindMemory(to: UInt8.self), claude: claude) }
        }
    }

    private mutating func parse(_ bytes: Bytes, claude: Bool) throws {
        var json = JournalJSON(bytes: bytes)
        if bytes.count >= 3, bytes[0] == 0xef, bytes[1] == 0xbb, bytes[2] == 0xbf { json.i = 3 } // marque UTF-8
        try json.object { key, value in
            switch key {
            case .type: type = try value.text()
            case .timestamp: date = try value.timestamp()
            case .message where claude, .payload where !claude:
                try value.object { name, field in
                    switch name {
                    case .model: model = try field.text()
                    case .id where claude: id = try field.text()
                    case .usage where claude: usage = try JournalUsage.read(&field, claude: true)
                    case .type where !claude: payloadType = try field.text()
                    case .info where !claude:
                        try field.object { item, info in
                            if item == .total { usage = try JournalUsage.read(&info, claude: false) }
                            else { try info.skip() }
                        }
                    default: try field.skip()
                    }
                }
            default: try value.skip()
            }
        }
        try json.finish()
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
