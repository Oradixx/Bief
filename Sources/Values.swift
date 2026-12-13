import Foundation

enum Values {
    static let french = Locale(identifier: "fr_FR")
    static var locale: Locale { L10n.locale }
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
        preciseISO.date(from: text) ?? iso.date(from: text)
    }

    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    static func clamp(_ value: Double) -> Double { min(100, max(0, value)) }

    static func percent(_ value: Any?) -> Double? { number(value).map(clamp) }

    static func isoDate(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }  // fraction de seconde de longueur variable : retirée
        return iso.date(from: text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))
    }

    static func tokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            let text = String(format: "%.1f M", Double(count) / 1e6)
            return L10n.isFrench ? text.replacingOccurrences(of: ".", with: ",") : text
        }
        return count >= 1000 ? "\(count / 1000) k" : "\(count)"
    }
}
