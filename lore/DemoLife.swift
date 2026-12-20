#if DEBUG && targetEnvironment(simulator)
import SwiftData
import SwiftUI

/// A launch-scoped journal. Never fall back to the live archive on a bad path or fixture.
@MainActor
struct DemoLife {
    static let current: DemoLife? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-LoreDemoLife") else { return nil }
        guard let path = arguments.dropFirst(flag + 1).first, path.hasPrefix("/") else {
            fatalError("-LoreDemoLife requires an absolute path to life.json")
        }
        let screen = arguments.firstIndex(of: "-LoreDemoScreen").flatMap {
            arguments.dropFirst($0 + 1).first
        }
        do {
            return try DemoLife(url: URL(fileURLWithPath: path), screen: screen ?? "week")
        } catch {
            fatalError("Could not load demo life at \(path): \(error)")
        }
    }()

    struct OfflineAccount: CloudArchiveAccountStatusProviding {
        func fetchAccountState() async -> CloudArchiveAccountState { .noAccount }
    }

    let container: ModelContainer
    let profile: UserProfile
    let recognizer: SpeechRecognitionViewModel
    var path = NavigationPath()
    var density = JournalDensity.week
    var dialTarget: (level: LifeDial.Level, date: Date)?

    init(url: URL, screen: String) throws {
        let container = try LoreModelContainer.make(inMemory: true, syncsWithICloud: false)
        self.container = container
        let context = container.mainContext
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        let person = fixture.profile
        profile = UserProfile(
            name: person.name, hometown: person.hometown, birthYear: person.birthYear,
            narratorPronouns: person.pronouns, remoteProcessingConsentedAt: Date()
        )
        profile.setSpokenLanguages(["en"])
        context.insert(profile)

        let images = url.deletingLastPathComponent().appendingPathComponent("images")
        var notes: [String: Story] = [:]
        for day in fixture.days {
            guard let key = day.dayKey else { throw CocoaError(.fileReadCorruptFile) }
            notes[key] = try day.seed(on: key, time: nil, photo: day.kind == "photo", images: images, in: context)
        }
        for memory in fixture.memories {
            guard let id = memory.id, let toldOn = memory.toldOn, let precision = memory.precision,
                  let start = memory.start, let end = memory.end else { throw CocoaError(.fileReadCorruptFile) }
            let time = RememberedTime(precision: precision, startDate: start, endDate: end)
            notes[id] = try memory.seed(on: toldOn, time: time, photo: false, images: images, in: context)
        }
        try context.save()

        recognizer = SpeechRecognitionViewModel(
            networkConnectionProvider: FixedSpeechNetworkConnectionProvider(.unavailable),
            requestsMicrophonePermissionOnInit: false
        )
        recognizer.loadDemoStories(in: context, profile: profile, recording: screen == "recording")

        let parts = screen.components(separatedBy: ":")
        switch parts[0] {
        case "month": density = .month
        case "days": density = JournalLayout.days.defaultDensity
        case "story": path.append(JournalRoute.story)
        case "day" where parts.count == 2: path.append(JournalRoute.day(parts[1]))
        case "memory" where parts.count == 2:
            if let story = notes[parts[1]], story.rememberedTime != nil {
                path.append(JournalRoute.demoMemory(story.id))
            }
        case "transcript" where parts.count == 2:
            if let story = notes[parts[1]] { path.append(JournalRoute.demoTranscript(story)) }
        case "life" where parts.count == 3:
            if let level = LifeDial.Level.allCases.first(where: { $0.name == parts[1] }),
               let date = JournalCalendar().date(forDayKey: parts[2]) {
                dialTarget = (level, date)
            }
        default: break
        }
    }

    var home: some View {
        JournalHomeView(
            userProfile: profile, speechRecognizer: recognizer,
            reflectionBackend: UnconfiguredLoreReflectionBackendClient()
        )
    }

    static func audio() -> VoiceGlowAudio {
        let t = Date.timeIntervalSinceReferenceDate
        let level = 0.11 + 0.045 * sin(5 * t) + 0.025 * sin(17 * t)
        return VoiceGlowAudio(
            rms: level,
            bands: SIMD3(level * (1 + 0.5 * sin(7 * t)), level, level * (0.8 + 0.5 * cos(11 * t)))
        )
    }
}

