import AppKit
import Combine
import SwiftUI

@main
@MainActor
final class Bief: NSObject, NSApplicationDelegate {
    private let accounts = Accounts()
    private let shares = SharesModel()
    private let plans = PlanStore()
    private lazy var budget = BudgetModel(journal: accounts.journal, plans: plans)
    private let panelModel = PanelModel()
    private let settings = SettingsModel()
    private let tasksStore = ProjectTasksStore()
    private var item: NSStatusItem!
    private let panel = NSPopover()
    private lazy var panelHost: NSHostingController<QuotasPanel> = {
        let host = NSHostingController(rootView: QuotasPanel(
            accounts: accounts, shares: shares, budget: budget, panel: panelModel,
            open: { [weak self] in self?.showSettings($0) },
            openTasks: { [weak self] in self?.showTasks() }))
        host.sizingOptions.insert(.preferredContentSize)
        return host
    }()
    private struct BarRenderSignature: Equatable {
        let style: BarStyle
        let gauges: [BarGauge]
        let fallback: Provider?
        let hasAccessory: Bool
        let accessoryDescription: String?
        let accessoryLeading: Bool?
        let scale: CGFloat
        let title: String
        let extensionVersion: UInt64
        let language: ResolvedLanguage
    }

    private var preparedPanelLimit: CGFloat?
    private var window: NSWindow?
    private var tasksWindow: NSWindow?
    private var tasksFocusObserver: AnyCancellable?
    private var observer: AnyCancellable?
    private var styleObserver: AnyCancellable?
    private var extensionObserver: AnyCancellable?
    private var statusObserver: AnyCancellable?
    private var keyRequestObserver: AnyCancellable?
    private var timer: Timer?
    private var fastTimer: Timer?
    private var lastBarSignature: BarRenderSignature?
    private var barExtensionVersion: UInt64 = 0
    private var iconUpdateScheduled = false

