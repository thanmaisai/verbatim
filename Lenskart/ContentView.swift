import SwiftUI

struct ContentView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "Lenskart",
                systemImage: "eyeglasses",
                description: Text("Project is set up.")
            )
            .navigationTitle("Lenskart")
        }
    }
}

#Preview {
    ContentView()
}
