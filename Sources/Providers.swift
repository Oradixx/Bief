// Lecture des quotas par les clients officiels de chaque fournisseur.
//
// Règles : le client s'authentifie lui-même (aucun jeton lu), aucune commande ne lance de génération, et un échec
// passager n'est jamais présenté comme une déconnexion : `signedOut` demande une réponse explicite du client.

import Foundation

// MARK: - Contrat

struct Quota: Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    /// Pourcentage, de 0 à 100 ; `nil` : compteur sans plafond, ignoré par la jauge, les prévisions et l’historique.
    let used: Double?
    let reset: Date?
    let weekly: Bool
    /// Durée de la fenêtre, pour le rythme et les prévisions ; `nil` : inconnue (7 jours si `weekly`).
    var window: QuotaWindow? = nil
    /// Libellé de période dans la barre.
    var period: String? = nil
    /// Texte montré à la place du pourcentage (« 127 requêtes », « 4,20 $ restants »). Avec `used`, la barre reste.
    var value: String? = nil
    /// Ligne de détail sous la limite.
    var detail: String? = nil
    /// Jours restants au moment du relevé, pour des crédits qui expirent.
    var expiresIn: Int? = nil
    /// Échéance absolue de ces crédits, déduite de `expiresIn` à la date du relevé (`Reading.dated(at:)`).
    var expires: Date? = nil
    /// Fuseau dans lequel le fournisseur compte ses mois (UTC pour une date donnée en UTC) ; `nil` : celui du Mac.
    var timeZone: TimeZone? = nil
}

extension Quota {
    /// Consommation sans plafond : tokens, dépense, requêtes…
    static func counter(id: String, title: String, value: String, detail: String? = nil, reset: Date? = nil) -> Quota {
        Quota(id: id, title: title, used: nil, reset: reset, weekly: false, value: value, detail: detail)
    }
}

// Certains fournisseurs envoient des libellés de fenêtre libres. Les interpréter à la lecture.
func quotaPeriod(in label: String) -> String? {
    for part in label.lowercased().components(separatedBy: " · ") {
        let words = part.split(separator: " ")
        switch part {
        case "semaine", "week": return L10n.tr("sem.", en: "wk")
        case "mois", "month": return L10n.tr("mois", en: "month")
        case "jour", "day": return L10n.tr("jour", en: "day")
        default:
            guard words.count == 2, Int(words[0]) != nil else { continue }
            switch words[1] {
            case "heure", "heures", "hour", "hours": return words[0] + " h"
            case "jours", "days": return words[0] + L10n.tr(" j", en: " d")
            case "min": return words[0] + " min"
            default: continue
            }
        }
    }
    return nil
}

enum QuotaWindow: Equatable, Sendable {
    case duration(TimeInterval)
    case month  // mois calendaire qui finit au renouvellement
}

struct Reading: Equatable, Sendable {
    let plan: String?
    let limits: [Quota]
    /// Date à laquelle les valeurs ont été mesurées, quand la source la connaît et qu’elle diffère de l’instant de la
    /// lecture (un fichier écrit plus tôt par un autre outil). `nil` : le relevé date de sa lecture. Une date future est
    /// ramenée à l’instant présent.
    var observedAt: Date? = nil
    var source: String? = nil

    /// « Expire dans N jours » est relatif au relevé : il devient une échéance absolue (moins d’un jour : 24 h), pour
    /// que la mention disparaisse une fois la date passée.
    func dated(at date: Date) -> Reading {
        Reading(plan: plan, limits: limits.map { quota in
            guard quota.expires == nil, let days = quota.expiresIn else { return quota }
            var quota = quota
            quota.expires = date.addingTimeInterval(Double(max(days, 1)) * 86400)
            return quota
        }, observedAt: observedAt, source: source)
    }

    /// Date du relevé : celle que la source donne, sans dépasser `now`, sinon `now`.
    func date(readAt now: Date) -> Date { min(observedAt ?? now, now) }
}

enum ProbeResult: Equatable, Sendable {
    case available(Reading)
    case signedOut
    /// Le client est déconnecté ; un complément peut encore fournir un relevé.
    case signedOutKeepingReading(Reading?)
    case failed(String)
}

