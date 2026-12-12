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
`brew install ffmpeg-full gpac`. Xcode generates the fixtures. UI tests
use real windows and the system Open panel.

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

Use Xcode's clang-format for C headers and Metal shaders. It formats
`.metal` with its C++ parser. [Project style](.clang-format)

```sh
xcrun clang-format -i Native/*.h Takt/*.h Takt/*.metal
xcrun clang-format --dry-run --Werror Native/*.h Takt/*.h Takt/*.metal
```

After editing project settings or property lists, format the project
and keep the source plists in XML.

```sh
xcrun xcprojformatter --update Takt.xcodeproj
plutil -convert xml1 Takt-Info.plist Takt.xcodeproj/xcshareddata/IDETemplateMacros.plist
plutil -lint Takt-Info.plist Takt.xcodeproj/xcshareddata/IDETemplateMacros.plist
```

## Project conventions

- Put app sources in `Takt/`, Swift Testing cases in `TaktTests/` and XCTest
  UI cases in `TaktUITests/`. Xcode picks up files in these synchronized
  folders.
- Use the three-line MPL 2.0 header for Swift files. Xcode expands the
  shared [file header](Takt.xcodeproj/xcshareddata/IDETemplateMacros.plist).
- Introduce dependencies and abstractions with their first concrete use.
- Check media APIs against the installed SDK and pinned upstream
  source. See [fixtures, profiling and native libraries](docs/development.md).
