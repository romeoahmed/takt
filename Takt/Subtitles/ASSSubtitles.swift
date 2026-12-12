// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CLibass
import Foundation

/// FFmpeg's plain-text packets can be laid out again without touching the live track.
/// libass stores collision state on the events themselves, even across renderers.
struct CaptionScript: Sendable {
  let header: Data
  var fonts: [(name: String, data: Data)] = []
  var cues: [(start: Int64, duration: Int64, packet: String)] = []

  @concurrent func tiles(at time: Int64, picture: VideoPicture) async throws -> [SubtitleTile] {
    let script = try ASSSubtitles(.copy(self))
    for cue in cues where cue.start <= time && time < cue.start + cue.duration {
      script.append(cue.packet, start: cue.start, duration: cue.duration)
    }
    return script.tiles(at: time, size: picture.displaySize, picture: picture, refresh: true) ?? []
  }
}

/// Owns the libass objects for one text track, including the file's attached fonts.
final class ASSSubtitles {
  private let library: OpaquePointer
  private let renderer: OpaquePointer
  private let track: UnsafeMutablePointer<ASS_Track>
  let isPlainText: Bool
  private(set) var captions: CaptionScript?
  private var frameSize = CGSize.zero

  var scriptSize: CGSize? {
    let script = track.pointee
    guard script.PlayResX > 0 && script.PlayResY > 0 else { return nil }
    return CGSize(width: Int(script.PlayResX), height: Int(script.PlayResY))
  }

  enum Source {
    case script(URL)
    case packets(MediaInput, AVCodecContext)
    case copy(CaptionScript)
  }

  init(_ source: Source) throws {
    guard let library = ass_library_init() else {
      throw PlaybackError.subtitles("Could not start the subtitle library.")
    }
    ass_set_extract_fonts(library, 1)
    let loadedTrack: UnsafeMutablePointer<ASS_Track>?
    switch source {
    case .script(let url):
      isPlainText = false
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      loadedTrack = url.withUnsafeFileSystemRepresentation { ass_read_file(library, $0, nil) }
    case .packets(_, let codec):
      isPlainText = codec.codec_id != AV_CODEC_ID_ASS && codec.codec_id != AV_CODEC_ID_SSA
      loadedTrack = ass_new_track(library)
    case .copy:
      isPlainText = true
      loadedTrack = ass_new_track(library)
    }
    guard let track = loadedTrack else {
      ass_library_done(library)
      throw PlaybackError("Could not load the subtitle track.")
    }
    guard let renderer = ass_renderer_init(library) else {
      ass_free_track(track)
      ass_library_done(library)
      throw PlaybackError.subtitles("Could not start subtitle rendering.")
    }
    self.library = library
    self.track = track
    self.renderer = renderer
    switch source {
    case .script: break
    case .packets(let input, let codec):
      let header =
        codec.subtitle_header.map { Data(bytes: $0, count: Int(codec.subtitle_header_size)) }
        ?? Data()
      if isPlainText { captions = CaptionScript(header: header) }
      addFonts(from: input)
      configureScript(header)
    case .copy(let script):
      for (name, data) in script.fonts {
        data.withUnsafeBytes { bytes in
          ass_add_font(
            library, name, bytes.bindMemory(to: CChar.self).baseAddress, Int32(bytes.count))
        }
      }
      configureScript(script.header)
    }
    // Font selection includes both embedded fonts and fonts available through Core Text.
    ass_set_fonts(renderer, nil, "Helvetica", Int32(ASS_FONTPROVIDER_CORETEXT.rawValue), nil, 1)
  }

  deinit {
    ass_free_track(track)
    ass_renderer_done(renderer)
    ass_library_done(library)
  }

  private func addFonts(from input: MediaInput) {
    for case let stream? in input.streams {
      let parameters = stream.pointee.codecpar.pointee
      guard parameters.codec_type == AVMEDIA_TYPE_ATTACHMENT,
        [AV_CODEC_ID_TTF, AV_CODEC_ID_OTF].contains(parameters.codec_id),
        let data = parameters.extradata,
        let filename = av_dict_get(stream.pointee.metadata, "filename", nil, 0)
      else { continue }
      // Only converted captions need to recreate the font selection for a frame copy.
      captions?.fonts.append(
        (
          String(cString: filename.pointee.value),
          Data(bytes: data, count: Int(parameters.extradata_size))
        ))
      ass_add_font(
        library, filename.pointee.value,
        UnsafeRawPointer(data).assumingMemoryBound(to: CChar.self), parameters.extradata_size)
    }
  }

  private func configureScript(_ header: Data) {
    header.withUnsafeBytes { bytes in
      if let base = bytes.bindMemory(to: CChar.self).baseAddress, !bytes.isEmpty {
        ass_process_codec_private(track, base, Int32(bytes.count))
      }
    }
    // Converted cues use square pixels and wrap within the visible viewport.
    if isPlainText {
      ass_set_pixel_aspect(renderer, 1)
      ass_track_set_feature(track, ASS_FEATURE_WRAP_UNICODE, 1)
    }
  }

