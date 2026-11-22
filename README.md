# iPhone Duo <> MacOS Trackpad

Use an iPhone Duo as a trackpad, a customizable control deck, or an Apple Pencil drawing surface for your Mac. **DuoPad** runs on the phone. **DuoReceiver** lives in the Mac menu bar. Connect by USB-C, shared Wi-Fi, or direct device-to-device Wi-Fi with Bluetooth assistance.

## Privacy and security

DuoPad works locally, even without internet access. Your Mac advertises its name with Bonjour so the phone can find it. Input, display proportions, and the Shortcuts list travel directly between the devices over a TLS connection authenticated with a pairing key stored in Keychain. In direct mode, the devices exchange a temporary Bluetooth encryption key over TLS. Bluetooth carries encrypted copies of ordinary pointer movement. DuoPad has no accounts, analytics, or cloud relay, and it does not record input or capture your Mac’s screen. A Shortcut you run can contact its own online services.

## Run it

You need Xcode 27.2 or later, a Mac running macOS 26 or later for the receiver, and a Duo running iOS 27.1 or later. Drawing requires **Apple Pencil (USB-C)** and **iOS 27.2**. The project uses Apple frameworks and opens directly in Xcode. [Pencil compatibility](https://support.apple.com/en-us/108937) · [Duo development guide](https://developer.apple.com/iphone-duo/prepare/)

1. Clone the private repository and open the project.

   ```sh
   git clone https://github.com/edmund-io/iphone-duo-trackpad.git
   cd iphone-duo-trackpad
   open DuoTrackpad.xcodeproj
   ```

2. In Xcode, select **DuoReceiver → My Mac** and press **⌘R**. Look for the mouse icon in the menu bar. Choose **Allow Accessibility…** and enable DuoReceiver in **System Settings → Privacy & Security → Accessibility** so it can send pointer, keyboard, and media events. Allow Local Network access when prompted.
3. Connect and unlock the Duo, trust the Mac, and enable **Settings → Privacy & Security → Developer Mode**. Follow the phone’s restart and confirmation prompts. In Xcode, choose your Apple development team under the targets’ **Signing & Capabilities**. If Xcode requests a unique bundle ID, change it on the affected target.
4. Select **DuoPad → your iPhone Duo** and press **⌘R**. Allow Local Network access on the phone. After installation you can launch both apps directly.
5. Connect the Duo to the Mac with a USB-C data cable or join the same Wi-Fi network on both devices. In the Mac receiver menu, choose **Copy key** or **Show pairing key**. On the Duo, tap **Choose Mac**, select the receiver, and paste or type the full key. Tap **Pair with Mac**. The trackpad opens when pairing succeeds. Universal Clipboard works if enabled on both devices.

For daily use, leave Duo Receiver running and open DuoPad. It remembers your Mac, pairing key, and direct Wi-Fi preference. If the Mac is asleep or out of range, leave DuoPad open. It reconnects when the receiver becomes reachable and shows the trackpad automatically. Bluetooth assistance rejoins in the background if enabled. To clear the saved pairing, use **Forget this Mac** on the phone. **Forget pairing** on the receiver generates a new key.

### Switching between USB-C and Wi-Fi

DuoPad prefers the cable whenever it can reach the paired receiver over a wired interface. You can leave Wi-Fi on. When you unplug, DuoPad prefers direct Wi-Fi if you have enabled it and the Mac is available there, then shared Wi-Fi. Plug it back in to return to USB-C with the same pairing. Changing connections ends an active drag or Pencil stroke. Lift and touch down again to continue.

On the folded Duo, the connection button in the sidebar shows the active route. Tap it to see the connection details and saved Mac. On the unfolded Duo, look beside the title for the active route. In fullscreen, look in the **…** menu. **USB‑C** identifies the phone’s wired network interface, which can also be a USB Ethernet adapter.

### Try direct Wi-Fi + Bluetooth

Version 0.6 adds an opt-in mode for nearby devices. It works on networks that prevent the Duo from contacting your Mac through the router.

1. Open the **Duo Receiver** menu on your Mac and turn on **Allow direct Wi-Fi**. Keep Wi-Fi and Bluetooth enabled on both devices.
2. On the Duo, tap the connection icon, then turn on **Direct Wi-Fi + Bluetooth**. Your saved Mac pairing works across all three connection types. To pair for the first time, choose the Mac here and enter the key from its receiver menu.
3. Unplug the USB-C cable. The active connection reads **Direct Wi‑Fi** as soon as input is ready. Allow Bluetooth on each device if prompted. **Direct Wi‑Fi + Bluetooth** means both paths are active.

If Bluetooth is unavailable, you can still use the direct Wi-Fi trackpad. Plugging the cable back in selects USB-C. To return to shared Wi-Fi, turn off direct mode on the Duo.

In an unplugged prototype test, Bluetooth reduced cursor pauses over 60 ms from 343 to 10 across three one-minute comparisons with direct Wi-Fi alone. A separate five-minute assisted run still had 68 such pauses. Expect occasional hitches during wireless use.

In that five-minute run, Wi-Fi delivered the first copy of 75.5% of the 36,000 movements, and Bluetooth delivered 24.5% first.

#### Can Bluetooth replace direct Wi-Fi?

Direct Wi-Fi + Bluetooth produced fewer cursor freezes on the test Duo and MacBook. In a separate comparison on November 21, 2026, the Duo was physically unplugged. For Bluetooth alone, Wi-Fi was switched off in the Duo’s Settings and the Mac’s test Wi-Fi listener was closed. For the combined mode, both endpoints verified a direct peer-to-peer Wi-Fi connection. The same test app replayed 120 movements per second with identical authenticated 40-byte movement records in both modes. It posted real cursor events through DuoPad’s Mac input code. An independent observer sampled the system pointer position at 240 Hz.

| Across three one-minute runs per mode | Direct Wi-Fi + Bluetooth | Bluetooth alone |
| --- | ---: | ---: |
| Cursor-position pauses over 60 ms, by run | 3, 2, 6 | 32, 24, 24 |
| Total pauses over 60 ms | 11 | 80 |
| Median gap between position changes | 8.3 ms | 25.0 ms |
| 99th-percentile gap | 25.0 ms | 58.8 ms |
| Longest gap | 142 ms | 121 ms |
| Movements applied exactly once | 21,600 / 21,600 | 21,600 / 21,600 |

In the hands-on comparison, the tester described the combined mode as smooth throughout and Bluetooth alone as choppier. During continuous finger movement, the Mac recorded zero event gaps over 60 ms in 9.4 seconds using both radios and two in 20.0 seconds using Bluetooth alone. These figures exclude finger lifts and pauses in the source movement.

The table covers completed runs on this device pair. The longest gap in the Duo’s scripted source movement was 9.4 ms. One additional combined run and two Bluetooth-only runs ended early when Bluetooth disconnected. An earlier prototype with oversized diagnostic packets was excluded after it built up a Bluetooth queue. DuoPad keeps direct Wi-Fi as the main connection in this mode, with Bluetooth assistance for pointer movement.

## Use it

| On the Duo | On the Mac |
| --- | --- |
| Slide one finger | Move the pointer |
| Tap once or twice | Click or double-click |
| Tap with two fingers | Secondary click |
| Slide two fingers | Scroll vertically or horizontally |
| Hold one finger still until the haptic, then slide | Start a drag or text selection |
| During a drag, place another finger anywhere on the pad and move it | Continue from the current pointer position. Lift or reposition the first finger, and lift the last finger to drop |
| Swipe left / right with three fingers | Switch to the Space on the right / left |
| Swipe up / down with three fingers | Open Mission Control / App Exposé |
| Swipe right / left with four fingers | Go back / forward in Safari or Chrome |
| Pinch apart / together with two fingers | Zoom in / out in steps in Safari, Chrome, or Preview |

For a long text selection, place your second finger before lifting the first. It takes over at the current cursor position, even if you land at the opposite edge of the pad. Repeat as often as you need. A thin ring follows each fingertip on the trackpad and fades on lift. With iOS **Reduce Motion** enabled, the rings disappear immediately.

During a touch, DuoPad requests the display’s highest supported refresh rate. Two-finger scrolling follows your fingers and stops on lift. Pinching uses the frontmost app’s zoom shortcuts, so Safari, Chrome, and Preview each choose the size of a zoom step.

**Folded layout.** The trackpad extends to the top of the content area. Tap the hand or Pencil in the native sidebar to switch modes, or tap the grid for **Controls**. Open the sidebar’s **…** menu for **Enter Fullscreen**, **Gesture guide**, and **Haptic feedback**. On the unfolded Duo these actions are in **Options**. Folding, switching modes, backgrounding, or losing the connection ends held input. A silent network loss is detected after about four seconds.

**Control deck.** On the unfolded Duo, swipe across the single row beneath the input surface to reach additional buttons. On the folded Duo, open **Controls → Edit**. Add or remove playback, track, volume, mute, or saved Mac Shortcut buttons. Selections survive relaunches. After creating a workflow in the Mac Shortcuts app, tap **Refresh shortcuts**. Workflows that require interaction can prompt on the Mac. Media buttons follow macOS routing to the active player or output. [Shortcuts command-line guide](https://support.apple.com/guide/shortcuts-mac/run-shortcuts-from-the-command-line-apd455c82f02/mac)

**Fullscreen.** Choose **Enter Fullscreen** from Options. The trackpad or Pencil surface fills the area above the bottom controls. The menu at the trailing end stays in reach as you scroll the row, including when your deck is empty. Use it to switch modes, edit controls, or exit fullscreen. DuoPad remembers the choice when you reopen it.

**Pencil drawing.** Open an image in Preview on the Mac’s main display, show the **Markup** toolbar and choose **Sketch**. Select **Pencil** on the Duo. The outlined field maps to the entire main display and preserves its aspect ratio. Touch the point corresponding to the Preview canvas, draw, then lift to end the stroke. The phone shows a temporary trace while the Mac app receives ordinary mouse strokes. The Mac app sets the brush and thickness. [Preview Markup guide](https://support.apple.com/guide/preview/annotate-an-image-prvw1501/mac)

## Troubleshooting

- **Mac missing from the list.** Launch the receiver and check Local Network permission on both devices. Guest Wi-Fi, client isolation, VPNs, and firewalls can block Bonjour discovery or the subsequent connection. Try the cable or a shared private network.
- **Still seeing Wi‑Fi while plugged in.** Use a data-capable cable, unlock the Duo, and trust the Mac when prompted. Check that Xcode can see the connected Duo. A charge-only cable supplies power without a network interface. DuoPad keeps using Wi-Fi if the receiver is unreachable over the cable. The direct cable connection was verified on a trusted, Xcode-paired Duo and MacBook without a helper or Personal Hotspot.
- **Pairing fails after a reset or rename.** Use **Forget this Mac** on the phone, select the currently advertised Mac, and enter the current key. Rebuilding with a different bundle ID also changes which Keychain item the app uses.
- **Connected, but the cursor stays still.** Enable Accessibility for the running copy of DuoReceiver. If the list omits it, choose **Show app in Finder** in the receiver menu and drag the selected app into the Accessibility list. Reopen it after changing permission if needed. Use the same signed build location for subsequent launches.
- **Workspace gestures have no effect.** Update both apps to version 0.2 or later. In **System Settings → Keyboard → Keyboard Shortcuts → Mission Control**, enable the standard Control–Left/Right shortcuts for moving between Spaces and Control–Up/Down for Mission Control and Application windows. Switching Spaces requires an adjacent desktop or fullscreen app. An older receiver still supports the original trackpad controls and existing pairing. [Mac Spaces guide](https://support.apple.com/guide/mac-help/work-in-multiple-spaces-mh14112/mac)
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

The checks cover finger handoff, gesture recognition, aspect-fit drawing coordinates, held-button cleanup, Mac event construction, shortcut selection, and compatibility with the original pairing handshake. They also exercise TLS with good and bad keys and heartbeat expiry during a drag. They capture Quartz events in memory and leave the desktop pointer alone.

| Verification | Result |
| --- | --- |
| Xcode 27.2 builds | Version 0.6.1 built in Release for macOS, iOS devices, and the Duo simulator. The signed phone build connected to the existing 0.6 Mac receiver. |
| Automated input and TLS checks | Passed on macOS. |
| Direct Wi-Fi + Bluetooth in 0.6 | The unplugged physical Duo and Mac both showed **Direct Wi-Fi + Bluetooth** on the network where the router path had failed. The Mac’s active connection used its peer-to-peer Wi-Fi interface, and the receiver verified the phone’s Bluetooth proof. Automated checks covered duplicate and delayed motion, ordering across control actions, and continued input over Wi-Fi when Bluetooth drops. The timing figures above come from the separate prototype. |
| Bonjour and pairing | Two processes discovered and paired, rejected a wrong key, and restored the Keychain pairing after relaunch. A disconnect during a drag produced one release. On reconnect to a receiver using the original handshake, the updated phone client continued sending ordinary clicks and withheld navigation actions. |
| Auto-connect in 0.6.1 | Three cold launches on the physical Duo restored the existing pairing over USB-C in 0.55–0.57 seconds from the launch request to the Mac receiver showing the connection. After unplugging, the receiver confirmed direct Wi-Fi and then Bluetooth. Closing and reopening DuoPad wirelessly returned to the trackpad without opening settings or entering a key. Automated checks covered reopening with a 0.6 pairing, retrying after a temporary Keychain lock, and trying the last successful direct interface before discovery finishes. |
| Text selection in TextEdit | Repeated overlapping finger contacts selected the same 122 characters across four lines with either finger lifting first. The production gesture recognizer and receiver produced one mouse-down and one final mouse-up per selection. |
| Mac navigation | The receiver switched both ways between two temporary fullscreen Spaces and opened Mission Control and App Exposé. Safari and Chrome went back and forward between two pages and zoomed in and out. Preview zoomed a test image from 480 × 220 to 720 × 330 and back. |
| Touch rings | On the iOS 27.2 Duo simulator, controlled UIKit contacts produced one ring per finger during single- and multi-touch input. The rings followed movement, adapted to light and dark appearances, and faded over 120 ms. Enabling the system’s Reduce Motion setting removed each lifted ring immediately. Rapid touch reuse, cancellation, resizing the surface, and switching to Pencil all cleared the expected rings. |
| Mac receiver and Shortcuts | The signed menu-bar receiver launched and displayed **Duo connected** during verification. An isolated session returned the real display aspect ratio and Mac shortcut catalog. The runner executed a saved test shortcut by identifier and rejected an unknown identifier. |
| Finder and browser input | The production input code opened a Finder folder on double-click and dragged a file into a drop folder. On a WebKit test page, staggered updates from two simulated fingers scrolled 176 pixels down and back to the starting position, without triggering zoom. |
| Preview drawing | Two test-generated Pencil contact sequences went through the Mac input path into Preview’s Sketch tool. The saved image contained two separate strokes with white space between them. The physical Pencil is a separate check. |
| Media | The event tests cover all six media keys. In the authorized test host, two system Play / pause events paused and resumed a dedicated silent player. macOS identified the test player as the active destination before both presses. |
| Duo simulator input | On iOS 27.2, the paired app sent single, double and two-finger secondary clicks, a complete drag, a media command and a selected shortcut to a test receiver. Relaunch restored the pairing and deck. Fingers produced no input in Pencil mode. |
| Duo simulator layout | In fullscreen, the pad occupied the full 951-point width of the unfolded display. The menu stayed accessible with an empty deck and stayed fixed while an overflowing row scrolled. Rotation retained the bottom row. On the folded display, fullscreen retained its menu and the normal layout opened the Controls sheet. Relaunch restored fullscreen and pairing. |
| Folded sidebar in 0.5 | On the iOS 27.2 Duo simulator, the touchable pad grew from 358 × 515 to 358 × 614 points in portrait (+19% area) and from 570 × 303 to 570 × 402 in landscape (+33%). Mode switching, connection settings, Controls, the gesture guide, haptics, and fullscreen all worked at the largest accessibility text size. The Pencil field retained the test display’s 1.6:1 aspect ratio. Folding mid-drag produced one release, and the next tap clicked normally. |
| Physical Duo | DuoPad 0.5 (build 5) installed and launched on the physical Duo. Version 0.4 previously established a direct USB connection to the Mac receiver with Wi-Fi enabled. Haptic feel and strokes with a physical USB-C Apple Pencil await hands-on confirmation. |
| Input response over Wi-Fi | A test on the physical Duo replayed the same slow movements in versions 0.2 and 0.3. Median time from movement onset until the Mac generated its first input event and acknowledged it back to the phone fell from 76.8 to 35.0 ms for the pointer, 77.7 to 35.0 ms for scrolling, and 119.2 to 77.5 ms for pinch zoom. Each median covers 12 trials at 120 scripted samples per second. Screen rendering and physical finger motion are outside this measurement. |
| Wi-Fi jitter | Both versions saw occasional gaps close to 100 ms between updates. Version 0.3 combines compatible cursor or scroll samples that arrive together after a gap and preserves their total distance. Drag and Pencil samples keep their individual positions. |
| USB-C and Wi-Fi cadence | On the same physical Duo and MacBook, a 120 Hz test stream over two direct USB interfaces delivered 2,400 updates with a maximum gap of 12.8 ms. Over router Wi-Fi, TCP and UDP both paused on the same 19 updates in ten seconds. These figures measure arrival at the Mac. |
| Automatic route selection | With USB and Wi-Fi both available, the physical Duo chose USB. An isolated receiver withdrew and restored its wired service while the cable stayed plugged in. The phone switched from Wi-Fi to USB, back to Wi-Fi, then back to USB using the same pairing. Each handoff released one held drag. Two unreachable wired routes at startup delayed Wi-Fi by 4.1 seconds. When Wi-Fi was already active, probing those routes kept the current drag and controls working. |
| Route display in 0.4 | Simulator UI checks with both route values verified the title, the accessible connection button, connection settings, and the fullscreen menu. |

### Hardware checks

1. In Finder, double-tap a temporary folder to open it. Drag a disposable file into it with a long press. Interrupt another drag by locking the phone, reopen DuoPad, then click to verify the button was released.
2. Open a long passage in TextEdit. Hold to begin selecting, put a second finger on the other side of the pad, and keep selecting while you lift and reposition the first. Check that only the final lift ends the selection.
3. In Safari or Chrome, visit two pages, swipe right and left with four fingers, then pinch to zoom and slide two fingers to scroll. With two Spaces open, swipe left and right with three fingers. Swipe up for Mission Control and down for App Exposé.
4. Open and close the Duo and rotate it. In fullscreen, try the trailing menu with an empty deck, then with enough buttons to scroll. Relaunch and check the fullscreen setting and deck order. Check fingertip rings in both appearances and with Reduce Motion enabled.
5. Draw two separate curves in Preview with the USB-C Pencil. Verify the curves remain separate after lifting and that their proportions match your hand movements.
6. Feel the click and drag haptics, use **Play / pause** on a media clip, and run a saved Mac Shortcut from the deck.
7. Leave Wi-Fi enabled and plug the Duo into the Mac with a data cable. Check for **USB‑C**, unplug and check for **Wi‑Fi**, then reconnect the cable. Start a new drag after each change.
