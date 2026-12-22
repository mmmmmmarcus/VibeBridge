# VibeBridge 0.1.0

VibeBridge is a menu-bar utility for Apple Silicon Macs running macOS 27 or later.
It sends live audio from a Siri Remote or Soundcore Work to a virtual microphone.
Choose that microphone in the receiving app. Speech recognition, editing and
text insertion stay with the app you use.

The project began with the device code from the frozen vvhisper Mac snapshot
`bf99473`. [vvhisper](https://github.com/mmmmmmarcus/vvhisper) continues as a mobile IME.
VibeBridge has a separate app identity, preferences and privileged helper. It
shares a single-instance lock with vvhisper to prevent competing device owners.

## Using the bridge

1. On a test Mac with the signed app installed, quit vvhisper first. Open
   VibeBridge and click the waveform in the menu bar.
2. Select the input named at the top of the panel in your voice app. VibeBridge
   looks for **VibeBridge**, **vvhisper**, then **BlackHole 2ch**. It never
   changes the system default microphone. An app that only uses the system
   default may not be compatible. Typeless and Doubao IME are intended clients.
   Neither has been verified with this build.
3. Choose one source at a time. Use **Microphone settings** while idle to
   adjust gain and the release buffer independently for each device.

### Soundcore Work

Choose **Search**, wake the device, approve Bluetooth access and connect to it.
**Start microphone** streams until you stop it, even when the panel closes.
**Hold to talk** streams only for a press and its release buffer. Start the
receiving app's voice input separately. Only a previously verified device can
reconnect automatically. Reconnecting leaves the microphone off. The hardware
may retain recordings under its own recording policy.

### Siri Remote

Pair the remote in macOS Bluetooth settings. Both Black Glass and Aluminum
use the physical Siri button. Choose **Audio only** or match your receiving
app's hold shortcut to Right Option, Right Command or Space. Keyboard shortcuts
require Accessibility access and affect the frontmost app. Choose **Enable**
and approve the signed helper under Login Items & Extensions if prompted.
Hold Siri to speak. Choose **Stop** to end the Bluetooth capture session.

This first build requires an existing, working Apple PacketLogger setup with
live local Bluetooth capture, including Apple's PacketLoggerHelper, Bluetooth
debug capture and local packet priority 3. It checks for the Apple-signed
PacketLogger.app in `/Applications/Additional Tools for Xcode/Hardware` or
`/Applications`. VibeBridge does not install Apple's components or change
Bluetooth debug settings. A fresh Mac without those prerequisites can still
use Soundcore. Enabling Siri allows the helper to process **system-wide
Bluetooth traffic** in memory. It forwards parsed voice events only. The app
does not save packet traces or audio clips, contact cloud providers, or
include any credentials.

## Build and check

Use Xcode 27 and SwiftPM on Apple Silicon. The signing scripts use the
developer's personal Developer ID identity. From the repo root run

```sh
cd macos
swift test -Xswiftc -warn-concurrency -Xswiftc -strict-concurrency=complete
./build.sh
./build_audio_driver.sh  # optional, requires access to GitHub
```

The outputs are `macos/VibeBridge.app` and the separate
`macos/AudioDriver/VibeBridgeAudio.driver`. The scripts verify signing and
architecture. They do not install, launch, notarize or publish anything.
An existing compatible loopback device is sufficient. The optional driver
is a distinct BlackHole build with its own bundle ID and UID.

The test suite exercises simulated packet streams, decoding, release tails,
gain, reconnect policy, device selection and process locking. For hardware
acceptance on an isolated Mac, verify fresh audio in the receiving app, stop
and reconnect without replay, confirm shortcut release on disconnect, and
check the default input before and after. Helper registration, driver loading,
hardware streaming and third-party app compatibility still need live testing.

[MIT license](LICENSE) · [Third-party notices](macos/THIRD_PARTY_NOTICES.md)
