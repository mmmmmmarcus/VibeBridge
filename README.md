# VibeBridge 0.1.0

VibeBridge is a menu-bar app for Apple Silicon Macs running macOS 27 or later.
It connects a Siri Remote or Soundcore Work to a virtual microphone, maps
remote buttons to shortcuts, and accepts typed Computer Use commands.
For speech recognition and transcription, use a separate voice app.

VibeBridge uses the original Mac app snapshot `bf99473` as its reference.
It has its own app identity, preferences, Keychain entry and privileged helper.
A shared lock prevents both apps from controlling the same devices at once.

## Using the bridge

The first launch shows Welcome and Permissions. Grant only the permissions
you need. To revisit these screens, choose **Settings → About → Open Guide…**.
Pair devices and configure shortcuts in their individual Settings panes.

1. On an isolated test Mac, quit the original Mac app before opening VibeBridge.
   Click the bridge icon in the menu bar and choose **Settings…**. Each remote
   family and Soundcore Work have separate input gain and release buffer settings.
2. If no supported virtual microphone is available, choose **Install Virtual
   Microphone…** from the menu or **Install Driver…** in Settings. Complete
   the included macOS installer with administrator approval. If the device
   does not appear after installation, restart the Mac. The installer does
   not interrupt system audio or start capture.
3. Select the microphone shown in the menu in your receiving app. VibeBridge
   prefers **VibeBridge** and falls back only to **BlackHole 2ch**. It never
   changes the system default microphone. Apps that only use the system
   default may be incompatible.
4. Start one source at a time. **About → Open Diagnostics…** shows the
   connection, selected output, helper state and an optional eight-second
   Soundcore test. The test keeps audio in memory.

### Soundcore Work

Under **Soundcore Work**, choose **Find Soundcore Work**, wake the device,
approve Bluetooth access and connect. Only a previously verified device can
reconnect automatically. Reconnecting leaves the microphone off.

Turn on **Use as Virtual Microphone** to stream continuously until stopped
or disconnected. For shorter sessions, hold the talk control and release
to finish, or tap once for hands-free and again to finish. Leaving the pane
stops that talk control. Start the receiving app's voice input separately.
Soundcore firmware may retain recordings on the device.

### Siri Remote

Pair the remote in macOS Bluetooth settings. Choose **Glass** or
**Aluminum** in Settings. Grant Input Monitoring for remote events and
Accessibility for shortcuts and cursor control. Click the labels around the
3D model to choose actions for General or a particular app. Switch between
**Normal** and **Advanced** to edit the two sets of controls. Mute opens
the Advanced Menu on Aluminum. Play/Pause opens it on Glass.

In **Settings → About → Siri Remote Microphone**, follow the button from
**Install Driver…** to **Set Up Helper**. Steps that are already complete
are skipped. Approve VibeBridge in **Login Items & Extensions** if prompted.
Return to the app, choose **Start…** and hold Siri to stream. Match your
receiving app's shortcut to Space, Right Option or Right Command, or select
**Audio only**. Choose **Stop** to end the helper session.

The microphone and touch gestures require a working Apple PacketLogger
setup with live local Bluetooth capture, Apple's PacketLoggerHelper,
Bluetooth debug capture and local packet priority 3. The helper checks
for Apple-signed PacketLogger.app in
`/Applications/Additional Tools for Xcode/Hardware` or `/Applications`.
VibeBridge does not install Apple's components or change Bluetooth debug
settings. Enabling Siri allows the helper to process **system-wide Bluetooth
traffic** in memory. Only parsed voice, button and touch events reach the
app. VibeBridge never saves packet traces or audio clips.

### Computer Use

Open **Computer Use** from the menu bar, press Play/Pause on Aluminum,
or double-press Siri. Type a command and submit with Return, Send or remote
Select. Use Stop to cancel a running command. The microphone never submits
a command automatically.

Direct app and URL commands can run locally. Model-assisted tasks require
an OpenRouter key in **Settings → Computer Use**. Saving the key stores it
in the macOS Keychain under VibeBridge's own service. No credentials are
bundled. With a key configured, commands, candidate labels, app accessibility
snapshots and tool results may be sent to OpenRouter. The bundled
`agent-desktop` tools can act on the Mac using Accessibility.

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
onboarding, driver and helper setup, and Computer Use routing with mocked
responses. On an isolated Mac, verify live microphone selection and audio
in a receiving app, reconnect without replay, shortcut release, remote
gestures, helper registration, driver loading, Computer Use and the
unchanged default input.

[MIT license](LICENSE) · [Third-party notices](macos/THIRD_PARTY_NOTICES.md)
