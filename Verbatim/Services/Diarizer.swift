import AVFoundation
import Foundation
import Observation
import SpeakerKit

/// On-device speaker separation (SpeakerKit, pyannote in CoreML).
/// Downloaded once with the Whisper model, then runs offline after each meeting.
@MainActor @Observable
final class Diarizer {
    static let shared = Diarizer()

    enum State: Equatable { case idle, missing, preparing, ready, failed(String) }
    var state: State = .idle
    private var kit: SpeakerKit?
    private static let folderKey = "speakerModelFolder"  // relative to Documents

    var isReady: Bool { state == .ready }

    func prepare(install: Bool = false) async {
        guard !isReady, state != .preparing else { return }
        let repair = install && state != .missing
        state = .preparing
        do {
            let docs = URL.documentsDirectory
            let config: PyannoteConfig
            if !repair, let rel = UserDefaults.standard.string(forKey: Self.folderKey),
               FileManager.default.fileExists(atPath: docs.appending(path: rel).path) {
                config = PyannoteConfig(modelFolder: docs.appending(path: rel).path, download: false, load: true, verbose: false)
            } else {
                guard install else { state = .missing; return }
                config = PyannoteConfig(downloadBase: docs.appending(path: "speaker").path, download: true, load: true, verbose: false)
            }
            let kit = try await SpeakerKit(config)
            if let path = (kit.diarizer as? SpeakerKitDiarizer)?.modelPath?.path, path.hasPrefix(docs.path) {
                let rel = String(path.dropFirst(docs.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                UserDefaults.standard.set(rel, forKey: Self.folderKey)
            }
            self.kit = kit
            state = .ready
            print("[speaker] ready")
        } catch {
            state = .failed(error.localizedDescription)
            print("[speaker] prepare failed: \(error)")
        }
    }

    typealias Turn = VoiceTurn

    /// Who spoke when, in the recording at `url`. Empty if the model is not ready or it fails.
    func turns(audioAt url: URL) async -> [Turn] {
        let audio = await Task.detached(priority: .userInitiated) { Self.load(url) }.value
        guard let samples = audio else { return [] }
        return await turns(samples: samples)
    }

    func turns(samples: [Float]) async -> [Turn] {
        guard let kit, samples.count > Int(SampleBuffer.rate) else { return [] }
        let began = Date.now
        do {
            let result = try await kit.diarize(audioArray: samples)
            let turns = result.segments.compactMap { seg -> Turn? in
                guard let id = seg.speaker.speakerId else { return nil }
                return Turn(speaker: id, start: Double(seg.startTime), end: Double(seg.endTime))
            }
            print("[speaker] \(result.speakerCount) speakers, \(turns.count) turns in \(String(format: "%.1f", Date.now.timeIntervalSince(began)))s")
            return turns
        } catch {
            print("[speaker] diarize failed: \(error)")
            return []
        }
    }

    /// SpeakerKit needs one continuous timeline for clustering. Reuse a four-second
    /// decode buffer instead of also allocating a second meeting-sized PCM buffer.
    nonisolated static func load(_ url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              file.length > 0, file.processingFormat.sampleRate == SampleBuffer.rate,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 64_000),
              let data = buffer.floatChannelData?[0] else { return nil }
        var samples = [Float]()
        samples.reserveCapacity(Int(file.length))
        while file.framePosition < file.length {
            guard (try? file.read(into: buffer, frameCount: buffer.frameCapacity)) != nil,
                  buffer.frameLength > 0 else { return nil }
            samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
        }
        return samples
    }
}