// Fournisseurs livrés avec l’application ; `Provider` (ProviderRegistry.swift) y ajoute les fournisseurs déclarés.
enum BuiltinProvider: String, CaseIterable, Sendable {
    case claude, codex, copilot, kiro, antigravity, mistral

    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .copilot: "GitHub Copilot"
        case .kiro: "Kiro"
        case .antigravity: "Antigravity"
        case .mistral: "Mistral Vibe"
        }
    }

    var installURL: URL {
        let address = switch self {
        case .claude: "https://code.claude.com/docs/en/setup"
        case .codex: "https://developers.openai.com/codex/cli"
        case .copilot: "https://cli.github.com/"
        case .kiro: "https://kiro.dev/cli/"
        case .antigravity: "https://antigravity.google/product/antigravity-cli"
        case .mistral: "https://docs.mistral.ai/vibe/code/cli"
        }
        return URL(string: address)!
    }

    // Le quota Copilot se lit avec GitHub CLI, d'où `gh`.
    var executableName: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .copilot: "gh"
        case .kiro: "kiro-cli"
        case .antigravity: "agy"
        case .mistral: "vibe"
        }
    }

    var loginCommand: [String] {
        let arguments: [String] = switch self {
        case .claude: ["auth", "login"]
        case .codex: ["login"]
        case .copilot: ["auth", "login", "--hostname", "github.com", "--web"]
        case .kiro: ["login"]
        case .antigravity: []  // la connexion s'ouvre au lancement interactif
        case .mistral: ["--setup"]
        }
        return [executableName] + arguments
    }

    /// Un chemin choisi par la personne n'est jamais remplacé en silence : s'il est invalide, le résultat est `nil`.
    func executable(customPath: String? = nil) -> URL? {
        if let custom = customPath?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            let path = (custom as NSString).expandingTildeInPath
            return isExecutableFile(path) ? URL(fileURLWithPath: path) : nil
        }
        var directories = searchDirectories()
        switch self {
        case .claude: directories.append(NSHomeDirectory() + "/.claude/local")
        case .codex: directories.append("/Applications/Codex.app/Contents/Resources")
        case .kiro: directories.append("/Applications/Kiro CLI.app/Contents/MacOS")
        default: break
        }
        return directories.map { $0 + "/" + executableName }.first(where: isExecutableFile)
            .map { URL(fileURLWithPath: $0) }
    }

    /// Synchrone (jusqu'à 45 s) : à appeler hors du fil principal.
    func probe(at executable: URL) -> ProbeResult {
        let seconds: TimeInterval = switch self {
        case .claude: 25
        case .codex, .copilot: 20
        case .mistral: 30
        case .kiro, .antigravity: 45
        }
        return probe(at: executable, timeout: seconds)
    }

    /// `timeout` couvre l'ensemble des commandes d'un relevé.
    func probe(at executable: URL, timeout: TimeInterval) -> ProbeResult {
        guard isExecutableFile(executable.path) else { return .failed(L10n.tr("Client \(name) introuvable ou non exécutable.", en: "Client \(name) not found or not executable.")) }
        let session = Session(executable: executable, deadline: uptime() + timeout)
        do {
            switch self {
            case .claude: return try probeClaude(session)
            case .codex: return try probeCodex(session)
            case .copilot: return try probeCopilot(session)
            case .kiro: return try probeKiro(session)
            case .antigravity: return try probeAntigravity(session)
            case .mistral: return try probeMistral(session)
            }
        } catch ClientError.timeout {
            return .failed(L10n.tr("\(name) n’a pas répondu à temps.", en: "\(name) did not respond in time."))
        } catch ClientError.overflow {
            return .failed(L10n.tr("Réponse anormalement longue de \(name).", en: "Abnormally long response from \(name)."))
        } catch ClientError.launch {
            return .failed(L10n.tr("Impossible de lancer le client \(name).", en: "Unable to launch the \(name) client."))
        } catch {
            return .failed(L10n.tr("Le client \(name) s’est arrêté sans réponse exploitable.", en: "The \(name) client stopped without a usable response."))
        }
    }
}

// MARK: - Claude

// `auth status` dit si un compte est connecté ; la requête de contrôle `get_usage` (expérimentale) donne les quotas.
// Aucun message n'est envoyé au modèle.
private func probeClaude(_ session: Session) throws -> ProbeResult {
    // La sortie contient aussi l'identité du compte : seuls ces deux champs sont lus.
    let status = jsonObject(try session.run(["auth", "status", "--json"]).out)
    let loggedIn = status?["loggedIn"] as? Bool
    if loggedIn == false { return .signedOut }
    let plan = planName(status?["subscriptionType"])

    let client = try session.start([
        "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
        "--safe-mode", "--strict-mcp-config", "--no-session-persistence", "--tools", "",
    ])
    defer { client.stop() }
    try client.send(["type": "control_request", "request_id": "init", "request": ["subtype": "initialize"]])
    try client.send(["type": "control_request", "request_id": "usage",
                     "request": ["subtype": "get_usage", "skip_behaviors": true]])
    var tokenSource: String?
    while true {
        let message = try client.message()
        guard message["type"] as? String == "control_response",
              let response = message["response"] as? [String: Any] else { continue }
        let body = response["response"] as? [String: Any]
        switch response["request_id"] as? String {
        case "init":
            tokenSource = (body?["account"] as? [String: Any])?["tokenSource"] as? String
        case "usage":
            if loggedIn == nil, tokenSource == "none" { return .signedOut }
            guard let body else { return .failed(L10n.tr("Claude n’a pas fourni le quota. Une mise à jour du client peut aider.", en: "Claude did not provide the quota. Updating the client may help.")) }
            return claudeReading(body, plan: plan)
        default: continue
        }
    }
}

