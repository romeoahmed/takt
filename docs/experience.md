# Mac player design

## Window and playlist

Open local media with **Open With → Takt** in Finder, **⌘O**, or a drop onto
a player window. Opening files replaces that window's playlist and selects
the first item. **⇧⌘O** appends files in selection order and skips duplicates.
A subtitle dropped onto an open video attaches to it. Drop a movie and its
subtitle together to open both.

Select a playlist row to open it, drag rows to reorder, or press Delete to
remove the selection. With the list focused, Up and Down select adjacent
items. During playback the playlist advances at the end of an item and
starts the next at zero. The last item offers Replay.

The toolbar and View menu toggle the playlist sidebar and File Details
inspector. **⌃⌘I** toggles the inspector. It shows the file, duration and
active codecs. For video it also shows display size, dynamic range and
the selected subtitle. [Sidebar commands](https://developer.apple.com/documentation/swiftui/sidebarcommands) · [Inspector commands](https://developer.apple.com/documentation/swiftui/inspectorcommands)

## Player controls

Video fits its display aspect ratio. Choose **View → Enter Full Screen**
for native full screen. Play/Pause, elapsed time, the scrubber, duration
and volume (when audio is present) sit at the bottom of the window.
Video uses a dark-tinted regular Liquid Glass capsule. Audio-only files
use regular glass and show their title with cover art or a waveform.

Video controls fade after three idle seconds. Moving the pointer or
navigating to a control reveals them. They stay visible while paused,
while a control has focus or the pointer is over the bar, and while
scrubbing, tracking a menu, adjusting volume or using VoiceOver.
Reduce Motion disables the fade. Dragging the scrubber previews the
target time. Releasing it seeks and preserves the play or pause state.
[Playing video](https://developer.apple.com/design/human-interface-guidelines/playing-video) · [Materials](https://developer.apple.com/design/human-interface-guidelines/materials)

Click the canvas to focus it. **Space** toggles playback and **←/→** seek
five seconds. Buttons and sliders keep their native keyboard behavior.
VoiceOver reads elapsed time and duration in words and adjusts the scrubber
in five-second steps. Setting volume to zero mutes playback. Unmute
restores the last audible level, and raising the slider sets a new one.
Escape dismisses the volume popover. With the canvas focused in full
screen, Escape returns to the window.
[Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)

## Menus and system media controls

The Playback menu offers transport, speed, mute and playlist navigation.
**⌘←/⌘→** seek five seconds from anywhere in the focused player window.
**⌥⌘←/⌥⌘→** select the previous or next item. **Audio Track** switches
languages or mixes. **Chapters** marks the current chapter and seeks to
the one you choose. **Subtitles** lists embedded tracks, opens an external
file and offers **Off**.

**⌘N** opens another window. After the last window closes, **⌘O** opens a
window and its Open panel. App menu commands follow the focused window.
Each open player publishes a Now Playing session with its title, duration,
available commands and timestamped playback state. Starting or resuming
playback requests application-primary status. Changing focus or advancing
the playlist preserves the primary session.
[Publishing media sessions](https://developer.apple.com/documentation/nowplaying/publishing-media-sessions)

## Resume

Takt saves one position per file on pause and seek. Replacing a playing
file, closing its window or quitting also saves its position. Closing a
paused window preserves a newer position saved by another window.
Returning to the beginning or reaching the end clears the saved position.

A file with a saved position reopens paused. Restored windows recover
their playlists. A fresh launch without a restored playlist reopens the
last file paused. A file opened from Finder at launch takes precedence.
Read-only security-scoped bookmarks let Takt resolve moved files and
renew their bookmarks. **Locate File…** reconnects a missing item and
preserves its position.
[Sandbox file access](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)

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
