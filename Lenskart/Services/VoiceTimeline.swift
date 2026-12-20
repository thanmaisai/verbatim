import Foundation

struct VoiceTurn: Sendable {
    var speaker: Int
    var start: Double
    var end: Double
}

/// SpeakerKit cluster numbers are local to each inference. Match by shared airtime
/// before assigning new IDs. The same mapping is used for the final full recording.
struct VoiceTimeline {
    private(set) var turns: [VoiceTurn] = []
    private var nextID = 0

    static func mapping(_ incoming: [VoiceTurn], against history: [VoiceTurn]) -> [Int: Int] {
        struct Pair: Hashable { let cluster: Int; let id: Int }
        var scores: [Pair: Double] = [:]
        var first = 0
        for turn in incoming {
            while first < history.count && history[first].end <= turn.start { first += 1 }
            for old in history[first...] {
                if old.start >= turn.end { break }
                let overlap = min(turn.end, old.end) - max(turn.start, old.start)
                if overlap > 0 { scores[Pair(cluster: turn.speaker, id: old.speaker), default: 0] += overlap }
            }
        }
        var result = [Int: Int]()
        var used = Set<Int>()
        for (pair, seconds) in scores.sorted(by: {
            if $0.value != $1.value { return $0.value > $1.value }
            return ($0.key.id, $0.key.cluster) < ($1.key.id, $1.key.cluster)
        }) where seconds >= 0.25 && result[pair.cluster] == nil && !used.contains(pair.id) {
            result[pair.cluster] = pair.id
            used.insert(pair.id)
        }
        return result
    }

    mutating func update(_ incoming: [VoiceTurn], from start: Double, references: [VoiceTurn] = []) {
        guard !incoming.isEmpty else { return }
        let reference = references + turns.filter { $0.end > start }
        var ids = Self.mapping(incoming, against: reference)
        var replacement = [VoiceTurn]()
        for var turn in incoming where turn.end > start {
            if ids[turn.speaker] == nil {
                ids[turn.speaker] = nextID
                nextID += 1
            }
            turn.speaker = ids[turn.speaker]!
            turn.start = max(start, turn.start)
            replacement.append(turn)
        }
        guard !replacement.isEmpty else { return }
        turns.removeAll { $0.start >= start }
        if let last = turns.last, last.end > start { turns[turns.count - 1].end = start }
        turns.append(contentsOf: replacement)
    }
}

/// Keep a short sample of each voice for re-identification across long silences.
/// Samples exist only in memory for the current meeting.
struct VoiceWindow {
    static let rate = 16_000
    private var audio = [Float]()
    private var endFrame = 0
    private var examples = [Int: [Float]]()
    private var lastClearEnd = [Int: Double]()

    mutating func append(_ samples: [Float], at start: Double) {
        let frame = Int((start * Double(Self.rate)).rounded())
        let gap = max(0, frame - endFrame)
        if gap >= Self.rate * 45 {
            audio.removeAll(keepingCapacity: true)
        } else if !audio.isEmpty {
            audio += repeatElement(Float.zero, count: gap)
        }
        audio += samples
        endFrame = frame + samples.count
        if audio.count > 45 * Self.rate { audio.removeFirst(audio.count - 45 * Self.rate) }
    }

    var start: Double { Double(endFrame - audio.count) / Double(Self.rate) }

    func input() -> (samples: [Float], offset: Double, references: [VoiceTurn]) {
        var samples = [Float]()
        var references = [VoiceTurn]()
        for id in examples.keys.sorted() {
            // The rolling window already contains this voice while the turn overlaps.
            guard (lastClearEnd[id] ?? 0) < start + 0.5, let sample = examples[id] else { continue }
            let from = Double(samples.count) / Double(Self.rate)
            samples += sample
            references.append(VoiceTurn(speaker: id, start: from, end: Double(samples.count) / Double(Self.rate)))
            samples += repeatElement(Float.zero, count: Self.rate / 2)
        }
        let offset = start - Double(samples.count) / Double(Self.rate)
        references = references.map { VoiceTurn(speaker: $0.speaker, start: $0.start + offset, end: $0.end + offset) }
        samples += audio
        return (samples, offset, references)
    }

    mutating func remember(_ turns: [VoiceTurn]) {
        for turn in turns where turn.start >= start && turn.end - turn.start >= 2 {
            lastClearEnd[turn.speaker] = turn.end
            let a = max(0, Int((turn.start - start + 0.15) * Double(Self.rate)))
            let b = min(audio.count, a + Self.rate * 4, Int((turn.end - start - 0.15) * Double(Self.rate)))
            guard b - a > (examples[turn.speaker]?.count ?? 0),
                  examples.count < 12 || examples[turn.speaker] != nil else { continue }
            examples[turn.speaker] = Array(audio[a..<b])
        }
    }
}
