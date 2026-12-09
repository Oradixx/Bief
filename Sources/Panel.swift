// Panneau de la barre des menus : onglet Essentiel (fournisseurs choisis, cartes des extensions, répartition des modèles,
// état du Mac) et onglet Abonnements (budget, autres fournisseurs, inutilisés).

import SwiftUI

enum PanelTab: Int, CaseIterable {
    case essential, subscriptions
    var name: String { self == .essential ? "Essentiel" : "Abonnements" }
}

/// Réglages « tab » (onglet affiché) et « showMacStatus » (mémoire et température, affichées par défaut).
@MainActor
final class PanelModel: ObservableObject {
    @Published var tab: PanelTab { didSet { defaults.set(tab.rawValue, forKey: "tab") } }
    @Published var showMacStatus: Bool { didSet { defaults.set(showMacStatus, forKey: "showMacStatus") } }
    @Published private(set) var mac: MacStatus
    @Published var contentHeight: CGFloat = 210
    @Published var copied = false  // image du panneau copiée, signalée quelques secondes
    @Published private(set) var closedApps: [ClosedApp]
    private let findClosedApps: @MainActor () -> [ClosedApp]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, mac: MacStatus = .current(),
         closedApps: @escaping @MainActor () -> [ClosedApp] = { ClosedApp.current() }) {
        findClosedApps = closedApps
        self.closedApps = closedApps()
        self.defaults = defaults
        tab = PanelTab(rawValue: defaults.integer(forKey: "tab")) ?? .essential
        showMacStatus = defaults.object(forKey: "showMacStatus") as? Bool ?? true
        self.mac = mac
    }

    func refresh() {
        mac = .current()
        closedApps = findClosedApps()
    }
}

