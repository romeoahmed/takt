// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CLibass
import CoreGraphics
import Foundation

/// Owns the libass objects for one text track, including the file's attached fonts.
final class ASSSubtitles {
  private let library: OpaquePointer
  private let renderer: OpaquePointer
  private let track: UnsafeMutablePointer<ASS_Track>
  let isPlainText: Bool
  private var frameSize = CGSize.zero

  var scriptSize: CGSize? {
    let script = track.pointee
    guard script.PlayResX > 0 && script.PlayResY > 0 else { return nil }
    return CGSize(width: Int(script.PlayResX), height: Int(script.PlayResY))
  }

  enum Source {
    case script(URL)
    case packets(MediaInput, AVCodecContext)
  }

  init(_ source: Source) throws {
    guard let library = ass_library_init() else {
      throw PlaybackError("Could not start the subtitle library.")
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
    }
    guard let track = loadedTrack else {
      ass_library_done(library)
      throw PlaybackError("Could not load the subtitle track.")
    }
    guard let renderer = ass_renderer_init(library) else {
      ass_free_track(track)
      ass_library_done(library)
      throw PlaybackError("Could not start subtitle rendering.")
    }
    self.library = library
    self.track = track
    self.renderer = renderer
    if case .packets(let input, let codec) = source {
      addFonts(from: input)
      configureScript(from: codec)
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
      ass_add_font(
        library, filename.pointee.value,
        UnsafeRawPointer(data).assumingMemoryBound(to: CChar.self), parameters.extradata_size)
    }
  }

  private func configureScript(from codec: AVCodecContext) {
    if let header = codec.subtitle_header {
      ass_process_codec_private(
        track, UnsafeRawPointer(header).assumingMemoryBound(to: CChar.self),
        codec.subtitle_header_size)
    }
    // Converted cues use square pixels and wrap within the visible viewport.
    if isPlainText {
      ass_set_pixel_aspect(renderer, 1)
      ass_track_set_feature(track, ASS_FEATURE_WRAP_UNICODE, 1)
    }
  }

  func append(_ event: UnsafeMutablePointer<CChar>, start: Int64, duration: Int64) {
    ass_process_chunk(track, event, Int32(strlen(event)), start, duration)
  }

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
      // libass only guarantees the visible bytes of the last row.
      var mask = Data(capacity: w * h)
      for row in 0..<h { mask.append(bytes + row * Int(image.stride), count: w) }
      let color = image.color
      let rgb =
        SIMD3<Float>(Float(color >> 24), Float(color >> 16 & 255), Float(color >> 8 & 255)) / 255
      let tint = SIMD4(
        Self.subtitleRGB(rgb, matrix: track.pointee.YCbCrMatrix, picture: picture),
        Float(255 - (color & 255)) / 255)
      let bounds = CGRect(
        x: Double(image.dst_x) / size.width, y: Double(image.dst_y) / size.height,
        width: Double(w) / size.width, height: Double(h) / size.height)
      tiles.append(SubtitleTile(width: w, height: h, bounds: bounds, bytes: mask, tint: tint))
    }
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
