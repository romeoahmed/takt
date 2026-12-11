// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import Observation

@Observable @MainActor
final class Playback {
  let id = UUID()
  let clock = AVSampleBufferRenderSynchronizer()
  private let reader = MediaReader()
  private var closed = false
  private var receiver: AVSampleBufferAudioRenderer.Receiver?
  private var work: Task<Void, Never>?
  private var periodic: Any?
  private var boundary: Any?
  private var capacity: AsyncStream<Void>.Continuation?
  @ObservationIgnored private var pictures: [VideoPicture] = []
  private var videoReady = false
  private var audioDrained = false
  private var audioEnd: CMTime?
  private var videoEnd: CMTime?
  private(set) var displaySize = CGSize(width: 16, height: 9)
  private(set) var picture: VideoPicture?
  private(set) var info: MovieInfo?
  private(set) var duration = CMTime.zero
  private(set) var position = CMTime.zero
  private(set) var playing = true
  private(set) var finished = false
  private(set) var failure: String?

  func open(_ url: URL, hardware: Bool = true) async {
    do {
      let info = try await reader.open(url, hardware: hardware)
      try Task.checkCancellation()
      guard !closed else { return }
      self.info = info
      duration = info.duration
      if info.hasAudio {
        receiver = clock.sampleBufferReceiver(adding: AVSampleBufferAudioRenderer())
      }
      clock.delaysRateChangeUntilHasSufficientMediaData = false
      periodic = clock.addPeriodicTimeObserver(
        forInterval: CMTime(value: 1, timescale: 10), queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.clock.rate != 0 else { return }
          let now = self.clock.currentTime()
          self.position = now
          // Keep the bounded queue moving even when the window is occluded.
          self.selectPicture(at: now)
        }
      }
      preroll(at: .zero, seeking: false)
    } catch {
      if !Task.isCancelled && !closed { fail(error) }
    }
  }

  func toggle() {
    if finished {
      playing = true
      seek(to: .zero)
      return
    }
    playing.toggle()
    if playing {
      updateTransport()
    } else {
      clock.rate = 0
      position = clock.currentTime()
      selectPicture(at: position)
    }
  }

  func seek(to time: CMTime) {
    preroll(at: min(max(.zero, time), duration), seeking: true)
  }

  private func interrupt() {
    clock.rate = 0
    work?.cancel()
    receiver?.flush()
    capacity?.finish()
    capacity = nil
    if let boundary {
      clock.removeTimeObserver(boundary)
      self.boundary = nil
    }
  }

  func close() {
    closed = true
    interrupt()
    let pending = work
    work = nil
    Task { [reader] in
      await pending?.value
      await reader.close()
    }
    if let periodic {
      clock.removeTimeObserver(periodic)
      self.periodic = nil
    }
    pictures.removeAll()
    picture = nil
  }

  func fail(_ error: Error) {
    close()
    playing = false
    failure = error.localizedDescription
  }

  private func preroll(at target: CMTime, seeking: Bool) {
    guard let info else { return }
    let previous = work
    interrupt()
    pictures.removeAll()
    finished = false
    position = target
    clock.setRate(0, time: target)
    videoReady = !info.hasVideo
    audioEnd = info.hasAudio ? nil : .zero
    audioDrained = !info.hasAudio
    videoEnd = info.hasVideo ? nil : .zero
    let (slots, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    capacity = wake
    work = Task {
      await previous?.value
      do {
        try Task.checkCancellation()
        if seeking { try await reader.seek(to: target) }
        try await withThrowingTaskGroup(of: Void.self) { group in
          group.addTask { try await self.feedAudio() }
          group.addTask { try await self.feedVideo(slots, from: target) }
          while try await group.next() != nil {}
        }
      } catch {
        if !Task.isCancelled && !closed { fail(error) }
      }
    }
  }

  private func updateTransport() {
    guard audioEnd != nil && videoReady && !finished && clock.rate == 0 else { return }
    selectPicture(at: position)
    if playing { clock.rate = 1 }
  }

  private func feedVideo(_ slots: AsyncStream<Void>, from target: CMTime) async throws {
    guard info?.hasVideo == true else { return }
    var iterator = slots.makeAsyncIterator()
    var end = CMTime.zero
    while true {
      if pictures.count >= 4 {
        guard await iterator.next() != nil else { return }
        try Task.checkCancellation()
        continue
      }
      guard let next = try await reader.nextVideo() else { break }
      try Task.checkCancellation()
      pictures.append(next)
      let frameEnd = next.time + next.duration
      end = max(end, frameEnd)
      if !videoReady && (next.time >= target || frameEnd > target) {
        if next.time > target { picture = nil }
        videoReady = true
        updateTransport()
      }
    }
    try Task.checkCancellation()
    if !videoReady && pictures.isEmpty { picture = nil }
    videoReady = true
    videoEnd = end
    updateTransport()
    finishWhenDrained()
  }

  func selectPicture(at time: CMTime) {
    guard videoReady, let audioEnd else { return }
    var due: VideoPicture?
    while let next = pictures.first, next.time <= time {
      due = pictures.removeFirst()
    }
    if due != nil { capacity?.yield() }
    if let videoEnd, let padding = info?.audioFrameDuration,
      time >= videoEnd && audioEnd - videoEnd > padding
    {
      if picture != nil { picture = nil }
    } else if let due {
      picture = due
      if displaySize != due.displaySize { displaySize = due.displaySize }
    }
  }

  private func feedAudio() async throws {
    guard let receiver else { return }
    while let sample = try await reader.nextAudio() {
      try Task.checkCancellation()
      let result = try await receiver.enqueue(CMReadySampleBuffer(sample))
      try Task.checkCancellation()
      switch result {
      case .enqueued: break
      case .enqueuedWithSuggestedFlush(let reasons):
        let time = reasons.compactMap { reason -> CMTime? in
          if case .wasFlushedAutomatically(let time) = reason, time.isNumeric { return time }
          return nil
        }.first
        seek(to: time ?? clock.currentTime())
        return
      case .cancelledDueToFlush: return
      case .cancelledDueToError(let error): throw error
      @unknown default: throw PlaybackError("Audio output stopped.")
      }
      audioEnd = max(audioEnd ?? .zero, sample.presentationTimeStamp + sample.duration)
      updateTransport()
    }
    // A seek at EOF can trim every PCM sample, including the final packet.
    let decodedEnd = await reader.decodedAudioEnd
    try Task.checkCancellation()
    audioEnd = audioEnd ?? decodedEnd
    audioDrained = true
    updateTransport()
    finishWhenDrained()
    for await event in receiver.renderingEventsAfterFinishedEnqueuing {
      try Task.checkCancellation()
      switch event {
      case .wasFlushedAutomatically(let time): seek(to: time.isNumeric ? time : clock.currentTime())
      case .outputConfigurationChanged: seek(to: clock.currentTime())
      case .failed(let error): throw error
      @unknown default: break
      }
      return
    }
  }

  private func finishWhenDrained() {
    guard audioDrained, let audioEnd, let videoEnd else { return }
    let end = max(audioEnd, videoEnd)
    duration = end
    boundary = clock.addBoundaryTimeObserver(forTimes: [NSValue(time: end)], queue: .main) {
      [weak self] in
      MainActor.assumeIsolated { self?.finish(at: end) }
    }
    finish(at: end)
  }

  private func finish(at end: CMTime) {
    guard audioDrained, videoEnd != nil, duration == end, clock.currentTime() >= end else {
      return
    }
    selectPicture(at: end)
    interrupt()
    clock.setRate(0, time: end)
    position = end
    playing = false
    finished = true
  }
}
