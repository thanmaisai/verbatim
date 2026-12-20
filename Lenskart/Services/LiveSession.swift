import AVFoundation
import Observation
import Speech

/// The microphone iOS is recording from right now.
struct MicSource: Equatable, Sendable {
    enum Kind: Sendable { case phone, airpods, glasses, bluetooth, wired, other }

    var name: String
    var kind: Kind
    /// Hardware input rate. Bluetooth call mics (HFP) run at 8 or 16 kHz.
    var sampleRate: Double

    var icon: String {
        switch kind {
        case .phone: "iphone"
        case .airpods: "airpods"
        case .glasses: "eyeglasses"
        case .bluetooth, .wired: "headphones"
        case .other: "mic.fill"
        }
    }

    var isBluetooth: Bool { [.airpods, .glasses, .bluetooth].contains(kind) }
    /// Below 24 kHz the speech model loses detail and accuracy drops.
    var isLowQuality: Bool { sampleRate > 0 && sampleRate < 24_000 }
    var rateText: String { sampleRate > 0 ? "\(Int(sampleRate / 1000)) kHz" : "" }

    static func current() -> MicSource {
        let session = AVAudioSession.sharedInstance()
        guard let port = session.currentRoute.inputs.first else {
            return MicSource(name: "No microphone", kind: .other, sampleRate: 0)
        }
        let lower = port.portName.lowercased()
        let kind: Kind
        switch port.portType {
        case .builtInMic:
            kind = .phone
        case .bluetoothHFP, .bluetoothLE, .bluetoothA2DP:
            if lower.contains("airpods") { kind = .airpods }
            else if lower.contains("lenskart") || lower.contains("glass") { kind = .glasses }
            else { kind = .bluetooth }
        case .headsetMic, .usbAudio, .lineIn:
            kind = .wired
        default:
            kind = .other
        }
        return MicSource(name: kind == .phone ? "iPhone mic" : port.portName, kind: kind, sampleRate: session.sampleRate)
    }
}

/// Records from whichever mic iOS has connected (iPhone, AirPods, B glasses over Bluetooth)
/// at the best quality that device allows, and keeps recording if the mic changes mid-meeting.
final class AudioCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var file: AVAudioFile?
    private var target: AVAudioFormat?
    private var onLevel: (@Sendable (Float) -> Void)?
    private var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var running = false

    /// Called on the main queue when the mic changes (connected, disconnected, switched).
    var onSourceChange: (@Sendable (MicSource) -> Void)?

    /// - recordTo: writes exactly what the speech model hears, for checking and re-transcribing.
    func start(target: AVAudioFormat,
               recordTo url: URL?,
               onLevel: @escaping @Sendable (Float) -> Void,
               onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws -> MicSource {
        self.target = target
        self.onLevel = onLevel
        self.onBuffer = onBuffer

        let session = AVAudioSession.sharedInstance()
        // Bluetooth mics are allowed so B glasses and AirPods work. High-quality Bluetooth
        // recording is used when the device supports it; otherwise iOS uses the call mic.
        try session.setCategory(.playAndRecord, mode: .default,
                                options: [.defaultToSpeaker, .allowBluetoothHFP, .bluetoothHighQualityRecording])
        try session.setActive(true)

        if let url {
            file = try AVAudioFile(forWriting: url, settings: target.settings,
                                   commonFormat: target.commonFormat, interleaved: target.isInterleaved)
        }
        running = true
        try configureAndStart()
        observe()
        return MicSource.current()
    }

    func stop() {
        running = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        file = nil  // closes the audio file
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// (Re)builds the tap for the current mic. Runs at start and after every route change.
    private func configureAndStart() throws {
        guard let target, let onLevel, let onBuffer else { return }
        let input = engine.inputNode
        input.removeTap(onBus: 0)

        // Apple voice processing (noise suppression, echo cancellation, gain control) on the
        // iPhone mic. Bluetooth mics already process their own audio, so leave them alone.
        let source = MicSource.current()
        let wantVP = source.kind == .phone
        if input.isVoiceProcessingEnabled != wantVP { try input.setVoiceProcessingEnabled(wantVP) }
        if wantVP { input.isVoiceProcessingAGCEnabled = true }

        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else {
            throw NSError(domain: "Audio", code: 2, userInfo: [NSLocalizedDescriptionKey: "No microphone input is available."])
        }
        guard let converter = AVAudioConverter(from: inFormat, to: target) else {
            throw NSError(domain: "Audio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot convert microphone audio."])
        }
        print("[audio] \(source.name) \(source.rateText) vp=\(wantVP) input=\(inFormat) target=\(target)")

        input.installTap(onBus: 0, bufferSize: 4096, format: inFormat) { [weak self] buffer, _ in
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
            if let err { print("[audio] convert error \(err)"); return }
            if out.frameLength > 0 {
                try? self?.file?.write(from: out)
                onBuffer(out)
            }
        }
        engine.prepare()
        try engine.start()
    }

    private func observe() {
        let nc = NotificationCenter.default
        // Mic connected or removed: the engine stops itself, so rebuild for the new mic.
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.restart()
        })
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.onSourceChange?(MicSource.current())
        })
        // A phone call or Siri pauses recording; resume when it ends.
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            try? AVAudioSession.sharedInstance().setActive(true)
            self?.restart()
        })
    }

    private func restart() {
        guard running else { return }
        engine.stop()
        do {
            try configureAndStart()
        } catch {
            print("[audio] restart failed: \(error)")
        }
        onSourceChange?(MicSource.current())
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
    var mic: MicSource?

    private let capture = AudioCapture()
    private var analyzer: SpeechAnalyzer?
    private var inputBuilder: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var languageID = "en-IN"
    let meetingID = UUID()

    static func audioURL(for id: UUID) -> URL {
        let dir = URL.documentsDirectory.appending(path: "audio")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "\(id.uuidString).caf")
    }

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
                        if result.isFinal { print("[speech] final: \(text)") }
                        await MainActor.run { self?.handle(text: text, isFinal: result.isFinal) }
                    }
                } catch {
                    await MainActor.run { self?.phase = .failed(error.localizedDescription) }
                }
            }

            try await analyzer.start(inputSequence: stream)
            capture.onSourceChange = { [weak self] source in Task { @MainActor in self?.mic = source } }
            mic = try capture.start(
                target: format,
                recordTo: Self.audioURL(for: meetingID),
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
            id: meetingID,
            title: "Meeting \(start.formatted(date: .abbreviated, time: .shortened))",
            date: start,
            duration: Date.now.timeIntervalSince(start),
            languageID: languageID,
            speakers: speakers.filter { used.contains($0.id) },
            segments: segments
        )
    }
}
