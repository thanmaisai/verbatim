import SwiftUI

struct MeetingDetailView: View {
    let meetingID: UUID

    @Environment(MeetingStore.self) private var store
    @State private var tab = Tab.summary
    @State private var generating: String?
    @State private var editingSpeakers = false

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
                        Tag(owner, systemImage: "person.fill").foregroundStyle(.blue)
                    } else {
                        Tag("Open", systemImage: "person.crop.circle.badge.questionmark").foregroundStyle(.orange)
                    }
                    if let due = a.due {
                        Tag(due, systemImage: "calendar").foregroundStyle(.red)
                    }
                }
                .font(.caption.weight(.medium))
                if let source = m.segments.first(where: { $0.id == a.sourceID }) {
                    DisclosureGroup("Source · \(m.speaker(source.speakerID).name) · \(source.time.clock)") {
                        Text(source.text).font(.subheadline).foregroundStyle(.secondary)
                    }.font(.caption)
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: Transcript

    @ViewBuilder private func transcript(_ m: Meeting) -> some View {
        Section {
            ForEach(m.segments) { s in
                TranscriptRow(speaker: m.speaker(s.speakerID), text: s.text, time: s.time)
                    .listRowSeparator(.hidden)
            }
        }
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
        Task {
            generating = "Writing notes…"
            var m = m
            do {
                let r = try await NotesEngine.generate(for: m) { generating = $0 }
                m.title = r.title
                m.notes = r.notes
                m.notesError = nil
            } catch {
                m.notesError = error.localizedDescription
            }
            store.upsert(m)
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
