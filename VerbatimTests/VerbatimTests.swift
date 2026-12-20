import AVFoundation
import Foundation
import Testing
@testable import Verbatim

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

@Test func reviewOnlyUncoveredSpeech() {
    let turns = [VoiceTurn(speaker: 1, start: 0, end: 8), VoiceTurn(speaker: 2, start: 6, end: 12)]
    let words = [WhisperModel.Piece(start: 1, end: 3, text: "Friday"),
                 WhisperModel.Piece(start: 10, end: 12, text: "Monday")]
    #expect(AudioReview.gaps(turns: turns, words: words) == [3..<6, 8..<10])
    #expect(AudioReview.gaps(turns: [], words: words).isEmpty)
}

@Test func reviewRejectsUncertainOrRepeatedWords() {
    let words = [WhisperModel.Piece(start: 0, end: 1, text: "By Monday.")]
    var result = WhisperModel.Result(language: "en", pieces: words, reliable: false)
    #expect(AudioReview.accepted(result, in: 2..<5, existing: []).isEmpty)
    result.reliable = true
    #expect(AudioReview.accepted(result, in: 2..<5, existing: words).isEmpty)
    let added = AudioReview.accepted(result, in: 2..<5, existing: [])
    #expect(added.first?.start == 2)
    #expect(added.first?.recovered == true)
}

@Test func originalAudioAndRouteBoundary() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).caf")
    defer {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: Recording.sources(for: url))
    }
    func buffer(_ rate: Double, level: Float) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let b = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(rate)))
        b.frameLength = b.frameCapacity
        for i in 0..<Int(rate) { b.floatChannelData![0][i] = level }
        return b
    }
    let phone = try buffer(48000, level: 0.2)
    let glasses = try buffer(16000, level: 0.4)
    let timeline = try buffer(16000, level: 0.1)
    let audio = try Recording(url: url, target: timeline.format, keepSource: true)
    audio.startRoute(phone.format)
    audio.write(input: phone, converted: timeline)
    audio.startRoute(glasses.format)
    audio.write(input: glasses, converted: glasses)
    #expect(audio.finish() == nil)
    let native = try #require(Recording.clip(url, range: 0.25..<0.75))
    #expect(abs(native[1000] - 0.2) < 0.01)
    let across = try #require(Recording.clip(url, range: 0.5..<1.5))
    #expect(across.count == 16000)
    #expect(across.first == 0.1)
    #expect(across.last == 0.4)
    #expect(Recording.clip(url, range: 3..<4) == nil)
}

@Test func datedPromiseMissingFromSummary() {
    let lines = [
        Segment(speakerID: 1, text: "Yes, I will share the sales report on Friday.", time: 0, recovered: true),
        Segment(speakerID: 1, text: "I'll send the invite list by 12 January.", time: 4),
        Segment(speakerID: 1, text: "I'll draft the budget by Tuesday.", time: 7),
        Segment(speakerID: 1, text: "Cancel the budget draft.", time: 10),
        Segment(speakerID: 1, text: "I'll book a room if needed by Monday.", time: 14)
    ]
    let meeting = Meeting(title: "Plan", date: .now, duration: 20, languageID: "auto",
        speakers: [Speaker(id: 1, name: "Mira")], segments: lines)
    let model = GenFinalNotes(title: "Plan", summary: "Plan", keyPoints: [], decisions: [],
        actions: [GenAction(task: "Send invite list", line: 2, owner: "Mira", due: "")], droppedIdeas: [], openQuestions: [])
    let actions = NotesEngine.notes(model, meeting: meeting).actions
    #expect(actions.count == 2)
    #expect(actions.first?.due == "12 January")
    #expect(actions.last?.owner == "Mira")
    #expect(actions.last?.due == "Friday")
    #expect(actions.last?.sourceID == lines[0].id)
}
