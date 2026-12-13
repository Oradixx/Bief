import AppKit
import SwiftUI

@MainActor
private final class ConnectionsSheetState: ObservableObject {
    @Published var editing: CustomProviderConfig?
}

struct ConnectionsView: View {
    @AppStorage("welcomed") private var welcomed = false
    @ObservedObject private var languageStore = LanguageStore.shared
    @ObservedObject var accounts: Accounts
    let finish: () -> Void
    @ObservedObject private var customStore = CustomProviderStore.shared
    @StateObject private var sheet = ConnectionsSheetState()
    @ObservedObject private var keyPrompt = OpenRouterKeyPrompt.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.tr("Tes fournisseurs", en: "Your providers")).font(.title2.bold())
                Spacer()
                if !welcomed {
                    Picker(L10n.tr("Langue", en: "Language"), selection: $languageStore.language) {
                        ForEach(AppLanguage.allCases) { Text($0.name).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityLabel(L10n.tr("Langue", en: "Language"))
                }
                Button {
                    sheet.editing = CustomProviderConfig(id: "", name: "", kind: .jsonFile, path: "")
                } label: {
                    Label(L10n.tr("Ajouter…", en: "Add…"), systemImage: "plus")
                }.help(L10n.tr("Ajouter un fournisseur personnalisé (fichier JSON ou script local)", en: "Add a custom provider (JSON file or local script)"))
                Button { accounts.discover(); accounts.monitored.forEach(accounts.refresh) } label: {
                    Label(L10n.tr("Rechercher", en: "Scan"), systemImage: "arrow.clockwise")
                }.help(L10n.tr("Rechercher les clients installés et relire les quotas suivis", en: "Scan for installed clients and refresh tracked quotas"))
            }
            Text(L10n.tr("Choisis les quotas à suivre dans la barre des menus. \(AppIdentity.name) utilise la session du client officiel pour chaque fournisseur activé.", en: "Choose the quotas to track in the menu bar. \(AppIdentity.name) uses your session in the official client for each enabled provider."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if accounts.clients.isEmpty {
                        Label(L10n.tr("Aucun client détecté sur ce Mac", en: "No clients found on this Mac"), systemImage: "magnifyingglass").font(.headline)
                        Text(L10n.tr("Installe le client de ton fournisseur, puis clique sur Rechercher. Si tu l’as déjà installé ailleurs, utilise « Choisir l’exécutable… » dans son menu.", en: "Install your provider’s client, then click Scan. If you already installed it elsewhere, choose “Choose executable…” from its menu."))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(accounts.orderedProviders.filter { accounts.clients[$0] != nil || accounts.enabled.contains($0) }) { row($0) }
                    let others = accounts.orderedProviders.filter { accounts.clients[$0] == nil && !accounts.enabled.contains($0) }
                    if !others.isEmpty {
                        if accounts.clients.isEmpty { ForEach(others) { row($0) } }
                        else {
                            DisclosureGroup(L10n.tr("Autres fournisseurs", en: "Other providers")) {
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
                    Text(L10n.tr("Une fois cette fenêtre fermée, clique sur l’icône dans la barre des menus.", en: "After closing this window, click the icon in the menu bar."))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(accounts.enabled.isEmpty ? L10n.tr("Plus tard", en: "Later") : L10n.tr("Terminer", en: "Done"), action: finish)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)

        .sheet(isPresented: $keyPrompt.requested) {
            OpenRouterKeySheet(saved: {
                accounts.discover()
                if let p = Provider(rawValue: OpenRouterProvider.id), accounts.enabled.contains(p) { accounts.refresh(p) }
            }, close: { keyPrompt.requested = false })
        }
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
                if let url = p.installURL { Link(L10n.tr("Installer le client", en: "Install client"), destination: url) }
            } else if !accounts.enabled.contains(p) {
                Button(L10n.tr("Suivre le quota", en: "Track quota")) { accounts.follow(p) }
            } else {
                switch accounts.states[p] ?? .idle {
                case .signedOut:
                    if accounts.canConnect(p) { Button(L10n.tr("Se connecter…", en: "Sign in…")) { accounts.connect(p) } }
                case .failed:
                    if accounts.canConnect(p) { Button(L10n.tr("Se connecter…", en: "Sign in…")) { accounts.connect(p) } }
                    Button { accounts.refresh(p) } label: { Image(systemName: "arrow.clockwise") }
                        .help(L10n.tr("Réessayer le relevé", en: "Retry quota check")).accessibilityLabel(L10n.tr("Réessayer le relevé", en: "Retry quota check"))
                case .idle:
                    Button(L10n.tr("Vérifier", en: "Check")) { accounts.refresh(p) }
                case .loading:
                    ProgressView().controlSize(.small)
                case .ready:
                    if accounts.primary == p {
                        Label(L10n.tr("Principal", en: "Primary"), systemImage: "checkmark").font(.caption)
                    } else { Button(L10n.tr("Définir comme principal", en: "Set as primary")) { accounts.select(p) } }
                }
            }
            Menu {
                if accounts.clients[p] != nil {
                    if accounts.canConnect(p), p.rawValue != OpenRouterProvider.id { Button(L10n.tr("Se connecter avec le client…", en: "Sign in with client…")) { accounts.connect(p) } }
                    if accounts.enabled.contains(p) {
                        Button(L10n.tr("Vérifier la connexion", en: "Check connection")) { accounts.refresh(p) }
                        Button(L10n.tr("Définir comme principal", en: "Set as primary")) { accounts.select(p) }
                    }
                }
                if p.rawValue == OpenRouterProvider.id {
                    Button(L10n.tr("Clé API…", en: "API key…")) { keyPrompt.requested = true }
                }
                if p.builtin != nil { Button(L10n.tr("Choisir l’exécutable…", en: "Choose executable…")) { accounts.choosePath(for: p) } }
                if p.isCustom, let config = customStore.config(id: p.rawValue) {
                    Button(L10n.tr("Modifier…", en: "Edit…")) { sheet.editing = config }
                    Button(L10n.tr("Supprimer", en: "Remove"), role: .destructive) {
                        if accounts.enabled.contains(p) { accounts.stop(p) }
                        customStore.remove(id: p.rawValue)
                        accounts.discover()
                    }
                }
                if accounts.enabled.contains(p) {
                    Divider()
                    Button(L10n.tr("Arrêter le suivi", en: "Stop tracking")) { accounts.stop(p) }
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(L10n.tr("Options de \(p.name)", en: "Options for \(p.name)"))
        }
        .padding(.vertical, 4)
    }
}

struct LibraryLinks: View {
    @ObservedObject private var languageStore = LanguageStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L10n.tr("Tu cherches un outil ou un skill ?", en: "Looking for a tool or skill?"))
                .font(.subheadline)
            HStack(spacing: 14) {
                Link(destination: URL(string: "https://oradixx.github.io/AI-library/")!) {
                    Label(L10n.tr("Explorer AI Library", en: "Explore AI Library"), systemImage: "arrow.up.right")
                }
                Link(destination: URL(string: "https://oradixx.github.io/AI-library/#rayon=Skills")!) {
                    Label(L10n.tr("Voir les skills", en: "Browse skills"), systemImage: "arrow.up.right")
                }
            }
            .font(.caption)
        }
    }
}

@MainActor
private final class CustomProviderDraft: ObservableObject {
    enum TestStatus {
        case available(Int), signedOut, failed(String)

        var text: String {
            switch self {
            case .available(let count):
                let suffix = count > 1 ? "s" : ""
                return L10n.tr("OK · \(count) limite\(suffix)", en: "OK · \(count) limit\(suffix)")
            case .signedOut:
                return L10n.tr("OK · État « déconnecté » reçu", en: "OK · Received signed-out status")
            case .failed(let message):
                return message
            }
        }

        var ok: Bool {
            if case .failed = self { return false }
            return true
        }
    }

    @Published var name: String
    @Published var kind: CustomProviderConfig.SourceKind
    @Published var path: String
    @Published var testing = false
    @Published var testMessage: TestStatus?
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
        panel.prompt = L10n.tr("Choisir", en: "Choose")
        panel.message = kind == .jsonFile
            ? L10n.tr("Choisis le fichier JSON de quotas.", en: "Choose the quota JSON file.")
            : L10n.tr("Choisis le script ou l’exécutable local.", en: "Choose the local script or executable.")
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
                testMessage = .available(reading.limits.count)
            case .signedOut, .signedOutKeepingReading:
                testMessage = .signedOut
            case .failed(let message):
                testMessage = .failed(message)
            }
        }
    }
}

