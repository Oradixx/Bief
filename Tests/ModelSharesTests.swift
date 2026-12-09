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

    static func millis(_ daysAgo: Double) -> Int { Int(now.addingTimeInterval(-daysAgo * 86400).timeIntervalSince1970 * 1000) }

    /// Événements d’un journal Codex : modèle actif (« turn_context ») et cumul de la session (« token_count »).
    static func turn(_ model: String, _ daysAgo: Double) -> String {
        #"{"timestamp":"\#(stamp(daysAgo))","type":"turn_context","payload":{"turn_id":"t","model":"\#(model)"}}"#
    }

    static func count(_ daysAgo: Double, input: Int, cached: Int = 0, output: Int = 0) -> String {
        #"{"timestamp":"\#(stamp(daysAgo))","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"output_tokens":\#(output)},"last_token_usage":{"input_tokens":1}}}}"#
    }

    /// Événements d’une session Vibe : cumul « tokenUsage » avec « updatedAt », et configuration avec le modèle.
    static func vibe(_ daysAgo: Double, input: Int, cached: Int = 0, output: Int = 0) -> String {
        #"{"payload":{"delta":[{"op":"set_envelope","state":{"session":{"title":null,"tokenUsage":{"cachedInputTokens":\#(cached),"inputTokens":\#(input),"outputTokens":\#(output),"totalTokens":\#(input &+ output)},"updatedAt":\#(millis(daysAgo))}}}]},"type":"projection_delta"}"#
    }

    static func vibeConfig(_ model: String) -> String {
        #"{"payload":{"session_api":{"agent_config":{"completion":{"context_window":262144,"model":"\#(model)","type":"mistral"}}}},"type":"projection_delta"}"#
    }

    static func lines(_ items: String...) -> String { items.joined(separator: "\n") + "\n" }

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

        // Codex : un cumul de session par journal, une session reprise recopie les événements de la première.
        try write(".codex/sessions/2030/01/rollout-1.jsonl",
                  lines(turn("gpt-exemple", 0.5), count(0.4, input: 100, cached: 40, output: 5),
                        count(0.3, input: 1000, cached: 400, output: 50)))
        try write(".codex/archived_sessions/rollout-2.jsonl",
                  lines(turn("gpt-exemple", 0.5), count(0.2, input: 100, cached: 40, output: 5),
                        count(0.1, input: 1000, cached: 400, output: 50)))
        let old = lines(turn("gpt-exemple", 21), count(20, input: 1000, cached: 400, output: 50))
        try write(".codex/sessions/2030/01/rollout-vieux.jsonl", old, daysAgo: 20)
        try write(".codex/sessions/2030/01/autre.jsonl", old)

        // Vibe : modèle du journal (non celui de meta.json, écrit à la fin), cumul sur deux fichiers numérotés.
        try write(".vibe/logs/session/unified/s1/journal/000.jsonl",
                  lines(vibeConfig("mistral-medium-3"), #"{"payload":{"delta":[{"state":{"session":{"tokenUsage":null,"updatedAt":1}}}]}}"#,
                        vibe(10, input: 1, output: 1)))
        try write(".vibe/logs/session/unified/s1/journal/001.jsonl", lines(vibe(0.5, input: 500, cached: 100, output: 20)))
        try write(".vibe/logs/session/unified/s1/meta.json", #"{"config":{"active_model":"zai-glm-5-3-flash-vibe-free"}}"#)
        try write(".vibe/logs/session/unified/s2/journal/000.jsonl", lines(vibe(0.5, input: 50)))
        try write(".vibe/logs/session/unified/s2/meta.json", #"{"config":{"active_model":"devstral"}}"#)
        try write(".vibe/logs/session/unified/vide/meta.json", "{}")

        shares = scanner.shares(days: 7, now: now)
        func tokens(_ key: String) -> Int? { shares.list.first { $0.key == key }?.tokens }
        expect(tokens("codex/gpt-exemple") == 1300, "Codex : cumul de chaque session récente")
        expect(tokens("vibe/mistral-medium-latest") == 418, "Vibe : cumul moins ce qui précède la période, modèle du journal")
        expect(tokens("vibe/devstral") == 50, "Vibe : modèle de meta.json à défaut de modèle dans le journal")
        expect(scanner.shares(days: 30, now: now).list.first { $0.key == "codex/gpt-exemple" }?.tokens == 1950,
               "période plus longue")

        let extra = TokenSource(name: "Essai") { since, days in
            [TokenCount(key: "essai/m", tokens: Int(now.timeIntervalSince(since)) / 86400 * 1000 + days, name: "Modèle d’essai"),
             TokenCount(key: "vibe/mistral-medium-latest", tokens: 80)]
        }
        shares = scanner.shares(days: 7, now: now, extra: [extra])
        expect(tokens("essai/m") == 7007, "source ajoutée, avec le début et la durée de la période")
        expect(tokens("vibe/mistral-medium-latest") == 498, "tokens additionnés par clé")
        expect(shares.list.map(\.tokens) == shares.list.map(\.tokens).sorted(by: >), "du plus gros au plus petit")

        // Compteurs absurdes : relevé écarté, sans plantage, et les lignes voisines restent comptées.
        let wild = FileManager.default.temporaryDirectory.appendingPathComponent("bief-journaux-fous-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: wild) }
        let max = #"{"input_tokens":9223372036854775807,"output_tokens":9223372036854775807}"#
        let wildRollout = lines(turn("gpt-fou", 0.5), count(0.4, input: 50),
                                count(0.3, input: 9223372036854775807, output: 9223372036854775807), count(0.2, input: 80))
        try write(".claude/projects/p/s.jsonl", [claude("m1", "claude-opus-5-5", usage: max),
                                                 claude("m2", "claude-opus-5-5", usage: #"{"input_tokens":-5,"output_tokens":7}"#),
                                                 claude("m3", "claude-opus-5-5", usage: #"{"input_tokens":1.5,"output_tokens":7}"#),
                                                 claude("m4", "claude-opus-5-5", usage: #"{"input_tokens":true,"output_tokens":7}"#),
                                                 claude("m5", "claude-opus-5-5", usage: #"{"input_tokens":100,"output_tokens":7}"#)]
                      .joined(separator: "\n") + "\n", in: wild)
        try write(".codex/sessions/2030/01/rollout-fou.jsonl", wildRollout, in: wild)
        try write(".vibe/logs/session/unified/f/journal/000.jsonl",
                  lines(vibe(0.4, input: 20), vibe(0.3, input: 9223372036854775807, output: 9223372036854775807),
                        vibe(0.2, input: 30)), in: wild)
        let wildShares = TokenScanner(home: wild).shares(days: 7, now: now)
        expect(wildShares.list.map(\.tokens) == [107, 80, 30], "valeurs absurdes écartées, lignes saines comptées")
        let huge = TokenSource(name: "Énorme") { _, _ in
            [TokenCount(key: "a/x", tokens: Int.max), TokenCount(key: "a/x", tokens: Int.max), TokenCount(key: "a/y", tokens: 5)]
        }
        let saturated = TokenScanner(home: wild).shares(days: 7, now: now, extra: [huge])
        expect(saturated.list.first?.tokens == Int.max && saturated.total == Int.max, "sommes saturées, sans dépassement")
        expect(ShareFormat.percent(Int.max, of: saturated.total) == "100 %", "part d’un total saturé")
        expect(TokenMath.value(NSNumber(value: 12)) == 12 && TokenMath.value(NSNumber(value: 12.0)) == 12
                   && TokenMath.value(NSNumber(value: -1)) == nil && TokenMath.value(NSNumber(value: UInt64.max)) == nil
                   && TokenMath.value("12") == nil, "entiers bornés seulement")

        // Période : une session commencée avant n’est pas comptée entière, et chaque différence va au modèle actif.
        let periods = FileManager.default.temporaryDirectory.appendingPathComponent("bief-periodes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: periods) }
        let session = [turn("modele-a", 9), count(8, input: 1000), turn("modele-b", 0.5), count(0.2, input: 1010)]
        try write(".codex/sessions/rollout-a.jsonl", lines(session[0], session[1], session[2], session[3]), in: periods)
        try write(".codex/sessions/rollout-change.jsonl",
                  lines(turn("modele-a", 0.9), count(0.8, input: 100), turn("modele-c", 0.7), count(0.6, input: 160)), in: periods)
        let periodScanner = TokenScanner(home: periods)
        func period(_ days: Int) -> [String: Int] {
            Dictionary(uniqueKeysWithValues: periodScanner.shares(days: days, now: now).list.map { ($0.key, $0.tokens) })
        }
        expect(period(1) == ["codex/modele-b": 10, "codex/modele-a": 100, "codex/modele-c": 60],
               "1 jour : 1 000 tokens d’il y a 8 jours exclus, 10 au modèle actif, bascule dans la session")
        expect(period(7) == period(1), "7 jours : l’événement d’il y a 8 jours reste hors période")
        expect(period(30) == ["codex/modele-a": 1100, "codex/modele-b": 10, "codex/modele-c": 60],
               "30 jours : tout, au modèle de chaque événement")

        // Session reprise : le nouveau journal recopie les événements du premier, comptés une seule fois.
        try write(".codex/sessions/rollout-reprise.jsonl",
                  lines(session[0], session[1], session[2], session[3], count(0.1, input: 1500)), in: periods)
        expect(period(30)["codex/modele-b"] == 500 && period(30)["codex/modele-a"] == 1100, "événements recopiés dédoublonnés")

        // Un cumul qui recule repart d’une nouvelle base sans rien compter.
        try write(".codex/sessions/rollout-recul.jsonl",
                  lines(turn("modele-r", 0.95), count(0.85, input: 100), count(0.75, input: 40), count(0.65, input: 70)), in: periods)
        expect(period(1)["codex/modele-r"] == 130, "cumul qui recule : nouvelle base")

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
