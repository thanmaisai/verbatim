import Foundation

/// Resolve a single name per voice for this meeting. A mention alone is never a vote.
enum SpeakerNames {
    private static let name = #"([\p{L}][\p{L}\p{M}'’-]{1,35})"#
    private static let boundary = #"(?:^|[.!?।…]\s*)"#
    private static let greeting = #"(?:hey|hello|hi|namaste|namaskar|हाय|हेलो|हैलो|हे|नमस्ते|नमस्कार)"#
    private static let address = try! NSRegularExpression(
        pattern: #"(?i)"# + boundary + #"\s*"# + greeting + #"[,\s]+"# + name +
            #"(?![\p{L}\p{M}'’-])(?!\s+(?:and|aur|और|is|was|will|said|has|told)\b)"#)
    private static let question = try! NSRegularExpression(
        pattern: #"(?i)"# + boundary + #"\s*"# + name +
            #"\s*[,，]\s*(?:(?:can|could|will|would|do|did|are|have)\s+you|what do you|please|aap|tum|आप|तुम)\b"#)
    private static let introduction = try! NSRegularExpression(
        pattern: #"(?i)"# + boundary + #"\s*(?:"# + greeting +
            #"(?:\s+(?:everyone|all|team|guys))?[,!\s]+)?(?:my name is|mera naam|मेरा नाम|i am|i['’]m|this is)\s+"# + name +
            #"(?=\s*(?:$|[,!.?।…]|(?:here|speaking|from|hai|है|and I)\b))"#)
    private static let hindiIntro = try! NSRegularExpression(
        pattern: #"(?i)"# + boundary + #"\s*(?:"# + greeting + #"[,\s]+)?(?:main|mein|मैं)\s+"# + name +
            #"\s+(?:bol\s+(?:raha|rahi)|बोल\s+(?:रहा|रही)|hoon|hun|हूँ|हूं)(?=\s|[,!.?।…]|$)"#)
    private static let excluded = Set("""
        all everyone everybody guys team friends folks there people gang buddy man bro boss sir maam madam
        good thanks thank welcome morning afternoon evening hi hey hello okay ok yes no sure so well please
        how can could will would what why who we you they he she me i my it this that the a an and actually
        i’m i'm we're we’re it's it’s let's let’s is has has been did are do anyone someone may please today
        just really very sorry ready here available late busy fine happy glad done free clear correct right
        not excited important great agreed true wrong new going working responsible meeting calling speaking
        main mein aap tum haan ji sab log dosto yaar kya kaise theek kal abhi
        आप तुम मैं हाँ हां जी क्या कैसे ठीक सभी सब दोस्तों तैयार यहाँ यहां
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> [String] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range(at: 1), in: text) else { return nil }
            let candidate = String(text[range])
            guard !excluded.contains(candidate.lowercased()) else { return nil }
            // "I am ready" and "this is urgent" are not introductions.
            let prefix = text[..<range.lowerBound].lowercased()
            if regex === introduction, ["i am ", "i'm ", "i’m ", "this is "].contains(where: prefix.hasSuffix),
               candidate.first?.isLowercase == true { return nil }
            return candidate.prefix(1).uppercased() + candidate.dropFirst()
        }
    }

    static func infer(_ segments: [Segment], known: [Int: String] = [:]) -> [Int: String] {
        var names = known
        var taken = Set(known.values.map { $0.lowercased() })
        func assign(_ name: String, to id: Int) {
            guard names[id] == nil, taken.insert(name.lowercased()).inserted else { return }
            names[id] = name
        }
        // A direct introduction outweighs an interrupted reply. Resolve these first.
        for line in segments {
            let intros = matches(introduction, line.text) + matches(hindiIntro, line.text)
            if let first = intros.first { assign(first, to: line.speakerID) }
        }
        var pending: (speaker: Int, name: String, end: Double?)?
        for line in segments {
            if let previous = pending, previous.speaker != line.speakerID {
                if previous.end.map({ line.time - $0 <= 10 }) ?? true {
                    assign(previous.name, to: line.speakerID)
                }
                pending = nil
            }
            let candidates = matches(address, line.text) + matches(question, line.text)
            let distinct = Set(candidates.map { $0.lowercased() })
            if distinct.count == 1, let candidate = candidates.first {
                pending = (line.speakerID, candidate, line.endTime)
            } else if !candidates.isEmpty {
                pending = nil
            }
        }
        return names
    }
}

extension Meeting {
    /// IDs stay fixed. This also lets older saved meetings pick up newly detected names.
    mutating func identifySpeakers() {
        guard speakers.count > 1 else { return }
        let known = speakers.filter { $0.name != "Speaker \($0.id + 1)" }
        renameSpeakers(SpeakerNames.infer(segments, known: Dictionary(uniqueKeysWithValues: known.map { ($0.id, $0.name) })))
    }

    mutating func renameSpeakers(_ names: [Int: String]) {
        let original = speakers
        var replacements: [String: String] = [:]
        for index in speakers.indices {
            let old = speakers[index]
            guard let new = names[old.id]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !new.isEmpty, new != old.name else { continue }
            replacements[old.name.lowercased()] = new
            speakers[index].name = new
        }
        guard !replacements.isEmpty else { return }
        // One pass handles swaps and keeps Speaker 1 distinct from Speaker 10.
        let alternatives = replacements.keys.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:))
        guard let regex = try? NSRegularExpression(pattern: #"(?i)(?<![\p{L}\p{M}\d])(?:"# +
            alternatives.joined(separator: "|") + #")(?![\p{L}\p{M}\d])"#) else { return }
        func replace(_ text: String) -> String {
            var result = text
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                guard let range = Range(match.range, in: text),
                      let new = replacements[text[range].lowercased()],
                      let target = Range(match.range, in: result) else { continue }
                result.replaceSubrange(target, with: new)
            }
            return result
        }
        title = replace(title)
        guard var notes else { return }
        notes.summary = replace(notes.summary)
        notes.keyPoints = notes.keyPoints.map(replace)
        notes.decisions = notes.decisions.map(replace)
        notes.droppedIdeas = notes.droppedIdeas.map(replace)
        notes.openQuestions = notes.openQuestions.map(replace)
        for i in notes.actions.indices {
            let item = notes.actions[i]
            let ownerID = item.ownerSpeakerID ?? original.first { $0.name == item.owner }?.id
            if let ownerID {
                notes.actions[i].ownerSpeakerID = ownerID
                notes.actions[i].owner = speaker(ownerID).name
            }
            notes.actions[i].task = replace(item.task)
        }
        self.notes = notes
    }
}