    static func main() {
        // Avant `Bief()`, qui lit les réglages et le journal d’après les fournisseurs et le dossier déclarés.
        AppExtensions.register()
        if ProcessInfo.processInfo.environment["BIEF_CHECK_EXTENSIONS"] != nil {
            fputs("Le crochet de démarrage n’a pas confirmé son exécution.\n", stderr)
            exit(78)
        }
        ProviderRegistry.registerDefault(OpenCodeProvider.definition)
        ProviderRegistry.registerDefault(OpenRouterProvider.definition)
        CustomProviderStore.shared.loadAndRegister()
        if StatusCommand.requested(CommandLine.arguments) {
            ProviderRegistry.seal()
            runStatusCommand(refresh: CommandLine.arguments.contains("--refresh"))
        }
        let app = NSApplication.shared
        ProviderRegistry.seal()
        let delegate = Bief()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    private var statusFile: URL { AppIdentity.dataDirectory.appendingPathComponent(StatusExport.fileName) }
    private lazy var statusWriter = StatusWriter(file: statusFile)

    private func scheduleStatusExport() {
        guard StatusOptions().enabled else { return }
        statusWriter.schedule { [weak self] in
            guard let self else { return nil }
            let options = StatusOptions()
            guard options.enabled else { return nil }
            let servers = LocalModelsStore.shared.enabledServers.map { ($0, LocalModelsStore.shared.status(for: $0)) }
            return accounts.statusSnapshot(app: AppIdentity.name, options: options,
                                           payments: accounts.journal.payments,
                                           localServers: ExtensionSlots.usesBuiltinLocalModels ? servers : [])
        }
    }

    /// `Bief --json` : affiche le dernier `status.json` puis quitte, sans interface. `--refresh` relit d’abord les
    /// fournisseurs suivis (au plus 90 s), sans toucher au journal d’historique de l’application.
    private static func runStatusCommand(refresh: Bool) -> Never {
        let file = AppIdentity.dataDirectory.appendingPathComponent(StatusExport.fileName)
        if refresh {
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("bief-refresh-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: scratch) }
            let accounts = Accounts(journal: UsageJournal(directory: scratch))
            let targets = accounts.monitored
            targets.forEach { accounts.refresh($0) }
            let deadline = Date().addingTimeInterval(90)
            while Date() < deadline, targets.contains(where: { accounts.states[$0] == .loading }) {
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
            let options = StatusOptions()
            let servers = LocalModelsStore.shared.enabledServers.map { ($0, LocalModelsStore.shared.status(for: $0)) }
            let snapshot = accounts.statusSnapshot(
                app: AppIdentity.name, options: options, payments: UsageJournal(directory: AppIdentity.dataDirectory).payments,
                localServers: options.includeLocalModels && ExtensionSlots.usesBuiltinLocalModels ? servers : [])
            if let data = try? StatusExport.encode(snapshot) { try? StatusExport.write(data, to: file) }
        }
        let result = StatusCommand.output(file: file)
        if let data = result.data {
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
        }
        if let error = result.error { fputs(error, stderr) }
        exit(result.code)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        tasksStore.restoreInbox()
        keyRequestObserver = NotificationCenter.default.publisher(for: .openRouterKeyRequested)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.showSettings(.providers) }
        budget.following = { [weak accounts] in accounts?.enabled.map(\.rawValue) ?? [] }
        budget.detectedPlan = { [weak accounts] key in
            Provider(rawValue: key).flatMap { accounts?.readings[$0]?.value.plan }
        }
        // Équivalent API : lu seulement avec un abonnement Claude payant déclaré et les indices activés.
        shares.wantsMonthly = { [weak self] in
            guard let self else { return false }
            return self.panelModel.showArbitrage && (self.budget.payment(BuiltinProvider.claude.rawValue)?.monthly ?? 0) > 0
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        panel.behavior = .transient
        panel.animates = false
        panel.contentViewController = panelHost
        // Préparer la première taille d’ancrage pendant le lancement.
        if let screen = item.button?.window?.screen { preparePanel(for: screen) }
        observer = accounts.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in self?.scheduleIconUpdate() }
        styleObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in
                self?.updateSettingsTitle()
                self?.scheduleIconUpdate()
            }
        extensionObserver = NotificationCenter.default.publisher(for: ExtensionSlots.barNeedsUpdate)
            .receive(on: RunLoop.main).sink { [weak self] _ in
                self?.barExtensionVersion &+= 1
                self?.scheduleIconUpdate()
            }
        statusObserver = Publishers.MergeMany([
            accounts.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            accounts.journal.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            LocalModelsStore.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).map { _ in () }.eraseToAnyPublisher(),
        ]).receive(on: RunLoop.main).sink { [weak self] in self?.scheduleStatusExport() }
        updateIcon()
        accounts.refreshDue()
        ResumeAlerts.shared.attach(accounts)
        refreshPlans()
        DispatchQueue.main.async { [weak self] in self?.panelModel.refresh() }
        if accounts.enabled.isEmpty && !UserDefaults.standard.bool(forKey: "welcomed") { showSettings(.providers) }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.accounts.refreshDue(); ResumeAlerts.shared.check(); self?.refreshPlans(); self?.updateIcon() }
        }
        // Un complément relu plus vite que chaque minute : seules les relectures échues partent, le reste attend.
        let beat = Accounts.heartbeat()
        if beat < 60 {
            fastTimer = Timer.scheduledTimer(withTimeInterval: beat, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.accounts.refreshDue(discovering: false) }
            }
        }
    }

    // Les prix ne sont relus en ligne que pour les abonnements suivis ou payés.
    private func refreshPlans() {
        let wanted = Set(accounts.enabled.map(\.rawValue)).union(accounts.journal.payments.keys)
        Task { await plans.refreshIfDue(for: wanted) }
    }

    private func scheduleIconUpdate() {
        guard !iconUpdateScheduled else { return }
        iconUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.iconUpdateScheduled = false
            self.updateIcon()
        }
    }

    private func updateIcon() {
        guard let button = item?.button else { return }
        var title: String
        let accessory = ExtensionSlots.barAccessory?()
        let (gauges, fallback) = accounts.barPresentation
        let style = BarStyle.current
        if !gauges.isEmpty {
            title = gauges.map(\.summary).joined(separator: "\n")
        } else {
            title = accounts.primary.map { "\($0.name) · \(accounts.status($0))" }
                ?? L10n.tr("Configurer les fournisseurs", en: "Configure providers")
        }
        if let description = accessory?.description { title += " · \(description)" }
        let scale = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let signature = BarRenderSignature(
            style: style, gauges: gauges, fallback: fallback,
            hasAccessory: accessory != nil, accessoryDescription: accessory?.description,
            accessoryLeading: accessory?.leading, scale: scale, title: title,
            extensionVersion: barExtensionVersion, language: L10n.current
        )
        guard signature != lastBarSignature else { return }
        lastBarSignature = signature
        if !gauges.isEmpty {
            let spacing: CGFloat = accessory?.leading == true ? (gauges.count >= BarMetrics.maximum ? 3 : 7) : 4
            button.image = barImage(BarLabel(accessory: accessory, spacing: spacing) {
                BarGauges(gauges: gauges, style: style)
            }, scale: scale)
        } else {
            if let provider = fallback {
                button.image = barImage(BarLabel(accessory: accessory, spacing: accessory?.leading == true ? 7 : 4) {
                    BarLogo(provider: provider)
                }, scale: scale)
            } else if let accessory {
                button.image = barImage(BarLabel(accessory: accessory) { Image(systemName: "gauge.medium") }, scale: scale)
            } else {
                button.image = NSImage(systemSymbolName: "gauge.medium", accessibilityDescription: nil)
            }
        }
        button.toolTip = "\(AppIdentity.name) · \(title)"
        button.setAccessibilityLabel(AppIdentity.name)
        button.setAccessibilityValue(title)
    }

    private func barImage(_ content: some View, scale: CGFloat) -> NSImage? {
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        let image = renderer.nsImage
        image?.isTemplate = true
        return image
    }

    @objc private func togglePanel() {
        if panel.isShown { panel.performClose(nil); return }
        guard let button = item.button, let screen = button.window?.screen else { return }
        preparePanel(for: screen)
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isShown else { return }
            self.accounts.refreshOnOpen()
            self.shares.refresh()
            self.plans.reload()
            self.panelModel.refresh()
            if ExtensionSlots.usesBuiltinLocalModels { LocalModelsStore.shared.refresh() }
            ExtensionSlots.notifyPanelWillOpen()
        }
    }

    private func preparePanel(for screen: NSScreen) {
        let limit = PanelLayout.contentLimit(visibleHeight: screen.visibleFrame.height)
        if preparedPanelLimit != limit {
            preparedPanelLimit = limit
            panelHost.rootView.contentHeightLimit = limit
        }
        // AppKit choisit l’ancrage dans show(). On utilise le contenu déjà chargé et borné.
        panelHost.view.layoutSubtreeIfNeeded()
        panel.contentSize = panelHost.view.fittingSize
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if let screen = item.button?.window?.screen { preparePanel(for: screen) }
    }

    private func showSettings(_ pane: SettingsPane) {
        panel.performClose(nil)
        accounts.discover()
        plans.reload()
        panelModel.refreshInstalledLaunchers()
        settings.pane = pane
        if window == nil {
            let content = SettingsView(settings: settings, accounts: accounts, shares: shares, budget: budget,
                                       panel: panelModel, finish: { [weak self] in
                UserDefaults.standard.set(true, forKey: "welcomed")
                self?.window?.close()
            })
            let w = NSWindow(contentViewController: NSHostingController(rootView: content))
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            w.setContentSize(NSSize(width: 760, height: 540))
            w.contentMinSize = NSSize(width: 710, height: 450)
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        updateSettingsTitle()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func showTasks() {
        panel.performClose(nil)
        tasksStore.reloadIfChanged()
        tasksStore.checkInbox()
        if tasksWindow == nil {
            let content = ProjectTasksView(store: tasksStore)
            let w = NSWindow(contentViewController: NSHostingController(rootView: content))
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            w.setContentSize(NSSize(width: 560, height: 380))
            w.contentMinSize = NSSize(width: 480, height: 320)
            w.isReleasedWhenClosed = false
            w.center()
            tasksWindow = w
            tasksFocusObserver = NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification, object: w)
                .receive(on: RunLoop.main).sink { [weak self] _ in self?.tasksStore.reloadIfChanged() }
        }
        updateSettingsTitle()
        NSApp.activate(ignoringOtherApps: true)
        tasksWindow?.makeKeyAndOrderFront(nil)
    }

    private func updateSettingsTitle() {
        window?.title = "\(L10n.tr("Réglages", en: "Settings")) · \(AppIdentity.name)"
        tasksWindow?.title = "\(L10n.tr("Tâches", en: "Tasks")) · \(AppIdentity.name)"
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        accounts.returnedFromLogin()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings(.providers)
        return true
    }
}
