// Boutons « ouvrir une application » du panneau, pour les applications configurées qui sont installées mais pas lancées.

import AppKit
import SwiftUI

struct LauncherOption: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let bundleIDs: [String]
    let prechecked: Bool

    init(id: String, name: String, bundleIDs: [String]? = nil, prechecked: Bool = true) {
        self.id = id
        self.name = name
        self.bundleIDs = bundleIDs ?? [id]
        self.prechecked = prechecked
    }
}

enum LauncherCatalog {
    static let defaultsKey = "enabledLaunchers"

    static let presets: [LauncherOption] = [
        LauncherOption(id: "com.anthropic.claudefordesktop", name: "Claude", prechecked: true),
        LauncherOption(id: "com.openai.chat", name: "ChatGPT", prechecked: true),
        LauncherOption(id: "com.openai.codex", name: "Codex", prechecked: true),
        LauncherOption(id: "com.google.GeminiMacOS", name: "Gemini", prechecked: true),
        LauncherOption(id: "com.google.antigravity", name: "Antigravity",
                       bundleIDs: ["com.google.antigravity", "com.google.antigravity-ide"], prechecked: true),
        LauncherOption(id: "com.todesktop.230313mzl4w4u92", name: "Cursor", prechecked: true),
        LauncherOption(id: "com.exafunction.windsurf", name: "Windsurf", prechecked: true),
        LauncherOption(id: "dev.zed.Zed", name: "Zed", prechecked: true),
        LauncherOption(id: "dev.kiro.desktop", name: "Kiro", prechecked: true),
        LauncherOption(id: "com.t3tools.t3code", name: "T3 Code", prechecked: true),
        LauncherOption(id: "com.microsoft.VSCode", name: "VS Code", prechecked: true),
        LauncherOption(id: "com.mitchellh.ghostty", name: "Ghostty", prechecked: true),
        LauncherOption(id: "com.apple.Terminal", name: "Terminal", prechecked: false),
    ]

    static func allOptions(extensionLaunchers: [(bundleID: String, name: String)] = []) -> [LauncherOption] {
        var result: [LauncherOption] = []
        var seen = Set<String>()
        for launcher in extensionLaunchers {
            guard seen.insert(launcher.bundleID).inserted else { continue }
            result.append(LauncherOption(id: launcher.bundleID, name: launcher.name, prechecked: true))
        }
        for preset in presets where !preset.bundleIDs.contains(where: seen.contains) {
            result.append(preset)
        }
        return result
    }

    static func installedOptions(
        extensionLaunchers: [(bundleID: String, name: String)] = [],
        locate: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    ) -> [(option: LauncherOption, bundleID: String, url: URL)] {
        allOptions(extensionLaunchers: extensionLaunchers).compactMap { option in
            for bid in option.bundleIDs {
                if let url = locate(bid) { return (option, bid, url) }
            }
            return nil
        }
    }

    static func enabledIDs(
        defaults: UserDefaults = .standard,
        extensionLaunchers: [(bundleID: String, name: String)] = []
    ) -> Set<String> {
        if let stored = defaults.stringArray(forKey: defaultsKey) { return Set(stored) }
        if !extensionLaunchers.isEmpty { return Set(extensionLaunchers.map(\.bundleID)) }
        return Set(presets.filter(\.prechecked).map(\.id))
    }

    static func setEnabled(
        _ id: String,
        _ on: Bool,
        defaults: UserDefaults = .standard,
        extensionLaunchers: [(bundleID: String, name: String)] = []
    ) {
        var set = enabledIDs(defaults: defaults, extensionLaunchers: extensionLaunchers)
        if on { set.insert(id) } else { set.remove(id) }
        defaults.set(set.sorted(), forKey: defaultsKey)
    }
}

struct ClosedApp: Identifiable, Equatable {
    let id: String  // identifiant du bundle
    let name: String
    let url: URL

    static func find(_ launchers: [(bundleID: String, name: String)],
                     locate: (String) -> URL?, isRunning: (String) -> Bool) -> [ClosedApp] {
        launchers.compactMap { launcher in
            guard !isRunning(launcher.bundleID), let url = locate(launcher.bundleID) else { return nil }
            return ClosedApp(id: launcher.bundleID, name: launcher.name, url: url)
        }
    }

    static func current(
        defaults: UserDefaults = .standard,
        extensionLaunchers: [(bundleID: String, name: String)] = [],
        locate: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
        isRunning: (String) -> Bool = { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
    ) -> [ClosedApp] {
        let enabled = LauncherCatalog.enabledIDs(defaults: defaults, extensionLaunchers: extensionLaunchers)
        return LauncherCatalog.installedOptions(extensionLaunchers: extensionLaunchers, locate: locate).compactMap { entry in
            guard enabled.contains(entry.option.id), !entry.option.bundleIDs.contains(where: isRunning) else { return nil }
            return ClosedApp(id: entry.bundleID, name: entry.option.name, url: entry.url)
        }
    }

    @MainActor static func current() -> [ClosedApp] {
        current(defaults: .standard, extensionLaunchers: ExtensionSlots.launchers)
    }
}

@MainActor
enum LauncherIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for url: URL) -> NSImage {
        let path = url.path
        if let cached = cache[path] { return cached }
        let image = NSWorkspace.shared.icon(forFile: path)
        cache[path] = image
        return image
    }
}

struct LaunchersRow: View {
    @ObservedObject private var languageStore = LanguageStore.shared
    let apps: [ClosedApp]
    var compact = false
    let opened: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(L10n.tr("Ouvrir", en: "Open")).font(.caption).foregroundStyle(.secondary).fixedSize()
            if apps.count > (compact ? 3 : 5) {
                ScrollView(.horizontal, showsIndicators: false) {
                    icons
                }
                .frame(height: 24)
            } else {
                icons
            }
        }
    }

    private var icons: some View {
        HStack(spacing: 4) {
            ForEach(apps) { app in
                Button {
                    NSWorkspace.shared.openApplication(at: app.url, configuration: .init()) { _, _ in
                        Task { @MainActor in opened() }
                    }
                } label: {
                    Image(nsImage: LauncherIcons.icon(for: app.url))
                        .resizable()
                        .frame(width: 18, height: 18)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(L10n.tr("Ouvrir \(app.name)", en: "Open \(app.name)")).accessibilityLabel(L10n.tr("Ouvrir \(app.name)", en: "Open \(app.name)"))
            }
        }
    }
}