func claudeReading(_ body: [String: Any], plan knownPlan: String?) -> ProbeResult {
    let plan = knownPlan ?? planName(body["subscription_type"])
    guard let rates = body["rate_limits"] as? [String: Any] else {
        // Compte sans quota d'abonnement (clé d'API, fournisseur tiers) ; sinon la lecture a échoué.
        if body["rate_limits_available"] as? Bool == false { return .available(Reading(plan: plan, limits: [])) }
        return .failed(L10n.tr("Quota Claude momentanément indisponible.", en: "Claude quota temporarily unavailable."))
    }
    var limits: [Quota] = []
    for (id, title, weekly) in [("five_hour", L10n.tr("5 heures", en: "5 hours"), false), ("seven_day", L10n.tr("Semaine", en: "Week"), true)] {
        let span = QuotaWindow.duration(weekly ? 7 * 86400 : 5 * 3600)
        if let window = rates[id] as? [String: Any], let used = Values.percent(window["utilization"]) {
            limits.append(Quota(id: id, title: title, used: used, reset: Values.isoDate(window["resets_at"]), weekly: weekly,
                                window: span, period: weekly ? L10n.tr("sem.", en: "wk") : "5 h"))
        } else if rates[id] is NSNull {  // rien de consommé depuis la réinitialisation
            limits.append(Quota(id: id, title: title, used: 0, reset: nil, weekly: weekly, window: span, period: weekly ? L10n.tr("sem.", en: "wk") : "5 h"))
        }
    }
    for window in rates["model_scoped"] as? [[String: Any]] ?? [] {
        guard let model = window["display_name"] as? String, let used = Values.percent(window["utilization"]) else { continue }
        limits.append(Quota(id: "seven_day." + slug(model), title: L10n.tr("Semaine · \(model)", en: "Week · \(model)"), used: used,
                            reset: Values.isoDate(window["resets_at"]), weekly: true, window: .duration(7 * 86400), period: L10n.tr("sem.", en: "wk")))
    }
    return .available(Reading(plan: plan, limits: limits))
}

// MARK: - Codex

private func probeCodex(_ session: Session) throws -> ProbeResult {
    let client = try session.start(["app-server"])
    defer { client.stop() }
    _ = try client.call(1, "initialize", ["clientInfo": ["name": "bief", "version": "1"]]).result()
    try client.send(["jsonrpc": "2.0", "method": "initialized", "params": [String: Any]()])

    let identity = try client.call(2, "account/read", ["refreshToken": false]).result()
    guard let account = identity["account"] as? [String: Any] else {
        if identity["requiresOpenaiAuth"] as? Bool == true { return .signedOut }
        if identity["requiresOpenaiAuth"] as? Bool == false {  // fournisseur configuré sans compte OpenAI
            return .available(Reading(plan: nil, limits: []))
        }
        return .failed(L10n.tr("Format du compte Codex non reconnu.", en: "Codex account format not recognized."))
    }
    switch account["type"] as? String {
    case "apiKey": return .available(Reading(plan: L10n.tr("Clé API", en: "API key"), limits: []))
    case "amazonBedrock": return .available(Reading(plan: "Amazon Bedrock", limits: []))
    case "gcp": return .available(Reading(plan: "Vertex AI", limits: []))
    default: break
    }
    let reply = try client.call(3, "account/rateLimits/read", [:])
    if let message = reply.error?["message"] as? String, message.contains("codex account authentication required") {
        return .signedOut
    }
    return codexReading(try reply.result(), plan: planName(account["planType"]))
}

func codexReading(_ result: [String: Any], plan knownPlan: String?) -> ProbeResult {
    guard let main = result["rateLimits"] as? [String: Any] else { return .failed(L10n.tr("Format du quota Codex non reconnu.", en: "Codex quota format not recognized.")) }
    let mainID = main["limitId"] as? String
    var buckets: [(prefix: String, name: String?, value: [String: Any])] = [("", nil, main)]
    let others = result["rateLimitsByLimitId"] as? [String: [String: Any]] ?? [:]
    for (key, value) in others.sorted(by: { $0.key < $1.key }) where key != mainID && key != "codex" {
        buckets.append((key + ".", value["limitName"] as? String ?? key, value))
    }
    var limits: [Quota] = []
    for bucket in buckets {
        for key in ["primary", "secondary"] {
            guard let window = bucket.value[key] as? [String: Any], let used = Values.percent(window["usedPercent"]) else { continue }
            let minutes = Values.number(window["windowDurationMins"]).flatMap { Int(exactly: $0) } ?? 0
            let (span, period) = windowLabels(minutes: minutes)
            limits.append(Quota(id: bucket.prefix + key, title: bucket.name.map { "\($0) · \(span)" } ?? span, used: used,
                                reset: epochDate(window["resetsAt"]), weekly: minutes == 10_080,
                                window: minutes > 0 ? .duration(Double(minutes) * 60) : nil,
                                period: period ?? bucket.name.flatMap(quotaPeriod(in:))))
        }
    }
    // Solde de crédits achetés en plus du forfait : un compteur, sans plafond ni échéance connus.
    if let credits = main["credits"] as? [String: Any], credits["unlimited"] as? Bool != true,
       let balance = Values.number(credits["balance"]) ?? (credits["balance"] as? String).flatMap(Double.init),
       balance.isFinite, balance >= 0 {
        limits.append(.counter(id: "credits", title: L10n.tr("Crédits", en: "Credits"),
                               value: (creditBalanceFormatter().string(from: NSNumber(value: balance)) ?? "\(Int(balance))")
                                   + L10n.tr(" restants", en: " left"),
                               detail: L10n.tr("Solde, sans date d’expiration connue", en: "Balance, no known expiry date")))
    }
    return .available(Reading(plan: knownPlan ?? planName(main["planType"]), limits: limits))
}

private func creditBalanceFormatter() -> NumberFormatter {
    let formatter = NumberFormatter()
    formatter.locale = Values.locale
    formatter.numberStyle = .decimal
    formatter.maximumFractionDigits = 0
    return formatter
}

