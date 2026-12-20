import Foundation
import FoundationModels

// MARK: Structured output types for the on-device model

@Generable
struct GenAction {
    @Guide(description: "The task, short and concrete, in English.")
    var task: String
    @Guide(description: "Name of the person who committed to or was given the task, exactly as said. Empty string if nobody took it.")
    var owner: String
    @Guide(description: "Due date as agreed, e.g. 'Fri 26 Dec'. Empty string if no date was agreed.")
    var due: String
}

@Generable
struct GenChunkNotes {
    @Guide(description: "Main points discussed, one short sentence each.")
    var keyPoints: [String]
    @Guide(description: "Only things the group clearly agreed or decided.")
    var decisions: [String]
    @Guide(description: "Tasks someone committed to or was asked to do.")
    var actions: [GenAction]
    @Guide(description: "Ideas raised and then rejected, dropped or postponed. Never decisions.")
    var droppedIdeas: [String]
    @Guide(description: "Questions or topics left unresolved.")
    var openQuestions: [String]
}

@Generable
struct GenFinalNotes {
    @Guide(description: "A 3 to 6 word meeting title.")
    var title: String
    @Guide(description: "3 to 5 sentences: the purpose, what was decided and what happens next.")
    var summary: String
    var keyPoints: [String]
    var decisions: [String]
    var actions: [GenAction]
    var droppedIdeas: [String]
    var openQuestions: [String]
}

enum NotesError: LocalizedError {
    case modelUnavailable(String)
    var errorDescription: String? {
        switch self { case .modelUnavailable(let why): "On-device model unavailable: \(why)" }
    }
}

/// Turns a transcript into notes with Apple's on-device model. Long meetings are
/// split into chunks that fit the context window (map), then merged (reduce).
enum NotesEngine {
    static let wordsPerChunk = 450

    static var availabilityMessage: String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(let reason): String(describing: reason)
        }
    }

    static func generate(
        for meeting: Meeting,
        progress: @escaping @MainActor (String) -> Void
    ) async throws -> (title: String, notes: MeetingNotes) {
        if let why = availabilityMessage { throw NotesError.modelUnavailable(why) }

        let today = meeting.date.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        let names = meeting.speakers.map(\.name).joined(separator: ", ")
        let rules = """
        You take notes for a meeting held on \(today). Speakers: \(names). Each line starts with [Speaker name].
        The transcript can mix Hindi (Devanagari or romanized) and English in one sentence. Understand both; write the notes in English.
        Rules:
        - Copy names, numbers and dates exactly as spoken. Turn relative dates like "next Friday" or "kal" into a calendar date using today's date.
        - decisions: only what the group clearly agreed.
        - droppedIdeas: ideas someone raised that were rejected, dropped or postponed. Never put these in decisions.
        - actions: owner is the person who committed or was given the task. If nobody took it, owner is an empty string.
        - Never add anything that is not in the transcript. Empty lists are fine.
        """

        let chunks = chunk(meeting.transcriptLines)
        var partials: [GenChunkNotes] = []
        for (i, c) in chunks.enumerated() {
            await progress(chunks.count > 1 ? "Reading part \(i + 1) of \(chunks.count)…" : "Reading the transcript…")
            let session = LanguageModelSession(instructions: rules)
            let r = try await session.respond(to: "Transcript:\n" + c, generating: GenChunkNotes.self)
            partials.append(r.content)
        }

        await progress("Writing summary and actions…")
        let merged = partials.enumerated().map { i, p in
            """
            Part \(i + 1)
            Key points: \(p.keyPoints.joined(separator: " | "))
            Decisions: \(p.decisions.joined(separator: " | "))
            Dropped ideas: \(p.droppedIdeas.joined(separator: " | "))
            Open questions: \(p.openQuestions.joined(separator: " | "))
            Actions: \(p.actions.map { "\($0.task) (owner: \($0.owner.isEmpty ? "none" : $0.owner), due: \($0.due.isEmpty ? "none" : $0.due))" }.joined(separator: " | "))
            """
        }.joined(separator: "\n\n")

        let session = LanguageModelSession(instructions: rules + """

        You now get notes taken from consecutive parts of the same meeting.
        Merge them: remove duplicates, keep every distinct action, and if a later part drops or reverses
        something an earlier part decided, move it to droppedIdeas.
        """)
        let final = try await session.respond(to: merged, generating: GenFinalNotes.self).content

        let notes = MeetingNotes(
            summary: final.summary,
            keyPoints: final.keyPoints,
            decisions: final.decisions,
            actions: final.actions.map {
                ActionItem(task: $0.task,
                           owner: clean($0.owner),
                           due: clean($0.due))
            },
            openQuestions: final.openQuestions,
            droppedIdeas: final.droppedIdeas
        )
        return (final.title, notes)
    }

    private static func clean(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let blanks = ["", "none", "n/a", "unassigned", "nobody", "open", "unknown"]
        return blanks.contains(t.lowercased()) ? nil : t
    }

    private static func chunk(_ lines: [String]) -> [String] {
        var chunks: [String] = []
        var current: [String] = []
        var words = 0
        for line in lines {
            let n = line.split(separator: " ").count
            if words + n > wordsPerChunk, !current.isEmpty {
                chunks.append(current.joined(separator: "\n"))
                current = []; words = 0
            }
            current.append(line); words += n
        }
        if !current.isEmpty { chunks.append(current.joined(separator: "\n")) }
        return chunks
    }
}
