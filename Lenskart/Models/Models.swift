import SwiftUI

struct Speaker: Identifiable, Codable, Hashable {
    var id: Int
    var name: String

    var color: Color { Speaker.palette[id % Speaker.palette.count] }
    var initials: String {
        let parts = name.split(separator: " ")
        return parts.prefix(2).compactMap { $0.first }.map(String.init).joined().uppercased()
    }

    static let palette: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .indigo, .brown]
}

struct Segment: Identifiable, Codable, Hashable {
    var id = UUID()
    var speakerID: Int
    var text: String
    /// Seconds from the start of the meeting.
    var time: TimeInterval
    var endTime: TimeInterval?
    var recovered: Bool?
}

struct ActionItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var task: String
    /// nil means nobody took it: the item is listed as open.
    var owner: String?
    var due: String?
    var done = false
    var sourceID: UUID?
    var ownerSpeakerID: Int?

    var isOpen: Bool { owner?.isEmpty ?? true }
}

struct MeetingNotes: Codable, Hashable {
    var summary: String
    var keyPoints: [String]
    var decisions: [String]
    var actions: [ActionItem]
    var openQuestions: [String]
    var droppedIdeas: [String]
}

struct Meeting: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var date: Date
    var duration: TimeInterval
    var languageID: String
    var speakers: [Speaker]
    var segments: [Segment]
    var notes: MeetingNotes?
    var notesError: String?
    var recordingWarning: String?

    func speaker(_ id: Int) -> Speaker {
        speakers.first { $0.id == id } ?? Speaker(id: id, name: "Speaker \(id + 1)")
    }

    var wordCount: Int { segments.reduce(0) { $0 + $1.text.split(separator: " ").count } }

    /// "[Name]: text" lines, the format the notes engine reads.
    var transcriptLines: [String] {
        segments.map { "[\(speaker($0.speakerID).name)]: \($0.text)" }
    }

    var plainText: String {
        var out = "\(title)\n\(date.formatted(date: .abbreviated, time: .shortened))\n\n"
        if let n = notes {
            out += "SUMMARY\n\(n.summary)\n\n"
            if !n.decisions.isEmpty { out += "DECISIONS\n" + n.decisions.map { "• \($0)" }.joined(separator: "\n") + "\n\n" }
            if !n.actions.isEmpty {
                out += "ACTIONS\n" + n.actions.map {
                    "☐ \($0.task) — \($0.owner ?? "OPEN")\($0.due.map { ", due \($0)" } ?? "")"
                }.joined(separator: "\n") + "\n\n"
            }
        }
        out += "TRANSCRIPT\n" + transcriptLines.joined(separator: "\n")
        return out
    }
}

struct LanguageOption: Identifiable, Hashable {
    let id: String   // BCP-47, e.g. "en-IN"
    let label: String

    static let all: [LanguageOption] = [
        .init(id: "en-IN", label: "English (India)"),
        .init(id: "hi-IN", label: "Hindi"),
        .init(id: "en-US", label: "English (US)"),
    ]
}

extension TimeInterval {
    var clock: String {
        let s = Int(self)
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}
