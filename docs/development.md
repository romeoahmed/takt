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

| Fixture                 | What to check                                                                                                                                                                                                               |
| ----------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Orbit.mp4`             | Four seconds of H.264 and mono AAC. The 1440 × 1080 raster displays at 1920 × 1080. At 1, 2 and 3 s, a one-frame flash coincides with a 10 ms, 1 kHz tone. A counter and two color marks show frame number and orientation. |
| `Peak.mp4`              | HEVC Main 10, HDR10 and one four-second GOP. A centered 1888 × 1062 clean aperture and 90° rotation produce a 1062 × 1888 portrait picture.                                                                                 |
| `Transit.mkv`           | AV1 HLG at 1080p. Mono Opus carries 440 Hz. Stereo FLAC carries 880 Hz on the left and 660 Hz on the right. Chapter two begins at 2 s during the SubRip, PGS and VobSub cues. Both bitmap tracks use the same source.       |
| `Sparse.webm`           | Three 12-bit 4:4:4 AV1 frames at 0, 1 and 2 s. Each sample lasts 40 ms. Seek into a gap to check frame selection and Vorbis preroll.                                                                                        |
| `Seek.mpg`, `Seek.m2ts` | MPEG-1/MP2 program stream and MPEG-2/AC-3 transport stream. Both have reordered frames and a nonzero start. The program stream has a DVD subtitle with no declared canvas.                                                  |

### Automated coverage

- [Reader](../TaktTests/MediaReaderTests.swift) and [format](../TaktTests/MediaFormatTests.swift)
  tests compare flash and tone timestamps within 2 ms on both H.264 paths.
  They also check audio channels after track changes, 10-bit luma codes
  and HDR metadata.
- [Playback](../TaktTests/PlaybackTests.swift) tests remux Orbit tracks to
  vary start and end times and isolate audio or video. [Subtitle tests](../TaktTests/SubtitleTests.swift)
  measure glyph widths, bitmap placement and caption clearance after cropping.
- [Viewing tests](../TaktTests/ViewingTests.swift) check long-GOP refinement,
  thumbnail reuse at frame boundaries and EOF, HDR patch order, stepping,
  audio offsets, time entry, window sizing and presentation statistics.
- [Window tests](../TaktTests/PlayerWindowTests.swift) exercise playlists,
  file access, resume and Now Playing. They embed a frame from Orbit in a
  temporary M4A to check artwork and tags. Keep these tests serial because
  autoplaying windows can claim the same app-wide primary session.
  [Swift Testing parallelization](https://developer.apple.com/documentation/testing/parallelization)
- [UI tests](../TaktUITests/PlayerJourneyTests.swift) cover playback and
  full screen, playlist navigation and error recovery, track and chapter
  selection, and multiwindow restoration. They use English labels, real
  Open panels and system accessibility audits.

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
- **Audio artwork.** Open a track with the back cover stored before the
  front cover. Check the front cover, title and artist in the player and
  Control Center. Resize the window and switch to a file without artwork.
- **Accessibility.** Use the audio preview to check a long title without
  artwork. In the app, inspect the controls over bright and dark scenes with
  Increase Contrast and Reduce Transparency. Adjust the scrubber with VoiceOver
  and listen for the new position. [Preview](../Takt/AudioCanvas.swift) · [Accessibility Inspector](https://developer.apple.com/documentation/accessibility/accessibility-inspector)
- **Presentation.** Pan and zoom `Peak.mp4`, then compare Fit and Fill with
  plain text and authored subtitles. Move the window between displays,
  enter and leave both full-screen modes and change the active window.
  Check that Float on Top resumes after leaving full screen and that
  hiding controls leaves the visible video rectangle unchanged. Try a
  slider drag with Escape during playback and while paused. Check that
  cancellation preserves the position and the previous play state.

### Profile a change

Choose **Product → Profile** and use the same clip before and after each
change. Include variable frame durations, long keyframe intervals and
poorly interleaved tracks. Compare queue depth, dropped frames and time
to stop.

- In **SwiftUI**, compare view updates with the controls visible and
  hidden. [SwiftUI performance](https://developer.apple.com/documentation/xcode/understanding-and-improving-swiftui-performance)
- In **Swift Concurrency**, inspect waiting tasks. Measure a seek from
  the request to the first new picture.
- In **Metal System Trace**, check missed presentations and compare
  uploads for a held cue, an animated caption and a pan across a bitmap.
  Enable Metal API Validation separately to check resource lifetimes.

[Instruments in Xcode 27](https://developer.apple.com/videos/play/wwdc2026/258/)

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
