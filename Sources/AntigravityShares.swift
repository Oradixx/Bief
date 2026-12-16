// Répartition des tokens locaux d’Antigravity (bases SQLite de conversations en lecture seule, fenêtre glissante
// de 1, 7 ou 30 jours) ; lectures de cache exclues, comme pour Claude Code, Codex, Mistral Vibe et OpenCode.

import Foundation
import SQLite3

enum AntigravityShares {
    static func conversationDirectories(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [
            ".gemini/antigravity/conversations",
            ".gemini/antigravity-cli/conversations",
            ".gemini/antigravity-ide/conversations",
        ].map { home.appendingPathComponent($0, isDirectory: true) }
    }

    /// Retire le niveau de réflexion en suffixe (« Gemini 4 Hydrogen (High) » → « Gemini 4 Hydrogen »).
    static func cleanModelName(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"\s*\((?:low|medium|high|xhigh|max|none)\)\s*$"#
        if let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(range)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private enum Protobuf {
        enum Value {
            case varint(UInt64)
            case bytes(Data)
        }

        static func fields(in data: Data) -> [(number: Int, value: Value)] {
            var result: [(Int, Value)] = []
            var index = data.startIndex
            let end = data.endIndex

            func readVarint() -> UInt64? {
                var value: UInt64 = 0
                var shift: UInt64 = 0
                while index < end {
                    let byte = data[index]
                    index = data.index(after: index)
                    if shift < 64 {
                        value |= UInt64(byte & 0x7f) << shift
                    }
                    if byte & 0x80 == 0 { return value }
                    shift += 7
                    if shift >= 70 { return nil }
                }
                return nil
            }

            while index < end {
                guard let tag = readVarint() else { return result }
                let number = Int(tag >> 3)
                let wire = Int(tag & 0x7)
                guard number > 0 else { return result }
                switch wire {
                case 0:
                    guard let v = readVarint() else { return result }
                    result.append((number, .varint(v)))
                case 1:
                    guard end - index >= 8 else { return result }
                    index += 8
                case 2:
                    guard let len64 = readVarint(), len64 <= UInt64(end - index) else { return result }
                    let len = Int(len64)
                    result.append((number, .bytes(Data(data[index..<(index + len)]))))
                    index += len
                case 5:
                    guard end - index >= 4 else { return result }
                    index += 4
                default:
                    return result
                }
            }
            return result
        }
    }

    private struct ModelInfo {
        let key: String
        let name: String
    }

    private static func parseGenMetadata(_ data: Data, into models: inout [UInt64: ModelInfo]) {
        for (field, value) in Protobuf.fields(in: data) {
            guard field == 1, case .bytes(let entry) = value else { continue }
            var enumID: UInt64?
            var fallbackEnumID: UInt64?
            var rawID: String?
            var displayName: String?

            for (sf, sv) in Protobuf.fields(in: entry) {
                switch (sf, sv) {
                case (3, .varint(let id)):
                    enumID = id
                case (4, .bytes(let sub)):
                    for (uf, uv) in Protobuf.fields(in: sub) where uf == 1 {
                        if case .varint(let id) = uv { fallbackEnumID = id }
                    }
                case (19, .bytes(let bytes)):
                    let s = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !s.isEmpty { rawID = s }
                case (21, .bytes(let bytes)):
                    let s = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !s.isEmpty { displayName = s }
                default:
                    break
                }
            }

            guard let id = enumID ?? fallbackEnumID else { continue }
            let cleanDisplay = displayName.map(cleanModelName).flatMap { $0.isEmpty ? nil : $0 }
            let cleanRaw = rawID.map(cleanModelName).flatMap { $0.isEmpty ? nil : $0 }
            guard let name = cleanDisplay ?? cleanRaw else { continue }
            let key = cleanModelKey(cleanRaw ?? name)
            models[id] = ModelInfo(key: key, name: name)
        }
    }

    /// Normalise les variantes d'identifiant (« gemini-4-hydrogen-tiered-high » → « gemini-4-hydrogen »,
    /// « claude-opus-5.5 » → « claude-opus-5-5 ») pour regrouper le même modèle et correspondre aux tarifs API.
    static func cleanModelKey(_ raw: String) -> String {
        var key = raw.lowercased().replacingOccurrences(of: " ", with: "-")
        key = key.replacingOccurrences(
            of: #"-(?:tiered-)?(?:low|medium|high|xhigh|max|none)$"#,
            with: "",
            options: .regularExpression
        )
        key = key.replacingOccurrences(
            of: #"^(claude-(?:opus|sonnet|haiku|fable)-\d+)\.(\d+)$"#,
            with: "$1-$2",
            options: .regularExpression
        )
        return key
    }

    private static func parseStep(_ data: Data) -> (seconds: UInt64, enumID: UInt64?, input: Int, output: Int)? {
        var seconds: UInt64?
        var enumID: UInt64?
        var input: UInt64 = 0
        var output: UInt64 = 0
        var hasUsage = false

        for (field, value) in Protobuf.fields(in: data) {
            switch (field, value) {
            case (1, .bytes(let tsBytes)):
                for (tf, tv) in Protobuf.fields(in: tsBytes) where tf == 1 {
                    if case .varint(let s) = tv { seconds = s }
                }
            case (9, .bytes(let usageBytes)):
                for (uf, uv) in Protobuf.fields(in: usageBytes) {
                    guard case .varint(let v) = uv else { continue }
                    switch uf {
                    case 1: enumID = v
                    case 2: input = v; hasUsage = true
                    case 3: output = v; hasUsage = true
                    default: break
                    }
                }
            default:
                break
            }
        }

        guard let seconds, hasUsage,
              input <= UInt64(TokenMath.limit), output <= UInt64(TokenMath.limit) else { return nil }
        guard input + output > 0 else { return nil }
        return (seconds, enumID, Int(input), Int(output))
    }

    private static func lastModified(of dbFile: URL) -> Date? {
        let fm = FileManager.default
        let dbDate = (try? fm.attributesOfItem(atPath: dbFile.path))?[.modificationDate] as? Date
        let walAttrs = try? fm.attributesOfItem(atPath: dbFile.path + "-wal")
        let walSize = (walAttrs?[.size] as? NSNumber)?.intValue ?? 0
        let walDate = walSize > 0 ? (walAttrs?[.modificationDate] as? Date) : nil
        switch (dbDate, walDate) {
        case (let a?, let b?): return max(a, b)
        case (let a?, nil), (nil, let a?): return a
        case (nil, nil): return nil
        }
    }

    private enum DatabaseResult {
        case ok([String: TokenCount])
        case unreadable
    }

    private static func scanDatabase(_ file: URL, since: Date, until: Date) -> DatabaseResult {
        switch scanDatabaseOnce(file, since: since, until: until, readOnly: true) {
        case .ok(let counts):
            return .ok(counts)
        case .unreadable:
            guard FileManager.default.fileExists(atPath: file.path) else { return .ok([:]) }
            // Une base WAL activement écrite peut être verrouillée ou en cours de checkpoint :
            // on relit un instantané temporaire (.db + -wal, sans -shm) en lecture/écriture sur la copie.
            for attempt in 0..<2 {
                if case .ok(let counts) = scanDatabaseSnapshot(file, since: since, until: until) {
                    return .ok(counts)
                }
                if attempt == 0 { Thread.sleep(forTimeInterval: 0.1) }
            }
            return .unreadable
        }
    }

    private static func scanDatabaseSnapshot(_ file: URL, since: Date, until: Date) -> DatabaseResult {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("bief-agy-\(UUID().uuidString)", isDirectory: true)
        guard (try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true)) != nil else { return .unreadable }
        defer { try? fm.removeItem(at: tempDir) }
        let tempDB = tempDir.appendingPathComponent(file.lastPathComponent)
        guard (try? fm.copyItem(at: file, to: tempDB)) != nil else { return .unreadable }
        let wal = URL(fileURLWithPath: file.path + "-wal")
        if fm.fileExists(atPath: wal.path) {
            do {
                try fm.copyItem(at: wal, to: URL(fileURLWithPath: tempDB.path + "-wal"))
            } catch {
                if fm.fileExists(atPath: wal.path) { return .unreadable }
            }
        }
        return scanDatabaseOnce(tempDB, since: since, until: until, readOnly: false)
    }

