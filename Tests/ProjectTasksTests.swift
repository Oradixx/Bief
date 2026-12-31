// Tests du stockage centralisé des tâches par projet, du décodage tolérant (agents), du tri et des scans T3 Code, Codex et Claude Code.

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

        // Modification d'une tâche : persistance, nettoyage, refus sans écriture
        let tid = t2!.id
        let persisted = { ProjectTasksStore(fileURL: tasksFile).projects[0].tasks[0] }
        expect(store.updateTask(projectID: p1!.id, taskID: tid, text: "Tester la publication"), "tâche modifiée")
        expect(persisted().text == "Tester la publication" && persisted().id == tid && !persisted().done,
               "modification persistée avec id et état conservés")
        expect(store.updateTask(projectID: p1!.id, taskID: tid, text: "  Relire\r\nle\ncode\rfinal \n"),
               "modification avec retours à la ligne")
        expect(persisted().text == "Relire le code final", "retours à la ligne et espaces nettoyés")
        let before = try Data(contentsOf: tasksFile)
        expect(!store.updateTask(projectID: p1!.id, taskID: tid, text: ""), "texte vide refusé")
        expect(!store.updateTask(projectID: p1!.id, taskID: tid, text: " \n\t "), "texte blanc refusé")
        expect(!store.updateTask(projectID: p1!.id, taskID: tid, text: " Relire le code final "), "texte inchangé")
        expect(!store.updateTask(projectID: "inconnu", taskID: tid, text: "x"), "projet inconnu")
        expect(!store.updateTask(projectID: p1!.id, taskID: "inconnu", text: "x"), "tâche inconnue")
        let after = try Data(contentsOf: tasksFile)
        expect(store.projects[0].tasks[0].text == "Relire le code final" && after == before,
               "refus sans modification")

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

        // Dossier personnel fictif et zones système neutralisées : le dossier temporaire est sous /var.
        let filter = ProjectScanFilter(home: root.appendingPathComponent("home").path, excludedRoots: [])
        let scanned = T3ProjectScanner.scan(databaseURLs: [dbURL], filter: filter)
        expect(scanned?.count == 2, "filtre supprimés, archivés et dossiers absents")
        expect(scanned?.first?.name == "Beta Pinned" && scanned?.last?.name == "Alpha App",
               "projets épinglés en tête")

        let import1 = store.importFromT3(databaseURL: dbURL, filter: filter)
        expect(import1 == .imported(2), "import initial de 2 projets T3")
        let import2 = store.importFromT3(databaseURL: dbURL, filter: filter)
        expect(import2 == .upToDate, "second import idempotent")
        let missing = store.importFromT3(databaseURL: root.appendingPathComponent("nope.sqlite"))
        expect(missing == .notFound, "base T3 absente signalée proprement")

        // 5. Tri : le plus de tâches ouvertes en haut, ordre d'origine à égalité
        let sortFile = root.appendingPathComponent("sort/tasks.json")
        let sortStore = ProjectTasksStore(fileURL: sortFile)
        let sa = sortStore.addProject(path: "/tmp/SortA")!
        let sb = sortStore.addProject(path: "/tmp/SortB")!
        let sc = sortStore.addProject(path: "/tmp/SortC")!
        let sd = sortStore.addProject(path: "/tmp/SortD")!
        for _ in 0..<2 { sortStore.addTask(projectID: sc.id, text: "x") }
        sortStore.addTask(projectID: sb.id, text: "x")
        sortStore.addTask(projectID: sd.id, text: "x")
        let done = sortStore.addTask(projectID: sa.id, text: "fait")!
        sortStore.toggleTask(projectID: sa.id, taskID: done.id)
        expect(sortStore.sortedProjects.map(\.name) == ["SortC", "SortB", "SortD", "SortA"],
               "tri par tâches ouvertes décroissant, stable à égalité (terminées non comptées)")
        expect(sortStore.projects.map(\.name) == ["SortA", "SortB", "SortC", "SortD"], "ordre stocké inchangé")
        sortStore.selectedProjectID = nil
        expect(sortStore.selectedProject?.name == "SortC", "sélection par défaut = premier projet trié")

        // 6. Scan Codex : fil archivé et chemin caché ignorés, tri par activité récente, schéma inconnu toléré
        let dirCodexOld = root.appendingPathComponent("CodexOld")
        let dirCodexNew = root.appendingPathComponent("CodexNew")
        let dirCodexArchived = root.appendingPathComponent("CodexArchived")
        let dirHidden = root.appendingPathComponent(".hidden/Proj")
        for d in [dirCodexOld, dirCodexNew, dirCodexArchived, dirHidden] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        let codexDir = root.appendingPathComponent("codex")
        try fm.createDirectory(at: codexDir, withIntermediateDirectories: true)
        // state_5 (trompeur) existe et est valide mais state_10 doit gagner : tri numérique, pas lexicographique.
        try createMockCodexDB(at: codexDir.appendingPathComponent("state_5.sqlite"), rows: [(dirDeleted.path, 99, 0)])
        try createMockCodexDB(at: codexDir.appendingPathComponent("state_10.sqlite"), rows: [
            (dirCodexOld.path, 10, 0),
            (dirCodexOld.path, 5, 0),
            (dirCodexNew.path, 30, 0),
            (dirCodexArchived.path, 50, 1),
            (dirHidden.path, 60, 0),
            (root.appendingPathComponent("Absent").path, 70, 0),
        ])
        let codex = CodexProjectScanner.scan(directory: codexDir, filter: filter)
        expect(codex?.map(\.name) == ["CodexNew", "CodexOld"],
               "Codex : state_10 > state_5 (numérique), archivé/caché/absent ignorés, tri par updated_at")
        expect(CodexProjectScanner.scan(directory: root.appendingPathComponent("aucun"), filter: filter) == nil,
               "Codex absent renvoie nil")
        let badCodexDir = root.appendingPathComponent("codex-bad")
        try fm.createDirectory(at: badCodexDir, withIntermediateDirectories: true)
        try createMockT3DB(at: badCodexDir.appendingPathComponent("state_1.sqlite"), rows: [])
        expect(CodexProjectScanner.scan(directory: badCodexDir, filter: filter)?.isEmpty == true,
               "Codex : schéma différent renvoie []")

        // 7. Scan Claude Code (~/.claude.json) et filtre commun
        let dirClaude = root.appendingPathComponent("ClaudeProj")
        try fm.createDirectory(at: dirClaude, withIntermediateDirectories: true)
        let claudeJSON = root.appendingPathComponent("claude.json")
        let claudeObject: [String: Any] = [
            "numStartups": 3,
            "projects": [
                dirClaude.path: ["allowedTools": []],
                dirCodexNew.path: [String: Any](),
                dirHidden.path: [String: Any](),
                "/": [String: Any](),
                root.appendingPathComponent("Absent").path: [String: Any](),
            ],
        ]
        try JSONSerialization.data(withJSONObject: claudeObject).write(to: claudeJSON)
        let claude = ClaudeCodeProjectScanner.scan(configURL: claudeJSON, filter: filter)
        expect(Set(claude?.map(\.name) ?? []) == ["ClaudeProj", "CodexNew"], "Claude Code : clés valides seulement")
        expect(ClaudeCodeProjectScanner.scan(configURL: root.appendingPathComponent("nope.json"), filter: filter) == nil,
               "Claude Code absent renvoie nil")
        let strict = ProjectScanFilter(home: dirClaude.path, excludedRoots: [dirCodexOld.path])
        let sous = dirCodexOld.appendingPathComponent("sous")
        try fm.createDirectory(at: sous, withIntermediateDirectories: true)
        expect(strict.accept(dirClaude.path) == nil, "dossier personnel exclu")
        expect(strict.accept(dirCodexOld.path) == nil, "racine exclue elle-même")
        expect(strict.accept(sous.path) == nil, "sous une racine exclue (dossier réel)")
        expect(filter.accept("CodexOld") == nil && filter.accept("") == nil, "chemin relatif ou vide rejeté")
        let linkHidden = root.appendingPathComponent("lien-cache")
        try fm.createSymbolicLink(at: linkHidden, withDestinationURL: dirHidden)
        expect(filter.accept(linkHidden.path) == nil, "lien symbolique vers un dossier caché rejeté")
        let linkOK = root.appendingPathComponent("lien-claude")
        try fm.createSymbolicLink(at: linkOK, withDestinationURL: dirClaude)
        expect(filter.accept(linkOK.path) == filter.accept(dirClaude.path) && filter.accept(linkOK.path) != nil,
               "lien symbolique résolu : même chemin que la cible (pas de doublon)")
        let linkExcluded = root.appendingPathComponent("lien-exclu")
        try fm.createSymbolicLink(at: linkExcluded, withDestinationURL: dirCodexOld)
        expect(strict.accept(linkExcluded.path) == nil, "lien symbolique vers une racine exclue rejeté")
        expect(ProjectScanFilter.standard.accept("/tmp") == nil && ProjectScanFilter.standard.accept("/var/log") == nil,
               "filtre standard : /tmp et /var exclus")

        // 8. Import multi-sources sans doublon (CodexNew présent chez Codex et Claude Code)
        let multiStore = ProjectTasksStore(fileURL: root.appendingPathComponent("multi/tasks.json"))
        let locations = ProjectSourceLocations(t3Databases: [root.appendingPathComponent("absent.sqlite")],
                                               codexDirectory: codexDir, claudeConfig: claudeJSON)
        expect(multiStore.importProjects(locations: locations, filter: filter) == .imported(3),
               "import Codex + Claude Code dédoublonné par chemin")
        expect(Set(multiStore.projects.map(\.path)).count == 3, "aucun doublon de chemin")
        expect(multiStore.importProjects(locations: locations, filter: filter) == .upToDate, "second import idempotent")
        // Un projet ajouté à la main via un lien symbolique n'est pas dupliqué par le scan.
        let linkStore = ProjectTasksStore(fileURL: root.appendingPathComponent("link/tasks.json"))
        linkStore.addProject(path: linkOK.path)
        expect(linkStore.merge([ScannedProject(name: "ClaudeProj", path: filter.accept(dirClaude.path)!)]) == .upToDate,
               "dédoublonnage sur chemin résolu")
        let none = ProjectSourceLocations(t3Databases: [], codexDirectory: root.appendingPathComponent("aucun"),
                                          claudeConfig: root.appendingPathComponent("nope.json"))
        expect(multiStore.importProjects(locations: none, filter: filter) == .notFound, "aucune source : notFound")

        // 9. Importance des tâches et regroupement des terminées
        let prioFile = root.appendingPathComponent("prio/tasks.json")
        let prioStore = ProjectTasksStore(fileURL: prioFile)
        let pp = prioStore.addProject(path: "/tmp/PrioProj")!
        func rawTasks() throws -> [[String: Any]] {
            let obj = try JSONSerialization.jsonObject(with: try Data(contentsOf: prioFile)) as? [String: Any]
            let list = obj?["projects"] as? [[String: Any]]
            return list?.first?["tasks"] as? [[String: Any]] ?? []
        }
        let a = prioStore.addTask(projectID: pp.id, text: "A normale")!
        expect(a.priority == .none, "priorité par défaut : none")
        expect(try rawTasks().first?["priority"] == nil, "priority omise du JSON quand none")
        let b = prioStore.addTask(projectID: pp.id, text: "B basse", priority: .low)!
        let c = prioStore.addTask(projectID: pp.id, text: "C haute", priority: .high)!
        let d = prioStore.addTask(projectID: pp.id, text: "D moyenne", priority: .medium)!
        let e = prioStore.addTask(projectID: pp.id, text: "E normale")!
        let f = prioStore.addTask(projectID: pp.id, text: "F terminée haute", priority: .high)!
        prioStore.toggleTask(projectID: pp.id, taskID: f.id)
        let rawByID = Dictionary(uniqueKeysWithValues: try rawTasks().compactMap { t -> (String, [String: Any])? in
            guard let id = t["id"] as? String else { return nil }
            return (id, t)
        })
        expect(rawByID[c.id]?["priority"] as? String == "high", "priority présente dans le JSON si définie")
        expect(rawByID[a.id]?["priority"] == nil, "priority absente du JSON pour une tâche normale")
        var proj = prioStore.projects.first { $0.id == pp.id }!
        expect(proj.openTasks.map(\.id) == [c.id, d.id, a.id, e.id, b.id], "tri high > medium > none > low, stable")
        expect(proj.tasks.map(\.id) == [a.id, b.id, c.id, d.id, e.id, f.id], "ordre stocké inchangé")
        expect(proj.completedTasks.map(\.id) == [f.id], "completedTasks : seulement les terminées")
        prioStore.toggleTask(projectID: pp.id, taskID: a.id)
        proj = prioStore.projects.first { $0.id == pp.id }!
        expect(proj.completedTasks.map(\.id) == [a.id, f.id], "terminées dans l'ordre d'origine")
        expect(!proj.openTasks.contains { $0.done }, "openTasks exclut les terminées")

        let prioBefore = try Data(contentsOf: prioFile)
        expect(!prioStore.setTaskPriority(projectID: pp.id, taskID: c.id, priority: .high), "priorité inchangée : false")
        expect(!prioStore.setTaskPriority(projectID: pp.id, taskID: "inconnu", priority: .low), "tâche inconnue : false")
        expect(!prioStore.setTaskPriority(projectID: "inconnu", taskID: c.id, priority: .low), "projet inconnu : false")
        expect(try Data(contentsOf: prioFile) == prioBefore, "aucune écriture si rien ne change")
        expect(prioStore.setTaskPriority(projectID: pp.id, taskID: c.id, priority: .low), "priorité modifiée : true")
        expect(ProjectTasksStore(fileURL: prioFile).projects.first?.tasks.first { $0.id == c.id }?.priority == .low,
               "priorité persistée")
        expect(prioStore.setTaskPriority(projectID: pp.id, taskID: c.id, priority: .none), "retour à none : true")
        let cRaw = try rawTasks().first { $0["id"] as? String == c.id }
        expect(cRaw?["priority"] == nil, "retour à none omet la clé priority du JSON")

        func decodePriority(_ raw: String?) throws -> TaskPriority {
            let field = raw.map { ", \"priority\": \($0)" } ?? ""
            let data = Data("{\"text\": \"x\"\(field)}".utf8)
            return try JSONDecoder().decode(ProjectTaskItem.self, from: data).priority
        }
        expect(try decodePriority(nil) == .none, "priority absente → none")
        expect(try decodePriority("null") == .none, "priority nulle → none")
        expect(try decodePriority("\"\"") == .none, "priority vide → none")
        expect(try decodePriority("\"bizarre\"") == .none, "priority inconnue → none")
        expect(try decodePriority("42") == .none, "priority nombre → none")
        expect(try decodePriority("true") == .none, "priority booléen → none")
        expect(try decodePriority("{}") == .none, "priority objet → none")
        expect(try decodePriority("[]") == .none, "priority tableau → none")
        for level in TaskPriority.allCases {
            expect(try decodePriority("\" \(level.rawValue.uppercased()) \"") == level, "valeur canonique \(level.rawValue)")
        }
        expect(try decodePriority("\"urgent\"") == .high, "alias urgent")
        expect(try decodePriority("\"critical\"") == .high, "alias critical")
        expect(try decodePriority("\"haute\"") == .high, "alias haute")
        expect(try decodePriority("\"normal\"") == .none, "alias normal")
        expect(try decodePriority("\"moyenne\"") == .medium, "alias moyenne")
        expect(try decodePriority("\"basse\"") == .low, "alias basse")
        expect(try decodePriority("\"faible\"") == .low, "alias faible")

        // 10. Aucune écriture n'écrase ce qu'un autre programme a mis dans tasks.json entre-temps
        let sharedFile = root.appendingPathComponent("shared/tasks.json")
        let shared = ProjectTasksStore(fileURL: sharedFile)
        let sp = shared.addProject(path: "/tmp/Shared")!
        func external(_ change: (inout [ProjectTaskItem]) -> Void) {
            let other = ProjectTasksStore(fileURL: sharedFile)
            var doc = ProjectTasksDocument(projects: other.projects)
            change(&doc.projects[0].tasks)
            try! JSONEncoder().encode(doc).write(to: sharedFile, options: .atomic)
        }
        func onDisk() -> [String] { ProjectTasksStore(fileURL: sharedFile).projects[0].tasks.map(\.text) }
        external { $0.append(ProjectTaskItem(id: "A", text: "agent 1")) }
        shared.addTask(projectID: sp.id, text: "app")
        expect(onDisk() == ["agent 1", "app"], "ajout : la tâche écrite ailleurs est gardée")
        external { $0.append(ProjectTaskItem(id: "B", text: "agent 2")) }
        shared.toggleTask(projectID: sp.id, taskID: "A")
        shared.renameProject(id: sp.id, name: "Partagé")
        expect(onDisk() == ["agent 1", "app", "agent 2"], "coche et renommage : rien de perdu")
        external { $0[0].done = false }
        shared.reload()
        external { $0[0].done = true }
        shared.toggleTask(projectID: sp.id, taskID: "A")
        expect(ProjectTasksStore(fileURL: sharedFile).projects[0].tasks[0].done, "déjà cochée ailleurs : reste cochée")
        shared.reload()
        external { $0[1].done = true }
        shared.clearCompleted(projectID: sp.id)
        expect(onDisk() == ["app", "agent 2"], "effacer les terminées : seulement celles affichées")
        shared.reload()
        external { $0.append(ProjectTaskItem(id: "C", text: "agent 3")) }
        shared.removeProject(id: sp.id)
        expect(shared.projects.count == 1 && onDisk().contains("agent 3"), "retrait refusé : tâche pas encore vue")
        external { $0[0].text = "modifiée ailleurs" }
        let appID = ProjectTasksStore(fileURL: sharedFile).projects[0].tasks[0].id
        expect(!shared.updateTask(projectID: sp.id, taskID: appID, text: "mon texte", expecting: "app"),
               "édition refusée si le texte a changé ailleurs")
        shared.reload()
        external { $0[0].text = "nouvelle version"; $0[0].done = true }
        let before10 = onDisk()
        shared.deleteTask(projectID: sp.id, taskID: appID)
        expect(onDisk() == before10, "suppression refusée : tâche modifiée ailleurs")
        shared.deleteTask(projectID: sp.id, taskID: appID)
        expect(onDisk().count == before10.count - 1, "supprimée une fois la nouvelle version affichée")
        shared.addTask(projectID: sp.id, text: "app")
        // Verrou impossible à ouvrir : rien n'est écrit.
        let lockPath = sharedFile.path + ".lock"
        try fm.removeItem(atPath: lockPath)
        try fm.createDirectory(atPath: lockPath, withIntermediateDirectories: true)
        expect(shared.addTask(projectID: sp.id, text: "sans verrou possible") == nil, "pas d'écriture sans verrou")
        try fm.removeItem(atPath: lockPath)
        // Écrivain sans verrou entre la relecture et l'écriture : on recommence.
        var interfered = false
        shared.beforeWrite = {
            guard !interfered else { return }
            interfered = true
            external { $0.append(ProjectTaskItem(id: "D", text: "sans verrou")) }
        }
        shared.addTask(projectID: sp.id, text: "après conflit")
        shared.beforeWrite = nil
        expect(onDisk().suffix(2) == ["sans verrou", "après conflit"], "écriture concurrente sans verrou gardée")

        // Entrées sans id (agent) : la cible reste la même d'une relecture à l'autre ; chemins en double réunis.
        try Data(#"{"projects":[{"path":"/tmp/Ids","tasks":[{"text":"x"},{"text":"x"}]},{"path":"/tmp/Ids","tasks":[{"text":"x","done":true},{"text":"y"}]}]}"#.utf8)
            .write(to: sharedFile, options: .atomic)
        shared.reload()
        expect(shared.projects[0].tasks.count == 4, "projets en double réunis sans perte")
        shared.toggleTask(projectID: shared.projects[0].id, taskID: shared.projects[0].tasks[1].id)
        expect(ProjectTasksStore(fileURL: sharedFile).projects[0].tasks.map(\.done) == [false, true, true, false],
               "tâche sans id cochée après relecture")

        // Fichier illisible : jamais remplacé.
        try Data("{ cassé".utf8).write(to: sharedFile, options: .atomic)
        let broken = ProjectTasksStore(fileURL: sharedFile)
        expect(broken.isFileUnreadable && broken.addProject(path: "/tmp/Autre") == nil, "fichier illisible signalé")
        expect(broken.merge([ScannedProject(name: "n", path: "/tmp/n")]) == .upToDate, "scan sans écriture")
        expect(shared.addTask(projectID: "auto:/tmp/Ids", text: "z") == nil, "ajout refusé")
        expect(try String(contentsOf: sharedFile, encoding: .utf8) == "{ cassé", "fichier illisible intact")

        // 11. Boîte de réception : 1 fichier .txt = 1 tâche, ni perdue ni doublée
        let inbox = root.appendingPathComponent("inbox")
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        let inboxStore = ProjectTasksStore(fileURL: root.appendingPathComponent("inbox-data/tasks.json"))
        let later = Date().addingTimeInterval(60)
        func drop(_ name: String, _ data: Data) throws -> URL {
            let url = inbox.appendingPathComponent(name)
            try data.write(to: url)
            return url
        }
        let ok = try drop("a.txt", Data("\u{FEFF}Acheter du pain\net du lait\n".utf8))
        let empty = try drop("vide.txt", Data(" \n".utf8))
        let big = try drop("gros.txt", Data(repeating: 65, count: TaskInbox.maxBytes + 1))
        let binary = try drop("binaire.txt", Data([0xFF, 0xFE, 0x00, 0xC3]))
        let locked = try drop("protege.txt", Data("secret".utf8))
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        let other = try drop("notes.md", Data("pas une tâche".utf8))
        let hidden = try drop(".syncthing.b.txt.tmp", Data("partiel".utf8))
        let link = inbox.appendingPathComponent("lien.txt")
        try fm.createSymbolicLink(at: link, withDestinationURL: other)
        expect(TaskInbox.scan(inbox)?.ready.isEmpty == true && TaskInbox.scan(inbox)?.rejected == 0,
               "fichiers tout juste écrits : attendre la fin de synchronisation")
        let scan = TaskInbox.scan(inbox, now: later)!
        expect(scan.ready.map(\.text) == ["Acheter du pain et du lait"] && scan.rejected == 4,
               "un fichier prêt ; vide, gros, binaire et protégé laissés")
        // Écriture impossible : le fichier reste.
        let inboxData = root.appendingPathComponent("inbox-data/tasks.json")
        try fm.createDirectory(at: inboxData.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ cassé".utf8).write(to: inboxData)
        expect(inboxStore.importInbox(scan, folder: inbox) == 0 && fm.fileExists(atPath: ok.path),
               "tasks.json illisible : fichier gardé")
        try fm.removeItem(at: inboxData)
        expect(inboxStore.importInbox(scan, folder: inbox) == 1 && !fm.fileExists(atPath: ok.path),
               "tâche enregistrée puis fichier retiré")
        expect([empty, big, binary, locked, other, hidden].allSatisfy { fm.fileExists(atPath: $0.path) },
               "les autres fichiers restent")
        // Arrêt entre l'enregistrement et le retrait : le même fichier revient, sans doublon.
        let again = try drop("c.txt", Data("Une fois".utf8))
        let first = TaskInbox.scan(inbox, now: later)!
        let kept = try Data(contentsOf: again)
        let date = try fm.attributesOfItem(atPath: again.path)[.modificationDate] as! Date
        inboxStore.importInbox(first, folder: inbox)
        try kept.write(to: again)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: again.path)
        let replay = TaskInbox.scan(inbox, now: later)!
        // La date réécrite par Foundation peut perdre des nanosecondes : rejouer le premier relevé suffit.
        expect(inboxStore.importInbox(first, folder: inbox) == 0, "même fichier rejoué : pas de doublon")
        inboxStore.importInbox(replay, folder: inbox)
        func copies() -> Int { inboxStore.projects.flatMap(\.tasks).filter { $0.text == "Une fois" }.count }
        expect(copies() == 1 && !fm.fileExists(atPath: again.path), "rejeu : une seule tâche, fichier retiré")
        try kept.write(to: again)
        try fm.setAttributes([.modificationDate: date.addingTimeInterval(-100)], ofItemAtPath: again.path)
        inboxStore.importInbox(TaskInbox.scan(inbox, now: later)!, folder: inbox)
        expect(copies() == 1, "resynchronisé avec une autre date : pas de doublon")
        let p = inboxStore.projects[0]
        inboxStore.toggleTask(projectID: p.id, taskID: p.tasks.first { $0.text == "Une fois" }!.id)
        try kept.write(to: again)
        inboxStore.importInbox(TaskInbox.scan(inbox, now: later)!, folder: inbox)
        expect(copies() == 2, "même nom et contenu après la coche : nouvelle tâche, rien de perdu")
        // Fichier modifié après la lecture : la nouvelle version reste dans la boîte.
        let changing = try drop("d.txt", Data("version 1".utf8))
        let stale = TaskInbox.scan(inbox, now: later)!
        try Data("version 2, plus longue".utf8).write(to: changing)
        inboxStore.importInbox(stale, folder: inbox)
        expect(fm.fileExists(atPath: changing.path), "modifié depuis la lecture : pas supprimé")
        expect(TaskInbox.scan(root.appendingPathComponent("absent")) == nil, "dossier introuvable signalé")
        let inboxProject = inboxStore.projects.first { $0.path == inbox.path || $0.path.hasSuffix("/inbox") }
        expect(inboxStore.projects.count == 1 && inboxProject?.tasks.first?.text == "Acheter du pain et du lait",
               "un seul projet « Boîte de réception »")
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path)

        if failures > 0 {
            print("\(failures) échec(s)")
            exit(1)
        }
        print("OK · tâches par projet, tri et scans T3, Codex, Claude Code")
    }

    private static func createMockCodexDB(at url: URL, rows: [(String, Int, Int)]) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else {
            sqlite3_close(db)
            throw NSError(domain: "ProjectTasksTests", code: 5)
        }
        defer { sqlite3_close(db) }
        var sql = "CREATE TABLE threads (id INTEGER PRIMARY KEY, cwd TEXT, updated_at INTEGER, archived INTEGER, title TEXT);"
        for row in rows {
            let cwd = row.0.replacingOccurrences(of: "'", with: "''")
            sql += "INSERT INTO threads (cwd, updated_at, archived, title) VALUES ('\(cwd)', \(row.1), \(row.2), 't');"
        }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "ProjectTasksTests", code: 6)
        }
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
