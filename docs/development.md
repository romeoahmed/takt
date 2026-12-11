# Developing Takt

Use the **Takt** scheme with **My Mac** as the destination. Xcode 27.2
supplies the macOS 27.2 SDK and Swift 6.4 compiler. The IDE, `xcodebuild`
and Apple's Xcode MCP tools use the same project.
[Build and test](../AGENTS.md#build-and-test) · [Xcode tools for agents](https://developer.apple.com/documentation/xcode/giving-external-agents-access-to-xcode)

## Native media libraries

`./scripts/build-media.zsh` verifies the pinned source archives in
`build/downloads/` and builds arm64 shared libraries for macOS 27.0.
It installs the headers, ABI-versioned dylibs and license notices together
in `build/media/`. A failed build leaves the previous installation available.
When the recipe and tool versions match, the script verifies the installed
files and reuses them. Pass `--force` to rebuild from the cached archives.
[Build script](../scripts/build-media.zsh)

FFmpeg demuxes local files, decodes audio and video, scales pictures and
converts audio to PCM. Its only enabled protocol is `file`. dav1d provides
software AV1 decoding. libass uses FreeType, FriBidi, HarfBuzz and
libunibreak for subtitles, with system font discovery through Core Text.
Swift imports `CFFmpeg` and `CLibass`. Keep C helpers for macros, callbacks
and pointer arrays that Swift cannot express directly.
[Module map](../Native/module.modulemap) · [FFmpeg configuration](https://github.com/FFmpeg/FFmpeg/blob/n9.1/configure) · [libass build guidance](https://github.com/libass/libass/blob/0.17.5/README.md#building)

## Playback fixtures and tests

Both test bundles depend on the **Test Media** target. Xcode generates six
clips in `TestMedia/` under the build products and copies each bundle's
declared resources. To play the clips yourself, run
`./scripts/generate-fixtures.zsh` and open them from `build/fixtures/`.
The generator reads the chapter map, caption and bitmap cue from
`Fixtures/`. The ASS glyph-width script goes directly into the unit test
bundle. [Generator](../scripts/generate-fixtures.zsh) · [Fixture inputs](../Fixtures)

| Fixture                 | What to look for                                                                                                                                                                                                          |
| ----------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Orbit.mp4`             | Four seconds of H.264 and mono AAC. The 1440 × 1080 raster displays at 1920 × 1080. A frame counter and two color marks show time and orientation. At 1, 2 and 3 s, a one-frame flash coincides with a 10 ms, 1 kHz tone. |
| `Peak.mp4`              | HEVC Main 10 with HDR10 mastering-display and content-light metadata. A centered 1888 × 1062 clean aperture and a 90° rotation produce a 1062 × 1888 portrait picture.                                                    |
| `Transit.mkv`           | 1080p AV1 HLG with mono Opus (440 Hz) and stereo FLAC (880 Hz left, 660 Hz right). The second chapter starts at 2 s, inside the SubRip, PGS and VobSub cues. Both bitmap tracks come from the same PGS cue.               |
| `Sparse.webm`           | Three 12-bit 4:4:4 AV1 pictures at 0, 1 and 2 s, each with a 40 ms sample duration. Seeking into a gap exercises picture selection and Vorbis preroll.                                                                    |
| `Seek.mpg`, `Seek.m2ts` | MPEG-1/MP2 program stream and MPEG-2/AC-3 transport stream. Both have reordered pictures and nonzero starts. The program stream includes a DVD subtitle without a declared canvas.                                        |

Reader tests compare decoded flash and tone timestamps within 2 ms on both
H.264 decode paths. Playback tests remux tracks from the same clip to cover
audio-only and video-only playback, delayed starts and unequal endings.
Format tests check PCM timing and channel content across audio track switches,
10-bit luma reference values and HDR metadata. Subtitle tests measure glyph
width on portrait and anamorphic pictures and check bitmap placement.
[Media reader](../TaktTests/MediaReaderTests.swift) · [Playback](../TaktTests/PlaybackTests.swift) · [Formats](../TaktTests/MediaFormatTests.swift) · [Subtitles](../TaktTests/SubtitleTests.swift)

Window tests cover playlist edits, mixed media and subtitle drops, resume,
bookmark relocation and Now Playing ownership. UI tests exercise the Open
panel, keyboard focus, accessibility actions and contrast, full screen,
track selection and commands across windows.
[Window tests](../TaktTests/PlayerWindowTests.swift) · [Player journeys](../TaktUITests/PlayerJourneyTests.swift)

## Manual checks and profiling

- **Sync and audio output.** Play, pause and seek in `Orbit.mp4` with speakers.
  Use `-TaktSoftwareDecoding YES` in the Debug scheme's Run arguments to force
  software decoding. Switch audio output during playback and listen for sync
  after the change.
- **HDR.** Compare the four neutral patches at the top of the encoded raster
  with QuickTime Player on the same display at the same brightness. Open
  `Peak.mp4` directly. For HLG on a Mac with AV1 playback, remux the video with
  `ffmpeg -i Transit.mkv -map 0:v:0 -c copy HLG.mp4`. Compare black, graphics
  white (the third patch) and the highlight. An opaque white subtitle should
  match graphics white. [Rendering](rendering.md)
- **Accessibility.** Use the audio preview to check a long title without
  artwork. In the app, inspect the controls over bright and dark scenes with
  Increase Contrast and Reduce Transparency. Adjust the scrubber with VoiceOver
  and listen for the new position. [Preview](../Takt/PlayerView.swift) · [Accessibility Inspector](https://developer.apple.com/documentation/accessibility/accessibility-inspector)
- **Performance.** Profile variable frame durations, long keyframe intervals
  and poorly interleaved tracks. For a slow seek, instrument the interval
  from the request to the first new picture. Use **Product → Profile** to
  inspect waiting tasks in **Swift Concurrency** and missed presents in
  **Metal System Trace**. Use Metal API Validation for resource lifetime
  issues. Compare queued bytes, dropped frames and time to stop on the same
  clip before and after a change. [Instruments in Xcode 27](https://developer.apple.com/videos/play/wwdc2026/258/)

## Bundle and distribution

`INFOPLIST_FILE` points to `Takt-Info.plist` at the repository root, outside
Copy Bundle Resources. It declares the media types Takt opens from Finder
and imports types for Matroska and subtitle files. Xcode merges these
entries with generated metadata in `Takt.app/Contents/Info.plist`.
[Document types](../Takt-Info.plist) · [Xcode's Info.plist workflow](https://developer.apple.com/documentation/bundleresources/managing-your-app-s-information-property-list)

The app target enables App Sandbox, read-only access to user-selected files
and Hardened Runtime. `Takt.entitlements` adds the app-scoped bookmark
entitlement. Inspect the signed entitlements with
`codesign -d --entitlements - Takt.app`. [Entitlements](../Takt/Takt.entitlements) · [App Sandbox](https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox)

Xcode embeds and signs the dylibs in `Contents/Frameworks` and copies the
versioned notices to `Contents/Resources/Notices`. The dylibs' `@rpath`
install names resolve through `@executable_path/../Frameworks`. Update the
project references when an ABI filename changes. Use **Sign to Run Locally**
for local testing. For distribution, sign the app and its embedded libraries
with the same Team ID. [Library validation](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.disable-library-validation)

Check the archived executable and libraries with `otool -L` and verify
the exported app with `codesign --verify --deep --strict Takt.app`.
Launch it on another Apple silicon Mac and play the fixtures. Ship Takt's
MPL 2.0 license, the libraries' notices, and the corresponding source and
build instructions for the shipped LGPL libraries. Takt uses the FreeType
Project for font rendering.
[Apple bundle layout](https://developer.apple.com/documentation/bundleresources/placing-content-in-a-bundle) · [FFmpeg distribution guidance](https://ffmpeg.org/legal.html)
