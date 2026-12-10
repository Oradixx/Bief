import SwiftUI

struct ConnectionsView: View {
    @ObservedObject var accounts: Accounts
    let finish: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Tes fournisseurs").font(.title2.bold())
                Spacer()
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
            HStack {
                Text("Une fois cette fenêtre fermée, clique sur l’icône dans la barre des menus.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(accounts.enabled.isEmpty ? "Plus tard" : "Terminer", action: finish)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }

    private func row(_ p: Provider) -> some View {
        HStack(spacing: 10) {
            ProviderLogo(provider: p, size: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.headline)
                Text(accounts.status(p)).foregroundStyle(.secondary).font(.caption).fixedSize(horizontal: false, vertical: true)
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
