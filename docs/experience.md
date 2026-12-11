# Mac player design

## Window and playlist

Use **Open With → Takt** in Finder, press **⌘O**, or drop files on a window.
Opening files replaces that window’s playlist. **⇧⌘O** appends files. Select
a row to play it, drag to reorder, or press Delete to remove it. At the
natural end of an item, the next starts at zero. The final item offers Replay.
Use the toolbar or View menu to toggle the sidebar and file inspector.
**⌃⌘I** toggles the inspector. While the playlist has focus, Up and Down
select successive items.
[Sidebar commands](https://developer.apple.com/documentation/swiftui/sidebarcommands) · [Inspector commands](https://developer.apple.com/documentation/swiftui/inspectorcommands)

Video fits its display aspect ratio in a resizable window. Choose
**View → Enter Full Screen** for native full screen. With the canvas
focused, Escape returns to the window. Play/Pause, elapsed time, the
scrubber and volume float over video in a dark-tinted regular
Liquid Glass capsule. Volume opens a popover that Escape dismisses.
Setting the slider to zero mutes playback. Unmute restores the last
audible level, and raising the slider sets a new one. Audio-only files
show their title and cover art, or a waveform when artwork is missing.

Controls recede after three idle seconds of video playback. Moving the pointer
or navigating to the controls reveals them. They stay visible while paused,
scrubbing, using the volume popover, tracking a menu or using VoiceOver.
Dragging the scrubber previews the target time. Releasing it seeks and keeps
the current play or pause state. Reduce Motion disables the fade.
[Playing video](https://developer.apple.com/design/human-interface-guidelines/playing-video) · [Materials](https://developer.apple.com/design/human-interface-guidelines/materials) · [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)

## Keyboard and media controls

Click the picture or the audio canvas to focus it. **Space** then toggles
playback and **←/→** seek five seconds. Buttons and sliders keep their
native keyboard behavior. VoiceOver reads elapsed time and duration in
words and can adjust the scrubber. The Playback menu offers transport,
speed, mute and playlist navigation.
**⌘←/⌘→** seek from anywhere in the focused player window. Speed changes
the synchronizer rate and the audio renderer handles pitch and volume.
[Mac player shortcuts](https://developer.apple.com/documentation/avkit/avplayerview)

**⌘N** opens another window. Menu commands follow the focused window, and
**⌘O** opens a window and its Open panel when the last window has closed.
Each player window publishes a Now Playing session with its title, duration,
transport commands and timestamped playback state. Starting playback requests
application-primary status. Focusing another window or advancing a playlist
leaves that choice intact.
[Publishing media sessions](https://developer.apple.com/documentation/nowplaying/publishing-media-sessions)

## Resume

Takt saves the position on pause and seek, and when a playing file is
replaced or its window closes. Quitting saves active playback. Windows
share one position per file. Closing a paused window preserves a newer
position saved by another window.
Reopening a file with a saved position restores it paused. Returning to
the beginning or reaching the end clears that position. Restored windows
recover their playlists. A fresh launch without restored windows reopens
the last file paused.

Each file has a read-only security-scoped bookmark. If the file moves, Takt
uses the resolved location and attempts to renew the bookmark.
**Locate File…** reconnects a missing item and preserves its saved position.
[Sandbox file access](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)

When track and subtitle selection arrive, put them in the Playback menu and
check that two lines of subtitles remain legible above the visible controls.

## App icon direction

A single folded strip forms a right-facing play wedge. Cut a wide vertical
notch into its lower edge, just left of center, like a beat marked on a
timeline. Keep the notch open enough to read in silhouette. Start with an
ink-blue field, a warm ivory face and a small vermilion fold at the cut.

Use Apple's Mac icon grid on a 1024 × 1024 canvas. Export the face and fold
as separate SVG shapes with transparent surrounds. Give them separate
foreground groups in Icon Composer, set the background there and let the
system supply masking and lighting. Preview macOS default, dark and mono
appearances, including clear and tinted variants. Check the mark at 16 and
32 points against light and dark Finder backgrounds and in the Dock. If the
notch fills in, widen it before adjusting the material.
[App icon design](https://developer.apple.com/design/human-interface-guidelines/app-icons) · [Apple Design Resources](https://developer.apple.com/design/resources/)

Save the finished artwork as `Takt/AppIcon.icon` beside `Assets.xcassets`
and include it in the Takt target. Use the existing app icon name
(`AppIcon`) and remove the empty `AppIcon.appiconset` when the layered icon
is in place. Inspect the built app in Finder and the Dock.
[Icon Composer and Xcode](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer)