private struct PanelContentHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct QuotasPanel: View {
    @AppStorage("barStyle") private var barStyle = BarStyle.arc
    @ObservedObject var accounts: Accounts
    @ObservedObject var shares: SharesModel
    @ObservedObject var budget: BudgetModel
    @ObservedObject var panel: PanelModel
    let open: (SettingsPane) -> Void
    /// Rendu destiné à être partagé : tout le contenu, sans boutons ni montants.
    var shared = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            CapsulePicker(options: PanelTab.allCases.map { (value: $0, label: $0.name) }, selection: $panel.tab, wide: true)
            if shared {
                tabContent
            } else {
                ScrollView {
                    tabContent.background(GeometryReader { proxy in
                        Color.clear.preference(key: PanelContentHeight.self, value: proxy.size.height)
                    })
                }
                .frame(height: min(panel.contentHeight, min(600, (NSScreen.main?.visibleFrame.height ?? 750) - 150)))
                .onPreferenceChange(PanelContentHeight.self) { height in
                    if height > 0 && abs(panel.contentHeight - height) >= 0.5 { panel.contentHeight = ceil(height) }
                }
            }
            // Hors du défilement : une alerte de chaleur ou de mémoire reste visible.
            if panel.tab == .essential && panel.showMacStatus { MacStatusLine(status: panel.mac) }
            if !shared && !panel.closedApps.isEmpty { LaunchersRow(apps: panel.closedApps, opened: panel.refresh) }
        }
        .padding(14).frame(width: 360)
    }

    private var header: some View {
        HStack {
            Text(AppIdentity.name).font(.headline)
            if panel.copied && !shared {
                Label("Image copiée", systemImage: "checkmark").font(.caption).foregroundStyle(.green)
            } else if let age = accounts.readingAge(of: panel.tab == .essential ? accounts.essential : accounts.others,
                                                    now: Date()) {
                Text(age.text).font(.caption).foregroundStyle(age.old ? Color.orange : Color.secondary).lineLimit(1)
            }
            Spacer()
            if !shared {
                Button("Réglages…") { open(.providers) }
                Menu {
                    Button("Actualiser les quotas") { accounts.discover(); accounts.monitored.forEach(accounts.refresh) }
                    Picker("Style de la barre", selection: $barStyle) {
                        ForEach(BarStyle.allCases) { Text($0.name).tag($0) }
                    }
                    Button("Copier une image du panneau") { DispatchQueue.main.async { copyPicture() } }
                    Divider()
                    Button("Quitter \(AppIdentity.name)") { ExtensionSlots.quit() }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Actions")
            }
        }
    }

    private var tabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch panel.tab {
            case .essential: essential
            case .subscriptions: subscriptions
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func copyPicture() {
        var picture = self
        picture.shared = true
        guard PanelPicture.copy(picture, appearance: NSApp.effectiveAppearance) else { return }
        panel.copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [panel] in panel.copied = false }
    }

    @ViewBuilder private var essential: some View {
        if accounts.monitored.isEmpty {
            Text("Quel quota veux-tu suivre ?").font(.title3.bold())
            Button("Choisir un fournisseur…") { open(.providers) }
        }
        ForEach(accounts.essential) { card($0) }
        ForEach(ExtensionSlots.panelCards.indices, id: \.self) {
            ExtensionSlots.panelCards[$0](PanelCardContext(shared: shared))
        }
        if shares.shown { SharesCard(model: shares, shared: shared) }
    }

    @ViewBuilder private var subscriptions: some View {
        let now = Date()
        let others = accounts.others
        let unused = others.filter { accounts.isUnused($0, now: now) }
        if !shared { BudgetCard(budget: budget, open: open) }  // montants : jamais dans l’image partagée
        ForEach(others.filter { !unused.contains($0) }) { card($0) }
        if !unused.isEmpty { UnusedCard(providers: unused, accounts: accounts) }
        if others.isEmpty {
            Text(accounts.monitored.isEmpty ? "Aucun fournisseur suivi."
                 : "Tous tes fournisseurs affichés sont dans Essentiel (Réglages → Affichage).")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func card(_ p: Provider) -> some View {
        Card {
            HStack {
                ProviderLogo(provider: p, size: 18)
                Text(p.name).font(.headline)
                Spacer()
                if accounts.primary == p {
                    Label("Principal", systemImage: "menubar.rectangle").font(.caption).foregroundStyle(.secondary)
                        .help("Fournisseur principal")
                } else if !shared {
                    Button("Définir principal") { accounts.select(p) }.controlSize(.small)
                        .help("En faire le fournisseur principal, affiché dans la barre")
                }
            }
            Text(accounts.status(p)).foregroundStyle(.secondary).font(.caption)
            if let sample = accounts.readings[p] {
                ForEach(sample.value.limits) { QuotaRow(quota: $0) }
                if sample.value.limits.isEmpty { Text("Ce client ne fournit aucun quota chiffré.").font(.caption) }
                Text("Dernier relevé \(sample.date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if !shared {
                if case .signedOut = accounts.states[p], accounts.canConnect(p) {
                    Button("Se connecter…") { open(.providers) }
                }
                HistoryDisclosure(provider: p, budget: budget, open: open)
            }
        }
    }
}

// Fournisseurs à 0 %, une ligne chacun ; le détail est dans l’info-bulle.
struct UnusedCard: View {
    let providers: [Provider]
    @ObservedObject var accounts: Accounts

    var body: some View {
        let now = Date()
        Card {
            Label("Inutilisés", systemImage: "moon.zzz").font(.headline)
            ForEach(providers) { p in
                let sample = accounts.readings[p]
                HStack(spacing: 7) {
                    ProviderLogo(provider: p, size: 14).foregroundStyle(.secondary)
                    Text(p.name).lineLimit(1)
                    if let plan = sample?.value.plan { Text(plan).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                    Spacer(minLength: 6)
                    Text("0 %").fontWeight(.semibold).monospacedDigit().foregroundStyle(usageColor(0))
                    if let reset = sample?.value.limits.compactMap(\.reset).filter({ $0 > now }).min() {
                        Text(reset.formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: "fr_FR"))))
                            .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .contentShape(Rectangle())
                .help(help(sample))
                .accessibilityElement(children: .combine)
                // Des crédits qui expirent restent visibles, même inutilisés.
                ForEach((sample?.value.limits ?? []).filter { Forecast.expiry($0, now: now) != nil }) { quota in
                    Label(Forecast.expiry(quota, now: now) ?? "", systemImage: "exclamationmark.triangle")
                        .font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func help(_ sample: (value: Reading, date: Date)?) -> String {
        guard let sample else { return "" }
        return (sample.value.limits.map { quota in
            quota.title + (quota.value.map { " · \($0)" } ?? "") + (quota.reset.map { " · renouvellement \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
        } + ["Dernier relevé \(sample.date.formatted(date: .abbreviated, time: .shortened))"]).joined(separator: "\n")
    }
}
