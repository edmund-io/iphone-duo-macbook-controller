# iPhone Duo <> MacOS Trackpad

Turn your iPhone Duo into a trackpad, a control deck for media and Mac Shortcuts, or an Apple Pencil drawing surface. **Duo Pad** runs on the phone and **Duo Receiver** lives in your Mac’s menu bar.

## Privacy and security

Duo Pad works locally without an account or internet connection. A pairing key in Keychain authenticates the encrypted connection. Optional Bluetooth assistance sends encrypted copies of pointer movement. The apps have no analytics or cloud relay. Shortcuts you run can contact their own online services.

In Pencil mode, sharing a window is optional. You choose the window in Apple's picker on the Mac. Duo Receiver streams that window to your paired Duo over a separate encrypted connection. Frames stay in memory. The apps save no recording and capture no audio. Leaving Pencil mode, locking the Duo, or disconnecting ends sharing. Trackpad and blank Pencil mode use no screen capture.

## Install and run

You’ll need Xcode 27.2+, macOS 26+, and an iPhone Duo with iOS 27.1+. Drawing requires an **Apple Pencil (USB-C)** and iOS 27.2+.

1. On your Mac, clone the repository and open the project.

   ```sh
   git clone https://github.com/edmund-io/iphone-duo-trackpad.git
   cd iphone-duo-trackpad
   open DuoTrackpad.xcodeproj
   ```

2. Connect the unlocked Duo with a USB-C data cable. Trust the Mac and enable **Settings → Privacy & Security → Developer Mode** on the Duo. In Xcode, choose your team under **Signing & Capabilities** for both targets.
3. Run **DuoReceiver → My Mac** (⌘R). Click the trackpad icon in the menu bar, choose **Allow Accessibility…**, and enable the receiver. Run **DuoPad → your iPhone Duo** (⌘R). Allow **Local Network** access on both devices when prompted.
4. On the Mac, choose **Copy key** or **Show pairing key**. On the Duo, tap **Choose Mac**, select your Mac, paste or type the key, and tap **Pair with Mac**.

For daily use, leave Duo Receiver running and open Duo Pad. It reconnects automatically. USB-C takes priority. Unplug to use shared Wi-Fi. For a direct wireless connection, turn on **Allow direct Wi-Fi** in the receiver and **Direct Wi-Fi + Bluetooth** in the Duo’s connection settings. Keep both radios on and allow Bluetooth if prompted.

## Use the iPhone Duo

| Action | Gesture |
| --- | --- |
| Move, click, double-click | Slide, tap, or double-tap with one finger. |
| Right-click or scroll | Tap with two fingers, or slide them vertically or horizontally. |
| Drag or select text | Hold one finger still, then slide. To keep dragging, place another finger before lifting the first. Lift the last finger to drop. |
| Switch Spaces | Swipe left with three fingers for the Space to the right, or right for the Space to the left. |
| Mission Control / App Exposé | Swipe up / down with three fingers. |
| Back / forward in Safari or Chrome | Swipe right / left with four fingers. |
| Zoom in / out in Safari, Chrome, or Preview | Pinch apart / together with two fingers. |

**Control deck.** Folded, tap the grid icon for **Controls → Edit**. Unfolded, swipe through the bottom row and tap the sliders icon to edit. Choose media buttons or saved Mac Shortcuts. Open **…** for haptics, the gesture guide, or fullscreen. In fullscreen, the bottom **…** menu lets you switch modes or exit.

**Draw directly on a Mac window.**

1. Open an image in Preview on the Mac, show the Markup toolbar, and select **Sketch**. Keep the document in front.
2. On the Duo, switch to **Pencil**, tap **Share Mac window**, then select the document in the picker on the Mac. The whole window, including its toolbars, appears on the Duo.
3. Touch the visible document with the Pencil and lift to end the stroke. The guide under the tip responds immediately. Preview supplies the final brush appearance and handles undo (⌘Z on the Mac).
4. Between strokes, pinch or slide two fingers to zoom or pan your view on the Duo. Choose **Fit window** to see the whole window again. Use the receiver's menu-bar controls to change the window or stop sharing.

For a blank drawing tablet, choose **Use blank surface** in Pencil mode. Its frame maps to the Mac’s main display.

## Troubleshooting

- **Xcode can’t install the app.** Select the physical Duo as the destination and enable automatic signing for your team. If Xcode flags an unavailable bundle identifier, choose a unique one.
- **Mac missing or stuck reconnecting.** Wake the Mac, open Duo Receiver, and check Local Network access on both devices. On guest Wi-Fi, try direct Wi-Fi or a USB-C data cable.
- **Pairing key rejected.** If the Mac was renamed or its key reset, tap **Forget this Mac** on the Duo and pair with the receiver’s current key.
- **Connected but the pointer stays still.** Enable the running copy of Duo Receiver in **System Settings → Privacy & Security → Accessibility**. Use **Show app in Finder** in the receiver menu to locate it.
- **Shared window missing or drawing paused.** Update both apps to see **Share Mac window**. Bring the selected document in front, dismiss any dialog covering the tip, then lift and touch the Pencil again. If sharing ended, choose the window again. The blank surface works without window sharing.
- **Shortcut missing.** Check it in Shortcuts on the Mac, then tap **Refresh shortcuts** in the Duo’s deck editor.
