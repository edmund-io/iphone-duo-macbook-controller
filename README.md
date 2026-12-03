# <img src="Docs/Screenshots/app-icon.png" width="48" height="48" align="absmiddle" alt="App icon"> iPhone Duo MacBook Controller

Use your iPhone Duo as a Mac trackpad and keyboard, a control deck for media and Mac Shortcuts, or an Apple Pencil drawing surface. The controller runs on the phone and its companion receiver lives in your Mac’s menu bar. An optional Now Playing card shows what’s playing on the Mac.

[![An unfolded iPhone Duo sits beside a 14-inch MacBook Pro. A fingertip on the Duo’s trackpad selects a phrase on the Mac.](Docs/Screenshots/trackpad-in-use.webp)](Docs/Screenshots/trackpad-in-use.webp)

*Hold and drag on the Duo to select text on your Mac. Place another finger before lifting the first to continue a long selection.*

## Privacy and security

The controller pairs locally without an account. A pairing key in Keychain authenticates the encrypted connection. Optional Bluetooth assistance sends encrypted copies of pointer movement. The apps have no analytics or cloud relay. Shortcuts you run can contact their own online services.

Typing travels over the encrypted connection to the focused Mac app. The controller keeps no typing history and does not copy typed text to either device’s clipboard.

With **Share Now Playing** enabled, the Mac sends the current media title, artist or channel, playback timing, and a small cover image to the connected Duo. The receiver uses artwork supplied with the item and can fetch a cover from a Spotify or YouTube artwork server when the player supplies a supported image URL. Track information and images stay in memory. Chrome reports playback through macOS, so the controller needs no access to your tabs or browsing history.

Switching to Pencil opens Apple's window picker on the Mac. Capture starts only when you choose a window. The receiver streams that window to your paired Duo over a separate encrypted connection. Frames stay in memory. The apps save no recording and capture no audio. Leaving Pencil mode, locking the Duo, or disconnecting ends sharing. Trackpad uses no screen capture.

## Install and run

You’ll need Xcode 27.2+, macOS 26+, and an iPhone Duo with iOS 27.1+. Drawing requires an **Apple Pencil (USB-C)** and iOS 27.2+.

1. On your Mac, clone the repository and open the project.

   ```sh
   git clone https://github.com/edmund-io/iphone-duo-macbook-controller.git
   cd iphone-duo-macbook-controller
   open "iPhone Duo MacBook Controller.xcodeproj"
   ```

2. Connect the unlocked Duo with a USB-C data cable. Trust the Mac and enable **Settings → Privacy & Security → Developer Mode** on the Duo. In Xcode, choose your team under **Signing & Capabilities** for both targets.
3. Run **iPhone Duo MacBook Controller Receiver → My Mac** (⌘R). Click the trackpad icon in the menu bar, choose **Allow Accessibility…**, and enable the receiver. Run **iPhone Duo MacBook Controller → your iPhone Duo** (⌘R). Allow **Local Network** access on both devices when prompted.
4. On the Mac, choose **Copy key** or **Show pairing key**. On the Duo, tap **Choose Mac**, select your Mac, paste or type the key, and tap **Pair with Mac**.

For daily use, leave the receiver running on your Mac and open the controller on your Duo. It reconnects automatically. USB-C takes priority. Unplug to use shared Wi-Fi. For a direct wireless connection, turn on **Allow direct Wi-Fi** in the receiver and **Direct Wi-Fi + Bluetooth** in the Duo’s connection settings. Keep both radios on and allow Bluetooth if prompted.

[![A folded Duo and a MacBook Pro show the same direct Wi-Fi and Bluetooth connection. An enlarged detail makes the Mac receiver menu readable.](Docs/Screenshots/connection.webp)](Docs/Screenshots/connection.webp)

*When Bluetooth is assisting, the Duo and the receiver both show “Direct Wi-Fi + Bluetooth.”*