private struct Fixture: Decodable {
    struct Profile: Decodable {
        let name: String
        let hometown: String
        let birthYear: Int
        let pronouns: NarratorPronouns
    }

    let profile: Profile
    let days: [Entry]
    let memories: [Entry]
}

private struct Entry: Decodable {
    let dayKey: String?
    let kind: String?
    let id: String?
    let toldOn: String?
    let precision: RememberedTime.Precision?
    let start: String?
    let end: String?
    let title: String
    let prose: String
    let transcript: String
    let image: String
    let scene: String

    @MainActor
    func seed(on key: String, time: RememberedTime?, photo: Bool, images: URL, in context: ModelContext) throws -> Story {
        let calendar = JournalCalendar()
        guard let day = calendar.date(forDayKey: key),
              let date = calendar.calendar.date(bySettingHour: time == nil ? 18 : 20, minute: transcript.count % 60,
                                                second: 0, of: day) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let story = Story(
            text: transcript, date: date, duration: Double(60 + transcript.count % 81),
            processingStatus: "processed", createdAt: date, updatedAt: date,
            rememberedTime: time, rememberedTimeSource: time == nil ? nil : .user,
            rememberedTimeIsPrivate: false, rememberedTimeUpdatedAt: time == nil ? nil : date,
            memoryAnchorState: .done
        )
        let artifact = TranscriptArtifact(
            storyId: story.id, rawText: transcript, source: .remoteProvider,
            languageCode: "en", capturedAt: date, transcribedAt: date, audioDuration: story.duration, createdAt: date
        )
        let version = TranscriptVersion(
            transcriptArtifactId: artifact.id, storyId: story.id, revision: 1,
            text: transcript, kind: .sourceSnapshot, author: .source, createdAt: date
        )
        context.insert(story)
        context.insert(artifact)
        context.insert(version)
        let entryKey = time?.startDate ?? key
        let source = try DailyBiographyJobRunner.demoSource(
            dayKey: entryKey, story: story, artifact: artifact, version: version
        )
        let entry = DailyBiographyEntry(
            dayKey: entryKey, memoryStoryId: time == nil ? nil : story.id, calendarDate: source.calendarDate,
            sourceStoryIds: [story.id], sourceTranscriptArtifactIds: [artifact.id],
            sourceTranscriptVersionIds: [version.id], sourceFingerprint: source.fingerprint,
            timezoneIdentifiers: [TimeZone.current.identifier], title: title, prose: prose,
            combinedTranscript: transcript, provider: provenance(at: date), createdAt: date, updatedAt: date
        )
        context.insert(entry)

        func encoded(_ name: String) -> DayPhotoEncoder.Output? {
            autoreleasepool {
                guard let data = try? Data(contentsOf: images.appendingPathComponent(name)) else { return nil }
                return DayPhotoEncoder.encode(data)
            }
        }
        if photo {
            let names = [image, "day-\(key)-b.jpg", "day-\(key)-c.jpg"]
            for (position, name) in names.enumerated() {
                if let output = encoded(name) {
                    context.insert(DayPhoto(dayKey: key, encoded: output, position: position, now: date))
                }
            }
        } else if let output = encoded(image) {
            let painting = DayIllustration(dayKey: entry.dayKey, memoryStoryId: entry.memoryStoryId, at: date)
            painting.replace(
                with: output, sceneDescription: scene, sourceFingerprint: DayIllustrationRunner.demoFingerprint(for: entry),
                providerModelId: "demo", at: date
            )
            context.insert(painting)
        }
        return story
    }

    private func provenance(at date: Date) -> RemoteProcessingProvenance {
        RemoteProcessingProvenance(
            providerId: "demo", modelAlias: "demo", modelId: "demo", modelPolicyVersion: "demo",
            providerRequestId: nil, processedAt: date, processingDurationMilliseconds: 0,
            retentionAttestation: RemoteRetentionAttestation(
                mode: .zeroDataRetention, maximumRetentionSeconds: 0, policyVersion: "demo", attestedAt: date
            )
        )
    }
}
#endif
