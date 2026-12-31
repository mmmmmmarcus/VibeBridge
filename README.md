# VibeBridge 0.1.0

VibeBridge is a menu-bar app for Apple Silicon Macs running macOS 27 or later.
It routes Siri Remote and Soundcore Work audio to one virtual microphone.
For the first-generation DJI Mic Mini it maps the pairing button to shortcuts.
Your voice app receives DJI audio directly from the hardware.
For speech recognition and transcription, use a separate voice app.

VibeBridge uses the original Mac app snapshot `bf99473` as its reference.
It has its own app identity, preferences and privileged helper.
A shared lock prevents both apps from controlling the same devices at once.

## Using the bridge

The first launch shows Welcome and Permissions. Grant only the permissions
you need. To revisit these screens, choose **Settings → About → Open Guide…**.
Pair devices and configure shortcuts in their individual Settings panes.

1. On an isolated test Mac, quit the original Mac app before opening VibeBridge.
   Click the bridge icon in the menu bar and choose **Settings…**. Siri Remote
   and Soundcore Work each have **Input Gain** and **Release Delay**. The delay defaults to
   1.0 second. Move the slider to Off or choose 0.1 to 2.0 seconds.
2. For Siri Remote or Soundcore Work, select **VibeBridge** in your voice app. If the
   VibeBridge driver is missing, **BlackHole 2ch** is the only fallback.
   VibeBridge never changes the Mac’s default microphone.
3. For these two audio sources, if neither virtual input is available, open **Settings → About → Open Diagnostics…**
   and click **Install…** beside Audio Driver. Complete the included macOS
   installer with administrator approval. Restart the Mac if needed.
4. Siri Remote and Soundcore Work share the virtual microphone. Core Audio
   mixes simultaneous streams. Diagnostics shows the output, connection,
   helper state, Soundcore audio duration and DJI button status.
5. To start the bridge when you sign in, enable **Settings → About → Open at Login**.

### DJI Mic Mini (first generation, experimental)