private struct CustomProviderEditor: View {
    @ObservedObject private var languageStore = LanguageStore.shared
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
            Text(draft.id.isEmpty ? L10n.tr("Nouveau fournisseur", en: "New provider") : L10n.tr("Modifier le fournisseur", en: "Edit provider")).font(.title3.bold())
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.tr("Nom affiché", en: "Display name")).font(.caption).foregroundStyle(.secondary)
                TextField(L10n.tr("Ex. Mon fournisseur", en: "e.g. My provider"), text: $draft.name).textFieldStyle(.roundedBorder)
                    .accessibilityLabel(L10n.tr("Nom affiché", en: "Display name"))
            }
            Picker("Source", selection: $draft.kind) {
                ForEach(CustomProviderConfig.SourceKind.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            VStack(alignment: .leading, spacing: 4) {
                Text(draft.kind == .jsonFile ? L10n.tr("Fichier JSON", en: "JSON file") : L10n.tr("Script ou exécutable", en: "Script or executable"))
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField(draft.kind == .jsonFile ? "~/quotas.json" : "~/bin/quota.sh", text: $draft.path)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel(draft.kind == .jsonFile ? L10n.tr("Chemin du fichier JSON", en: "JSON file path") : L10n.tr("Chemin du script exécutable", en: "Executable script path"))
                    Button(L10n.tr("Choisir…", en: "Choose…")) { draft.browse() }
                }
            }
            DisclosureGroup(L10n.tr("Format JSON attendu", en: "Expected JSON format")) {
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
                        Button(draft.copiedExample ? L10n.tr("Copié", en: "Copied") : L10n.tr("Copier l’exemple", en: "Copy example")) {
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
                Button(L10n.tr("Tester", en: "Test")) { draft.runTest() }
                    .disabled(draft.testing || draft.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if draft.testing { ProgressView().controlSize(.small) }
                Spacer()
                Button(L10n.tr("Annuler", en: "Cancel"), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Enregistrer", en: "Save")) { save(draft.config()) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.canSave)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
