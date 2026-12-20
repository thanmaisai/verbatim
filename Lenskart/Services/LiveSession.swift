import AVFoundation
import Observation
import Speech

/// Mic capture on the audio thread. Converts buffers to the analyzer's format.
final class AudioCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()

    func start(target: AVAudioFormat,
               onLevel: @escaping @Sendable (Float) -> Void,
               onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)

        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: inFormat, to: target) else {
            throw NSError(domain: "Audio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot convert microphone audio."])
        }

        input.installTap(onBus: 0, bufferSize: 4096, format: inFormat) { buffer, _ in
            if let ch = buffer.floatChannelData?[0] {
                let n = Int(buffer.frameLength)
                var sum: Float = 0
                for i in 0..<n { sum += ch[i] * ch[i] }
                onLevel(n > 0 ? sqrt(sum / Float(n)) : 0)
            }
            let ratio = target.sampleRate / inFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var fed = false
            var err: NSError?
            converter.convert(to: out, error: &err) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            if err == nil, out.frameLength > 0 { onBuffer(out) }
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// One live recording: mic, Apple's on-device SpeechAnalyzer, and who is talking.
@MainActor @Observable
final class LiveSession {
    enum Phase: Equatable { case idle, preparing(String), recording, finishing, failed(String) }

    var phase: Phase = .idle
    var segments: [Segment] = []
    var volatileText = ""
    var levels: [Float] = Array(repeating: 0, count: 48)
    var startDate: Date?
    var speakers: [Speaker] = [Speaker(id: 0, name: "You"), Speaker(id: 1, name: "Speaker 2")]
    var currentSpeaker = 0

    private let capture = AudioCapture()
    private var analyzer: SpeechAnalyzer?
    private var inputBuilder: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var languageID = "en-IN"

    // MARK: Speakers

    func addSpeaker() {
        let id = (speakers.map(\.id).max() ?? -1) + 1
        speakers.append(Speaker(id: id, name: "Speaker \(id + 1)"))
        currentSpeaker = id
    }

    func rename(_ id: Int, to name: String) {
        guard let i = speakers.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        speakers[i].name = name
    }

    // MARK: Recording

    static func supportedLocale(_ id: String) async -> Locale? {
        let supported = await SpeechTranscriber.supportedLocales
        return supported.first { $0.identifier(.bcp47) == id }
            ?? supported.first { $0.language.languageCode?.identifier == Locale(identifier: id).language.languageCode?.identifier }
    }

    func start(languageID: String) async {
        self.languageID = languageID
        phase = .preparing("Getting the microphone…")
        guard await AVAudioApplication.requestRecordPermission() else {
            phase = .failed("Microphone access is off. Turn it on in Settings.")
            return
        }
        do {
            guard SpeechTranscriber.isAvailable else {
                phase = .failed("Live transcription needs a real iPhone. The simulator has no speech engine.")
                return
            }
            guard let locale = await Self.supportedLocale(languageID) else {
                phase = .failed("\(languageID) speech is not supported on this phone.")
                return
            }
            let transcriber = SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults],
                attributeOptions: [.audioTimeRange]
            )
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                phase = .preparing("Downloading \(locale.identifier) speech model (needs network once)…")
                try await request.downloadAndInstall()
            }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                phase = .failed("No audio format for the speech model.")
                return
            }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let (stream, builder) = AsyncStream.makeStream(of: AnalyzerInput.self)
            self.analyzer = analyzer
            self.inputBuilder = builder

            resultsTask = Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        let text = String(result.text.characters)
                        await MainActor.run { self?.handle(text: text, isFinal: result.isFinal) }
                    }
                } catch {
                    await MainActor.run { self?.phase = .failed(error.localizedDescription) }
                }
            }

            try await analyzer.start(inputSequence: stream)
            try capture.start(
                target: format,
                onLevel: { [weak self] level in Task { @MainActor in self?.push(level: level) } },
                onBuffer: { buffer in builder.yield(AnalyzerInput(buffer: buffer)) }
            )
            startDate = .now
            phase = .recording
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func handle(text: String, isFinal: Bool) {
        if isFinal {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                let t = startDate.map { Date.now.timeIntervalSince($0) } ?? 0
                segments.append(Segment(speakerID: currentSpeaker, text: clean, time: t))
            }
            volatileText = ""
        } else {
            volatileText = text
        }
    }

    private func push(level: Float) {
        levels.removeFirst()
        levels.append(min(1, level * 12))
    }

    /// Stops the mic, flushes the last words, and returns the meeting (no notes yet).
    func stop() async -> Meeting {
        phase = .finishing
        capture.stop()
        inputBuilder?.finish()
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        await resultsTask?.value
        if !volatileText.isEmpty { handle(text: volatileText, isFinal: true) }
        let start = startDate ?? .now
        let used = Set(segments.map(\.speakerID))
        return Meeting(
            title: "Meeting \(start.formatted(date: .abbreviated, time: .shortened))",
            date: start,
            duration: Date.now.timeIntervalSince(start),
            languageID: languageID,
            speakers: speakers.filter { used.contains($0.id) },
            segments: segments
        )
    }
}
