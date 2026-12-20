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
        }
    }
}
