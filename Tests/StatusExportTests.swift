// Export status.json : schéma stable, budget et modèles locaux exclus par défaut, permissions, écriture atomique.

import Foundation

@main
@MainActor
enum StatusExportTests {
    static var failures = 0
    static func expect(_ condition: Bool, _ name: String, line: UInt = #line) {
        if !condition { failures += 1; print("ÉCHEC ligne \(line) : \(name)") }
    }

    static func main() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = Date(timeIntervalSince1970: 1_800_003_600)
        let reading = Reading(plan: "Pro", limits: [
            Quota(id: "5h", title: "Session", used: 42, reset: reset, weekly: false),
            Quota.counter(id: "req", title: "Requêtes", value: "127 requêtes"),
        ])
        let payment = UsageJournal.Payment(amount: 240, currency: "EUR", annual: true, plan: "Pro")
        let server = LocalServerConfig(name: "Ollama", baseURL: "http://127.0.0.1:11434")
        let servers = [(config: server, status: LocalServerStatus.active([LocalModelItem(name: "qwen", state: .loaded)]))]

        // Schéma stable : octet pour octet.
        let base = StatusSnapshot(app: "Bief", generatedAt: now, providers: [
            .init(id: "claude", name: "Claude", state: "ready", plan: "Pro", readAt: now,
                  windows: StatusExport.windows(of: reading)),
            .init(id: "codex", name: "Codex", state: "signedOut", plan: nil, readAt: nil, windows: []),
        ])
        let json = String(decoding: try StatusExport.encode(base), as: UTF8.self)
        let expected = """
        {
          "app" : "Bief",
          "generatedAt" : "2027-01-15T08:00:00Z",
          "providers" : [
            {
              "id" : "claude",
              "name" : "Claude",
              "plan" : "Pro",
              "readAt" : "2027-01-15T08:00:00Z",
              "state" : "ready",
              "windows" : [
                {
                  "id" : "5h",
                  "resetsAt" : "2027-01-15T09:00:00Z",
                  "title" : "Session",
                  "usedPercent" : 42,
                  "weekly" : false
                },
                {
                  "id" : "req",
                  "title" : "Requêtes",
                  "weekly" : false
                }
              ]
            },
            {
              "id" : "codex",
              "name" : "Codex",
              "state" : "signedOut",
              "windows" : [

              ]
            }
          ],
          "version" : 1
        }
        """
        expect(json == expected, "schéma stable\n\(json)")
        expect(StatusExport.read(from: URL(fileURLWithPath: "/nonexistent")) == nil, "fichier absent")
        expect((try? StatusExport.decode(Data(json.utf8))) == base, "relecture identique")

        // Budget et modèles locaux : absents par défaut, ni montant ni URL ni chemin.
        expect(!json.contains("budget") && !json.contains("localModels"), "rien d'optionnel par défaut")
        expect(!json.contains("127.0.0.1") && !json.contains("/" + "Users" + "/") && !json.contains("127 requêtes"), "pas de fuite")
        let defaults = UserDefaults(suiteName: "bief-status-test-\(UUID().uuidString)")!
        expect(StatusOptions(defaults) == StatusOptions(enabled: true, includeBudget: false, includeLocalModels: false),
               "réglages par défaut")
        defaults.set(true, forKey: StatusOptions.budgetKey)
        expect(StatusOptions(defaults).includeBudget, "case budget")

        var full = base
        full.budget = StatusExport.budget(["claude": payment])
        full.localModels = StatusExport.localServers(servers)
        let fullJSON = String(decoding: try StatusExport.encode(full), as: UTF8.self)
        expect(fullJSON.contains("\"monthly\" : 20"), "budget mensuel inclus sur demande")
        expect(fullJSON.contains("\"models\" : [\n        \"qwen\""), "modèles locaux inclus sur demande")
        expect(!fullJSON.contains("127.0.0.1"), "jamais l'adresse du serveur")

        // Écriture : 0600, dossier 0700, pas de reste temporaire, remplacement atomique.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("bief-status-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent(StatusExport.fileName)
        try StatusExport.write(Data(json.utf8), to: file)
        try StatusExport.write(try StatusExport.encode(full), to: file)
        func mode(_ url: URL) -> Int {
            ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int ?? -1) & 0o777
        }
        expect(mode(file) == 0o600, "fichier en 0600 (\(mode(file)))")
        expect(mode(directory) == 0o700, "dossier en 0700 (\(mode(directory)))")
        expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [StatusExport.fileName], "aucun .tmp")
        expect(StatusExport.read(from: file) != nil, "relecture du fichier")
        try Data("pas du JSON".utf8).write(to: file)
        expect(StatusExport.read(from: file) == nil && StatusCommand.output(file: file).code == 1, "fichier illisible : code 1")

        // Chaque édition a son dossier : il suit l'identifiant du bundle.
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        expect(AppIdentity.dataDirectory.deletingLastPathComponent() == support, "dans Application Support")
        expect(StatusCommand.requested(["Bief", "--json"]) && !StatusCommand.requested(["Bief"]), "option --json")

        if failures == 0 { print("OK · export status.json") } else { exit(1) }
    }
}