For **Now Playing**, install the optional Mac helper with `brew install media-control`, then turn on **Share Now Playing** in the receiver menu. Play something in Spotify or YouTube in Chrome. The Duo follows the item macOS selects, including when the video is in a background tab. [Helper documentation](https://github.com/ungive/media-control)

## Use the iPhone Duo

On the unfolded trackpad, sweep quickly to cover more screen distance, or slow down for precise positioning. The same speed response applies while dragging.

**Type on your Mac.** Click a Mac text field, then tap the keyboard icon on the Duo. Folded, it’s in the sidebar. Unfolded or in fullscreen, it’s pinned to the controls row. Type with the iPhone keyboard and watch the text appear on your Mac. You can keep using the trackpad to click another field. The row above the keys adds Tab, Esc, and arrow keys. Return goes to the Mac. **Done** closes the keyboard. The keyboard is also available while sharing a window in Pencil mode.

| Action | Gesture |
| --- | --- |
| Move, click, double-click | Slide, tap, or double-tap with one finger. |
| Right-click or scroll | Tap two fingers down together and lift, or slide them vertically or horizontally to scroll. |
| Scroll one-handed while folded | The thumb wheel sits halfway down the trackpad’s right edge. In fullscreen it lines up with the middle of the screen’s right edge. Slide up to scroll down, flick to coast, and touch the wheel to stop. |
| Drag or select text | Hold one finger still, then slide. To keep dragging, place another finger before lifting the first. Lift the last finger to drop. |
| Switch Spaces | Swipe left with three fingers for the Space to the right, or right for the Space to the left. |
| Mission Control / App Exposé | Swipe up / down with three fingers. |
| Back / forward in Safari or Chrome | Swipe right / left with four fingers. |
| Zoom in / out in Safari, Chrome, or Preview | Pinch apart / together with two fingers. |

[![A thumb uses the wheel halfway down the folded Duo’s right edge to scroll a document on the Mac. A close-up shows the wheel under the thumb.](Docs/Screenshots/folded-scrolling.webp)](Docs/Screenshots/folded-scrolling.webp)

*In folded fullscreen, flick the wheel with your thumb to scroll farther. Touch it again to stop.*

**Control deck.** Playback and volume sit in separate groups along the bottom of the unfolded Duo. Saved Mac Shortcuts show their names. Swipe the row to reach more controls, or tap the sliders to edit. Folded, use **Controls → Edit**. Open **…** for haptics, the gesture guide, or fullscreen. In fullscreen, the bottom **…** menu lets you edit the deck, switch modes, or exit.

[![The unfolded Duo shows grouped media controls and named Mac Shortcuts, with a close-up of the control row.](Docs/Screenshots/control-deck.webp)](Docs/Screenshots/control-deck.webp)

*“Start Focus” and “Open Project” are example Shortcuts. Your deck uses the names you’ve saved on your Mac.*

[Light screenshot](Docs/Screenshots/trackpad-light.png) · [Dark screenshot](Docs/Screenshots/trackpad-dark.png)

**Now Playing.** Tap the artwork and title in the unfolded controls row for the full title, source, and playback progress. Folded, open **Controls**, or tap the playing indicator in the fullscreen row. Live streams can omit duration, and a player icon stands in for missing artwork.

[![The same track appears in the compact Now Playing card and the expanded view with artwork, playback source, and elapsed time.](Docs/Screenshots/now-playing.webp)](Docs/Screenshots/now-playing.webp)

*The compact card leaves room for the trackpad. The expanded card shows “Tidal Hours” playing in Spotify, 1:19 into the track.*

**Draw directly on a Mac window.**

1. Open an image in Preview on the Mac, show the Markup toolbar, and select **Sketch**. Keep the document in front.
2. On the Duo, switch to **Pencil**. The window picker opens on the Mac as soon as the Duo connects. Choose the document there. The whole window, including its toolbars, appears on the Duo.
3. Touch the visible document with the Pencil and lift to end the stroke. The guide under the tip responds immediately. Preview supplies the final brush appearance and handles undo (⌘Z on the Mac).
4. Between strokes, pinch or slide two fingers to zoom or pan your view on the Duo. Open the Duo’s options menu for **Fit window** or **Stop sharing**. To choose a different window, select **Change window…** in the Mac receiver’s menu.

[![A USB-C Apple Pencil marks a sketch on the unfolded Duo. Preview on the MacBook shows the same document and stroke.](Docs/Screenshots/pencil-drawing.webp)](Docs/Screenshots/pencil-drawing.webp)

*Pinch to enlarge a detail on the Duo. Use Undo in Preview to change the stroke on both screens.*

After you cancel the picker, stop sharing, lock the Duo, or disconnect, tap **Share Mac window** on the Duo when you're ready to draw again.

## Troubleshooting

- **Xcode can’t install the app.** Select the physical Duo as the destination and enable automatic signing for your team. If Xcode flags an unavailable bundle identifier, choose a unique one.
- **Mac missing or stuck reconnecting.** Wake the Mac, open the receiver, and check Local Network access on both devices. On guest Wi-Fi, try direct Wi-Fi or a USB-C data cable.
- **Pairing key rejected.** If the Mac was renamed or its key reset, tap **Forget this Mac** on the Duo and pair with the receiver’s current key.
- **Connected but the pointer stays still.** Enable the running copy of **iPhone Duo MacBook Controller Receiver** in **System Settings → Privacy & Security → Accessibility**. Use **Show app in Finder** in the receiver menu to locate it.
- **Keyboard asks for an update or text doesn’t appear.** Run the current receiver on your Mac, confirm its Accessibility access, and click the Mac field you want to type into.
- **Pencil asks for a receiver update.** Run the current receiver target on your Mac. You can use Trackpad with your existing receiver in the meantime.
- **Drawing paused.** Bring the selected document in front on the Mac, dismiss any dialog covering the tip, then lift the Pencil and touch the document again.
- **Shortcut missing.** Check it in Shortcuts on the Mac, then tap **Refresh shortcuts** in the Duo’s deck editor.
- **Now Playing is missing.** Check that Control Center on the Mac shows the item, that **Share Now Playing** is on, and that both apps are up to date. If the receiver reports a helper issue after a macOS update, run `brew upgrade media-control` and turn sharing off and back on.
