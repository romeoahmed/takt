# Takt

_Every frame in time._

Takt plays local video and audio on Apple silicon Macs running macOS 27
or later. It supports AV1, HDR10, HLG, embedded and external subtitles,
and album artwork. Each window has its own playlist and Now Playing
session.

## Play a file

Drop files onto a window or press **⌘O**. Recent files with a saved
position reopen paused where you left off.

Click the picture to focus it. Press **Space** to play or pause, **←**
or **→** to seek five seconds, and **,** or **.** to step one frame.
Hover over the timeline to preview a scene. Press **⌘J** to enter a time
like `1:23` or an offset like `−15`. Double-click the video for full screen.

Use **View → Video Quality** to change the scaling method and **⌥⌘B** to
compare it with Standard. Press **⌃⌘I** for file details or **⇧⌘I** for
live playback statistics. Right-click the picture to copy the full frame
as an sRGB PNG with or without subtitles.

[Player controls](docs/experience.md) · [Supported formats](docs/playback.md#local-formats) · [Video and subtitles](docs/rendering.md)

## Run from source

Install the [build tools](AGENTS.md#build-and-test) and run
`./scripts/build-media.zsh`. Open `Takt.xcodeproj` in Xcode 27.2, select
**Takt** and **My Mac**, then choose **Product → Run**.

[Development and testing](docs/development.md) · [Mozilla Public License 2.0](LICENSE)
