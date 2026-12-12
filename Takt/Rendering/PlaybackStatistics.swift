// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreMedia
import Metal
import QuartzCore

@MainActor
final class PlaybackStatistics {
  private var presentationTimes: [CFTimeInterval] = []
  weak var surface: CAMetalLayer?
  var gpuMilliseconds: Double?
  var quality: VideoQuality = .standard
  var skipped = 0
  var dropped = 0
  private(set) var frameAgeMilliseconds: Double?
  private(set) var generation = 0

  func resetInterval() {
    generation += 1
    presentationTimes.removeAll(keepingCapacity: true)
    frameAgeMilliseconds = nil
    gpuMilliseconds = nil
  }

  func track(_ drawable: any MTLDrawable, pictureTime: CMTime, clock: CMTimebase) {
    // A seek can reset the interval before Metal reports the actual presentation time.
    let interval = generation
    drawable.addPresentedHandler { drawable in
      let time = drawable.presentedTime
      Task { @MainActor in
        self.recordPresentation(
          at: time, pictureTime: pictureTime, clock: clock, generation: interval)
      }
    }
  }

  func recordPresentation(
    at hostTime: CFTimeInterval, pictureTime: CMTime, clock: CMTimebase, generation: Int
  ) {
    guard generation == self.generation else { return }
    guard hostTime > 0 else {
      dropped += 1
      return
    }
    presentationTimes.append(hostTime)
    presentationTimes.removeAll { hostTime - $0 > 1 }
    let presented = clock.mediaTime(atHostTime: hostTime)
    frameAgeMilliseconds = (presented - pictureTime).seconds * 1000
  }

  var presentedFPS: Double {
    guard let first = presentationTimes.first, let last = presentationTimes.last, last > first,
      CACurrentMediaTime() - last < 1
    else { return 0 }
    return Double(presentationTimes.count - 1) / (last - first)
  }
}
