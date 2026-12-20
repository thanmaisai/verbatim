import SwiftUI

@main
struct LenskartApp: App {
    @State private var store = MeetingStore()
    @State private var network = NetworkMonitor()

    var body: some Scene {
        WindowGroup {
            MeetingListView()
                .environment(store)
                .environment(network)
                .task { await Self.prepare() }
        }
    }

    @MainActor static func prepare(install: Bool = false) async {
        async let speech: Void = WhisperModel.shared.prepare(install: install)
        async let speakers: Void = Diarizer.shared.prepare(install: install)
        _ = await (speech, speakers)
    }
}
