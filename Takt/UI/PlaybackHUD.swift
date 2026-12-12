// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreAudioTypes
import Metal
import SwiftUI

struct PlaybackHUD: View {
  let player: Playback
  let window: NSWindow?
  let statistics: PlaybackStatistics

  @State private var fields: [MediaField] = []

  var body: some View {
    ViewThatFits(in: .vertical) {
      readout(fields)
      readout(fields.filter(\.prominent))
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Playback Info")
    .accessibilityIdentifier("playbackInfo")
    .font(.caption).monospacedDigit()
    .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    .environment(\.colorScheme, .dark)
    .allowsHitTesting(false)
    .task(id: ObjectIdentifier(statistics)) {
      // Sample outside body so decoded frames don't invalidate the HUD.
      while !Task.isCancelled {
        fields = snapshot()
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
      }
    }
  }

  private func readout(_ rows: [MediaField]) -> some View {
    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 3) {
      ForEach(rows.indices, id: \.self) { i in
        GridRow {
          Text(rows[i].label).foregroundStyle(.secondary)
          Text(rows[i].value).gridColumnAlignment(.trailing).multilineTextAlignment(.trailing)
        }
      }
    }
  }

  private func snapshot() -> [MediaField] {
    var rows: [MediaField] = []
    if let picture = player.picture {
      rows.append(
        .init(
          "Decoder", "\(picture.decoder.rawValue) · \(picture.isTenBit ? "P010" : "NV12")",
          prominent: true))
      if let info = player.info {
        let size = info.videoRasterSize
        rows.append(
          .init("Encoded Size", "\(Int(size.width)) × \(Int(size.height))", prominent: true))
        if let rate = info.videoTrack?.frameRate { rows.append(.init("Reported Frame Rate", rate)) }
      }
      if let surface = statistics.surface {
        let format = surface.pixelFormat == .rgba16Float ? "RGBA16Float" : "BGRA8"
        let output =
          surface.colorspace?.name == CGColorSpace.extendedLinearITUR_2020
          ? "Linear BT.2020" : "SDR"
        rows.append(.init("Output", "\(format) · \(output)"))
      }
      rows.append(.init("Video Quality", .localized(statistics.quality.title), prominent: true))
      if let screen = window?.screen {
        let headroom = Double(screen.maximumExtendedDynamicRangeColorComponentValue).formatted(
          .number.precision(.fractionLength(2)))
        rows.append(
          .init(
            LocalizedStringResource(
              "Display Headroom", comment: "Current peak display brightness relative to SDR white"),
            "\(headroom)×"))
      }
      let fps = statistics.presentedFPS.formatted(.number.precision(.fractionLength(2)))
      rows.append(
        .init(
          LocalizedStringResource("Presented", comment: "Rate of new video frames shown on screen"),
          .localized("\(fps) fps"), prominent: true))
      rows.append(
        .init(
          LocalizedStringResource("Queue", comment: "Buffered video frames out of queue capacity"),
          "\(player.queuedCount)/\(Playback.queueCapacity)"))
      rows.append(
        .init(
          LocalizedStringResource("Skipped", comment: "Pictures superseded before submission"),
          .count(statistics.skipped)))
      rows.append(
        .init(
          LocalizedStringResource(
            "Dropped", comment: "Submitted frames that never reached the display"),
          .count(statistics.dropped)))
      if let age = statistics.frameAgeMilliseconds {
        let value = age.formatted(.number.precision(.fractionLength(1)))
        rows.append(
          .init(
            LocalizedStringResource(
              "Frame Age", comment: "Playback clock minus frame timestamp at presentation"),
            .localized("\(value) ms")))
      }
      if let elapsed = statistics.gpuMilliseconds {
        let value = elapsed.formatted(.number.precision(.fractionLength(2)))
        rows.append(
          .init(
            LocalizedStringResource("GPU", comment: "GPU time for the latest completed frame"),
            .localized("\(value) ms")))
      }
    }
    if let pcm = player.pcmFormat {
      rows.append(
        .init(
          verbatim: "PCM",
          String(
            localized: "\(pcm.mChannelsPerFrame) ch · \(pcm.mSampleRate.formatted()) Hz",
            comment: "PCM channel count and sample rate")))
    }
    rows.append(.init("Speed", "\(player.speed.formatted())×", prominent: true))
    return rows
  }
}
