// Liste de tâches par projet stockée localement dans un fichier JSON centralisé (lisible et éditable par les agents),
// avec import optionnel en lecture seule des projets T3 Code.

import Foundation
import SQLite3

struct ProjectTaskItem: Codable, Equatable, Identifiable {
    var id: String
    var text: String
    var done: Bool

    init(id: String = UUID().uuidString, text: String, done: Bool = false) {
        self.id = id
        self.text = Self.clean(text)
        self.done = done
    }

    enum CodingKeys: String, CodingKey {
        case id, text, done
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try container.decodeIfPresent(String.self, forKey: .id)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        id = (rawID?.isEmpty == false) ? rawID! : UUID().uuidString
        text = Self.clean(try container.decode(String.self, forKey: .text))
        done = try container.decodeIfPresent(Bool.self, forKey: .done) ?? false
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

struct T3ScannedProject: Equatable {
    let name: String
    let path: String
}

enum T3ImportResult: Equatable {
    case imported(Int)
    case upToDate
    case notFound
}

/// Lit en lecture seule la liste des projets enregistrés par T3 Code (`~/.t3/userdata/statev2.sqlite` ou `state.sqlite`).
enum T3ProjectScanner {
    static var defaultDatabaseURLs: [URL] {
        let userdata = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".t3/userdata", isDirectory: true)
        return [
            userdata.appendingPathComponent("statev2.sqlite"),
            userdata.appendingPathComponent("state.sqlite"),
        ]
    }

    static func locateDatabase(candidates: [URL] = defaultDatabaseURLs) -> URL? {
        candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func scan(databaseURL: URL? = nil, requireExistingDirectory: Bool = true) -> [T3ScannedProject]? {
        guard let url = databaseURL ?? locateDatabase(),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }

        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(database)
            return nil
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 500)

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

        var statement: OpaquePointer?
        var prepared = false
        for query in queries {
            if sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK {
                prepared = true
                break
            }
            sqlite3_finalize(statement)
            statement = nil
        }
        guard prepared, let statement else { return [] }
        defer { sqlite3_finalize(statement) }

        var seen = Set<String>()
        var results: [T3ScannedProject] = []
        let files = FileManager.default

        while sqlite3_step(statement) == SQLITE_ROW {
            guard let pathPtr = sqlite3_column_text(statement, 1) else { continue }
            let normalized = ProjectEntry.normalizePath(String(cString: pathPtr))
            guard !normalized.isEmpty, !seen.contains(normalized) else { continue }
            if requireExistingDirectory {
                var isDir: ObjCBool = false
                guard files.fileExists(atPath: normalized, isDirectory: &isDir), isDir.boolValue else { continue }
            }
            let title = sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? ""
            let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = cleanedTitle.isEmpty ? ProjectEntry.defaultName(for: normalized) : cleanedTitle
            seen.insert(normalized)
            results.append(T3ScannedProject(name: name, path: normalized))
        }
        return results
    }
}

@MainActor
final class ProjectTasksStore: ObservableObject {
    static let fileName = "tasks.json"

    @Published private(set) var projects: [ProjectEntry] = []
    @Published var selectedProjectID: String?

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
        guard let id = selectedProjectID else { return projects.first }
        return projects.first { $0.id == id } ?? projects.first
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
    func addTask(projectID: String, text: String) -> ProjectTaskItem? {
        let cleaned = ProjectTaskItem.clean(text)
        guard !cleaned.isEmpty,
              let index = projects.firstIndex(where: { $0.id == projectID }) else { return nil }
        let item = ProjectTaskItem(text: cleaned)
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

    @discardableResult
    func importFromT3(databaseURL: URL? = nil, requireExistingDirectory: Bool = true) -> T3ImportResult {
        reloadIfChanged()
        guard let scanned = T3ProjectScanner.scan(databaseURL: databaseURL,
                                                  requireExistingDirectory: requireExistingDirectory) else {
            return .notFound
        }
        var existingPaths = Set(projects.map(\.path))
        var added = 0
        for item in scanned {
            guard !existingPaths.contains(item.path) else { continue }
            projects.append(ProjectEntry(name: item.name, path: item.path))
            existingPaths.insert(item.path)
            added += 1
        }
        if added > 0 {
            ensureValidSelection()
            save()
            return .imported(added)
        }
        return .upToDate
    }

    private func ensureValidSelection() {
        if let current = selectedProjectID, projects.contains(where: { $0.id == current }) {
            return
        }
        selectedProjectID = projects.first?.id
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
