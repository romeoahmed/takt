// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CoreMedia
import Foundation

enum SubtitleSelection: Hashable {
  static let fileExtensions = ["ass", "ssa", "srt", "vtt", "sup"]

  case embedded(Int32)
  case external(URL)
}

final class SubtitlePixels: Sendable {
  let data: Data
  init(_ data: Data) { self.data = data }
}

struct SubtitleTile: Sendable {
  let width: Int
  let height: Int
  var bounds: CGRect  // Fraction of the displayed video, measured from its top left.
  let pixels: SubtitlePixels
  var bytes: Data { pixels.data }
  // Text tiles contain a coverage mask and tint. Bitmap tiles contain BGRA pixels.
  let tint: SIMD4<Float>?
}

private struct BitmapCue {
  struct Image {
    let width: Int
    let height: Int
    let bounds: CGRect
    let compressedPixels: Data

    func tile() throws -> SubtitleTile {
      try SubtitleTile(
        width: width, height: height, bounds: bounds,
        pixels: SubtitlePixels((compressedPixels as NSData).decompressed(using: .lzfse) as Data),
        tint: nil)
    }
  }

  let start: Int64
  let end: Int64
  let images: [Image]
}

final class SubtitleTrack {
  private enum Content {
    case text(ASSSubtitles)
    case bitmap([BitmapCue], canvas: CGSize?)
  }

  private let content: Content
  var captions: CaptionScript? {
    if case .text(let script) = content { return script.captions }
    return nil
  }

  var rendererName: String {
    switch content {
    case .bitmap: String(localized: "Bitmap", comment: "Image-based subtitles")
    case .text: "libass"
    }
  }
  var layout: MediaField? {
    switch content {
    case .bitmap(_, let canvas):
      return canvas.map {
        .init(
          LocalizedStringResource(
            "Canvas", comment: "Pixel dimensions of the bitmap subtitle canvas"),
          "\(Int($0.width)) × \(Int($0.height))")
      }
    case .text(let script):
      guard !script.isPlainText, let size = script.scriptSize else { return nil }
      return .init("Script Size", "\(Int(size.width)) × \(Int(size.height))")
    }
  }

  private var displayedBitmap: Int?

  private init(_ content: Content) {
    self.content = content
  }

  /// Loads the selected stream on its own cursor. Rendering and seeking then need no file I/O.
  @concurrent static func load(_ selection: SubtitleSelection, for media: MediaInfo) async throws
    -> sending SubtitleTrack
  {
    let content: Content
    switch selection {
    case .embedded(let streamIndex):
      content = try read(
        MediaInput(media.url), streamIndex: streamIndex, origin: media.origin,
        videoSize: media.videoRasterSize)
    case .external(let url) where ["ass", "ssa"].contains(url.pathExtension.lowercased()):
      // libass reads standalone script headers, styles and embedded fonts together.
      content = .text(try ASSSubtitles(.script(url)))
    case .external(let url):
      let input = try MediaInput(url)
      let index = input.preferredStreamIndex(of: AVMEDIA_TYPE_SUBTITLE)
      content = try read(input, streamIndex: index, origin: .zero, videoSize: media.videoRasterSize)
    }
    try Task.checkCancellation()
    return SubtitleTrack(content)
  }

