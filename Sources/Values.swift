import Foundation

enum Values {
    static let french = Locale(identifier: "fr_FR")
    static var locale: Locale { L10n.locale }
    private static let isoLock = NSLock()
    private static let iso = ISO8601DateFormatter()
    private static let preciseISO: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func dayAndMonth(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).locale(locale))
    }

    static func timestamp(_ text: String) -> Date? {
        var text = text
        return text.withUTF8 { timestamp($0) }
    }

    /// Chemin courant des journaux, sans formateur ni conversion en String.
    static func timestamp(_ bytes: UnsafeBufferPointer<UInt8>) -> Date? {
        func fallback() -> Date? {
            let text = String(decoding: bytes, as: UTF8.self)
            return isoLock.withLock { preciseISO.date(from: text) ?? iso.date(from: text) }
        }
        guard bytes.count >= 20, bytes[4] == 45, bytes[7] == 45, bytes[10] == 84,
              bytes[13] == 58, bytes[16] == 58 else { return fallback() }
        func pair(_ i: Int) -> Int {
            let a = bytes[i] &- 48, b = bytes[i + 1] &- 48
            return a < 10 && b < 10 ? Int(a) * 10 + Int(b) : -1
        }
        let century = pair(0), within = pair(2)
        let year = century * 100 + within, month = pair(5), day = pair(8)
        let hour = pair(11), minute = pair(14), second = pair(17)
        guard century >= 0, within >= 0, (1...12).contains(month), (0...23).contains(hour),
              (0...59).contains(minute), (0...59).contains(second) else { return nil }
        guard year >= 1583 else { return fallback() } // changement de calendrier
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let length = month == 2 && leap ? 29 : monthLengths[month - 1]
        guard (1...length).contains(day) else { return nil }

        var i = 19, ms = 0
        if bytes[i] == 46 {
            i += 1
            let start = i
            var scale = 100
            while i < bytes.count, bytes[i] &- 48 < 10 {
                ms += Int(bytes[i] - 48) * scale // le formateur tronque aux millisecondes
                scale /= 10
                i += 1
            }
            guard i > start, i < bytes.count else { return fallback() }
        }
        var offset = 0
        if bytes.count == i + 6, bytes[i] == 43 || bytes[i] == 45, bytes[i + 3] == 58 {
            let h = pair(i + 1), m = pair(i + 4)
            guard (0...23).contains(h), (0...59).contains(m) else { return nil }
            offset = (h * 60 + m) * (bytes[i] == 43 ? 1 : -1)
        } else if bytes.count != i + 1 || bytes[i] != 90 {
            return fallback()
        }
        // Années grégoriennes révolues depuis l’an 1, ramenées au 1er janvier 1970.
        let y = year - 1
        let days = 365 * y + y / 4 - y / 100 + y / 400 - 719162
            + monthStarts[month - 1] + (leap && month > 2 ? 1 : 0) + day - 1
        let seconds = ((days * 24 + hour) * 60 + minute - offset) * 60 + second
        return Date(timeIntervalSince1970: Double(seconds * 1000 + ms) / 1000)
    }

    private static let monthLengths = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    private static let monthStarts = [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334]

    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    static func clamp(_ value: Double) -> Double { min(100, max(0, value)) }

    static func percent(_ value: Any?) -> Double? { number(value).map(clamp) }

    static func isoDate(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }  // fraction de seconde de longueur variable : retirée
        let whole = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return isoLock.withLock { iso.date(from: whole) }
    }

    static func tokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            let text = String(format: "%.1f M", Double(count) / 1e6)
            return L10n.isFrench ? text.replacingOccurrences(of: ".", with: ",") : text
        }
        return count >= 1000 ? "\(count / 1000) k" : "\(count)"
    }
}
