import AVFoundation
import Observation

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
    private var recording: Recording?
    private(set) var fileWarning: String?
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
            let keepSource = UserDefaults.standard.object(forKey: Recording.sourceKey) as? Bool ?? true
            recording = try Recording(url: url, target: target, keepSource: keepSource)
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
        fileWarning = recording?.finish()
        recording = nil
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

        recording?.startRoute(inFormat)
        input.installTap(onBus: 0, bufferSize: 4096, format: inFormat) { [recording] buffer, _ in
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
                recording?.write(input: buffer, converted: out)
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

/// A single recording. All models are resolved before the microphone opens.
@MainActor @Observable
final class LiveSession {
    enum Phase: Equatable { case idle, preparing(String), recording, finishing, failed(String) }

    var phase: Phase = .idle
    /// Locked-in transcript lines.
    var segments: [Segment] = []
    /// Words still being heard; they may change until locked in.
    var volatileText = ""
    var levels: [Float] = Array(repeating: 0, count: 48)
    var startDate: Date?
    /// One meeting-wide identity per voice.
    var speakers: [Speaker] = [Speaker(id: 0, name: "Speaker 1")]
    var mic: MicSource?
    var warning: String?
    /// Language Whisper heard last ("en", "hi").
    var heardLanguage: String?

    private let capture = AudioCapture()
    private let sampleBuffer = SampleBuffer()
    /// Locked-in Whisper pieces with meeting times, kept for speaker separation at the end.
    private var pieces: [WhisperModel.Piece] = []
    private var voiceTimeline = VoiceTimeline()
    private var voiceWindow = VoiceWindow()
    private var voiceNames = [Int: String]()
    private var voiceTask: Task<Void, Never>?
    private var lastVoiceEnd = 0.0
    private var lastPreviewEnd = 0.0
    private var previewID = 0
    private var whisperLoop: Task<Void, Never>?

    let meetingID = UUID()

    static func audioURL(for id: UUID) -> URL {
        let dir = URL.documentsDirectory.appending(path: "audio")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dir.excludeFromBackup()
        return dir.appending(path: "\(id.uuidString).caf")
    }

    static func removeAudio(for id: UUID) {
        let url = audioURL(for: id)
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: Recording.sources(for: url))
    }

    // MARK: Start

    func start() async {
        phase = .preparing("Getting the microphone…")
        guard await AVAudioApplication.requestRecordPermission() else {
            phase = .failed("Microphone access is off. Turn it on in Settings.")
            return
        }
        guard WhisperModel.shared.isReady, Diarizer.shared.isReady else {
            phase = .failed("Finish offline setup before recording.")
            return
        }
        do {
            try startWhisper()
            startDate = .now
            phase = .recording
            whisperLoop = Task { [weak self] in
                while let self, self.phase == .recording {
                    await self.whisperTick()
                    if self.phase == .recording { try? await Task.sleep(for: .milliseconds(150)) }
                }
            }
        } catch {
            capture.stop()
            Self.removeAudio(for: meetingID)
            phase = .failed(error.localizedDescription)
        }
    }

    private func startCapture(format: AVAudioFormat, onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        capture.onSourceChange = { [weak self] source in Task { @MainActor in self?.mic = source } }
        mic = try capture.start(
            target: format,
            recordTo: Self.audioURL(for: meetingID),
            onLevel: { [weak self] level in Task { @MainActor in self?.push(level: level) } },
            onBuffer: onBuffer
        )
    }

    // MARK: Whisper (main path)

    #if DEBUG
    /// Debug only: `-replay <file in Documents>` plays a recording through the pipeline
    /// in real time instead of the mic, to test the whole flow on the phone.
    static var replayName: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-replay"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    var replayFinished = false

    private func startReplay(_ name: String) throws {
        let src = URL.documentsDirectory.appending(path: name)
        guard let samples = Diarizer.load(src) else {
            throw NSError(domain: "Replay", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot read \(name)."])
        }
        try? FileManager.default.removeItem(at: Self.audioURL(for: meetingID))
        try FileManager.default.copyItem(at: src, to: Self.audioURL(for: meetingID))
        mic = MicSource(name: "Replay \(name)", kind: .other, sampleRate: SampleBuffer.rate)
        let step = Int(SampleBuffer.rate / 10)
        Task { [weak self, sampleBuffer] in
            var i = 0
            while i < samples.count {
                sampleBuffer.append(Array(samples[i ..< min(i + step, samples.count)]))
                i += step
                try? await Task.sleep(for: .milliseconds(100))
            }
            self?.replayFinished = true
        }
    }
    #endif

    private func startWhisper() throws {
        #if DEBUG
        if let name = Self.replayName {
            try startReplay(name)
            return
        }
        #endif
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: SampleBuffer.rate, channels: 1, interleaved: false) else {
            throw NSError(domain: "Audio", code: 3, userInfo: [NSLocalizedDescriptionKey: "Cannot make a 16 kHz format."])
        }
        try startCapture(format: format) { [sampleBuffer] buffer in
            sampleBuffer.append(Self.floats(buffer))
        }
    }

    private func whisperTick() async {
        let (samples, start) = sampleBuffer.snapshot()
        let duration = Double(samples.count) / SampleBuffer.rate
        guard duration >= 1.15, start + duration - lastPreviewEnd >= 0.85 else { return }
        if duration >= 5, let cut = SampleBuffer.cutPoint(samples, minSeconds: 4, force: duration >= 12) {
            await lockIn(Array(samples.prefix(Int(cut * SampleBuffer.rate))), start: start)
            sampleBuffer.consume(seconds: cut)
            volatileText = ""
            return
        }
        guard let audio = SampleBuffer.speech(samples) else {
            // Keep a little context for a word beginning at the end of this window.
            if duration > 2 { sampleBuffer.consume(seconds: duration - 0.35) }
            return
        }
        lastPreviewEnd = start + duration
        let id = previewID
        defer { previewID += 1 }
        do {
            let result = try await WhisperModel.shared.transcribe(audio, preview: true) { [weak self] text in
                Task { @MainActor in
                    guard let self, self.previewID == id, self.phase == .recording else { return }
                    self.volatileText = text
                }
            }
            let text = result.pieces.map(\.text).joined(separator: " ")
            if !text.isEmpty { volatileText = text }
            heardLanguage = result.language
        } catch {
            warning = "Live preview paused. Retrying with the full phrase."
        }
    }

    private func lockIn(_ samples: [Float], start: Double) async {
        guard let audio = SampleBuffer.speech(samples) else { return }
        do {
            let result = try await WhisperModel.shared.transcribe(audio, preview: false)
            heardLanguage = result.language
            let committed = result.pieces.map {
                WhisperModel.Piece(start: start + $0.start, end: start + $0.end, text: $0.text)
            }
            pieces += committed
            var pending = Self.lines(from: committed, turns: [])
            for i in pending.indices { pending[i].speakerID = -1 }
            segments += pending
            if phase == .recording { refreshVoices(samples, start: start) }
            if warning?.hasPrefix("Live preview") == true { warning = nil }
        } catch {
            warning = "Part of the recording could not be transcribed at \(start.clock)."
        }
    }

    /// Run independently from Whisper so previews don't wait on clustering.
    private func refreshVoices(_ samples: [Float], start: Double) {
        voiceWindow.append(samples, at: start)
        let end = start + Double(samples.count) / SampleBuffer.rate
        guard voiceTask == nil, end - lastVoiceEnd >= 10, !pieces.isEmpty else { return }
        lastVoiceEnd = end
        let window = voiceWindow
        let count = pieces.count
        voiceTask = Task { [weak self] in
            let input = window.input()
            let turns = await Diarizer.shared.turns(samples: input.samples)
            guard let self else { return }
            defer { self.voiceTask = nil }
            guard self.phase == .recording, !turns.isEmpty else { return }
            let aligned = turns.map {
                VoiceTurn(speaker: $0.speaker, start: $0.start + input.offset, end: $0.end + input.offset)
            }
            self.voiceTimeline.update(aligned, from: window.start, references: input.references)
            guard !self.voiceTimeline.turns.isEmpty else { return }
            self.voiceWindow.remember(self.voiceTimeline.turns)
            self.label(Array(self.pieces.prefix(count)))
            var pending = Self.lines(from: Array(self.pieces.dropFirst(count)), turns: [])
            for i in pending.indices { pending[i].speakerID = -1 }
            self.segments += pending
        }
    }

    private func label(_ words: [WhisperModel.Piece]) {
        segments = Self.lines(from: words, turns: voiceTimeline.turns)
        let ids = Set(segments.map(\.speakerID))
        if ids.count > 1 {
            voiceNames = SpeakerNames.infer(segments, known: voiceNames)
        }
        speakers = ids.sorted().map { Speaker(id: $0, name: voiceNames[$0] ?? "Speaker \($0 + 1)") }
    }

    /// Turns pieces into readable transcript lines. Each piece goes to the speaker who
    /// talks most during it; neighbouring pieces from one speaker are joined.
    static func lines(from pieces: [WhisperModel.Piece], turns: [Diarizer.Turn]) -> [Segment] {
        var out: [Segment] = []
        var lastEnd = 0.0
        var first = 0
        for p in pieces {
            var who = 0
            if !turns.isEmpty {
                var talk: [Int: Double] = [:]
                while first + 1 < turns.count && turns[first + 1].end <= p.start { first += 1 }
                for t in turns[first...] {
                    if t.start > p.end { break }
                    let overlap = min(p.end, t.end) - max(p.start, t.start)
                    if overlap > 0 { talk[t.speaker, default: 0] += overlap }
                }
                // No overlap (timing drift): take the nearest turn.
                let middle = (p.start + p.end) / 2
                let nearby = turns[first...min(first + 1, turns.count - 1)]
                func distance(_ t: Diarizer.Turn) -> Double { max(0, t.start - middle, middle - t.end) }
                who = talk.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }?.key
                    ?? nearby.min { distance($0) < distance($1) }?.speaker ?? 0
            }
            if let last = out.last, last.speakerID == who, (last.recovered == true) == p.recovered, p.start - lastEnd < 3, last.text.count < 400 {
                let space = p.text.first?.isPunctuation == true ? "" : " "
                out[out.count - 1].text += space + p.text
                out[out.count - 1].endTime = p.end
            } else {
                out.append(Segment(speakerID: who, text: p.text, time: p.start, endTime: p.end, recovered: p.recovered))
            }
            lastEnd = p.end
        }
        return out
    }

    /// 16 kHz samples as Float, whatever sample type the format uses.
    nonisolated private static func floats(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let n = Int(buffer.frameLength)
        if let f = buffer.floatChannelData?[0] { return Array(UnsafeBufferPointer(start: f, count: n)) }
        if let i = buffer.int16ChannelData?[0] {
            return UnsafeBufferPointer(start: i, count: n).map { Float($0) / 32768 }
        }
        return []
    }

    // MARK: Stop

    private func push(level: Float) {
        levels.removeFirst()
        levels.append(min(1, level * 12))
    }

    /// Stops the mic, transcribes the last words, separates speakers, and returns the
    /// meeting (no notes yet). Always returns what was recorded, however short.
    func stop() async -> Meeting {
        phase = .finishing
        capture.stop()
        let start = startDate ?? .now
        let duration = Date.now.timeIntervalSince(start)
        await voiceTask?.value
        async let speakerTurns = Diarizer.shared.turns(audioAt: Self.audioURL(for: meetingID))
        await whisperLoop?.value
        whisperLoop = nil
        // Lock in everything left, in chunks Whisper can take, cut at pauses.
        while true {
            let (samples, chunkStart) = sampleBuffer.snapshot()
            let seconds = Double(samples.count) / SampleBuffer.rate
            guard seconds > 0.3 else { break }
            let cut = seconds < 20 ? seconds : (SampleBuffer.cutPoint(samples, minSeconds: 12, force: true) ?? seconds)
            await lockIn(Array(samples.prefix(Int(cut * SampleBuffer.rate))), start: chunkStart)
            sampleBuffer.consume(seconds: cut)
        }
        volatileText = ""
        // Speaker separation on the saved recording.
        let turns = await speakerTurns
        if !turns.isEmpty {
            voiceTimeline.update(turns, from: 0)
            pieces = await AudioReview.recover(url: Self.audioURL(for: meetingID), turns: turns, words: pieces)
            label(pieces)
        } else if !pieces.isEmpty {
            warning = "Could not separate voices. Speaker labels are unavailable."
            speakers = [Speaker(id: 0, name: "Unknown")]
            segments = Self.lines(from: pieces, turns: [])
        }
        if speakers.isEmpty { speakers = [Speaker(id: 0, name: "Unknown")] }
        print("[live] \(String(format: "%.0f", duration))s, \(segments.count) lines, \(speakers.count) speakers")
        if let issue = capture.fileWarning { warning = [issue, warning].compactMap { $0 }.joined(separator: " ") }
        let used = Set(segments.map(\.speakerID))
        return Meeting(
            id: meetingID,
            title: "Meeting \(start.formatted(date: .abbreviated, time: .shortened))",
            date: start,
            duration: duration,
            languageID: "auto",
            speakers: speakers.filter { used.contains($0.id) }.isEmpty ? [speakers[0]] : speakers.filter { used.contains($0.id) },
            segments: segments,
            recordingWarning: warning
        )
    }
}
