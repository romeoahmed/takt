// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CoreMedia
import Foundation

struct FFmpegError: LocalizedError {
  let status: Int32
  var errorDescription: String? {
    withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(AV_ERROR_MAX_STRING_SIZE)) {
      String(cString: av_make_error_string($0.baseAddress, $0.count, status))
    }
  }
}

func checkFFmpeg(_ status: Int32) throws {
  guard status < 0 else { return }
  try Task.checkCancellation()
  throw FFmpegError(status: status)
}

func mediaTime(_ ticks: Int64, in timeBase: AVRational) -> CMTime {
  guard ticks != TaktNoTimestamp, timeBase.num > 0, timeBase.den > 0 else { return .invalid }
  return CMTimeMultiply(CMTime(value: ticks, timescale: timeBase.den), multiplier: timeBase.num)
}

extension Array {
  /// Finds the last entry starting at or before the target in a sorted timeline.
  func index<Time: Comparable>(atOrBefore target: Time, by start: KeyPath<Element, Time>) -> Int? {
    var low = startIndex
    var high = endIndex
    while low < high {
      let mid = low + (high - low) / 2
      if self[mid][keyPath: start] <= target { low = mid + 1 } else { high = mid }
    }
    return low == startIndex ? nil : low - 1
  }
}

extension AVStream {
  func bounds(relativeTo origin: CMTime) -> (start: CMTime, end: CMTime) {
    let pts = mediaTime(start_time, in: time_base)
    let start = pts.isNumeric ? pts - origin : .zero
    return (start, duration > 0 ? start + mediaTime(duration, in: time_base) : .invalid)
  }
}

/// One demux cursor and the sandbox access needed for its lifetime.
final class MediaInput {
  let url: URL
  private let hasSecurityScope: Bool
  private var storage: UnsafeMutablePointer<AVFormatContext>?
  var context: UnsafeMutablePointer<AVFormatContext> { storage! }

  init(_ url: URL) throws {
    self.url = url
    hasSecurityScope = url.startAccessingSecurityScopedResource()
    guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
    else {
      throw PlaybackError("Choose a local media file.")
    }
    storage = avformat_alloc_context()
    guard let storage else { throw PlaybackError("Could not allocate the media reader.") }
    storage.pointee.interrupt_callback.callback = { _ in Task.isCancelled ? 1 : 0 }
    try url.withUnsafeFileSystemRepresentation {
      try checkFFmpeg(avformat_open_input(&self.storage, $0, nil, nil))
    }
    try checkFFmpeg(avformat_find_stream_info(context, nil))
  }

  var streams: UnsafeBufferPointer<UnsafeMutablePointer<AVStream>?> {
    let format = context.pointee
    return UnsafeBufferPointer(start: format.streams, count: Int(format.nb_streams))
  }

  func selectStream(_ index: Int32) -> UnsafeMutablePointer<AVStream>? {
    guard streams.indices.contains(Int(index)), let selected = streams[Int(index)] else {
      return nil
    }
    for case let stream? in streams {
      stream.pointee.discard = stream == selected ? AVDISCARD_DEFAULT : AVDISCARD_ALL
    }
    return selected
  }

  deinit {
    avformat_close_input(&storage)
    if hasSecurityScope { url.stopAccessingSecurityScopedResource() }
  }
}

struct MediaTrack: Identifiable, Sendable {
  let id: Int32
  let title: String
  let codec: String
  let end: CMTime
  var label: String { "\(title) (\(codec))" }
}

struct Chapter: Identifiable, Sendable {
  let id: Int
  let title: String
  let start: CMTime
}

private func tag(_ key: String, in metadata: OpaquePointer?) -> String? {
  av_dict_get(metadata, key, nil, 0).map { String(cString: $0.pointee.value) }
}

struct MediaInfo: Sendable {
  let url: URL
  var audioFrameDuration: CMTime?
  var hasAudio: Bool { audioTrack != nil }
  var hasVideo: Bool { videoTrack != nil }
  let videoTrack: MediaTrack?
  let videoRasterSize: CGSize
  let audioTracks: [MediaTrack]
  var audioTrack: MediaTrack?
  let subtitleTracks: [MediaTrack]
  let chapters: [Chapter]
  let containerDuration: CMTime
  var duration: CMTime {
    func end(of track: MediaTrack?) -> CMTime {
      guard let track else { return .zero }
      return track.end.isNumeric ? track.end : containerDuration
    }
    return max(end(of: videoTrack), end(of: audioTrack))
  }
  let origin: CMTime
  let artwork: Data?
}

