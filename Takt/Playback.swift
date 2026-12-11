// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import NowPlaying
import Observation

struct PlaybackError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

struct PlaybackVolume {
  private var audibleLevel: Float = 1
  var isMuted = false

  var level: Float {
    get { isMuted ? 0 : audibleLevel }
    set {
      isMuted = newValue == 0
      if !isMuted { audibleLevel = newValue }
    }
  }
}

@Observable @MainActor
final class Playback {
  let id = UUID()
  let synchronizer = AVSampleBufferRenderSynchronizer()
  private let reader = MediaReader()
  private var isClosed = false
  private var audioRenderer: AVSampleBufferAudioRenderer?
  var volume = PlaybackVolume() { didSet { audioRenderer?.volume = volume.level } }
  static let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]
  var speed: Float = 1 {
    didSet {
      if synchronizer.rate != 0 { synchronizer.rate = speed }
      if info != nil { updateSnapshot() }
    }
  }
  private(set) var snapshot: MediaPlaybackSnapshot?
  var onFinish: ((_ wasPlaying: Bool) -> Void)?
  private var receiver: AVSampleBufferAudioRenderer.Receiver?
  private var decodeTask: Task<Void, Never>?
  private var progressObserver: Any?
  private var endObserver: Any?
  private var videoQueueSpace: AsyncStream<Void>.Continuation?
  @ObservationIgnored private var queuedPictures: [VideoPicture] = []
  private var isVideoReady = false
  private var isAudioDrained = false
  private var audioEnd: CMTime?
  private var videoEnd: CMTime?
  private(set) var displaySize = CGSize(width: 16, height: 9)
  private(set) var picture: VideoPicture?
  private(set) var info: MediaInfo?
  private(set) var duration = CMTime.zero
  private(set) var position = CMTime.zero
  private(set) var isPlaying = true
  private(set) var isFinished = false
  private(set) var failure: String?

  private static var allowsHardwareDecoding: Bool {
    #if DEBUG
      !UserDefaults.standard.bool(forKey: "TaktSoftwareDecoding")
    #else
      true
    #endif
  }

  func open(
    _ url: URL, allowingHardwareDecoding allowHardware: Bool = Playback.allowsHardwareDecoding,
    from seconds: Double = 0, autoplay: Bool = true
  )
    async
  {
    do {
      let info = try await reader.open(url, allowingHardwareDecoding: allowHardware)
      try Task.checkCancellation()
      guard !isClosed else { return }
      self.info = info
      duration = info.duration
      if info.hasAudio {
        let renderer = AVSampleBufferAudioRenderer()
        renderer.volume = volume.level
        receiver = synchronizer.sampleBufferReceiver(adding: renderer)
        audioRenderer = renderer
      }
      synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
      progressObserver = synchronizer.addPeriodicTimeObserver(
        forInterval: CMTime(value: 1, timescale: 10), queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.synchronizer.rate != 0 else { return }
          let now = self.synchronizer.currentTime()
          if self.endObserver != nil && now >= self.duration {
            self.finish(at: self.duration)
            return
          }
          self.position = now
          // An occluded window may receive no display-link callbacks to free queue space.
          self.selectPicture(at: now)
        }
      }
      isPlaying = autoplay
      let start =
        seconds > 0 && seconds < duration.seconds
        ? CMTime(seconds: seconds, preferredTimescale: 1_000_000) : .zero
      preroll(at: start, seeking: start > .zero)
    } catch {
      if !Task.isCancelled && !isClosed { fail(error) }
    }
  }

  func togglePlayPause() {
    if isFinished {
      isPlaying = true
      seek(to: .zero)
      return
    }
    isPlaying.toggle()
    if isPlaying {
      startWhenReady()
    } else {
      synchronizer.rate = 0
      position = synchronizer.currentTime()
      selectPicture(at: position)
    }
    updateSnapshot()
  }

  func seek(to time: CMTime) {
    preroll(at: min(max(.zero, time), duration), seeking: true)
  }

  private func interrupt() {
    synchronizer.rate = 0
    decodeTask?.cancel()
    receiver?.flush()
    videoQueueSpace?.finish()
    videoQueueSpace = nil
    if let endObserver {
      synchronizer.removeTimeObserver(endObserver)
      self.endObserver = nil
    }
  }

  func close() {
    isClosed = true
    isPlaying = false
    info = nil
    onFinish = nil
    snapshot = nil
    interrupt()
    let pending = decodeTask
    decodeTask = nil
    Task { [reader] in
      await pending?.value
      await reader.close()
    }
    if let progressObserver {
      synchronizer.removeTimeObserver(progressObserver)
      self.progressObserver = nil
    }
    queuedPictures.removeAll()
    picture = nil
  }

  func fail(_ error: Error) {
    close()
    failure = error.localizedDescription
  }

  private func preroll(at target: CMTime, seeking: Bool) {
    guard let info else { return }
    let previous = decodeTask
    interrupt()
    queuedPictures.removeAll()
    isFinished = false
    position = target
    synchronizer.setRate(0, time: target)
    updateSnapshot()
    isVideoReady = !info.hasVideo
    audioEnd = info.hasAudio ? nil : .zero
    isAudioDrained = !info.hasAudio
    videoEnd = info.hasVideo ? nil : .zero
    let (availableSlots, signalSpace) = AsyncStream<Void>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    videoQueueSpace = signalSpace
    decodeTask = Task {
      // A seek reuses both decoders after the previous producers have stopped.
      await previous?.value
      do {
        try Task.checkCancellation()
        if seeking { try await reader.seek(to: target) }
        try await withThrowingDiscardingTaskGroup { group in
          group.addTask { try await self.feedAudio() }
          group.addTask { try await self.feedVideo(availableSlots, from: target) }
        }
      } catch {
        if !Task.isCancelled && !isClosed { fail(error) }
      }
    }
  }

  private func startWhenReady() {
    guard audioEnd != nil && isVideoReady && !isFinished && synchronizer.rate == 0 else { return }
    selectPicture(at: position)
    if isPlaying {
      synchronizer.rate = speed
      updateSnapshot()
    }
  }

  private func updateSnapshot() {
    let state: MediaPlaybackSnapshot.PlaybackState
    if isFinished {
      state = .stopped
    } else if !isPlaying {
      state = .paused
    } else {
      state = synchronizer.rate == 0 ? .buffering : .playing(rate: synchronizer.rate)
    }
    snapshot = MediaPlaybackSnapshot(
      state: state, defaultPlaybackRate: speed,
      elapsedTime: synchronizer.currentTime().seconds, timestamp: .now)
  }

  private func feedVideo(_ availableSlots: AsyncStream<Void>, from target: CMTime) async throws {
    guard info?.hasVideo == true else { return }
    var iterator = availableSlots.makeAsyncIterator()
    var end = CMTime.zero
    while true {
      if queuedPictures.count >= 4 {
        guard await iterator.next() != nil else { return }
        try Task.checkCancellation()
        continue
      }
      guard let next = try await reader.nextPicture() else { break }
      try Task.checkCancellation()
      queuedPictures.append(next)
      let frameEnd = next.time + next.duration
      end = max(end, frameEnd)
      if !isVideoReady && (next.time >= target || frameEnd > target) {
        if next.time > target { picture = nil }
        isVideoReady = true
        startWhenReady()
      }
    }
    try Task.checkCancellation()
    if !isVideoReady && queuedPictures.isEmpty { picture = nil }
    isVideoReady = true
    videoEnd = end
    startWhenReady()
    scheduleEndIfDrained()
  }

  func selectPicture(at time: CMTime) {
    guard isVideoReady, let audioEnd else { return }
    var due: VideoPicture?
    while let next = queuedPictures.first, next.time <= time {
      due = queuedPictures.removeFirst()
    }
    if due != nil { videoQueueSpace?.yield() }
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
    while let sample = try await reader.nextAudioBuffer() {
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
        seek(to: time ?? synchronizer.currentTime())
        return
      case .cancelledDueToFlush: return
      case .cancelledDueToError(let error): throw error
      @unknown default: throw PlaybackError("Audio output stopped.")
      }
      audioEnd = max(audioEnd ?? .zero, sample.presentationTimeStamp + sample.duration)
      startWhenReady()
    }
    // At EOF, seeking may trim all PCM. The decoder still knows where the audio ended.
    let decodedEnd = await reader.decodedAudioEnd
    try Task.checkCancellation()
    audioEnd = audioEnd ?? decodedEnd
    isAudioDrained = true
    startWhenReady()
    scheduleEndIfDrained()
    for await event in receiver.renderingEventsAfterFinishedEnqueuing {
      try Task.checkCancellation()
      switch event {
      case .wasFlushedAutomatically(let time):
        seek(to: time.isNumeric ? time : synchronizer.currentTime())
      case .outputConfigurationChanged: seek(to: synchronizer.currentTime())
      case .failed(let error): throw error
      @unknown default: break
      }
      return
    }
  }

  private func scheduleEndIfDrained() {
    guard isAudioDrained, let audioEnd, let videoEnd else { return }
    let end = max(audioEnd, videoEnd)
    duration = end
    endObserver = synchronizer.addBoundaryTimeObserver(forTimes: [NSValue(time: end)], queue: .main)
    {
      [weak self] in
      MainActor.assumeIsolated { self?.finish(at: end) }
    }
    finish(at: end)
  }

  private func finish(at end: CMTime) {
    guard endObserver != nil, duration == end, synchronizer.currentTime() >= end else {
      return
    }
    selectPicture(at: end)
    interrupt()
    synchronizer.setRate(0, time: end)
    position = end
    let wasPlaying = isPlaying
    isPlaying = false
    isFinished = true
    updateSnapshot()
    onFinish?(wasPlaying)
  }
}
