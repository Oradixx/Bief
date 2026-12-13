// Notifications de reprise : une fenêtre de quota presque épuisée (≥ 90 %) vient de se réinitialiser.
//
// `ResumeDetector` est pur (aucune horloge, aucun réglage, aucune notification) et se teste seul. `ResumeAlerts` le
// branche sur les relevés, mémorise l'état entre les relances et pose un minuteur ponctuel sur l'heure de réinitialisation
// connue : la cadence de relevé (15 min par défaut) ne retarde donc pas l'annonce.

import Combine
import Foundation
import SwiftUI
import UserNotifications

// MARK: - Détection (pure)

/// État mémorisé d'une fenêtre de quota (`fournisseur/limite`).
struct ResumeWindow: Codable, Equatable {
    var provider: String
    var title: String
    /// La fenêtre a atteint le seuil et la reprise n'est pas encore annoncée.
    var saturated = false
    /// Heure de réinitialisation attendue, connue au dernier relevé saturé.
    var reset: Date?
    /// Dernière réinitialisation annoncée : jamais deux annonces pour la même.
    var notifiedReset: Date?
    /// Rappel demandé depuis la carte : prévient même si la case du fournisseur est décochée, une seule fois.
    var oneShot = false
}

enum ResumeDetector {
    /// Seuil de saturation, en pourcentage utilisé.
    static let threshold = 90.0
    /// Tolérance sur les dates de réinitialisation, que les fournisseurs arrondissent à la seconde ou à la minute.
    static let slack: TimeInterval = 60

    struct Observation: Equatable {
        let key: String
        let provider: String
        let title: String
        /// Pourcentage brut du dernier relevé ; `nil` : compteur sans plafond, ignoré.
        let used: Double?
        let reset: Date?
    }

    struct Fire: Equatable {
        let key: String
        let provider: String
        let title: String
    }

    /// Un pas pour une fenêtre. `reading` : dernier relevé connu, ou `nil` s'il n'y en a plus (seule la date compte alors).
    static func step(_ old: ResumeWindow, reading: (used: Double?, reset: Date?)?, enabled: Bool,
                     now: Date) -> (window: ResumeWindow, fire: Bool) {
        var s = old
        guard enabled || s.oneShot else {
            s.saturated = false
            s.reset = nil
            return (s, false)
        }
        if let reading, let used = reading.used {
            if used >= threshold {
                if s.saturated {
                    if let known = s.reset, let r = reading.reset, r > known + slack {
                        // Nouvelle fenêtre déjà saturée : on attend la suivante.
                        s.reset = r
                        return (s, false)
                    }
                    if s.reset == nil, let r = reading.reset, r > now { s.reset = r }
                } else if canArm(s, reset: reading.reset, now: now) {
                    s.saturated = true
                    s.reset = reading.reset
                }
            } else if s.saturated {
                // Le taux est retombé. Une simple décroissance dans la même fenêtre n'est pas une reprise.
                let renewed = s.reset == nil || reading.reset == nil
                    || reading.reset! > s.reset! + slack || s.reset! <= now
                if renewed { return (fired(s), true) }
                return (s, false)
            }
        }
        if s.saturated, let r = s.reset, r <= now { return (fired(s), true) }
        return (s, false)
    }

    private static func canArm(_ s: ResumeWindow, reset: Date?, now: Date) -> Bool {
        guard let reset else { return true }
        if reset <= now { return false }  // relevé périmé : la fenêtre est déjà renouvelée
        if let notified = s.notifiedReset, reset <= notified + slack { return false }
        return true
    }

    private static func fired(_ old: ResumeWindow) -> ResumeWindow {
        var s = old
        s.notifiedReset = s.reset ?? s.notifiedReset
        s.saturated = false
        s.reset = nil
        s.oneShot = false
        return s
    }

