// Tests du stockage centralisé des tâches par projet, du décodage tolérant (agents) et du scan SQLite T3 Code.

import Foundation
import SQLite3

@main
@MainActor
enum ProjectTasksTests {
    static var failures = 0

    static func expect(_ condition: Bool, _ name: String, line: UInt = #line) {
        if !condition {
            failures += 1
            print("ÉCHEC ligne \(line) : \(name)")
        }
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("bief-tasks-tests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let tasksFile = root.appendingPathComponent("tasks.json")
        let store = ProjectTasksStore(fileURL: tasksFile)
        expect(store.projects.isEmpty, "store vide sans fichier")

        // 1. Ajout, déduplication et persistance 0600
        let p1 = store.addProject(path: "/tmp/MonProjet/")
        expect(p1 != nil, "projet ajouté")
        expect(p1?.name == "MonProjet", "nom déduit du dossier")
        expect(p1?.path == "/tmp/MonProjet", "slash final normalisé")

        let dup = store.addProject(path: "/tmp/MonProjet")
        expect(dup?.id == p1?.id && store.projects.count == 1, "pas de doublon sur le même chemin")

        let t1 = store.addTask(projectID: p1!.id, text: "  Corriger\nbug  ")
        expect(t1?.text == "Corriger bug", "nettoyage retours à la ligne et espaces")
        expect(store.addTask(projectID: p1!.id, text: "   ") == nil, "tâche vide refusée")
        let t2 = store.addTask(projectID: p1!.id, text: "Tester build")
        expect(t2 != nil && store.totalPendingCount == 2, "deux tâches ouvertes")

        let attrs = try fm.attributesOfItem(atPath: tasksFile.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        expect(perms == 0o600, "permissions 0600 sur tasks.json")

        // 2. Toggle, nettoyage terminées, renommage
        store.toggleTask(projectID: p1!.id, taskID: t1!.id)
        expect(store.totalPendingCount == 1, "une tâche restante après coche")
        store.clearCompleted(projectID: p1!.id)
        expect(store.projects[0].tasks.count == 1 && store.projects[0].tasks[0].text == "Tester build",
               "nettoyage des tâches terminées")
        store.renameProject(id: p1!.id, name: "Bief")
        expect(store.projects[0].name == "Bief", "renommage du projet")

        // 3. Décodage tolérant pour fichier édité par un agent (sans id, sans done, sans name)
        let agentJSON = """
        {
          "projects": [
            {
              "path": "/tmp/AgentProj",
              "tasks": [
                { "text": "Ajouter tests" },
                { "text": "Déjà fait", "done": true },
                { "text": "   " }
              ]
            }
          ]
        }
        """
        try Data(agentJSON.utf8).write(to: tasksFile, options: .atomic)
        store.reload(force: true)
        expect(store.projects.count == 1, "rechargement externe")
        expect(store.projects[0].name == "AgentProj", "nom déduit quand omis par un agent")
        expect(store.projects[0].tasks.count == 2, "tâche vide filtrée au décodage")
        expect(store.projects[0].tasks[0].done == false && !store.projects[0].tasks[0].id.isEmpty,
               "id généré et done=false par défaut")
        expect(store.projects[0].tasks[1].done == true, "done=true préservé")

        // 4. Scan SQLite T3 Code (lecture seule, filtres deleted/archived, ordre pinned/updated)
        let dirA = root.appendingPathComponent("Alpha")
        let dirB = root.appendingPathComponent("Beta")
        let dirDeleted = root.appendingPathComponent("Deleted")
        let dirArchived = root.appendingPathComponent("Archived")
        for d in [dirA, dirB, dirDeleted, dirArchived] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }

        let dbURL = root.appendingPathComponent("statev2.sqlite")
        try createMockT3DB(at: dbURL, rows: [
            ("p1", "Alpha App", dirA.path, "2026-12-01", nil, nil, nil),
            ("p2", "Beta Pinned", dirB.path, "2026-11-01", "2026-12-02", nil, nil),
            ("p3", "Deleted", dirDeleted.path, "2026-12-05", nil, "2026-12-05", nil),
            ("p4", "Archived", dirArchived.path, "2026-12-05", nil, nil, "2026-12-05"),
            ("p5", "Missing", root.appendingPathComponent("Absent").path, "2026-12-06", nil, nil, nil),
        ])

        let scanned = T3ProjectScanner.scan(databaseURL: dbURL, requireExistingDirectory: true)
        expect(scanned?.count == 2, "filtre supprimés, archivés et dossiers absents")
        expect(scanned?.first?.name == "Beta Pinned" && scanned?.last?.name == "Alpha App",
               "projets épinglés en tête")

        let import1 = store.importFromT3(databaseURL: dbURL, requireExistingDirectory: true)
        expect(import1 == .imported(2), "import initial de 2 projets T3")
        let import2 = store.importFromT3(databaseURL: dbURL, requireExistingDirectory: true)
        expect(import2 == .upToDate, "second import idempotent")
        let missing = store.importFromT3(databaseURL: root.appendingPathComponent("nope.sqlite"))
        expect(missing == .notFound, "base T3 absente signalée proprement")

        if failures > 0 {
            print("\(failures) échec(s)")
            exit(1)
        }
        print("OK · tâches par projet et scan T3")
    }

    private static func createMockT3DB(
        at url: URL,
        rows: [(String, String, String, String, String?, String?, String?)]
    ) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else {
            sqlite3_close(db)
            throw NSError(domain: "ProjectTasksTests", code: 1)
        }
        defer { sqlite3_close(db) }

        let schema = """
        CREATE TABLE projection_projects (
            project_id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            workspace_root TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            pinned_at TEXT,
            deleted_at TEXT,
            archived_at TEXT
        );
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "ProjectTasksTests", code: 2)
        }

        let insert = """
        INSERT INTO projection_projects (project_id, title, workspace_root, updated_at, pinned_at, deleted_at, archived_at)
        VALUES (?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, insert, -1, &stmt, nil) == SQLITE_OK else {
            throw NSError(domain: "ProjectTasksTests", code: 3)
        }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func bind(_ index: Int32, _ value: String?) {
            if let value {
                sqlite3_bind_text(stmt, index, value, -1, transient)
            } else {
                sqlite3_bind_null(stmt, index)
            }
        }

        for row in rows {
            sqlite3_reset(stmt)
            bind(1, row.0)
            bind(2, row.1)
            bind(3, row.2)
            bind(4, row.3)
            bind(5, row.4)
            bind(6, row.5)
            bind(7, row.6)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw NSError(domain: "ProjectTasksTests", code: 4)
            }
        }
    }
}
