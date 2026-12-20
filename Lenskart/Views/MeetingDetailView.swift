import SwiftUI
import AVFoundation

struct MeetingDetailView: View {
    let meetingID: UUID

    @Environment(MeetingStore.self) private var store
    @State private var tab = Tab.summary
    @State private var generating: String?
    @State private var editingSpeakers = false
    @State private var player: AVAudioPlayer?
    @State private var playing: UUID?
    @State private var playingRange: Range<TimeInterval> = 0..<1
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @State private var playbackError = false
    @State private var audioAvailable = false
    @State private var editingLine: Segment?

    enum Tab: String, CaseIterable { case summary = "Summary", actions = "Actions", transcript = "Transcript" }

    var body: some View {
        if let meeting = store.meeting(meetingID) {
            List {
                Section {
                    Picker("View", selection: $tab) {
                        ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                } header: {
                    Text("\(meeting.date.formatted(date: .abbreviated, time: .shortened)) · \(meeting.duration.clock) · \(meeting.wordCount) words")
                        .textCase(nil)
                }

                if let warning = meeting.recordingWarning {
                    Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                switch tab {
                case .summary: summary(meeting)
                case .actions: actions(meeting)
                case .transcript: transcript(meeting)
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(14)
            .navigationTitle(meeting.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Detect speaker names", systemImage: "person.text.rectangle") {
                            var updated = meeting
                            updated.identifySpeakers()
                            store.upsert(updated)
                            editingSpeakers = true
                        }
                        Button("Rename speakers", systemImage: "person.2") { editingSpeakers = true }
                        Button("Write notes again", systemImage: "sparkles") { regenerate(meeting) }
                    } label: { Image(systemName: "ellipsis") }
                    .disabled(generating != nil)
                }
            }
            .overlay {
                if let generating {
                    VStack(spacing: 12) { ProgressView(); Text(generating).font(.headline) }
                        .padding(24)
                        .glassEffect(.regular, in: .rect(cornerRadius: 20))
                }
            }
            .onAppear {
                audioAvailable = FileManager.default.fileExists(atPath: LiveSession.audioURL(for: meetingID).path)
            }
            .onDisappear { stopPlayback() }
            .onChange(of: scenePhase) { if scenePhase != .active { stopPlayback() } }
            .onChange(of: tab) { stopPlayback() }
            .alert("This audio clip is unavailable.", isPresented: $playbackError) {
                Button("OK", role: .cancel) {}
            }
            .sheet(item: $editingLine) { line in
                LineEditor(line: line) { corrected in
                    guard var updated = store.meeting(meetingID),
                          let index = updated.segments.firstIndex(where: { $0.id == corrected.id }) else { return }
                    updated.segments[index] = corrected
                    updated.notes = nil
                    updated.notesError = nil
                    store.upsert(updated)
                    regenerate(updated)
                }
            }
            .sheet(isPresented: $editingSpeakers) { SpeakerEditor(meetingID: meetingID) }
        } else {
            ContentUnavailableView("Meeting not found", systemImage: "questionmark")
        }
    }

    // MARK: Summary

    @ViewBuilder private func summary(_ m: Meeting) -> some View {
        if let n = m.notes {
            Section("Overview") { Text(n.summary).font(.body) }
            if !n.decisions.isEmpty {
                Section("Decisions") {
                    ForEach(n.decisions, id: \.self) { d in
                        Label { Text(d) } icon: { Image(systemName: "checkmark.seal.fill").foregroundStyle(.green) }
                    }
                }
            }
            if !n.keyPoints.isEmpty {
                Section("Key points") {
                    ForEach(n.keyPoints, id: \.self) { p in
                        Label { Text(p) } icon: { Image(systemName: "circle.fill").font(.system(size: 6)).foregroundStyle(.secondary) }
                    }
                }
            }
            if !n.droppedIdeas.isEmpty {
                Section {
                    ForEach(n.droppedIdeas, id: \.self) { d in
                        Label { Text(d).foregroundStyle(.secondary) } icon: { Image(systemName: "arrow.uturn.backward.circle").foregroundStyle(.secondary) }
                    }
                } header: { Text("Raised, then dropped") } footer: { Text("Discussed but not decided.") }
            }
            if !n.openQuestions.isEmpty {
                Section("Open questions") {
                    ForEach(n.openQuestions, id: \.self) { q in
                        Label { Text(q) } icon: { Image(systemName: "questionmark.circle").foregroundStyle(.orange) }
                    }
                }
            }
        } else {
            noNotes(m)
        }
    }

    // MARK: Actions

    @ViewBuilder private func actions(_ m: Meeting) -> some View {
        if let n = m.notes {
            let owned = n.actions.filter { !$0.isOpen }
            let open = n.actions.filter(\.isOpen)
            if n.actions.isEmpty {
                Section { Text("No action items were agreed.").foregroundStyle(.secondary) }
            }
            if !owned.isEmpty {
                Section("To do") { ForEach(owned) { actionRow($0, in: m) } }
            }
            if !open.isEmpty {
                Section {
                    ForEach(open) { actionRow($0, in: m) }
                } header: { Text("Open") } footer: { Text("Raised in the meeting, but nobody took it.") }
            }
        } else {
            noNotes(m)
        }
    }

    private func actionRow(_ a: ActionItem, in m: Meeting) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Button { toggle(a, in: m) } label: {
                Image(systemName: a.done ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(a.done ? .green : .secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(a.done ? "Mark not done" : "Mark done")
            VStack(alignment: .leading, spacing: 6) {
                Text(a.task).strikethrough(a.done).foregroundStyle(a.done ? .secondary : .primary)
                HStack(spacing: 8) {
                    if let owner = a.owner {
                        let person = m.speakers.first { $0.id == a.ownerSpeakerID }
                            ?? m.speakers.first { $0.name == owner }
                        Tag(owner, systemImage: "person.fill")
                            .foregroundStyle(person.map { accent(for: $0) } ?? .secondary)
                    } else {
                        Tag("Open", systemImage: "person.crop.circle.badge.questionmark").foregroundStyle(.orange)
                    }
                    if let due = a.due {
                        Tag(due, systemImage: "calendar").foregroundStyle(.secondary)
                    }
                }
                .font(.caption.weight(.medium))
                if let source = m.segments.first(where: { $0.id == a.sourceID }) {
                    let speaker = m.speaker(source.speakerID)
                    HStack(spacing: 8) {
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(source.text).font(.subheadline)
                                recoveryLabel(source)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 6)
                        } label: {
                            Text("Source · \(speaker.name) · \(source.time.clock)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        .tint(.secondary)
                        playbackButton(source, speaker: speaker, id: a.id)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: Transcript

    @ViewBuilder private func transcript(_ m: Meeting) -> some View {
        Section {
            ForEach(m.segments) { line in
                let speaker = m.speaker(line.speakerID)
                let active = playing == line.id
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        SpeakerAvatar(speaker: speaker, size: 32)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                Text(speaker.name).font(.headline)
                                timestamp(line)
                            }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(speaker.name).font(.headline)
                                timestamp(line)
                            }
                        }
                        Spacer(minLength: 0)
                        playbackButton(line, speaker: speaker, id: line.id)
                    }
                    Text(line.text)
                        .font(.body)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    recoveryLabel(line)
                }
                .padding(.leading, 16)
                .padding(.trailing, 12)
                .padding(.top, audioAvailable ? 8 : 14)
                .padding(.bottom, 16)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
                    shape.fill(Color(.secondarySystemGroupedBackground))
                    if active {
                        shape.fill(speaker.color.opacity(colorScheme == .dark ? 0.15 : 0.07))
                        shape.strokeBorder(speaker.color.opacity(0.35), lineWidth: 1)
                    }
                }
                .contextMenu {
                    Button("Correct transcript") {
                        stopPlayback()
                        editingLine = line
                    }
                    .disabled(generating != nil)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
                .listRowSeparator(.hidden)
            }
        }
    }

    private func timestamp(_ line: Segment) -> some View {
        Text(line.time.clock).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }

    @ViewBuilder private func recoveryLabel(_ line: Segment) -> some View {
        if line.recovered == true {
            Tag("Recovered from audio", systemImage: "waveform")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func accent(for speaker: Speaker) -> Color {
        speaker.color.mix(with: .primary, by: colorScheme == .dark ? 0.20 : 0.30)
    }

    /// Each button owns its playback state, even if several actions cite one line.
    @ViewBuilder private func playbackButton(_ line: Segment, speaker: Speaker, id: UUID) -> some View {
        if audioAvailable {
            let active = playing == id
            let tint = accent(for: speaker)
            Button {
                if active { stopPlayback() } else { play(line, id: id) }
            } label: {
                ZStack {
                    Circle().fill(speaker.color.opacity(active ? 0.21 : 0.12))
                    if active, let player {
                        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                            let duration = playingRange.upperBound - playingRange.lowerBound
                            let fraction = (player.currentTime - playingRange.lowerBound) / duration
                            Circle().trim(from: 0, to: min(1, max(0, fraction)))
                                .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                    }
                    Image(systemName: active ? "stop.fill" : "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .offset(x: active ? 0 : 1)
                        .foregroundStyle(tint)
                        .contentTransition(.symbolEffect(.replace))
                }
                .frame(width: 34, height: 34)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(generating != nil)
            .accessibilityLabel(active ? "Stop playback" : "Play \(speaker.name) at \(line.time.clock)")
        }
    }

    private func play(_ line: Segment, id: UUID) {
        stopPlayback()
        do {
            let audio = try AVAudioPlayer(contentsOf: LiveSession.audioURL(for: meetingID))
            let start = max(0, line.time - 0.25)
            let end = min(audio.duration, max(line.time + 0.5, line.endTime ?? line.time + 8) + 0.35)
            guard end > start else { playbackError = true; return }
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            player = audio
            audio.currentTime = start
            guard audio.play() else { stopPlayback(); playbackError = true; return }
            playingRange = start..<end
            playing = id
            Task { @MainActor in
                while player === audio && audio.isPlaying && audio.currentTime < end {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if player === audio { stopPlayback() }
            }
        } catch {
            stopPlayback()
            playbackError = true
        }
    }

    private func stopPlayback() {
        guard let player else { return }
        player.stop()
        self.player = nil
        playing = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Helpers

    @ViewBuilder private func noNotes(_ m: Meeting) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                if let err = m.notesError {
                    Label(err, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else {
                    Text("No notes yet.").foregroundStyle(.secondary)
                }
                Button("Write notes on this phone", systemImage: "sparkles") { regenerate(m) }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func toggle(_ a: ActionItem, in m: Meeting) {
        var m = m
        guard let i = m.notes?.actions.firstIndex(where: { $0.id == a.id }) else { return }
        m.notes?.actions[i].done.toggle()
        store.upsert(m)
    }

    private func regenerate(_ m: Meeting) {
        stopPlayback()
        generating = "Writing notes…"
        Task {
            var m = m
            do {
                let r = try await NotesEngine.generate(for: m) { generating = $0 }
                m.title = r.title
                m.notes = r.notes
                m.notesError = nil
            } catch {
                m.notesError = error.localizedDescription
            }
            if store.meeting(m.id)?.segments == m.segments { store.upsert(m) }
            generating = nil
        }
    }
}

private struct SpeakerEditor: View {
    let meetingID: UUID
    @Environment(MeetingStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var names: [Int: String] = [:]

    var body: some View {
        NavigationStack {
            Form {
                if let m = store.meeting(meetingID) {
                    ForEach(m.speakers) { s in
                        HStack {
                            SpeakerAvatar(speaker: s)
                            VStack(alignment: .leading, spacing: 4) {
                                TextField("Name", text: Binding(get: { names[s.id] ?? s.name }, set: { names[s.id] = $0 }))
                                if let line = m.segments.first(where: { $0.speakerID == s.id }) {
                                    Text(line.text).lineLimit(2).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Speakers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if var m = store.meeting(meetingID) {
                            m.renameSpeakers(names)
                            store.upsert(m)
                        }
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct LineEditor: View {
    @State var line: Segment
    var save: (Segment) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What was said", text: $line.text, axis: .vertical).lineLimit(3...12)
                } footer: {
                    Text("Saving replaces the notes and action list, including checkmarks. The audio stays unchanged.")
                }
            }
            .navigationTitle("Correct transcript")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save & rewrite") {
                        line.text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        line.recovered = false
                        save(line)
                        dismiss()
                    }.disabled(line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
