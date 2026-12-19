import SwiftUI

/// The story so far, one chapter per day. Grouping days into longer chapters
/// is left for when someone prints a book.
struct StoryBookView: View {
    @ObservedObject var speechRecognizer: SpeechRecognitionViewModel

    private let journalCalendar = JournalCalendar()

    var body: some View {
        let chapters = JournalDayContent.chapters(in: JournalDayContent.index(
            stories: speechRecognizer.stories,
            dailyEntries: speechRecognizer.dailyBiographyEntries,
            storyDayKeys: speechRecognizer.storyDayKeys,
            recordedDayKeys: speechRecognizer.recordedStoryDayKeys,
            calendar: journalCalendar
        ))
        ScrollView {
            if chapters.isEmpty {
                Text("Each day you tell becomes a chapter.")
                    .font(LoreTheme.caption(.body))
                    .foregroundStyle(LoreTheme.tertiaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            } else {
                LazyVStack(alignment: .leading, spacing: 56) {
                    ForEach(Array(chapters.enumerated()), id: \.element.dayKey) { index, chapter in
                        chapterView(chapter, number: index + 1)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 56)
            }
        }
        .scrollIndicators(.hidden)
        .loreCanvas()
        .navigationTitle("Your story")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(LoreTheme.canvas, for: .navigationBar)
        .accessibilityIdentifier("storyBookView")
    }

    private func dateLabel(_ dayKey: String) -> String {
        journalCalendar.date(forDayKey: dayKey)?.formatted(.dateTime.day().month(.wide).year()) ?? dayKey
    }

    private func chapterView(_ chapter: JournalDayContent, number: Int) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            NavigationLink(value: JournalRoute.day(chapter.dayKey)) {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Chapter \(number) · \(dateLabel(chapter.dayKey))")
                        .font(LoreTheme.eyebrow)
                        .foregroundStyle(LoreTheme.secondaryInk)
                        .textCase(.uppercase)

                    Text(chapter.title ?? (chapter.hasNotes ? "Still writing" : "Looking back"))
                        .font(LoreTheme.display(30))
                        .foregroundStyle(LoreTheme.ink)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens this day")

            if let prose = chapter.entry?.prose, !prose.isEmpty {
                Text(prose)
                    .font(LoreTheme.body)
                    .foregroundStyle(LoreTheme.ink.opacity(0.9))
                    .lineSpacing(8)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if chapter.hasRecollections {
                RecollectionLinks(stories: chapter.recollections, speechRecognizer: speechRecognizer)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}
