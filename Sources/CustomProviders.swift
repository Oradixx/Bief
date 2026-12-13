// Fournisseurs personnalisés (fichier JSON local ou script exécutable local), persistés dans Application Support.

import AppKit
import SwiftUI

struct CustomProviderConfig: Codable, Identifiable, Equatable, Sendable {
    enum SourceKind: String, Codable, CaseIterable, Identifiable, Sendable {
        case jsonFile = "json"
        case script = "script"

        var id: String { rawValue }
        var name: String {
            switch self {
            case .jsonFile: L10n.tr("Fichier JSON", en: "JSON file")
            case .script: L10n.tr("Script exécutable", en: "Executable script")
            }
        }
    }

    let id: String
    var name: String
    var kind: SourceKind
    var path: String
    var refreshInterval: TimeInterval = 900
}

enum CustomProviderParser {
    private static let maxBytes = 1 << 20  // 1 Mo

    static var exampleJSON: String {
        let hours = L10n.tr("5 heures", en: "5 hours")
        let requests = L10n.tr("Requêtes · jour", en: "Requests · day")
        let value = L10n.tr("42 requêtes", en: "42 requests")
        return """
    {
      "plan": "Pro",
      "limits": [
        {
          "id": "five_hour",
          "title": "\(hours)",
          "used": 35,
          "reset": "2030-01-01T15:00:00Z",
          "window": "5h"
        },
        {
          "id": "requests",
          "title": "\(requests)",
          "value": "\(value)",
          "detail": "12 k tokens"
        }
      ]
    }
    """
    }

    static func parse(_ data: Data, fallbackObservedAt: Date? = nil, source: String? = nil) -> ProbeResult {
        guard data.count <= maxBytes else {
            return .failed(L10n.tr("Réponse JSON trop volumineuse (> 1 Mo).", en: "JSON response too large (> 1 MB)."))
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failed(L10n.tr("Format JSON invalide (objet attendu).", en: "Invalid JSON format (object expected)."))
        }
        if object["signedOut"] as? Bool == true { return .signedOut }
        let plan = (object["plan"] as? String).flatMap { trimmed($0) }
        let observedAt = Values.isoDate(object["observedAt"]) ?? fallbackObservedAt
        let readingSource = (object["source"] as? String).flatMap { trimmed($0) } ?? source
        guard let rawLimits = object["limits"] as? [[String: Any]] else {
            return .failed(L10n.tr("Champ « limits » manquant ou invalide.", en: "Missing or invalid “limits” field."))
        }
        var limits: [Quota] = []
        var seen = Set<String>()
        for item in rawLimits {
            guard let id = (item["id"] as? String).flatMap(trimmed),
                  let title = (item["title"] as? String).flatMap(trimmed) else {
                return .failed(L10n.tr("Chaque limite doit contenir « id » et « title ».", en: "Each limit must contain “id” and “title”."))
            }
            guard seen.insert(id).inserted else {
                return .failed(L10n.tr("Identifiant de limite en double : \(id).", en: "Duplicate limit identifier: \(id)."))
            }
            let used: Double?
            if let rawUsed = item["used"], !(rawUsed is NSNull) {
                guard let percent = Values.percent(rawUsed) else {
                    return .failed(L10n.tr("Pourcentage « used » invalide pour \(title).", en: "Invalid “used” percentage for \(title)."))
                }
                used = percent
            } else {
                used = nil
            }
            let value = (item["value"] as? String).flatMap(trimmed)
            if used == nil, value == nil {
                return .failed(L10n.tr("« \(title) » doit fournir « used » ou « value ».", en: "“\(title)” must provide “used” or “value”."))
            }
            let detail = (item["detail"] as? String).flatMap(trimmed)
            let reset = Values.isoDate(item["reset"])
            let window = parseWindow(item["window"])
            let weekly = (item["weekly"] as? Bool) ?? (item["window"] as? String == "week" || item["window"] as? String == "7d")
            let period = (item["period"] as? String).flatMap(trimmed) ?? defaultPeriod(for: window, weekly: weekly)
            let expiresIn = (item["expiresIn"] as? NSNumber).flatMap {
                CFGetTypeID($0) != CFBooleanGetTypeID() ? $0.intValue : nil
            }
            limits.append(Quota(
                id: id, title: title, used: used, reset: reset, weekly: weekly,
                window: window, period: period, value: value, detail: detail, expiresIn: expiresIn
            ))
        }
        return .available(Reading(plan: plan, limits: limits, observedAt: observedAt, source: readingSource))
    }

