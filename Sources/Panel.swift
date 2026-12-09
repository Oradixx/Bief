// Panneau de la barre des menus : onglet Essentiel (fournisseurs choisis, cartes des extensions, répartition des modèles,
// état du Mac) et onglet Abonnements (budget, autres fournisseurs, inutilisés).

import SwiftUI

enum PanelTab: Int, CaseIterable {
    case essential, subscriptions
    var name: String { self == .essential ? "Essentiel" : "Abonnements" }
}

enum PanelLogoContrast: String, CaseIterable, Identifiable {
    case strong, discreet

    var id: String { rawValue }
    var name: String { self == .strong ? "Fort" : "Discret" }
    var foreground: Color { self == .strong ? .primary : .secondary }
}

/// Préférences d’affichage du panneau et état du Mac.
@MainActor
final class PanelModel: ObservableObject {
    @Published var tab: PanelTab { didSet { defaults.set(tab.rawValue, forKey: "tab") } }
    @Published var compact: Bool { didSet { defaults.set(compact, forKey: "compactPanel") } }
    @Published var logoContrast: PanelLogoContrast {
        didSet { defaults.set(logoContrast.rawValue, forKey: "panelLogoContrast") }
    }
    @Published var showBudget: Bool { didSet { defaults.set(showBudget, forKey: "showBudget") } }
    @Published var showMacStatus: Bool { didSet { defaults.set(showMacStatus, forKey: "showMacStatus") } }
    @Published private(set) var mac: MacStatus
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
        compact = defaults.bool(forKey: "compactPanel")
        logoContrast = defaults.string(forKey: "panelLogoContrast").flatMap(PanelLogoContrast.init(rawValue:)) ?? .strong
        showBudget = defaults.object(forKey: "showBudget") as? Bool ?? true
        showMacStatus = defaults.object(forKey: "showMacStatus") as? Bool ?? true
        self.mac = mac
    }

    func refresh() {
        let status = MacStatus.current()
        if mac != status { mac = status }
        let apps = findClosedApps()
        if closedApps != apps { closedApps = apps }
    }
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
    var contentHeightLimit = PanelLayout.contentLimit(visibleHeight: 750)

    private var spacing: CGFloat { panel.compact ? PanelLayout.compactSpacing : PanelLayout.spacing }

    var body: some View {
        let sections = accounts.sections
        let providers = panel.tab == .essential ? sections.essential : sections.others
        Group {
            if shared {
                VStack(alignment: .leading, spacing: spacing) {
                    heading(providers)
                    tabContent(providers)
                    macStatus
                }
                .padding(PanelLayout.padding)
            } else {
                PanelLayout(heightLimit: contentHeightLimit, compact: panel.compact) {
                    heading(providers)
                    ScrollView { tabContent(providers) }
                    // L’alerte de chaleur ou de mémoire et les lanceurs restent visibles pendant le défilement.
                    VStack(alignment: .leading, spacing: spacing) {
                        macStatus
                        if !panel.closedApps.isEmpty { LaunchersRow(apps: panel.closedApps, opened: panel.refresh) }
                    }
                }
                .clipped()
            }
        }
        .frame(width: panel.compact ? PanelLayout.compactWidth : PanelLayout.width)
    }

    @ViewBuilder private var macStatus: some View {
        if panel.tab == .essential && panel.showMacStatus {
            if !shared, let macStatus = ExtensionSlots.panelMacStatus {
                macStatus(panel.mac)
            } else {
                MacStatusLine(status: panel.mac)
            }
        }
    }

    private func heading(_ providers: [Provider]) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            header(providers)
            CapsulePicker(options: PanelTab.allCases.map { (value: $0, label: $0.name) }, selection: $panel.tab, wide: true)
        }
    }

    private func header(_ providers: [Provider]) -> some View {
        HStack {
            Text(AppIdentity.name).font(.headline)
            if panel.copied && !shared {
                Label("Image copiée", systemImage: "checkmark").font(.caption).foregroundStyle(.green)
            } else if !panel.compact, let age = accounts.readingAge(of: providers, now: Date()) {
                Text(age.text).font(.caption).foregroundStyle(age.old ? Color.orange : Color.secondary).lineLimit(1)
            }
            Spacer()
            if !shared {
                if !panel.compact {
                    Button { DispatchQueue.main.async { copyPicture() } } label: { Image(systemName: "camera") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Copier une image du panneau").accessibilityLabel("Copier une image du panneau")
                }
                Button(action: refresh) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Actualiser les quotas").accessibilityLabel("Actualiser les quotas")
                Button { open(.display) } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Réglages").accessibilityLabel("Réglages")
                Menu {
                    Button("Actualiser les quotas", action: refresh)
                    Picker("Style de la barre", selection: $barStyle) {
                        ForEach(BarStyle.allCases) { Text($0.name).tag($0) }
                    }
                    Toggle("Compact", isOn: $panel.compact)
                    Button("Copier une image du panneau") { DispatchQueue.main.async { copyPicture() } }
                    Divider()
                    Button("Quitter \(AppIdentity.name)") { ExtensionSlots.quit() }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Actions")
            }
        }
    }

    private func tabContent(_ providers: [Provider]) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            switch panel.tab {
            case .essential: essential(providers)
            case .subscriptions: subscriptions(providers)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func refresh() {
        accounts.discover()
        accounts.monitored.forEach(accounts.refresh)
    }

    private func copyPicture() {
        var picture = self
        picture.shared = true
        guard PanelPicture.copy(picture, appearance: NSApp.effectiveAppearance) else { return }
        panel.copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [panel] in panel.copied = false }
    }

    @ViewBuilder private func essential(_ providers: [Provider]) -> some View {
        if accounts.monitored.isEmpty {
            Text("Quel quota veux-tu suivre ?").font(.title3.bold())
            Button("Choisir un fournisseur…") { open(.providers) }
        }
        ForEach(providers) { card($0) }
        ForEach(ExtensionSlots.panelCards.indices, id: \.self) {
            ExtensionSlots.panelCards[$0](PanelCardContext(shared: shared, compact: panel.compact,
                                                          showMacStatus: panel.showMacStatus))
        }
        if shares.shown { SharesCard(model: shares, shared: shared, compact: panel.compact) }
    }

    @ViewBuilder private func subscriptions(_ others: [Provider]) -> some View {
        let now = Date()
        let unused = others.filter { accounts.isUnused($0, now: now) }
        // Les montants restent hors de l’image partagée.
        if panel.showBudget && !shared {
            BudgetCard(budget: budget, open: open, compact: panel.compact, logoContrast: panel.logoContrast)
        }
        ForEach(others.filter { !unused.contains($0) }) { card($0) }
        if !unused.isEmpty {
            UnusedCard(providers: unused, accounts: accounts, compact: panel.compact, logoContrast: panel.logoContrast)
        }
        if others.isEmpty {
            Text(accounts.monitored.isEmpty ? "Aucun fournisseur suivi."
                 : "Tous tes fournisseurs affichés sont dans Essentiel (Réglages → Affichage).")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func card(_ p: Provider) -> some View {
        let sample = accounts.readings[p]
        let primary = accounts.primary == p
        let trendQuota = primary && !shared ? TrendDisclosure.anchor(in: sample?.value.limits ?? []) : nil
        return Card(compact: panel.compact) {
            HStack {
                ProviderLogo(provider: p, size: 18).foregroundStyle(panel.logoContrast.foreground)
                Text(p.name).font(.headline)
                    .help(sample.map { readingHelp($0, provider: p) } ?? accounts.status(p))
                Spacer()
                if primary {
                    Text("Principal").font(.caption).foregroundStyle(.secondary)
                        .help("Fournisseur principal")
                }
            }
            if case .signedOut = accounts.states[p], p == .claude {
                Text("Client Claude déconnecté · claude auth login dans un terminal")
                    .foregroundStyle(.red).font(.caption)
            } else if !panel.compact || sample == nil || !accounts.isReady(p) {
                Text(accounts.status(p)).foregroundStyle(.secondary).font(.caption)
            }
            if let sample {
                ForEach(sample.value.limits) { quota in
                    QuotaRow(quota: quota, compact: panel.compact, showWarningIcon: panel.tab == .essential)
                    if quota.id == trendQuota?.id {
                        TrendDisclosure(provider: p, journal: accounts.journal, quota: quota)
                    }
                }
                if sample.value.limits.isEmpty { Text("Ce client ne fournit aucun quota chiffré.").font(.caption) }
                if !panel.compact {
                    Text("Dernier relevé \(sample.date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2).foregroundStyle(Date().timeIntervalSince(sample.date) > 3600 ? Color.orange : Color.secondary)
                }
            }
            if !shared {
                if case .signedOut = accounts.states[p], accounts.canConnect(p) {
                    Button("Se connecter…") { open(.providers) }
                }
                if primary {
                    if trendQuota == nil { TrendDisclosure(provider: p, journal: accounts.journal) }
                } else if !panel.compact {
                    HistoryDisclosure(provider: p, budget: budget, open: open)
                }
            }
        }
    }

    private func readingHelp(_ sample: (value: Reading, date: Date), provider: Provider) -> String {
        [sample.value.plan, sample.value.source,
         "Dernier relevé \(sample.date.formatted(date: .abbreviated, time: .shortened))",
         accounts.isReady(provider) ? nil : accounts.status(provider)]
            .compactMap { $0 }.joined(separator: "\n")
    }
}

// Fournisseurs à 0 %, une ligne chacun ; le détail est dans l’info-bulle.
struct UnusedCard: View {
    let providers: [Provider]
    @ObservedObject var accounts: Accounts
    var compact = false
    var logoContrast = PanelLogoContrast.strong

    var body: some View {
        let now = Date()
        Card(compact: compact) {
            Label("Inutilisés", systemImage: "moon.zzz").font(.headline)
            ForEach(providers) { p in
                let sample = accounts.readings[p]
                HStack(spacing: 7) {
                    ProviderLogo(provider: p, size: 14).foregroundStyle(logoContrast.foreground)
                    Text(p.name).lineLimit(1)
                    if !compact, let plan = sample?.value.plan { Text(plan).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                    Spacer(minLength: 6)
                    Text("0 %").fontWeight(.semibold).monospacedDigit().foregroundStyle(usageColor(0))
                        .fixedSize().frame(width: 33, alignment: .trailing)
                    let resets = sample?.value.limits.compactMap(\.reset) ?? []
                    let reset = resets.filter { $0 > now }.min() ?? resets.max()
                    Text(reset.map { Forecast.countdown(to: $0, now: now) } ?? "")
                        .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                        .lineLimit(1).frame(width: 50, alignment: .trailing)
                }
                .font(.callout)
                .contentShape(Rectangle())
                .help(help(sample))
                .accessibilityElement(children: .combine)
                // Des crédits qui expirent restent visibles, même inutilisés.
                ForEach(sample?.value.limits ?? []) { quota in
                    if let expiry = Forecast.expiry(quota, now: now) {
                        Text(expiry)
                            .font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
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
