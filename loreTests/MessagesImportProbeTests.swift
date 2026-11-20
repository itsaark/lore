#if DEBUG
import Foundation
import Testing
@testable import lore

struct MessagesImportProbeTests {
    @Test func envelopePreservesRawTextAndMetadata() throws {
        let text = "  Sender: Rene\u{301}\r\nBody: \"Hi\" 👋\n\n"
        let receivedAt = Date(timeIntervalSince1970: 1_785_000_000.123456)
        let capture = MessagesImportProbeEnvelope(
            sessionID: "test-session",
            intentName: .messagesBatch,
            receivedAt: receivedAt,
            parameters: .init(
                conversationLabel: "Test conversation",
                windowStart: receivedAt.addingTimeInterval(-3600),
                windowEnd: receivedAt.addingTimeInterval(3600)
            ),
            rawPayload: text,
            files: [
                .init(filename: "test.json", sizeBytes: 72_000, contentType: "public.json", textPreview: "[\n"),
                .init(filename: "test.dat", sizeBytes: 42, contentType: nil, textPreview: nil)
            ]
        )

        let decoded = try MessagesImportProbeEnvelope.decode(capture.encoded())
        #expect(decoded == capture)
        #expect(decoded.rawPayload?.utf8.elementsEqual(text.utf8) == true)
    }

    @Test func envelopeDistinguishesAbsentInputsFromEmptyInputs() throws {
        let absent = MessagesImportProbeEnvelope(
            sessionID: "test-session", intentName: .conversations, parameters: .init(), rawPayload: nil, files: nil
        )
        let empty = MessagesImportProbeEnvelope(
            sessionID: "test-session", intentName: .conversations, parameters: .init(), rawPayload: "", files: []
        )

        let decodedAbsent = try MessagesImportProbeEnvelope.decode(absent.encoded())
        let decodedEmpty = try MessagesImportProbeEnvelope.decode(empty.encoded())
        #expect(decodedAbsent.rawPayload == nil)
        #expect(decodedAbsent.files == nil)
        #expect(decodedEmpty.rawPayload == "")
        #expect(decodedEmpty.files == [])
    }

    @Test func filePreviewHandlesTruncatedUnicodeAndBinary() {
        let decode = MessagesImportProbeEnvelope.FilePreview.decodeText
        let partialUTF8 = Data("Hello 🌍".utf8.dropLast())
        #expect(decode(partialUTF8, true) == "Hello ")
        #expect(decode(partialUTF8, false) == nil)
        #expect(decode(Data([0xFF, 0xFE, 0x41, 0x00]), false) == "A")
        #expect(decode(Data([0x43, 0x00, 0x44]), false) == nil)
    }

    @Test func inventoryCountsNestedJSONFieldsAndParsesFractionalDates() throws {
        let payload = """
        {"messages": [
          {"sender": {"handle": "alice@example.com"}, "isFromMe": false, "timestamp": "2024-05-03T10:30:22.125-04:00"},
          {"sender": {"handle": "bob@example.com"}, "isFromMe": true, "timestamp": "2024-05-02T15:30:22Z"},
          {"sender": null, "id": 1234567890, "timestamp": "unknown"}
        ]}
        """
        let inventory = MessagesImportProbeParser.inventory(in: [payload])
        let oldest = try Date.ISO8601FormatStyle().parse("2024-05-02T15:30:22Z")
        let newest = try Date.ISO8601FormatStyle().parse("2024-05-03T14:30:22Z").addingTimeInterval(0.125)

        #expect(inventory.keyCounts == ["messages": 1, "sender": 3, "handle": 2, "isFromMe": 2, "timestamp": 3, "id": 1])
        #expect(inventory.oldestDate == oldest)
        #expect(inventory.newestDate == newest)
    }

    @Test func inventoryAcceptsRepeatedFieldLinesAndSkipsUnstructuredLines() throws {
        let payload = "  Sender Name: Alice\r\nTimestamp: 2024-05-03T12:00:00Z\r\nhttps://example.com\n08:30\n"
        let preview = "Sender Name: Bob\nTimestamp: 2024-05-01T09:00:01Z\nBody: Hello: there\nInvalid line\nTimestamp: unknown"
        let inventory = MessagesImportProbeParser.inventory(in: [payload, preview])
        let oldest = try Date.ISO8601FormatStyle().parse("2024-05-01T09:00:01Z")
        let newest = try Date.ISO8601FormatStyle().parse("2024-05-03T12:00:00Z")

        #expect(inventory.keyCounts == ["Sender Name": 2, "Timestamp": 3, "Body": 1])
        #expect(inventory.oldestDate == oldest)
        #expect(inventory.newestDate == newest)
        #expect(MessagesImportProbeParser.inventory(in: ["One unstructured line\nAnother line"]) == .init())
    }

    @Test func conversationLinesKeepFirstOccurrenceAndTrimWhitespace() {
        let payload = "\r\n Alice \r\n\t\nWeekend plans\nAlice\n+15550100001\n"
        #expect(MessagesImportProbeParser.conversationLabels(in: payload) == ["Alice", "Weekend plans", "+15550100001"])
        #expect(MessagesImportProbeParser.conversationLabels(in: "5550100001") == ["5550100001"])
    }

    @Test func conversationJSONAcceptsStringsAndRecognizedObjectLabels() {
        let payload = """
        ["Alice", {"displayName": "Weekend plans", "id": "group-id"}, {"label": " ", "handle": "+15550100001"},
         {"title": "Alice"}, {"unsupported": "skip"}, 9, null, " "]
        """
        #expect(MessagesImportProbeParser.conversationLabels(in: payload) == ["Alice", "Weekend plans", "+15550100001"])
        #expect(MessagesImportProbeParser.conversationLabels(in: "{\"unexpected\": \"Alice\"}").isEmpty)
        #expect(MessagesImportProbeParser.conversationLabels(in: "[]").isEmpty)
    }
}
#endif