    private static func trimmed(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func parseWindow(_ raw: Any?) -> QuotaWindow? {
        if let text = raw as? String {
            switch text.lowercased() {
            case "5h": return .duration(5 * 3600)
            case "day", "24h", "1d": return .duration(86_400)
            case "week", "7d", "1w": return .duration(7 * 86_400)
            case "month", "30d", "1m": return .month
            default: break
            }
        }
        if let seconds = Values.number(raw), seconds > 0 {
            return .duration(seconds)
        }
        return nil
    }

    private static func defaultPeriod(for window: QuotaWindow?, weekly: Bool) -> String? {
        switch window {
        case .month: return L10n.tr("mois", en: "month")
        case .duration(let seconds):
            if abs(seconds - 5 * 3600) < 1 { return "5 h" }
            if abs(seconds - 86_400) < 1 { return L10n.tr("jour", en: "day") }
            if abs(seconds - 7 * 86_400) < 1 { return L10n.tr("sem.", en: "wk") }
            return nil
        case nil:
            return weekly ? L10n.tr("sem.", en: "wk") : nil
        }
    }

    static func locate(_ config: CustomProviderConfig) -> URL? {
        let expanded = (config.path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard !expanded.isEmpty else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return nil
        }
        switch config.kind {
        case .jsonFile:
            return FileManager.default.isReadableFile(atPath: expanded) ? URL(fileURLWithPath: expanded) : nil
        case .script:
            return FileManager.default.isExecutableFile(atPath: expanded) ? URL(fileURLWithPath: expanded) : nil
        }
    }

    static func probe(_ config: CustomProviderConfig, at url: URL) -> ProbeResult {
        switch config.kind {
        case .jsonFile:
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            if let size = attributes?[.size] as? NSNumber, size.intValue > maxBytes {
                return .failed(L10n.tr("Fichier JSON trop volumineux (> 1 Mo).", en: "JSON file too large (> 1 MB)."))
            }
            guard let data = try? Data(contentsOf: url) else {
                return .failed(L10n.tr("Impossible de lire le fichier \(url.lastPathComponent).", en: "Unable to read file \(url.lastPathComponent)."))
            }
            let modified = attributes?[.modificationDate] as? Date
            return parse(data, fallbackObservedAt: modified, source: L10n.tr("Fichier JSON", en: "JSON file"))
        case .script:
            guard let output = CommandRunner.run(url, arguments: [], timeout: 15) else {
                return .failed(L10n.tr("\(config.name) n’a pas répondu à temps.", en: "\(config.name) did not respond in time."))
            }
            let data = Data(output.out.utf8)
            if output.status == 0 {
                return parse(data, source: L10n.tr("Script local", en: "Local script"))
            }
            if case .signedOut = parse(data) { return .signedOut }
            let detail = output.err.trimmingCharacters(in: .whitespacesAndNewlines)
            if !detail.isEmpty {
                return .failed(String(detail.prefix(120)))
            }
            return .failed(L10n.tr("\(config.name) a quitté avec le code \(output.status).", en: "\(config.name) exited with code \(output.status)."))
        }
    }
}

@MainActor
final class CustomProviderStore: ObservableObject {
    static let shared = CustomProviderStore()

    @Published private(set) var configs: [CustomProviderConfig] = []
    private let fileURL: URL

    init(directory: URL? = nil) {
        fileURL = (directory ?? AppIdentity.dataDirectory).appendingPathComponent("custom-providers.json")
    }

    func loadAndRegister() {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([CustomProviderConfig].self, from: data) {
            configs = decoded.filter { $0.id.hasPrefix("custom.") && !$0.name.isEmpty }
        } else {
            configs = []
        }
        syncRegistry()
    }

    func config(id: String) -> CustomProviderConfig? {
        configs.first { $0.id == id }
    }

    func makeID(for name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Values.french)
        let slug = folded.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }
            .joined()
            .replacingOccurrences(of: #"-+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let base = "custom." + (slug.isEmpty ? "fournisseur" : slug)
        var candidate = base
        var n = 2
        while configs.contains(where: { $0.id == candidate }) {
            candidate = "\(base)-\(n)"
            n += 1
        }
        return candidate
    }

    @discardableResult
    func save(_ config: CustomProviderConfig) -> CustomProviderConfig {
        let name = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = config.path.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = config.id.hasPrefix("custom.") ? config.id : makeID(for: name)
        let clean = CustomProviderConfig(
            id: id,
            name: name.isEmpty ? L10n.tr("Personnalisé", en: "Custom") : name,
            kind: config.kind,
            path: path,
            refreshInterval: max(60, config.refreshInterval)
        )
        if let index = configs.firstIndex(where: { $0.id == clean.id }) {
            configs[index] = clean
        } else {
            configs.append(clean)
        }
        persistAndSync()
        return clean
    }

    func remove(id: String) {
        configs.removeAll { $0.id == id }
        persistAndSync()
    }

    nonisolated static func test(_ config: CustomProviderConfig) async -> ProbeResult {
        await Task.detached(priority: .userInitiated) {
            guard let url = CustomProviderParser.locate(config) else {
                return .failed(config.kind == .jsonFile ? L10n.tr("Fichier introuvable ou illisible.", en: "File not found or unreadable.") : L10n.tr("Script introuvable ou non exécutable.", en: "Script not found or not executable."))
            }
            return CustomProviderParser.probe(config, at: url)
        }.value
    }

    private func persistAndSync() {
        try? AppIdentity.write(configs, to: fileURL)
        syncRegistry()
    }

    private func syncRegistry() {
        ProviderRegistry.setCustomDefinitions(configs.map { config in
            ProviderDefinition(
                id: config.id,
                name: config.name,
                symbol: "terminal",
                refreshInterval: config.refreshInterval,
                unavailableText: {
                    config.kind == .jsonFile ? L10n.tr("Fichier introuvable", en: "File not found")
                        : L10n.tr("Script introuvable", en: "Script not found")
                },
                locate: { CustomProviderParser.locate(config) },
                probe: { CustomProviderParser.probe(config, at: $0) }
            )
        })
    }
}
