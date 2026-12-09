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
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, mac: MacStatus = .current()) {
        self.defaults = defaults
        tab = PanelTab(rawValue: defaults.integer(forKey: "tab")) ?? .essential
        showMacStatus = defaults.object(forKey: "showMacStatus") as? Bool ?? true
        self.mac = mac
    }

    func refresh() { mac = .current() }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(AppIdentity.name).font(.headline)
                Spacer()
                Button("Réglages…") { open(.providers) }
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
            CapsulePicker(options: PanelTab.allCases.map { (value: $0, label: $0.name) }, selection: $panel.tab, wide: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    switch panel.tab {
                    case .essential: essential
                    case .subscriptions: subscriptions
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: PanelContentHeight.self, value: proxy.size.height)
                })
            }
            .frame(height: min(panel.contentHeight, min(600, (NSScreen.main?.visibleFrame.height ?? 750) - 150)))
            .onPreferenceChange(PanelContentHeight.self) { height in
                if height > 0 && abs(panel.contentHeight - height) >= 0.5 { panel.contentHeight = ceil(height) }
            }
            // Hors du défilement : une alerte de chaleur ou de mémoire reste visible.
            if panel.tab == .essential && panel.showMacStatus { MacStatusLine(status: panel.mac) }
        }
        .padding(14).frame(width: 360)
    }

    @ViewBuilder private var essential: some View {
        if accounts.monitored.isEmpty {
            Text("Quel quota veux-tu suivre ?").font(.title3.bold())
            Button("Choisir un fournisseur…") { open(.providers) }
        }
        ForEach(accounts.essential) { card($0) }
        ForEach(ExtensionSlots.panelCards.indices, id: \.self) { ExtensionSlots.panelCards[$0]() }
        if shares.shown { SharesCard(model: shares) }
    }

    @ViewBuilder private var subscriptions: some View {
        let now = Date()
        let others = accounts.others
        let unused = others.filter { accounts.isUnused($0, now: now) }
        BudgetCard(budget: budget, open: open)
        ForEach(others.filter { !unused.contains($0) }) { card($0) }
        if !unused.isEmpty { UnusedCard(providers: unused, accounts: accounts) }
        if others.isEmpty {
            Text(accounts.monitored.isEmpty ? "Aucun fournisseur suivi."
                 : "Tous tes fournisseurs suivis sont dans Essentiel (Réglages → Affichage).")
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
                    Image(systemName: "menubar.rectangle").help("Fournisseur principal")
                } else {
                    Button("Principal") { accounts.select(p) }.controlSize(.small)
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
            if case .signedOut = accounts.states[p], accounts.canConnect(p) {
                Button("Se connecter…") { open(.providers) }
            }
            HistoryDisclosure(provider: p, budget: budget, open: open)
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
