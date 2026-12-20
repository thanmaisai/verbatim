import SwiftUI

struct MeetingListView: View {
    @Environment(MeetingStore.self) private var store
    @State private var path: [UUID] = []
    @State private var recording = false

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if store.meetings.isEmpty {
                    List {
                        ModelStatusSection()
                        Section {
                    ContentUnavailableView {
                        Label("No meetings yet", systemImage: "waveform")
                    } description: {
                        Text("Tap record when a meeting starts. Speak English, Hindi or Hinglish. Transcript, summary and actions are made on this phone, with no network.")
                    }
                        }
                        .listRowBackground(Color.clear)
                    }
                } else {
                    List {
                        ModelStatusSection()
                        ForEach(store.meetings) { m in
                            NavigationLink(value: m.id) { MeetingRow(meeting: m) }
                        }
                        .onDelete { idx in store.delete(idx.map { store.meetings[$0].id }) }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Meetings")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { OfflineBadge() }
                    .sharedBackgroundVisibility(.hidden)
            }
            .navigationDestination(for: UUID.self) { id in MeetingDetailView(meetingID: id) }
            .safeAreaInset(edge: .bottom) { recordButton }
            #if DEBUG
            .task {
                // Debug replay test: wait for the models, then record the replay file.
                guard LiveSession.replayName != nil, store.meetings.allSatisfy({ !$0.title.isEmpty && Date.now.timeIntervalSince($0.date) > 600 }) else { return }
                while !WhisperModel.shared.isReady || !Diarizer.shared.isReady { try? await Task.sleep(for: .milliseconds(300)) }
                recording = true
            }
            #endif
            .fullScreenCover(isPresented: $recording) {
                RecordView { id in
                    path = [id]
                }
            }
        }
    }

    private var recordButton: some View {
        Button {
            recording = true
        } label: {
            ZStack {
                Circle().fill(.red).frame(width: 64, height: 64)
                Image(systemName: "mic.fill").font(.title2.weight(.semibold)).foregroundStyle(.white)
            }
            .padding(8)
        }
        .glassEffect(.regular.interactive(), in: .circle)
        .disabled(!WhisperModel.shared.isReady || !Diarizer.shared.isReady)
        .opacity(WhisperModel.shared.isReady && Diarizer.shared.isReady ? 1 : 0.4)
        .accessibilityLabel("Record a meeting")
        .padding(.bottom, 4)
    }
}

private struct ModelStatusSection: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var notesIssue = NotesEngine.availabilityMessage
    @State private var installing = false

    var body: some View {
        let speech = WhisperModel.shared
        let speakers = Diarizer.shared
        let ready = speech.isReady && speakers.isReady
        Section {
            if ready && notesIssue == nil {
                Label("Ready offline", systemImage: "checkmark.shield.fill")
                    .font(.headline).foregroundStyle(.green)
                Text("English, Hindi and Hinglish · Speaker labels · Notes and actions")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    switch speech.state {
                    case .missing: Label("Speech model needed", systemImage: "arrow.down.circle")
                    case .downloading(let fraction):
                        Text("Getting Whisper · \(Int(100 * fraction))%")
                        ProgressView(value: fraction)
                    case .loading, .idle: HStack { ProgressView(); Text("Loading speech recognition…") }
                    case .ready: Label("Speech recognition", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .failed(let why): Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    switch speakers.state {
                    case .ready: Label("Speaker labels", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .missing: Label("Speaker model needed", systemImage: "arrow.down.circle")
                    case .idle, .preparing: HStack { ProgressView(); Text("Preparing speaker labels…") }
                    case .failed(let why): Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    if let issue = notesIssue {
                        Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        Button("Check notes again") { notesIssue = NotesEngine.availabilityMessage }
                            .buttonStyle(.borderless)
                    } else {
                        Label("Notes and actions", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    if !ready && !installing && !speech.busy && speakers.state != .preparing && speakers.state != .idle {
                        Text("Use Wi-Fi once to install Whisper (626 MB) and speaker recognition before going offline.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Install or repair models", systemImage: "arrow.down.circle") {
                            installing = true
                            Task {
                                await LenskartApp.prepare(install: true)
                                installing = false
                            }
                        }.buttonStyle(.borderedProminent)
                    }
                }.font(.subheadline).padding(.vertical, 4)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { notesIssue = NotesEngine.availabilityMessage }
        }
        .task {
            while notesIssue != nil && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                notesIssue = NotesEngine.availabilityMessage
            }
        }
    }
}

private struct MeetingRow: View {
    let meeting: Meeting

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(meeting.title).font(.headline).lineLimit(1)
            HStack(spacing: 6) {
                Text(meeting.date, format: .dateTime.day().month().hour().minute())
                Text("·")
                Text(meeting.duration.clock).monospacedDigit()
                Text("·")
                Tag("\(meeting.speakers.count)", systemImage: "person.2.fill")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let summary = meeting.notes?.summary {
                Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            if let actions = meeting.notes?.actions, !actions.isEmpty {
                Tag("\(actions.count) action\(actions.count == 1 ? "" : "s")", systemImage: "checklist")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.tint)
            }
        }
        .padding(.vertical, 4)
    }
}
