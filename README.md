# iPhone Duo Trackpad

Use an iPhone Duo as a wireless trackpad, a customizable control deck, or an Apple Pencil drawing surface for your Mac. **DuoPad** runs on the phone. **DuoReceiver** lives in the Mac menu bar. Both apps use the same local Wi-Fi network.

## Run it

You need Xcode 27.2 or later, a Mac running macOS 26 or later for the receiver, and a Duo running iOS 27.1 or later. Drawing requires **Apple Pencil (USB-C)** and **iOS 27.2**. The project uses Apple frameworks and opens directly in Xcode. [Pencil compatibility](https://support.apple.com/en-us/108937) · [Duo development guide](https://developer.apple.com/iphone-duo/prepare/)

1. Clone the private repository and open the project.

   ```sh
   git clone https://github.com/edmund-io/iphone-duo-trackpad.git
   cd iphone-duo-trackpad
   open DuoTrackpad.xcodeproj
   ```

2. In Xcode, select **DuoReceiver → My Mac** and press **⌘R**. Look for the mouse icon in the menu bar. Choose **Allow Accessibility…** and enable DuoReceiver in **System Settings → Privacy & Security → Accessibility** so it can send pointer and media events. Allow Local Network access when prompted.
3. Connect and unlock the Duo, trust the Mac, and enable **Settings → Privacy & Security → Developer Mode**. Follow the phone’s restart and confirmation prompts. In Xcode, choose your Apple development team under the targets’ **Signing & Capabilities**. If Xcode requests a unique bundle ID, change it on the affected target.
4. Select **DuoPad → your iPhone Duo** and press **⌘R**. Allow Local Network access on the phone. After installation you can launch the apps directly. The cable is only needed for initial deployment if wireless development is unavailable.
5. Put both devices on the same Wi-Fi. In the Mac receiver menu, choose **Copy key** or **Show pairing key**. On the Duo, tap **Choose Mac**, select the receiver, and paste or type the full key. Tap **Pair with Mac**, then **Done**. Universal Clipboard works if enabled on both devices.

The Mac generates a random key. The apps use it to authenticate an encrypted TLS connection and store the pairing in their respective Keychains. The Duo reconnects when you reopen the app and the saved Mac is available. **Forget this Mac** clears the phone’s pairing. **Forget pairing** on the receiver disconnects the session and generates a new key.

## Use it

| On the Duo | On the Mac |
| --- | --- |
| Slide one finger | Move the pointer |
| Tap once or twice | Click or double-click |
| Tap with two fingers | Secondary click |
| Slide two fingers | Scroll vertically or horizontally |
| Hold one finger still until the haptic, slide, then lift | Pick up, drag, and drop |

Open **Options → Gesture guide** for the same gestures on the Duo. **Haptic feedback** can be toggled there. Folding, switching modes, backgrounding, or losing the connection ends held input. A silent network loss is detected after about four seconds.

**Control deck.** The deck sits beside the pad when the window is wide. In a narrow window tap **Controls**. Use **Edit** to add or remove playback, track, volume, mute, or saved Mac Shortcut buttons. Selections survive relaunches. After creating a workflow in the Mac Shortcuts app, tap **Refresh shortcuts**. Workflows that require interaction can prompt on the Mac. Media buttons follow macOS routing to the active player or output. [Shortcuts command-line guide](https://support.apple.com/guide/shortcuts-mac/run-shortcuts-from-the-command-line-apd455c82f02/mac)

**Pencil drawing.** Open an image in Preview on the Mac’s main display, show the **Markup** toolbar and choose **Sketch**. Select **Pencil** on the Duo. The outlined field maps to the entire main display and preserves its aspect ratio. Touch the point corresponding to the Preview canvas, draw, then lift to end the stroke. The phone shows a temporary trace while the Mac app receives ordinary mouse strokes. The Mac app sets the brush and thickness. [Preview Markup guide](https://support.apple.com/guide/preview/annotate-an-image-prvw1501/mac)

## Troubleshooting

- **Mac missing from the list.** Launch the receiver and check Local Network permission on both devices. Guest Wi-Fi, client isolation, VPNs, and firewalls can block Bonjour discovery or the subsequent connection. Try a shared private network.
- **Pairing fails after a reset or rename.** Use **Forget this Mac** on the phone, select the currently advertised Mac, and enter the current key. Rebuilding with a different bundle ID also changes which Keychain item the app uses.
- **Connected, but the cursor stays still.** Enable Accessibility for the running copy of DuoReceiver. If the list omits it, choose **Show app in Finder** in the receiver menu and drag the selected app into the Accessibility list. Reopen it after changing permission if needed. Use the same signed build location for subsequent launches.
- **Xcode reports that the profile excludes the Duo.** Select the physical Duo as the run destination and use automatic signing to register it. If Xcode reports a pending Program License Agreement, the developer team’s Account Holder must review it in their Apple Developer account before Xcode can update the profile.
- **A shortcut is unavailable.** Check it still exists and runs from Shortcuts on the Mac, then refresh the deck editor. Shortcuts can request their own permissions.
- **No Pencil strokes.** Verify the Pencil model and iOS version, pair the Pencil with the Duo, focus Preview’s canvas, and choose **Sketch**. Fingers operate the trackpad. Drawing mode accepts Pencil contacts.

## Development and verification

Build both schemes and run the input and network checks from the repository root.

```sh
xcodebuild -project DuoTrackpad.xcodeproj -scheme DuoReceiver -destination 'platform=macOS' build
xcodebuild -project DuoTrackpad.xcodeproj -scheme DuoPad -destination 'generic/platform=iOS Simulator' build
./Scripts/test.sh
```

The checks cover gesture transitions, aspect-fit drawing coordinates, held-button cleanup, media event construction, shortcut identifier selection, and a TLS round trip with good and bad keys, and heartbeat expiry when a peer goes silent during a drag. They capture Quartz events in memory and leave the desktop pointer alone.

| Verification | Result |
| --- | --- |
| Xcode 27.2 builds | Signed macOS and generic iOS device builds passed. The generic iOS simulator build passed. |
| Automated input and TLS checks | Passed on macOS. |
| Bonjour and pairing | Two processes discovered and paired, rejected a wrong key, and restored the Keychain pairing after relaunch. A disconnect during a drag produced one release. Offline clicks did not replay. |
| Mac receiver and Shortcuts | The signed menu-bar receiver launched and displayed **Duo connected** during verification. An isolated session returned the real display aspect ratio and Mac shortcut catalog. The runner executed a saved test shortcut by identifier and rejected an unknown identifier. |
| Finder and browser input | In an authorized test host, the production input code opened the intended Finder folder on double-click and dragged a file into a drop folder. In a WebKit test window, real wheel events moved the page from 0 to 288 pixels, then back to 144 pixels. |
| Preview drawing | Two test-generated Pencil contact sequences went through the Mac input path into Preview’s Sketch tool. The saved image contained two separate strokes with white space between them. The physical Pencil is a separate check. |
| Media | The event tests cover all six media keys. In the authorized test host, two system Play / pause events paused and resumed a dedicated silent player. macOS identified the test player as the active destination before both presses. |
| Duo simulator | On iOS 27.2, the connection stayed up across folding, and the compact Controls button changed to a side deck when opened. The paired app sent single, double and two-finger secondary clicks, a complete drag, a media command and a selected shortcut to a test receiver. Relaunch restored the pairing and deck. Fingers produced no input in Pencil mode. |
| Physical Duo | Xcode signed DuoPad for the physical iOS 27.2 Duo. Installation and launch succeeded on the phone. Tactile feedback and actual USB-C Pencil strokes in Preview await hands-on confirmation. |

### Hardware checks

1. In Finder, double-tap a temporary folder to open it. Drag a disposable file into it with a long press. Interrupt another drag by locking the phone, reopen DuoPad, then click to verify the button was released.
2. Scroll a long page in a browser with two fingers. Play a media clip and tap **Play / pause** twice.
3. Add a harmless shortcut from the Mac to the deck, tap it, then relaunch DuoPad and check that the button persists.
4. Open and close the Duo. Verify the deck and pad remain usable and feel the click and drag haptics.
5. Draw two separate curves in Preview with the USB-C Pencil. Verify the curves remain separate after lifting and that their proportions match your hand movements.
