import SwiftUI

/// Pointers from the day a memory was told to the time it happened. The memory
/// is written once, at that time, and never copied into the day's own page.
struct RecollectionLinks: View {
    let stories: [Story]
    @ObservedObject var speechRecognizer: SpeechRecognitionViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(stories) { story in
                if let time = story.rememberedTime {
                    NavigationLink {
                        if time.isCoarse {
                            MemoryJournalView(storyIds: [story.id], selected: story.id, speechRecognizer: speechRecognizer)
                        } else {
                            DayJournalView(dayKey: time.startDate, speechRecognizer: speechRecognizer)
                        }
                    } label: {
                        BacklinkRow(text: text(for: story, time: time))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("recollectionLink_\(story.id.uuidString)")
                }
            }
        }
    }

    private func text(for story: Story, time: RememberedTime) -> String {
        let when = time.label(periods: speechRecognizer.memoryTimeOptions(for: story).periods)
        // A day's title covers everything from that day, not just this note.
        let title = time.isCoarse
            ? speechRecognizer.dailyBiographyEntries.first { $0.memoryStoryId == story.id }?.title
                .trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        guard let title, !title.isEmpty else { return "Remembered \(when)" }
        return "Remembered: \(title) · \(when)"
    }
}

struct BacklinkRow: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "arrow.turn.down.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(LoreTheme.tertiaryInk)
                .accessibilityHidden(true)
            Text(text)
                .font(LoreTheme.caption(.body))
                .foregroundStyle(LoreTheme.secondaryInk)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

extension RememberedTime {
    /// "School years", "1998", "2004 – 2009", "June 2012" or a full date.
    func label(periods: [LifeDial.Period], calendar: JournalCalendar = JournalCalendar()) -> String {
        let firstYear = MemoryAnchorResolver.year(of: startDate) ?? 0
        let lastYear = MemoryAnchorResolver.year(of: endDate) ?? firstYear
        guard let start = calendar.date(forDayKey: startDate) else { return startDate }
        switch precision {
        case .day, .week:
            var style = Date.FormatStyle.dateTime.day().month(.wide).year()
            style.locale = calendar.calendar.locale ?? .current
            style.timeZone = calendar.calendar.timeZone
            let day = start.formatted(style)
            return precision == .week ? "Week of \(day)" : day
        case .month:
            return calendar.monthTitle(for: start)
        case .year:
            return String(firstYear)
        case .period:
            if let period = periods.first(where: { $0.startYear == firstYear && $0.endYear == lastYear }) {
                return period.title
            }
            return firstYear == lastYear ? String(firstYear) : "\(firstYear) – \(lastYear)"
        }
    }
}
