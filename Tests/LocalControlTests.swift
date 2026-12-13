// Pilotage des modèles locaux : analyse des réponses, détection du type, requêtes, refus des adresses non locales.
// Aucun accès réseau : les réponses du serveur sont simulées.

import Foundation

@main
enum LocalControlTests {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ name: String, line: UInt = #line) {
        if !condition {
            failures += 1
            print("ÉCHEC ligne \(line) : \(name)")
        }
    }

    static func body(_ request: LocalControlRequest) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]) ?? [:]
    }

    static func fake(_ routes: [String: String]) -> (URL) async -> Data? {
        { url in routes[url.path].map { Data($0.utf8) } }
    }

    static func main() async {
        L10n.override = .fr
        let base = URL(string: "http://127.0.0.1:9999")!

        // Analyse
        expect(LocalServerControl.parseOllamaTags(Data(#"{"models":[{"name":"a:1"},{"model":"b:2"},{"name":""}]}"#.utf8)) == ["a:1", "b:2"],
               "tags Ollama")
        expect(LocalServerControl.parseOllamaTags(Data(#"{"data":[]}"#.utf8)) == nil, "tags : format étranger refusé")
        let lm = #"{"models":[{"type":"llm","key":"qwen/q","size_bytes":1000,"loaded_instances":[{"id":"qwen/q"},{"id":"qwen/q:2"}]},{"type":"llm","key":"gemma","loaded_instances":[]},{"type":"decision","key":"x","loaded_instances":[]}]}"#
        let lmItems = LocalServerControl.parseLMStudio(Data(lm.utf8))
        expect(lmItems?.count == 2 && lmItems?[0].state == .loaded && lmItems?[0].instanceIDs == ["qwen/q", "qwen/q:2"]
               && lmItems?[0].memoryBytes == 1000 && lmItems?[1].state == .available, "LM Studio")
        expect(LocalServerControl.parseLMStudio(Data(#"{"models":[{"key":"k"}]}"#.utf8)) == nil, "LM Studio exige loaded_instances")
        let router = #"{"data":[{"id":"a","status":{"value":"loaded"}},{"id":"b","status":{"value":"unloaded"}},{"id":"c","status":{"value":"loading"}},{"id":"d","status":{"value":"sleeping"}},{"id":"e","status":{"value":"downloading"}}]}"#
        let routerItems = LocalServerControl.parseRouter(Data(router.utf8))
        expect(routerItems?.map(\.name) == ["a", "b", "c", "d"]
               && routerItems?.map(\.state) == [.loaded, .available, .loading, .loaded], "routeur llama-server")
        expect(LocalServerControl.parseRouter(Data(#"{"data":[{"id":"m"}]}"#.utf8)) == nil, "sans status : pas un routeur")

        // Détection
        let ollama = await LocalServerControl.inspect(base: base, get: fake([
            "/api/ps": #"{"models":[{"name":"a:1","size_vram":5}]}"#,
            "/api/tags": #"{"models":[{"name":"a:1"},{"name":"b:2"}]}"#,
        ]))
        expect(ollama.kind == .ollama && ollama.models.map(\.name) == ["a:1", "b:2"]
               && ollama.models.map(\.state) == [.loaded, .available], "détection Ollama")
        let lmInfo = await LocalServerControl.inspect(base: base, get: fake(["/api/v1/models": lm, "/v1/models": #"{"data":[{"id":"x"}]}"#]))
        expect(lmInfo.kind == .lmStudio && lmInfo.status != .idle, "détection LM Studio")
        let routerInfo = await LocalServerControl.inspect(base: base, get: fake(["/models": router, "/v1/models": router]))
        expect(routerInfo.kind == .llamaRouter, "détection routeur")
        let plain = await LocalServerControl.inspect(base: base, get: fake(["/v1/models": #"{"data":[{"id":"x"}]}"#]))
        expect(plain.kind == .openAI && plain.kind?.canControl == false && plain.status == .active([LocalModelItem(name: "x", state: .available)]),
               "endpoint OpenAI en lecture seule")
        let none = await LocalServerControl.inspect(base: base, get: fake([:]))
        expect(none == .offline, "hors ligne")
        let idleOllama = await LocalServerControl.inspect(base: base, get: fake(["/api/ps": #"{"models":[]}"#, "/api/tags": #"{"models":[{"name":"z"}]}"#]))
        expect(idleOllama.status == .idle && idleOllama.models.count == 1, "Ollama en veille garde ses modèles disponibles")

        // Requêtes
        let item = LocalModelItem(name: "a:1", state: .available)
        let load = LocalServerControl.requests(kind: .ollama, base: base, model: item, load: true)
        expect(load?.count == 1 && load?[0].url.path == "/api/generate" && body(load![0])["model"] as? String == "a:1"
               && body(load![0])["keep_alive"] as? String == "30m" && body(load![0])["prompt"] == nil, "chargement Ollama")
        let unload = LocalServerControl.requests(kind: .ollama, base: base, model: item, load: false)
        expect(unload.map { body($0[0])["keep_alive"] as? Int } == 0, "déchargement Ollama : keep_alive 0")
        let lmLoad = LocalServerControl.requests(kind: .lmStudio, base: base, model: item, load: true)
        expect(lmLoad?[0].url.path == "/api/v1/models/load" && body(lmLoad![0])["model"] as? String == "a:1", "chargement LM Studio")
        let loadedLM = LocalModelItem(name: "q", state: .loaded, instanceIDs: ["i1", "i2"])
        let lmUnload = LocalServerControl.requests(kind: .lmStudio, base: base, model: loadedLM, load: false)
        expect(lmUnload?.count == 2 && lmUnload?[0].url.path == "/api/v1/models/unload"
               && lmUnload?.map({ body($0)["instance_id"] as? String }) == ["i1", "i2"], "déchargement LM Studio par instance")
        expect(LocalServerControl.requests(kind: .lmStudio, base: base, model: item, load: false) == nil, "LM Studio sans instance")
        let rLoad = LocalServerControl.requests(kind: .llamaRouter, base: base, model: item, load: true)
        let rUnload = LocalServerControl.requests(kind: .llamaRouter, base: base, model: item, load: false)
        expect(rLoad?[0].url.path == "/models/load" && body(rLoad![0])["model"] as? String == "a:1"
               && rUnload?[0].url.path == "/models/unload" && rUnload?[0].url.query == "wait=1", "routeur : chargement et déchargement")
        expect(LocalServerControl.requests(kind: .openAI, base: base, model: item, load: true) == nil, "OpenAI : pas de pilotage")

        // Refus des adresses non locales
        for raw in ["http://192.168.1.5:11434", "http://example.com", "https://127.0.0.1:11434", "http://localhost.evil.com",
                    "http://0.0.0.0:8080", "http://[::1]:8080"] {
            let url = URL(string: raw)!
            expect(!LocalServerControl.isLocal(url) && LocalServerControl.requests(kind: .ollama, base: url, model: item, load: true) == nil,
                   "adresse refusée : \(raw)")
        }
        expect(LocalServerControl.isLocal(URL(string: "http://localhost:1234")!), "localhost accepté")
        expect(await LocalServerControl.send(LocalControlRequest(url: URL(string: "http://example.com/x")!, body: Data())) == nil,
               "envoi refusé hors local")

        // Exécution
        nonisolated(unsafe) var sent: [String] = []
        let ok = await LocalServerControl.perform(lmUnload!, load: false) { request in sent.append(request.url.path); return 200 }
        expect(ok == nil && sent.count == 2, "exécution réussie")
        expect(await LocalServerControl.perform(lmUnload!, load: true, send: { _ in 500 }) == "Échec du chargement", "échec court")
        expect(await LocalServerControl.perform(lmUnload!, load: false, send: { _ in 401 }) == "Accès refusé par le serveur", "401")
        expect(await LocalServerControl.perform(lmUnload!, load: false, send: { _ in nil }) == "Serveur injoignable", "injoignable")

        // Application à ouvrir
        expect(LocalServerApp.guess(baseURL: "http://127.0.0.1:11434", lastKind: nil)?.name == "Ollama", "port Ollama")
        expect(LocalServerApp.guess(baseURL: "http://127.0.0.1:1234", lastKind: nil)?.name == "LM Studio", "port LM Studio")
        expect(LocalServerApp.guess(baseURL: "http://127.0.0.1:8080", lastKind: nil) == nil, "llama-server : pas d'application")
        expect(LocalServerApp.guess(baseURL: "http://127.0.0.1:8080", lastKind: .ollama)?.name == "Ollama", "type connu d'abord")
        expect(LocalServerApp.installedURL(baseURL: "http://127.0.0.1:11434", lastKind: nil, locate: { _ in nil }) == nil, "app absente")

        print(failures == 0 ? "Modèles locaux : tous les tests passent" : "Modèles locaux : \(failures) échec(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