extension MediaInput {
  func inspect() throws -> MediaInfo {
    let format = context.pointee
    let origin =
      format.start_time == TaktNoTimestamp
      ? CMTime.zero : CMTime(value: format.start_time, timescale: AV_TIME_BASE)
    let videoTrack = preferred(
      tracks(AVMEDIA_TYPE_VIDEO, origin: origin), AVMEDIA_TYPE_VIDEO)
    let audioTracks = tracks(AVMEDIA_TYPE_AUDIO, origin: origin)
    let audioTrack = preferred(
      audioTracks, AVMEDIA_TYPE_AUDIO, relatedTo: videoTrack?.id ?? -1)
    let subtitleTracks = tracks(AVMEDIA_TYPE_SUBTITLE, origin: origin)
    let chapters = (0..<Int(format.nb_chapters)).compactMap { index -> Chapter? in
      guard let chapter = format.chapters[index]?.pointee else { return nil }
      let start = mediaTime(chapter.start, in: chapter.time_base) - origin
      guard start.isNumeric else { return nil }
      return Chapter(
        id: index, title: tag("title", in: chapter.metadata) ?? "Chapter \(index + 1)",
        start: max(.zero, start))
    }.sorted { $0.start < $1.start }
    guard videoTrack != nil || audioTrack != nil else {
      throw PlaybackError("The file has no supported audio or video track.")
    }
    let containerDuration = CMTime(value: max(0, format.duration), timescale: AV_TIME_BASE)
    let artwork = streams.lazy.compactMap { stream -> Data? in
      guard let stream = stream?.pointee,
        stream.disposition & AV_DISPOSITION_ATTACHED_PIC != 0,
        let bytes = stream.attached_pic.data, stream.attached_pic.size > 0
      else { return nil }
      return Data(bytes: bytes, count: Int(stream.attached_pic.size))
    }.first
    let videoRasterSize = videoTrack.map { track in
      let parameters = streams[Int(track.id)]!.pointee.codecpar.pointee
      return CGSize(width: Int(parameters.width), height: Int(parameters.height))
    }
    return MediaInfo(
      url: url, videoTrack: videoTrack, videoRasterSize: videoRasterSize ?? .zero,
      audioTracks: audioTracks, audioTrack: audioTrack, subtitleTracks: subtitleTracks,
      chapters: chapters,
      containerDuration: containerDuration, origin: origin,
      artwork: artwork)
  }

  private func tracks(_ type: AVMediaType, origin: CMTime) -> [MediaTrack] {
    streams.reduce(into: []) { tracks, stream in
      guard let stream = stream?.pointee, let parameters = stream.codecpar?.pointee,
        parameters.codec_type == type, avcodec_find_decoder(parameters.codec_id) != nil,
        stream.disposition & AV_DISPOSITION_ATTACHED_PIC == 0
      else { return }
      let codecName = String(cString: avcodec_get_name(parameters.codec_id))
      let codec: String =
        switch parameters.codec_id {
        case AV_CODEC_ID_H264: "H.264"
        case AV_CODEC_ID_DTS: "DTS"
        case AV_CODEC_ID_MPEG1VIDEO: "MPEG-1"
        case AV_CODEC_ID_MPEG2VIDEO: "MPEG-2"
        case AV_CODEC_ID_MPEG4: "MPEG-4"
        case AV_CODEC_ID_AC3: "AC-3"
        case AV_CODEC_ID_EAC3: "E-AC-3"
        case AV_CODEC_ID_TRUEHD: "TrueHD"
        case AV_CODEC_ID_OPUS: "Opus"
        case AV_CODEC_ID_VORBIS: "Vorbis"
        case AV_CODEC_ID_HDMV_PGS_SUBTITLE: "PGS"
        case AV_CODEC_ID_DVD_SUBTITLE: "VobSub"
        case AV_CODEC_ID_SUBRIP: "SubRip"
        case AV_CODEC_ID_WEBVTT: "WebVTT"
        case AV_CODEC_ID_MOV_TEXT: "Timed Text"
        default: codecName.hasPrefix("pcm_") ? "PCM" : codecName.uppercased()
        }
      let language = tag("language", in: stream.metadata).flatMap {
        $0 == "und" ? nil : Locale.current.localizedString(forLanguageCode: $0) ?? $0
      }
      let title = [tag("title", in: stream.metadata), language].compactMap { $0 }.joined(
        separator: " · ")
      tracks.append(
        MediaTrack(
          id: stream.index, title: title.isEmpty ? "Track \(tracks.count + 1)" : title,
          codec: codec,
          end: stream.bounds(relativeTo: origin).end))
    }
  }

  func preferredStreamIndex(of type: AVMediaType, relatedTo index: Int32 = -1) -> Int32 {
    // Supplying a decoder result excludes streams the linked FFmpeg cannot decode.
    var decoder: UnsafePointer<AVCodec>?
    return av_find_best_stream(context, type, -1, index, &decoder, 0)
  }

  private func preferred(_ tracks: [MediaTrack], _ type: AVMediaType, relatedTo id: Int32 = -1)
    -> MediaTrack?
  {
    let index = preferredStreamIndex(of: type, relatedTo: id)
    return tracks.first { $0.id == index } ?? tracks.first
  }
}
