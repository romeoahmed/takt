// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreMedia
import Metal
import SwiftUI

@MainActor
final class PlaybackStatistics {
  private var timestamps: [CFTimeInterval] = []
  weak var surface: CAMetalLayer?
  var skipped = 0
  var dropped = 0
  private(set) var offset: Double?
  private(set) var generation = 0

  func resetInterval() {
    generation += 1
    timestamps.removeAll(keepingCapacity: true)
    offset = nil
  }

  func record(_ hostTime: CFTimeInterval, time: CMTime, clock: CMTimebase, generation: Int) {
    guard generation == self.generation else { return }
    guard hostTime > 0 else {
      dropped += 1
      return
    }
    timestamps.append(hostTime)
    timestamps.removeAll { hostTime - $0 > 1 }
    let presented = CMSyncConvertTime(
      CMTime(seconds: hostTime, preferredTimescale: 1_000_000_000),
      from: CMClockGetHostTimeClock(), to: clock)
    offset = (presented - time).seconds * 1000
  }

  var fps: Double {
    guard let first = timestamps.first, let last = timestamps.last, last > first,
      CACurrentMediaTime() - last < 1
    else { return 0 }
    return Double(timestamps.count - 1) / (last - first)
  }
}

struct PlaybackHUD: View {
  let player: Playback
  let window: NSWindow?
  let statistics: PlaybackStatistics

  @State private var readout = ""

  var body: some View {
    Text(verbatim: readout)
      .font(.system(.caption, design: .monospaced)).lineSpacing(4)
      .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
      .environment(\.colorScheme, .dark)
      .allowsHitTesting(false)
      .task(id: ObjectIdentifier(statistics)) {
        // Sample outside body so decoded frames don't invalidate the HUD.
        while !Task.isCancelled {
          readout = snapshot()
          do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        }
      }
  }

  private func snapshot() -> String {
    var lines: [String] = []
    if let picture = player.picture {
      lines.append("\(picture.decoder.rawValue) · \(picture.isTenBit ? "P010" : "NV12")")
      if let info = player.info {
        let size = info.videoRasterSize
        let rate = info.videoTrack?.reportedFPS.map { " · \($0) fps reported" } ?? ""
        lines.append("\(Int(size.width)) × \(Int(size.height))\(rate)")
      }
      if let surface = statistics.surface {
        let format = surface.pixelFormat == .rgba16Float ? "RGBA16Float" : "BGRA8"
        let output =
          surface.colorspace?.name == CGColorSpace.extendedLinearITUR_2020
          ? "Linear BT.2020" : "SDR"
        lines.append("\(format) · \(output)")
      }
      if let screen = window?.screen {
        lines.append(
          String(
            format: "Display headroom  %.2f×",
            screen.maximumExtendedDynamicRangeColorComponentValue))
      }
      lines.append(
        String(
          format: "Presented  %.2f fps", statistics.fps)
          + "  ·  Queue  \(player.queuedCount)/\(Playback.queueCapacity)")
      lines.append("Skipped  \(statistics.skipped)  ·  Dropped  \(statistics.dropped)")
      if let offset = statistics.offset {
        lines.append(String(format: "Frame age  %.1f ms", offset))
      }
    }
    if let pcm = player.pcmFormat {
      lines.append("PCM · \(pcm.mChannelsPerFrame) ch · \(pcm.mSampleRate.formatted()) Hz")
    }
    lines.append("Speed  \(player.speed.formatted())×")
    return lines.joined(separator: "\n")
  }
}
