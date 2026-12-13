// Support public d’OpenCode : statistiques locales (`opencode stats --standalone --json --models`) et comptage
// SQLite en lecture seule sur fenêtre glissante (1, 7 ou 30 jours) pour la répartition des modèles.

import Foundation
import SQLite3

enum OpenCodeProvider {
    struct Usage: Equatable, Sendable {
        var requests = 0, input = 0, output = 0, reasoning = 0, cacheRead = 0, cacheWrite = 0
        var tokens: Int { TokenMath.sum([input, output, reasoning, cacheWrite]) }

        static func + (a: Usage, b: Usage) -> Usage {
            Usage(requests: TokenMath.add(a.requests, b.requests),
                  input: TokenMath.add(a.input, b.input),
                  output: TokenMath.add(a.output, b.output),
                  reasoning: TokenMath.add(a.reasoning, b.reasoning),
                  cacheRead: TokenMath.add(a.cacheRead, b.cacheRead),
                  cacheWrite: TokenMath.add(a.cacheWrite, b.cacheWrite))
        }
    }

    static let definition = ProviderDefinition(
        id: "opencode",
        name: "OpenCode",
        logo: .svg("opencode"),
        refreshInterval: 900,
        installURL: URL(string: "https://opencode.ai/"),
        unavailableText: { L10n.tr("OpenCode introuvable", en: "OpenCode not found") },
        locate: { CommandRunner.findExecutable("opencode") },
        probe: { probe($0) }
    )

