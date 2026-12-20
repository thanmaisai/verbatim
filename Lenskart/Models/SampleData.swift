#if DEBUG
import Foundation

/// UI preview data only. Loaded when the app is launched with the `-seed` argument.
enum SampleData {
    static let meeting: Meeting = {
        let speakers = [Speaker(id: 0, name: "Thanmai"), Speaker(id: 1, name: "Priya"), Speaker(id: 2, name: "Rahul")]
        let lines: [(Int, String)] = [
            (0, "Okay, let's start. Launch date ke baare mein decide karna hai."),
            (1, "I think we should launch on 15 January. Marketing ready ho jayega by then."),
            (2, "What if we also do a TV ad? Budget toh hai."),
            (0, "TV ad is too expensive for now, let's drop that."),
            (2, "Haan theek hai, no TV ad."),
            (0, "So decided, launch is on 15 January."),
            (1, "I'll send the press kit to the agency by Friday, 26 December."),
            (2, "Main pricing sheet update kar dunga by Monday."),
            (0, "Someone should also check the app store screenshots."),
        ]
        let segments = lines.enumerated().map { i, l in Segment(speakerID: l.0, text: l.1, time: Double(i) * 14) }
        return Meeting(
            title: "Launch planning",
            date: .now.addingTimeInterval(-3600),
            duration: 312,
            languageID: "en-IN",
            speakers: speakers,
            segments: segments,
            notes: MeetingNotes(
                summary: "The team met to fix the launch date. They agreed to launch on 15 January and dropped the idea of a TV ad as too expensive. Priya and Rahul took the next steps.",
                keyPoints: ["Marketing will be ready by mid-January.", "A TV ad was considered for reach."],
                decisions: ["Launch on 15 January."],
                actions: [
                    ActionItem(task: "Send the press kit to the agency", owner: "Priya", due: "Fri 26 Dec"),
                    ActionItem(task: "Update the pricing sheet", owner: "Rahul", due: "Mon 22 Dec"),
                    ActionItem(task: "Check the App Store screenshots", owner: nil, due: nil),
                ],
                openQuestions: [],
                droppedIdeas: ["A TV ad, dropped as too expensive."]
            )
        )
    }()
}
#endif
