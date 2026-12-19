import CryptoKit
import Foundation
import NaturalLanguage
import SwiftData

/// Cuts one recording that drifts between today and earlier times into one
/// part per time. Only sentence numbers come back from the server, so every
/// word of the note stays exactly as it was spoken.
enum NoteSplitter {
    struct Part: Equatable, Sendable {
        /// Nil for the part about the day of recording.
        let time: MemoryAnchorResolver.Resolution?
        let text: String
    }

    /// A shorter aside is not worth a page of its own, and a shorter remainder
    /// is only the way into or out of a memory.
    static let minimumWords = 12

    /// Consecutive slices that add up to the whole text.
    static func sentences(in text: String) -> [Substring] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var starts: [String.Index] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            if text[range].contains(where: { !$0.isWhitespace }) { starts.append(range.lowerBound) }
            return true
        }
        guard !starts.isEmpty else { return text.isEmpty ? [] : [text[...]] }
        starts[0] = text.startIndex
        return starts.indices.map { index in
            text[starts[index]..<(index + 1 < starts.count ? starts[index + 1] : text.endIndex)]
        }
    }

    /// Parts in the order they were told, today's first when there is one.
    /// Empty when nothing in the note can be dated to an earlier time.
    static func parts(
        of sentences: [Substring],
        passages: [MemoryPassage],
        recordedDay: String,
        birthYear: Int
    ) -> [Part] {
        var times: [MemoryAnchorResolver.Resolution] = []
        var owners = [Int?](repeating: nil, count: sentences.count)
        var nextSentence = 1
        for passage in passages {
            guard passage.firstSentence >= nextSentence, passage.firstSentence <= passage.lastSentence,
                  passage.lastSentence <= sentences.count else { return [] }
            nextSentence = passage.lastSentence + 1
            guard let time = MemoryAnchorResolver.resolve(
                passage.anchor, recordedDay: recordedDay, birthYear: birthYear
            ) else { continue }
            let owner = times.firstIndex(of: time) ?? times.endIndex
            if owner == times.endIndex { times.append(time) }
            for index in (passage.firstSentence - 1)..<passage.lastSentence { owners[index] = owner }
        }

        let words = sentences.map(wordCount)
        func total(_ owner: Int?) -> Int {
            owners.indices.reduce(0) { owners[$1] == owner ? $0 + words[$1] : $0 }
        }
        // Short asides go back to today only when today has a story to hold them.
        if total(nil) >= minimumWords {
            let asides = Set(times.indices.filter { total($0) < minimumWords })
            owners = owners.map { owner in owner.flatMap { asides.contains($0) ? nil : $0 } }
        }
        guard let firstOwner = owners.compactMap({ $0 }).first else { return [] }
        if total(nil) < minimumWords {
            var previous = firstOwner
            owners = owners.map { owner in
                previous = owner ?? previous
                return previous
            }
        }

        var order: [Int?] = owners.contains(nil) ? [nil] : []
        for owner in owners where !order.contains(owner) { order.append(owner) }
        return order.map { owner in
            Part(
                time: owner.map { times[$0] },
                text: sentences.indices.filter { owners[$0] == owner }.map { String(sentences[$0]) }.joined()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    private static func wordCount(_ sentence: Substring) -> Int {
        let tokenizer = NLTokenizer(unit: .word)
        let text = String(sentence)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).count
    }
}

/// The stored side of a split. The recording's own note keeps the part about
/// today. Every other part becomes a note with its own transcript, linked by
/// `Story.splitFromStoryId`, so days, memories, paintings and the dial treat
/// it like any other memory. Nothing here saves; callers save or roll back.
@MainActor
enum NoteSplit {
    private static let splitSummary = "Split memories into their own notes"

    /// Identifiers come from the recording, so a retry or a second device
    /// creates the same rows and the archive reconciler folds them together.
    static func apply(
        _ parts: [NoteSplitter.Part],
        to story: Story,
        version: TranscriptVersion,
        artifact: TranscriptArtifact,
        metadata: StoryMetadata?,
        in context: ModelContext,
        at date: Date
    ) {
        guard let own = parts.first else { return }
        if let time = own.time { file(story, at: time, date: date) }
        guard parts.count > 1 else { return }

        for (offset, part) in parts.dropFirst().enumerated() {
            let index = offset + 1
            let share = Double(part.text.count) / Double(max(1, version.text.count))
            let metadataID = metadata.map { _ in identifier(story.id, "metadata", index) }
            if let metadata, let metadataID {
                context.insert(StoryMetadata(
                    id: metadataID,
                    captureDate: metadata.captureDate,
                    timezone: metadata.timezone,
                    locationName: metadata.locationName,
                    latitude: metadata.latitude,
                    longitude: metadata.longitude,
                    weatherSummary: metadata.weatherSummary,
                    temperature: metadata.temperature,
                    weatherSource: metadata.weatherSource,
                    permissionSnapshot: metadata.permissionSnapshot
                ))
            }
            let child = Story(
                id: identifier(story.id, "story", index),
                text: part.text,
                // Keeps the order they were told in without changing the time shown.
                date: story.date.addingTimeInterval(Double(index) / 1_000),
                duration: story.duration * min(1, share),
                metadataId: metadataID,
                processingStatus: "awaitingModel",
                createdAt: date,
                updatedAt: date,
                memoryAnchorState: .done,
                splitFromStoryId: story.id
            )
            if let time = part.time { file(child, at: time, date: date) }
            context.insert(child)
            let childArtifact = TranscriptArtifact(
                id: identifier(story.id, "artifact", index),
                storyId: child.id,
                rawText: part.text,
                source: artifact.source,
                languageCode: artifact.languageCode,
                providerId: artifact.providerId,
                providerModelId: artifact.providerModelId,
                capturedAt: child.date,
                transcribedAt: artifact.transcribedAt,
                audioDuration: child.duration,
                createdAt: date
            )
            context.insert(childArtifact)
            context.insert(TranscriptVersion(
                id: identifier(story.id, "version", index),
                transcriptArtifactId: childArtifact.id,
                storyId: child.id,
                revision: 1,
                text: part.text,
                kind: .sourceSnapshot,
                author: .source,
                createdAt: date
            ))
        }
        context.insert(TranscriptVersion(
            id: identifier(story.id, "version", 0),
            transcriptArtifactId: artifact.id,
            storyId: story.id,
            supersedesVersionId: version.id,
            revision: version.revision + 1,
            text: own.text,
            kind: .automaticCorrection,
            author: .system,
            editSummary: splitSummary,
            createdAt: date
        ))
        story.text = own.text
    }

    /// Puts every part back into the recording's own note. Untouched parts
    /// restore the original wording and order. Once any part was edited or
    /// deleted, the current texts are joined instead, so no correction is lost.
    static func rejoin(_ story: Story, in context: ModelContext, at date: Date = Date()) throws {
        let parts = try self.parts(of: story, in: context)
        guard !parts.isEmpty,
              let artifact = try context.fetch(FetchDescriptor<TranscriptArtifact>())
                .first(where: { $0.storyId == story.id }) else { return }
        let versions = try context.fetch(FetchDescriptor<TranscriptVersion>())
        guard let latest = versions.filter({ $0.transcriptArtifactId == artifact.id })
            .max(by: { $0.revision < $1.revision }) else { return }

        let partsAreUntouched = parts.allSatisfy { part in
            !versions.contains { $0.storyId == part.id && $0.revision > 1 }
        }
        let original = latest.editSummary == splitSummary && partsAreUntouched
            ? versions.first { $0.id == latest.supersedesVersionId }?.text
            : nil
        let text = original ?? ([story.text] + parts.map(\.text))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")

        for part in parts { try delete(part, in: context) }
        context.insert(TranscriptVersion(
            transcriptArtifactId: artifact.id,
            storyId: story.id,
            supersedesVersionId: latest.id,
            revision: latest.revision + 1,
            text: text,
            kind: .userCorrection,
            author: .user,
            editSummary: "Rejoined split memories",
            createdAt: date
        ))
        story.text = text
        story.biographyProse = nil
        story.processingStatus = "awaitingModel"
        story.updatedAt = date
    }

    /// The recording's note still holds the words it was split from. Once the
    /// person deletes a part, those words must not survive there.
    static func forgetOriginal(of part: Story, in context: ModelContext) throws {
        guard let parentID = part.splitFromStoryId,
              let artifact = try context.fetch(FetchDescriptor<TranscriptArtifact>())
                .first(where: { $0.storyId == parentID }) else { return }
        let versions = try context.fetch(FetchDescriptor<TranscriptVersion>())
            .filter { $0.transcriptArtifactId == artifact.id }
        guard let latest = versions.max(by: { $0.revision < $1.revision }) else { return }
        artifact.redact(to: latest.text)
        versions.filter { $0.id != latest.id }.forEach(context.delete)
    }

    static func parts(of story: Story, in context: ModelContext) throws -> [Story] {
        let parentID = story.id
        return try context.fetch(FetchDescriptor<Story>(
            predicate: #Predicate { $0.splitFromStoryId == parentID },
            sortBy: [SortDescriptor(\.date)]
        ))
    }

    private static func delete(_ part: Story, in context: ModelContext) throws {
        try DailyBiographyJobRunner.deleteSupportData(containing: part.id, in: context)
        try SpeechRecognitionViewModel.deleteStoryMetadata(for: part, in: context)
        try SpeechRecognitionViewModel.deleteTranscriptSupportData(for: part, in: context)
        context.delete(part)
    }

    private static func file(_ story: Story, at resolution: MemoryAnchorResolver.Resolution, date: Date) {
        story.rememberedTime = resolution.time
        story.rememberedTimeSource = .inferred
        story.rememberedTimeIsPrivate = resolution.isPrivate
        story.rememberedTimeUpdatedAt = date
    }

    private static func identifier(_ storyID: UUID, _ row: String, _ index: Int) -> UUID {
        let digest = SHA256.hash(data: Data("lore-note-split:\(storyID.uuidString.lowercased()):\(row):\(index)".utf8))
        var bytes = Array(digest.prefix(16))
        // The backend only accepts well-formed UUIDs: version 8 (custom), RFC variant.
        bytes[6] = bytes[6] & 0x0F | 0x80
        bytes[8] = bytes[8] & 0x3F | 0x80
        return NSUUID(uuidBytes: bytes) as UUID
    }
}
