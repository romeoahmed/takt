# Takt

_Every frame in time._

Takt is a local media player in development for macOS. Open an 8-bit SDR
H.264 (4:2:0) movie in MP4 or QuickTime format with **File → Open File…** (⌘O) to
see its first frame. Synchronized audio and video playback is the next milestone.

On an Apple silicon Mac running macOS 27.0 or later, use Xcode 27.2 with
the Metal Toolchain installed. From the repository root, run
`./scripts/build-ffmpeg.sh` once. Open `Takt.xcodeproj`, select **Takt**
and choose **Product → Run**. Try the [four-second test movie](TaktTests/Sync.mp4).

[Mac player and icon design](docs/experience.md) · [Playback](docs/playback.md) · [Video and subtitles](docs/rendering.md) · [Development](docs/development.md)

Licensed under the [Mozilla Public License 2.0](LICENSE).
