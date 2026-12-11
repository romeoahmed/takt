# Developing Takt

Use the **Takt** scheme with **My Mac** as the destination. Xcode 27.2
supplies the macOS 27.2 SDK and Swift 6.4 compiler. The IDE, `xcodebuild`
and Apple's Xcode MCP tools use the same native project.
[Build and test](../AGENTS.md#build-and-test) · [Xcode tools for agents](https://developer.apple.com/documentation/xcode/giving-external-agents-access-to-xcode)

## Bundle metadata and signing

`INFOPLIST_FILE` points to `Takt-Info.plist` at the repository root. It
declares Takt as an alternate viewer for MPEG-4 video, QuickTime movies
and MPEG-4 audio. Xcode merges those entries with the target’s generated
metadata in `Takt.app/Contents/Info.plist`. Keep the source plist outside
Copy Bundle Resources. [Document types](../Takt-Info.plist) · [Xcode’s Info.plist workflow](https://developer.apple.com/documentation/bundleresources/managing-your-app-s-information-property-list)

`Takt.entitlements` supplies the app-scoped bookmark entitlement at
signing. Target settings also enable App Sandbox, read-only access to
user-selected files and Hardened Runtime. Inspect the signed entitlements
with `codesign -d --entitlements - Takt.app`.
[Entitlements](../Takt/Takt.entitlements) · [App Sandbox](https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox)

## Playback fixtures and tests

| Fixture                                   | What to look for                                                                                                                                                                                                            |
| ----------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [Sync.mp4](../TaktTests/Sync.mp4)         | Four seconds of H.264 at 25 fps and mono AAC at 48 kHz. The 240 × 180 image has a 4:3 pixel aspect ratio and displays at 16:9. At 1, 2 and 3 seconds, the color bars turn white for one frame as a 10 ms, 1 kHz tone plays. |
| [Aperture.mov](../TaktTests/Aperture.mov) | One frame from the same clip. A 192 × 144 clean aperture, the pixel aspect ratio and a 90° rotation produce a 144 × 256 picture.                                                                                            |

The decoder tests exercise VideoToolbox and software decoding, check the
decoded PCM tone onsets against the flashes to within 2 ms, and seek into
a flash to verify both the picture and the first retained audio sample.
To check output on a display and speakers, play the clip, pause, seek and
resume. In a Debug build, set `-TaktSoftwareDecoding YES` in the scheme's
Run arguments to force software decoding. [Decoder tests](../TaktTests/MediaReaderTests.swift)

The playback tests remux the existing tracks with AVFoundation to cover
audio-only and video-only files, delayed starts, a short AAC tail and a
longer audio-only ending. They also exercise rapid seeks, replay and
closing during preroll. Window tests cover playlist edits, automatic advance,
bookmark relocation and resume positions shared across windows. Two live
Now Playing sessions exercise primary selection as playback moves between
windows.
[Playback tests](../TaktTests/PlaybackTests.swift) · [Window tests](../TaktTests/PlayerWindowTests.swift)

Three UI tests exercise the app through Launch Services and the Open panel.
The first checks playback controls, the inspector, full screen and the system
accessibility action and contrast audits. The second checks rotated video,
recovery from a bad file and keyboard focus across playlist and audio views.
The third quits and relaunches, then routes commands between two windows.
The suite runs the Debug app with isolated playback history and US English
menu labels and spoken times. Only the relaunch reuses existing history.
[Player journeys](../TaktUITests/PlayerJourneyTests.swift)

## Working on playback

The audio preview shows a long title without artwork and runs without a
decoder. In the app, check the floating controls over bright and dark
scenes with Increase Contrast and Reduce Transparency. With VoiceOver,
adjust the scrubber and listen for the new position.
[Audio preview](../Takt/PlayerView.swift) · [Accessibility Inspector](https://developer.apple.com/documentation/accessibility/accessibility-inspector)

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
