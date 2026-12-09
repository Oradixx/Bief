// Comptage des tokens sur des journaux factices, dans un dossier temporaire : aucun journal réel n’est lu.

import Foundation

@main
enum ModelSharesTests {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ name: String, line: UInt = #line) {
        if !condition {
            failures += 1
            print("ÉCHEC ligne \(line) : \(name)")
        }
    }

    static let home = FileManager.default.temporaryDirectory.appendingPathComponent("bief-journaux-\(UUID().uuidString)")
    static let now = Date(timeIntervalSince1970: 1_900_000_000)

    static func stamp(_ daysAgo: Double) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: now.addingTimeInterval(-daysAgo * 86400))
    }

    static func claude(_ id: String, _ model: String, daysAgo: Double = 0.1, usage: String) -> String {
        #"{"type":"assistant","timestamp":"\#(stamp(daysAgo))","message":{"id":"\#(id)","model":"\#(model)","content":"texte","usage":\#(usage)}}"#
    }

    /// Écrit un fichier daté de `daysAgo` jours avant l’instant de l’essai.
    static func write(_ path: String, _ text: String, daysAgo: Double = 0, in home: URL = home) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-daysAgo * 86400)],
                                              ofItemAtPath: url.path)
    }

    static func main() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let scanner = TokenScanner(home: home)
        expect(scanner.shares(days: 7, now: now).list.isEmpty, "Mac sans journaux")

        let opus = #"{"input_tokens":1000000,"output_tokens":100000,"cache_read_input_tokens":1000000,"cache_creation_input_tokens":300000,"cache_creation":{"ephemeral_5m_input_tokens":200000,"ephemeral_1h_input_tokens":100000}}"#
        let small = #"{"input_tokens":10,"output_tokens":5}"#
        let first = [claude("a", "claude-opus-5-5", usage: opus),
                     claude("a", "claude-opus-5-5", usage: opus),  // même message sur un second bloc
                     claude("b", "claude-inconnu-9-20270101", daysAgo: 3, usage: small),
                     claude("c", "claude-opus-5-5", daysAgo: 40, usage: opus),
                     claude("d", "autre-modele", usage: small),
                     #"{"type":"user","message":{"usage":{"input_tokens":999}}}"#].joined(separator: "\n") + "\n"
        let partial = claude("e", "claude-haiku-5-5", usage: small)
        try write(".claude/projects/projet/session.jsonl", first + String(partial.prefix(40)))
        try write(".claude/projects/projet/reprise.jsonl", claude("a", "claude-opus-5-5", usage: opus) + "\n")

        var shares = scanner.shares(days: 7, now: now)
        expect(shares.list.map(\.key) == ["claude/claude-opus-5-5", "claude/claude-inconnu-9-20270101"], "modèles Claude")
        expect(shares.list.map(\.tokens) == [1_400_000, 15], "message dédoublonné, lectures de cache exclues")
        expect(abs(shares.claudeCost - 8) < 1e-9, "coût au prix de l’API")
        expect(shares.unpriced == ["claude-inconnu-9-20270101"], "modèle sans prix signalé")
        expect(scanner.shares(days: 1, now: now).list.map(\.key) == ["claude/claude-opus-5-5"], "période d’un jour")

        // La ligne incomplète est relue une fois terminée ; le reste ne l’est pas.
        try write(".claude/projects/projet/session.jsonl", first + partial + "\n")
        shares = scanner.shares(days: 7, now: now)
        expect(shares.list.contains { $0.key == "claude/claude-haiku-5-5" && $0.tokens == 15 }, "ligne terminée")
        expect(shares.total == 1_400_030, "aucun double compte au second passage")

        let rollout = [#"{"model":"gpt-exemple","note":"{\"model\":\"cité dans le texte\"}"}"#,
                       #"{"total_token_usage":{"input_tokens":100,"cached_input_tokens":40,"output_tokens":5}}"#,
                       #"{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":400,"output_tokens":50}}"#]
            .joined(separator: "\n")
        try write(".codex/sessions/2030/01/rollout-1.jsonl", rollout)
        try write(".codex/archived_sessions/rollout-2.jsonl", rollout)
        try write(".codex/sessions/2030/01/rollout-vieux.jsonl", rollout, daysAgo: 20)
        try write(".codex/sessions/2030/01/autre.jsonl", rollout)

        let usage = #"{"tokenUsage":{"inputTokens":500,"cachedInputTokens":100,"outputTokens":20}}"#
        try write(".vibe/logs/session/unified/s1/journal/000.jsonl", #"{"tokenUsage":{"inputTokens":1,"outputTokens":1}}"#)
        try write(".vibe/logs/session/unified/s1/journal/001.jsonl", usage)
        try write(".vibe/logs/session/unified/s1/meta.json", #"{"config":{"active_model":"mistral-medium-3"}}"#)
        try write(".vibe/logs/session/unified/vide/meta.json", "{}")

        shares = scanner.shares(days: 7, now: now)
        func tokens(_ key: String) -> Int? { shares.list.first { $0.key == key }?.tokens }
        expect(tokens("codex/gpt-exemple") == 1300, "Codex : cumul de chaque session récente")
        expect(tokens("vibe/mistral-medium-latest") == 420, "Vibe : dernier cumul, modèle de meta.json")
        expect(scanner.shares(days: 30, now: now).list.first { $0.key == "codex/gpt-exemple" }?.tokens == 1950,
               "période plus longue")

        let extra = TokenSource(name: "Essai") { since, days in
            [TokenCount(key: "essai/m", tokens: Int(now.timeIntervalSince(since)) / 86400 * 1000 + days, name: "Modèle d’essai"),
             TokenCount(key: "vibe/mistral-medium-latest", tokens: 80)]
        }
        shares = scanner.shares(days: 7, now: now, extra: [extra])
        expect(tokens("essai/m") == 7007, "source ajoutée, avec le début et la durée de la période")
        expect(tokens("vibe/mistral-medium-latest") == 500, "tokens additionnés par clé")
        expect(shares.list.map(\.tokens) == shares.list.map(\.tokens).sorted(by: >), "du plus gros au plus petit")

        // Compteurs absurdes : relevé écarté, sans plantage, et les lignes voisines restent comptées.
        let wild = FileManager.default.temporaryDirectory.appendingPathComponent("bief-journaux-fous-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: wild) }
        let max = #"{"input_tokens":9223372036854775807,"output_tokens":9223372036854775807}"#
        let wildRollout = [#"{"model":"gpt-fou"}"#,
                           #"{"total_token_usage":{"input_tokens":9223372036854775807,"cached_input_tokens":0,"output_tokens":9223372036854775807}}"#]
            .joined(separator: "\n")
        try write(".claude/projects/p/s.jsonl", [claude("m1", "claude-opus-5-5", usage: max),
                                                 claude("m2", "claude-opus-5-5", usage: #"{"input_tokens":-5,"output_tokens":7}"#),
                                                 claude("m3", "claude-opus-5-5", usage: #"{"input_tokens":1.5,"output_tokens":7}"#),
                                                 claude("m4", "claude-opus-5-5", usage: #"{"input_tokens":true,"output_tokens":7}"#),
                                                 claude("m5", "claude-opus-5-5", usage: #"{"input_tokens":100,"output_tokens":7}"#)]
                      .joined(separator: "\n") + "\n", in: wild)
        try write(".codex/sessions/2030/01/rollout-fou.jsonl", wildRollout, in: wild)
        try write(".vibe/logs/session/unified/f/journal/000.jsonl",
                  #"{"tokenUsage":{"inputTokens":9223372036854775807,"cachedInputTokens":0,"outputTokens":9223372036854775807}}"#,
                  in: wild)
        let wildShares = TokenScanner(home: wild).shares(days: 7, now: now)
        expect(wildShares.list.map(\.tokens) == [107], "valeurs absurdes écartées, ligne saine comptée")
        let huge = TokenSource(name: "Énorme") { _, _ in
            [TokenCount(key: "a/x", tokens: Int.max), TokenCount(key: "a/x", tokens: Int.max), TokenCount(key: "a/y", tokens: 5)]
        }
        let saturated = TokenScanner(home: wild).shares(days: 7, now: now, extra: [huge])
        expect(saturated.list.first?.tokens == Int.max && saturated.total == Int.max, "sommes saturées, sans dépassement")
        expect(ShareFormat.percent(Int.max, of: saturated.total) == "100 %", "part d’un total saturé")
        expect(TokenMath.value(NSNumber(value: 12)) == 12 && TokenMath.value(NSNumber(value: 12.0)) == 12
                   && TokenMath.value(NSNumber(value: -1)) == nil && TokenMath.value(NSNumber(value: UInt64.max)) == nil
                   && TokenMath.value("12") == nil, "entiers bornés seulement")

        func name(_ key: String) -> String { ShareFormat.name(TokenCount(key: key, tokens: 1)) }
        expect(name("claude/claude-opus-5-5") == "Opus 5.5", "nom Claude")
        expect(name("claude/claude-haiku-5-5-20270101") == "Haiku 5.5", "date de version retirée")
        expect(name("codex/gpt-exemple") == "gpt-exemple", "nom Codex")
        expect(ShareFormat.name(shares.list.first { $0.key == "essai/m" }!) == "Modèle d’essai", "nom fourni")
        expect(ShareFormat.tokens(18_200_000) == "18,2 M" && ShareFormat.tokens(417_900) == "417 k", "tokens abrégés")
        expect(ShareFormat.percent(1, of: 1000) == "< 1 %" && ShareFormat.percent(0, of: 0) == "0 %", "parts")
        expect(ShareFormat.dollars(0) == "0 $" && ShareFormat.dollars(3.5) == "3,50 $", "dollars")

        print(failures == 0 ? "ModelShares : tous les tests passent" : "ModelShares : \(failures) échec(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
