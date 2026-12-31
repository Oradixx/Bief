// Boîte de réception des tâches (désactivée par défaut) : dans un dossier choisi par l'utilisateur, synchronisé avec le
// téléphone (iCloud Drive, Syncthing…), chaque fichier .txt devient une tâche. Un fichier n'est supprimé qu'une fois la
// tâche enregistrée ; son identifiant de tâche, tiré du nom, de la date et du contenu, empêche de l'ajouter deux fois.

import CryptoKit
import Foundation

struct InboxStamp: Equatable, Sendable {
    let seconds: Int
    let nanoseconds: Int
    let size: Int64
}

struct InboxFile: Sendable {
    let url: URL
    let stamp: InboxStamp
    let data: Data
    let text: String
    /// Identifiant de tâche : `origin` (nom et contenu) suivi de la date du fichier.
    let origin: String
    let taskID: String
}

struct InboxScan: Sendable {
    var ready: [InboxFile] = []
    /// Fichiers laissés en place : vides, trop gros ou illisibles.
    var rejected = 0
}

enum TaskInbox {
    static let maxBytes = 8_192
    /// Un fichier touché depuis moins longtemps est peut-être encore en cours d'écriture : on le reprendra.
    static let settleDelay: TimeInterval = 5
    /// Fichier présent mais dont le contenu n'est pas encore téléchargé (iCloud Drive).
    private static let datalessFlag: UInt32 = 0x4000_0000

    /// Les .txt visibles du dossier ; les fichiers temporaires de synchronisation sont cachés, donc ignorés.
    static func candidates(in folder: URL) -> [URL]? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
        return entries.filter { $0.pathExtension.lowercased() == "txt" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Lecture seule ; nil si le dossier est inaccessible.
    static func scan(_ folder: URL, now: Date = Date()) -> InboxScan? {
        guard let urls = candidates(in: folder) else { return nil }
        var result = InboxScan()
        for url in urls {
            var info = stat()
            // lstat : les liens symboliques et les dossiers ne sont pas suivis.
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            if info.st_flags & datalessFlag != 0 {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                continue
            }
            let stamp = stamp(info)
            let modified = Date(timeIntervalSince1970: TimeInterval(stamp.seconds))
            if abs(now.timeIntervalSince(modified)) < settleDelay { continue }
            guard stamp.size <= maxBytes, let data = try? Data(contentsOf: url) else {
                result.rejected += 1
                continue
            }
            if Self.stamp(at: url) != stamp { continue }  // modifié pendant la lecture
            guard var text = String(data: data, encoding: .utf8) else {
                result.rejected += 1
                continue
            }
            if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
            text = ProjectTaskItem.clean(text)
            guard !text.isEmpty else {
                result.rejected += 1
                continue
            }
            var hash = SHA256()
            hash.update(data: Data("\(url.lastPathComponent)\n".utf8))
            hash.update(data: data)
            let digest = hash.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
            let origin = "inbox:\(digest):"
            result.ready.append(InboxFile(url: url, stamp: stamp, data: data, text: text, origin: origin,
                                          taskID: origin + "\(stamp.seconds).\(stamp.nanoseconds)"))
        }
        return result
    }

    static func stamp(at url: URL) -> InboxStamp? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return stamp(info)
    }

    private static func stamp(_ info: stat) -> InboxStamp {
        InboxStamp(seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec, size: info.st_size)
    }
}

extension ProjectTasksStore {
    static let inboxDefaultsKey = "tasksInboxFolder"

    /// Enregistre les tâches lues, puis seulement retire leurs fichiers. Renvoie le nombre de tâches ajoutées.
    @discardableResult
    func importInbox(_ scan: InboxScan, folder: URL) -> Int {
        guard !scan.ready.isEmpty else { return 0 }
        let path = ProjectEntry.normalizePath(folder.path)
        var added = 0
        let saved: Bool? = mutate { projects in
            added = 0
            for file in scan.ready {
                // Déjà enregistré : même fichier, ou même nom et contenu encore à faire (resynchronisé avec une autre date).
                if projects.contains(where: { $0.tasks.contains {
                    $0.id == file.taskID || (!$0.done && $0.id.hasPrefix(file.origin))
                } }) { continue }
                let index: Int
                if let existing = projects.firstIndex(where: { $0.path == path }) {
                    index = existing
                } else {
                    projects.append(ProjectEntry(name: L10n.tr("Boîte de réception", en: "Inbox"), path: path))
                    index = projects.count - 1
                }
                projects[index].tasks.append(ProjectTaskItem(id: file.taskID, text: file.text))
                added += 1
            }
            return (true, added > 0)
        }
        guard saved == true else { return 0 }  // rien d'enregistré : les fichiers restent
        for file in scan.ready
        where TaskInbox.stamp(at: file.url) == file.stamp && (try? Data(contentsOf: file.url)) == file.data {
            try? FileManager.default.removeItem(at: file.url)
        }
        return added
    }

    /// Au démarrage de l'application : reprend le dossier choisi.
    func restoreInbox() {
        watchInbox(UserDefaults.standard.string(forKey: Self.inboxDefaultsKey)
            .map { URL(fileURLWithPath: $0, isDirectory: true) })
    }

    /// nil désactive la boîte de réception.
    func setInbox(_ folder: URL?) {
        UserDefaults.standard.set(folder?.path, forKey: Self.inboxDefaultsKey)
        watchInbox(folder)
    }

    private func watchInbox(_ folder: URL?) {
        inboxFolder = folder
        inboxRejected = 0
        isInboxMissing = false
        inboxTimer?.invalidate()
        inboxTimer = nil
        guard folder != nil else { return }
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkInbox() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        inboxTimer = timer
        checkInbox()
    }

    /// Lecture hors du fil principal : un fichier distant peut être lent à lire.
    func checkInbox() {
        guard let folder = inboxFolder, !isCheckingInbox else { return }
        isCheckingInbox = true
        Task { @MainActor in
            let scan = await Task.detached(priority: .utility) { TaskInbox.scan(folder) }.value
            isCheckingInbox = false
            guard inboxFolder == folder else { return }
            isInboxMissing = scan == nil
            inboxRejected = scan?.rejected ?? 0
            if let scan { importInbox(scan, folder: folder) }
        }
    }
}
