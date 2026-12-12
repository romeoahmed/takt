// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import NowPlaying
import OSLog
import Observation

extension CMTimebase {
  // Both the display link's target and the drawable's actual timestamp are host seconds.
  func mediaTime(atHostTime seconds: CFTimeInterval) -> CMTime {
    let host = CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)
    return CMClock.hostTimeClock.convertTime(host, to: self)
  }
}

struct PlaybackError: LocalizedError {
  let message: LocalizedStringResource
  let diagnostic: String?

  init(_ message: LocalizedStringResource, diagnostic: String? = nil) {
    self.message = message
    self.diagnostic = diagnostic
    if let diagnostic {
      Logger(subsystem: Bundle.main.bundleIdentifier ?? "Takt", category: "Playback")
        .error("\(diagnostic, privacy: .public)")
    }
  }

  static func video(_ diagnostic: String) -> Self {
    Self("Takt couldn’t display the video.", diagnostic: diagnostic)
  }

  static func decoding(_ diagnostic: String) -> Self {
    Self("Takt couldn’t read the media in this file.", diagnostic: diagnostic)
  }

  static func subtitles(_ diagnostic: String) -> Self {
    Self("Takt couldn’t render the subtitles.", diagnostic: diagnostic)
  }

  static func frameCopy(_ diagnostic: String) -> Self {
    Self("Takt couldn’t copy this frame.", diagnostic: diagnostic)
  }

  var errorDescription: String? { String(localized: message) }
}

struct PlaybackVolume {
  private var audibleLevel: Float = 1
  var isMuted = false

  var level: Float {
    get { isMuted ? 0 : audibleLevel }
    set {
      isMuted = newValue <= 0
      if !isMuted { audibleLevel = min(newValue, 1) }
    }
  }
}