private func windowLabels(minutes: Int) -> (title: String, period: String?) {
    if minutes <= 0 { return ("Quota", nil) }
    if minutes == 10_080 { return (L10n.tr("Semaine", en: "Week"), L10n.tr("sem.", en: "wk")) }
    if minutes == 1_440 { return (L10n.tr("Jour", en: "Day"), L10n.tr("jour", en: "day")) }
    if minutes % 1_440 == 0 {
        return (L10n.tr("\(minutes / 1_440) jours", en: "\(minutes / 1_440) days"),
                "\(minutes / 1_440)" + L10n.tr(" j", en: " d"))
    }
    if minutes == 60 { return (L10n.tr("1 heure", en: "1 hour"), "1 h") }
    if minutes % 60 == 0 { return (L10n.tr("\(minutes / 60) heures", en: "\(minutes / 60) hours"), "\(minutes / 60) h") }
    return ("\(minutes) min", "\(minutes) min")
}

// MARK: - GitHub Copilot

// Requête de quota des extensions Copilot (interne, non documentée) ; le jeton reste géré par `gh`.
private func probeCopilot(_ session: Session) throws -> ProbeResult {
    let output = try session.run(["api", "/copilot_internal/user", "--hostname", "github.com"])
    if output.status == 0 { return copilotReading(output.out) }
    // 4 : code de GitHub CLI pour « authentification requise ».
    if output.status == 4 || output.err.contains("HTTP 401") { return .signedOut }
    if output.err.contains("HTTP 404") { return .failed(L10n.tr("GitHub ne fournit pas de quota Copilot pour ce compte.", en: "GitHub does not provide a Copilot quota for this account.")) }
    return .failed(L10n.tr("Quota Copilot momentanément indisponible.", en: "Copilot quota temporarily unavailable."))
}

func copilotReading(_ text: String) -> ProbeResult {
    guard let object = jsonObject(text) else { return .failed(L10n.tr("Format du quota Copilot non reconnu.", en: "Copilot quota format not recognized.")) }
    let sku = object["access_type_sku"] as? String ?? ""
    let plan = sku.contains("educational") ? "Student" : sku.contains("free") ? "Free" : planName(object["copilot_plan"])
    let snapshots = object["quota_snapshots"] as? [String: Any]
    guard plan != nil || snapshots != nil else { return .failed(L10n.tr("Format du quota Copilot non reconnu.", en: "Copilot quota format not recognized.")) }
    let utcReset = Values.isoDate(object["quota_reset_date_utc"])
    let reset = utcReset ?? dayDate(object["quota_reset_date"])
    let zone = utcReset == nil ? nil : TimeZone(identifier: "UTC")  // un jour sans fuseau suit le Mac
    let titles = ["premium_interactions": L10n.tr("Requêtes premium · mois", en: "Premium requests · month"),
                  "chat": L10n.tr("Chat · mois", en: "Chat · month"),
                  "completions": L10n.tr("Complétions · mois", en: "Completions · month")]
    let month = L10n.tr("mois", en: "month")
    var limits: [Quota] = []
    for (id, value) in (snapshots ?? [:]).sorted(by: { $0.key > $1.key }) {  // premium en premier
        guard let quota = value as? [String: Any], quota["unlimited"] as? Bool != true,
              let total = Values.number(quota["entitlement"]), total > 0,
              let left = Values.number(quota["quota_remaining"]) ?? Values.number(quota["remaining"]) else { continue }
        limits.append(Quota(id: id, title: titles[id] ?? "\(id) · \(month)", used: Values.clamp((total - left) / total * 100),
                            reset: reset, weekly: false, window: .month,
                            period: titles[id] == nil ? quotaPeriod(in: id) ?? month : month, detail: creditsLeft(used: total - left, of: total), timeZone: zone))
    }
    return .available(Reading(plan: plan, limits: limits))
}

// MARK: - Kiro

private func probeKiro(_ session: Session) throws -> ProbeResult {
    // Avant 3.4, « /usage » n'est pas garanti comme commande locale : il pourrait partir comme message au modèle.
    let version = try session.run(["--version"])
    guard version.status == 0, atLeast(version.out, [3, 4, 0]) else {
        return .failed(L10n.tr("Mettez à jour Kiro CLI (3.4 ou plus récent) pour lire le quota.", en: "Update Kiro CLI (3.4 or newer) to read the quota."))
    }
    let identity = try session.run(["whoami", "--format", "json"])
    if let object = jsonObject(identity.out), object["account"] is NSNull { return .signedOut }
    guard identity.status == 0 else { return .failed(L10n.tr("Impossible de vérifier le compte Kiro.", en: "Unable to verify the Kiro account.")) }
    // Avec le moteur V3 (3.14+, ex. chat.agentEngine = v3), « /usage » sans --v2 part au modèle et consomme des crédits.
    let help = try session.run(["chat", "--help"])
    guard help.status == 0 else { return .failed(L10n.tr("Quota Kiro momentanément indisponible.", en: "Kiro quota temporarily unavailable.")) }
    let hasV2 = help.out.contains("--v2")
    if !hasV2, atLeast(version.out, [3, 14, 0]) || help.out.contains("--v3") || help.out.contains("--agent-engine") {
        return .failed(L10n.tr("Format du quota Kiro non reconnu.", en: "Kiro quota format not recognized."))
    }
    let chatArgs = (hasV2 ? ["chat", "--v2"] : ["chat"]) + ["--no-interactive", "--trust-tools=", "/usage"]
    let output = try session.run(chatArgs)
    guard output.status == 0 else { return .failed(L10n.tr("Quota Kiro momentanément indisponible.", en: "Kiro quota temporarily unavailable.")) }
    return kiroReading(output.out + "\n" + output.err)
}

