// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CoreMedia
import Foundation

struct FFmpegError: LocalizedError {
  let status: Int32
  var errorDescription: String? { String(localized: "Takt couldn’t read the media in this file.") }

  var diagnostic: String {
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
    guard let storage else { throw PlaybackError.decoding("Could not allocate the media reader.") }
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

  func preferredStreamIndex(of type: AVMediaType, relatedTo index: Int32 = -1) -> Int32 {
    // Supplying a decoder result excludes streams the linked FFmpeg cannot decode.
    var decoder: UnsafePointer<AVCodec>?
    return av_find_best_stream(context, type, -1, index, &decoder, 0)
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
