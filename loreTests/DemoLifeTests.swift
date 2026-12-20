#if DEBUG && targetEnvironment(simulator)
import Foundation
import SwiftData
import Testing
import UIKit
@testable import lore

@MainActor
struct DemoLifeTests {
    @Test func isolatedJournalHasCompleteNotesAndNoPendingWork() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let images = directory.appendingPathComponent("images")
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("life.json")
        let json = """
        {
          "profile": {"name":"June","hometown":"Duluth","birthYear":1990,"pronouns":"she"},
          "days": [
            {"dayKey":"2026-12-20","kind":"photo","title":"Box","prose":"She opened it.",
             "transcript":"I opened it.","image":"day-2026-12-20.jpg","scene":"A box"},
            {"dayKey":"2026-12-19","kind":"painting","title":"Rain","prose":"It rained.",
             "transcript":"It rained.","image":"missing.jpg","scene":"Rain"}
          ],
          "memories": [
            {"id":"bread","toldOn":"2026-12-20","precision":"year","start":"1994-01-01","end":"1994-12-31",
             "title":"Bread","prose":"She helped.","transcript":"I helped.","image":"memory-bread.jpg","scene":"Bread"}
          ]
        }
        """
        try Data(json.utf8).write(to: url)
        for (index, name) in ["day-2026-12-20.jpg", "day-2026-12-20-b.jpg", "day-2026-12-20-c.jpg", "memory-bread.jpg"].enumerated() {
            let size = CGSize(width: 12 + index, height: 12)
            let data = UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 1) { renderer in
                renderer.fill(CGRect(origin: .zero, size: size))
            }
            try data.write(to: images.appendingPathComponent(name))
        }

        let demo = try DemoLife(url: url, screen: "transcript:bread")
        let context = demo.container.mainContext
        #expect(demo.container.configurations.allSatisfy { $0.isStoredInMemoryOnly })
        #expect(demo.profile.hasRemoteProcessingConsent)
        #expect(demo.profile.spokenLanguageCodes == ["en"])
        #expect(demo.path.count == 1)
        #expect(demo.recognizer.isAuthorized)
        #expect(demo.recognizer.stories.count == 3)
        #expect(demo.recognizer.dailyBiographyEntries.count == 3)
        #expect(try context.fetchCount(FetchDescriptor<TranscriptArtifact>()) == 3)
        #expect(try context.fetchCount(FetchDescriptor<TranscriptVersion>()) == 3)

        let photos = try context.fetch(FetchDescriptor<DayPhoto>()).inDayOrder()
        #expect(photos.map(\.position) == [0, 1, 2])
        #expect(photos.map(\.pixelWidth) == photos.map(\.pixelWidth).sorted())
        let memory = try #require(demo.recognizer.stories.first { $0.rememberedTime != nil })
        #expect(memory.rememberedTimeSource == .user)
        #expect(!memory.rememberedTimeRequiresPrivacy)
        #expect(demo.recognizer.recordedStoryDayKeys[memory.id] == "2026-12-20")
        #expect(demo.recognizer.storyDayKeys[memory.id] == nil)
        let paintings = try context.fetch(FetchDescriptor<DayIllustration>())
        #expect(paintings.count == 1)
        #expect(paintings.first?.memoryStoryId == memory.id)
        let entry = try #require(demo.recognizer.dailyBiographyEntries.first { $0.memoryStoryId == memory.id })
        #expect(entry.dayKey == "1994-01-01")
        #expect(paintings.first?.sourceFingerprint == DayIllustrationRunner.demoFingerprint(for: entry))

        demo.recognizer.toggleRecording()
        #expect(demo.recognizer.voiceGlowAudio() != nil)
        demo.recognizer.toggleRecording()
        #expect(!demo.recognizer.isRecording)
        let prepared = try DailyBiographyJobRunner.prepareCompletedDays(initialState: .queued, in: context)
        #expect(prepared.isEmpty)
        #expect(try context.fetchCount(FetchDescriptor<ProcessingJob>()) == 0)
    }
}
#endif