// Sortie texte attendue :
//   Estimated Usage | resets on AAAA-MM-JJ | KIRO FREE
//   <bonus>: 1.5/100 credits used, expires in 3 days
//   Credits (0.00 of 50 covered in plan), 0.0%
func kiroReading(_ text: String) -> ProbeResult {
    var plan: String?, reset: Date?
    var limits: [Quota] = []
    for raw in stripANSI(text).split(whereSeparator: \.isNewline) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if let found = groups(line, #"resets on (\d{4}-\d{2}-\d{2})(?:\s*\|\s*(.+))?"#) {
            reset = dayDate(found[0])
            plan = found[1].isEmpty ? plan : found[1].trimmingCharacters(in: .whitespaces).capitalized
        } else if let found = groups(line, #"^(.+?): ([\d.]+)/([\d.]+) credits used(?:, expires in (\d+) days?)?"#),
                  let used = Double(found[1]), let total = Double(found[2]), total > 0 {
            // Identifiant tiré du nom : l'historique ne change pas de série quand un autre bonus expire.
            var id = "bonus." + slug(found[0])
            while limits.contains(where: { $0.id == id }) { id += "+" }
            let segments = found[0].components(separatedBy: " · ").dropFirst()
            let period = segments.lazy.compactMap(quotaPeriod(in:)).first
            limits.append(Quota(id: id, title: "Bonus \(found[0])", used: Values.clamp(used / total * 100),
                                reset: nil, weekly: false, period: period,
                                detail: creditsLeft(used: used, of: total), expiresIn: Int(found[3])))
        } else if let found = groups(line, #"^Credits \(([\d.]+) of ([\d.]+) covered in plan\)"#),
                  let used = Double(found[0]), let total = Double(found[1]), total > 0 {
            limits.append(Quota(id: "plan", title: L10n.tr("Crédits · mois", en: "Credits · month"), used: Values.clamp(used / total * 100), reset: reset,
                                weekly: false, window: .month, period: L10n.tr("mois", en: "month"), detail: creditsLeft(used: used, of: total)))
        }
    }
    if plan == nil, limits.isEmpty { return .failed(L10n.tr("Format du quota Kiro non reconnu.", en: "Kiro quota format not recognized.")) }
    return .available(Reading(plan: plan, limits: limits))
}

// MARK: - Antigravity

private func probeAntigravity(_ session: Session) throws -> ProbeResult {
    // La sous-commande `usage` (1.5.22) ne démarre aucune conversation.
    let version = try session.run(["--version"])
    guard version.status == 0, atLeast(version.out, [1, 5, 22]) else {
        return .failed(L10n.tr("Mettez à jour Antigravity CLI (1.5.22 ou plus récent) pour lire le quota.", en: "Update Antigravity CLI (1.5.22 or newer) to read the quota."))
    }
    let output = try session.run(["usage"])
    if output.status == 0 { return antigravityReading(output.out) }
    // Phrases entières : « Proxy Authentication Required », par exemple, n'est pas une déconnexion.
    let text = output.out + "\n" + output.err
    if ["Please sign in to view account usage", "Error: authentication required. Run"].contains(where: text.contains) {
        return .signedOut
    }
    if output.status == 2, text.contains("API key") || text.contains("API_KEY") {
        return .available(Reading(plan: L10n.tr("Clé API", en: "API key"), limits: []))
    }
    return .failed(L10n.tr("Quota Antigravity momentanément indisponible.", en: "Antigravity quota temporarily unavailable."))
}

// Une ligne par fenêtre : « groupe ⇥ fenêtre Remaining ⇥ N % ⇥ date ISO ».
func antigravityReading(_ text: String) -> ProbeResult {
    var entries: [(group: Int, rank: Int, index: Int, quota: Quota)] = []
    var groups: [String: Int] = [:]
    for line in stripANSI(text).split(whereSeparator: \.isNewline) {
        let fields = line.replacingOccurrences(of: #"\s{2,}"#, with: "\t", options: .regularExpression)
            .split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
        guard fields.count >= 3, fields[1].hasSuffix("Remaining"), fields[2].hasSuffix("%"),
              let left = Double(fields[2].dropLast().trimmingCharacters(in: .whitespaces)), left.isFinite else { continue }
        // Identifiant canonique (français, stable pour l’historique et la barre) ; le titre suit la langue choisie.
        let englishGroup = fields[0].replacingOccurrences(of: " models", with: "", options: .caseInsensitive)
        let group = englishGroup.replacingOccurrences(of: " and ", with: " et ")
        let displayGroup = L10n.isFrench ? group : englishGroup
        let label = fields[1].dropLast("Remaining".count).trimmingCharacters(in: .whitespaces)
        let lower = label.lowercased()
        let weekly = lower.contains("week")
        let short = lower.contains("five") || lower.contains("5")
        let window = weekly ? "semaine" : short ? "5 heures" : label
        let displayWindow = weekly ? L10n.tr("semaine", en: "week") : short ? L10n.tr("5 heures", en: "5 hours") : label
        let groupIndex = groups[group] ?? { let next = groups.count; groups[group] = next; return next }()
        let rank = short ? 0 : weekly ? 1 : 2
        let quota = Quota(id: slug(group) + "." + slug(window), title: "\(displayGroup) · \(displayWindow)", used: Values.clamp(100 - left),
                          reset: fields.count > 3 ? Values.isoDate(fields[3]) : nil, weekly: weekly,
                          window: weekly ? .duration(7 * 86400) : short ? .duration(5 * 3600) : nil,
                          period: weekly ? L10n.tr("sem.", en: "wk") : short ? "5 h" : quotaPeriod(in: label))
        entries.append((groupIndex, rank, entries.count, quota))
    }
    if entries.isEmpty { return .failed(L10n.tr("Format du quota Antigravity non reconnu.", en: "Antigravity quota format not recognized.")) }
    // Fenêtre courte (5 heures) avant la semaine dans chaque groupe, comme Claude et Codex.
    let limits = entries.sorted { ($0.group, $0.rank, $0.index) < ($1.group, $1.rank, $1.index) }.map(\.quota)
    return .available(Reading(plan: nil, limits: limits))
}

// MARK: - Mistral Vibe

// Le quota vient du serveur applicatif livré avec Vibe, par une session éphémère sans aucun tour.
private func probeMistral(_ session: Session) throws -> ProbeResult {
    guard let server = vibeServer(near: session.executable) else {
        return .failed(L10n.tr("vibe-app-server introuvable à côté de Vibe. Mettez à jour Mistral Vibe.", en: "vibe-app-server not found next to Vibe. Update Mistral Vibe."))
    }
    let client = try session.start([], executable: server)
    defer { client.stop() }
    // Sans « entrypoint » de ligne de commande, Vibe ignore la connexion par navigateur (OIDC) et ne cherche qu'une clé API.
    _ = try client.call(1, "initialize",
                        ["clientInfo": ["name": "bief", "version": "1", "entrypoint": "programmatic"]]).result()
    try client.send(["jsonrpc": "2.0", "method": "initialized", "params": [String: Any]()])
    let opened = try client.call(2, "session/start", ["kind": "ephemeral", "sessionOnly": true])
    if opened.error?["code"] as? String == "unauthorized" { return .signedOut }
    let state = try opened.result()["state"] as? [String: Any]
    guard let id = (state?["session"] as? [String: Any])?["id"] as? String else {
        return .failed(L10n.tr("Format de session Vibe non reconnu.", en: "Vibe session format not recognized."))
    }
    let reply = try client.call(3, "account/read", ["sessionId": id])
    if reply.error?["code"] as? String == "unauthorized" { return .signedOut }
    return mistralReading(try reply.result())
}

private func vibeServer(near executable: URL) -> URL? {
    if executable.lastPathComponent == "vibe-app-server" { return executable }
    return [executable, executable.resolvingSymlinksInPath()]
        .map { $0.deletingLastPathComponent().appendingPathComponent("vibe-app-server") }
        .first { isExecutableFile($0.path) }
}

func mistralReading(_ result: [String: Any]) -> ProbeResult {
    guard let account = result["account"] as? [String: Any], let status = account["status"] as? String else {
        return .failed(L10n.tr("Format du compte Vibe non reconnu.", en: "Vibe account format not recognized."))
    }
    let details = account["plan"] as? [String: Any]
    let plan = details?["title"] as? String ?? planName(details?["name"])
    switch status {
    case "missing_key", "unauthorized": return .signedOut
    case "ready": break
    case "unavailable" where plan != nil: break
    default: return .failed(L10n.tr("Compte Vibe momentanément indisponible.", en: "Vibe account temporarily unavailable."))
    }
    var limits: [Quota] = []
    if let budget = account["budget"] as? [String: Any], let used = Values.percent(budget["usagePercentage"]) {
        let reset = Values.isoDate(budget["resetAt"])
        limits.append(Quota(id: "monthly", title: L10n.tr("Mois", en: "Month"), used: used, reset: reset, weekly: false, window: .month,
                            period: L10n.tr("mois", en: "month"),
                            timeZone: reset == nil ? nil : TimeZone(identifier: "UTC")))
    }
    return .available(Reading(plan: plan, limits: limits))
}

// MARK: - Processus clients

private enum ClientError: Error {
    case launch, timeout, overflow, closed, protocolError
}

private struct Session {
    let executable: URL
    let deadline: TimeInterval

    func start(_ arguments: [String], executable other: URL? = nil) throws -> Client {
        try Client(other ?? executable, arguments, deadline: deadline)
    }

    /// Lance une commande sans entrée et attend sa fin.
    func run(_ arguments: [String]) throws -> Client.Output {
        let client = try start(arguments)
        defer { client.stop() }
        return try client.finish()
    }
}

private struct Reply {
    let message: [String: Any]
    var error: [String: Any]? { message["error"] as? [String: Any] }

    func result() throws -> [String: Any] {
        guard error == nil, let result = message["result"] as? [String: Any] else { throw ClientError.protocolError }
        return result
    }
}

/// Un processus dans sa propre session Unix (sans terminal de contrôle), lu par un seul fil. `stop()` termine tout le
/// groupe, y compris les processus que le client a lui-même lancés.
private final class Client {
    struct Output {
        let status: Int32
        let out: String
        let err: String
    }

    private static let outputLimit = 4 << 20
    private var pid: pid_t = 0
    private var input: Int32 = -1
    private var output: Int32 = -1
    private var errors: Int32 = -1
    private var outputData = Data()
    private var errorData = Data()
    private var received = 0
    private var status: Int32?
    private let deadline: TimeInterval

    init(_ executable: URL, _ arguments: [String], deadline: TimeInterval) throws {
        self.deadline = deadline
        guard uptime() < deadline else { throw ClientError.timeout }
        var pipes = [[Int32]]()
        for _ in 0..<3 {
            var ends: [Int32] = [-1, -1]
            guard pipe(&ends) == 0 else {
                pipes.joined().forEach { _ = close($0) }
                throw ClientError.launch
            }
            ends.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
            pipes.append(ends)
        }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, pipes[0][0], 0)
        posix_spawn_file_actions_adddup2(&actions, pipes[1][1], 1)
        posix_spawn_file_actions_adddup2(&actions, pipes[2][1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, neutralDirectory())

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t(), mask = sigset_t()
        sigfillset(&defaults)
        sigemptyset(&mask)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &mask)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                    | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

        let argv: [UnsafeMutablePointer<CChar>?] = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment(for: executable).map { strdup("\($0)=\($1)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        let code = posix_spawn(&pid, executable.path, &actions, &attributes, argv, envp)
        close(pipes[0][0])
        close(pipes[1][1])
        close(pipes[2][1])
        guard code == 0 else {
            close(pipes[0][1])
            close(pipes[1][0])
            close(pipes[2][0])
            pid = 0
            throw ClientError.launch
        }
        input = pipes[0][1]
        output = pipes[1][0]
        errors = pipes[2][0]
        _ = fcntl(input, F_SETNOSIGPIPE, 1)  // un client disparu donne EPIPE, pas un signal fatal à l'application
        _ = fcntl(input, F_SETFL, O_NONBLOCK)
    }

    deinit { stop() }

    // Les messages envoyés tiennent largement dans le tampon d'un tuyau : une écriture partielle est un échec.
    func send(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object) + Data([0x0A])
        let written = data.withUnsafeBytes { write(input, $0.baseAddress, $0.count) }
        guard written == data.count else { throw ClientError.closed }
    }

    /// Prochaine ligne JSON de la sortie standard ; les autres lignes sont ignorées.
    func message() throws -> [String: Any] {
        while true {
            while let newline = outputData.firstIndex(of: 0x0A) {
                let line = Data(outputData[outputData.startIndex..<newline])
                outputData.removeSubrange(outputData.startIndex...newline)
                if let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { return object }
            }
            guard output >= 0 else { throw ClientError.closed }
            if !(try pump(wait: 100)), exited() { throw ClientError.closed }
        }
    }

    /// Appel JSON-RPC : ignore les notifications et les requêtes venant du serveur.
    func call(_ id: Int, _ method: String, _ params: [String: Any]) throws -> Reply {
        try send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        while true {
            let reply = try message()
            if reply["method"] == nil, (reply["id"] as? NSNumber)?.intValue == id { return Reply(message: reply) }
        }
    }

    func finish() throws -> Output {
        closeInput()
        while output >= 0 || errors >= 0 {
            // Un descendant peut garder les tuyaux ouverts après la fin du client : on ne l'attend pas.
            if !(try pump(wait: 100)), exited() { break }
        }
        while !exited() {
            guard uptime() < deadline else { throw ClientError.timeout }
            usleep(10_000)
        }
        reap()
        return Output(status: status ?? -1, out: String(decoding: outputData, as: UTF8.self),
                      err: String(decoding: errorData, as: UTF8.self))
    }

    func stop() {
        closeInput()
        if pid > 0 {
            if !exited(within: 0.3) {
                kill(-pid, SIGTERM)
                _ = exited(within: 0.5)
            }
            reap()
        }
        if output >= 0 { close(output); output = -1 }
        if errors >= 0 { close(errors); errors = -1 }
    }

    private func closeInput() {
        if input >= 0 { close(input); input = -1 }
    }

    // WNOWAIT : le processus reste réservé, son numéro de groupe ne peut pas être réattribué avant `reap()`.
    private func exited() -> Bool {
        guard pid > 0 else { return true }
        var info = siginfo_t()
        return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
    }

    private func exited(within seconds: TimeInterval) -> Bool {
        let end = uptime() + seconds
        while !exited() {
            if uptime() >= end { return false }
            usleep(10_000)
        }
        return true
    }

    private func reap() {
        guard pid > 0 else { return }
        kill(-pid, SIGKILL)  // le client, s'il résiste, et tout descendant restant
        var raw: Int32 = 0
        while waitpid(pid, &raw, 0) == -1 && errno == EINTR {}
        status = raw & 0x7F == 0 ? (raw >> 8) & 0xFF : 128 + (raw & 0x7F)
        pid = 0
    }

    /// Lit ce qui est disponible ; vrai si des octets sont arrivés.
    @discardableResult
    private func pump(wait milliseconds: Int32) throws -> Bool {
        guard uptime() < deadline else { throw ClientError.timeout }
        var descriptors = [pollfd(fd: output, events: Int16(POLLIN), revents: 0),
                           pollfd(fd: errors, events: Int16(POLLIN), revents: 0)]  // un fd négatif est ignoré
        guard poll(&descriptors, 2, milliseconds) > 0 else { return false }
        var chunk = [UInt8](repeating: 0, count: 65_536)
        var any = false
        for (index, descriptor) in descriptors.enumerated() where descriptor.revents != 0 {
            let count = read(descriptor.fd, &chunk, chunk.count)
            if count > 0 {
                any = true
                received += count
                guard received <= Self.outputLimit else { throw ClientError.overflow }
                if index == 0 { outputData.append(contentsOf: chunk[0..<count]) }
                else { errorData.append(contentsOf: chunk[0..<count]) }
            } else if count == 0 || errno != EINTR {
                close(descriptor.fd)
                if index == 0 { output = -1 } else { errors = -1 }
            }
        }
        return any
    }
}

private func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

// Dossier fixe et vide : aucun projet à charger, et pas une nouvelle entrée par relevé dans les réglages des clients.
private func neutralDirectory() -> String {
    let path = NSTemporaryDirectory() + "Bief-probe"
    try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true,
                                             attributes: [.posixPermissions: 0o700])
    return FileManager.default.fileExists(atPath: path) ? path : NSTemporaryDirectory()
}

// Liste fermée : ni jeton ni variable héritée d'une session d'agent ; seuls les réglages d'emplacement et de réseau.
private func environment(for executable: URL) -> [String: String] {
    let inherited = ProcessInfo.processInfo.environment
    let keys = ["HOME", "USER", "LOGNAME", "TMPDIR", "CLAUDE_CONFIG_DIR", "CODEX_HOME", "GH_CONFIG_DIR", "VIBE_HOME",
                "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY",
                "http_proxy", "https_proxy", "no_proxy", "SSL_CERT_FILE", "NODE_EXTRA_CA_CERTS"]
    var result = keys.reduce(into: [String: String]()) { $0[$1] = inherited[$1] }
    result["HOME"] = result["HOME"] ?? NSHomeDirectory()
    let own = [executable, executable.resolvingSymlinksInPath()].map { $0.deletingLastPathComponent().path }
    result["PATH"] = (own + searchDirectories() + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")
    result.merge(["LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8", "TERM": "dumb", "NO_COLOR": "1",
                  "BROWSER": "/usr/bin/false", "DISABLE_AUTOUPDATER": "1", "AGY_CLI_DISABLE_AUTO_UPDATE": "true",
                  "GH_NO_UPDATE_NOTIFIER": "1", "GH_PROMPT_DISABLED": "1"]) { $1 }
    return result
}

// Emplacements usuels (Homebrew Apple Silicon et Intel, installations par utilisateur) : une application lancée depuis
// le Finder n'hérite pas du PATH du terminal.
private func searchDirectories() -> [String] {
    let home = NSHomeDirectory()
    let nvm = home + "/.nvm/versions/node"
    let nodes = ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? [])
        .sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(nvm)/\($0)/bin" }
    return ["/opt/homebrew/bin", "/usr/local/bin"]
        + ["/.local/bin", "/bin", "/.npm-global/bin", "/.volta/bin", "/.bun/bin", "/Library/pnpm",
           "/.local/share/mise/shims", "/.asdf/shims", "/.opencode/bin"].map { home + $0 }
        + nodes
}

private func isExecutableFile(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
        && FileManager.default.isExecutableFile(atPath: path)
}

enum CommandRunner {
    static func findExecutable(_ name: String, customPath: String? = nil) -> URL? {
        if let custom = customPath?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            let path = (custom as NSString).expandingTildeInPath
            return isExecutableFile(path) ? URL(fileURLWithPath: path) : nil
        }
        return searchDirectories().map { $0 + "/" + name }.first(where: isExecutableFile)
            .map { URL(fileURLWithPath: $0) }
    }

    static func run(_ executable: URL, arguments: [String], timeout: TimeInterval)
        -> (status: Int32, out: String, err: String)? {
        guard isExecutableFile(executable.path) else { return nil }
        let session = Session(executable: executable, deadline: uptime() + timeout)
        guard let output = try? session.run(arguments) else { return nil }
        return (output.status, output.out, output.err)
    }
}

