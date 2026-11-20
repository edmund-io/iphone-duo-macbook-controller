# iPhone Duo Trackpad

A personal two-app project for using an iPhone Duo as a wireless trackpad, a set of media and Mac Shortcuts buttons, and an Apple Pencil drawing surface for a MacBook. The Duo sends input over the local Wi-Fi network. The Mac runs a menu-bar receiver.

## Run the scaffold

This initial commit launches two minimal apps. Pairing, gestures, drawing, and deck actions are planned for the next commit.

1. Install Xcode 27.2 or newer and open `DuoTrackpad.xcodeproj`.
2. Select the **DuoReceiver** scheme and **My Mac** as the destination. Run with **⌘R** on macOS 26 or later. Open the new menu-bar item to see the receiver status or quit.
3. Connect and unlock the Duo, trust the Mac, and enable Developer Mode on the phone if Xcode requests it. Select the **DuoPad** target’s **Signing & Capabilities** tab and choose your own Apple development team. If Xcode requests a unique bundle identifier, change the phone target’s bundle identifier.
4. Select the **DuoPad** scheme, choose the iPhone Duo as the destination, and run with **⌘R**. The touch target requires iOS 27.1 or later. Pencil drawing will require a USB-C Apple Pencil and iOS 27.2 or later.
5. To try the phone scaffold without a device, install an iOS 27.1 or newer simulator runtime in Xcode and choose an iPhone Duo simulator.

## Build from Terminal

Run these commands from the repository root. The generic simulator build compiles the app without a booted simulator or a development team.

```sh
xcodebuild -project DuoTrackpad.xcodeproj -scheme DuoReceiver -destination 'platform=macOS' build
xcodebuild -project DuoTrackpad.xcodeproj -scheme DuoPad -destination 'generic/platform=iOS Simulator' build
```
