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
                    ForEach(Provider.allCases.filter { accounts.clients[$0] != nil || accounts.enabled.contains($0) }) { row($0) }
                    let others = Provider.allCases.filter { accounts.clients[$0] == nil && !accounts.enabled.contains($0) }
                    if !others.isEmpty {
                        if accounts.clients.isEmpty { ForEach(others) { row($0) } }
                        else {
                            DisclosureGroup("Autres fournisseurs") {
                                VStack(spacing: 12) { ForEach(others) { row($0) } }.padding(.top, 8)
                            }
                        }
                    }
                    ForEach(ExtensionSlots.settingsSections.indices, id: \.self) { index in
                        Divider()
                        ExtensionSlots.settingsSections[index]()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(2)
            }
            Divider()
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
        .padding(22)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 320, idealHeight: 390)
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
                        Label("Dans la barre", systemImage: "checkmark").font(.caption)
                    } else { Button("Afficher dans la barre") { accounts.select(p) } }
                }
            }
            Menu {
                if accounts.clients[p] != nil {
                    if accounts.canConnect(p) { Button("Se connecter avec le client…") { accounts.connect(p) } }
                    if accounts.enabled.contains(p) {
                        Button("Vérifier la connexion") { accounts.refresh(p) }
                        Button("Afficher dans la barre") { accounts.select(p) }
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

private struct PanelContentHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private final class PanelLayout: ObservableObject {
    @Published var height: CGFloat = 210
}

struct QuotasPanel: View {
    @StateObject private var layout = PanelLayout()
    @AppStorage("barStyle") private var barStyle = BarStyle.arc
    @ObservedObject var accounts: Accounts
    let configure: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(AppIdentity.name).font(.headline)
                Spacer()
                Button("Fournisseurs…", action: configure)
                Menu {
                    Button("Actualiser les quotas") { accounts.discover(); accounts.monitored.forEach(accounts.refresh) }
                    Picker("Style de la barre", selection: $barStyle) {
                        ForEach(BarStyle.allCases) { Text($0.name).tag($0) }
                    }
                    Divider()
                    Button("Quitter \(AppIdentity.name)") { NSApp.terminate(nil) }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Actions")
            }
            Divider()
            if accounts.monitored.isEmpty {
                Text("Quel quota veux-tu suivre ?").font(.title3.bold())
                Button("Choisir un fournisseur…", action: configure)
            }
            if !accounts.monitored.isEmpty || !ExtensionSlots.panelCards.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(accounts.monitored) { p in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    ProviderLogo(provider: p, size: 18)
                                    Text(p.name).font(.headline)
                                    Spacer()
                                    if accounts.primary == p {
                                        Image(systemName: "menubar.rectangle").help("Fournisseur affiché dans la barre")
                                    } else {
                                        Button("Dans la barre") { accounts.select(p) }.controlSize(.small)
                                    }
                                }
                                Text(accounts.status(p)).foregroundStyle(.secondary).font(.caption)
                                if let sample = accounts.readings[p] {
                                    ForEach(sample.value.limits) { q in
                                        HStack {
                                            Text(q.title)
                                            Spacer()
                                            Text(q.used / 100, format: .percent.precision(.fractionLength(0)))
                                                .monospacedDigit()
                                        }
                                        ProgressView(value: min(100, max(0, q.used)), total: 100)
                                            .accessibilityLabel(q.title)
                                        if let reset = q.reset {
                                            Text("Renouvellement \(reset.formatted(date: .abbreviated, time: .shortened))")
                                                .font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                    if sample.value.limits.isEmpty { Text("Ce client ne fournit aucun quota chiffré.").font(.caption) }
                                    Text("Dernier relevé \(sample.date.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                if case .signedOut = accounts.states[p], accounts.canConnect(p) {
                                    Button("Se connecter…", action: configure)
                                }
                                HistoryBudget(provider: p, journal: accounts.journal)
                            }
                            if p != accounts.monitored.last { Divider() }
                        }
                        ForEach(ExtensionSlots.panelCards.indices, id: \.self) { index in
                            if index > 0 || !accounts.monitored.isEmpty { Divider() }
                            ExtensionSlots.panelCards[index]()
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 4)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: PanelContentHeight.self, value: proxy.size.height)
                    })
                }
                .frame(height: min(layout.height, min(500, (NSScreen.main?.visibleFrame.height ?? 700) - 120)))
                .onPreferenceChange(PanelContentHeight.self) { height in
                    if height > 0 && abs(layout.height - height) >= 0.5 { layout.height = ceil(height) }
                }
            }
        }
        .padding(14).frame(width: 360)
    }
}
