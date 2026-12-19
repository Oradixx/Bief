// Liste de tâches par projet stockée localement dans un fichier JSON centralisé (lisible et éditable par les agents),
// avec import optionnel en lecture seule des projets T3 Code, Codex et Claude Code.

import Foundation
import SQLite3

/// Niveau d'importance d'une tâche. `none` est le défaut et n'est pas écrit dans `tasks.json`.
enum TaskPriority: String, Codable, CaseIterable, Sendable {
    case none, low, medium, high

    /// Rang d'affichage des tâches ouvertes : haute > moyenne > aucune > basse.
    var sortRank: Int {
        switch self {
        case .high: return 3
        case .medium: return 2
        case .none: return 1
        case .low: return 0
        }
    }

    /// Valeurs canoniques et alias usuels (agents) ; nil si inconnue.
    init?(lenient raw: String) {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "none", "normal": self = .none
        case "low", "basse", "faible": self = .low
        case "medium", "moyenne": self = .medium
        case "high", "haute", "urgent", "critical": self = .high
        default: return nil
        }
    }
}

struct ProjectTaskItem: Codable, Equatable, Identifiable {
    var id: String
    var text: String
    var done: Bool
    var priority: TaskPriority

    init(id: String = UUID().uuidString, text: String, done: Bool = false, priority: TaskPriority = .none) {
        self.id = id
        self.text = Self.clean(text)
        self.done = done
        self.priority = priority
    }

    enum CodingKeys: String, CodingKey {
        case id, text, done, priority
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try container.decodeIfPresent(String.self, forKey: .id)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        id = (rawID?.isEmpty == false) ? rawID! : UUID().uuidString
        text = Self.clean(try container.decode(String.self, forKey: .text))
        done = try container.decodeIfPresent(Bool.self, forKey: .done) ?? false
        // Tolérant : clé absente, nulle, vide, inconnue ou d'un autre type → `.none`.
        let rawPriority = (try? container.decodeIfPresent(String.self, forKey: .priority)) ?? nil
        priority = rawPriority.flatMap { TaskPriority(lenient: $0) } ?? .none
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(text, forKey: .text)
        try container.encode(done, forKey: .done)
        if priority != .none { try container.encode(priority, forKey: .priority) }
    }

