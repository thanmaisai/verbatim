import Foundation

/// Look only where SpeakerKit heard sustained speech but Whisper left a gap.
/// Existing words (including dates) are never replaced by this pass.
enum AudioReview {
    typealias Piece = WhisperModel.Piece

    static func gaps(turns: [VoiceTurn], words: [Piece]) -> [Range<Double>] {
        var gaps = [Range<Double>]()
        var first = 0
        let ordered = words.sorted { $0.start < $1.start }
        let turns = turns.sorted { $0.start < $1.start }
        var previousEnd = 0.0
        for (i, turn) in turns.enumerated() {
            // Stay out of overlapping talk, where the owner would be ambiguous.
            var cursor = max(0, turn.start, previousEnd)
            previousEnd = max(previousEnd, turn.end)
            let end = i + 1 < turns.count ? min(turn.end, turns[i + 1].start) : turn.end
            guard end - cursor >= 1.6 else { continue }
            while first < ordered.count && ordered[first].end < cursor { first += 1 }
            func addGap(to stop: Double) {
                if stop - cursor >= 1.6 { gaps.append(cursor..<min(stop, cursor + 10)) }
            }
            for word in ordered[first...] {
                if word.start >= end { break }
                addGap(to: word.start)
                cursor = max(cursor, word.end)
            }
            addGap(to: end)
        }
        return gaps.sorted {
            let lhs = $0.upperBound - $0.lowerBound
            let rhs = $1.upperBound - $1.lowerBound
            return lhs == rhs ? $0.lowerBound < $1.lowerBound : lhs > rhs
        }
    }

    static func accepted(_ result: WhisperModel.Result, in gap: Range<Double>, existing: [Piece]) -> [Piece] {
        guard result.reliable, let first = result.pieces.first, let last = result.pieces.last,
              last.end - first.start >= 0.5 else { return [] }
        func normalized(_ text: String) -> String {
            text.lowercased().split { $0.isWhitespace || $0.isPunctuation }.joined(separator: " ")
        }
        let text = normalized(result.pieces.map(\.text).joined(separator: " "))
        let words = text.split(separator: " ")
        guard Set(words).count >= 2, words.count <= 6 * Set(words).count,
              Double(words.count) <= 6 * (gap.upperBound - gap.lowerBound) else { return [] }
        let nearby = existing.filter { $0.end >= gap.lowerBound - 4 && $0.start <= gap.upperBound + 4 }
        guard !normalized(nearby.map(\.text).joined(separator: " ")).contains(text) else { return [] }
        return result.pieces.map {
            Piece(start: gap.lowerBound + $0.start, end: min(gap.upperBound, gap.lowerBound + $0.end), text: $0.text, recovered: true)
        }
    }

    @MainActor static func recover(url: URL, turns: [VoiceTurn], words: [Piece]) async -> [Piece] {
        var output = words
        let deadline = ContinuousClock.now + .seconds(8)
        for gap in gaps(turns: turns, words: words).prefix(2) {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
            let samples = await Task.detached { Recording.clip(url, range: gap) }.value
            guard let samples, let audio = SampleBuffer.speech(samples),
                  let result = try? await WhisperModel.shared.transcribe(audio, preview: false, reviewing: true)
            else { continue }
            output += accepted(result, in: gap, existing: output)
        }
        return output.sorted { $0.start < $1.start }
    }
}
