# Working on Takt

Use `Takt.xcodeproj` with Xcode 27.2 on an Apple silicon Mac. Run commands
from the repository root. The app targets macOS 27.0 on arm64 and uses
Swift 6 language mode, Approachable Concurrency and nonisolated default
actor isolation.

## Build and test

Build the native libraries once per checkout. Rerun the script after
changing a library version or its build options.

```sh
brew install meson ninja pkgconf
./scripts/build-media.zsh
```

If Xcode requests the Metal toolchain, run
`xcodebuild -downloadComponent MetalToolchain`. For tests, run
`brew install ffmpeg-full gpac`. Xcode generates the fixtures. Run UI
tests in an active desktop session. Keep Takt in the foreground while
XCTest drives keyboard shortcuts and the system Open panel.

```sh
xcodebuild -project Takt.xcodeproj -scheme Takt -destination 'platform=macOS,arch=arm64' build
xcodebuild -project Takt.xcodeproj -scheme Takt -destination 'platform=macOS,arch=arm64' test
```

## Formatting

After Swift edits, format the app and both test targets, then run strict
lint with the [project configuration](.swift-format).

```sh
xcrun swift-format format --in-place --recursive Takt TaktTests TaktUITests
xcrun swift-format lint --strict --recursive Takt TaktTests TaktUITests
```

Use Xcode's clang-format with the [project style](.clang-format) for
C headers and Metal shaders. It parses `.metal` as C++.

```sh
xcrun clang-format -i Native/*.h Takt/Rendering/*.h Takt/Rendering/*.metal
xcrun clang-format --dry-run --Werror Native/*.h Takt/Rendering/*.h Takt/Rendering/*.metal
```

After editing project settings or property lists, format the project
and keep the source plists in XML.

```sh
xcrun xcprojformatter --update Takt.xcodeproj
plutil -convert xml1 Takt-Info.plist Takt.xcodeproj/xcshareddata/IDETemplateMacros.plist
plutil -lint Takt-Info.plist Takt.xcodeproj/xcshareddata/IDETemplateMacros.plist
```

To check formatting without writing to the project, run
`xcrun xcprojformatter Takt.xcodeproj | cmp - Takt.xcodeproj/project.xcproj`.
Include `Takt/Takt.entitlements` when checking changes to sandbox settings.

## Project conventions

- Under `Takt/`, use `App/` for window state and system integration,
  `Playback/` for media I/O and timing, `Rendering/` for pictures and GPU
  work, `Subtitles/` for cue layout, and `UI/` for views and controls.
  Keep resources and entitlements at the target root.
- Put Swift Testing cases in `TaktTests/` and XCTest UI journeys in
  `TaktUITests/`. Xcode synchronizes all three target folders.
- Use the three-line MPL 2.0 header for Swift files. Xcode expands the
  shared [file header](Takt.xcodeproj/xcshareddata/IDETemplateMacros.plist).
- Introduce dependencies and abstractions with their first concrete use.
- Keep interface text extractable and technical diagnostics out of the
  catalog. Check the [English export](docs/development.md#localization)
  after editing strings.
- Use SwiftUI previews for layout. Verify window behavior and contrast
  over real video in the [running app](docs/development.md#manual-checks-and-profiling).
- Check media APIs against the installed SDK and pinned upstream
  source. See [fixtures, profiling and native libraries](docs/development.md).
