// Comptage des tokens sur des journaux factices, dans un dossier temporaire : aucun journal réel n’est lu.

import Foundation
import SQLite3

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

    /// Ajoute du texte à un fichier et le date de l’instant de l’essai (un ajout réel daterait de maintenant).
    static func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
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

    static func checkJournalDecoding() throws {
        let root = home.appendingPathComponent("decodage")
        let time = stamp(0.25)
        let model = "claude-opus-5-5"
        let usage = #"{"output_tokens":2.0,"input_tok\u0065ns":1e1,"cache_creation":{"ephemeral_1h_input_tokens":4,"ephemeral_5m_input_tokens":3}}"#
        let nested = #"[{"usage":{"input_tokens":800},"text":"\uD83C\uDF0D é \"usage\" \\ [}]"},null,false,true,-1.2e+3]"#
        let reordered = #" { "message" : {"content":\#(nested),"usage":\#(usage),"model":"claude-op\u0075s-5-5","id":"a\u0022b"}, "timestamp":"\#(time)", "type":"ass\u0069stant" }"#
        let noUsage = #"{"timestamp":"\#(time)","type":"assistant","message":{"id":"b","model":"\#(model)","content":\#(nested)}}"#
        let good = claude("c", model, usage: #"{"input_tokens":3,"cache_creation_input_tokens":6,"cache_creation":{}}"#)
        let bad = claude("invalid", model, usage: #"{"input_tokens":999}"#)
        var examples = [
            claude(#"a\"b"#, model, usage: #"{"input_tokens":99}"#), reordered, noUsage, good,
            bad.replacingOccurrences(of: "assistant", with: "user").replacingOccurrences(of: #""texte""#, with: nested),
            bad + "x", String(bad.dropLast()), bad.replacingOccurrences(of: "texte", with: #"\x0f"#),
            bad.replacingOccurrences(of: "texte", with: #"\uDC00"#),
            bad.replacingOccurrences(of: #""texte""#, with: #"[1,{} true]"#),
            bad.replacingOccurrences(of: #""texte""#, with: #"{"x":[1,]}"#),
            bad.replacingOccurrences(of: #""texte""#, with: #"{"a":1e+}"#),
            claude("bad-detail", model, usage: #"{"input_tokens":5,"cache_creation":{"ephemeral_1h_input_tokens":false}}"#)
        ]
        for (index, token) in ["false", "true", "-1", "3.14", "1e-1", "01", "1.", "null", #""1""#, "[]", "{}",
                               "1000000000001", "999999999999999999999999999"].enumerated() {
            examples.append(claude("invalid-\(index)", model, usage: #"{"input_tokens":1,"output_tokens":\#(token)}"#))
        }
        try write(".claude/projects/p/claude.jsonl", examples.joined(separator: "\n") + "\n", in: root)
        let turn = #"{"payload":{"content":\#(nested),"model":"gpt-5.\u0035"},"type":"turn_context"}"#
        let event = #"{"payload":{"info":{"total_token_usage":{"output_tokens":2,"input_tokens":1.2e1}},"type":"token_count"},"type":"event_msg","timestamp":"\#(time)"}"#
        let corrupt = count(0.3, input: 100).replacingOccurrences(of: #""cached_input_tokens":0"#, with: #""cached_input_tokens":true"#)
        try write(".codex/sessions/rollout-p.jsonl", lines(turn, corrupt, event, count(0.1, input: 900) + "]"), in: root)
        let scanner = TokenScanner(home: root)
        let shares = scanner.shares(days: 1, now: now)
        expect(shares.list.map(\.tokens) == [28, 14] && shares.list.map(\.key) == ["claude/" + model, "codex/gpt-5.5"],
               "JSON : ordre, chaînes échappées, champs imbriqués, erreurs et compteurs invalides")
        expect(shares.list.first?.cacheWriteTokens == 13 && abs(shares.claudeCost - 139e-6) < 1e-12,
               "création du cache : détail ou total explicite, coût d’après le détail")
        let read = scanner.bytesRead
        expect(scanner.shares(days: 7, now: now).total == 42 && scanner.bytesRead == read, "changement de période sans lecture")

        let repeated = #"{"input_tokens":11,"input_tokens":23}"#
        let reference = try JSONSerialization.jsonObject(with: Data(repeated.utf8)) as! [String: Any]
        let duplicateKeys = root.appendingPathComponent("cles-repetees")
        try write(".claude/projects/p/usage.jsonl", lines(claude("r", model, usage: repeated)), in: duplicateKeys)
        expect(TokenScanner(home: duplicateKeys).shares(days: 1, now: now).total == TokenMath.value(reference["input_tokens"]),
               "clé répétée : même valeur que JSONSerialization")

        // L’ordre de fin des tâches ne doit pas décider du dernier bloc d’un même message.
        let duplicates = root.appendingPathComponent("doublons")
        for index in 1...8 {
            let item = claude("copie", model, usage: #"{"input_tokens":\#(index)}"#)
            try write(".claude/projects/p\(index)/\(index).jsonl", String(repeating: " ", count: index * 1000) + item + "\n",
                      in: duplicates)
        }
        let projects = duplicates.appendingPathComponent(".claude/projects")
        let order = FileManager.default.enumerator(at: projects, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }
        let expected = Int(order.last!.deletingPathExtension().lastPathComponent)!
        for _ in 1...3 {
            expect(TokenScanner(home: duplicates).shares(days: 1, now: now).total == expected,
                   "doublons entre projets fusionnés dans l’ordre des fichiers")
        }

        // Une ligne à la limite sur plusieurs blocs, une trop longue puis une dernière ligne à compléter.
        let path = root.appendingPathComponent("blocs")
        try "abcd\n12345\nok\nfin".write(to: path, atomically: true, encoding: .utf8)
        for chunk in [1, 2, 4, 5, 6, 40] {
            var cursor = Cursor()
            let file = try FileHandle(forReadingFrom: path)
            var seen = [String]()
            let bytes = LineReader.scanLines(of: file, cursor: &cursor, maxLine: 4, chunk: chunk) {
                seen.append(String(decoding: $0, as: UTF8.self))
            }
            try file.close()
            expect(seen == ["abcd", "ok"] && cursor.offset == 14 && !cursor.skipping && bytes == 17,
                   "lecture directe à la limite, blocs de \(chunk)")
        }
    }

    static func checkTimestampsAndRates() {
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for stamp in ["2000-02-29T23:59:59.987654Z", "2024-03-01T00:15:00.1+01:30",
                      "2024-02-29T21:15:00.100-01:30", "1970-01-01T00:00:00.001Z"] {
            let bytes = Array(stamp.utf8)
            let expected = precise.date(from: stamp)
            expect(expected != nil && Values.timestamp(stamp) == expected
                   && bytes.withUnsafeBufferPointer(Values.timestamp) == expected, "date et fuseau : \(stamp)")
        }
        expect(Values.timestamp("1970-01-01T01:00:00+01:00") == Date(timeIntervalSince1970: 0), "origine Unix")
        for invalid in ["1900-02-29T10:00:00Z", "2023-02-29T10:00:00Z", "2024-04-31T12:00:00Z",
                        "2024-12-01T24:00:00Z", "2024-12-01T12:00:00-03:60", "2024-12-01T12:00:00+24:00"] {
            expect(Values.timestamp(invalid) == nil, "date invalide : \(invalid)")
        }
        expect(ApiPrices.rate(for: "claude/CLAUDE-OPUS-5.5-tiered-xhigh-20260101")?.input == 4
               && ApiPrices.rate(for: "anthropic/claude-fable-5.2-none")?.input == 8
               && ApiPrices.rate(for: "codex/GPT-5.5-medium-2026-01-01")?.output == 30, "suffixes de modèle")
        for id in ["claude-opus-5.5-2026010", "claude-opus-5.5-2026-1-01", "claude-opus-5.5-20260101-max",
                   "claude-opus-5.5-tiered", "claude-opus-5.5.0", "claude-opus-5.5-low-high"] {
            expect(ApiPrices.rate(for: "claude/" + id) == nil, "suffixe conservé : \(id)")
        }
    }

    static func main() async throws {
        L10n.override = .fr
        defer { try? FileManager.default.removeItem(at: home) }
        try checkJournalDecoding()
        checkTimestampsAndRates()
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
        expect(shares.unpriced == ["claude/claude-inconnu-9-20270101"], "modèle sans prix signalé")
        let opusCount = shares.list.first
        expect(opusCount?.inputTokens == 1_000_000 && opusCount?.outputTokens == 100_000
               && opusCount?.cacheWriteTokens == 300_000, "détail des tokens Claude")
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
        try write(".vibe/logs/session/unified/s1/meta.json", #"{"config":{"active_model":"modele-de-meta"}}"#)
        try write(".vibe/logs/session/unified/s2/journal/000.jsonl", lines(vibe(0.5, input: 50)))
        try write(".vibe/logs/session/unified/s2/meta.json", #"{"config":{"active_model":"devstral"}}"#)
        try write(".vibe/logs/session/unified/vide/meta.json", "{}")
        try write(".vibe/logs/session/unified/.vibe-meta-01.lock", "")

        shares = scanner.shares(days: 7, now: now)
        func tokens(_ key: String) -> Int? { shares.list.first { $0.key == key }?.tokens }
        expect(shares.sources(with: .unreadable).isEmpty, "fichiers verrous Vibe ignorés sans signaler la source illisible")
        expect(tokens("codex/gpt-exemple") == 1300, "Codex : cumul de chaque session récente")
        expect(tokens("vibe/mistral-medium-latest") == 418, "Vibe : cumul moins ce qui précède la période, modèle du journal")
        expect(tokens("vibe/devstral") == 50, "Vibe : modèle de meta.json à défaut de modèle dans le journal")
        let codexCount = shares.list.first { $0.key == "codex/gpt-exemple" }
        let vibeCount = shares.list.first { $0.key == "vibe/mistral-medium-latest" }
        expect(codexCount?.inputTokens == 1200 && codexCount?.outputTokens == 100, "détail des cumuls Codex")
        expect(vibeCount?.inputTokens == 399 && vibeCount?.outputTokens == 19, "détail des cumuls Vibe sur la période")
        expect(scanner.shares(days: 30, now: now).list.first { $0.key == "codex/gpt-exemple" }?.tokens == 1950,
               "période plus longue")

        let extra = TokenSource(name: "Essai") { since, days in
            TokenSourceReading(counts: [TokenCount(key: "essai/m", tokens: Int(now.timeIntervalSince(since)) / 86400 * 1000 + days, name: "Modèle d’essai"),
             TokenCount(key: "vibe/mistral-medium-latest", tokens: 80)])
        }
        shares = scanner.shares(days: 7, now: now, extra: [extra])
        expect(tokens("essai/m") == 7007, "source ajoutée, avec le début et la durée de la période")
        expect(tokens("vibe/mistral-medium-latest") == 498, "tokens additionnés par clé")
        expect(abs(shares.otherApiCost - (399 * 0.4 + 19 * 2) / 1e6) < 1e-9
               && shares.missingTokenDetails == ["vibe/mistral-medium-latest"],
               "un relevé sans détail laisse le coût des relevés détaillés, au tarif de leur version")
        expect(shares.list.map(\.tokens) == shares.list.map(\.tokens).sorted(by: >), "du plus gros au plus petit")

        let unavailable = TokenSource(name: "Illisible") { _, _ in TokenSourceReading(issues: [.unreadable]) }
        let approximate = TokenSource(name: "Approché") { _, _ in
            TokenSourceReading(counts: [TokenCount(key: "essai/approché", tokens: 16)], issues: [.approximate, .unreadable])
        }
        let absent = TokenSource(name: "Absent") { _, _ in TokenSourceReading() }
        shares = scanner.shares(days: 7, now: now, extra: [unavailable, approximate, absent])
        expect(shares.sources(with: .unreadable) == ["Approché", "Illisible"]
               && shares.sources(with: .approximate) == ["Approché"] && tokens("essai/approché") == 16,
               "sources absente, partielle et approchée distinguées")
        shares = scanner.shares(days: 7, now: now, extra: [extra])

        let unreadableHome = home.appendingPathComponent("sources-illisibles")
        try write(".claude/projects", "fichier à la place du dossier", in: unreadableHome)
        try write(".codex/sessions/p/rollout-essai.jsonl", lines(turn("essai", 0.5), count(0.25, input: 5)), in: unreadableHome)
        let unread = TokenScanner(home: unreadableHome).shares(days: 7, now: now)
        expect(unread.sources(with: .unreadable) == ["Claude Code"] && unread.total == 5,
               "journal illisible signalé, journal sain gardé et source absente ignorée")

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
            TokenSourceReading(counts: [TokenCount(key: "a/x", tokens: Int.max), TokenCount(key: "a/x", tokens: Int.max),
                                        TokenCount(key: "a/y", tokens: 5)])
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

        // Lecture incrémentale : seul ce qui est ajouté est relu, et un fichier remplacé repart du début.
        let growth = FileManager.default.temporaryDirectory.appendingPathComponent("bief-croissance-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: growth) }
        let bulk = (1...300).map { claude("g\($0)", "claude-opus-5-5", usage: #"{"input_tokens":10,"output_tokens":1}"#) }
        let big = lines(turn("gpt-g", 0.5)) + (1...300).map { count(0.4 - Double($0) / 1000, input: $0 * 10) }.joined(separator: "\n") + "\n"
        try write(".claude/projects/g/s.jsonl", bulk.joined(separator: "\n") + "\n", in: growth)
        try write(".codex/sessions/rollout-g.jsonl", big, in: growth)
        let grower = TokenScanner(home: growth)
        _ = grower.shares(days: 7, now: now)
        let firstRead = grower.bytesRead
        expect(firstRead >= bulk.joined().utf8.count + big.utf8.count, "première lecture : tout")
        expect(grower.shares(days: 7, now: now).total == 3300 + 3000, "totaux de la première lecture")
        expect(grower.bytesRead == firstRead, "rien d’ajouté : rien de relu")
        let added = claude("g301", "claude-opus-5-5", usage: #"{"input_tokens":10,"output_tokens":1}"#) + "\n"
        let more = count(0.05, input: 4000) + "\n"
        for (path, text) in [(".claude/projects/g/s.jsonl", added), (".codex/sessions/rollout-g.jsonl", more)] {
            try append(text, to: growth.appendingPathComponent(path))
        }
        let grown = grower.shares(days: 7, now: now)
        expect(grower.bytesRead == firstRead + added.utf8.count + more.utf8.count, "seul l’ajout est relu")
        expect(grown.total == 3300 + 11 + 4000, "ajout compté : 11 tokens Claude, 1 000 de plus pour Codex")

        // Fichier remplacé par un autre, plus long : l’ancien offset ne s’applique plus.
        try write(".claude/projects/g/s.jsonl",
                  (1...400).map { claude("n\($0)", "claude-sonnet-5-5", usage: #"{"input_tokens":7}"#) }.joined(separator: "\n") + "\n",
                  in: growth)
        let replaced = grower.shares(days: 7, now: now)
        expect(replaced.list.first { $0.key == "claude/claude-sonnet-5-5" }?.tokens == 2800, "fichier remplacé relu du début")

        // Fichiers disparus ou trop anciens : plus de suivi.
        let tracked = grower.trackedJournals
        try FileManager.default.removeItem(at: growth.appendingPathComponent(".codex/sessions/rollout-g.jsonl"))
        try write(".claude/projects/g/s.jsonl", "", daysAgo: 60, in: growth)
        _ = grower.shares(days: 7, now: now)
        expect(tracked == 2 && grower.trackedJournals == 0, "journaux disparus ou anciens oubliés")

        // Ligne géante : ignorée en entier, y compris son reste arrivé plus tard, sans garder tout en mémoire.
        let giantHome = FileManager.default.temporaryDirectory.appendingPathComponent("bief-geant-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: giantHome) }
        let giant = claude("geant", "claude-opus-5-5", usage: #"{"input_tokens":1000}"#)
            .replacingOccurrences(of: "texte", with: String(repeating: "x", count: 100_000))
        let giantScanner = TokenScanner(home: giantHome, maxLine: 4096)
        let tiny = #"{"input_tokens":5}"#
        try write(".claude/projects/p/s.jsonl", claude("a1", "claude-opus-5-5", usage: tiny) + "\n"
                  + String(giant.prefix(60_000)), in: giantHome)  // ligne géante encore inachevée
        expect(giantScanner.shares(days: 7, now: now).total == 5, "ligne géante inachevée : ignorée")
        try append(String(giant.dropFirst(60_000)) + "\n" + claude("a2", "claude-opus-5-5", usage: tiny) + "\n",
                   to: giantHome.appendingPathComponent(".claude/projects/p/s.jsonl"))
        let afterGiant = giantScanner.shares(days: 7, now: now)
        expect(afterGiant.total == 10 && afterGiant.list.count == 1, "ligne géante terminée ignorée, la suivante comptée")

        // Le lecteur de lignes : mêmes lignes quelle que soit la taille des blocs, dernière ligne incomplète laissée.
        let reader = giantHome.appendingPathComponent("lecteur.txt")
        try "un\n\ndeux\ntrois sans fin".write(to: reader, atomically: true, encoding: .utf8)
        for chunk in [1, 2, 3, 5, 100] {
            let handle = try FileHandle(forReadingFrom: reader)
            var cursor = Cursor()
            var got: [String] = []
            LineReader.lines(of: handle, cursor: &cursor, chunk: chunk) { got.append(String(decoding: $0, as: UTF8.self)) }
            try handle.close()
            expect(got == ["un", "deux"] && cursor.offset == 9, "lignes lues par blocs de \(chunk)")
        }

        func name(_ key: String) -> String { ShareFormat.name(TokenCount(key: key, tokens: 1)) }
        expect(name("claude/claude-opus-5-5") == "Opus 5.5", "nom Claude")
        expect(name("claude/claude-haiku-5-5-20270101") == "Haiku 5.5", "date de version retirée")
        expect(name("codex/gpt-exemple") == "gpt-exemple", "nom Codex")
        expect(ShareFormat.name(shares.list.first { $0.key == "essai/m" }!) == "Modèle d’essai", "nom fourni")
        expect(Values.tokens(18_200_000) == "18,2 M" && Values.tokens(417_900) == "417 k", "tokens abrégés")
        expect(ShareFormat.percent(1, of: 1000) == "< 1 %" && ShareFormat.percent(0, of: 0) == "0 %", "parts")
        expect(ShareFormat.apportionedPercentages([1, 1, 1]) == [34, 33, 33], "plus fort reste, ordre stable")
        expect(ShareFormat.apportionedPercentages([15, 15, 70]) == [15, 15, 70], "parts entières")
        expect(ShareFormat.apportionedPercentages([1, 1, 4]).reduce(0, +) == 100
               && ShareFormat.apportionedPercentages([Int.max, Int.max, 1]) == [50, 50, 0],
               "100 % après arrondi, y compris au-delà du total saturé")
        expect(ShareFormat.dollars(0) == "0 $" && ShareFormat.dollars(3.5) == "3,50 $", "dollars")

        // OpenCode SQLite sur 24 h / 7 j glissantes, exclusion des forks et des lectures de cache.
        let dbDir = FileManager.default.temporaryDirectory.appendingPathComponent("bief-opencode-db-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dbDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dbDir) }
        let missingDB = dbDir.appendingPathComponent("absent.db")
        let missingReading = OpenCodeProvider.rollingTokens(since: now.addingTimeInterval(-86400), days: 1,
                                                            database: missingDB, fallback: { nil })
        expect(missingReading.counts.isEmpty && missingReading.issues.isEmpty, "base OpenCode absente : sans anomalie")

        let dbURL = dbDir.appendingPathComponent("opencode.db")
        var db: OpaquePointer?
        expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK, "création base SQLite temporaire")
        let ms = { (hoursAgo: Double) -> Int64 in
            Int64(now.addingTimeInterval(-hoursAgo * 3600).timeIntervalSince1970 * 1000)
        }
        let sql = """
        CREATE TABLE session_v2 (id TEXT PRIMARY KEY, time_created INTEGER NOT NULL, fork_session_id TEXT);
        CREATE TABLE session_message (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, time_created INTEGER NOT NULL, type TEXT NOT NULL, data TEXT NOT NULL);
        INSERT INTO session_v2 (id, time_created, fork_session_id) VALUES ('s1', \(ms(100)), NULL);
        INSERT INTO session_v2 (id, time_created, fork_session_id) VALUES ('s2', \(ms(5)), 's1');
        INSERT INTO session_message VALUES ('m1', 's1', \(ms(10)), 'assistant', '{"model":{"providerID":"alpha","id":"m-un"},"tokens":{"input":100,"output":50,"reasoning":25,"cache":{"read":9000,"write":25}}}');
        INSERT INTO session_message VALUES ('m2', 's1', \(ms(30)), 'assistant', '{"model":{"providerID":"alpha","id":"m-deux"},"tokens":{"input":400,"output":100,"reasoning":0,"cache":{"read":0,"write":0}}}');
        INSERT INTO session_message VALUES ('m3', 's2', \(ms(10)), 'assistant', '{"model":{"providerID":"alpha","id":"m-un"},"tokens":{"input":9999,"output":0,"reasoning":0,"cache":{"read":0,"write":0}}}');
        INSERT INTO session_message VALUES ('m4', 's2', \(ms(2)), 'assistant', '{"model":{"providerID":"alpha","id":"m-un"},"tokens":{"input":80,"output":20,"reasoning":0,"cache":{"read":0,"write":0}}}');
        INSERT INTO session_message VALUES ('m5', 's1', \(ms(1)), 'user', '{"model":{"providerID":"alpha","id":"m-un"},"tokens":{"input":777}}');
        """
        expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "insertion données OpenCode")
        sqlite3_close(db)

        let dayReading = OpenCodeProvider.rollingTokens(since: now.addingTimeInterval(-86400), days: 1,
                                                        database: dbURL, fallback: { nil })
        expect(dayReading.counts.count == 1 && dayReading.counts.first?.key == "alpha/m-un"
                && dayReading.counts.first?.tokens == 300 && dayReading.counts.first?.inputTokens == 180
                && dayReading.counts.first?.outputTokens == 70 && dayReading.counts.first?.reasoningTokens == 25
                && dayReading.counts.first?.cacheWriteTokens == 25
                && dayReading.issues.isEmpty,
               "OpenCode 24 h glissantes : fork copié et lecture de cache exclus")
        let weekReading = OpenCodeProvider.rollingTokens(since: now.addingTimeInterval(-7 * 86400), days: 7,
                                                         database: dbURL, fallback: { nil })
        let weekMap = Dictionary(uniqueKeysWithValues: weekReading.counts.map { ($0.key, $0.tokens) })
        expect(weekMap == ["alpha/m-un": 300, "alpha/m-deux": 500], "OpenCode 7 jours : messages de la semaine comptés")

        // Schéma non reconnu : repli approché.
        let badSchema = dbDir.appendingPathComponent("bad.db")
        var badDB: OpaquePointer?
        sqlite3_open(badSchema.path, &badDB)
        sqlite3_exec(badDB, "CREATE TABLE other (x INTEGER);", nil, nil, nil)
        sqlite3_close(badDB)
        let fallbackReading = OpenCodeProvider.rollingTokens(since: now.addingTimeInterval(-86400), days: 1, database: badSchema) {
            ["alpha/repli": OpenCodeProvider.Usage(requests: 1, input: 42)]
        }
        expect(fallbackReading.counts.first?.tokens == 42 && fallbackReading.counts.first?.inputTokens == 42
               && fallbackReading.counts.first?.outputTokens == 0 && fallbackReading.issues == [.approximate],
               "OpenCode : repli approché sur schéma inconnu")

        // Antigravity SQLite + protobuf sur fenêtre glissante, exclusion du cache et nettoyage du nom de modèle.
        let agyMissing = AntigravityShares.rollingTokens(
            since: now.addingTimeInterval(-86400), days: 1,
            directories: [dbDir.appendingPathComponent("agy-absent")]
        )
        expect(agyMissing.counts.isEmpty && agyMissing.issues.isEmpty, "dossier Antigravity absent : sans anomalie")
        expect(AntigravityShares.cleanModelName("Gemini 4 Hydrogen (High)") == "Gemini 4 Hydrogen", "nettoyage suffixe effort")

        func pbVarint(_ value: UInt64) -> [UInt8] {
            var v = value
            var out: [UInt8] = []
            repeat {
                var byte = UInt8(v & 0x7f)
                v >>= 7
                if v != 0 { byte |= 0x80 }
                out.append(byte)
            } while v != 0
            return out
        }
        func pbBytes(_ field: Int, _ payload: [UInt8]) -> [UInt8] {
            pbVarint(UInt64((field << 3) | 2)) + pbVarint(UInt64(payload.count)) + payload
        }
        func pbInt(_ field: Int, _ value: UInt64) -> [UInt8] {
            pbVarint(UInt64((field << 3) | 0)) + pbVarint(value)
        }
        func insertBlob(_ database: OpaquePointer?, _ sql: String, idx: Int, blob: [UInt8]) {
            var stmt: OpaquePointer?
            expect(sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, "préparation blob")
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(idx))
            _ = blob.withUnsafeBytes { ptr in
                sqlite3_bind_blob(stmt, 2, ptr.baseAddress, Int32(blob.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            expect(sqlite3_step(stmt) == SQLITE_DONE, "insertion blob")
        }

        let agyDir = dbDir.appendingPathComponent("agy-conv")
        try FileManager.default.createDirectory(at: agyDir, withIntermediateDirectories: true)
        let agyDBURL = agyDir.appendingPathComponent("conv-1.db")
        var agyDB: OpaquePointer?
        expect(sqlite3_open(agyDBURL.path, &agyDB) == SQLITE_OK, "création base Antigravity")
        expect(sqlite3_exec(agyDB, "CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB); CREATE TABLE steps (idx INTEGER PRIMARY KEY, metadata BLOB);", nil, nil, nil) == SQLITE_OK,
               "schéma Antigravity")
        insertBlob(agyDB, "INSERT INTO gen_metadata VALUES (?, ?);", idx: 0,
                   blob: pbBytes(1, pbInt(3, 1525) + pbBytes(21, Array("Gemini 4 Hydrogen (High)".utf8))))
        insertBlob(agyDB, "INSERT INTO gen_metadata VALUES (?, ?);", idx: 1,
                   blob: pbBytes(1, pbBytes(4, pbInt(1, 1526)) + pbBytes(21, Array("Gemini 4 Hydrogen (Low)".utf8))))
        insertBlob(agyDB, "INSERT INTO gen_metadata VALUES (?, ?);", idx: 2,
                   blob: pbBytes(1, pbInt(3, 1318) + pbBytes(19, Array("gemini-3.8-flash-n".utf8))))

        let secAgo = { (hours: Double) -> UInt64 in
            UInt64(now.addingTimeInterval(-hours * 3600).timeIntervalSince1970)
        }
        insertBlob(agyDB, "INSERT INTO steps VALUES (?, ?);", idx: 0,
                   blob: pbBytes(1, pbInt(1, secAgo(3)))
                       + pbBytes(9, pbInt(1, 1525) + pbInt(2, 100) + pbInt(3, 50) + pbInt(5, 9000)))
        insertBlob(agyDB, "INSERT INTO steps VALUES (?, ?);", idx: 1,
                   blob: pbBytes(1, pbInt(1, secAgo(2)))
                       + pbBytes(9, pbInt(1, 1526) + pbInt(2, 30) + pbInt(3, 20)))
        insertBlob(agyDB, "INSERT INTO steps VALUES (?, ?);", idx: 2,
                   blob: pbBytes(1, pbInt(1, secAgo(48)))
                       + pbBytes(9, pbInt(1, 1318) + pbInt(2, 400) + pbInt(3, 100)))
        sqlite3_close(agyDB)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: agyDBURL.path)

        let agyDay = AntigravityShares.rollingTokens(since: now.addingTimeInterval(-86400), days: 1, directories: [agyDir])
        expect(agyDay.counts.count == 1
                && agyDay.counts.first?.key == "antigravity/gemini-4-hydrogen"
                && agyDay.counts.first?.name == "Gemini 4 Hydrogen"
                && agyDay.counts.first?.tokens == 200
                && agyDay.counts.first?.inputTokens == 130 && agyDay.counts.first?.outputTokens == 70
                && agyDay.issues.isEmpty,
               "Antigravity 24 h glissantes : agrégation sans suffixe, cache exclu")
        let agyWeek = AntigravityShares.rollingTokens(since: now.addingTimeInterval(-7 * 86400), days: 7, directories: [agyDir])
        let agyWeekMap = Dictionary(uniqueKeysWithValues: agyWeek.counts.map { ($0.key, $0.tokens) })
        expect(agyWeekMap == ["antigravity/gemini-4-hydrogen": 200, "antigravity/gemini-3.8-flash-n": 500],
               "Antigravity 7 jours : étapes de la semaine comptées")

        // Base WAL verrouillée en mode exclusif : repli sur instantané (.db + -wal sans -shm) sans marquer illisible.
        var lockedDB: OpaquePointer?
        expect(sqlite3_open(agyDBURL.path, &lockedDB) == SQLITE_OK, "réouverture base Antigravity")
        defer { sqlite3_close(lockedDB) }
        expect(sqlite3_exec(lockedDB, "PRAGMA journal_mode=WAL; PRAGMA locking_mode=EXCLUSIVE; BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK,
               "verrou exclusif WAL")
        insertBlob(lockedDB, "INSERT INTO steps VALUES (?, ?);", idx: 3,
                   blob: pbBytes(1, pbInt(1, secAgo(1)))
                       + pbBytes(9, pbInt(1, 1525) + pbInt(2, 60) + pbInt(3, 40)))
        expect(sqlite3_exec(lockedDB, "COMMIT;", nil, nil, nil) == SQLITE_OK, "validation WAL verrouillée")
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: agyDBURL.path)
        let agyLocked = AntigravityShares.rollingTokens(since: now.addingTimeInterval(-86400), days: 1, directories: [agyDir])
        expect(agyLocked.issues.isEmpty && agyLocked.counts.count == 1 && agyLocked.counts.first?.tokens == 300,
               "Antigravity WAL verrouillé : relu via instantané sans anomalie")

        let pricedHome = home.appendingPathComponent("tarifs")
        try write(".claude/projects/p/s.jsonl", lines(claude("p", "claude-opus-5-5", usage: opus)), in: pricedHome)
        try write(".codex/sessions/rollout-p.jsonl",
                  lines(turn("gpt-5.3-codex", 0.5), count(0.4, input: 1_200_000, cached: 200_000, output: 1_000_000)),
                  in: pricedHome)
        try write(".vibe/logs/session/unified/p/journal/000.jsonl",
                  lines(vibeConfig("mistral-medium-3-5"), vibe(0.4, input: 1_000_000, output: 1_000_000)), in: pricedHome)
        let publicModels = TokenSource(name: "Modèles publics") { _, _ in
            TokenSourceReading(counts: [
                TokenCount(key: "antigravity/gemini-4-hydrogen", tokens: 2_000_000, inputTokens: 1_000_000, outputTokens: 1_000_000),
                TokenCount(key: "openai/gpt-4.1-mini-2025-04-14", tokens: 2_000_000, inputTokens: 1_000_000, outputTokens: 1_000_000),
                TokenCount(key: "opencode/gpt-5.3-codex-free", tokens: 10, inputTokens: 10, outputTokens: 0),
                TokenCount(key: "codex/gpt-5.3-codex-inconnu", tokens: 10, inputTokens: 10, outputTokens: 0),
                TokenCount(key: "local/gpt-4.1", tokens: 10, inputTokens: 10, outputTokens: 0),
            ])
        }
        let legacy = TokenCount(key: "essai/m", tokens: 42)
        expect(legacy.inputTokens == nil && legacy.outputTokens == nil && legacy.cacheWriteTokens == nil,
               "les extensions peuvent fournir uniquement un total")
        let pricedScanner = TokenScanner(home: pricedHome)
        let priced = pricedScanner.shares(days: 7, now: now, extra: [publicModels])
        expect(abs(priced.apiCost - (8 + 15.75 + 9 + 9 + 2)) < 1e-9, "coût API Claude, Codex, Vibe, Antigravity et OpenCode")
        expect(priced.unpriced == ["codex/gpt-5.3-codex-inconnu", "local/gpt-4.1", "opencode/gpt-5.3-codex-free"],
               "tarif absent pour les variantes inconnues, locales et gratuites")
        expect(abs(pricedScanner.shares(days: 30, now: now, extra: [publicModels], claudeOnly: true).apiCost - 8) < 1e-9,
               "rafraîchissement mensuel ciblé sur Claude")
        await MainActor.run {
            expect(SharesCard.showsCost(priced, shared: false) && !SharesCard.showsCost(priced, shared: true),
                   "estimation partielle visible en privé seulement")
            expect(SharesCard.costText(priced) == "≈ 44 $ au prix public de l’API"
                   && SharesCard.costHelp(priced).contains("local/gpt-4.1"), "estimation et exclusions en français")
            L10n.override = .en
            expect(SharesCard.costText(priced) == "≈ $44 at public API prices"
                   && SharesCard.costHelp(priced).contains("Excluded for lack of known public pricing"), "estimation et exclusions en anglais")
            L10n.override = .fr
        }

        // Pas de doublon quand une extension fournit déjà OpenCode ou Antigravity.
        await MainActor.run { checkEffectiveTokenSources() }

        print(failures == 0 ? "ModelShares : tous les tests passent" : "ModelShares : \(failures) échec(s)")
        exit(failures == 0 ? 0 : 1)
    }

    @MainActor
    static func checkEffectiveTokenSources() {
        expect(SharesModel.effectiveTokenSources.map(\.name) == ["Antigravity", "OpenCode"],
               "sources Antigravity et OpenCode intégrées par défaut")
        ExtensionSlots.tokenSources = [TokenSource(name: "OpenCode") { _, _ in TokenSourceReading() }]
        expect(SharesModel.effectiveTokenSources.map(\.name) == ["Antigravity", "OpenCode"],
               "OpenCode non dupliqué si fourni par une extension")
        ExtensionSlots.tokenSources = [TokenSource(name: "Antigravity") { _, _ in TokenSourceReading() }]
        expect(SharesModel.effectiveTokenSources.map(\.name) == ["OpenCode", "Antigravity"],
               "Antigravity non dupliqué si fourni par une extension")
        ExtensionSlots.tokenSources = []
    }
}