This integration adapts [dji-vibe-mic](https://github.com/Misakago/dji-vibe-mic/tree/489cf9e89ef4b862ee30d209efa4cc8e6e625ce2).
VibeBridge handles **buttons only** for DJI. In your voice app select
**DJI Mic Mini** for Bluetooth or the **Wireless Mic Rx** for USB. If you
previously selected the VibeBridge virtual microphone, change the input in
your voice app. The DJI controls do not require the virtual driver, Siri
helper or microphone permission. Other DJI models are unsupported.

1. VibeBridge listens automatically when a compatible device connects over
   the selected transport. Use **Settings → DJI Mic Mini → Device** to choose
   the connection. Use one transmitter with the LED enabled. The DJI menu
   appears only while the button connection is active.
   **Disconnect** closes the paired transmitter’s Bluetooth link to this Mac,
   including Bluetooth audio. For USB it releases button and battery access
   while keeping the receiver available to audio apps. Choose **Reconnect**
   in Device or replug the USB receiver to restore controls. For Bluetooth,
   reconnect the transmitter in macOS Bluetooth settings.
2. **Prefer Bluetooth** uses an available paired transmitter first and can
   fall back to the paired USB receiver. **Bluetooth Only** and **USB Only**
   keep to one transport. For direct Bluetooth, leave the receiver in its case,
   hold the linking button for about two seconds and connect in macOS Bluetooth
   settings. Choose a transmitter if more than one is available.
   Connection settings apply only to button events. Use your Mac speakers
   or headphones for playback and alerts.
3. For USB, use a data cable and one matching receiver (2CA3:4011) already
   linked to the transmitter. **USB connected** only confirms that the Mac
   sees the receiver. If the transmitter is flashing blue, double-press its
   linking button to switch to receiver mode. Wait for a steady green light
   before testing in Practice. Input Monitoring enables exclusive handling of
   the USB consumer-control buttons.
   Grant Accessibility to send shortcuts over either connection.
4. In **Practice**, click the 3D mic or use the physical pairing button, fully
   releasing between presses roughly 0.3 seconds apart. Practice sends no
   shortcuts. Verify that a triple press shows **Undo**. If the hardware
   misses a press entirely, a triple could be recognized as **Send**.
5. In **Shortcuts**, click a binding and press new keys, or Esc to cancel.
   Choose Fast, Normal or Relaxed timing. Single defaults to **⌃⌥D**.
   Set the same toggle shortcut in your dictation app and select its microphone
   directly (**Wireless Mic Rx** for USB or **DJI Mic Mini** for Bluetooth).
   Double sends **Return** and triple sends **⌘Z** by default.
   Try these in a blank document first. The receiving app decides what they do.
6. For single-press dictation only, enable **Shortcuts → Instant Trigger**.
   It sends the shortcut on button down, skipping the multi-press delay.
   Double and triple actions are inactive until you turn it off again.
   This setting defaults to off. Your bindings and timing preset are retained.
   Your voice app may still need time to open the microphone. **Last Shortcut**
   shows whether the event was posted and explains any block. Keep a text
   field in another app focused while testing. VibeBridge blocks shortcuts
   while its own settings window is frontmost.
7. **Report to Shortcut** measures the time from receiving the last packet
   of a valid report to posting the shortcut in Instant Trigger mode. The
   physical press and voice app startup fall outside that measurement.

With a USB receiver connected, open the menu or **DJI Mic Mini → Device**
and allow a moment for the next battery report. Each transmitter has seven
levels (1/7 lowest, 7/7 highest) and a separate charging flag. A missing
reading means no verified data is available. Bluetooth direct connections,
the receiver and the charging case have no battery display.

Battery readings use the [Mic Mini v2 status format](https://github.com/ShadowBitBasher/DJI-Mic-Control/blob/main/PROTOCOL.md)
and [USB status notes](https://github.com/hogancv/dji-mic-mini-monitor/blob/main/docs/PROTOCOL.md).
The app listens on the receiver’s vendor interface only while the menu or
Device pane is visible. Close both before using another USB configuration app.

The USB path reads HID button events. The Bluetooth path reads the standard
serial service (RFCOMM 12). The transmitter interleaves status bytes with
compressed audio. VibeBridge skips the audio payload without decoding,
saving or forwarding it. Some firmware may pause reports while native
Bluetooth input is active. If the button stops responding during dictation,
use the keyboard shortcut to finish. The listener discards interrupted
gestures and resumes automatically when valid reports return.

### Soundcore Work

Under **Soundcore Work**, choose **Find Soundcore Work**, wake the device,
approve Bluetooth access and connect. Only a previously verified device can
reconnect automatically. Soundcore streams on connection and reconnection,
even when no receiving app is listening. Disconnect or quit VibeBridge to
stop forwarding audio. Soundcore firmware may retain recordings on the device.
Input gain changes apply immediately. When Soundcore reports a pause or stop,
Release Delay allows final audio packets from that stream to reach the Mac.
It cannot extend the device’s own recording or a shortcut held in another app.

### Siri Remote

Pair the remote in macOS Bluetooth settings. Choose **Glass** or
**Aluminum** in Settings. Grant Input Monitoring for remote events and
Accessibility for shortcuts and cursor control. Click the labels around the
3D model to choose actions for General or a particular app. Switch between
**Normal** and **Advanced** to edit the two sets of controls. Mute opens
the Advanced Menu on Aluminum. Play/Pause opens it on Glass. On Aluminum,
Play/Pause is unassigned until you choose a shortcut.

In **Settings → About → Open Diagnostics…**, choose **Set Up…** beside
Helper if needed. Approve VibeBridge in **Login Items & Extensions** if prompted.
Once setup is complete, the bridge starts automatically when a paired Siri
Remote connects, including one already connected when VibeBridge opens.
It stops when the last remote disconnects or sleeps. Pairing alone leaves
it idle. Hold Siri to stream and release to finish. Match your receiving
app's shortcut to Space, Right Option or Right Command, or select **Audio only**.
Release Delay lets the end of a sentence reach the receiving app. Glass uses
the recorded frame timestamps. Aluminum keeps the shortcut held for late
packets. The remote’s firmware determines how much audio is available.

The microphone and touch gestures require a working Apple PacketLogger
setup with live local Bluetooth capture, Apple's PacketLoggerHelper,
Bluetooth debug capture and local packet priority 3. The helper checks
for Apple-signed PacketLogger.app in
`/Applications/Additional Tools for Xcode/Hardware` or `/Applications`.
VibeBridge does not install Apple's components or change Bluetooth debug
settings. While the bridge is running, Apple PacketLogger reads **system-wide
Bluetooth traffic** in memory, including between presses of the Siri button.
Only parsed voice, button and touch events reach the app. VibeBridge never saves packet traces or audio clips.

## Build and check

Use Xcode 27 and SwiftPM on Apple Silicon. The signing scripts use the
developer's personal Developer ID identity. From the repo root run

```sh
cd macos
swift test -Xswiftc -warn-concurrency -Xswiftc -strict-concurrency=complete
./build.sh  # fetches the pinned BlackHole source from GitHub
```

The signed `macos/VibeBridge.app` includes a standalone installer in
`Contents/Resources/VibeBridgeAudio.pkg` and the matching source archive
and build script in `Contents/Resources/AudioDriverSource`. The development
package contains a signed driver. The package itself has no Installer signature.
No network access is needed to install it. Running `./build_audio_driver.sh`
alone builds the driver and installer in `macos/AudioDriver`. Neither script
installs, launches, notarizes or publishes anything.
The driver is a separate BlackHole build. Its macOS microphone name
and manufacturer are both **VibeBridge**, with device UID `VibeBridge_UID`.
Building the app does not rename any installed microphone.

The isolated tests cover simulated packets, decoding, release tails, gain,
reconnect policy, route selection, locking, button mappings, touch gestures,
onboarding, automatic bridge activation, and driver and helper setup.
DJI tests cover fragmented status reports, interrupted triple presses,
USB button edges and handover boundaries. On an isolated Mac, verify both
start and stop during native Bluetooth and USB dictation. Check reconnection
without replay, shortcut release, Siri and Soundcore audio, remote gestures,
helper registration, driver loading and the unchanged default input.

[MIT license](LICENSE) · [Third-party notices](macos/THIRD_PARTY_NOTICES.md)
