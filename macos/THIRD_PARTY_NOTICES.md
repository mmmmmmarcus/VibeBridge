# Third-party notices

## Soundcore Work BLE interoperability

The native BLE protocol implementation follows [tacshi/Soundcore](https://github.com/tacshi/Soundcore), licensed under MIT by Rocky Shi.

```text
MIT License

Copyright (c) 2026 Rocky Shi

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Optional VibeBridgeAudio.driver

The separately built loopback driver is BlackHole by Existential Audio Inc.,
under the GNU General Public License v3.0. VibeBridge ships it in a standalone
installer and does not link against it.
[build_audio_driver.sh](build_audio_driver.sh) pins upstream revision
[ffcb744](https://github.com/ExistentialAudio/BlackHole/tree/ffcb74433fbcf8c8ca5c736677c1a4864384dc09)
and supplies build settings for a two-channel VibeBridge device, bundle ID,
manufacturer, Apple Silicon and macOS 27. The script preserves the original
source and license in BlackHole-source.tar.gz. The archive and build script
ship in Contents/Resources/AudioDriverSource next to the installer. Keep
the matching source, license and build script with any driver distribution.

## DJI Mic Mini

The Bluetooth, USB, gestures, shortcut handling, practice
model and tests in App/DJI, App/Resources/DJIPractice, DJIProtocol,
Tests/DJITests and Tests/RadioFixtures are adapted from
[Misakago/dji-vibe-mic](https://github.com/Misakago/dji-vibe-mic/tree/489cf9e89ef4b862ee30d209efa4cc8e6e625ce2).
VibeBridge uses only the DJI button controls. DJI trademarks belong
to their owners. This is an independent project. Button report fixtures
reference [jtc268](https://github.com/jtc268/dji-mic-mini-action-button) and
[MicFlow](https://github.com/Lucas-learner/MicFlow).

```text
MIT License

Copyright (c) 2026 Misakago

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