    static func clean(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct ProjectEntry: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var path: String
    var tasks: [ProjectTaskItem]

    init(id: String = UUID().uuidString, name: String? = nil, path: String, tasks: [ProjectTaskItem] = []) {
        let normalized = Self.normalizePath(path)
        self.id = id
        self.path = normalized
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.name = trimmedName.isEmpty ? Self.defaultName(for: normalized) : trimmedName
        self.tasks = tasks
    }

    enum CodingKeys: String, CodingKey {
        case id, name, path, tasks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try container.decodeIfPresent(String.self, forKey: .id)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPath = try container.decode(String.self, forKey: .path)
        let normalized = Self.normalizePath(rawPath)
        let rawName = try container.decodeIfPresent(String.self, forKey: .name)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        id = (rawID?.isEmpty == false) ? rawID! : UUID().uuidString
        path = normalized
        name = (rawName?.isEmpty == false) ? rawName! : Self.defaultName(for: normalized)
        tasks = (try container.decodeIfPresent([ProjectTaskItem].self, forKey: .tasks) ?? [])
            .filter { !$0.text.isEmpty }
    }

    var pendingCount: Int { tasks.reduce(0) { $0 + ($1.done ? 0 : 1) } }
    var completedCount: Int { tasks.reduce(0) { $0 + ($1.done ? 1 : 0) } }

    /// Tâches ouvertes par importance décroissante, ordre d'origine à égalité (ne modifie pas `tasks.json`).
    var openTasks: [ProjectTaskItem] {
        tasks.enumerated()
            .filter { !$0.element.done }
            .sorted { lhs, rhs in
                let (l, r) = (lhs.element.priority.sortRank, rhs.element.priority.sortRank)
                return l != r ? l > r : lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// Tâches terminées dans leur ordre d'origine.
    var completedTasks: [ProjectTaskItem] { tasks.filter(\.done) }

    var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    static func normalizePath(_ raw: String) -> String {
        let expanded = (raw.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard !expanded.isEmpty else { return "" }
        let standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
        if standardized.count > 1 && standardized.hasSuffix("/") {
            return String(standardized.dropLast())
        }
        return standardized
    }

    static func defaultName(for path: String) -> String {
        let last = URL(fileURLWithPath: path).lastPathComponent
        return last.isEmpty || last == "/" ? path : last
    }
}

struct ProjectTasksDocument: Codable, Equatable {
    var projects: [ProjectEntry]

    init(projects: [ProjectEntry] = []) {
        self.projects = projects
    }
}

struct ScannedProject: Equatable, Sendable {
    let name: String
    let path: String
}

enum ProjectImportResult: Equatable, Sendable {
    case imported(Int)
    case upToDate
    case notFound
}

/// Harnais dont on lit, en lecture seule, la liste des dossiers de travail.
enum ProjectSource: CaseIterable, Sendable {
    case t3, codex, claudeCode
}

/// Emplacements des sources (injectables pour les tests).
struct ProjectSourceLocations: Sendable {
    var t3Databases: [URL]
    var codexDirectory: URL
    var claudeConfig: URL

    static var standard: ProjectSourceLocations {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let userdata = home.appendingPathComponent(".t3/userdata", isDirectory: true)
        return ProjectSourceLocations(
            t3Databases: [userdata.appendingPathComponent("statev2.sqlite"),
                          userdata.appendingPathComponent("state.sqlite")],
            codexDirectory: home.appendingPathComponent(".codex", isDirectory: true),
            claudeConfig: home.appendingPathComponent(".claude.json"))
    }
}

/// Filtre commun aux sources : chemin absolu résolu (liens symboliques suivis), dossier existant, hors dossier
/// personnel, racine, composants cachés et zones système ou temporaires.
struct ProjectScanFilter: Sendable {
    let home: String
    let excludedRoots: [String]
    var requireExistingDirectory = true

    init(home: String, excludedRoots: [String], requireExistingDirectory: Bool = true) {
        self.home = Self.canonical(home)
        self.excludedRoots = excludedRoots.map(Self.canonical)
        self.requireExistingDirectory = requireExistingDirectory
    }

    static var standard: ProjectScanFilter {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ProjectScanFilter(home: home, excludedRoots: [home + "/Library", "/tmp", "/private", "/var"])
    }

    /// Chemin absolu, liens symboliques résolus, sans `..` ni slash final.
    static func canonical(_ raw: String) -> String {
        let path = URL(fileURLWithPath: raw).resolvingSymlinksInPath().standardizedFileURL.path
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Renvoie le chemin résolu s'il est retenu, sinon nil.
    func accept(_ raw: String) -> String? {
        let expanded = (raw.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        let path = Self.canonical(expanded)
        guard path != "/", path != home else { return nil }
        // Composants cachés testés avant et après résolution : un lien vers un dossier caché est rejeté.
        for candidate in [path, ProjectEntry.normalizePath(expanded)]
        where candidate.split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
            return nil
        }
        for root in excludedRoots where path == root || path.hasPrefix(root + "/") { return nil }
        if requireExistingDirectory {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
        }
        return path
    }
}

private func openReadOnly(_ url: URL) -> OpaquePointer? {
    var database: OpaquePointer?
    guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
        sqlite3_close(database)
        return nil
    }
    sqlite3_busy_timeout(database, 500)
    return database
}

/// Prépare la première requête acceptée. `.failure(.schema)` : schéma différent (SQLITE_ERROR partout) ;
/// `.failure(.unreadable)` : base occupée, protégée ou corrompue.
private enum PrepareFailure: Error { case schema, unreadable }

private func prepareFirst(_ database: OpaquePointer?, _ queries: [String]) -> Result<OpaquePointer, PrepareFailure> {
    for query in queries {
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(database, query, -1, &statement, nil)
        if code == SQLITE_OK, let statement { return .success(statement) }
        sqlite3_finalize(statement)
        // Seule une erreur de schéma autorise la requête de repli ; BUSY, READONLY, NOTADB… rendent la source illisible.
        if code != SQLITE_ERROR { return .failure(.unreadable) }
    }
    return .failure(.schema)
}

/// Lit les lignes d'une requête ; nil si un `step` ne renvoie ni ROW ni DONE (lecture partielle).
private func readRows(_ statement: OpaquePointer, _ map: (OpaquePointer) -> ScannedProject?) -> [ScannedProject]? {
    var results: [ScannedProject] = []
    var seen = Set<String>()
    while true {
        let code = sqlite3_step(statement)
        if code == SQLITE_DONE { return results }
        guard code == SQLITE_ROW else { return nil }
        if let item = map(statement), seen.insert(item.path).inserted { results.append(item) }
    }
}

/// Lit en lecture seule la liste des projets enregistrés par T3 Code (`~/.t3/userdata/statev2.sqlite` ou `state.sqlite`).
enum T3ProjectScanner {
    static func locateDatabase(candidates: [URL]) -> URL? {
        candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func scan(databaseURLs: [URL] = ProjectSourceLocations.standard.t3Databases,
                     filter: ProjectScanFilter = .standard) -> [ScannedProject]? {
        guard let url = locateDatabase(candidates: databaseURLs),
              let database = openReadOnly(url) else {
            return nil
        }
        defer { sqlite3_close(database) }

        let queries = [
            """
            SELECT title, workspace_root FROM projection_projects
            WHERE deleted_at IS NULL AND (archived_at IS NULL OR archived_at = '')
            ORDER BY pinned_at IS NULL, updated_at DESC
            """,
            """
            SELECT title, workspace_root FROM projection_projects
            WHERE deleted_at IS NULL
            ORDER BY updated_at DESC
            """,
        ]
        switch prepareFirst(database, queries) {
        case .failure(.unreadable): return nil
        case .failure(.schema): return []
        case .success(let statement):
            defer { sqlite3_finalize(statement) }
            return readRows(statement) { row in
                guard let pathPtr = sqlite3_column_text(row, 1),
                      let normalized = filter.accept(String(cString: pathPtr)) else { return nil }
                let title = sqlite3_column_text(row, 0).map { String(cString: $0) } ?? ""
                let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = cleanedTitle.isEmpty ? ProjectEntry.defaultName(for: normalized) : cleanedTitle
                return ScannedProject(name: name, path: normalized)
            }
        }
    }
}

/// Lit en lecture seule les dossiers de travail des fils Codex (`~/.codex/state_N.sqlite`, table `threads`).
enum CodexProjectScanner {
    /// Fichier `state_N.sqlite` de plus haut numéro (comparaison numérique : `state_10` > `state_5`).
    static func locateDatabase(directory: URL) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let numbered = names.compactMap { name -> (Int, String)? in
            guard name.hasPrefix("state_"), name.hasSuffix(".sqlite"),
                  let number = Int(name.dropFirst("state_".count).dropLast(".sqlite".count)) else { return nil }
            return (number, name)
        }
        guard let best = numbered.max(by: { $0.0 < $1.0 }) else { return nil }
        return directory.appendingPathComponent(best.1)
    }

    static func scan(directory: URL = ProjectSourceLocations.standard.codexDirectory,
                     filter: ProjectScanFilter = .standard) -> [ScannedProject]? {
        guard let url = locateDatabase(directory: directory),
              let database = openReadOnly(url) else {
            return nil
        }
        defer { sqlite3_close(database) }

        let query = """
        SELECT cwd, MAX(updated_at) AS last FROM threads
        WHERE COALESCE(archived, 0) = 0 AND cwd IS NOT NULL
        GROUP BY cwd ORDER BY last DESC
        """
        switch prepareFirst(database, [query]) {
        case .failure(.unreadable): return nil
        case .failure(.schema): return []
        case .success(let statement):
            defer { sqlite3_finalize(statement) }
            return readRows(statement) { row in
                guard let pathPtr = sqlite3_column_text(row, 0),
                      let normalized = filter.accept(String(cString: pathPtr)) else { return nil }
                return ScannedProject(name: ProjectEntry.defaultName(for: normalized), path: normalized)
            }
        }
    }
}

/// Lit en lecture seule les clés de l'objet `projects` de `~/.claude.json` (chemins absolus de dossiers).
enum ClaudeCodeProjectScanner {
    /// Valeur ignorée : seules les clés comptent, le contenu (potentiellement sensible) n'est pas conservé.
    private struct Ignored: Decodable {
        init(from decoder: Decoder) throws {}
    }

    private struct Config: Decodable {
        let projects: [String: Ignored]?
    }

    static func scan(configURL: URL = ProjectSourceLocations.standard.claudeConfig,
                     filter: ProjectScanFilter = .standard) -> [ScannedProject]? {
        guard FileManager.default.fileExists(atPath: configURL.path) else { return nil }
        guard let data = try? Data(contentsOf: configURL),
              let config = try? JSONDecoder().decode(Config.self, from: data),
              let projects = config.projects else {
            return []
        }
        var seen = Set<String>()
        var results: [ScannedProject] = []
        for key in projects.keys.sorted() {
            guard let normalized = filter.accept(key), seen.insert(normalized).inserted else { continue }
            results.append(ScannedProject(name: ProjectEntry.defaultName(for: normalized), path: normalized))
        }
        return results
    }
}

extension ProjectSource {
    /// nil si la source est absente ou illisible.
    func scan(locations: ProjectSourceLocations, filter: ProjectScanFilter) -> [ScannedProject]? {
        switch self {
        case .t3: return T3ProjectScanner.scan(databaseURLs: locations.t3Databases, filter: filter)
        case .codex: return CodexProjectScanner.scan(directory: locations.codexDirectory, filter: filter)
        case .claudeCode: return ClaudeCodeProjectScanner.scan(configURL: locations.claudeConfig, filter: filter)
        }
    }

    /// Scan synchrone, sans état, à exécuter hors thread principal. nil quand aucune source n'est disponible.
    static func scanAll(_ sources: [ProjectSource] = ProjectSource.allCases,
                        locations: ProjectSourceLocations = .standard,
                        filter: ProjectScanFilter = .standard) -> [ScannedProject]? {
        var found = false
        var merged: [ScannedProject] = []
        var seen = Set<String>()
        for source in sources {
            guard let scanned = source.scan(locations: locations, filter: filter) else { continue }
            found = true
            for item in scanned where seen.insert(item.path).inserted { merged.append(item) }
        }
        return found ? merged : nil
    }
}

@MainActor
final class ProjectTasksStore: ObservableObject {
    static let fileName = "tasks.json"

    @Published private(set) var projects: [ProjectEntry] = []
    @Published var selectedProjectID: String?
    @Published private(set) var isScanning = false

    let fileURL: URL
    private var lastLoadedSignature: FileSignature?

    private struct FileSignature: Equatable {
        let modified: Date?
        let size: UInt64?
    }

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? AppIdentity.dataDirectory.appendingPathComponent(Self.fileName)
        reload(force: true)
    }

    var selectedProject: ProjectEntry? {
        guard let id = selectedProjectID else { return sortedProjects.first }
        return projects.first { $0.id == id } ?? sortedProjects.first
    }

    /// Ordre d'affichage : le plus de tâches ouvertes en haut, ordre d'origine à égalité (ne modifie pas `tasks.json`).
    var sortedProjects: [ProjectEntry] {
        projects.enumerated()
            .sorted { lhs, rhs in
                let (l, r) = (lhs.element.pendingCount, rhs.element.pendingCount)
                return l != r ? l > r : lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    var totalPendingCount: Int {
        projects.reduce(0) { $0 + $1.pendingCount }
    }

    func reloadIfChanged() {
        reload(force: false)
    }

    func reload(force: Bool = true) {
        let signature = currentSignature()
        if !force && signature == lastLoadedSignature { return }
        lastLoadedSignature = signature

        guard let data = try? Data(contentsOf: fileURL),
              let doc = try? JSONDecoder().decode(ProjectTasksDocument.self, from: data) else {
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                if !projects.isEmpty { projects = [] }
                selectedProjectID = nil
            }
            return
        }

        let deduplicated = Self.deduplicate(doc.projects)
        if projects != deduplicated { projects = deduplicated }
        ensureValidSelection()
    }

    @discardableResult
    func addProject(path: String, name: String? = nil) -> ProjectEntry? {
        let normalized = ProjectEntry.normalizePath(path)
        guard !normalized.isEmpty else { return nil }
        if let existing = projects.first(where: { $0.path == normalized }) {
            selectedProjectID = existing.id
            return existing
        }
        let entry = ProjectEntry(name: name, path: normalized)
        projects.append(entry)
        selectedProjectID = entry.id
        save()
        return entry
    }

    func renameProject(id: String, name: String) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, projects[index].name != trimmed else { return }
        projects[index].name = trimmed
        save()
    }

    func removeProject(id: String) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        projects.remove(at: index)
        ensureValidSelection()
        save()
    }

    @discardableResult
    func addTask(projectID: String, text: String, priority: TaskPriority = .none) -> ProjectTaskItem? {
        let cleaned = ProjectTaskItem.clean(text)
        guard !cleaned.isEmpty,
              let index = projects.firstIndex(where: { $0.id == projectID }) else { return nil }
        let item = ProjectTaskItem(text: cleaned, priority: priority)
        projects[index].tasks.append(item)
        save()
        return item
    }

    func toggleTask(projectID: String, taskID: String) {
        guard let pIndex = projects.firstIndex(where: { $0.id == projectID }),
              let tIndex = projects[pIndex].tasks.firstIndex(where: { $0.id == taskID }) else { return }
        projects[pIndex].tasks[tIndex].done.toggle()
        save()
    }

    /// Remplace le texte d'une tâche ; false (sans écriture) si le texte nettoyé est vide, inchangé ou la cible inconnue.
    @discardableResult
    func updateTask(projectID: String, taskID: String, text: String) -> Bool {
        let cleaned = ProjectTaskItem.clean(text)
        guard !cleaned.isEmpty,
              let pIndex = projects.firstIndex(where: { $0.id == projectID }),
              let tIndex = projects[pIndex].tasks.firstIndex(where: { $0.id == taskID }),
              projects[pIndex].tasks[tIndex].text != cleaned else { return false }
        projects[pIndex].tasks[tIndex].text = cleaned
        save()
        return true
    }

    /// Change l'importance d'une tâche ; false (sans écriture) si la cible est inconnue ou la valeur inchangée.
    @discardableResult
    func setTaskPriority(projectID: String, taskID: String, priority: TaskPriority) -> Bool {
        reloadIfChanged()
        guard let pIndex = projects.firstIndex(where: { $0.id == projectID }),
              let tIndex = projects[pIndex].tasks.firstIndex(where: { $0.id == taskID }),
              projects[pIndex].tasks[tIndex].priority != priority else { return false }
        projects[pIndex].tasks[tIndex].priority = priority
        save()
        return true
    }

    func deleteTask(projectID: String, taskID: String) {
        guard let pIndex = projects.firstIndex(where: { $0.id == projectID }) else { return }
        let before = projects[pIndex].tasks.count
        projects[pIndex].tasks.removeAll { $0.id == taskID }
        guard projects[pIndex].tasks.count != before else { return }
        save()
    }

    func clearCompleted(projectID: String) {
        guard let pIndex = projects.firstIndex(where: { $0.id == projectID }) else { return }
        let before = projects[pIndex].tasks.count
        projects[pIndex].tasks.removeAll { $0.done }
        guard projects[pIndex].tasks.count != before else { return }
        save()
    }

    /// Fusionne sans doublon (par chemin résolu) un résultat de scan ; `.notFound` si aucune source n'existait (nil).
    @discardableResult
    func merge(_ scanned: [ScannedProject]?) -> ProjectImportResult {
        guard let scanned else { return .notFound }
        reloadIfChanged()
        var existingPaths = Set(projects.map { ProjectScanFilter.canonical($0.path) })
        var added = 0
        for item in scanned where existingPaths.insert(ProjectScanFilter.canonical(item.path)).inserted {
            projects.append(ProjectEntry(name: item.name, path: item.path))
            added += 1
        }
        if added > 0 {
            ensureValidSelection()
            save()
            return .imported(added)
        }
        return .upToDate
    }

    /// Variante synchrone (tests) : scan puis fusion sur le thread courant.
    @discardableResult
    func importProjects(from sources: [ProjectSource] = ProjectSource.allCases,
                        locations: ProjectSourceLocations = .standard,
                        filter: ProjectScanFilter = .standard) -> ProjectImportResult {
        merge(ProjectSource.scanAll(sources, locations: locations, filter: filter))
    }

    /// Scan hors thread principal (SQLite, disque), fusion ensuite sur le main actor. nil si un scan est déjà en cours.
    func scanProjects(from sources: [ProjectSource] = ProjectSource.allCases,
                      locations: ProjectSourceLocations = .standard,
                      filter: ProjectScanFilter = .standard) async -> ProjectImportResult? {
        guard !isScanning else { return nil }
        isScanning = true
        defer { isScanning = false }
        let scanned = await Task.detached(priority: .userInitiated) {
            ProjectSource.scanAll(sources, locations: locations, filter: filter)
        }.value
        return merge(scanned)
    }

    @discardableResult
    func importFromT3(databaseURL: URL? = nil, filter: ProjectScanFilter = .standard) -> ProjectImportResult {
        var locations = ProjectSourceLocations.standard
        if let databaseURL { locations.t3Databases = [databaseURL] }
        return importProjects(from: [.t3], locations: locations, filter: filter)
    }

    private func ensureValidSelection() {
        if let current = selectedProjectID, projects.contains(where: { $0.id == current }) {
            return
        }
        selectedProjectID = sortedProjects.first?.id
    }

    private func currentSignature() -> FileSignature? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path) else { return nil }
        return FileSignature(modified: attrs[.modificationDate] as? Date,
                             size: (attrs[.size] as? NSNumber)?.uint64Value)
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(ProjectTasksDocument(projects: projects)) else { return }
        let files = FileManager.default
        do {
            try files.createDirectory(at: fileURL.deletingLastPathComponent(),
                                      withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            try data.write(to: fileURL, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            lastLoadedSignature = currentSignature()
        } catch {
            return
        }
    }

    private static func deduplicate(_ entries: [ProjectEntry]) -> [ProjectEntry] {
        var seen = Set<String>()
        var result: [ProjectEntry] = []
        for entry in entries where !entry.path.isEmpty {
            if seen.insert(entry.path).inserted {
                result.append(entry)
            }
        }
        return result
    }
}
