import Foundation
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case fr
    case en

    static let storageKey = "appLanguage"
    var id: String { rawValue }

    var name: String {
        switch self {
        case .system: return L10n.tr("Système", en: "System")
        case .fr: return "Français"
        case .en: return "English"
        }
    }

    func resolved(preferredLanguages: [String] = Locale.preferredLanguages) -> ResolvedLanguage {
        switch self {
        case .fr: return .fr
        case .en: return .en
        case .system:
            let first = preferredLanguages.first?.lowercased() ?? ""
            return first.hasPrefix("fr") ? .fr : .en
        }
    }
}

enum ResolvedLanguage: String, Equatable {
    case fr
    case en

    var locale: Locale {
        switch self {
        case .fr: return Locale(identifier: "fr_FR")
        case .en: return Locale(identifier: "en_US")
        }
    }
}

enum L10n {
    private static let lock = NSLock()
    private static var _override: ResolvedLanguage?

    /// Force une langue en mémoire (tests) sans toucher `UserDefaults`.
    static var override: ResolvedLanguage? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _override
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _override = newValue
        }
    }

    static var stored: AppLanguage {
        let raw = UserDefaults.standard.string(forKey: AppLanguage.storageKey)
        return raw.flatMap(AppLanguage.init(rawValue:)) ?? .system
    }

    static var current: ResolvedLanguage {
        if let forced = override { return forced }
        return stored.resolved()
    }

    static var isFrench: Bool { current == .fr }
    static var locale: Locale { current.locale }

    static func tr(_ fr: String, en: String) -> String {
        current == .fr ? fr : en
    }

    static func percent(_ value: Int) -> String {
        isFrench ? "\(value) %" : "\(value)%"
    }

    static func lessThanOnePercent() -> String {
        isFrench ? "< 1 %" : "< 1%"
    }

    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return isFrench ? "\(items[0]) et \(items[1])" : "\(items[0]) and \(items[1])"
        default:
            let head = items.dropLast().joined(separator: ", ")
            return isFrench ? "\(head) et \(items.last!)" : "\(head), and \(items.last!)"
        }
    }
}

@MainActor
final class LanguageStore: ObservableObject {
    static let shared = LanguageStore()

    @Published var language: AppLanguage {
        didSet {
            guard language != oldValue else { return }
            UserDefaults.standard.set(language.rawValue, forKey: AppLanguage.storageKey)
        }
    }

    var resolved: ResolvedLanguage {
        L10n.override ?? language.resolved()
    }

    var locale: Locale { resolved.locale }

    private init() {
        self.language = L10n.stored
    }
}
