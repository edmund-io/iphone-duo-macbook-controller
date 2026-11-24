import AppKit
import SwiftUI

final class ReceiverDelegate: NSObject, NSApplicationDelegate {
    let model = ReceiverModel()
    func applicationDidFinishLaunching(_ notification: Notification) { model.start() }
    func applicationWillTerminate(_ notification: Notification) { model.stop() }
}

@main
struct MacBookControllerReceiverApp: App {
    @NSApplicationDelegateAdaptor(ReceiverDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("iPhone Duo MacBook Controller Receiver", image: "MenuTrackpad") {
            ReceiverPanel(model: delegate.model)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct ReceiverPanel: View {
    @ObservedObject var model: ReceiverModel
    @State private var revealKey = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("iPhone Duo MacBook Controller Receiver")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Image(systemName: model.connected ? "link" : "antenna.radiowaves.left.and.right")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text(model.status)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Allow direct Wi-Fi", isOn: $model.directEnabled)
            Toggle("Share Now Playing", isOn: $model.shareNowPlaying)
            if let hint = model.nowPlayingHint {
                Text(hint).font(.callout).fixedSize(horizontal: false, vertical: true)
                Button("Retry sharing") { model.refreshNowPlaying() }
            }
            if let message = model.canvasStatus {
                Divider()
                Text(message).font(.callout)
                HStack {
                    Button("Change window…") { model.chooseCanvasWindow() }
                    Button("Stop sharing") { model.stopCanvas() }
                }
            }
            Divider()
            if !model.accessibility {
                Text("Allow Accessibility so the Duo can control your pointer and media keys.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Allow Accessibility…") { model.requestPermission() }
                    Button("Show app in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                }
            }
            if !model.pairingKey.isEmpty {
                HStack {
                    Button(revealKey ? "Hide pairing key" : "Show pairing key") { revealKey.toggle() }
                    Button("Copy key") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.pairingKey, forType: .string)
                    }
                }
                if revealKey {
                    Text(model.pairingKey)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            Divider()
            HStack {
                Button("Forget pairing") {
                    model.forget()
                    revealKey = false
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(16)
        .frame(width: 310)
        .onAppear { model.refreshPermission() }
        .onDisappear { revealKey = false }
    }
}
