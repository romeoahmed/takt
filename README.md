# Takt

_Every frame in time._

Takt is a local media player for Apple silicon Macs running macOS 27 or
later. It plays AV1, HDR10 and HLG video, renders embedded and external
subtitles, and shows album artwork for music. Each window has its own
playlist and publishes a Now Playing session.

## Play a file

Drop files onto a window or press **⌘O**. Click the picture to focus it.
Press **Space** to play or pause, **←** or **→** to seek five seconds,
and **,** or **.** to step one frame. Hover over the timeline to preview
a scene. Press **⌘J** to enter a time or a relative offset.

[Player controls](docs/experience.md) · [Supported formats](docs/playback.md#local-formats) · [Video and subtitles](docs/rendering.md)

## Run from source

Install the [build tools](AGENTS.md#build-and-test) and run
`./scripts/build-media.zsh`. Open `Takt.xcodeproj` in Xcode 27.2, select
**Takt** and **My Mac**, then choose **Product → Run**.

[Development and testing](docs/development.md) · [Mozilla Public License 2.0](LICENSE)