    /// Passe toutes les fenêtres connues. `enabled` : identifiants des fournisseurs dont la case est cochée.
    static func run(states: [String: ResumeWindow], observations: [Observation], enabled: Set<String>,
                    now: Date) -> (states: [String: ResumeWindow], fires: [Fire]) {
        var next = states
        var fires: [Fire] = []
        var seen = Set<String>()
        func apply(_ key: String, _ old: ResumeWindow, _ reading: (used: Double?, reset: Date?)?) {
            let result = step(old, reading: reading, enabled: enabled.contains(old.provider), now: now)
            next[key] = result.window
            if result.fire { fires.append(Fire(key: key, provider: old.provider, title: old.title)) }
        }
        for o in observations where seen.insert(o.key).inserted {
            var old = states[o.key] ?? ResumeWindow(provider: o.provider, title: o.title)
            old.title = o.title
            apply(o.key, old, (o.used, o.reset))
        }
        for (key, old) in states where !seen.contains(key) { apply(key, old, nil) }
        // Les fenêtres sans trace à garder disparaissent.
        next = next.filter { $0.value.saturated || $0.value.oneShot || $0.value.notifiedReset != nil }
        return (next, fires)
    }

    /// Prochaine échéance connue parmi les fenêtres en attente.
    static func nextReset(in states: [String: ResumeWindow]) -> Date? {
        states.values.filter(\.saturated).compactMap(\.reset).min()
    }

    static func message(provider: String, window: String) -> String {
        let suffix = window.isEmpty ? "" : " (\(window))"
        return L10n.tr("Quota \(provider) réinitialisé\(suffix) : tu peux reprendre",
                       en: "\(provider) quota reset\(suffix): you can resume")
    }
}

// MARK: - Notification système

@MainActor
protocol ResumeNotifier: AnyObject {
    func requestAuthorization() async -> Bool
    func post(id: String, body: String)
}

@MainActor
final class SystemResumeNotifier: NSObject, ResumeNotifier, UNUserNotificationCenterDelegate {
    /// Hors d'un .app (essais), le centre de notifications n'existe pas.
    private var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil { center.delegate = self }
        return center
    }

    func requestAuthorization() async -> Bool {
        guard let center else { return false }
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func post(id: String, body: String) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = "Bief"
        content.body = body
        content.sound = .default
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void) {
        handler([.banner, .sound])
    }
}

// MARK: - Moteur

@MainActor
final class ResumeAlerts: ObservableObject {
    static let shared = ResumeAlerts()

    private static let providersKey = "resumeAlertProviders"
    private static let statesKey = "resumeAlertStates"

    /// Fournisseurs dont la case est cochée.
    @Published private(set) var enabled: Set<String>
    /// Rappels uniques en attente, par fenêtre.
    @Published private(set) var watched: Set<String> = []
    /// L'autorisation a été refusée au dernier essai.
    @Published private(set) var denied = false

    private let defaults: UserDefaults
    private let notifier: ResumeNotifier
    private var states: [String: ResumeWindow]
    private weak var accounts: Accounts?
    private var subscription: AnyCancellable?
    private var timer: Timer?

    init(defaults: UserDefaults = .standard, notifier: ResumeNotifier? = nil) {
        self.defaults = defaults
        self.notifier = notifier ?? SystemResumeNotifier()
        enabled = Set(defaults.stringArray(forKey: Self.providersKey) ?? [])
        states = defaults.data(forKey: Self.statesKey)
            .flatMap { try? JSONDecoder().decode([String: ResumeWindow].self, from: $0) } ?? [:]
        watched = Set(states.filter { $0.value.oneShot }.keys)
    }

