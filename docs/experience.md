# Using Takt

## Open files and manage a playlist

Press **⌘O**, drop files onto a window or choose **Open With → Takt** in
Finder. Opening files replaces the playlist and selects the first item.
**⇧⌘O** appends files in selection order and skips duplicates. Drop a
subtitle onto a video to attach it, or drop both files together.

Select a row to play it. Use Up and Down to move through the list, drag
to reorder, or press Delete to remove the selection. Right-click a row
to locate a missing file, reveal it in Finder or open it in another
window. At the end of an item, the next starts at zero. The last item
offers Replay.

The welcome screen shows up to four recent files. Each row includes the
parent folder and any saved position. Hover for the full path. Right-click
to open a file in a new window, reveal it in Finder, locate it or remove
it from Recent. In a narrow window the list moves below **Open File…**.
Scroll to reach it in a short window.

**File → Open Recent** lists up to ten files and works even after you
close the last window. **Clear Recent** also clears the file to reopen
on launch. Playlists, bookmarks and resume positions stay intact.

## Window and picture

Opening a video sizes the window once, using the first decoded picture
after cropping, pixel aspect correction and rotation. Each display pixel
maps to one backing pixel where possible. The window scales to fit the
current desktop and leaves room for open panels and playback controls.
Restoring a window, changing playlist rows and advancing to the next
item preserve the window size.

While watching a video, the toolbar centers the filename between the
playlist and File Details buttons. Hover over a shortened title to read
the full name. The View menu also gives access to both panels.

Click the video to focus it. Drag to move the window or pan a magnified
picture. Choose **View → Video Size** to change how the picture fits.

| Command             | Effect                                                    |
| ------------------- | --------------------------------------------------------- |
| Fit                 | Show the whole picture.                                   |
| Fill                | Fill the window and crop the excess.                      |
| Actual Size         | Map each display pixel of the video to one backing pixel. |
| Fit Window to Video | Restore the opening size and switch to Fit.               |

Pinch or press **⌘+** and **⌘−** to zoom from 25% to 400% of the selected
size. **⌘0** resets zoom and pan.

Press **Fn+F** or double-click the video to toggle native full screen
in a separate Space. You can also choose **View → Enter Full Screen**.

**⌃⌥⌘F** fills the current desktop below the camera housing and locks
the window edges. Only the active borderless window asks macOS to hide
the Dock and menu bar. Both modes collapse the side panels and restore
their previous state on exit. Escape dismisses an open volume popover
before leaving full screen.

**Window → Float on Top** keeps the ordinary player and all its controls
above other windows. It returns to its usual level in either full-screen mode.

## Picture quality and frame copies

**View → Video Quality** changes sampling in the current window without
changing the picture size. **Standard** uses bilinear filtering. **High
Quality** reconstructs fine detail when enlarging and smooths detail when
shrinking. **MetalFX Upscaling** uses Apple's spatial scaler for supported
SDR enlargements. Other sizes and HDR use High Quality. Playback Info
shows the active method. With High Quality or MetalFX selected, press
**⌥⌘B** to toggle **Show Original**. The player displays “Original” while
using Standard for comparison. Press again to return to the selected
method. Choosing another quality ends the comparison.

Choose **Edit → Copy Current Frame** or right-click the picture to copy
an sRGB PNG at the video's full display dimensions. Both commands map
HDR to SDR and exclude zoom, pan and controls. With a subtitle track
selected, **Copy Current Frame with Subtitles** includes the active cues.
Plain text wraps to the full picture even when the window shows a crop.

## Playback controls

The timeline sits above the playback buttons. Narrow windows move
secondary actions into More. Short windows use a single row. Right-click
the picture for playback, track, chapter and window commands.

Over video, the title, controls and brief feedback use dark-tinted regular
Liquid Glass. After three idle seconds the controls fade, even on a paused
frame. Move the pointer to bring them back. The bar stays visible while
you use it, when a control has focus, with VoiceOver enabled and at the
end of playback. Pausing keeps the pointer and window buttons available.
Reduce Motion disables the fade and symbol transition.

