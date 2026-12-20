import Foundation
import Testing
@testable import Verbatim

private func turn(_ id: Int, _ text: String, at start: Double) -> Segment {
    Segment(speakerID: id, text: text, time: start, endTime: start + 2)
}

@Test func retroactiveNamesAndLongGaps() throws {
    let lines = [
        turn(1, "I sent the brief.", at: 0),
        turn(0, "Hey Thanmai, can you send the list?", at: 4),
        turn(1, "Yes, I'll send it Monday.", at: 7),
        turn(2, "I'm Meera. Priya, could you help?", at: 10),
        turn(0, "Yes.", at: 13),
        turn(1, "It's ready.", at: 3400)
    ]
    var m = Meeting(title: "Review", date: .now, duration: 3402, languageID: "auto",
        speakers: (0...2).map { Speaker(id: $0, name: "Speaker \($0 + 1)") }, segments: lines)
    m.identifySpeakers()
    #expect(m.speakers.map(\.name) == ["Priya", "Thanmai", "Meera"])
    #expect(m.transcriptLines.first == "[Thanmai]: I sent the brief.")
    #expect(m.transcriptLines.last == "[Thanmai]: It's ready.")
    let saved = try JSONDecoder().decode(Meeting.self, from: JSONEncoder().encode(m))
    #expect(saved.transcriptLines == m.transcriptLines)
}

@Test func hindiAndHinglishIntroductions() {
    let lines = [
        turn(0, "नमस्ते राहुल, क्या आप तैयार हैं?", at: 0),
        turn(1, "हाँ, शुरू करते हैं।", at: 3),
        turn(2, "Mera naam Asha hai.", at: 6),
        turn(0, "मैं मीरा बोल रही हूँ।", at: 9)
    ]
    #expect(SpeakerNames.infer(lines) == [0: "मीरा", 1: "राहुल", 2: "Asha"])
}

@Test func namesDoNotDriftOrCollide() {
    let lines = [
        turn(0, "Hey, Thanmai!", at: 0), turn(1, "Yes?", at: 3),
        turn(0, "Hey Priya.", at: 6), turn(1, "One moment.", at: 10),
        turn(0, "Hey Thanmai.", at: 14), turn(2, "I'll interrupt.", at: 17)
    ]
    #expect(SpeakerNames.infer(lines) == [1: "Thanmai"])
    #expect(SpeakerNames.infer(lines, known: [1:"Tina"]) == [1:"Tina", 2:"Thanmai"])
}

@Test func ignoreMentionsGroupsAndUnrelatedReplies() {
    let lines = [
        turn(0, "Hey team, I emailed Thanmai.", at: 0), turn(1, "I'm ready.", at: 3),
        turn(0, "Hey Rahul and Priya.", at: 6), turn(2, "Okay.", at: 9),
        turn(0, "Hi Asha.", at: 12), turn(1, "New topic.", at: 100)
    ]
    #expect(SpeakerNames.infer(lines).isEmpty)
}

@Test func ownerAndNotesFollowCorrection() throws {
    var m = Meeting(title: "Speaker 1 update", date: .now, duration: 60, languageID: "auto",
        speakers: [Speaker(id: 0, name: "Speaker 1"), Speaker(id: 9, name: "Speaker 10")],
        segments: [turn(9, "Hey Thanmai!", at: 0), turn(0, "I'll call Priya.", at: 3)],
        notes: MeetingNotes(summary: "Speaker 1 called Speaker 10.", keyPoints: ["Speaker 1 agreed."],
            decisions: [], actions: [ActionItem(task: "Call Speaker 10", owner: "Speaker 1"),
                                     ActionItem(task: "Check prices", owner: nil)], openQuestions: [], droppedIdeas: []))
    m.identifySpeakers()
    #expect(m.notes?.summary == "Thanmai called Speaker 10.")
    m.renameSpeakers([0: "Tanya", 9: "Asha"])
    #expect(m.notes?.summary == "Tanya called Asha.")
    #expect(m.notes?.actions.first?.owner == "Tanya")
    #expect(m.notes?.actions.first?.task == "Call Asha")
    #expect(m.notes?.actions.last?.owner == nil)
    #expect(m.segments[0].text == "Hey Thanmai!")
    #expect(NotesEngine.owner("Priya", speaker: "Tanya", evidence: "I'll call Priya.") == "Tanya")
}

@Test func clustersCanRenumberWithoutChangingPeople() {
    var timeline = VoiceTimeline()
    timeline.update([VoiceTurn(speaker: 7, start: 0, end: 4),
                     VoiceTurn(speaker: 4, start: 4, end: 8)], from: 0)
    timeline.update([VoiceTurn(speaker: 0, start: 3, end: 4),
                     VoiceTurn(speaker: 1, start: 4, end: 8),
                     VoiceTurn(speaker: 2, start: 8, end: 12)], from: 3)
    #expect(timeline.turns.map(\.speaker) == [0, 0, 1, 2])
    timeline.update([VoiceTurn(speaker: 4, start: 0, end: 4),
                     VoiceTurn(speaker: 7, start: 4, end: 8),
                     VoiceTurn(speaker: 9, start: 8, end: 12),
                     VoiceTurn(speaker: 4, start: 3550, end: 3555)], from: 0)
    #expect(timeline.turns.map(\.speaker) == [0, 1, 2, 0])
}

@Test func rememberedVoiceAfterLongSilence() throws {
    var window = VoiceWindow()
    var timeline = VoiceTimeline()
    let audio = [Float](repeating: 0.1, count: 4 * VoiceWindow.rate)
    window.append(audio, at: 0)
    timeline.update([VoiceTurn(speaker: 5, start: 0, end: 4)], from: 0)
    window.remember(timeline.turns)
    #expect(window.input().references.isEmpty)
    #expect(window.input().samples.count == audio.count)
    window.append(audio, at: 3500)
    let sample = window.input()
    let reference = try #require(sample.references.first)
    #expect(sample.samples.count < 9 * VoiceWindow.rate)
    timeline.update([VoiceTurn(speaker: 8, start: reference.start, end: reference.end),
                     VoiceTurn(speaker: 8, start: 3500, end: 3504)], from: window.start, references: sample.references)
    #expect(timeline.turns.map(\.speaker) == [0, 0])
}

@Test func introductionDoesNotNameTheAnswerer() {
    let lines = [turn(0, "Hi I'm Asha.", at: 0), turn(1, "Great to meet you.", at: 3)]
    #expect(SpeakerNames.infer(lines) == [0: "Asha"])
}
