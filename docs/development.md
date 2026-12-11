# Developing Takt

Use the **Takt** scheme with **My Mac** as the destination. Xcode 27.2
supplies the macOS 27.2 SDK and Swift 6.4 compiler. Takt builds in Swift 6
language mode and targets macOS 27.0 on arm64. Use the same project with
Apple's Xcode MCP tools or run the commands in the repository guide.
[Build and test](../AGENTS.md#build-and-test) ·
[Xcode 27.2 release notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-27_2-release-notes) · [Xcode tools for agents](https://developer.apple.com/documentation/xcode/giving-external-agents-access-to-xcode)

## Previewing and testing playback

Use a parameterized SwiftUI `#Preview` to lay out the same transport controls
for a paused movie with a long title and an audio track with no artwork.
Pass display values directly so changing the window size in the canvas
doesn't open a decoder. Run the app to judge scrubbing, audio and HDR output.
[Previews in Xcode](https://developer.apple.com/documentation/swiftui/previews-in-xcode)

Use a short H.264/AAC clip with a flash and a simultaneous click at several
known times. Record those times with the fixture. Display its first decoded
frame, then play the clip with hardware and software video decoding. Check
sync at startup, after seeking and near the end. For a paused seek, verify
the displayed frame first, then resume to check sync.

| Question                                                             | Where to check it                                                                                                                                                                                                                |
| -------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Which frame covers this timestamp? Which PCM sample survives a seek? | Parameterized Swift Testing cases with track offsets, reordered frames, variable durations and an unknown final duration.                                                                                                        |
| Does the player make progress and finish?                            | Short real files with only audio or video, unequal track endings, long keyframe intervals and poor interleaving. Seek into the audio-only tail and close during preroll.                                                         |
| Does the command reach the right window?                             | XCTest UI tests for Open, keyboard transport and focus across two windows. Check the scrubber with VoiceOver and Accessibility Inspector.                                                                                        |
| Does a new format look right?                                        | Add fixtures with the feature. Compare SDR, HDR10 and HLG with AVFoundation on the same display. Check black level, reference white, highlights and subtitle brightness. Exercise AV1 fallback and seek into an active subtitle. |

[Swift Testing parameters](https://developer.apple.com/documentation/testing/parameterizedtesting) · [Accessibility Inspector](https://developer.apple.com/documentation/accessibility/accessibility-inspector)

Use **Product → Profile** for a repeatable hitch or slow seek. Mark the seek
request and first new picture with an Instruments signpost interval. Inspect
**Swift Concurrency** for waiting producers and **Metal System Trace** for
missed presents or GPU stalls. Enable Metal API Validation while debugging
submission and resource lifetime. Compare queued bytes, dropped frames and
time to stop on the same clip before tuning buffer sizes.
[Instruments in Xcode 27](https://developer.apple.com/videos/play/wwdc2026/258/)

## Native dependencies and distribution

Build FFmpeg 9.1 as shared libraries with VideoToolbox and local file input.
Disable networking and enable only the `file` protocol
(`--disable-network --disable-protocols --enable-protocol=file`). Add dav1d
for AV1 software decoding and libass 0.17.5 for text subtitles with their
first playback fixtures. Keep source versions, build options and the
deployment target in the build script. Use the upstream build tools and a
project-local staging prefix for all bundled libraries. Import public headers
through Clang modules. A small C helper is appropriate for a macro or
callback Swift cannot import.
[FFmpeg configuration](https://github.com/FFmpeg/FFmpeg/blob/n9.1/configure) · [libass build options](https://github.com/libass/libass/blob/0.17.5/configure.ac)

Let Xcode link, embed and sign the dylibs in `Takt.app/Contents/Frameworks`.
Use `@rpath` install names and the app's
`@executable_path/../Frameworks` runpath. Inspect the archived executable
and its transitive libraries with `otool -L` and verify their signatures
with `codesign`. Launch the exported app on a Mac without the build prefix.
Distribute the LGPL configuration of FFmpeg with its corresponding source,
build instructions and license notices. Include the notices for the other
bundled libraries alongside Takt's MPL 2.0 license.
[Apple bundle layout](https://developer.apple.com/documentation/bundleresources/placing-content-in-a-bundle) · [FFmpeg distribution guidance](https://ffmpeg.org/legal.html)
