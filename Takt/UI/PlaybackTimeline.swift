// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreMedia
import SwiftUI

struct PlaybackTimeline: View {
  let window: PlayerWindow
  let player: Playback
  @FocusState.Binding var focus: PlayerFocus?
  let compact: Bool
  @State private var track = CGRect.zero
  @State private var hover: CGFloat?
  @State private var preview: VideoPreview.Thumbnail?
  @SceneStorage("showRemainingTime") private var remaining = false

  private var end: Double { max(0.001, player.duration.seconds) }
  private var current: Double { min(end, max(0, player.scrubPosition ?? player.position.seconds)) }
  private var target: Double? { player.scrubPosition ?? hover.map { $0 * end } }

  private var previewTime: Double? {
    guard let target, player.info?.hasVideo == true, window.presentation.canvasSize.height > 260
    else { return nil }
    return target
  }

  var body: some View {
    let elapsed = current
    // Let SwiftUI format whole seconds while the slider tracks fractional positions.
    let spoken = spokenMediaTime(elapsed)
    let duration = mediaTimeText(end)
    let reserve = HStack(spacing: 0) {
      Text(verbatim: "−")
      duration
    }.hidden()
    HStack(spacing: 10) {
      if !compact {
        Button {
          window.showsTimeEntry = true
        } label: {
          // Reserve enough space for hours so the track stays put during a drag.
          reserve.overlay(alignment: .leading) { mediaTimeText(elapsed) }
        }
        .accessibilityLabel("Go to Time").accessibilityValue(spoken)
        .accessibilityIdentifier("elapsedTime").help("Go to Time…")
      }
      TimelineSlider(value: elapsed, end: end, track: $track) { action in
        switch action {
        case .preview(let time): window.scrub(to: time)
        case .cancel:
          hover = nil
          player.cancelScrub()
        case .seek(let time):
          hover = nil
          window.seek(to: time)
        }
      }
      .frame(height: 24)
      .focused($focus, equals: .timeline)
      .accessibilityValue(spoken)
      .accessibilityAdjustableAction { direction in
        window.skip(by: direction == .increment ? 5 : -5)
      }
      .accessibilityIdentifier("playbackPosition")
      .overlay { geometry.allowsHitTesting(false).accessibilityHidden(true) }
      .onContinuousHover { phase in
        if case .active(let point) = phase {
          hover = min(1, max(0, (point.x - track.minX) / max(1, track.width)))
        } else {
          hover = nil
        }
      }
      .contextMenu {
        let time = target ?? elapsed
        Button(
          LocalizedStringResource(
            "Go to \(preciseTime(time))",
            comment: "Seek to the time under the pointer on the timeline")
        ) { window.seek(to: time) }
        Button("Copy Time") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(preciseTime(time), forType: .string)
        }
        Divider()
        LoopCommands(window: window, player: player, time: time)
        Divider()
        Button("Go to Time…") { window.showsTimeEntry = true }
      }
      if !compact {
        Button {
          remaining.toggle()
        } label: {
          reserve.overlay(alignment: .trailing) {
            HStack(spacing: 0) {
              if remaining {
                Text(verbatim: "−")
                mediaTimeText(end - elapsed)
              } else {
                duration
              }
            }
          }
        }
        .accessibilityLabel(remaining ? "Remaining time" : "Duration")
        .accessibilityValue(spokenMediaTime(remaining ? end - elapsed : end))
        .help(remaining ? "Show Duration" : "Show Remaining Time")
      }
    }
    .font(.system(.callout, design: .default, weight: .medium)).monospacedDigit()
    .task(id: previewTime) {
      guard let time = previewTime, let info = player.info
      else {
        preview = nil
        return
      }
      let stamp = player.timelineTime(for: time)
      if let preview, preview.interval.covers(stamp, mediaEnd: info.duration) {
        return
      }
      // One task owns both passes. A slow seek can never overwrite the refined frame.
      let quick = try? await player.preview.thumbnail(in: info, at: stamp, precise: false)
      guard !Task.isCancelled else { return }
      preview = quick
      guard let quick, !quick.interval.covers(stamp, mediaEnd: info.duration) else { return }
      do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      let exact = try? await player.preview.thumbnail(in: info, at: stamp, precise: true)
      if !Task.isCancelled { preview = exact }
    }
  }

  private var geometry: some View {
    GeometryReader { proxy in
      let width = max(1, track.width)
      let y = proxy.size.height / 2
      let chapters = player.info?.chapters ?? []
      ZStack(alignment: .topLeading) {
        if chapters.count > 1 {
          Canvas { context, _ in
            var previous = CGFloat.zero
            for chapter in chapters {
              let x = width * chapter.start.seconds / end
              if x - previous < 5 || x > width { continue }
              context.fill(
                Path(ellipseIn: CGRect(x: track.minX + x - 1.5, y: y + 9, width: 3, height: 3)),
                with: .foreground)
              previous = x
            }
          }
        }
        ForEach([player.loopStart, player.loopEnd].compactMap { $0 }, id: \.seconds) { point in
          Capsule().fill(.orange).frame(width: 3, height: 14)
            .position(x: track.minX + width * point.seconds / end, y: y)
        }
        if let time = target {
          let chapter = chapters.index(atOrBefore: time, by: \.start.seconds).map {
            chapters[$0].title
          }
          let available = window.presentation.canvasSize.height
          let cardWidth = min(206, max(96, width))
          let x =
            width <= cardWidth
            ? width / 2 : min(width - cardWidth / 2, max(cardWidth / 2, width * time / end))
          VStack(spacing: 4) {
            if previewTime != nil {
              let size = player.displaySize
              let height = min(148, available - 220, (cardWidth - 12) * size.height / size.width)
              ZStack {
                // Keep the card stable across a drag but hide stale images after a large jump.
                if let preview,
                  time >= preview.interval.start.seconds && time < preview.interval.end.seconds
                    || abs(preview.interval.start.seconds - time) <= max(10, end / width * 12)
                {
                  Image(decorative: preview.image, scale: 2).resizable().scaledToFit()
                }
              }
              .frame(width: cardWidth - 12, height: height)
              .clipShape(.rect(cornerRadius: 9))
            }
            Text(preciseTime(time))
            if player.isScrubbing {
              Text(signedSeconds(time - player.position.seconds)).font(.caption)
            }
            if let chapter { Text(chapter).font(.caption).lineLimit(1) }
          }
          .padding(6).frame(width: cardWidth).fixedSize(horizontal: false, vertical: true)
          .background(.regularMaterial, in: .rect(cornerRadius: 14))
          .visualEffect { content, geometry in content.offset(y: -geometry.size.height - 20) }
          .offset(x: track.minX + x - cardWidth / 2)
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
    }
  }
}

// Use the slider cell's thumb travel for both pointer times and chapter marks.
private struct TimelineSlider: NSViewRepresentable {
  let value: Double
  let end: Double
  @Binding var track: CGRect
  enum Action {
    case preview(Double)
    case cancel
    case seek(Double)
  }
  let send: (Action) -> Void

  final class Slider: NSSlider {
    var timeline: TimelineSlider?
    override func layout() {
      super.layout()
      guard let cell = cell as? NSSliderCell else { return }
      let knob = cell.knobRect(flipped: isFlipped)
      let bar = cell.barRect(flipped: isFlipped)
      let travel = bar.insetBy(dx: knob.width / 2, dy: 0)
      if travel.width > 0, timeline?.track != travel {
        Task { @MainActor in timeline?.track = travel }
      }
    }

    override func mouseDown(with event: NSEvent) {
      guard let window, let timeline, timeline.track.width > 0, let cell = cell as? NSSliderCell
      else { return }
      // NSSlider's tracking loop consumes Escape before SwiftUI can cancel the seek.
      let start = convert(event.locationInWindow, from: nil)
      let thumb = cell.knobRect(flipped: isFlipped)
      let offset = thumb.contains(start) ? start.x - thumb.midX : 0
      let original = doubleValue
      func move(to point: CGPoint) {
        let fraction = (point.x - offset - timeline.track.minX) / timeline.track.width
        doubleValue = timeline.end * min(1, max(0, fraction))
        timeline.send(.preview(doubleValue))
      }
      move(to: start)
      window.trackEvents(
        matching: [.leftMouseDragged, .leftMouseUp, .keyDown], timeout: NSEvent.foreverDuration,
        mode: .eventTracking
      ) { event, stop in
        guard let event else { return }
        if event.type == .keyDown {
          guard event.charactersIgnoringModifiers == "\u{1B}" else { return }
          self.doubleValue = original
          timeline.send(.cancel)
          stop.pointee = true
        } else {
          move(to: self.convert(event.locationInWindow, from: nil))
          if event.type == .leftMouseUp {
            timeline.send(.seek(self.doubleValue))
            stop.pointee = true
          }
        }
      }
    }

    @objc func updatePosition() { timeline?.send(.seek(doubleValue)) }
  }

  func makeNSView(context: Context) -> Slider {
    let slider = Slider()
    slider.target = slider
    slider.action = #selector(Slider.updatePosition)
    slider.trackFillColor = .labelColor
    slider.userInterfaceLayoutDirection = .leftToRight
    slider.setAccessibilityLabel(String(localized: "Playback position"))
    slider.setAccessibilityIdentifier("playbackPosition")
    return slider
  }

  func updateNSView(_ slider: Slider, context: Context) {
    slider.timeline = self
    if slider.maxValue != end { slider.maxValue = end }
    if slider.doubleValue != value { slider.doubleValue = value }
  }
}
