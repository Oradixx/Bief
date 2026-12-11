// Fenêtre des réglages à volets : fournisseurs, affichage, barre des menus, volets des extensions, abonnements.

import Combine
import SwiftUI

enum SettingsPane: Hashable {
    case providers, display, bar, localModels
    case added(Int)  // rang dans `ExtensionSlots.settingsSections`
    case overview, subscription(String), newSubscription
}

@MainActor
final class SettingsModel: ObservableObject {
    @Published var pane = SettingsPane.providers
}

struct SettingsView: View {
    @ObservedObject var settings: SettingsModel
    @ObservedObject var accounts: Accounts
    @ObservedObject var shares: SharesModel
    @ObservedObject var budget: BudgetModel
    @ObservedObject var panel: PanelModel
    let finish: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 710, minHeight: 450)
    }

    private var sidebarSelection: Binding<SettingsPane?> {
        Binding(
            get: { settings.pane },
            set: { if let pane = $0 { settings.pane = pane } }
        )
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(selection: sidebarSelection) {
                Section {
                    sidebarRow(.providers, "Fournisseurs") { Image(systemName: "person.crop.circle") }
                    sidebarRow(.display, "Affichage") { Image(systemName: "rectangle.grid.2x2") }
                    sidebarRow(.bar, "Barre de menus") { Image(systemName: "menubar.rectangle") }
                    if ExtensionSlots.usesBuiltinLocalModels {
                        sidebarRow(.localModels, "Modèles locaux") { Image(systemName: "cpu") }
                    }
                    ForEach(ExtensionSlots.settingsSections.indices, id: \.self) { index in
                        let section = ExtensionSlots.settingsSections[index]
                        sidebarRow(.added(index), section.title) { Image(systemName: section.symbol) }
                    }
                }
                Section("Abonnements") {
                    sidebarRow(.overview, "Vue d’ensemble") { Image(systemName: "wallet.pass") }
                    ForEach(budget.keys, id: \.self) { key in
                        sidebarRow(.subscription(key), budget.name(of: key)) { SubscriptionIcon(key: key) }
                    }
                }
            }
            .listStyle(.sidebar)
            Divider()
            Button {
                if budget.editing != BudgetModel.new { budget.startEditing(BudgetModel.new) }
                settings.pane = .newSubscription
            } label: { Label("Autre abonnement…", systemImage: "plus") }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .frame(width: 200)
    }

    private func sidebarRow(_ pane: SettingsPane, _ name: String, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 8) {
            icon().frame(width: 16).accessibilityHidden(true)
            Text(name).lineLimit(1)
        }
        .tag(pane)
    }

    @ViewBuilder private var content: some View {
        switch settings.pane {
        case .providers:
            ConnectionsView(accounts: accounts, finish: finish)
        case .display:
            page("Affichage") { DisplaySettings(accounts: accounts, shares: shares, panel: panel) }
        case .bar:
            page("Barre de menus") { BarSettings(accounts: accounts) }
        case .localModels:
            if ExtensionSlots.usesBuiltinLocalModels {
                page("Modèles locaux") { LocalModelsSettings(store: LocalModelsStore.shared) }
            }
        case .added(let index):
            if ExtensionSlots.settingsSections.indices.contains(index) {
                page(ExtensionSlots.settingsSections[index].title) { ExtensionSlots.settingsSections[index].view() }
            }
        case .overview:
            page("Abonnements et budget", students: true) { overview }
        case .subscription(let key):
            page(budget.name(of: key), students: true) {
                SubscriptionDetail(budget: budget, key: key) {
                    if budget.payment(key) == nil, !budget.keys.contains(key) { settings.pane = .overview }
                }
            }
        case .newSubscription:
            page("Autre abonnement") {
                if budget.editing == BudgetModel.new {
                    PaymentEditor(budget: budget, key: BudgetModel.new) { settings.pane = .subscription($0) }
                } else {
                    Button("Ajouter un abonnement…") { budget.startEditing(BudgetModel.new) }
                }
            }
        }
    }

    private func page(_ title: String, students: Bool = false, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title2.bold())
                Spacer()
                if students { Toggle("Offres étudiantes", isOn: $budget.students).toggleStyle(.checkbox) }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content() }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(settings.pane)
        }
        .padding(20)
    }

    @ViewBuilder private var overview: some View {
        let payments = budget.journal.payments
        Toggle(isOn: Binding(get: { budget.plans.online }, set: { budget.plans.online = $0 })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Vérifier les prix en ligne")
                Text("Une fois par semaine, relit les pages publiques de prix de Kiro et de GitHub Copilot (sans compte ni "
                     + "cookie ; ces serveurs voient ton adresse IP et le nom « \(PriceCheck.userAgent) »). Désactivé, seuls "
                     + "les tarifs livrés avec l’application servent.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        Picker("Devise de mes paiements", selection: $budget.preferredCurrency) {
            ForEach(Budget.currencies, id: \.self) { Text($0).tag($0) }
        }
        .fixedSize()
        Text("Devise de saisie des paiements ; les prix publics restent affichés dans leur devise d’origine, aucun "
             + "paiement enregistré n’est converti.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Divider()
        Text("Budget mensuel confirmé").foregroundStyle(.secondary)
        Text(budget.total).font(.largeTitle.bold()).monospacedDigit()
        Divider()
        if payments.isEmpty {
            Text("Choisis un abonnement pour confirmer ton premier paiement.")
        }
        ForEach(budget.keys.filter { payments[$0] != nil }, id: \.self) { key in
            let payment = payments[key]!
            Button { settings.pane = .subscription(key) } label: {
                HStack(spacing: 10) {
                    SubscriptionIcon(key: key)
                    VStack(alignment: .leading) {
                        HStack(spacing: 6) {
                            Text(budget.name(of: key)).fontWeight(.medium)
                            if let plan = payment.plan, !plan.isEmpty { PlanBadge(text: plan) }
                        }
                        if payment.isOfferOver() { Text("Offre terminée · prix à revoir").font(.caption).foregroundStyle(.orange) }
                        if let date = payment.due { Text("Échéance · " + Budget.date(date)).font(.caption) }
                    }
                    Spacer()
                    Text(Budget.price(payment.amount, payment.currency) + (payment.annual ? "/an" : "/mois")).monospacedDigit()
                    Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

@MainActor
private final class DropTargetState: ObservableObject {
    @Published var targetedID: String?
}

private struct DisplaySettings: View {
    @ObservedObject var accounts: Accounts
    @ObservedObject var shares: SharesModel
    @ObservedObject var panel: PanelModel
    @ObservedObject private var localModels = LocalModelsStore.shared
    @StateObject private var dropTarget = DropTargetState()

    var body: some View {
        Card {
            Toggle("Compact", isOn: $panel.compact).toggleStyle(.switch)
            Picker("Contraste des logos", selection: $panel.logoContrast) {
                ForEach(PanelLogoContrast.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        Text("Actualisation").font(.headline)
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Text("Cadence en arrière-plan")
                Picker("Cadence en arrière-plan", selection: $accounts.refreshCadence) {
                    ForEach(RefreshCadence.allCases) { Text($0.name).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .accessibilityLabel("Cadence en arrière-plan")
            }
            Text("Les quotas s’actualisent aussi automatiquement à l’ouverture du panneau (anti-rebond 1 min).")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Text("Onglet Essentiel").font(.headline)
        Card {
            if accounts.monitored.isEmpty {
                Text("Suis d’abord un fournisseur (volet Fournisseurs).").foregroundStyle(.secondary)
            } else {
                Picker("Fournisseur principal", selection: Binding(get: { accounts.primary }, set: { accounts.select($0) })) {
                    ForEach(accounts.monitored) { Text($0.name).tag(Provider?.some($0)) }
                }
                .help("La barre des menus affiche son logo et sa limite la plus chargée ; il reste toujours dans Essentiel.")
                if accounts.monitored.count > 1 {
                    Text("Aussi dans Essentiel")
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                        ForEach(accounts.monitored.filter { $0 != accounts.primary }) { p in
                            Toggle(isOn: Binding(get: { accounts.isChecked(p) },
                                                 set: { accounts.setEssential(p, $0) })) {
                                Text(accounts.isHidden(p) ? p.name + " (masqué)" : p.name)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .toggleStyle(.checkbox)
                            .disabled(accounts.isHidden(p))
                        }
                    }
                    .help("Les fournisseurs cochés s’affichent dans Essentiel ; les autres vont dans Abonnements.")
                }
            }
        }
        if accounts.monitored.count > 1 {
            Text("Ordre des cartes").font(.headline)
            Card {
                Picker("Classement", selection: $accounts.cardOrderMode) {
                    ForEach(CardOrderMode.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                if accounts.cardOrderMode == .custom {
                    let list = accounts.monitored
                    VStack(spacing: 4) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { index, p in
                            let targeted = dropTarget.targetedID == p.rawValue
                            HStack(spacing: 8) {
                                Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
                                ProviderLogo(provider: p, size: 14).foregroundStyle(panel.logoContrast.foreground)
                                Text(p.name)
                                if p == accounts.primary {
                                    PlanBadge(text: "Principal")
                                }
                                if accounts.isHidden(p) {
                                    Text("masqué").font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                                Button { accounts.moveProvider(p, offset: -1) } label: {
                                    Image(systemName: "chevron.up").frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .disabled(index == 0)
                                .accessibilityLabel("Monter \(p.name)")
                                Button { accounts.moveProvider(p, offset: 1) } label: {
                                    Image(systemName: "chevron.down").frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .disabled(index == list.count - 1)
                                .accessibilityLabel("Descendre \(p.name)")
                            }
                            .padding(.vertical, 3)
                            .padding(.horizontal, 6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(targeted ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06)))
                            .overlay(alignment: .top) {
                                if targeted {
                                    RoundedRectangle(cornerRadius: 1).fill(Color.accentColor).frame(height: 2).padding(.horizontal, 4)
                                }
                            }
                            .contentShape(Rectangle())
                            .draggable(p.rawValue)
                            .dropDestination(for: String.self) { items, _ in
                                dropTarget.targetedID = nil
                                guard let dragged = items.first else { return false }
                                accounts.moveProvider(id: dragged, before: p.rawValue)
                                return true
                            } isTargeted: { isOver in
                                if isOver {
                                    dropTarget.targetedID = p.rawValue
                                } else if dropTarget.targetedID == p.rawValue {
                                    dropTarget.targetedID = nil
                                }
                            }
                        }
                    }
                    if accounts.customOrder != nil {
                        Button("Réinitialiser l’ordre") { accounts.resetProviderOrder() }
                            .font(.caption)
                    }
                } else {
                    Text("Les cartes avec les limites les plus élevées apparaissent en premier.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Cartes affichées").font(.headline)
            Text("Masquer une carte la retire du panneau et de la barre ; son quota reste suivi.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Card {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                    ForEach(accounts.orderedProviders.filter(accounts.enabled.contains)) { p in
                        Toggle(isOn: Binding(get: { !accounts.isHidden(p) }, set: { accounts.setHidden(p, !$0) })) {
                            HStack(spacing: 6) {
                                ProviderLogo(provider: p, size: 14).foregroundStyle(panel.logoContrast.foreground)
                                Text(p.name)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.switch).controlSize(.small)
                        .disabled(p == accounts.primary)
                        .help(p == accounts.primary ? "Le fournisseur principal reste affiché." : "")
                    }
                }
            }
        }
        Card {
            Toggle(isOn: $shares.shown) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Répartition des modèles")
                    Text("Compte les tokens dans les journaux locaux de \(Self.frenchList(["Claude Code", "Codex", "Mistral Vibe"] + SharesModel.effectiveTokenSources.map(\.name))).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            Toggle(isOn: $panel.showMacStatus) {
                Text("Mémoire et température du Mac").frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            Toggle(isOn: $panel.showBudget) {
                Text("Mon budget dans Abonnements").frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            if ExtensionSlots.usesBuiltinLocalModels && !localModels.servers.isEmpty {
                Toggle(isOn: $localModels.showCard) {
                    Text("Modèles locaux dans Essentiel").frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
            }
            ForEach(ExtensionSlots.displaySettings.indices, id: \.self) { index in
                ExtensionSlots.displaySettings[index]()
            }
        }
        Text("Lanceurs rapides").font(.headline)
        Card {
            let installed = panel.installedLaunchers()
            if installed.isEmpty {
                Text("Aucune application compatible détectée sur ce Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Affiche en bas du panneau les applications cochées qui sont fermées.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                    ForEach(installed, id: \.option.id) { item in
                        Toggle(isOn: Binding(get: { panel.isLauncherEnabled(item.option.id) },
                                             set: { panel.setLauncherEnabled(item.option.id, $0) })) {
                            HStack(spacing: 6) {
                                Image(nsImage: LauncherIcons.icon(for: item.url))
                                    .resizable().frame(width: 14, height: 14).accessibilityHidden(true)
                                Text(item.option.name).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
        }
        Card { LibraryLinks() }
    }

    private static func frenchList(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " et " + items.last!
    }
}

@MainActor
private final class BarPreview: ObservableObject {
    private struct CacheKey: Equatable {
        let gauges: [BarGauge]
        let style: BarStyle
        let hasAccessory: Bool
        let accessoryDescription: String?
        let accessoryLeading: Bool?
        let version: UInt64
    }

    @Published private(set) var version: UInt64 = 0
    private var observer: AnyCancellable?
    private var lastKey: CacheKey?
    private var cachedImage: NSImage?

    init() {
        observer = NotificationCenter.default.publisher(for: ExtensionSlots.barNeedsUpdate)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.version &+= 1 }
    }

    func image(gauges: [BarGauge], style: BarStyle) -> NSImage? {
        let accessory = ExtensionSlots.barAccessory?()
        let key = CacheKey(
            gauges: gauges, style: style, hasAccessory: accessory != nil,
            accessoryDescription: accessory?.description, accessoryLeading: accessory?.leading,
            version: version
        )
        if key == lastKey { return cachedImage }
        let spacing: CGFloat = accessory?.leading == true ? (gauges.count >= BarMetrics.maximum ? 3 : 7) : 4
        let renderer = ImageRenderer(content: BarLabel(accessory: accessory, spacing: spacing) {
            BarGauges(gauges: gauges, style: style)
        })
        renderer.scale = 2
        let image = renderer.nsImage
        image?.isTemplate = true
        lastKey = key
        cachedImage = image
        return image
    }
}

private struct BarSettings: View {
    @StateObject private var appearance = BarPreview()
    @AppStorage("barStyle") private var barStyle = BarStyle.arc
    @ObservedObject var accounts: Accounts

    var body: some View {
        Text("Limites affichées").font(.headline)
        Text("Jusqu’à \(BarMetrics.maximum) jauges côte à côte. Le mode automatique montre les limites qui risquent de s’épuiser.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Card {
            ForEach(accounts.barOptions, id: \.id) { option in
                let on = accounts.barMetrics.contains(option.id)
                Toggle(isOn: Binding(get: { on }, set: { if $0 != on { accounts.toggleBarMetric(option.id) } })) {
                    Text(option.name).frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.checkbox)
                .disabled(!on && accounts.barMetrics.count >= BarMetrics.maximum && option.id != BarMetrics.automatic)
            }
        }
        Text("Apparence").font(.headline)
        Card {
            Picker("Style des jauges", selection: $barStyle) {
                ForEach(BarStyle.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            ForEach(ExtensionSlots.barSettings.indices, id: \.self) { ExtensionSlots.barSettings[$0]() }
            if let preview { Image(nsImage: preview).renderingMode(.template).accessibilityLabel("Aperçu de la barre") }
        }
    }

    // Les jauges actuelles, à défaut un exemple, rendus comme dans la barre : image modèle, teintée selon l'apparence.
    private var preview: NSImage? {
        var gauges = accounts.barPresentation.gauges
        if gauges.isEmpty {
            gauges = [BarGauge(provider: accounts.primary ?? .claude,
                               quota: Quota(id: "apercu", title: "5 heures", used: 62, reset: nil, weekly: false, period: "5 h"))]
        }
        return appearance.image(gauges: gauges, style: barStyle)
    }
}
