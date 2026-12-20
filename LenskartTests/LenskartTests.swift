import Foundation
import Testing
@testable import Lenskart

@Test func appBundleLoads() {
    #expect(Bundle.main.bundleIdentifier != nil)
}

@Test func quietVoiceAfterSilence() throws {
    var samples = [Float](repeating: 0, count: 64_000)
    #expect(SampleBuffer.speech(samples) == nil)
    samples += [Float](repeating: 0.002, count: 3200)
    let boosted = try #require(SampleBuffer.speech(samples))
    #expect(boosted.last! > 0.002)
}

@Test @MainActor func interruptionAndPause() {
    let words: [WhisperModel.Piece] = [
        .init(start: 0, end: 1, text: "Friday"),
        .init(start: 1.1, end: 1.4, text: "No,"),
        .init(start: 1.4, end: 2, text: "Monday"),
        .init(start: 2.1, end: 2.2, text: "please."),
        .init(start: 3, end: 4, text: "Okay.")
    ]
    let turns: [Diarizer.Turn] = [
        .init(speaker: 5, start: 0, end: 1),
        .init(speaker: 2, start: 1.1, end: 2),
        .init(speaker: 7, start: 3, end: 4)
    ]
    let lines = LiveSession.lines(from: words, turns: turns)
    #expect(lines.map(\.speakerID) == [5, 2, 7])
    #expect(lines[1].text == "No, Monday please.")
}

@Test func noAssumedOwner() {
    #expect(NotesEngine.owner("Speaker 1", speaker: "Speaker 1", evidence: "Someone should check the app.") == nil)
    #expect(NotesEngine.owner("Aman", speaker: "Speaker 2", evidence: "Can someone ask Ram?") == nil)
    #expect(NotesEngine.owner("Speaker 2", speaker: "Speaker 2", evidence: "मैं कल रिपोर्ट भेज दूंगी।") == "Speaker 2")
}

@Test func boundedLongTranscript() {
    let lines = (0..<1000).map { "\($0) [Speaker 1] मैं कल रिपोर्ट भेज दूंगी। I'll send the report tomorrow." }
    let chunks = NotesEngine.chunks(lines)
    #expect(chunks.allSatisfy { $0.utf8.count <= 4800 })
    #expect(chunks.joined(separator: "\n") == lines.joined(separator: "\n"))
}

@Test func judgeChangesDateAndDropsIdea() {
    let lines = [
        Segment(speakerID: 0, text: "Priya will send the budget on Friday.", time: 0),
        Segment(speakerID: 1, text: "Move the budget deadline to Tuesday instead of Friday.", time: 5)
    ]
    let meeting = Meeting(title: "Budget", date: .now, duration: 10, languageID: "auto", speakers: [], segments: lines)
    let revised = NotesEngine.revisedDeadline(task: "Send budget", after: lines[0], meeting: meeting)
    #expect(revised?.date == "Tuesday")
    #expect(NotesEngine.revisedDeadline(task: "Update pricing", after: lines[0], meeting: meeting) == nil)
    #expect(NotesEngine.isRejection("The TV ad was dropped."))
    #expect(!NotesEngine.isRejection("Launch on 15 January."))
}
