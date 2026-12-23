# VibeBridge 0.1.0

VibeBridge is a menu-bar app for Apple Silicon Macs running macOS 27 or later.
It routes Siri Remote and Soundcore Work audio to one virtual microphone and maps
remote buttons to shortcuts.
For speech recognition and transcription, use a separate voice app.

VibeBridge uses the original Mac app snapshot `bf99473` as its reference.
It has its own app identity, preferences and privileged helper.
A shared lock prevents both apps from controlling the same devices at once.

## Using the bridge

The first launch shows Welcome and Permissions. Grant only the permissions
you need. To revisit these screens, choose **Settings → About → Open Guide…**.
Pair devices and configure shortcuts in their individual Settings panes.

1. On an isolated test Mac, quit the original Mac app before opening VibeBridge.
   Click the bridge icon in the menu bar and choose **Settings…**. Each device
   has its own input gain. Each Siri Remote family also has a release buffer.
2. Select **VibeBridge** as the microphone in your receiving app. If the
   VibeBridge driver is missing, **BlackHole 2ch** is the only fallback.
   VibeBridge never changes the Mac’s default microphone.
3. If neither device is available, open **Settings → About → Open Diagnostics…**
   and click **Install…** beside Audio Driver. Complete the included macOS
   installer with administrator approval. Restart the Mac if needed.
4. Connected devices share the virtual microphone automatically. Core Audio
   mixes simultaneous streams. Diagnostics shows the output, connection,
   helper state and Soundcore audio duration.

### Soundcore Work

Under **Soundcore Work**, choose **Find Soundcore Work**, wake the device,
approve Bluetooth access and connect. Only a previously verified device can
reconnect automatically. Soundcore streams on connection and reconnection,
even when no receiving app is listening. Disconnect or quit VibeBridge to
stop forwarding audio. Soundcore firmware may retain recordings on the device.
Input gain changes apply immediately.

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
onboarding, automatic bridge activation, and driver and helper setup. On an isolated Mac, verify live
microphone selection and audio in a receiving app, reconnect without replay,
shortcut release, remote gestures, helper registration, driver loading and
the unchanged default input.

[MIT license](LICENSE) · [Third-party notices](macos/THIRD_PARTY_NOTICES.md)
