import AVFoundation

/// The 16 kHz timeline stays continuous across mic changes. Each optional source
/// file starts at its corresponding frame on that timeline, even if rates change.
final class Recording: @unchecked Sendable {
    static let sourceKey = "keepSourceAudio"
    static func sources(for url: URL) -> URL { url.deletingPathExtension().appendingPathExtension("source") }

    private let lock = NSLock()
    private let url: URL
    private let keepSource: Bool
    private var timeline: AVAudioFile?
    private var source: AVAudioFile?
    private var problem: String?

    init(url: URL, target: AVAudioFormat, keepSource: Bool) throws {
        self.url = url
        self.keepSource = keepSource
        timeline = try Self.open(url, format: target)
    }

    private static func open(_ url: URL, format: AVAudioFormat) throws -> AVAudioFile {
        let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                   commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: url.path)
        #endif
        return file
    }

    func startRoute(_ format: AVAudioFormat) {
        lock.lock()
        defer { lock.unlock() }
        source = nil
        guard keepSource, let timeline, problem == nil,
              !format.isEqual(timeline.processingFormat) else { return }
        do {
            let dir = Self.sources(for: url)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let part = dir.appending(path: "\(timeline.framePosition).caf")
            source = try Self.open(part, format: format)
        } catch {
            problem = "Original mic audio is incomplete. The speech recording is still available."
        }
    }

    func write(input: AVAudioPCMBuffer, converted: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        do { try timeline?.write(from: converted) }
        catch {
            timeline = nil
            source = nil
            problem = "Audio saving stopped. Check available storage. Speaker labels may be incomplete."
            return
        }
        do { try source?.write(from: input) }
        catch {
            source = nil
            problem = "Original mic audio is incomplete. The speech recording is still available."
        }
    }

    func finish() -> String? {
        lock.lock()
        defer { lock.unlock() }
        timeline = nil
        source = nil
        return problem
    }

    /// Read only the requested interval. Fall back to the continuous recording
    /// for old meetings, low storage, or a clip spanning two microphone routes.
    static func clip(_ url: URL, range: Range<Double>) -> [Float]? {
        guard range.lowerBound >= 0, range.upperBound.isFinite,
              range.upperBound < 1e9, range.countSeconds > 0, range.countSeconds <= 15 else { return nil }
        let rate = 16_000.0
        let dir = sources(for: url)
        if let parts = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil),
           let start = parts.compactMap({ Int($0.deletingPathExtension().lastPathComponent) })
              .filter({ Double($0) / rate <= range.lowerBound }).max(),
           let samples = read(dir.appending(path: "\(start).caf"), from: range.lowerBound - Double(start) / rate,
                              seconds: range.countSeconds, requireFull: true) {
            return samples
        }
        return read(url, from: range.lowerBound, seconds: range.countSeconds, requireFull: false)
    }

    private static func read(_ url: URL, from: Double, seconds: Double, requireFull: Bool) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        else { return nil }
        let format = file.processingFormat
        let first = AVAudioFramePosition((from * format.sampleRate).rounded())
        let count = AVAudioFramePosition((seconds * format.sampleRate).rounded())
        guard first < file.length, count > 0, !requireFull || first + count <= file.length,
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(min(count, file.length - first))),
              let target = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else { return nil }
        file.framePosition = first
        // After a seek AVAudioFile can return a partial buffer before EOF.
        guard (try? file.read(into: input, frameCount: input.frameCapacity)) != nil,
              let destination = input.floatChannelData else { return nil }
        if input.frameLength < input.frameCapacity {
            guard let extra = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: input.frameCapacity - input.frameLength),
                  let data = extra.floatChannelData else { return nil }
            while input.frameLength < input.frameCapacity {
                guard (try? file.read(into: extra, frameCount: input.frameCapacity - input.frameLength)) != nil,
                      extra.frameLength > 0 else { return nil }
                for channel in 0..<Int(format.channelCount) {
                    destination[channel].advanced(by: Int(input.frameLength))
                        .update(from: data[channel], count: Int(extra.frameLength))
                }
                input.frameLength += extra.frameLength
            }
        }
        let output: AVAudioPCMBuffer
        if format.isEqual(target) {
            output = input
        } else {
            guard let converter = AVAudioConverter(from: format, to: target),
                  let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount((seconds * 16_000).rounded()))
            else { return nil }
            var fed = false
            var error: NSError?
            converter.convert(to: converted, error: &error) { _, status in
                if fed { status.pointee = .endOfStream; return nil }
                fed = true
                status.pointee = .haveData
                return input
            }
            guard error == nil else { return nil }
            output = converted
        }
        guard output.frameLength > 0, let data = output.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: data, count: Int(output.frameLength)))
    }
}

private extension Range where Bound == Double {
    var countSeconds: Double { upperBound - lowerBound }
}
