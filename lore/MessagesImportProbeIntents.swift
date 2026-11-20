#if DEBUG
import AppIntents
import Foundation

struct ReceiveConversationsProbeIntent: AppIntent {
    static let title: LocalizedStringResource = "Lore Probe: Receive Conversations"
    static let openAppWhenRun = false

    @Parameter(title: "Session ID") var sessionID: String
    @Parameter(title: "Payload") var payload: String?
    @Parameter(title: "Files") var files: [IntentFile]?

    static var parameterSummary: some ParameterSummary {
        Summary("Receive conversations for \(\.$sessionID)") {
            \.$payload
            \.$files
        }
    }

    func perform() async throws -> some IntentResult {
        let envelope = MessagesImportProbeEnvelope(
            sessionID: sessionID,
            intentName: .conversations,
            parameters: .init(),
            rawPayload: payload,
            files: files?.map { .capture($0) }
        )
        try await saveProbeEnvelope(envelope)
        return .result()
    }
}

struct ReceiveMessagesBatchProbeIntent: AppIntent {
    static let title: LocalizedStringResource = "Lore Probe: Receive Messages Batch"
    static let openAppWhenRun = false

    @Parameter(title: "Session ID") var sessionID: String
    @Parameter(title: "Conversation Label") var conversationLabel: String?
    @Parameter(title: "Window Start") var windowStart: Date?
    @Parameter(title: "Window End") var windowEnd: Date?
    @Parameter(title: "Payload") var payload: String?
    @Parameter(title: "Files") var files: [IntentFile]?

    static var parameterSummary: some ParameterSummary {
        Summary("Receive a messages batch for \(\.$sessionID)") {
            \.$conversationLabel
            \.$windowStart
            \.$windowEnd
            \.$payload
            \.$files
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let envelope = MessagesImportProbeEnvelope(
            sessionID: sessionID,
            intentName: .messagesBatch,
            parameters: .init(conversationLabel: conversationLabel, windowStart: windowStart, windowEnd: windowEnd),
            rawPayload: payload,
            files: files?.map { .capture($0) }
        )
        try await saveProbeEnvelope(envelope)
        let count = payload?.count ?? 0
        let fileCount = files?.count ?? 0
        return .result(value: "Received \(count) chars, \(fileCount) file(s)")
    }
}

struct GetSelectedConversationsProbeIntent: AppIntent {
    static let title: LocalizedStringResource = "Lore Probe: Get Selected Conversations"
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        do {
            return .result(value: try await MessagesImportProbeStore.shared.selectedLabels())
        } catch {
            throw MessagesImportProbeIntentError.selectionUnavailable
        }
    }
}

private func saveProbeEnvelope(_ envelope: MessagesImportProbeEnvelope) async throws {
    do {
        try await MessagesImportProbeStore.shared.save(envelope)
    } catch {
        throw MessagesImportProbeIntentError.captureUnavailable
    }
}

private enum MessagesImportProbeIntentError: LocalizedError {
    case captureUnavailable
    case selectionUnavailable

    var errorDescription: String? {
        switch self {
        case .captureUnavailable: "Lore could not save the probe capture. Keep the iPhone unlocked and try again."
        case .selectionUnavailable: "Lore could not read the probe selection. Keep the iPhone unlocked and try again."
        }
    }
}

private extension MessagesImportProbeEnvelope.FilePreview {
    static func capture(_ file: IntentFile) -> Self {
        let size: UInt64?
        let prefix: Data?
        if let url = file.fileURL {
            let contents = try? readPrefix(from: url)
            size = contents?.size
            prefix = contents?.prefix
        } else {
            let data = file.data
            size = UInt64(data.count)
            prefix = Data(data.prefix(byteLimit))
        }

        return Self(
            filename: file.filename,
            sizeBytes: size,
            contentType: file.type?.identifier,
            textPreview: prefix.flatMap { decodeText($0, truncated: (size ?? 0) > $0.count) }
        )
    }

    static func readPrefix(from url: URL) throws -> (size: UInt64, prefix: Data) {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        let prefix = try handle.read(upToCount: byteLimit) ?? Data()
        return (size, prefix)
    }
}
#endif
