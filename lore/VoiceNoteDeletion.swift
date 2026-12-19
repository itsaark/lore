import SwiftData
import SwiftUI

/// What else goes when a voice note is deleted.
enum VoiceNoteDeletionEffect: Equatable {
    /// The day has nothing else in it and leaves the journal.
    case removesDay(Date)
    /// The day loses its words but still has the photos added to it.
    case leavesPhotos
    /// The day loses its words but still points to memories told on it.
    case leavesRecollections
    case rewritesDay
    /// The note is a memory with its own page.
    case removesMemory
    /// Memories split out of this recording have their own notes.
    case leavesSplitMemories

    var message: String {
        switch self {
        case .removesDay(let date):
            "It’s the only note from \(date.formatted(.dateTime.day().month(.wide))), so that day leaves your journal too."
        case .leavesPhotos:
            "It’s the only note from this day. The day’s story goes with it, and your photos stay."
        case .leavesRecollections:
            "The day’s story goes with it. Memories you told that day stay."
        case .rewritesDay:
            "The day’s story will be rewritten without it."
        case .removesMemory:
            "The memory and its painting go with it."
        case .leavesSplitMemories:
            "Other memories told in this recording stay."
        }
    }
}

extension View {
    func voiceNoteDeleteActions(_ requestDeletion: @escaping () -> Void) -> some View {
        swipeActions(allowsFullSwipe: false) {
            Button(action: requestDeletion) {
                Label("Delete Voice Note", systemImage: "trash")
            }
            .tint(LoreTheme.attention)
            .accessibilityIdentifier("deleteVoiceNoteButton")
        }
        .contextMenu {
            Button(role: .destructive, action: requestDeletion) {
                Label("Delete Voice Note", systemImage: "trash")
            }
            .accessibilityIdentifier("deleteVoiceNoteButton")
        }
    }

    /// Asks before deleting `note`, in a sheet that shows which note it is and
    /// what goes with it.
    func voiceNoteDeletionConfirmation(
        for note: Binding<Story?>,
        speechRecognizer: SpeechRecognitionViewModel,
        onDelete: @escaping (Story) -> Void
    ) -> some View {
        modifier(VoiceNoteDeletionConfirmation(note: note, speechRecognizer: speechRecognizer, onDelete: onDelete))
    }
}

private struct VoiceNoteDeletionConfirmation: ViewModifier {
    @Binding var note: Story?
    let speechRecognizer: SpeechRecognitionViewModel
    let onDelete: (Story) -> Void
    @State private var confirmed: Story?

    func body(content: Content) -> some View {
        // Deleting waits for the sheet to close, so the sheet never draws a
        // deleted note and the screen behind it is free to navigate away.
        content.sheet(item: $note, onDismiss: {
            guard let story = confirmed else { return }
            confirmed = nil
            onDelete(story)
        }) { story in
            VoiceNoteDeletionSheet(
                story: story,
                effect: speechRecognizer.deletionEffect(of: story),
                delete: {
                    confirmed = story
                    note = nil
                },
                cancel: { note = nil }
            )
        }
    }
}

private struct VoiceNoteDeletionSheet: View {
    let story: Story
    let effect: VoiceNoteDeletionEffect
    let delete: () -> Void
    let cancel: () -> Void

    @State private var height: CGFloat = 360

    private var words: String {
        story.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Text("Delete this voice note?")
                    .font(LoreTheme.title(.title2))
                    .foregroundStyle(LoreTheme.ink)
                    .accessibilityAddTraits(.isHeader)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(story.formattedDate)
                        Spacer(minLength: 8)
                        Text(story.formattedDuration).monospacedDigit()
                    }
                    .font(LoreTheme.label)
                    .foregroundStyle(LoreTheme.secondaryInk)

                    Text(words.isEmpty ? "No transcript" : words)
                        .font(LoreTheme.caption(.body))
                        .foregroundStyle(words.isEmpty ? LoreTheme.secondaryInk : LoreTheme.ink)
                        .lineLimit(2)
                }
                .multilineTextAlignment(.leading)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    LoreTheme.raisedSurface,
                    in: RoundedRectangle(cornerRadius: LoreTheme.tileCornerRadius, style: .continuous)
                )
                .accessibilityElement(children: .combine)

                Text(effect.message)
                    .font(LoreTheme.body)
                    .foregroundStyle(LoreTheme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("deleteVoiceNoteEffect")

                VStack(spacing: 6) {
                    Button(role: .destructive, action: delete) {
                        Text("Delete")
                            .font(LoreTheme.body)
                            .foregroundStyle(Color.black)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Capsule().fill(LoreTheme.attention))
                            .contentShape(Capsule())
                    }
                    .accessibilityIdentifier("confirmDeleteVoiceNoteButton")

                    Button(role: .cancel, action: cancel) {
                        Text("Keep")
                            .font(LoreTheme.body)
                            .foregroundStyle(LoreTheme.ink)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("keepVoiceNoteButton")
                }
                .buttonStyle(.plain)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .padding(.top, 34)
            .padding(.bottom, 8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .presentationBackground(LoreTheme.surface)
    }
}