    static func parseStats(_ data: Data) -> [String: Usage]? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let models = object["models"] as? [[String: Any]] else { return nil }
        func count(_ value: Any?) -> Int {
            TokenMath.value(value) ?? 0
        }
        var result: [String: Usage] = [:]
        for model in models {
            let identity = model["model"] as? [String: Any] ?? [:]
            let tokens = model["tokens"] as? [String: Any] ?? [:]
            let providerID = identity["providerID"] as? String ?? "?"
            let modelID = identity["id"] as? String ?? "?"
            let key = "\(providerID)/\(modelID)"
            let cache = tokens["cache"] as? [String: Any]
            let usage = Usage(
                requests: count(model["steps"]),
                input: count(tokens["input"]),
                output: count(tokens["output"]),
                reasoning: count(tokens["reasoning"]),
                cacheRead: count(cache?["read"]),
                cacheWrite: count(cache?["write"])
            )
            result[key] = (result[key] ?? Usage()) + usage
        }
        return result
    }

    static func usage(binary: URL, period: [String]) -> [String: Usage]? {
        guard let output = CommandRunner.run(binary, arguments: ["stats", "--standalone", "--json", "--models"] + period,
                                             timeout: 15),
              output.status == 0 else { return nil }
        return parseStats(Data(output.out.utf8))
    }

    private static func requestsText(_ count: Int) -> String {
        L10n.tr("\(count) requête\(count > 1 ? "s" : "")", en: "\(count) request\(count > 1 ? "s" : "")")
    }

    private static func shortModelName(_ key: String) -> String {
        let raw = key.split(separator: "/", maxSplits: 1).last.map(String.init) ?? key
        return raw.replacingOccurrences(of: "-free", with: "")
    }

    static func reading(today: [String: Usage], week: [String: Usage]) -> Reading {
        let active = week.filter { $0.value.tokens > 0 || $0.value.requests > 0 }
            .sorted { a, b in
                if a.value.tokens != b.value.tokens { return a.value.tokens > b.value.tokens }
                if a.value.requests != b.value.requests { return a.value.requests > b.value.requests }
                return a.key < b.key
            }
        guard !active.isEmpty else {
            return Reading(plan: nil,
                           limits: [Quota.counter(id: "week", title: L10n.tr("7 jours", en: "7 days"),
                                                  value: L10n.tr("0 requête", en: "0 requests"), detail: "0 tokens")],
                           source: L10n.tr("Client OpenCode", en: "OpenCode client"))
        }
        let top = active.prefix(4)
        var limits: [Quota] = top.map { key, w in
            let d = today[key] ?? Usage()
            return Quota.counter(
                id: key,
                title: shortModelName(key) + L10n.tr(" · 7 jours", en: " · 7 days"),
                value: requestsText(w.requests),
                detail: L10n.tr("\(Values.tokens(w.tokens)) tokens · aujourd’hui : \(requestsText(d.requests)), \(Values.tokens(d.tokens)) tokens",
                                en: "\(Values.tokens(w.tokens)) tokens · today: \(requestsText(d.requests)), \(Values.tokens(d.tokens)) tokens")
            )
        }
        let rest = active.dropFirst(4)
        if !rest.isEmpty {
            let wSum = rest.map(\.value).reduce(Usage(), +)
            let dSum = rest.map { today[$0.key] ?? Usage() }.reduce(Usage(), +)
            limits.append(Quota.counter(
                id: "others",
                title: L10n.tr("Autres (\(rest.count)) · 7 jours", en: "Others (\(rest.count)) · 7 days"),
                value: requestsText(wSum.requests),
                detail: L10n.tr("\(Values.tokens(wSum.tokens)) tokens · aujourd’hui : \(requestsText(dSum.requests)), \(Values.tokens(dSum.tokens)) tokens",
                                en: "\(Values.tokens(wSum.tokens)) tokens · today: \(requestsText(dSum.requests)), \(Values.tokens(dSum.tokens)) tokens")
            ))
        }
        return Reading(plan: nil, limits: limits, source: L10n.tr("Client OpenCode", en: "OpenCode client"))
    }

    static func probe(_ binary: URL) -> ProbeResult {
        guard let today = usage(binary: binary, period: ["--days", "0"]),
              let week = usage(binary: binary, period: ["--days", "7"]) else {
            return .failed(L10n.tr("OpenCode n’a pas répondu (opencode stats).", en: "OpenCode did not respond (opencode stats)."))
        }
        return .available(reading(today: today, week: week))
    }

    // MARK: - Répartition des modèles (SQLite)

    static func databaseURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        let dataHome: URL
        if let xdg = environment["XDG_DATA_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), !xdg.isEmpty {
            dataHome = URL(fileURLWithPath: (xdg as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            dataHome = home.appendingPathComponent(".local/share", isDirectory: true)
        }
        return dataHome.appendingPathComponent("opencode/opencode.db")
    }

    private enum DatabaseReading {
        case absent, unsupported, unreadable, counts([String: Usage])
    }

    /// Messages assistant dans la fenêtre glissante, sans l’historique recopié dans un fork ; lectures de cache exclues.
    private static let tokenQuery = """
        SELECT json_extract(m.data, '$.model.providerID'), json_extract(m.data, '$.model.id'),
               m.data -> '$.tokens.input', m.data -> '$.tokens.output',
               m.data -> '$.tokens.reasoning', m.data -> '$.tokens.cache.write'
        FROM session_message AS m
        JOIN session_v2 AS s ON s.id = m.session_id
        WHERE m.time_created >= ?1 AND m.time_created < ?2 AND m.type = 'assistant'
          AND (s.fork_session_id IS NULL OR m.time_created >= s.time_created)
        """

    private static func tokens(in file: URL, since: Date, until: Date) -> DatabaseReading {
        do { _ = try FileManager.default.attributesOfItem(atPath: file.path) } catch {
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain,
               [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) { return .absent }
            return .unreadable
        }
        var database: OpaquePointer?
        let opened = sqlite3_open_v2(file.path, &database, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(database) }
        guard opened == SQLITE_OK else { return .unreadable }
        sqlite3_busy_timeout(database, 250)
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(database, tokenQuery, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard prepared == SQLITE_OK else { return prepared == SQLITE_ERROR ? .unsupported : .unreadable }
        sqlite3_bind_int64(statement, 1, Int64(ceil(since.timeIntervalSince1970 * 1000)))
        sqlite3_bind_int64(statement, 2, Int64(ceil(until.timeIntervalSince1970 * 1000)))
        func text(_ column: Int32) -> String? { sqlite3_column_text(statement, column).map { String(cString: $0) } }

        func count(_ column: Int32) -> Int {
            let value = text(column).flatMap(Int.init) ?? 0
            return (0...TokenMath.limit).contains(value) ? value : 0
        }

        var counts: [String: Usage] = [:]
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return .counts(counts)
            case SQLITE_ROW:
                let usage = Usage(input: count(2), output: count(3), reasoning: count(4), cacheWrite: count(5))
                guard usage.tokens > 0 else { continue }
                guard let provider = text(0), !provider.isEmpty, let model = text(1), !model.isEmpty else {
                    return .unsupported
                }
                let key = provider + "/" + model
                counts[key] = (counts[key] ?? Usage()) + usage
            default: return .unreadable
            }
        }
    }

    static func rollingTokens(
        since: Date,
        days: Int,
        database: URL,
        fallback: () -> [String: Usage]?
    ) -> TokenSourceReading {
        let until = since.addingTimeInterval(Double(days) * 86400)
        var totals: [String: Usage] = [:]
        var issues = Set<TokenSourceIssue>()
        switch tokens(in: database, since: since, until: until) {
        case .counts(let counts):
            totals = counts
        case .absent:
            return TokenSourceReading()
        case .unreadable:
            issues.insert(.unreadable)
        case .unsupported:
            if let usage = fallback() {
                totals = usage
                issues.insert(.approximate)
            } else {
                issues.insert(.unreadable)
            }
        }
        let counts = totals.filter { $0.value.tokens > 0 }.map { key, usage in
            TokenCount(key: key, tokens: usage.tokens, inputTokens: usage.input,
                       outputTokens: usage.output, cacheWriteTokens: usage.cacheWrite, reasoningTokens: usage.reasoning)
        }
        return TokenSourceReading(counts: counts, issues: issues)
    }

    static let tokenSource = TokenSource(name: "OpenCode") { since, days in
        rollingTokens(since: since, days: days, database: databaseURL()) {
            guard let binary = CommandRunner.findExecutable("opencode") else { return nil }
            return usage(binary: binary, period: ["--days", "\(days)"])
        }
    }
}
