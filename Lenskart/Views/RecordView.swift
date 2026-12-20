import SwiftUI

struct RecordView: View {
    let onFinish: (UUID) -> Void

    @Environment(MeetingStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var live = LiveSession()
    @State private var processing: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                transcript
                if case .failed = live.phase {
                    Button("Back to meetings") { dismiss() }.buttonStyle(.borderedProminent).padding()
                } else {
                    controls
                }
            }
            .background(Color(.systemGroupedBackground))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { OfflineBadge() }
                ToolbarItem(placement: .topBarTrailing) {
                    LanguageChip(code: live.heardLanguage)
                }
            }
            .overlay { if let processing { ProcessingOverlay(message: processing) } }
        }
        .task { await live.start() }
        #if DEBUG
        .onChange(of: live.replayFinished) { _, done in if done { stop() } }
        #endif
        .interactiveDismissDisabled()
    }

    // MARK: Parts

    private var header: some View {
        VStack(spacing: 4) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text((live.startDate.map { Date.now.timeIntervalSince($0) } ?? 0).clock)
                    .font(.system(size: 44, weight: .light, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            statusLine
            if let mic = live.mic { MicBadge(mic: mic) }
            if let warning = live.warning { Text(warning).font(.caption).foregroundStyle(.orange) }
        }
        .padding(.vertical, 12)
    }

    @ViewBuilder private var statusLine: some View {
        switch live.phase {
        case .recording:
            Label("Listening on this phone", systemImage: "circle.fill")
                .font(.footnote).foregroundStyle(.red)
                .symbolEffect(.pulse)
        case .preparing(let msg):
            Label(msg, systemImage: "hourglass").font(.footnote).foregroundStyle(.secondary)
        case .finishing:
            Text("Finishing…").font(.footnote).foregroundStyle(.secondary)
        case .failed(let msg):
            Label(msg, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center).padding(.horizontal)
        case .idle:
            EmptyView()
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if live.segments.isEmpty && live.volatileText.isEmpty {
                        Text("Words appear here as people talk.")
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    }
                    ForEach(live.segments) { s in
                        TranscriptRow(speaker: speaker(s.speakerID), text: s.text, time: s.time)
                    }
                    if !live.volatileText.isEmpty {
                        TranscriptRow(speaker: speaker(-1), text: live.volatileText, time: nil, isVolatile: true)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding()
            }
            .onChange(of: live.volatileText) { withAnimation { proxy.scrollTo("bottom") } }
            .onChange(of: live.segments.count) { withAnimation { proxy.scrollTo("bottom") } }
        }
    }

    private var controls: some View {
        VStack(spacing: 14) {
            Label("Voice labels update as people speak. Say “Hey” and their name.", systemImage: "person.2.wave.2")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 20) {
                Waveform(levels: live.levels)
                Button(action: stop) {
                    RoundedRectangle(cornerRadius: 6).fill(.red).frame(width: 26, height: 26)
                        .frame(width: 64, height: 64)
                        .background(Circle().stroke(.red.opacity(0.3), lineWidth: 4))
                }
                .accessibilityLabel("Stop and write notes")
                .disabled(processing != nil || live.phase != .recording)
            }
            .padding(.horizontal)
        }
        .padding(.vertical, 16)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .padding(.horizontal, 8)
    }

    private func speaker(_ id: Int) -> Speaker {
        live.speakers.first { $0.id == id } ?? Speaker(id: 0, name: "Live transcript")
    }

    // MARK: Stop

    private func stop() {
        guard processing == nil, live.phase == .recording else { return }
        processing = "Finishing transcript and identifying speakers…"
        Task {
            var meeting = await live.stop()
            store.upsert(meeting)
            // Keep every recording. With no words there is nothing to summarise, so say so.
            guard !meeting.segments.isEmpty else {
                meeting.notesError = "No speech was heard in this recording."
                store.upsert(meeting)
                dismiss()
                onFinish(meeting.id)
                return
            }
            do {
                let started = Date.now
                let result = try await NotesEngine.generate(for: meeting) { processing = $0 }
                meeting.title = result.title
                meeting.notes = result.notes
                print("Notes ready in \(Date.now.timeIntervalSince(started))s")
            } catch {
                meeting.notesError = error.localizedDescription
            }
            store.upsert(meeting)
            dismiss()
            onFinish(meeting.id)
        }
    }
}

/// Language heard last. Detected automatically, so speakers can switch mid-meeting.
private struct LanguageChip: View {
    let code: String?

    var body: some View {
        Tag(label, systemImage: "character.bubble")
            .font(.caption)
            .foregroundStyle(.secondary)
            .animation(.default, value: code)
    }

    private var label: String {
        switch code {
        case "hi": "Auto · हिन्दी"
        case "en": "Auto · English"
        default: "Auto language"
        }
    }
}

/// Which mic is recording, so a Bluetooth call mic never goes unnoticed.
private struct MicBadge: View {
    let mic: MicSource

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: mic.icon)
                Text(mic.name).fontWeight(.medium)
                if mic.isBluetooth { Text("Bluetooth").foregroundStyle(.secondary) }
                if !mic.rateText.isEmpty { Text("· \(mic.rateText)").foregroundStyle(.secondary).monospacedDigit() }
            }
            .font(.caption)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(.secondary.opacity(0.12), in: .capsule)
            if mic.isLowQuality {
                Text("This Bluetooth mic records at call quality, so fewer words will be right.")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
        }
        .accessibilityElement(children: .combine)
        .animation(.default, value: mic)
    }
}

private struct ProcessingOverlay: View {
    let message: String

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView().controlSize(.large)
                Text(message).font(.headline)
                Label("On this phone. Nothing is uploaded.", systemImage: "lock.fill")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(28)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
        }
    }
}
