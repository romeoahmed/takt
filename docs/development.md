# Developing Takt

Use the **Takt** scheme with **My Mac** as the destination. Xcode 27.2
supplies the macOS 27.2 SDK and Swift 6.4 compiler. The IDE, `xcodebuild`
and Apple's Xcode MCP tools use the same native project.
[Build and test](../AGENTS.md#build-and-test) · [Xcode tools for agents](https://developer.apple.com/documentation/xcode/giving-external-agents-access-to-xcode)

## Playback fixtures and tests

| Fixture                                   | What to look for                                                                                                                                                                                                            |
| ----------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [Sync.mp4](../TaktTests/Sync.mp4)         | Four seconds of H.264 at 25 fps and mono AAC at 48 kHz. The 240 × 180 image has a 4:3 pixel aspect ratio and displays at 16:9. At 1, 2 and 3 seconds, the color bars turn white for one frame as a 10 ms, 1 kHz tone plays. |
| [Aperture.mov](../TaktTests/Aperture.mov) | One frame from the same clip. A 192 × 144 clean aperture, the pixel aspect ratio and a 90° rotation produce a 144 × 256 picture.                                                                                            |

The decoder tests exercise VideoToolbox and software decoding, check the
decoded PCM tone onsets against the flashes to within 2 ms, and seek into
a flash to verify both the picture and the first retained audio sample.
To check output on a display and speakers, play the clip, pause, seek and
resume. Set `-TaktSoftwareDecoding YES` in the scheme's Run arguments
to force the software path. [Decoder tests](../TaktTests/TaktTests.swift)

The transport tests remux the existing tracks with AVFoundation to cover
audio-only and video-only files, delayed starts, a short AAC tail and a
longer audio-only ending. They also exercise rapid seeks, replay and
closing during preroll. The UI test uses the system Open panel and software
decoding to check paused scrubbing, displayed colors, rotation and recovery
after a bad file. [Transport tests](../TaktTests/TransportTests.swift) · [UI test](../TaktUITests/TaktUITests.swift)

## Working on playback

Use SwiftUI previews for layout changes, including long titles and missing
artwork. Pass display values into the controls so the canvas can resize
them without opening a decoder. Test keyboard focus across windows and
scrubber adjustments with VoiceOver as those controls are added.
[Previews in Xcode](https://developer.apple.com/documentation/swiftui/previews-in-xcode) · [Accessibility Inspector](https://developer.apple.com/documentation/accessibility/accessibility-inspector)

Use clips with variable frame durations or a missing final duration to
exercise frame selection. Long keyframe intervals and poorly interleaved
tracks exercise seeking and preroll. Use **Product → Profile** to measure
from the seek request to the first new picture with a signpost interval.
Inspect waiting tasks in **Swift Concurrency** and missed presents in
**Metal System Trace**. Use Metal API Validation to investigate resource
lifetime. Compare queued bytes, dropped frames and time to stop on the
same clip before tuning.
[Instruments in Xcode 27](https://developer.apple.com/videos/play/wwdc2026/258/)

## Native dependencies and distribution

Rebuild FFmpeg when its version or configuration changes. The
[build script](../scripts/build-ffmpeg.sh) verifies the FFmpeg 9.1 archive,
builds arm64 shared libraries for macOS 27.0 and stages the headers, dylibs and
LGPL notice in `build/ffmpeg/`, replacing the directory atomically on rebuilds.
The build enables the local `file` protocol, MOV/MP4 demuxer, H.264 and AAC
decoders, and VideoToolbox. Networking is disabled. Software video upload
uses libswscale, and PCM conversion uses libswresample. Swift imports the
public headers through CFFmpeg. Keep C helpers for macros, callbacks and
pointer-array arguments that Swift cannot express directly.

Add dav1d for AV1 software decoding and libass 0.17.5 for text subtitles with
their first playback fixtures. Keep source versions, build options and the
deployment target in the build script, using the upstream build tools and a
project-local staging prefix.
[FFmpeg configuration](https://github.com/FFmpeg/FFmpeg/blob/n9.1/configure) · [libass build options](https://github.com/libass/libass/blob/0.17.5/configure.ac)

Xcode embeds and signs the dylibs in `Takt.app/Contents/Frameworks`.
Their `@rpath` install names resolve through `@executable_path/../Frameworks`.
Use Debug for standalone testing with **Sign to Run Locally**. For a
hardened release, sign the app and its embedded libraries with the same
Team ID. [Library validation](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.disable-library-validation)

Inspect the archived executable and its transitive libraries with `otool -L`
and verify their signatures with `codesign`. Launch the exported app on a Mac
without the build prefix and play the fixtures. Ship Takt's MPL 2.0 license
and the bundled libraries' notices. Provide the FFmpeg source corresponding
to the shipped binaries and the instructions used to build them.
[Apple bundle layout](https://developer.apple.com/documentation/bundleresources/placing-content-in-a-bundle) · [FFmpeg distribution guidance](https://ffmpeg.org/legal.html)
