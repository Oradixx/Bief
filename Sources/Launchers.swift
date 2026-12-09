// Boutons « ouvrir une application » du panneau, pour les applications déclarées (`ExtensionSlots.launchers`) qui sont
// installées mais pas lancées.

import AppKit
import SwiftUI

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

    @MainActor static func current() -> [ClosedApp] {
        find(ExtensionSlots.launchers,
             locate: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
             isRunning: { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty })
    }
}

struct LaunchersRow: View {
    let apps: [ClosedApp]
    let opened: @MainActor () -> Void
    var showsQuit = false

    var body: some View {
        HStack(spacing: 10) {
            if !apps.isEmpty { Text("Ouvrir").font(.caption).foregroundStyle(.secondary) }
            ForEach(apps) { app in
                Button {
                    NSWorkspace.shared.openApplication(at: app.url, configuration: .init()) { _, _ in
                        Task { @MainActor in opened() }
                    }
                } label: {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().frame(width: 18, height: 18)
                }
                .buttonStyle(.plain).help("Ouvrir \(app.name)").accessibilityLabel("Ouvrir \(app.name)")
            }
            if showsQuit {
                Spacer()
                Button("Quitter") { ExtensionSlots.quit() }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