    private static func scanDatabaseOnce(_ file: URL, since: Date, until: Date, readOnly: Bool) -> DatabaseResult {
        var database: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
        guard sqlite3_open_v2(file.path, &database, flags, nil) == SQLITE_OK else {
            sqlite3_close(database)
            return .unreadable
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 1500)

        var models: [UInt64: ModelInfo] = [:]
        var genStmt: OpaquePointer?
        if sqlite3_prepare_v2(database, "SELECT data FROM gen_metadata", -1, &genStmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(genStmt) }
            while sqlite3_step(genStmt) == SQLITE_ROW {
                guard let ptr = sqlite3_column_blob(genStmt, 0) else { continue }
                let count = Int(sqlite3_column_bytes(genStmt, 0))
                if count > 0 { parseGenMetadata(Data(bytes: ptr, count: count), into: &models) }
            }
        }

        var stepStmt: OpaquePointer?
        let prepared = sqlite3_prepare_v2(database, "SELECT metadata FROM steps WHERE metadata IS NOT NULL", -1, &stepStmt, nil)
        guard prepared == SQLITE_OK else {
            sqlite3_finalize(stepStmt)
            return prepared == SQLITE_ERROR ? .ok([:]) : .unreadable
        }
        defer { sqlite3_finalize(stepStmt) }

