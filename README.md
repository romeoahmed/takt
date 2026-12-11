# Takt

_Every frame in time._

Takt is a native media player for Apple silicon Macs running macOS 27.0 or
later. It plays local MP4 and QuickTime files with 8-bit SDR H.264 (4:2:0)
video, AAC audio, or both. H.264 uses VideoToolbox when available and
falls back to software decoding.

Drop files onto a window or open them with **⌘O**. With the player canvas
focused, press **Space** to play or pause and **←/→** to seek five seconds.
Each window has its own playlist. Reopening an unfinished file restores
your position. Try the
[four-second test movie](TaktTests/Sync.mp4).

To build from source, use Xcode 27.2 with the Metal Toolchain installed.
Run `./scripts/build-ffmpeg.sh` from the repository root, then open
`Takt.xcodeproj`, select the **Takt** scheme and choose **Product → Run**.

[Mac player and icon design](docs/experience.md) · [Playback](docs/playback.md) · [Video and subtitles](docs/rendering.md) · [Development](docs/development.md)

Licensed under the [Mozilla Public License 2.0](LICENSE).
