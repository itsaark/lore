#if DEBUG
import Foundation

struct MessagesImportProbeEnvelope: Codable, Equatable, Identifiable, Sendable {
    enum IntentName: String, Codable, Sendable {
        case conversations = "Lore Probe: Receive Conversations"
        case messagesBatch = "Lore Probe: Receive Messages Batch"
    }

    struct Parameters: Codable, Equatable, Sendable {
        var conversationLabel: String? = nil
        var windowStart: Date? = nil
        var windowEnd: Date? = nil
    }

    struct FilePreview: Codable, Equatable, Sendable {
        static let byteLimit = 64 * 1024

        let filename: String
        let sizeBytes: UInt64?
        let contentType: String?
        let textPreview: String?

        static func decodeText(_ prefix: Data, truncated: Bool) -> String? {
            let hasUTF16BOM = prefix.starts(with: [0xFF, 0xFE]) || prefix.starts(with: [0xFE, 0xFF])
            let encoding: String.Encoding = hasUTF16BOM ? .utf16 : .utf8

            // A byte limit can split the last Unicode character in the preview.
            for trailingBytes in 0...(truncated ? min(3, prefix.count) : 0) {
                if let text = String(data: prefix.dropLast(trailingBytes), encoding: encoding),
                   !text.unicodeScalars.contains("\0") {
                    return text
                }
            }
            return nil
        }
    }

    var id = UUID()
    let sessionID: String
    let intentName: IntentName
    var receivedAt = Date()
    let parameters: Parameters
    let rawPayload: String?
    let files: [FilePreview]?

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(Self.self, from: data)
    }
}

actor MessagesImportProbeStore {
    struct Capture: Identifiable, Sendable {
        let id: UUID
        let sessionID: String
        let intentName: MessagesImportProbeEnvelope.IntentName
        let receivedAt: Date
        let conversationLabel: String?
        let characterCount: Int
        let fileCount: Int
    }

    struct Snapshot: Sendable {
        var captures: [Capture] = []
        var conversationLabels: [String] = []
        var selectedLabels: [String] = []
    }

    static let shared = MessagesImportProbeStore()

    private let fileManager = FileManager.default
    private let directory = URL.applicationSupportDirectory.appending(path: "MessagesImportProbe", directoryHint: .isDirectory)

    func save(_ envelope: MessagesImportProbeEnvelope) throws {
        try write(envelope.encoded(), to: captureURL(envelope.id))
    }

    func inspection(id: UUID) throws -> (envelope: MessagesImportProbeEnvelope, inventory: MessagesImportProbeInventory) {
        let envelope = try envelope(id: id)
        let texts = [envelope.rawPayload].compactMap { $0 } + (envelope.files ?? []).compactMap(\.textPreview)
        return (envelope, MessagesImportProbeParser.inventory(in: texts))
    }

    func envelopeJSON(id: UUID) throws -> String {
        try String(contentsOf: captureURL(id), encoding: .utf8)
    }

    func snapshot() throws -> Snapshot {
        var snapshot = Snapshot(selectedLabels: try selectedLabels())
        guard fileManager.fileExists(atPath: directory.path) else { return snapshot }

        var latestConversations: MessagesImportProbeEnvelope?
        for url in try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            guard url.pathExtension == "json", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else {
                continue
            }
            let envelope = try envelope(id: id)
            snapshot.captures.append(Capture(
                id: id,
                sessionID: envelope.sessionID,
                intentName: envelope.intentName,
                receivedAt: envelope.receivedAt,
                conversationLabel: envelope.parameters.conversationLabel,
                characterCount: envelope.rawPayload?.count ?? 0,
                fileCount: envelope.files?.count ?? 0
            ))
            if envelope.intentName == .conversations,
               latestConversations.map({ $0.receivedAt < envelope.receivedAt }) ?? true {
                latestConversations = envelope
            }
        }

        snapshot.captures.sort { $0.receivedAt > $1.receivedAt }
        if let latestConversations {
            let labels = MessagesImportProbeParser.conversationLabels(in: latestConversations.rawPayload ?? "")
            var seen: Set<String> = []
            snapshot.conversationLabels = labels.isEmpty
                ? (latestConversations.files ?? []).compactMap(\.textPreview)
                    .flatMap(MessagesImportProbeParser.conversationLabels(in:))
                    .filter { seen.insert($0).inserted }
                : labels
        }
        return snapshot
    }

    func selectedLabels() throws -> [String] {
        guard fileManager.fileExists(atPath: selectionURL.path) else { return [] }
        return try JSONDecoder().decode([String].self, from: Data(contentsOf: selectionURL))
    }

    func setSelected(_ isSelected: Bool, label: String) throws -> [String] {
        var labels = try selectedLabels()
        labels.removeAll { $0 == label }
        if isSelected { labels.append(label) }
        try write(JSONEncoder().encode(labels), to: selectionURL)
        return labels
    }

    func deleteAll() throws {
        guard fileManager.fileExists(atPath: directory.path) else { return }
        try fileManager.removeItem(at: directory)
    }

    private var selectionURL: URL { directory.appending(path: "selection.json") }

    private func envelope(id: UUID) throws -> MessagesImportProbeEnvelope {
        try MessagesImportProbeEnvelope.decode(Data(contentsOf: captureURL(id)))
    }

    private func captureURL(_ id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).json")
    }

    private func write(_ data: Data, to url: URL) throws {
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete]
            )
        }
        var storageURL = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try storageURL.setResourceValues(values)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }
}
#endif