  func append(_ event: UnsafePointer<CChar>, start: Int64, duration: Int64) {
    captions?.cues.append((start, duration, String(cString: event)))
    ass_process_chunk(track, event, Int32(strlen(event)), start, duration)
  }

  private var masks: [SubtitlePixels] = []

  func tiles(at milliseconds: Int64, size: CGSize, picture: VideoPicture, refresh: Bool)
    -> [SubtitleTile]?
  {
    // Tile bounds are normalized. Let Metal magnify the masks beyond 4K.
    let scale = min(1, 4096 / max(size.width, size.height))
    let size = CGSize(
      width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded())
    )
    let resized = size != frameSize
    frameSize = size
    ass_set_storage_size(
      renderer, Int32(picture.orientedStorageSize.width.rounded()),
      Int32(picture.orientedStorageSize.height.rounded()))
    ass_set_frame_size(renderer, Int32(size.width), Int32(size.height))
    var change: Int32 = 0
    var node = ass_render_frame(renderer, track, milliseconds, &change)
    guard refresh || change != 0 || resized else { return nil }
    var tiles: [SubtitleTile] = []
    while let image = node?.pointee {
      node = image.next
      guard image.w > 0, image.h > 0, let bytes = image.bitmap else { continue }
      let w = Int(image.w)
      let h = Int(image.h)
      // libass reports position-only changes separately. Its bitmap pointers expire on the next call.
      let pixels: SubtitlePixels
      if change != 2 && !resized && tiles.count < masks.count {
        pixels = masks[tiles.count]
      } else {
        var mask = Data(capacity: w * h)
        for row in 0..<h { mask.append(bytes + row * Int(image.stride), count: w) }
        pixels = SubtitlePixels(mask)
      }
      let color = image.color
      let rgb =
        SIMD3<Float>(Float(color >> 24), Float(color >> 16 & 255), Float(color >> 8 & 255)) / 255
      let tint = SIMD4(
        Self.subtitleRGB(rgb, matrix: track.pointee.YCbCrMatrix, picture: picture),
        Float(255 - (color & 255)) / 255)
      let bounds = CGRect(
        x: Double(image.dst_x) / size.width, y: Double(image.dst_y) / size.height,
        width: Double(w) / size.width, height: Double(h) / size.height)
      tiles.append(SubtitleTile(width: w, height: h, bounds: bounds, pixels: pixels, tint: tint))
    }
    masks = tiles.map(\.pixels)
    return tiles
  }

  private static func subtitleRGB(
    _ rgb: SIMD3<Float>, matrix: ASS_YCbCrMatrix, picture: VideoPicture
  ) -> SIMD3<Float> {
    guard matrix != YCBCR_NONE, picture.hdr == nil else { return rgb }
    // ASS colors describe RGB before the script’s YCbCr matrix and range are applied.
    let scriptMatrix: YCbCrMatrix
    switch matrix {
    case YCBCR_BT709_PC, YCBCR_BT709_TV: scriptMatrix = .bt709
    case YCBCR_SMPTE240M_PC, YCBCR_SMPTE240M_TV: scriptMatrix = .smpte240M
    case YCBCR_FCC_PC, YCBCR_FCC_TV: scriptMatrix = .fcc
    default: scriptMatrix = .bt601
    }
    let scriptIsFullRange = [YCBCR_BT709_PC, YCBCR_BT601_PC, YCBCR_SMPTE240M_PC, YCBCR_FCC_PC]
      .contains(matrix)
    if scriptMatrix == picture.matrix && scriptIsFullRange == picture.isFullRange { return rgb }
    let scriptLuma = scriptMatrix.coefficients
    let videoLuma = picture.matrix.coefficients
    var y = rgb.x * scriptLuma.x + rgb.y * (1 - scriptLuma.x - scriptLuma.y) + rgb.z * scriptLuma.y
    var cb = (rgb.z - y) / (2 * (1 - scriptLuma.y))
    var cr = (rgb.x - y) / (2 * (1 - scriptLuma.x))
    if scriptIsFullRange != picture.isFullRange {
      y = scriptIsFullRange ? (255 * y - 16) / 219 : (219 * y + 16) / 255
      let scale: Float = scriptIsFullRange ? 255 / 224 : 224 / 255
      cb *= scale
      cr *= scale
    }
    let r = y + 2 * (1 - videoLuma.x) * cr
    let b = y + 2 * (1 - videoLuma.y) * cb
    let g = (y - r * videoLuma.x - b * videoLuma.y) / (1 - videoLuma.x - videoLuma.y)
    return SIMD3(r, g, b).clamped(lowerBound: .zero, upperBound: .one)
  }
}
