# Mac player design

Each window opens a local file with **⌘O**, fits the picture at its
display aspect ratio and shows transport controls below it. Audio-only
files show a waveform symbol. An error leaves **Open File…** available.

## Planned window controls

Accept files dropped onto the window. For audio-only playback, use a compact
layout with the title, available artwork and timeline. For video, float
Play/Pause, elapsed time, the scrubber and volume over the picture. Give
the scrubber the most space. While dragging, show the target time. Seek
on release and preserve the user's play or pause state.

Reveal controls on pointer movement or keyboard navigation, including in
full screen. Let them recede during playback when idle. Keep them visible
while a control has focus or a menu is open. Check that two lines of
subtitles remain readable with the controls visible.

Use the system player as the interaction reference. Connect SwiftUI buttons,
sliders and menus to Takt's transport actions. Use SF Symbols and system
Liquid Glass for controls over video. Where clear glass loses contrast in a
bright scene, use regular glass or dim the area behind it. Keep the picture
and subtitles in the video layer. Check legibility and transitions with
Reduce Transparency, Increase Contrast and Reduce Motion enabled.
[Playing video](https://developer.apple.com/design/human-interface-guidelines/playing-video) · [Materials](https://developer.apple.com/design/human-interface-guidelines/materials) · [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)

Use the Playback menu for speed, chapters, audio tracks and subtitles. Offer
the playlist in a leading sidebar and file details in a trailing inspector.
Both open on request. Keep native window controls and full-screen behavior.
Inset the transport to follow the window corners. In narrow windows, move
secondary actions into a menu to preserve room for scrubbing. Route speed
changes to the synchronizer and volume, mute and time-pitch settings to the
audio renderer. Switching tracks should preroll at the current position.

## Focus, system controls and resume

Space toggles playback when the player has focus. Give transport actions menu
commands and accessible names. Let focused buttons, sliders and text fields
keep their normal keyboard behavior. The scrubber exposes its value as spoken
media time and supports adjustment from the keyboard and VoiceOver. Tabbing
through the transport should follow the same order as reading it.
[Mac player shortcuts](https://developer.apple.com/documentation/avkit/avplayerview) · [Modern Mac input and windows](https://developer.apple.com/videos/play/wwdc2026/289/)

Route menu commands to the focused window. **File → Open File…** should
also work after the last window closes. Publish each window's session
through Now Playing. When the user starts playback, call
`requestToBecomeApplicationPrimary()` on that media session. Moving focus
to a paused window should leave media keys controlling the playing session.
[Publishing media sessions](https://developer.apple.com/documentation/NowPlaying/publishing-media-sessions)

Save the resume time with a read-only security-scoped bookmark. On relaunch,
resolve the bookmark, renew it if stale and open the file paused at the saved
time. If access fails, offer **Locate File…** to reconnect it.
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
