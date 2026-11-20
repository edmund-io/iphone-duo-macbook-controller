import SwiftUI

@main
struct DuoReceiverApp: App {
    var body: some Scene {
        MenuBarExtra("DuoReceiver", systemImage: "rectangle.and.hand.point.up.left") {
            Text("DuoReceiver is ready.")
            Button("Quit") { NSApp.terminate(nil) }
        }
    }
}