    /// Branche le moteur sur les relevés : à chaque nouveau relevé, puis à chaque battement de l'application.
    func attach(_ accounts: Accounts) {
        self.accounts = accounts
        subscription = accounts.$readings.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.check()
        }
        check()
    }

    func isEnabled(_ provider: Provider) -> Bool { enabled.contains(provider.rawValue) }

    /// Cocher demande l'autorisation ; refusée, la case reste décochée.
    func setEnabled(_ provider: Provider, _ on: Bool) {
        if !on {
            enabled.remove(provider.rawValue)
            saveEnabled()
            check()
            return
        }
        Task {
            if await notifier.requestAuthorization() {
                denied = false
                enabled.insert(provider.rawValue)
                saveEnabled()
                check()
            } else {
                denied = true
            }
        }
    }

    func isWatching(_ provider: Provider, quota: Quota) -> Bool { watched.contains(key(provider, quota)) }

    /// « Me prévenir à la reprise » : un rappel unique pour cette fenêtre.
    func watchOnce(_ provider: Provider, quota: Quota) {
        Task {
            guard await notifier.requestAuthorization() else {
                denied = true
                return
            }
            denied = false
            let k = key(provider, quota)
            var window = states[k] ?? ResumeWindow(provider: provider.rawValue, title: quota.title)
            window.title = quota.title
            window.oneShot = true
            window.saturated = true
            window.reset = quota.reset
            states[k] = window
            persist()
            check()
        }
    }

    func cancelWatch(_ provider: Provider, quota: Quota) {
        let k = key(provider, quota)
        guard var window = states[k] else { return }
        window.oneShot = false
        if !enabled.contains(provider.rawValue) { window.saturated = false }
        states[k] = window
        persist()
        check()
    }

    func check(now: Date = Date()) {
        var observations: [ResumeDetector.Observation] = []
        if let accounts {
            for p in accounts.monitored {
                guard let limits = accounts.readings[p]?.value.limits else { continue }
                for q in limits where q.used != nil {
                    observations.append(.init(key: key(p, q), provider: p.rawValue, title: q.title, used: q.used, reset: q.reset))
                }
            }
        }
        let result = ResumeDetector.run(states: states, observations: observations, enabled: enabled, now: now)
        if result.states != states {
            states = result.states
            persist()
        }
        for fire in result.fires {
            let name = Provider(rawValue: fire.provider)?.name ?? fire.provider
            notifier.post(id: "resume-\(fire.key)",
                          body: ResumeDetector.message(provider: name, window: fire.title))
            if let p = Provider(rawValue: fire.provider) { accounts?.refresh(p) }
        }
        let watching = Set(states.filter { $0.value.oneShot }.keys)
        if watching != watched { watched = watching }
        schedule(now: now)
    }

    /// Minuteur ponctuel sur la prochaine réinitialisation connue.
    private func schedule(now: Date) {
        timer?.invalidate()
        timer = nil
        guard let next = ResumeDetector.nextReset(in: states) else { return }
        let delay = max(1, next.timeIntervalSince(now) + 2)
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
    }

    private func key(_ provider: Provider, _ quota: Quota) -> String { "\(provider.rawValue)/\(quota.id)" }

    private func saveEnabled() { defaults.set(enabled.sorted(), forKey: Self.providersKey) }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(states), forKey: Self.statesKey)
    }
}

// MARK: - Carte

/// Sous une limite presque épuisée : demande un rappel unique à la reprise.
struct ResumeWatchButton: View {
    @ObservedObject private var alerts = ResumeAlerts.shared
    let provider: Provider
    let quota: Quota
    var compact = false

    var body: some View {
        let now = Date()
        if let used = quota.used, used >= ResumeDetector.threshold, quota.reset.map({ $0 > now }) ?? true {
            let watching = alerts.isWatching(provider, quota: quota)
            let label = watching ? L10n.tr("Rappel activé", en: "Reminder on") : L10n.tr("Me prévenir à la reprise", en: "Notify me on resume")
            VStack(alignment: .leading, spacing: 2) {
                Button {
                    if watching { alerts.cancelWatch(provider, quota: quota) } else { alerts.watchOnce(provider, quota: quota) }
                } label: {
                    if compact {
                        Image(systemName: watching ? "bell.fill" : "bell")
                    } else {
                        Label(label, systemImage: watching ? "bell.fill" : "bell")
                    }
                }
                .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                .help(watching ? L10n.tr("Annuler le rappel", en: "Cancel the reminder") : label)
                .accessibilityLabel(label)
                if alerts.denied {
                    Text(L10n.tr("Notifications refusées : autorise Bief dans Réglages Système › Notifications.",
                                 en: "Notifications denied: allow Bief in System Settings › Notifications."))
                        .font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
