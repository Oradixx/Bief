// Tests du moteur sur de faux clients écrits dans un dossier temporaire : aucun compte réel n'est interrogé.
//
//   swiftc -swift-version 6 -target arm64-apple-macos13.0 -parse-as-library Sources/{Providers,ProviderRegistry}.swift \
//     Tests/ProvidersTests.swift -o /tmp/providers-tests && /tmp/providers-tests

import Foundation

@main
struct ProvidersTests {
    nonisolated(unsafe) static var failures = 0
    nonisolated(unsafe) static var checks = 0
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent("providers-\(UUID().uuidString)")

    static func check(_ condition: Bool, _ label: String) {
        checks += 1
        if !condition {
            failures += 1
            print("ÉCHEC : \(label)")
        }
    }

    static func client(_ name: String, _ script: String) -> URL {
        let directory = root.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try! ("#!/bin/sh\n" + script + "\n").write(to: url, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    static func reading(_ result: ProbeResult) -> Reading? {
        if case .available(let reading) = result { return reading }
        return nil
    }

    static func failed(_ result: ProbeResult) -> Bool {
        if case .failed = result { return true }
        return false
    }

    /// Faux serveur JSON : répond à chaque ligne reçue selon le motif qu'elle contient.
    static func server(_ answers: [(String, String)]) -> String {
        "while IFS= read -r line; do\ncase \"$line\" in\n"
            + answers.map { "*'\($0.0)'*) printf '%s\\n' '\($0.1)' ;;" }.joined(separator: "\n")
            + "\nesac\ndone"
    }

    static func main() {
        L10n.override = .fr
        defer {
            try? FileManager.default.removeItem(at: root)
            print("\(checks - failures)/\(checks) vérifications réussies")
            if failures > 0 { exit(1) }
        }
        contract()
        claude()
        codex()
        copilot()
        kiro()
        antigravity()
        mistral()
        opencode()
        customProviders()
        processes()
    }

    static func contract() {
        for provider in Provider.allCases {
            check(provider.loginCommand.first == provider.executableName, "connexion \(provider.id)")
            check(provider.installURL?.scheme == "https", "adresse \(provider.id)")
        }
        let tool = client("claude", "exit 0")
        check(Provider.claude.executable(customPath: tool.path) == tool, "chemin choisi")
        check(Provider.claude.executable(customPath: "/nulle/part") == nil, "chemin choisi invalide : pas de repli")
        check(failed(Provider.claude.probe(at: URL(fileURLWithPath: "/nulle/part"))), "client absent")
    }

    static func claude() {
        func fake(status: String, token: String = "oauth", usage: String) -> URL {
            client("claude", "if [ \"$1\" = auth ]; then printf '%s' '\(status)'; exit 0; fi\n" + server([
                ("\"initialize\"", #"{"type":"control_response","response":{"request_id":"init","response":{"account":{"tokenSource":""# + token + #""}}}}"#),
                ("get_usage", #"{"type":"control_response","response":{"request_id":"usage","response":"# + usage + "}}"),
            ]))
        }
        let connected = #"{"loggedIn":true,"subscriptionType":"pro"}"#
        let usage = #"{"rate_limits_available":true,"rate_limits":{"five_hour":null,"seven_day":{"utilization":42.5,"resets_at":"2030-01-07T10:00:00.123456+00:00"},"model_scoped":[{"display_name":"Exemple","utilization":7}]}}"#
        let value = reading(Provider.claude.probe(at: fake(status: connected, usage: usage), timeout: 10))
        check(value?.plan == "Pro", "forfait Claude")
        check(value?.limits.map(\.used) == [0, 42.5, 7], "fenêtres Claude")
        check(value?.limits.map(\.period) == ["5 h", "sem.", "sem."], "libellés de barre · fenêtres Claude")
        check(value?.limits.map(\.weekly) == [false, true, true], "semaine Claude")
        check(value?.limits[1].reset != nil, "date Claude avec fraction")
        check(value?.limits.map(\.window) == [.duration(18_000), .duration(604_800), .duration(604_800)], "durées Claude")
        check(Provider.claude.probe(at: client("claude", #"printf '{"loggedIn":false}'; exit 1"#), timeout: 10) == .signedOut,
              "Claude déconnecté")
        let key = fake(status: #"{"loggedIn":true}"#, usage: #"{"rate_limits_available":false,"rate_limits":null}"#)
        check(reading(Provider.claude.probe(at: key, timeout: 10)) == Reading(plan: nil, limits: []), "Claude sans quota")
        let down = fake(status: connected, usage: #"{"rate_limits_available":true,"rate_limits":null}"#)
        check(failed(Provider.claude.probe(at: down, timeout: 10)), "Claude : quota indisponible n'est pas une déconnexion")
        let old = fake(status: "texte", token: "none", usage: #"{"rate_limits_available":false}"#)
        check(Provider.claude.probe(at: old, timeout: 10) == .signedOut, "Claude ancien sans compte")
        check(failed(Provider.claude.probe(at: client("claude", "exit 1"), timeout: 5)), "Claude en panne")
    }

    static func codex() {
        func fake(account: String, limits: String) -> URL {
            client("codex", server([
                ("\"initialize\"", #"{"id":1,"result":{}}"#),
                // Une notification et une requête du serveur portant le même numéro doivent être ignorées.
                ("account\\/read", #"{"method":"avis","params":{}}"# + "' '" + #"{"id":2,"method":"demande"}"# + "' '" + #"{"id":2,"result":"# + account + "}"),
                ("rateLimits\\/read", limits),
            ]))
        }
        let chatgpt = #"{"requiresOpenaiAuth":true,"account":{"type":"chatgpt","planType":"plus","email":null}}"#
        let limits = #"{"id":3,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1900000000},"secondary":{"usedPercent":130,"windowDurationMins":10080}},"rateLimitsByLimitId":{"codex":{},"autre":{"limitName":"Autre","primary":{"usedPercent":3,"windowDurationMins":43200}}}}}"#
        let value = reading(Provider.codex.probe(at: fake(account: chatgpt, limits: limits), timeout: 10))
        check(value?.plan == "Plus", "forfait Codex")
        check(value?.limits.map(\.title) == ["5 heures", "Semaine", "Autre · 30 jours"], "titres Codex")
        check(value?.limits.map(\.period) == ["5 h", "sem.", "30 j"], "libellés de barre · titres Codex")
        check(value?.limits.map(\.used) == [12, 100, 3], "pourcentages Codex bornés")
        check(value?.limits.map(\.weekly) == [false, true, false], "semaine Codex")
        check(value?.limits.map(\.window) == [.duration(18_000), .duration(604_800), .duration(2_592_000)], "durées Codex")
        // Solde de crédits : un compteur sans pourcentage, absent s'il est illimité ou illisible.
        func credits(_ json: String) -> Quota? {
            let body = #"{"id":3,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":12,"windowDurationMins":300},"credits":"# + json + "}}}"
            return reading(Provider.codex.probe(at: fake(account: chatgpt, limits: body), timeout: 10))?.limits.first { $0.id == "credits" }
        }
        let balance = credits(#"{"hasCredits":true,"unlimited":false,"balance":"1180.0000000000"}"#)
        check(balance?.used == nil && balance?.title == "Crédits" && balance?.value?.hasSuffix(" restants") == true
                && balance?.value?.filter(\.isNumber) == "1180", "solde de crédits Codex")
        check(credits(#"{"unlimited":false,"balance":5.6}"#)?.value?.hasPrefix("6 ") == true, "solde numérique arrondi")
        check(credits(#"{"unlimited":true,"balance":"0"}"#) == nil, "crédits illimités : pas de solde")
        check(credits(#"{"unlimited":false,"balance":"inf"}"#) == nil && credits(#"{"unlimited":false,"balance":"?"}"#) == nil
                && credits(#"{"unlimited":false}"#) == nil && credits("null") == nil, "solde illisible ignoré")
        check(value?.limits.contains { $0.id == "credits" } == false, "pas de solde sans crédits")
        let out = fake(account: #"{"requiresOpenaiAuth":true,"account":null}"#, limits: limits)
        check(Provider.codex.probe(at: out, timeout: 10) == .signedOut, "Codex déconnecté")
        let error = fake(account: chatgpt, limits: #"{"id":3,"error":{"code":-32603,"message":"network"}}"#)
        check(failed(Provider.codex.probe(at: error, timeout: 10)), "Codex : erreur réseau")
        let empty = fake(account: chatgpt, limits: #"{"id":3,"result":{"rateLimits":{}}}"#)
        check(reading(Provider.codex.probe(at: empty, timeout: 10)) == Reading(plan: "Plus", limits: []), "Codex sans fenêtre")
        let key = fake(account: #"{"requiresOpenaiAuth":true,"account":{"type":"apiKey"}}"#, limits: limits)
        check(reading(Provider.codex.probe(at: key, timeout: 10))?.plan == "Clé API", "Codex avec clé d'API")
    }

    static func copilot() {
        let body = #"{"copilot_plan":"individual","quota_reset_date":"2030-02-01","quota_snapshots":{"chat":{"unlimited":true},"premium_interactions":{"unlimited":false,"entitlement":300,"quota_remaining":225}}}"#
        let value = reading(Provider.copilot.probe(at: client("gh", "printf '%s' '\(body)'"), timeout: 10))
        check(value?.plan == "Individual" && value?.limits.map(\.used) == [25], "Copilot")
        check(value?.limits.map(\.period) == ["mois"], "libellés de barre · Copilot")
        check(value?.limits.first?.detail == "225 / 300 crédits restants", "crédits restants Copilot")
        check(value?.limits.first?.reset != nil, "date Copilot")
        check(value?.limits.first?.window == .month, "mois Copilot")
        check(value?.limits.first?.timeZone == nil, "date Copilot sans heure : fuseau du Mac")
        let utcBody = #"{"copilot_plan":"individual","quota_reset_date_utc":"2030-02-01T00:00:00.000Z","quota_snapshots":{"premium_interactions":{"unlimited":false,"entitlement":300,"quota_remaining":225}}}"#
        let utcValue = reading(Provider.copilot.probe(at: client("gh", "printf '%s' '\(utcBody)'"), timeout: 10))
        check(utcValue?.limits.first?.timeZone == TimeZone(identifier: "UTC"), "mois Copilot compté en UTC")
        check(Provider.copilot.probe(at: client("gh", "echo 'please run: gh auth login' >&2; exit 4"), timeout: 10) == .signedOut,
              "Copilot déconnecté")
        check(failed(Provider.copilot.probe(at: client("gh", "echo 'error connecting' >&2; exit 1"), timeout: 10)),
              "Copilot hors ligne")
        check(failed(Provider.copilot.probe(at: client("gh", "echo '{}'"), timeout: 10)), "Copilot format inconnu")
        let free = reading(Provider.copilot.probe(at: client("gh", #"echo '{"access_type_sku":"free_limited_copilot"}'"#), timeout: 10))
        check(free == Reading(plan: "Free", limits: []), "Copilot forfait sans quota reconnu")
    }

    static func kiro() {
        func fake(version: String = "3.8.0", account: String = #"{"accountType":"BuilderId"}"#,
                  help: String = "Usage: kiro-cli chat [OPTIONS]", expectedChat: String = "chat --no-interactive --trust-tools= /usage",
                  usage: String) -> URL {
            client("kiro-cli", """
            case "$1" in
            --version) echo 'kiro-cli \(version)' ;;
            whoami) echo '\(account)' ;;
            chat)
                if [ "$2" = '--help' ]; then printf '%s\n' '\(help)'; exit 0; fi
                [ "$*" = '\(expectedChat)' ] || exit 9
                printf '%b' '\(usage)' ;;
            esac
            """)
        }
        let usage = #"\033[1mEstimated Usage | resets on 2030-02-01 | KIRO FREE\033[0m\nessai: 25/100 credits used, expires in 3 days\nCredits (5.00 of 50 covered in plan), 10.0%\n"#
        let value = reading(Provider.kiro.probe(at: fake(usage: usage), timeout: 10))
        check(value?.plan == "Kiro Free" && value?.limits.map(\.used) == [25, 10], "Kiro")
        check(value?.limits.map(\.period) == [nil, "mois"], "libellés de barre · Kiro")
        check(value?.limits.map(\.detail) == ["75 / 100 crédits restants", "45 / 50 crédits restants"], "crédits restants Kiro")
        check(value?.limits.last?.reset != nil, "date Kiro")
        check(value?.limits.map(\.window) == [nil, .month], "bonus Kiro sans fenêtre, crédits au mois")
        check(value?.limits.map(\.id) == ["bonus.essai", "plan"], "identifiants Kiro stables")
        check(value?.limits.map(\.expiresIn) == [3, nil], "expiration du bonus Kiro")
        let v2 = reading(Provider.kiro.probe(
            at: fake(version: "3.14.0", help: "  --v2  Use the V2 agent engine\n  --v3  Next gen",
                     expectedChat: "chat --v2 --no-interactive --trust-tools= /usage", usage: usage),
            timeout: 10))
        check(v2?.plan == "Kiro Free" && v2?.limits.map(\.used) == [25, 10], "Kiro force --v2 si proposé")
        check(failed(Provider.kiro.probe(
            at: fake(version: "3.13.0", help: "  --v3  Next gen", usage: usage),
            timeout: 10)), "Kiro refuse V3 sans --v2")
        check(failed(Provider.kiro.probe(
            at: fake(version: "4.0.0", help: "Usage: kiro-cli chat [OPTIONS]", usage: usage),
            timeout: 10)), "Kiro >= 3.14 refuse sans --v2 même si --v3 est masqué")
        check(Provider.kiro.probe(at: fake(account: #"{"account":null}"#, usage: ""), timeout: 10) == .signedOut,
              "Kiro déconnecté")
        check(failed(Provider.kiro.probe(at: fake(version: "3.3.9", usage: usage), timeout: 10)), "Kiro trop ancien")
        check(failed(Provider.kiro.probe(at: fake(usage: "autre chose"), timeout: 10)), "Kiro format inconnu")
    }

    static func antigravity() {
        func fake(version: String = "1.5.25", usage: String) -> URL {
            client("agy", "case \"$1\" in\n--version) echo \(version) ;;\nusage) \(usage) ;;\n*) exit 9 ;;\nesac")
        }
        let usage = #"printf 'Gemini Models\tWeekly Remaining\t80 %%\t2030-01-07T00:00:00Z\nClaude and GPT models\tFive Hour Remaining\t55%%\n'"#
        let value = reading(Provider.antigravity.probe(at: fake(usage: usage), timeout: 10))
        check(value?.limits.map(\.used) == [20, 45], "Antigravity")
        check(value?.limits.map(\.title) == ["Gemini · semaine", "Claude et GPT · 5 heures"], "titres Antigravity")
        check(value?.limits.map(\.period) == ["sem.", "5 h"], "libellés de barre · titres Antigravity")
        check(value?.limits.map(\.weekly) == [true, false], "semaine Antigravity")
        check(value?.limits.map(\.window) == [.duration(604_800), .duration(18_000)], "durées Antigravity")
        let ordered = reading(Provider.antigravity.probe(at: fake(usage: #"printf 'Gemini Models\tWeekly Remaining\t80 %%\t2030-01-07T00:00:00Z\nGemini Models\tFive Hour Remaining\t90 %%\nClaude and GPT models\tWeekly Remaining\t70 %%\nClaude and GPT models\tFive Hour Remaining\t55%%\n'"#), timeout: 10))
        check(ordered?.limits.map(\.id) == ["gemini.5-heures", "gemini.semaine", "claude-et-gpt.5-heures", "claude-et-gpt.semaine"],
              "Antigravity : 5 heures avant semaine dans chaque groupe")
        let out = fake(usage: "echo 'Error: Please sign in to view account usage.' >&2; exit 1")
        check(Provider.antigravity.probe(at: out, timeout: 10) == .signedOut, "Antigravity déconnecté")
        check(failed(Provider.antigravity.probe(at: fake(usage: "exit 1"), timeout: 10)), "Antigravity en panne")
        let proxy = fake(usage: "echo 'Error: 407 Proxy Authentication Required; not signed in to proxy (optional)' >&2; exit 1")
        check(failed(Provider.antigravity.probe(at: proxy, timeout: 10)), "Antigravity : un proxy n'est pas une déconnexion")
        check(failed(Provider.antigravity.probe(at: fake(version: "1.5.21", usage: usage), timeout: 10)),
              "Antigravity trop ancien : aucune commande ambiguë")
    }

    static func mistral() {
        func fake(open: String, account: String) -> URL {
            let vibe = client("vibe", "exit 9")
            let source = client("vibe-app-server", server([
                // Sans ce point d'entrée, Vibe ne lit pas la connexion par navigateur : le faux serveur ne répond pas.
                ("\"entrypoint\":\"programmatic\"", #"{"id":1,"result":{}}"#),
                ("session\\/start", open),
                ("account\\/read", #"{"id":3,"result":{"account":"# + account + "}}"),
            ]))
            try! FileManager.default.moveItem(at: source, to: vibe.deletingLastPathComponent().appendingPathComponent("vibe-app-server"))
            return vibe
        }
        let open = #"{"id":2,"result":{"state":{"session":{"id":"s"}}}}"#
        let ready = #"{"status":"ready","plan":{"name":"INDIVIDUAL","title":"Pro"},"budget":{"usagePercentage":33,"resetAt":"2030-02-01T00:00:00Z"}}"#
        let value = reading(Provider.mistral.probe(at: fake(open: open, account: ready), timeout: 10))
        check(value?.plan == "Pro" && value?.limits.map(\.used) == [33], "Vibe")
        check(value?.limits.map(\.period) == ["mois"], "libellés de barre · Vibe")
        check(value?.limits.first?.window == .month, "mois Vibe")
        check(value?.limits.first?.timeZone == TimeZone(identifier: "UTC"), "mois Vibe compté en UTC")
        let refused = #"{"id":2,"error":{"code":"unauthorized","message":"clé absente"}}"#
        check(Provider.mistral.probe(at: fake(open: refused, account: ready), timeout: 10) == .signedOut, "Vibe sans clé")
        check(Provider.mistral.probe(at: fake(open: open, account: #"{"status":"missing_key"}"#), timeout: 10) == .signedOut,
              "Vibe clé manquante")
        check(failed(Provider.mistral.probe(at: fake(open: open, account: #"{"status":"unavailable"}"#), timeout: 10)),
              "Vibe indisponible")
        check(failed(Provider.mistral.probe(at: client("vibe", "exit 0"), timeout: 5)), "serveur Vibe absent")
    }

    static func opencode() {
        let json = """
        {"models":[
          {"model":{"providerID":"alpha","id":"modele-a-free"},"steps":4,"tokens":{"input":1000,"output":200,"reasoning":50,"cache":{"read":9000,"write":100}}},
          {"model":{"providerID":"alpha","id":"modele-a-free"},"steps":2,"tokens":{"input":500,"output":50,"reasoning":0,"cache":{"read":100,"write":0}}},
          {"model":{"providerID":"beta","id":"modele-b"},"steps":1,"tokens":{"input":400,"output":100,"reasoning":0,"cache":{"read":0,"write":0}}},
          {"model":{"providerID":"gamma","id":"modele-c"},"steps":1,"tokens":{"input":300,"output":0,"reasoning":0,"cache":{"read":0,"write":0}}},
          {"model":{"providerID":"delta","id":"modele-d"},"steps":1,"tokens":{"input":200,"output":0,"reasoning":0,"cache":{"read":0,"write":0}}},
          {"model":{"providerID":"epsilon","id":"modele-e"},"steps":3,"tokens":{"input":100,"output":0,"reasoning":0,"cache":{"read":0,"write":0}}}
        ]}
        """
        let parsed = OpenCodeProvider.parseStats(Data(json.utf8))
        check(parsed?["alpha/modele-a-free"]?.requests == 6
                && parsed?["alpha/modele-a-free"]?.tokens == 1900,
              "OpenCode : variantes fusionnées et lectures de cache exclues")
        let reading = OpenCodeProvider.reading(today: ["alpha/modele-a-free": parsed!["alpha/modele-a-free"]!], week: parsed!)
        check(reading.limits.count == 5
                && reading.limits[0].id == "alpha/modele-a-free"
                && reading.limits[0].title == "modele-a · 7 jours"
                && reading.limits[0].value == "6 requêtes"
                && reading.limits[4].id == "others"
                && reading.limits[4].value == "3 requêtes",
              "OpenCode : 4 premiers modèles + Autres")
        let empty = OpenCodeProvider.reading(today: [:], week: [:])
        check(empty.limits.count == 1 && empty.limits[0].value == "0 requête", "OpenCode : semaine vide")
    }

    static func customProviders() {
        let valid = """
        {"plan":"Perso","observedAt":"2030-01-01T10:00:00Z","source":"Mon fichier","limits":[
          {"id":"five_hour","title":"5 heures","used":120,"reset":"2030-01-01T15:00:00Z","window":"5h"},
          {"id":"week","title":"Semaine","used":25,"window":"week"},
          {"id":"req","title":"Requêtes","value":"14 requêtes","detail":"4 k tokens"}
        ]}
        """
        if case .available(let reading) = CustomProviderParser.parse(Data(valid.utf8)) {
            check(reading.plan == "Perso" && reading.source == "Mon fichier" && reading.observedAt != nil
                    && reading.limits.map(\.used) == [100, 25, nil]
                    && reading.limits.map(\.period) == ["5 h", "sem.", nil]
                    && reading.limits[1].weekly == true,
                  "CustomProviderParser : limites, bornage et compteur")
        } else {
            check(false, "CustomProviderParser : JSON valide")
        }
        check(CustomProviderParser.parse(Data(#"{"signedOut":true}"#.utf8)) == .signedOut,
              "CustomProviderParser : signedOut")
        check(failed(CustomProviderParser.parse(Data("pas json".utf8))), "CustomProviderParser : JSON invalide")
        check(failed(CustomProviderParser.parse(Data(#"{"plan":"Pro"}"#.utf8))), "CustomProviderParser : limits manquant")
        check(failed(CustomProviderParser.parse(Data(#"{"limits":[{"id":"a","title":"A"}]}"#.utf8))),
              "CustomProviderParser : sans used ni value")
        check(failed(CustomProviderParser.parse(Data(#"{"limits":[{"id":"a","title":"A","used":1},{"id":"a","title":"B","used":2}]}"#.utf8))),
              "CustomProviderParser : identifiant dupliqué")

        let jsonFile = root.appendingPathComponent("custom-quota.json")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try! valid.write(to: jsonFile, atomically: true, encoding: .utf8)
        let jsonConfig = CustomProviderConfig(id: "custom.json", name: "JSON", kind: .jsonFile, path: jsonFile.path)
        check(CustomProviderParser.locate(jsonConfig) == jsonFile, "CustomProviderParser : locate JSON")
        check(reading(CustomProviderParser.probe(jsonConfig, at: jsonFile))?.limits.count == 3,
              "CustomProviderParser : probe JSON")

        let script = client("custom-script.sh", "printf '%s' '\(valid.replacingOccurrences(of: "\n", with: ""))'")
        let scriptConfig = CustomProviderConfig(id: "custom.script", name: "Script", kind: .script, path: script.path)
        check(CustomProviderParser.locate(scriptConfig) == script, "CustomProviderParser : locate script")
        check(reading(CustomProviderParser.probe(scriptConfig, at: script))?.plan == "Perso",
              "CustomProviderParser : probe script")
        let failing = client("fail.sh", "echo 'erreur script' >&2; exit 2")
        check(failed(CustomProviderParser.probe(scriptConfig, at: failing)),
              "CustomProviderParser : script en erreur")
    }

    static func processes() {
        func timed(_ tool: URL, _ provider: Provider, timeout: TimeInterval) -> (ProbeResult, TimeInterval) {
            let start = Date()
            let result = provider.probe(at: tool, timeout: timeout)
            return (result, Date().timeIntervalSince(start))
        }
        func alive(_ file: URL) -> Bool {
            for _ in 0..<40 {
                if let text = try? String(contentsOf: file, encoding: .utf8) {
                    let pids = text.split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
                    if !pids.isEmpty && !pids.contains(where: { kill($0, 0) == 0 }) { return false }
                }
                usleep(50_000)
            }
            return true
        }
        // Client et descendant qui ignorent SIGTERM.
        for provider in [Provider.copilot, .codex, .claude] {
            let pids = root.appendingPathComponent("pids-\(provider.id)")
            let stubborn = client(provider.executableName,
                                  "trap '' TERM\nsleep 60 &\necho $$ $! > '\(pids.path)'\nwhile :; do sleep 1; done")
            let (result, duration) = timed(stubborn, provider, timeout: 1.5)
            check(failed(result), "\(provider.id) : silence = échec")
            check(duration < 6, "\(provider.id) : délai respecté (\(duration) s)")
            check(!alive(pids), "\(provider.id) : aucun processus survivant")
        }
        // Un descendant garde les tuyaux ouverts après la fin du client.
        let pids = root.appendingPathComponent("pids-orphan")
        let orphan = client("gh", "sleep 60 &\necho $! > '\(pids.path)'\necho '{\"copilot_plan\":\"pro\"}'")
        let (result, duration) = timed(orphan, .copilot, timeout: 8)
        check(reading(result)?.plan == "Pro" && duration < 3, "tuyaux hérités (\(duration) s)")
        check(!alive(pids), "descendant terminé")

        let (flood, floodTime) = timed(client("gh", "exec yes"), .copilot, timeout: 10)
        check(failed(flood) && floodTime < 5, "sortie bornée")
        let (stderrFlood, _) = timed(client("codex", "exec yes >&2"), .codex, timeout: 10)
        check(failed(stderrFlood), "erreurs bornées")
        // Client parti avant la première écriture : pas de SIGPIPE.
        for _ in 0..<20 { check(failed(Provider.codex.probe(at: client("codex", "exit 0"), timeout: 5)), "client parti") }
        // Relevés simultanés.
        let tool = client("gh", #"echo '{"copilot_plan":"pro"}'"#)
        let lock = NSLock()
        nonisolated(unsafe) var successes = 0
        DispatchQueue.concurrentPerform(iterations: 24) { _ in
            if case .available = Provider.copilot.probe(at: tool, timeout: 10) {
                lock.lock()
                successes += 1
                lock.unlock()
            }
        }
        check(successes == 24, "relevés simultanés (\(successes)/24)")
        // Environnement : aucun secret hérité.
        setenv("GH_TOKEN", "ne-doit-pas-passer", 1)
        let env = client("gh", #"if [ -z "$GH_TOKEN" ]; then echo '{"copilot_plan":"pro"}'; else exit 4; fi"#)
        check(reading(Provider.copilot.probe(at: env, timeout: 10)) != nil, "environnement filtré")

        // CommandRunner
        let runnerTool = client("echo-tool", "printf '%s' \"ok:$1\"")
        check(CommandRunner.findExecutable("inexistant", customPath: "/nulle/part") == nil, "CommandRunner : introuvable")
        check(CommandRunner.findExecutable("echo-tool", customPath: runnerTool.path) == runnerTool, "CommandRunner : chemin")
        let ran = CommandRunner.run(runnerTool, arguments: ["arg"], timeout: 5)
        check(ran?.status == 0 && ran?.out == "ok:arg", "CommandRunner : sortie")
        let slowRunner = client("slow-tool", "sleep 5")
        check(CommandRunner.run(slowRunner, arguments: [], timeout: 0.4) == nil, "CommandRunner : timeout")
    }
}
