#if DEBUG
import Foundation

struct MessagesImportProbeInventory: Equatable, Sendable {
    private(set) var keyCounts: [String: Int] = [:]
    private(set) var oldestDate: Date?
    private(set) var newestDate: Date?

    fileprivate mutating func record(key: String) {
        keyCounts[key, default: 0] += 1
    }

    fileprivate mutating func record(date: Date) {
        oldestDate = min(oldestDate ?? date, date)
        newestDate = max(newestDate ?? date, date)
    }
}

enum MessagesImportProbeParser {
    static func inventory(in texts: [String]) -> MessagesImportProbeInventory {
        var inventory = MessagesImportProbeInventory()
        let dates = DateParser()

        for text in texts {
            if let json = jsonValue(in: text) {
                scanJSON(json, dates: dates, inventory: &inventory)
                continue
            }

            for line in text.split(whereSeparator: \.isNewline) {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                guard key.first?.isLetter == true, key.count <= 80, !value.hasPrefix("//"),
                      key.allSatisfy({ $0.isLetter || $0.isNumber || " _-.".contains($0) }) else { continue }

                inventory.record(key: key)
                if let date = dates.parse(value) { inventory.record(date: date) }
            }
        }
        return inventory
    }

    static func conversationLabels(in text: String) -> [String] {
        let labels: [String]
        switch jsonValue(in: text) {
        case let array as [Any]:
            let keys = ["label", "conversationLabel", "displayName", "name", "title", "handle", "identifier", "id"]
            labels = array.compactMap { item in
                if let label = item as? String { return label }
                guard let fields = item as? [String: Any] else { return nil }
                return keys.lazy.compactMap { fields[$0] as? String }.first {
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
            }
        case is [String: Any]:
            return []
        default:
            labels = text.split(whereSeparator: \.isNewline).map(String.init)
        }

        var seen: Set<String> = []
        return labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func jsonValue(in text: String) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)
    }

    private static func scanJSON(_ json: Any, dates: DateParser, inventory: inout MessagesImportProbeInventory) {
        switch json {
        case let object as [String: Any]:
            for (key, value) in object {
                inventory.record(key: key)
                scanJSON(value, dates: dates, inventory: &inventory)
            }
        case let array as [Any]:
            for value in array {
                scanJSON(value, dates: dates, inventory: &inventory)
            }
        case let string as String:
            if let date = dates.parse(string.trimmingCharacters(in: .whitespacesAndNewlines)) {
                inventory.record(date: date)
            }
        default:
            break
        }
    }

    private struct DateParser {
        let fixedFormats: [DateFormatter] = ["yyyy-MM-dd HH:mm:ss.SSS", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"].map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            return formatter
        }

        let localizedFormats: [DateFormatter] = [DateFormatter.Style.short, .medium, .long].map { style in
            let formatter = DateFormatter()
            formatter.dateStyle = style
            formatter.timeStyle = style == .short ? .short : .medium
            return formatter
        }

        func parse(_ value: String) -> Date? {
            guard (6...80).contains(value.utf8.count),
                  value.contains(where: \.isNumber),
                  value.contains(where: { "-/:,.".contains($0) }) else { return nil }

            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value) {
                return date
            }
            if let date = try? Date.ISO8601FormatStyle().parse(value) {
                return date
            }
            for formatter in fixedFormats + localizedFormats {
                if let date = formatter.date(from: value) { return date }
            }
            return nil
        }
    }
}
#endif