        var counts: [String: TokenCount] = [:]
        while true {
            let status = sqlite3_step(stepStmt)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { return .unreadable }
            guard let ptr = sqlite3_column_blob(stepStmt, 0) else { continue }
            let length = Int(sqlite3_column_bytes(stepStmt, 0))
            guard length > 0, let parsed = parseStep(Data(bytes: ptr, count: length)) else { continue }
            let date = Date(timeIntervalSince1970: TimeInterval(parsed.seconds))
            guard date >= since, date <= until else { continue }
            let info = parsed.enumID.flatMap { models[$0] } ?? ModelInfo(key: "antigravity", name: "Antigravity")
            let fullKey = "antigravity/" + info.key
            let count = TokenCount(
                key: fullKey,
                tokens: TokenMath.add(parsed.input, parsed.output),
                name: info.name,
                inputTokens: parsed.input,
                outputTokens: parsed.output
            )
            counts[fullKey] = count.adding(counts[fullKey])
        }
        return .ok(counts)
    }

    static func rollingTokens(
        since: Date,
        days: Int,
        directories: [URL]
    ) -> TokenSourceReading {
        let until = since.addingTimeInterval(Double(days) * 86400)
        let fm = FileManager.default
        var seenFiles = Set<String>()
        var counts: [String: TokenCount] = [:]
        var issues = Set<TokenSourceIssue>()

        for dir in directories {
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                                                           options: [.skipsHiddenFiles]) else { continue }
            for file in files where file.pathExtension == "db" {
                guard seenFiles.insert(file.lastPathComponent).inserted else { continue }
                if let modified = lastModified(of: file), modified < since { continue }
                switch scanDatabase(file, since: since, until: until) {
                case .ok(let partial):
                    for (key, item) in partial {
                        counts[key] = item.adding(counts[key])
                    }
                case .unreadable:
                    issues.insert(.unreadable)
                }
            }
        }
        return TokenSourceReading(counts: counts.values.filter { $0.tokens > 0 }, issues: issues)
    }

    static let tokenSource = TokenSource(name: "Antigravity") { since, days in
        rollingTokens(since: since, days: days, directories: conversationDirectories())
    }
}
