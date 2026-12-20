import SwiftUI

struct MeetingListView: View {
    @Environment(MeetingStore.self) private var store
    @State private var path: [UUID] = []
    @State private var recording = false
    @AppStorage("languageID") private var languageID = "en-IN"

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if store.meetings.isEmpty {
                    ContentUnavailableView {
                        Label("No meetings yet", systemImage: "waveform")
                    } description: {
                        Text("Tap record when a meeting starts. Transcript, summary and actions are made on this phone, with no network.")
                    }
                } else {
                    List {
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
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Language", selection: $languageID) {
                            ForEach(LanguageOption.all) { Text($0.label).tag($0.id) }
                        }
                    } label: {
                        Label("Language", systemImage: "globe")
                    }
                }
            }
            .navigationDestination(for: UUID.self) { id in MeetingDetailView(meetingID: id) }
            .safeAreaInset(edge: .bottom) { recordButton }
            .fullScreenCover(isPresented: $recording) {
                RecordView(languageID: languageID) { id in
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
        .accessibilityLabel("Record a meeting")
        .padding(.bottom, 4)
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
