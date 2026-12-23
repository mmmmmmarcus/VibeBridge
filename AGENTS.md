# VibeBridge for macOS

Build a hardware bridge for third-party apps. Keep speech recognition, provider
credentials, personal profiles and legacy app updates out of this repo.
Keep task automation and model integrations out of the app.
Use SwiftPM on Apple Silicon, macOS 27. Preserve verified device reconnect,
model-specific audio handling, release tails and gain. Never change the system
default microphone. Run the Siri bridge automatically only while a paired Siri
Remote is connected. Require holding Siri for remote voice input. Route verified
Soundcore Work connections automatically to the same virtual microphone.
Never log audio or secrets.

Protect the installed development app (`com.viberemote.app`), its permissions,
preferences, pairings and `VibeRemoteAudio.driver`. Do not install or run
a competing bridge alongside that app.
Do not launch a repo build on this Mac. Test with isolated unit tests and signed
bundle validation. Keep a single-instance guard before starting hardware managers.
Use Haolin Fei, team Q9MD524YL5, for development signing. No public release or
driver installation without a separate request.
