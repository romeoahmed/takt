# Takt

_Every frame in time._

Takt is a native player for local video and audio on Apple silicon Macs
running macOS 27.0 or later. It supports AV1 hardware and software decoding,
HDR10 and HLG video, and embedded or external subtitles.
[Supported formats](docs/playback.md#local-formats) · [Video and subtitles](docs/rendering.md)

Drop files onto a window or press **⌘O**. With the player canvas focused,
press **Space** to play or pause and **←/→** to seek five seconds. Each
window has its own playlist. Reopening a file with a saved position
restores it paused. [Player controls](docs/experience.md)

To run from source, build the native libraries with `./scripts/build-media.zsh`,
then open `Takt.xcodeproj` in Xcode 27.2, select **Takt** and choose
**Product → Run**. [Build prerequisites](AGENTS.md#build-and-test) · [Sample media and tests](docs/development.md#playback-fixtures-and-tests)

Licensed under the [Mozilla Public License 2.0](LICENSE).
