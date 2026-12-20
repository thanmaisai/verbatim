import Foundation
import Network
import Observation

extension URL {
    func excludeFromBackup() {
        var url = self
        var metadata = URLResourceValues()
        metadata.isExcludedFromBackup = true
        try? url.setResourceValues(metadata)
    }
}

/// Meetings saved as one JSON file in the app's Documents folder. Nothing leaves the phone.
@MainActor @Observable
final class MeetingStore {
    var meetings: [Meeting] = []
    private let url = URL.documentsDirectory.appending(path: "meetings.json")

    init() {
        load()
        url.excludeFromBackup()
        URL.documentsDirectory.appending(path: "audio").excludeFromBackup()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-seed"), meetings.isEmpty {
            meetings = [SampleData.meeting]
        }
        #endif
    }

    func meeting(_ id: UUID) -> Meeting? { meetings.first { $0.id == id } }

    func upsert(_ m: Meeting) {
        if let i = meetings.firstIndex(where: { $0.id == m.id }) { meetings[i] = m } else { meetings.insert(m, at: 0) }
        save()
    }

    func delete(_ ids: [UUID]) {
        for id in ids {
            try? FileManager.default.removeItem(at: LiveSession.audioURL(for: id))
        }
        meetings.removeAll { ids.contains($0.id) }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: url) else { return }
        meetings = (try? JSONDecoder().decode([Meeting].self, from: data)) ?? []
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(meetings) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
        url.excludeFromBackup()
    }
}

/// Shows whether any network path exists. In airplane mode it reports offline.
@MainActor @Observable
final class NetworkMonitor {
    var isOffline = true
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let offline = path.status != .satisfied
            Task { @MainActor in self?.isOffline = offline }
        }
        monitor.start(queue: DispatchQueue(label: "net.monitor"))
    }
}
