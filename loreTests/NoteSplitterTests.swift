import Testing
@testable import lore

struct NoteSplitterTests {
    private let today = "I spent the whole morning fixing the garden gate with my neighbor and a borrowed drill. "
    private let plums = "When I was seven my cousin and I stole plums from the garden behind our house. "
    private let college = "In 2010 I moved into a tiny dorm room with a broken window and no heating. "

    @Test(arguments: ["One. Two? Three!", "  Leading space. Then more.\n\nNew paragraph. ", "no punctuation at all", "今日は市場に行った。七歳のとき梅を盗んだ。", "   "])
    func sentencesAddUpToTheWholeText(text: String) {
        #expect(NoteSplitter.sentences(in: text).joined() == text)
    }

    @Test func todayComesFirstAndEachTimeGetsOnePart() {
        let parts = split([plums, today, college, plums], [(1, 1, seven), (3, 3, .year(start: 2010, end: 2010)), (4, 4, seven)])
        #expect(parts.map(\.text) == [today, plums + plums, college].map { $0.trimmingCharacters(in: .whitespaces) })
        #expect(parts.map { $0.time?.time.startDate } == [nil, "1997-01-01", "2010-01-01"])
    }

    @Test func aWholeNoteAboutThePastStaysWholeHoweverShort() {
        let parts = split(["I was seven. "], [(1, 1, seven)])
        #expect(parts.count == 1)
        #expect(parts.first?.time != nil)
    }

    @Test func aShortLeadInJoinsItsMemory() {
        let parts = split(["So, today. ", plums, "Anyway. "], [(2, 2, seven)])
        #expect(parts.map(\.text) == ["So, today. " + plums + "Anyway."])
        #expect(parts.first?.time != nil)
    }

    @Test func aShortMemoryWithFillerIsStillAMemory() {
        let filler = split(["Okay. ", "I broke my arm when I was seven. "], [(2, 2, seven)])
        #expect(filler.map(\.text) == ["Okay. I broke my arm when I was seven."])
        #expect(filler.first?.time != nil)
        let two = split(["I broke my arm at seven. ", "In 2010 I moved. "], [(1, 1, seven), (2, 2, .year(start: 2010, end: 2010))])
        #expect(two.map { $0.time?.time.startDate } == ["1997-01-01", "2010-01-01"])
    }

    @Test func aShortAsideStaysWithToday() {
        #expect(split([today, "I was seven once. "], [(2, 2, seven)]).isEmpty)
    }

    @Test func aTimeTheDeviceCannotPlaceStaysWithToday() {
        #expect(split([today, plums], [(2, 2, .age(start: 90, end: 90))]).isEmpty)
        #expect(split([today, plums], []).isEmpty)
    }

    @Test(arguments: [[(2, 1)], [(0, 1)], [(2, 3)], [(1, 2), (2, 2)], [(2, 2), (1, 1)]])
    func rangesThatMakeNoSenseSplitNothing(ranges: [(Int, Int)]) {
        #expect(split([today, plums], ranges.map { ($0.0, $0.1, seven) }).isEmpty)
    }

    private let seven = MemoryAnchor.age(start: 7, end: 7)

    private func split(_ sentences: [String], _ passages: [(Int, Int, MemoryAnchor)]) -> [NoteSplitter.Part] {
        NoteSplitter.parts(
            of: sentences.map { $0[...] },
            passages: passages.map { MemoryPassage(firstSentence: $0.0, lastSentence: $0.1, anchor: $0.2) },
            recordedDay: "2026-11-19", birthYear: 1990
        )
    }
}
