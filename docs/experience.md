# Mac player design

A new, empty window offers **Open File…**. Choose a local file with ⌘O or
drop one onto the window. Fit the picture to the available space at its
original display aspect ratio, including in full screen. For
audio-only files, show the title, available artwork and timeline in a compact
layout. A file that cannot play leaves the window ready to open another.

## Watching and navigating

Put Play/Pause, elapsed time, the scrubber and volume within reach in a
floating transport bar. Give the timeline the most space. During a drag,
show the target time immediately and settle on the chosen picture at release,
preserving the previous play or pause state. Reveal controls on interaction.
While playing, let them recede when idle. Keep them visible while a control
has keyboard focus or a menu is open. Check their placement against a movie
with two lines of subtitles.

Use SwiftUI buttons, sliders, menus and SF Symbols around the Metal surface.
Apple's system player is the interaction reference. Takt supplies transport
actions because its FFmpeg session owns playback. Use system Liquid Glass
for the controls. Clear glass works over video when labels stay legible. Where
a bright scene obscures labels, use regular glass or dim the area behind them.
Keep the picture and subtitles in the video layer. Respect Reduce
Transparency, Increase Contrast and Reduce Motion through standard controls
and check custom transitions under those settings.
[Playing video](https://developer.apple.com/design/human-interface-guidelines/playing-video) · [Materials](https://developer.apple.com/design/human-interface-guidelines/materials) · [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)

Use the Playback menu for speed, chapters, audio tracks and subtitles. Offer
the playlist in a leading sidebar and file details in a trailing inspector.
Both open on request. Keep native window controls and full-screen behavior.
Where the transport sits near a rounded window corner, follow the window's
curvature and inset so the two edges sit evenly together.
When the window narrows, move secondary actions into a menu and preserve a
usable scrubber. In full screen, pointer movement or keyboard navigation
brings the controls back.

## Focus, system controls and resume

Space toggles playback when the player has focus. Give transport actions menu
commands and accessible names. Let focused buttons, sliders and text fields
keep their normal keyboard behavior. The scrubber exposes its value as spoken
media time and supports adjustment from the keyboard and VoiceOver. Tabbing
through the transport should follow the same order as reading it.
[Mac player shortcuts](https://developer.apple.com/documentation/avkit/avplayerview) · [Modern Mac input and windows](https://developer.apple.com/videos/play/wwdc2026/289/)

Each window keeps its own session. Commands act on the focused window.
Publish the window's session model through NowPlaying. When the user starts
playback, call `requestToBecomeApplicationPrimary()` on that media session.
Focusing a paused window leaves system media controls with the playing
session. On relaunch,
reopen the saved file at its resume time and leave playback paused. If the
file can no longer be opened, offer **Locate File…** to reconnect it.
[Publishing media sessions](https://developer.apple.com/documentation/nowplaying/publishing-media-sessions) · [File access and bookmarks](playback.md#open-and-read)

## App icon direction

A single folded strip forms a right-facing play wedge. Cut a wide vertical
notch into its lower edge, just left of center, like a beat marked on a
timeline. Keep the notch open enough to read in silhouette. Start with an
ink-blue field, a warm ivory face and a small vermilion fold at the cut.
The fold gives the large icon depth. At Finder list size the mark reads
through its contour and notch.

Use Apple's Mac icon grid on a 1024 × 1024 canvas. Export the face and fold
as separate SVG shapes with transparent surrounds. Give them separate
foreground groups in Icon Composer, set the background there and let the
system supply masking and lighting. Preview macOS default, dark and mono
appearances, including clear and tinted variants. Check the mark at 16 and
32 points against light and dark Finder backgrounds and in the Dock. If the
notch fills in, widen it before adjusting the material.
[App icon design](https://developer.apple.com/design/human-interface-guidelines/app-icons) · [Apple Design Resources](https://developer.apple.com/design/resources/)

When the artwork is ready, save it as `Takt/AppIcon.icon` beside
`Assets.xcassets` and include it in the Takt target. In **General → App Icons and Launch
Screen → App Icon**, keep the existing basename `AppIcon`.
Retire the empty `AppIcon.appiconset` when the layered icon is in
place. Build and inspect the resulting app in Finder and the Dock.
[Icon Composer and Xcode](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer)
