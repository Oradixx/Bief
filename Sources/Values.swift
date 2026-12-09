import Foundation

enum Values {
    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    static func clamp(_ value: Double) -> Double { min(100, max(0, value)) }

    static func percent(_ value: Any?) -> Double? { number(value).map(clamp) }

    static func isoDate(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }  // fraction de seconde de longueur variable : retirée
        return ISO8601DateFormatter().date(from: text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))
    }

    static func tokens(_ count: Int) -> String {
        if count >= 1_000_000 { return String(format: "%.1f M", Double(count) / 1e6).replacingOccurrences(of: ".", with: ",") }
        return count >= 1000 ? "\(count / 1000) k" : "\(count)"
    }
}