  private static func read(
    _ input: MediaInput, streamIndex: Int32, origin: CMTime, videoSize: CGSize
  ) throws
    -> Content
  {
    guard let stream = input.selectStream(streamIndex)?.pointee,
      stream.codecpar.pointee.codec_type == AVMEDIA_TYPE_SUBTITLE,
      let decoder = avcodec_find_decoder(stream.codecpar.pointee.codec_id)
    else { throw PlaybackError("The file has no supported subtitle track.") }
    var context = avcodec_alloc_context3(decoder)
    var packetStorage = av_packet_alloc()
    defer {
      avcodec_free_context(&context)
      av_packet_free(&packetStorage)
    }
    guard let codec = context, let packet = packetStorage else {
      throw PlaybackError.subtitles("Could not allocate the subtitle decoder.")
    }
    try checkFFmpeg(avcodec_parameters_to_context(codec, stream.codecpar))
    codec.pointee.pkt_timebase = stream.time_base
    try checkFFmpeg(avcodec_open2(codec, decoder, nil))
    let isBitmap =
      avcodec_descriptor_get(decoder.pointee.id).pointee.props & AV_CODEC_PROP_BITMAP_SUB != 0
    let text = isBitmap ? nil : try ASSSubtitles(.packets(input, codec.pointee))
    var cues: [BitmapCue] = []
    var firstCanvas: CGSize?

    while true {
      try Task.checkCancellation()
      let read = av_read_frame(input.context, packet)
      if read == TaktEndOfFile { break }
      try checkFFmpeg(read)
      defer { av_packet_unref(packet) }
      guard packet.pointee.stream_index == streamIndex else { continue }
      var subtitle = AVSubtitle()
      var received: Int32 = 0
      defer { avsubtitle_free(&subtitle) }
      try checkFFmpeg(avcodec_decode_subtitle2(codec, &subtitle, &received, packet))
      guard received != 0, subtitle.pts != TaktNoTimestamp else { continue }
      let timestamp = CMTime(value: subtitle.pts, timescale: AV_TIME_BASE) - origin
      let milliseconds = timestamp.convertScale(1000, method: .roundHalfAwayFromZero).value
      let start = milliseconds + Int64(subtitle.start_display_time)
      let end = milliseconds + Int64(subtitle.end_display_time)
      let rectangles = UnsafeBufferPointer(start: subtitle.rects, count: Int(subtitle.num_rects))
      if let text {
        for case let rect? in rectangles {
          if let event = rect.pointee.ass {
            text.append(event, start: start, duration: end - start)
          }
        }
      } else {
        // DVD program streams often omit the subtitle canvas supplied by a VobSub index.
        let canvas =
          codec.pointee.width > 0 && codec.pointee.height > 0
          ? CGSize(width: Int(codec.pointee.width), height: Int(codec.pointee.height)) : videoSize
        if firstCanvas == nil && canvas.width > 0 && canvas.height > 0 { firstCanvas = canvas }
        let images = try rectangles.compactMap { rect -> BitmapCue.Image? in
          guard let rect else { return nil }
          return try bitmap(rect.pointee, canvas: canvas)
        }
        cues.append(BitmapCue(start: start, end: end, images: images))
      }
    }
    if let text { return .text(text) }
    return .bitmap(cues.sorted { $0.start < $1.start }, canvas: firstCanvas)
  }

  private static func bitmap(
    _ rect: AVSubtitleRect, canvas: CGSize
  ) throws -> BitmapCue.Image? {
    let w = Int(rect.w)
    let h = Int(rect.h)
    guard w > 0, h > 0, canvas.width > 0, canvas.height > 0,
      let indices = rect.data.0, let palette = rect.data.1
    else { return nil }
    let colors = UnsafeRawPointer(palette).assumingMemoryBound(to: UInt32.self)
    var pixels = Data(count: w * h * 4)
    pixels.withUnsafeMutableBytes { bytes in
      let output = bytes.bindMemory(to: UInt32.self)
      for row in 0..<h {
        for x in 0..<w {
          let index = Int(indices[row * Int(rect.linesize.0) + x])
          output[row * w + x] = index < rect.nb_colors ? colors[index] : 0
        }
      }
    }
    let bounds = CGRect(
      x: Double(rect.x) / Double(canvas.width), y: Double(rect.y) / Double(canvas.height),
      width: Double(w) / Double(canvas.width), height: Double(h) / Double(canvas.height))
    return try BitmapCue.Image(
      width: w, height: h, bounds: bounds,
      compressedPixels: (pixels as NSData).compressed(using: .lzfse) as Data)
  }

  /// Returns nil to reuse the last textures and an empty array to clear the overlay.
  func tiles(
    at milliseconds: Int64, size: CGSize, picture: VideoPicture, refresh: Bool = false,
    viewport: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), bottomInset: CGFloat = 0
  )
    throws
    -> [SubtitleTile]?
  {
    switch content {
    case .text(let text):
      guard text.isPlainText else {
        return text.tiles(at: milliseconds, size: size, picture: picture, refresh: refresh)
      }
      // Keep ordinary captions inside the visible crop. Authored coordinates follow the film.
      let visible = CGSize(
        width: viewport.width * size.width, height: viewport.height * size.height)
      guard
        let tiles = text.tiles(at: milliseconds, size: visible, picture: picture, refresh: refresh)
      else { return nil }
      // Shift the whole caption together so controls never change the font size or wrapping.
      let bounds = tiles.reduce(CGRect.null) { $0.union($1.bounds) }
      let shift = max(0, min(bounds.minY, bounds.maxY - (1 - bottomInset)))
      return tiles.map { tile in
        let rect = tile.bounds
        var result = tile
        result.bounds = CGRect(
          x: viewport.minX + rect.minX * viewport.width,
          y: viewport.minY + (rect.minY - shift) * viewport.height,
          width: rect.width * viewport.width, height: rect.height * viewport.height)
        return result
      }
    case .bitmap(let cues, _):
      // A new display set replaces the previous one, even when the new set has no images.
      let index = cues.index(atOrBefore: milliseconds, by: \.start).flatMap {
        milliseconds < cues[$0].end ? $0 : nil
      }
      guard refresh || index != displayedBitmap else { return nil }
      displayedBitmap = index
      guard let index else { return [] }
      return try cues[index].images.map { try $0.tile() }
    }
  }
}
