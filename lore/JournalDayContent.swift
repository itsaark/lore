import Foundation

/// Everything the journal knows about one local day: its consolidated entry,
/// the voice notes captured that day, and which of those notes already carry
/// prose that has not been folded into a daily entry yet.
struct JournalDayContent {
    let dayKey: String
    fileprivate(set) var entries: [DailyBiographyEntry] = []
    /// Every voice note filed under that day, oldest first.
    fileprivate(set) var stories: [Story] = []
    /// Notes with prose that no daily entry covers yet, oldest first.
    fileprivate(set) var draftStories: [Story] = []
    /// Notes told on this day about another time, oldest first. Each is written
    /// once, where it happened; this day only points to it.
    fileprivate(set) var recollections: [Story] = []

    var entry: DailyBiographyEntry? { entries.first }
    var hasEntry: Bool { !entries.isEmpty || !draftStories.isEmpty }
    var hasNotes: Bool { !stories.isEmpty }
    /// None of the day's notes could be transcribed, so no story is coming
    /// unless one is retried.
    var isUntranscribed: Bool {
        !hasEntry && hasNotes && stories.allSatisfy {
            $0.text.trimmed.isEmpty
                && ["transcriptionFailed", "transcriptionCancelled"].contains($0.processingStatus)
        }
    }
    var hasRecollections: Bool { !recollections.isEmpty }

    var title: String? {
        if let entry { return entry.title.trimmed.nilIfEmpty }
        return draftStories.lazy.compactMap { $0.title?.trimmed.nilIfEmpty }.first
    }

    var noteCount: Int {
        max(stories.count, entry?.noteCount ?? 0)
    }

    /// Groups entries and notes by day key. Notes fall back to their local
    /// capture day when `storyDayKeys` has no key for them. `recordedDayKeys`
    /// holds the day each note was told, whatever time it describes.
    static func index(
        stories: [Story],
        dailyEntries: [DailyBiographyEntry],
        storyDayKeys: [UUID: String],
        recordedDayKeys: [UUID: String] = [:],
        calendar: JournalCalendar = JournalCalendar()
    ) -> [String: JournalDayContent] {
        let dayEntries = dailyEntries.filter { $0.memoryStoryId == nil }
        let compiledStoryIds = Set(dayEntries.flatMap(\.sourceStoryIds))
        var index: [String: JournalDayContent] = [:]

        for entry in dayEntries.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            index[entry.dayKey, default: Self(dayKey: entry.dayKey)].entries.append(entry)
        }
        for story in stories.sorted(by: { $0.date < $1.date }) {
            let recordedDayKey = recordedDayKeys[story.id] ?? calendar.dayKey(for: story.date)
            let effectiveDayKey = story.effectiveDayKey(recordedDayKey: storyDayKeys[story.id] ?? recordedDayKey)
            if story.rememberedTime != nil, effectiveDayKey != recordedDayKey {
                index[recordedDayKey, default: Self(dayKey: recordedDayKey)].recollections.append(story)
            }
            guard let dayKey = effectiveDayKey else { continue }
            index[dayKey, default: Self(dayKey: dayKey)].stories.append(story)
            guard !compiledStoryIds.contains(story.id),
                  !(story.biographyProse ?? "").trimmed.isEmpty else { continue }
            index[dayKey]?.draftStories.append(story)
        }
        return index
    }

    /// The story so far, one chapter per day, oldest first. A day joins once
    /// its entry is written, or when a memory was told on it.
    static func chapters(in index: [String: JournalDayContent]) -> [JournalDayContent] {
        index.values
            .filter { $0.entry?.prose.trimmed.nilIfEmpty != nil || $0.hasRecollections }
            .sorted { $0.dayKey < $1.dayKey }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