// MARK: - Lecture des valeurs

/// « 859 / 1000 crédits restants » : ce que les clients comptent en crédits ou en requêtes, en plus du pourcentage.
private func creditsLeft(used: Double, of total: Double) -> String {
    L10n.tr("\(Int(max(0, total - used).rounded())) / \(Int(total.rounded())) crédits restants",
            en: "\(Int(max(0, total - used).rounded())) / \(Int(total.rounded())) credits left")
}

private func jsonObject(_ text: String) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
}

private func planName(_ value: Any?) -> String? {
    guard let text = value as? String, !text.isEmpty, text != "unknown" else { return nil }
    return text.replacingOccurrences(of: "_", with: " ").capitalized
}

private func epochDate(_ value: Any?) -> Date? {
    Values.number(value).map { Date(timeIntervalSince1970: $0) }
}

private func dayDate(_ value: Any?) -> Date? {
    guard let text = value as? String else { return nil }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.date(from: text)
}

private func atLeast(_ output: String, _ minimum: [Int]) -> Bool {
    guard let found = groups(output, #"(\d+)\.(\d+)\.(\d+)"#) else { return false }
    return !found.compactMap { Int($0) }.lexicographicallyPrecedes(minimum)
}

private func groups(_ text: String, _ pattern: String) -> [String]? {
    guard let match = try? NSRegularExpression(pattern: pattern)
        .firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
    return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
}

private func stripANSI(_ text: String) -> String {
    text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
}

private func slug(_ text: String) -> String {
    text.lowercased().replacingOccurrences(of: " ", with: "-")
}