@Observable @MainActor
final class Playback {
  let id = UUID()
  let synchronizer = AVSampleBufferRenderSynchronizer()
  private let reader = MediaReader()
  let preview = VideoPreview()
  private(set) var info: MediaInfo?
  private(set) var duration = CMTime.zero
  private(set) var currentChapterID: Chapter.ID?
  private(set) var position = CMTime.zero {
    didSet {
      if let loopStart { canSetLoopEnd = position > loopStart }
      guard let chapters = info?.chapters else { return }
      let chapter = chapters.index(atOrBefore: position, by: \.start).map { chapters[$0].id }
      if chapter != currentChapterID { currentChapterID = chapter }
    }
  }
  private(set) var isPlaying = true
  private(set) var isFinished = false
  private(set) var error: (any Error)?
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
      statistics?.resetInterval()
      if synchronizer.rate != 0 { synchronizer.rate = speed }
      if info != nil { updateSnapshot() }
    }
  }
  private var receiver: AVSampleBufferAudioRenderer.Receiver?
  private var audioTask: Task<Void, Never>?
  @ObservationIgnored private var bufferedAudioEnd: CMTime?
  private var didFinishReadingAudio = false

  private var videoTask: Task<Void, Never>?
  private var videoQueueSpace: AsyncStream<Void>.Continuation?
  @ObservationIgnored private var queuedPictures: [VideoPicture] = []
  @ObservationIgnored private var isVideoReady = false
  @ObservationIgnored private var decodedVideoEnd: CMTime?
  private(set) var openingSize: CGSize?
  private(set) var picture: VideoPicture?
  // The canvas and inspector observe format changes without subscribing to every picture.
  private(set) var videoFormat: VideoPicture.Format?
  var displaySize: CGSize { videoFormat?.displaySize ?? CGSize(width: 16, height: 9) }

  private(set) var subtitleSelection: SubtitleSelection?
  private(set) var subtitleTrack: SubtitleTrack?
  var subtitleDelay = 0
  private(set) var audioDelay = 0
  private var audioOffset: CMTime { CMTime(value: Int64(audioDelay), timescale: 1000) }
  private(set) var scrubPosition: Double?
  var isScrubbing: Bool { scrubPosition != nil }
  // Menus should update only when the playhead crosses A, not on every clock tick.
  private(set) var canSetLoopEnd = false
  private(set) var loopStart: CMTime? {
    didSet { canSetLoopEnd = loopStart.map { position > $0 } ?? false }
  }
  private(set) var loopEnd: CMTime?
  private var loopObserver: Any?
  private(set) var isSeeking = false
  var currentTime: CMTime {
    // setRate(_:time:) updates the rate synchronously but the timebase asynchronously.
    synchronizer.rate == 0 ? position : synchronizer.currentTime()
  }

  func presentationTime(at hostTime: CFTimeInterval) -> CMTime {
    guard synchronizer.rate != 0 else { return position }
    return synchronizer.timebase.mediaTime(atHostTime: hostTime)
  }

  static let queueCapacity = 4
  var queuedCount: Int { queuedPictures.count }
  var nextFrameTime: CMTime? {
    queuedPictures.first { $0.time > (picture?.time ?? position) }?.time
  }
  // Menu validation changes only when the first picture arrives or the video clears.
  private(set) var canCopyFrame = false
  @ObservationIgnored var submittedFrame: RenderedFrame? {
    didSet {
      if (oldValue == nil) != (submittedFrame == nil) { canCopyFrame = submittedFrame != nil }
    }
  }
  var statistics: PlaybackStatistics?
  @ObservationIgnored private(set) var pcmFormat: AudioStreamBasicDescription?
  var subtitleError: String?
  private var subtitleTask: Task<Void, Never>?
  var subtitleLabel: String {
    switch subtitleSelection {
    case .external(let url): url.lastPathComponent
    case .embedded(let id):
      info?.subtitleTracks.first { $0.id == id }?.label
        ?? String(localized: "Off", comment: "No subtitle track selected")
    case nil: String(localized: "Off", comment: "No subtitle track selected")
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
    statistics?.resetInterval()
    if isPlaying {
      startWhenReady()
    } else {
      synchronizer.rate = 0
      if !isSeeking && !isScrubbing { position = synchronizer.currentTime() }
      selectPicture(at: position)
    }
    updateSnapshot()
  }

  // A slider value in seconds can lose the last fraction of a sample when rounded.
  func timelineTime(for seconds: Double) -> CMTime {
    seconds >= duration.seconds
      ? duration : CMTime(seconds: max(0, seconds), preferredTimescale: 1_000_000)
  }

  func seek(to time: CMTime) {
    preroll(at: min(max(.zero, time), duration), seeking: true)
  }

  // The slider and trackpad preview a target without moving the playback cursor.
  func scrub(to seconds: Double) {
    if !isScrubbing {
      statistics?.resetInterval()
      position = currentTime
      synchronizer.rate = 0
      updateSnapshot()
    }
    scrubPosition = min(duration.seconds, max(0, seconds))
  }

  func cancelScrub() {
    guard isScrubbing else { return }
    scrubPosition = nil
    startWhenReady()
  }

  func setLoopStart(_ time: CMTime) {
    clearLoop()
    loopStart = time
  }

  func setLoopEnd(_ time: CMTime) {
    guard let start = loopStart, time > start else { return }
    setLoopStart(start)
    loopEnd = time
    loopObserver = synchronizer.addBoundaryTimeObserver(
      forTimes: [NSValue(time: time)], queue: .main
    ) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.isPlaying, !self.isSeeking, !self.isScrubbing, self.loopEnd == time,
          self.currentTime >= time
        else { return }
        self.seek(to: start)
      }
    }
    seek(to: start)
  }

  func clearLoop() {
    if let loopObserver { synchronizer.removeTimeObserver(loopObserver) }
    loopObserver = nil
    loopStart = nil
    loopEnd = nil
  }

  func setAudioDelay(_ milliseconds: Int) {
    guard info?.hasAudio == true, audioDelay != milliseconds else { return }
    audioDelay = milliseconds
    guard !isFinished else { return }
    startAudio(at: currentTime, seeking: true)
  }

  func subtitleTime(at time: CMTime) -> Int64 {
    time.convertScale(1000, method: .roundTowardZero).value - Int64(subtitleDelay)
  }

  func selectSubtitle(_ selection: SubtitleSelection?) {
    subtitleTask?.cancel()
    subtitleError = nil
    guard let selection, let info else {
      subtitleSelection = nil
      subtitleTrack = nil
      subtitleDelay = 0
      return
    }
    subtitleTask = Task {
      do {
        let track = try await SubtitleTrack.load(selection, for: info)
        try Task.checkCancellation()
        subtitleSelection = selection
        subtitleDelay = 0
        subtitleTrack = track
      } catch {
        if !Task.isCancelled {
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
    audioDelay = 0
    info.audioTrack = track
    self.info = info
    duration = info.duration
    let now = currentTime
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
    guard !isClosed else { return }
    clearLoop()
    isClosed = true
    isSeeking = false
    scrubPosition = nil
    isPlaying = false
    selectSubtitle(nil)
    info = nil
    onFinish = nil
    snapshot = nil
    interrupt()
    Task { [reader, preview, audioTask, videoTask] in
      await preview.close()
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
    submittedFrame = nil
  }

  func fail(_ error: Error) {
    close()
    self.error = error
  }

  private func preroll(at target: CMTime, seeking: Bool) {
    guard let info else { return }
    statistics?.resetInterval()
    isSeeking = true
    scrubPosition = nil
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
    let delay = audioOffset
    audioTask = replace(audioTask) {
      if seeking {
        let interval = try await self.reader.audio.seek(to: target, trackID: track.id, delay: delay)
        try Task.checkCancellation()
        if self.info?.audioFrameDuration != interval { self.info?.audioFrameDuration = interval }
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
    guard
      bufferedAudioEnd != nil && isVideoReady && !isFinished && !isScrubbing
        && synchronizer.rate == 0
    else {
      return
    }
    isSeeking = false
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
      elapsedTime: currentTime.seconds, timestamp: .now)
  }

  private func feedVideo(_ availableSlots: AsyncStream<Void>, from target: CMTime) async throws {
    var iterator = availableSlots.makeAsyncIterator()
    var end = CMTime.zero
    while true {
      if queuedPictures.count >= Self.queueCapacity {
        guard await iterator.next() != nil else { return }
        try Task.checkCancellation()
        continue
      }
      guard let next = try await reader.nextPicture() else { break }
      try Task.checkCancellation()
      if openingSize == nil { openingSize = next.displaySize }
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
      if due != nil, let statistics, synchronizer.rate > 0 { statistics.skipped += 1 }
      due = queuedPictures.removeFirst()
    }
    if due != nil { videoQueueSpace?.yield() }
    if let decodedVideoEnd, let bufferedAudioEnd, let padding = info?.audioFrameDuration,
      time >= decodedVideoEnd,
      // A positive offset extends playback, but doesn't create an audio-only scene.
      bufferedAudioEnd - max(.zero, audioOffset) - decodedVideoEnd > padding
    {
      if picture != nil { picture = nil }
    } else if let due {
      let format = due.format
      if videoFormat != format { videoFormat = format }
      picture = due
    }
  }

  private func feedAudio() async throws {
    guard let receiver else { return }
    while let sample = try await reader.audio.nextBuffer() {
      try Task.checkCancellation()
      pcmFormat = sample.formatDescription.audioStreamBasicDescription
      let result = try await receiver.enqueue(CMReadySampleBuffer(sample))
      try Task.checkCancellation()
      switch result {
      case .enqueued: break
      case .enqueuedWithSuggestedFlush(let reasons):
        let time = reasons.compactMap { reason -> CMTime? in
          if case .wasFlushedAutomatically(let time) = reason, time.isNumeric { return time }
          return nil
        }.first
        startAudio(at: time ?? currentTime, seeking: true)
        return
      case .cancelledDueToFlush: return
      case .cancelledDueToError(let error): throw error
      @unknown default: throw PlaybackError("Audio output stopped.")
      }
      let firstBuffer = bufferedAudioEnd == nil
      bufferedAudioEnd = max(
        bufferedAudioEnd ?? .zero, sample.presentationTimeStamp + sample.duration)
      if firstBuffer { startWhenReady() }
    }
    // At EOF, seeking may trim all PCM. The decoder still knows where the audio ended.
    let decodedEnd = await reader.audio.decodedEnd
    try Task.checkCancellation()
    bufferedAudioEnd = bufferedAudioEnd ?? decodedEnd
    didFinishReadingAudio = true
    startWhenReady()
    scheduleEndIfDrained()
    for await event in receiver.renderingEventsAfterFinishedEnqueuing {
      try Task.checkCancellation()
      switch event {
      case .wasFlushedAutomatically(let time):
        startAudio(at: time.isNumeric ? time : currentTime, seeking: true)
      case .outputConfigurationChanged: startAudio(at: currentTime, seeking: true)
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
    guard endObserver != nil, duration == end, currentTime >= end else {
      return
    }
    if isPlaying, let start = loopStart, let stop = loopEnd, stop <= end {
      seek(to: start)
      return
    }
    selectPicture(at: end)
    interrupt()
    synchronizer.setRate(0, time: end)
    position = end
    statistics?.resetInterval()
    let wasPlaying = isPlaying
    isPlaying = false
    isSeeking = false
    isFinished = true
    updateSnapshot()
    onFinish?(wasPlaying)
  }
}
