# VibeBridge for macOS

Build a hardware bridge for third-party apps. Keep speech recognition, provider
credentials, personal profiles, Computer Use and vvhisper updates out of this repo.
Use SwiftPM on Apple Silicon, macOS 27. Preserve verified device reconnect,
model-specific audio handling, release tails and gain. Never change the system
default microphone. Capture only on explicit user action. Never log audio or secrets.

Protect the existing installed vvhisper development app, permissions, preferences,
pairings and driver. Do not install or run a competing bridge alongside vvhisper.
Do not launch a repo build on this Mac. Test with isolated unit tests and signed
bundle validation. Keep a single-instance guard before starting hardware managers.
Use Haolin Fei, team Q9MD524YL5, for development signing. No public release or
driver installation without a separate request.
