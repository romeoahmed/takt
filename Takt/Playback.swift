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
  private(set) var info: MediaInfo?
  private(set) var duration = CMTime.zero
  private(set) var currentChapterID: Chapter.ID?
  private(set) var position = CMTime.zero {
    didSet {
      guard let chapters = info?.chapters else { return }
      let chapter = chapters.index(atOrBefore: position, by: \.start).map { chapters[$0].id }
      if chapter != currentChapterID { currentChapterID = chapter }
    }
  }
  private(set) var isPlaying = true
  private(set) var isFinished = false
  private(set) var failure: String?
  private(set) var snapshot: MediaPlaybackSnapshot?
  var onFinish: ((_ wasPlaying: Bool) -> Void)?
  private var progressObserver: Any?
  private var endObserver: Any?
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
  private var receiver: AVSampleBufferAudioRenderer.Receiver?
  private var audioTask: Task<Void, Never>?
  private var bufferedAudioEnd: CMTime?
  private var didFinishReadingAudio = false

  private var videoTask: Task<Void, Never>?
  private var videoQueueSpace: AsyncStream<Void>.Continuation?
  @ObservationIgnored private var queuedPictures: [VideoPicture] = []
  private var isVideoReady = false
  private var decodedVideoEnd: CMTime?
  private(set) var displaySize = CGSize(width: 16, height: 9)
  private(set) var picture: VideoPicture?
  private(set) var dynamicRange: String?

  private(set) var subtitleSelection: SubtitleSelection?
  private(set) var subtitleTrack: SubtitleTrack?
  var subtitleError: String?
  private var subtitleTask: Task<Void, Never>?
  var subtitleLabel: String {
    switch subtitleSelection {
    case .external(let url): url.lastPathComponent
    case .embedded(let id): info?.subtitleTracks.first { $0.id == id }?.label ?? "Off"
    case nil: "Off"
    }
  }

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

  func selectSubtitle(_ selection: SubtitleSelection?) {
    subtitleTask?.cancel()
    subtitleSelection = selection
    subtitleTrack = nil
    subtitleError = nil
    guard let selection, let info else { return }
    subtitleTask = Task {
      do {
        let track = try await SubtitleTrack.load(selection, for: info)
        try Task.checkCancellation()
        subtitleTrack = track
      } catch {
        if !Task.isCancelled {
          subtitleSelection = nil
          subtitleError = error.localizedDescription
        }
      }
    }
  }

  func selectAudio(_ id: Int32) {
    guard var info, id != info.audioTrack?.id,
      let track = info.audioTracks.first(where: { $0.id == id })
    else {
      return
    }
    info.audioTrack = track
    self.info = info
    duration = info.duration
    let now = synchronizer.currentTime()
    if isFinished {
      seek(to: now)
    } else {
      position = now
      startAudio(at: now, seeking: true)
    }
  }

  private func interrupt() {
    synchronizer.rate = 0
    audioTask?.cancel()
    videoTask?.cancel()
    receiver?.flush()
    videoQueueSpace?.finish()
    videoQueueSpace = nil
    removeEndObserver()
  }

  private func removeEndObserver() {
    if let endObserver {
      synchronizer.removeTimeObserver(endObserver)
      self.endObserver = nil
    }
  }

  func close() {
    isClosed = true
    isPlaying = false
    selectSubtitle(nil)
    info = nil
    onFinish = nil
    snapshot = nil
    interrupt()
    Task { [reader, audioTask, videoTask] in
      await audioTask?.value
      await videoTask?.value
      await reader.close()
    }
    audioTask = nil
    videoTask = nil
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
    synchronizer.setRate(0, time: target)
    isFinished = false
    position = target
    updateSnapshot()

    videoQueueSpace?.finish()
    queuedPictures.removeAll()
    isVideoReady = !info.hasVideo
    decodedVideoEnd = info.hasVideo ? nil : .zero
    if info.hasVideo {
      let (slots, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
      videoQueueSpace = signal
      videoTask = replace(videoTask) {
        if seeking { try await self.reader.seekVideo(to: target) }
        try await self.feedVideo(slots, from: target)
      }
    }
    startAudio(at: target, seeking: seeking)
  }

  private func startAudio(at target: CMTime, seeking: Bool) {
    removeEndObserver()
    guard let track = info?.audioTrack else {
      bufferedAudioEnd = .zero
      didFinishReadingAudio = true
      return
    }
    bufferedAudioEnd = nil
    didFinishReadingAudio = false
    audioTask = replace(audioTask) {
      if seeking {
        let interval = try await self.reader.seekAudio(to: target, trackID: track.id)
        try Task.checkCancellation()
        self.info?.audioFrameDuration = interval
      }
      try await self.feedAudio()
    }
    if seeking { receiver?.flush() }
  }

  // A replacement must own its cursor and receiver before reading or enqueuing.
  private func replace(
    _ previous: Task<Void, Never>?, with produce: @escaping @MainActor () async throws -> Void
  )
    -> Task<Void, Never>
  {
    previous?.cancel()
    return Task {
      await previous?.value
      do {
        try Task.checkCancellation()
        try await produce()
      } catch {
        if !Task.isCancelled && !isClosed { fail(error) }
      }
    }
  }

  private func startWhenReady() {
    guard bufferedAudioEnd != nil && isVideoReady && !isFinished && synchronizer.rate == 0 else {
      return
    }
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
        if let first = queuedPictures.first, first.time > target { picture = nil }
        isVideoReady = true
        startWhenReady()
      }
    }
    try Task.checkCancellation()
    if !isVideoReady && queuedPictures.isEmpty { picture = nil }
    isVideoReady = true
    decodedVideoEnd = end
    startWhenReady()
    scheduleEndIfDrained()
  }

  func selectPicture(at time: CMTime) {
    guard isVideoReady, bufferedAudioEnd != nil || synchronizer.rate != 0 else { return }
    var due: VideoPicture?
    while let next = queuedPictures.first, next.time <= time {
      due = queuedPictures.removeFirst()
    }
    if due != nil { videoQueueSpace?.yield() }
    if let decodedVideoEnd, let bufferedAudioEnd, let padding = info?.audioFrameDuration,
      time >= decodedVideoEnd && bufferedAudioEnd - decodedVideoEnd > padding
    {
      if picture != nil { picture = nil }
    } else if let due {
      picture = due
      let range =
        switch due.hdr {
        case .pq: "HDR10"
        case .hlg: "HLG"
        case nil: "SDR"
        }
      if dynamicRange != range { dynamicRange = range }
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
        startAudio(at: time ?? synchronizer.currentTime(), seeking: true)
        return
      case .cancelledDueToFlush: return
      case .cancelledDueToError(let error): throw error
      @unknown default: throw PlaybackError("Audio output stopped.")
      }
      bufferedAudioEnd = max(
        bufferedAudioEnd ?? .zero, sample.presentationTimeStamp + sample.duration)
      startWhenReady()
    }
    // At EOF, seeking may trim all PCM. The decoder still knows where the audio ended.
    let decodedEnd = await reader.decodedAudioEnd
    try Task.checkCancellation()
    bufferedAudioEnd = bufferedAudioEnd ?? decodedEnd
    didFinishReadingAudio = true
    startWhenReady()
    scheduleEndIfDrained()
    for await event in receiver.renderingEventsAfterFinishedEnqueuing {
      try Task.checkCancellation()
      switch event {
      case .wasFlushedAutomatically(let time):
        startAudio(at: time.isNumeric ? time : synchronizer.currentTime(), seeking: true)
      case .outputConfigurationChanged: startAudio(at: synchronizer.currentTime(), seeking: true)
      case .failed(let error): throw error
      @unknown default: break
      }
      return
    }
  }

  private func scheduleEndIfDrained() {
    guard didFinishReadingAudio, let bufferedAudioEnd, let decodedVideoEnd else { return }
    let end = max(bufferedAudioEnd, decodedVideoEnd)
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
