import Foundation
import Tokenizers
import WhisperKit

/// WhisperKit's default loader falls back to the Hub on *any* local parse error.
/// Inject a tokenizer before loading Core ML so even a broken cache stays offline.
struct LocalTokenizer: WhisperTokenizer {
    private let base: any Tokenizer
    let specialTokens: SpecialTokens
    let allLanguageTokens: Set<Int>

    static func load(model: URL, install: Bool) async throws -> LocalTokenizer {
        let repo = "openai/whisper-large-v3"
        let legacy = URL.documentsDirectory.appending(path: "huggingface/models/\(repo)")
        for folder in [model, legacy, model.appending(path: "models/\(repo)")] {
            if let tokenizer = try? await AutoTokenizer.from(modelFolder: folder),
               let local = try? LocalTokenizer(tokenizer) { return local }
        }
        guard install else { throw WhisperError.tokenizerUnavailable() }
        _ = try await AutoTokenizer.from(pretrained: repo)
        return try await LocalTokenizer(AutoTokenizer.from(modelFolder: legacy))
    }

    init(_ tokenizer: any Tokenizer) throws {
        base = tokenizer
        func token(_ name: String) throws -> Int {
            guard let id = tokenizer.convertTokenToId("<|\(name)|>") else {
                throw WhisperError.tokenizerUnavailable()
            }
            return id
        }
        // Limit language detection to the meeting languages, including short turns.
        allLanguageTokens = try [token("en"), token("hi")]
        specialTokens = try SpecialTokens(
            endToken: token("endoftext"), englishToken: token("en"),
            noSpeechToken: tokenizer.convertTokenToId("<|nocaptions|>") ?? token("nospeech"), noTimestampsToken: token("notimestamps"),
            specialTokenBegin: token("endoftext"), startOfPreviousToken: token("startofprev"),
            startOfTranscriptToken: token("startoftranscript"), timeTokenBegin: token("0.00"),
            transcribeToken: token("transcribe"), translateToken: token("translate"),
            whitespaceToken: tokenizer.encode(text: " ", addSpecialTokens: false).first ?? 220
        )
    }

    func encode(text: String) -> [Int] { base.encode(text: text) }
    func decode(tokens: [Int]) -> String { base.decode(tokens: tokens) }
    func convertTokenToId(_ token: String) -> Int? { base.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { base.convertIdToToken(id) }

    /// Hindi characters can span several byte tokens. Join those before grouping words.
    func splitToWordTokens(tokenIds: [Int]) -> (words: [String], wordTokens: [[Int]]) {
        var words = [String](), groups = [[Int]](), pending = [Int]()
        var afterSpecial = true
        for (i, token) in tokenIds.enumerated() {
            pending.append(token)
            let text = decode(tokens: pending)
            if text.hasSuffix("\u{fffd}") && i + 1 < tokenIds.count { continue }
            let special = token >= specialTokens.specialTokenBegin
            if special || afterSpecial || text.first?.isWhitespace == true || text.first?.isPunctuation == true {
                words.append(text)
                groups.append(pending)
            } else {
                words[words.count - 1] += text
                groups[groups.count - 1] += pending
            }
            pending.removeAll(keepingCapacity: true)
            afterSpecial = special
        }
        return (words, groups)
    }
}