[Playing video](https://developer.apple.com/design/human-interface-guidelines/playing-video) · [Materials](https://developer.apple.com/design/human-interface-guidelines/materials)

For audio, the controls stay visible. The player shows the track title
or filename, followed by the available artist and album. Embedded artwork
appears above the text or beside it in a short window. A waveform takes
its place if the file has no readable cover. The window title and playlist
retain the filename.

## Timeline and keyboard

Hover over the timeline for the time, chapter and a video thumbnail when
space permits. Dragging holds playback and shows the offset from the
starting position. Release to seek or press Escape to cancel and restore
the previous play state. A horizontal swipe over the picture shows the
same preview and seeks when the gesture ends.

Click the elapsed time or press **⌘J** to enter a timestamp or a relative
offset such as `1:20.5` or `−15`. Only seconds can have a fractional part.
The field accepts decimal digits from other scripts and a period, comma
or Arabic decimal separator. Copied timecodes always use `hh:mm:ss.SSS`.

Click the duration to switch to remaining time. The window remembers
your choice. Right-click the timeline to copy a time or set an A–B
repeat at the pointer. **Playback → A–B Repeat** and More use the
playhead position. Setting B returns to A.

| Canvas key      | Action                                                                |
| --------------- | --------------------------------------------------------------------- |
| Space           | Play, pause or replay                                                 |
| ← / →           | Seek 5 seconds, or 30 with Shift                                      |
| , / .           | Pause and step one picture back or forward                            |
| ↑ / ↓, M        | Adjust volume or toggle mute                                          |
| `[` / `]` / `\` | Slow down, speed up or return to 1×                                   |
| A / S           | Cycle audio tracks or embedded subtitles, including Off for subtitles |

Buttons, lists and sliders keep their native keyboard behavior. VoiceOver
reads elapsed time and duration in words and adjusts the timeline in
five-second steps. Unmute restores the last audible volume. Raising the
slider sets a new one. [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)

## Menus, details and system controls

**⌘←/⌘→** seek five seconds in the focused window. **⌥⌘←/⌥⌘→** select
adjacent playlist items. Playback includes speed, repeat and chapters,
with a checkmark on the current chapter. Select it again to restart it.
Audio and Subtitles offer track selection and timing adjustments. Positive
values delay the selected track. Switching tracks resets its delay.
Use **Subtitles → Open Subtitle File…** to attach a separate file.

**⌃⌘I** toggles File Details. The inspector summarizes the file, video,
color, selected audio and subtitles, and chapters. Expand a row for
source metadata and decoder details. Each window remembers the expanded
sections. Select individual values or use Copy Details to copy the full
report, including the file location and collapsed sections.

**⇧⌘I** toggles live Playback Info. Compare the source dimensions and
reported frame rate with the decoded surface, Metal output and measured
presentation rate. The overlay also shows queue depth, skipped and dropped
pictures, display headroom, PCM format and speed. GPU time covers the last
completed Metal submission. Frame Age measures the time between the
picture timestamp and its presentation on the media clock. It cannot
measure speaker latency. Short windows show a compact set of readings.

**⌘N** opens another window. After the last window closes, **⌘O** opens a
window and its Open panel. App menu commands follow the focused window.

Each window shares its title, duration, artwork and playback state with
Now Playing. Music with a title, artist and album includes all three.
Starting or resuming playback makes that window the preferred target for
media keys. Focusing a paused window or advancing automatically leaves the
current target in place.
[Publishing media sessions](https://developer.apple.com/documentation/nowplaying/publishing-media-sessions)

## Resume

Windows share one resume position per file. Takt saves it on pause and
seek. Replacing a playing file, closing its window or quitting also saves
its position. Closing a paused window preserves a newer position saved by
another window. Returning to the beginning or reaching the end clears it.

A file with a saved position reopens paused. Restored windows recover
their playlists. A fresh launch without a restored playlist reopens the
last file paused. A file opened from Finder at launch takes precedence.
Takt stores read-only security-scoped bookmarks in an atomically replaced
file in Application Support. It keeps recent IDs and positions in user
defaults. Resolving a moved file renews its bookmark. **Locate File…**
reconnects a missing item and preserves its position. **Choose File Again…**
renews access when permission is missing. For unreadable media, choose
**Show Details** to see the file path and diagnostic message.
[Sandbox file access](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)

## Planned app icon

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
