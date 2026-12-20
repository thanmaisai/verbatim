import Foundation
import Observation
import WhisperKit

/// On-device Whisper (WhisperKit, CoreML). Downloaded once on Wi-Fi, then runs offline.
/// Writes the live transcript in English, Hindi and Hinglish.
@MainActor @Observable
final class WhisperModel {
    static let shared = WhisperModel()

    enum State: Equatable { case idle, missing, downloading(Double), loading, ready, failed(String) }

    /// Argmax's recommended model for multilingual accuracy on iPhone.
    static let variant = "large-v3-v20240930_626MB"
    private static let folderKey = "whisperModelFolder"  // relative to Documents

    var state: State = .idle
    static let totalMB = 626.0

    /// Megabytes under `url`, counting partial downloads.
    nonisolated static func folderMB(_ url: URL) -> Double {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var bytes = 0
        for case let f as URL in e { bytes += (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        return Double(bytes) / 1_000_000
    }
    private(set) var pipe: WhisperKit?

    private var failed: Bool { if case .failed = state { return true }; return false }
    var busy: Bool {
        switch state {
        case .idle, .downloading, .loading: true
        default: false
        }
    }
    var isReady: Bool { state == .ready }

    /// Loads the model from disk, downloading it first if this phone does not have it yet.
    func prepare(install: Bool = false) async {
        switch state {
        case .downloading, .loading, .ready: return
        default: break
        }
        do {
            let docs = URL.documentsDirectory
            let folder: URL
            if !(install && failed), let rel = UserDefaults.standard.string(forKey: Self.folderKey),
               FileManager.default.fileExists(atPath: docs.appending(path: rel).path) {
                folder = docs.appending(path: rel)
            } else {
                guard install else { state = .missing; return }
                state = .downloading(0)
                let base = docs.appending(path: "whisper")
                // WhisperKit reports progress per file and one file is 400 MB, so measure bytes on disk.
                let poll = Task { @MainActor in
                    while !Task.isCancelled {
                        let mb = await Task.detached(priority: .utility) { Self.folderMB(base) }.value
                        if case .downloading = self.state { self.state = .downloading(min(0.99, mb / Self.totalMB)) }
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
                defer { poll.cancel() }
                folder = try await WhisperKit.download(variant: Self.variant, downloadBase: base)
                // Save only after a complete download, relative so app updates keep it.
                let rel = String(folder.path.dropFirst(docs.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                UserDefaults.standard.set(rel, forKey: Self.folderKey)
            }
            state = .loading
            let started = Date.now
            let tokenizer: LocalTokenizer
            do { tokenizer = try await LocalTokenizer.load(model: folder, install: install) }
            catch {
                if !install { state = .missing; return }
                throw error
            }
            print("[whisper] tokenizer \(Date.now.timeIntervalSince(started))s")
            let config = WhisperKitConfig(modelFolder: folder.path,
                computeOptions: ModelComputeOptions(audioEncoderCompute: .cpuAndGPU, textDecoderCompute: .cpuAndGPU),
                verbose: false, prewarm: false, load: false, download: false)
            let kit = try await WhisperKit(config)
            kit.tokenizer = tokenizer
            kit.textDecoder.isModelMultilingual = true
            try await kit.loadModels()
            print("[whisper] encoder \(kit.currentTimings.encoderLoadTime)s decoder \(kit.currentTimings.decoderLoadTime)s")
            pipe = kit
            print("[whisper] local load in \(Date.now.timeIntervalSince(started))s")
            state = .ready
            print("[whisper] ready from \(folder.lastPathComponent)")
        } catch {
            state = .failed(error.localizedDescription)
            print("[whisper] prepare failed: \(error)")
        }
    }

    struct Piece {
        var start: Double
        var end: Double
        var text: String
        var recovered = false
    }

    struct Result {
        var language: String?
        var pieces: [Piece]
        var reliable: Bool
    }

    /// Previews stream text as decoding proceeds. Only committed audio needs word alignment.
    func transcribe(_ samples: [Float], preview: Bool, language: String? = nil, reviewing: Bool = false,
                    update: (@Sendable (String) -> Void)? = nil) async throws -> Result {
        guard let pipe else { throw WhisperError.modelsUnavailable("Speech model is not loaded.") }
        var options = DecodingOptions()
        options.language = language
        options.detectLanguage = language == nil
        // Avoid reusing an English prefill while detecting Hindi in this window.
        options.usePrefillCache = language != nil
        options.temperatureFallbackCount = preview || reviewing ? 0 : 1
        options.skipSpecialTokens = true
        options.withoutTimestamps = preview
        options.wordTimestamps = !preview
        options.windowClipTime = 0.2
        options.sampleLength = preview ? min(160, 24 + samples.count / 1600) : 224
        let results: [TranscriptionResult] = try await pipe.transcribe(audioArray: samples, decodeOptions: options) { progress in
            if let update, progress.tokens.count.isMultiple(of: 2) {
                let text = Self.clean(progress.text)
                if !text.isEmpty { update(text) }
            }
            return nil
        }
        let duration = Double(samples.count) / SampleBuffer.rate
        let pieces = results.flatMap(\.segments).flatMap { seg -> [Piece] in
            let text = Self.clean(seg.text)
            guard !text.isEmpty else { return [] }
            if !preview, let words = seg.words, !words.isEmpty,
               Self.clean(words.map(\.word).joined()) == text {
                return words.compactMap { word in
                    let t = word.word.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !t.isEmpty else { return nil }
                    return Piece(start: min(duration, Double(word.start)), end: min(duration, Double(word.end)), text: t)
                }
            }
            return [Piece(start: min(duration, Double(seg.start)), end: min(duration, Double(seg.end)), text: text)]
        }
        if !preview && !reviewing && pieces.isEmpty && language == nil {
            let other = results.first?.language == "hi" ? "en" : "hi"
            return try await transcribe(samples, preview: false, language: other)
        }
        let segments = results.flatMap(\.segments)
        let reliable = !segments.isEmpty && segments.allSatisfy {
            $0.avgLogprob >= -0.55 && $0.noSpeechProb < 0.4 && $0.compressionRatio < 2.2
        }
        return Result(language: results.first?.language ?? language, pieces: pieces, reliable: reliable)
    }

    /// Strips leftover tokens and the stock phrases Whisper invents on silence.
    nonisolated private static func clean(_ raw: String) -> String {
        var t = raw.replacingOccurrences(of: #"<\|[^|]*\|>"#, with: "", options: .regularExpression)
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased().trimmingCharacters(in: .punctuationCharacters)
        let hallucinations = ["thanks for watching", "thank you for watching",
                              "please subscribe", "subscribe to my channel"]
        return hallucinations.contains(lower) ? "" : t
    }
}

/// Thread-safe store for 16 kHz samples coming from the audio thread.
final class SampleBuffer: @unchecked Sendable {
    static let rate = 16_000.0
    private let lock = NSLock()
    private var samples: [Float] = []
    /// Seconds of audio already handed out (the start time of `samples[0]`).
    private var consumed = 0.0

    func append(_ new: [Float]) {
        lock.lock(); samples.append(contentsOf: new); lock.unlock()
    }

    var pendingSeconds: Double {
        lock.lock(); defer { lock.unlock() }
        return Double(samples.count) / Self.rate
    }

    /// The audio not yet locked in, and its start time in the meeting.
    func snapshot() -> (samples: [Float], start: Double) {
        lock.lock(); defer { lock.unlock() }
        return (Array(samples.prefix(20 * Int(Self.rate))), consumed)
    }

    /// Drops the first `seconds` of pending audio once its text is locked in.
    func consume(seconds: Double) {
        lock.lock(); defer { lock.unlock() }
        let n = min(samples.count, max(0, Int(seconds * Self.rate)))
        samples.removeFirst(n)
        consumed += Double(n) / Self.rate
    }

    /// A good place to end a chunk: the middle of the first pause (about 0.35 s of quiet)
    /// found after `minSeconds`. With `force`, the quietest moment in the last 4 s instead.
    static func cutPoint(_ x: [Float], minSeconds: Double, force: Bool) -> Double? {
        let frame = Int(rate * 0.05)                     // 50 ms frames
        let n = x.count / frame
        guard n > 4 else { return nil }
        var energy = [Float](repeating: 0, count: n)
        for i in 0..<n { energy[i] = rms(Array(x[i * frame ..< (i + 1) * frame])) }
        let loud = energy.sorted()[Int(Double(n) * 0.9)]
        let quiet = max(0.0008, min(0.003, loud * 0.10))
        let first = Int(minSeconds / 0.05)
        var run = 0
        if first < n {
            for i in first..<n {
                run = energy[i] < quiet ? run + 1 : 0
                if run >= 7 { return Double(i - 3) * 0.05 }  // middle of the pause
            }
        }
        guard force else { return nil }
        let from = max(first, n - 80)
        guard from < n else { return Double(n) * 0.05 }
        let best = (from..<n).min { energy[$0] < energy[$1] } ?? n - 1
        return Double(best) * 0.05
    }

    /// Gate on two active frames, not the mean over a long pause. Limit gain and prevent clipping.
    static func speech(_ x: [Float]) -> [Float]? {
        let frame = 800
        var active = 0
        var peak: Float = 0
        var strongest: Float = 0
        for start in stride(from: 0, to: x.count, by: frame) {
            let end = min(start + frame, x.count)
            var power: Float = 0
            for i in start..<end {
                power += x[i] * x[i]
                peak = max(peak, abs(x[i]))
            }
            let level = sqrt(power / Float(end - start))
            if level >= 0.0012 { active += 1 }
            strongest = max(strongest, level)
        }
        guard active >= 2 else { return nil }
        let gain = min(8, 0.95 / peak, 0.06 / strongest)
        return gain > 1.1 ? x.map { $0 * gain } : x
    }

    static func rms(_ x: [Float]) -> Float {
        guard !x.isEmpty else { return 0 }
        var sum: Float = 0
        for v in x { sum += v * v }
        return sqrt(sum / Float(x.count))
    }
}
