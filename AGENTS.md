# Working on Takt

Use the native `Takt.xcodeproj` with Xcode 27.2. The SwiftUI app targets
macOS 27.0 on arm64 and uses Swift 6 language mode, Approachable Concurrency
and nonisolated default actor isolation. Run commands from the repository
root on an Apple silicon Mac.

## Build and test

Install Meson, Ninja and pkg-config (`brew install meson ninja pkgconf`).
On a fresh checkout, run `./scripts/build-media.zsh`. If Xcode needs the
Metal Toolchain, run `xcodebuild -downloadComponent MetalToolchain`.
For tests, also run `brew install ffmpeg-full gpac`. Xcode generates the
sample media. UI tests use real windows and the system Open panel.

```sh
xcodebuild -project Takt.xcodeproj -scheme Takt -destination 'platform=macOS,arch=arm64' build
xcodebuild -project Takt.xcodeproj -scheme Takt -destination 'platform=macOS,arch=arm64' test
```

## Formatting

Use Xcode's toolchain defaults for Swift. Format app and test sources
and run strict lint after Swift changes. [Project configuration](.swift-format)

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

Format the Xcode project with `xcprojformatter`. Use XML for the source
Info.plist and shared file template macros.

```sh
xcrun xcprojformatter --update Takt.xcodeproj
plutil -convert xml1 Takt-Info.plist Takt.xcodeproj/xcshareddata/IDETemplateMacros.plist
```

## Project conventions

- Put app sources in `Takt/`, Swift Testing cases in `TaktTests/`, and XCTest UI cases in `TaktUITests/`. Xcode picks up files in these synchronized folders.
- Use the project's three-line MPL 2.0 header for Swift files. Xcode's file templates expand the shared [file header](Takt.xcodeproj/xcshareddata/IDETemplateMacros.plist).
- Add a dependency or abstraction with its first concrete use. Check media API contracts against the installed SDK and pinned upstream source. [Fixtures, profiling and native libraries](docs/development.md)
