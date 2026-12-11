import AppKit
import SwiftUI

@MainActor
private final class ConnectionsSheetState: ObservableObject {
    @Published var editing: CustomProviderConfig?
}

struct ConnectionsView: View {
    @AppStorage("welcomed") private var welcomed = false
    @ObservedObject var accounts: Accounts
    let finish: () -> Void
    @ObservedObject private var customStore = CustomProviderStore.shared
    @StateObject private var sheet = ConnectionsSheetState()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Tes fournisseurs").font(.title2.bold())
                Spacer()
                Button {
                    sheet.editing = CustomProviderConfig(id: "", name: "", kind: .jsonFile, path: "")
                } label: {
                    Label("Ajouter…", systemImage: "plus")
                }.help("Ajouter un fournisseur personnalisé (fichier JSON ou script local)")
                Button { accounts.discover(); accounts.monitored.forEach(accounts.refresh) } label: {
                    Label("Rechercher", systemImage: "arrow.clockwise")
                }.help("Rechercher les clients installés et relire les quotas suivis")
            }
            Text("Choisis les quotas à suivre dans la barre des menus. \(AppIdentity.name) utilise la session du client officiel pour chaque fournisseur activé.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if accounts.clients.isEmpty {
                        Label("Aucun client détecté sur ce Mac", systemImage: "magnifyingglass").font(.headline)
                        Text("Installe le client de ton fournisseur, puis clique sur Rechercher. Si tu l’as déjà installé ailleurs, utilise « Choisir l’exécutable… » dans son menu.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(accounts.orderedProviders.filter { accounts.clients[$0] != nil || accounts.enabled.contains($0) }) { row($0) }
                    let others = accounts.orderedProviders.filter { accounts.clients[$0] == nil && !accounts.enabled.contains($0) }
                    if !others.isEmpty {
                        if accounts.clients.isEmpty { ForEach(others) { row($0) } }
                        else {
                            DisclosureGroup("Autres fournisseurs") {
                                VStack(spacing: 12) { ForEach(others) { row($0) } }.padding(.top, 8)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(2)
            }
            Divider()
            LibraryLinks()
            if let error = accounts.actionError {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
            if !welcomed {
                HStack {
                    Text("Une fois cette fenêtre fermée, clique sur l’icône dans la barre des menus.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(accounts.enabled.isEmpty ? "Plus tard" : "Terminer", action: finish)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .sheet(item: $sheet.editing) { config in
            CustomProviderEditor(initial: config) { saved in
                let isNew = config.id.isEmpty
                let stored = customStore.save(saved)
                accounts.discover()
                if let p = Provider(rawValue: stored.id) {
                    if isNew, accounts.clients[p] != nil { accounts.follow(p) }
                    else if accounts.enabled.contains(p) { accounts.refresh(p) }
                }
                sheet.editing = nil
            } cancel: {
                sheet.editing = nil
            }
        }
    }

    private func row(_ p: Provider) -> some View {
        let reading = accounts.readings[p]?.value
        let badge = p.planBadge(in: reading)
        return HStack(spacing: 10) {
            ProviderLogo(provider: p, size: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(p.name).font(.headline)
                    if let badge { PlanBadge(text: badge) }
                }
                if !(accounts.isReady(p) && badge != nil && reading?.plan != nil) {
                    Text(accounts.status(p)).foregroundStyle(.secondary).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if accounts.clients[p] == nil {
                if let url = p.installURL { Link("Installer le client", destination: url) }
            } else if !accounts.enabled.contains(p) {
                Button("Suivre le quota") { accounts.follow(p) }
            } else {
                switch accounts.states[p] ?? .idle {
                case .signedOut:
                    if accounts.canConnect(p) { Button("Se connecter…") { accounts.connect(p) } }
                case .failed:
                    if accounts.canConnect(p) { Button("Se connecter…") { accounts.connect(p) } }
                    Button { accounts.refresh(p) } label: { Image(systemName: "arrow.clockwise") }
                        .help("Réessayer le relevé").accessibilityLabel("Réessayer le relevé")
                case .idle:
                    Button("Vérifier") { accounts.refresh(p) }
                case .loading:
                    ProgressView().controlSize(.small)
                case .ready:
                    if accounts.primary == p {
                        Label("Principal", systemImage: "checkmark").font(.caption)
                    } else { Button("Définir comme principal") { accounts.select(p) } }
                }
            }
            Menu {
                if accounts.clients[p] != nil {
                    if accounts.canConnect(p) { Button("Se connecter avec le client…") { accounts.connect(p) } }
                    if accounts.enabled.contains(p) {
                        Button("Vérifier la connexion") { accounts.refresh(p) }
                        Button("Définir comme principal") { accounts.select(p) }
                    }
                }
                if p.builtin != nil { Button("Choisir l’exécutable…") { accounts.choosePath(for: p) } }
                if p.isCustom, let config = customStore.config(id: p.rawValue) {
                    Button("Modifier…") { sheet.editing = config }
                    Button("Supprimer", role: .destructive) {
                        if accounts.enabled.contains(p) { accounts.stop(p) }
                        customStore.remove(id: p.rawValue)
                        accounts.discover()
                    }
                }
                if accounts.enabled.contains(p) {
                    Divider()
                    Button("Arrêter le suivi") { accounts.stop(p) }
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Options de \(p.name)")
        }
        .padding(.vertical, 4)
    }
}

struct LibraryLinks: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Tu cherches un outil ou un skill ?")
                .font(.subheadline)
            HStack(spacing: 14) {
                Link(destination: URL(string: "https://oradixx.github.io/AI-library/")!) {
                    Label("Explorer AI Library", systemImage: "arrow.up.right")
                }
                Link(destination: URL(string: "https://oradixx.github.io/AI-library/#rayon=Skills")!) {
                    Label("Voir les skills", systemImage: "arrow.up.right")
                }
            }
            .font(.caption)
        }
    }
}

@MainActor
private final class CustomProviderDraft: ObservableObject {
    @Published var name: String
    @Published var kind: CustomProviderConfig.SourceKind
    @Published var path: String
    @Published var testing = false
    @Published var testMessage: (text: String, ok: Bool)?
    @Published var copiedExample = false

    let id: String

    init(config: CustomProviderConfig) {
        id = config.id
        name = config.name
        kind = config.kind
        path = config.path
    }

    var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func config() -> CustomProviderConfig {
        CustomProviderConfig(id: id, name: name, kind: kind, path: path)
    }

    func browse() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = kind == .jsonFile
            ? "Choisis le fichier JSON de quotas."
            : "Choisis le script ou l’exécutable local."
        if panel.runModal() == .OK, let url = panel.url {
            path = url.path
            testMessage = nil
        }
    }

    func runTest() {
        guard !testing else { return }
        testing = true
        testMessage = nil
        let snapshot = config()
        Task {
            let result = await CustomProviderStore.test(snapshot)
            testing = false
            switch result {
            case .available(let reading):
                let count = reading.limits.count
                testMessage = ("OK · \(count) limite\(count > 1 ? "s" : "")", true)
            case .signedOut, .signedOutKeepingReading:
                testMessage = ("OK · État « déconnecté » reçu", true)
            case .failed(let message):
                testMessage = (message, false)
            }
        }
    }
}

private struct CustomProviderEditor: View {
    @StateObject private var draft: CustomProviderDraft
    let save: (CustomProviderConfig) -> Void
    let cancel: () -> Void

    init(initial: CustomProviderConfig, save: @escaping (CustomProviderConfig) -> Void, cancel: @escaping () -> Void) {
        _draft = StateObject(wrappedValue: CustomProviderDraft(config: initial))
        self.save = save
        self.cancel = cancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.id.isEmpty ? "Nouveau fournisseur" : "Modifier le fournisseur").font(.title3.bold())
            VStack(alignment: .leading, spacing: 4) {
                Text("Nom affiché").font(.caption).foregroundStyle(.secondary)
                TextField("Ex. Mon fournisseur", text: $draft.name).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Nom affiché")
            }
            Picker("Source", selection: $draft.kind) {
                ForEach(CustomProviderConfig.SourceKind.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            VStack(alignment: .leading, spacing: 4) {
                Text(draft.kind == .jsonFile ? "Fichier JSON" : "Script ou exécutable")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField(draft.kind == .jsonFile ? "~/quotas.json" : "~/bin/quota.sh", text: $draft.path)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel(draft.kind == .jsonFile ? "Chemin du fichier JSON" : "Chemin du script exécutable")
                    Button("Choisir…") { draft.browse() }
                }
            }
            DisclosureGroup("Format JSON attendu") {
                VStack(alignment: .leading, spacing: 6) {
                    ScrollView {
                        Text(CustomProviderParser.exampleJSON)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 200)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                    HStack {
                        Button(draft.copiedExample ? "Copié" : "Copier l’exemple") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(CustomProviderParser.exampleJSON, forType: .string)
                            draft.copiedExample = true
                        }
                        .controlSize(.small)
                        Spacer()
                    }
                }
                .padding(.top, 4)
            }
            .font(.caption)
            if let status = draft.testMessage {
                Text(status.text).font(.caption).foregroundStyle(status.ok ? Color.green : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Tester") { draft.runTest() }
                    .disabled(draft.testing || draft.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if draft.testing { ProgressView().controlSize(.small) }
                Spacer()
                Button("Annuler", action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Enregistrer") { save(draft.config()) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.canSave)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
