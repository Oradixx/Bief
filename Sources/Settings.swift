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
    @ObservedObject private var languageStore = LanguageStore.shared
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
        .environment(\.locale, languageStore.locale)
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
                    sidebarRow(.providers, L10n.tr("Fournisseurs", en: "Providers")) { Image(systemName: "person.crop.circle") }
                    sidebarRow(.display, L10n.tr("Affichage", en: "Display")) { Image(systemName: "rectangle.grid.2x2") }
                    sidebarRow(.bar, L10n.tr("Barre de menus", en: "Menu Bar")) { Image(systemName: "menubar.rectangle") }
                    if ExtensionSlots.usesBuiltinLocalModels {
                        sidebarRow(.localModels, L10n.tr("Modèles locaux", en: "Local Models")) { Image(systemName: "cpu") }
                    }
                    ForEach(ExtensionSlots.settingsSections.indices, id: \.self) { index in
                        let section = ExtensionSlots.settingsSections[index]
                        sidebarRow(.added(index), section.title) { Image(systemName: section.symbol) }
                    }
                }
                Section(L10n.tr("Abonnements", en: "Subscriptions")) {
                    sidebarRow(.overview, L10n.tr("Vue d’ensemble", en: "Overview")) { Image(systemName: "wallet.pass") }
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
            } label: { Label(L10n.tr("Autre abonnement…", en: "Other subscription…"), systemImage: "plus") }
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
            page(L10n.tr("Affichage", en: "Display")) { DisplaySettings(accounts: accounts, shares: shares, panel: panel) }
        case .bar:
            page(L10n.tr("Barre de menus", en: "Menu Bar")) { BarSettings(accounts: accounts) }
        case .localModels:
            if ExtensionSlots.usesBuiltinLocalModels {
                page(L10n.tr("Modèles locaux", en: "Local Models")) { LocalModelsSettings(store: LocalModelsStore.shared) }
            }
        case .added(let index):
            if ExtensionSlots.settingsSections.indices.contains(index) {
                page(ExtensionSlots.settingsSections[index].title) { ExtensionSlots.settingsSections[index].view() }
            }
        case .overview:
            page(L10n.tr("Abonnements et budget", en: "Subscriptions and Budget"), students: true) { overview }
        case .subscription(let key):
            page(budget.name(of: key), students: true) {
                SubscriptionDetail(budget: budget, key: key) {
                    if budget.payment(key) == nil, !budget.keys.contains(key) { settings.pane = .overview }
                }
            }
        case .newSubscription:
            page(L10n.tr("Autre abonnement", en: "Other subscription")) {
                if budget.editing == BudgetModel.new {
                    PaymentEditor(budget: budget, key: BudgetModel.new) { settings.pane = .subscription($0) }
                } else {
                    Button(L10n.tr("Ajouter un abonnement…", en: "Add a subscription…")) { budget.startEditing(BudgetModel.new) }
                }
            }
        }
    }

    private func page(_ title: String, students: Bool = false, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title2.bold())
                Spacer()
                if students { Toggle(L10n.tr("Offres étudiantes", en: "Student offers"), isOn: $budget.students).toggleStyle(.checkbox) }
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
                Text(L10n.tr("Vérifier les prix en ligne", en: "Check prices online"))
                Text(L10n.tr(
                    "Une fois par semaine, relit les pages publiques de prix de Kiro et de GitHub Copilot (sans compte ni "
                        + "cookie ; ces serveurs voient ton adresse IP et le nom « \(PriceCheck.userAgent) »). Désactivé, seuls "
                        + "les tarifs livrés avec l’application servent.",
                    en: "Reads the public Kiro and GitHub Copilot pricing pages once a week without an account or cookies. "
                        + "Those servers see your IP address and the name “\(PriceCheck.userAgent)”. "
                        + "When disabled, the app uses the prices included with it."
                ))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        Picker(L10n.tr("Devise de mes paiements", en: "Payment currency"), selection: $budget.preferredCurrency) {
            ForEach(Budget.currencies, id: \.self) { Text($0).tag($0) }
        }
        .fixedSize()
        Text(L10n.tr(
            "Devise de saisie des paiements ; les prix publics restent affichés dans leur devise d’origine, aucun "
                + "paiement enregistré n’est converti.",
            en: "Currency for entering payments. List prices appear in their original currency, and saved payments keep their currency."
        ))
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Divider()
        Text(L10n.tr("Budget mensuel confirmé", en: "Confirmed monthly budget")).foregroundStyle(.secondary)
        Text(budget.total).font(.largeTitle.bold()).monospacedDigit()
        Divider()
        if payments.isEmpty {
            Text(L10n.tr("Choisis un abonnement pour confirmer ton premier paiement.", en: "Choose a subscription to confirm your first payment."))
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
                        if payment.isOfferOver() { Text(L10n.tr("Offre terminée · prix à revoir", en: "Offer ended · check price")).font(.caption).foregroundStyle(.orange) }
                        if let date = payment.due { Text(L10n.tr("Échéance · ", en: "Due · ") + Budget.date(date)).font(.caption) }
                    }
                    Spacer()
                    Text(Budget.price(payment.amount, payment.currency) + (payment.annual ? L10n.tr("/an", en: "/yr") : L10n.tr("/mois", en: "/mo"))).monospacedDigit()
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
    @ObservedObject private var languageStore = LanguageStore.shared
    @ObservedObject var accounts: Accounts
    @ObservedObject var shares: SharesModel
    @ObservedObject var panel: PanelModel
    @ObservedObject private var localModels = LocalModelsStore.shared
    @ObservedObject private var resumeAlerts = ResumeAlerts.shared
    @StateObject private var dropTarget = DropTargetState()
    @AppStorage(StatusOptions.enabledKey) private var statusJSON = true
    @AppStorage(StatusOptions.budgetKey) private var statusJSONBudget = false
    @AppStorage(StatusOptions.localModelsKey) private var statusJSONLocalModels = false

    var body: some View {
        Card {
            Picker(L10n.tr("Langue", en: "Language"), selection: $languageStore.language) {
                ForEach(AppLanguage.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.menu)
            Toggle("Compact", isOn: $panel.compact).toggleStyle(.switch)
            Picker(L10n.tr("Contraste des logos", en: "Logo contrast"), selection: $panel.logoContrast) {
                ForEach(PanelLogoContrast.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        Text(L10n.tr("Actualisation", en: "Refresh")).font(.headline)
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("Cadence en arrière-plan", en: "Background refresh"))
                Picker(L10n.tr("Cadence en arrière-plan", en: "Background refresh"), selection: $accounts.refreshCadence) {
                    ForEach(RefreshCadence.allCases) { Text($0.name).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .accessibilityLabel(L10n.tr("Cadence en arrière-plan", en: "Background refresh"))
            }
            Text(L10n.tr("Les quotas s’actualisent aussi automatiquement à l’ouverture du panneau (anti-rebond 1 min).", en: "Quotas also refresh when you open the panel, at most once per minute."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Text(L10n.tr("Notifications de reprise", en: "Resume notifications")).font(.headline)
        Card {
            if accounts.monitored.isEmpty {
                Text(L10n.tr("Suis d’abord un fournisseur (volet Fournisseurs).", en: "Follow a provider first in Providers.")).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                    ForEach(accounts.monitored) { p in
                        Toggle(isOn: Binding(get: { resumeAlerts.isEnabled(p) }, set: { resumeAlerts.setEnabled(p, $0) })) {
                            Text(p.name).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                Text(L10n.tr("Une notification quand une limite saturée (90 % ou plus) se réinitialise. L’autorisation de macOS n’est demandée qu’à la première case cochée.",
                             en: "A notification when a nearly exhausted limit (90% or more) resets. macOS permission is requested only when you tick the first box."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if resumeAlerts.denied {
                    Text(L10n.tr("Notifications refusées : autorise Bief dans Réglages Système › Notifications.",
                                 en: "Notifications denied: allow Bief in System Settings › Notifications."))
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        Text(L10n.tr("Onglet Essentiel", en: "Essential tab")).font(.headline)
        Card {
            if accounts.monitored.isEmpty {
                Text(L10n.tr("Suis d’abord un fournisseur (volet Fournisseurs).", en: "Follow a provider first in Providers.")).foregroundStyle(.secondary)
            } else {
                let mode = Binding<Int>(
                    get: { panel.priorityOnly ? 2 : (accounts.cardOrderMode == .highestUsage ? 1 : 0) },
                    set: { choice in
                        if choice == 2 {
                            panel.priorityOnly = true
                        } else {
                            panel.priorityOnly = false
                            accounts.cardOrderMode = choice == 1 ? .highestUsage : .custom
                        }
                    }
                )
                Picker(L10n.tr("Mode", en: "Mode"), selection: mode) {
                    Text(L10n.tr("Mes choix", en: "My choices")).tag(0)
                    Text(L10n.tr("Par charge", en: "By usage")).tag(1)
                    Text(L10n.tr("Prioritaires", en: "Priority")).tag(2)
                }
                .pickerStyle(.segmented)
                if panel.priorityOnly {
                    Text(L10n.tr("Affiche uniquement les limites à risque d’épuisement ou à finir avant renouvellement, triées par urgence.",
                                 en: "Shows only limits at risk of running out or to finish before reset, sorted by urgency."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Picker(L10n.tr("Fournisseur principal", en: "Primary provider"), selection: Binding(get: { accounts.primary }, set: { accounts.select($0) })) {
                        ForEach(accounts.monitored) { Text($0.name).tag(Provider?.some($0)) }
                    }
                    .help(L10n.tr("La barre des menus affiche son logo et sa limite la plus chargée ; il reste toujours dans Essentiel.",
                                  en: "The menu bar shows its logo and highest-used limit. It always stays in Essential."))
                    if accounts.monitored.count > 1 {
                        Text(L10n.tr("Aussi dans Essentiel", en: "Also in Essential"))
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                            ForEach(accounts.monitored.filter { $0 != accounts.primary }) { p in
                                Toggle(isOn: Binding(get: { accounts.isChecked(p) },
                                                     set: { accounts.setEssential(p, $0) })) {
                                    Text(accounts.isHidden(p) ? p.name + L10n.tr(" (masqué)", en: " (hidden)") : p.name)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .toggleStyle(.checkbox)
                                .disabled(accounts.isHidden(p))
                            }
                        }
                        .help(L10n.tr("Les fournisseurs cochés s’affichent dans Essentiel ; les autres vont dans Abonnements.", en: "Checked providers appear in Essential. The others appear in Subscriptions."))
                        if accounts.cardOrderMode == .custom {
                            Divider()
                            let list = accounts.monitored
                            VStack(spacing: 4) {
                                ForEach(Array(list.enumerated()), id: \.element.id) { index, p in
                                    let targeted = dropTarget.targetedID == p.rawValue
                                    HStack(spacing: 8) {
                                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
                                        ProviderLogo(provider: p, size: 14).foregroundStyle(panel.logoContrast.foreground)
                                        Text(p.name)
                                        if p == accounts.primary {
                                            PlanBadge(text: L10n.tr("Principal", en: "Primary"))
                                        }
                                        if accounts.isHidden(p) {
                                            Text(L10n.tr("masqué", en: "hidden")).font(.caption2).foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 4)
                                        Button { accounts.moveProvider(p, offset: -1) } label: {
                                            Image(systemName: "chevron.up").frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
                                        }
                                        .buttonStyle(.borderless)
                                        .disabled(index == 0)
                                        .accessibilityLabel(L10n.tr("Monter \(p.name)", en: "Move \(p.name) up"))
                                        Button { accounts.moveProvider(p, offset: 1) } label: {
                                            Image(systemName: "chevron.down").frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
                                        }
                                        .buttonStyle(.borderless)
                                        .disabled(index == list.count - 1)
                                        .accessibilityLabel(L10n.tr("Descendre \(p.name)", en: "Move \(p.name) down"))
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
                                Button(L10n.tr("Réinitialiser l’ordre", en: "Reset order")) { accounts.resetProviderOrder() }
                                    .font(.caption)
                            }
                        } else {
                            Text(L10n.tr("Les cartes avec les limites les plus élevées apparaissent en premier.", en: "Cards with the highest usage appear first."))
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        if accounts.monitored.count > 1 {
            Text(L10n.tr("Cartes affichées", en: "Visible cards")).font(.headline)
            Text(L10n.tr("Masquer une carte la retire du panneau et de la barre ; son quota reste suivi.", en: "Hiding a card removes it from the panel and menu bar. Its quota is still tracked."))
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
                        .help(p == accounts.primary ? L10n.tr("Le fournisseur principal reste affiché.", en: "The primary provider stays visible.") : "")
                    }
                }
            }
        }
        Card {
            Toggle(isOn: $shares.shown) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("Répartition des modèles", en: "Model usage breakdown"))
                    let sources = L10n.list(["Claude Code", "Codex", "Mistral Vibe"] + SharesModel.effectiveTokenSources.map(\.name))
                    Text(L10n.tr("Compte les tokens dans les journaux locaux de \(sources).",
                                 en: "Counts tokens in local logs from \(sources)."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            Toggle(isOn: $panel.showMacStatus) {
                Text(L10n.tr("Mémoire et température du Mac", en: "Mac memory and temperature")).frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            Toggle(isOn: $panel.showTasksButton) {
                Text(L10n.tr("Bouton Tâches dans le panneau", en: "Tasks button in panel")).frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            Toggle(isOn: $panel.showBudget) {
                Text(L10n.tr("Mon budget dans Abonnements", en: "My budget in Subscriptions")).frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            Toggle(isOn: $panel.showArbitrage) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("Indices d’arbitrage", en: "Arbitrage hints"))
                    Text(L10n.tr("Quota qui va se perdre, équivalent API estimé, abonnement inutilisé. Lit les journaux de Claude Code sur ce Mac.",
                                 en: "Quota about to be lost, estimated API equivalent, unused subscription. Reads Claude Code logs on this Mac."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            if ExtensionSlots.usesBuiltinLocalModels && !localModels.servers.isEmpty {
                Toggle(isOn: $localModels.showCard) {
                    Text(L10n.tr("Modèles locaux dans Essentiel", en: "Local models in Essential")).frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
            }
            ForEach(ExtensionSlots.displaySettings.indices, id: \.self) { index in
                ExtensionSlots.displaySettings[index]()
            }
        }
        Card {
            Toggle(isOn: $statusJSON) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("Écrire status.json pour les scripts", en: "Write status.json for scripts"))
                    Text(L10n.tr(
                        "À chaque relevé, écrit l’état des fournisseurs dans le dossier de l’application (lecture par "
                            + "l’utilisateur seul, sans clé, jeton ni chemin). Lisible avec « Bief --json ».",
                        en: "After each reading, writes provider status to the app folder (owner-only, no key, token or "
                            + "path). Readable with “Bief --json”."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            Toggle(isOn: $statusJSONBudget) {
                Text(L10n.tr("Inclure les montants de mon budget", en: "Include my budget amounts"))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).disabled(!statusJSON)
            if ExtensionSlots.usesBuiltinLocalModels {
                Toggle(isOn: $statusJSONLocalModels) {
                    Text(L10n.tr("Inclure l’état des modèles locaux", en: "Include local model status"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch).disabled(!statusJSON)
            }
        }
        Text(L10n.tr("Lanceurs rapides", en: "Quick launchers")).font(.headline)
        Card {
            let installed = panel.installedLaunchers()
            if installed.isEmpty {
                Text(L10n.tr("Aucune application compatible détectée sur ce Mac.", en: "No supported apps found on this Mac."))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(L10n.tr("Affiche en bas du panneau les applications cochées qui sont fermées.", en: "Show checked apps at the bottom of the panel when they’re closed."))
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
        let language: ResolvedLanguage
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
            version: version, language: L10n.current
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
    @ObservedObject private var languageStore = LanguageStore.shared
    @StateObject private var appearance = BarPreview()
    @AppStorage("barStyle") private var barStyle = BarStyle.arc
    @ObservedObject var accounts: Accounts

    var body: some View {
        Text(L10n.tr("Limites affichées", en: "Visible limits")).font(.headline)
        Text(L10n.tr("Jusqu’à \(BarMetrics.maximum) jauges côte à côte. Le mode automatique montre les limites prioritaires : à risque d’épuisement ou à finir avant renouvellement.",
                     en: "Show up to \(BarMetrics.maximum) gauges side by side. Automatic mode shows priority limits: at risk of running out or to finish before reset."))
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
            if accounts.barMetrics.contains(BarMetrics.automatic) {
                Divider()
                Picker(L10n.tr("Jauges en mode automatique", en: "Gauges in automatic mode"), selection: $accounts.barAutomaticLimit) {
                    Text(L10n.tr("1 max", en: "Max 1")).tag(1)
                    Text(L10n.tr("2 max", en: "Max 2")).tag(2)
                    Text(L10n.tr("3 max", en: "Max 3")).tag(3)
                }
                .pickerStyle(.segmented)
            }
        }
        Text(L10n.tr("Apparence", en: "Appearance")).font(.headline)
        Card {
            Picker(L10n.tr("Style des jauges", en: "Gauge style"), selection: $barStyle) {
                ForEach(BarStyle.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            ForEach(ExtensionSlots.barSettings.indices, id: \.self) { ExtensionSlots.barSettings[$0]() }
            if let preview { Image(nsImage: preview).renderingMode(.template).accessibilityLabel(L10n.tr("Aperçu de la barre", en: "Menu bar preview")) }
        }
    }

    // Les jauges actuelles, à défaut un exemple, rendus comme dans la barre : image modèle, teintée selon l'apparence.
    private var preview: NSImage? {
        var gauges = accounts.barPresentation.gauges
        if gauges.isEmpty {
            gauges = [BarGauge(provider: accounts.primary ?? .claude,
                               quota: Quota(id: "apercu", title: L10n.tr("5 heures", en: "5 hours"), used: 62, reset: nil, weekly: false, period: "5 h"))]
        }
        return appearance.image(gauges: gauges, style: barStyle)
    }
}
