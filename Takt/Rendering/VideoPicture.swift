// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CoreMedia
import CoreVideo
import Foundation

/// Keeps FFmpeg from recycling the surface while Core Video or Metal is reading it.
/// The frame pool tracks AVBufferRef ownership separately from pixel buffer retains.
private final class SurfaceLease: @unchecked Sendable {
  private var reference: UnsafeMutablePointer<AVBufferRef>?
  init(_ buffer: UnsafeMutablePointer<AVBufferRef>) throws {
    reference = av_buffer_ref(buffer)
    guard reference != nil else { throw PlaybackError.video("Could not retain the video surface.") }
  }
  deinit { av_buffer_unref(&reference) }
}

struct VideoPicture: Sendable {
  private let lease: SurfaceLease
  var id: ObjectIdentifier { ObjectIdentifier(lease) }
  let time: CMTime
  let duration: CMTime
  enum Decoder: String {
    case videoToolbox = "VideoToolbox"
    case dav1d
    case ffmpeg = "FFmpeg"
  }
  let decoder: Decoder
  let image: CVReadOnlyPixelBuffer

  let aperture: CGRect
  let transform: CGAffineTransform
  private let pixelAspectRatio: SIMD2<Int32>
  var pixelAspect: CGFloat { CGFloat(pixelAspectRatio.x) / CGFloat(pixelAspectRatio.y) }
  let orientedStorageSize: CGSize
  let displaySize: CGSize
  // Clip-space position and top-left-origin texture coordinates in strip order.
  let vertices:
    (
      topLeft: SIMD4<Float>, bottomLeft: SIMD4<Float>, topRight: SIMD4<Float>,
      bottomRight: SIMD4<Float>
    )
  let chromaOffset: SIMD2<Float>

  let isTenBit: Bool
  let isFullRange: Bool
  let hdr: HDRPresentation?
  let hdrPrimaries: HDRPrimaries
  let matrix: YCbCrMatrix
  var sampleRange: SIMD4<Float> {
    // P010 occupies the upper ten bits of a normalized 16-bit component.
    let maxCode: Float = isTenBit ? 65535 / 64 : 255
    let unit: Float = isTenBit ? 4 : 1
    let fullScale = maxCode / (isTenBit ? 1023 : 255)
    return isFullRange
      ? [0, fullScale, 128 * unit / maxCode, fullScale]
      : [16 * unit / maxCode, maxCode / (219 * unit), 128 * unit / maxCode, maxCode / (224 * unit)]
  }

  /// Values that can change midstream, independent of the frame's surface and timestamp.
  struct Format: Equatable {
    let decoder: Decoder
    let displaySize: CGSize
    let cleanAperture: CGSize?
    let pixelAspectRatio: SIMD2<Int32>
    let transform: CGAffineTransform
    let hdr: HDRPresentation?
  }

  var format: Format {
    let raster = CGSize(width: image.size.width, height: image.size.height)
    return Format(
      decoder: decoder, displaySize: displaySize,
      cleanAperture: aperture.size == raster && aperture.origin == .zero ? nil : aperture.size,
      pixelAspectRatio: pixelAspectRatio, transform: transform, hdr: hdr)
  }

  init(
    time: CMTime, duration: CMTime, decoder: Decoder, surface: UnsafeMutablePointer<AVFrame>,
    frame: UnsafeMutablePointer<AVFrame>, stream: UnsafeMutablePointer<AVStream>,
    input: UnsafeMutablePointer<AVFormatContext>?
  ) throws {
    let decoded = frame.pointee
    self.time = time
    self.duration = duration
    self.decoder = decoder
    guard let storage = surface.pointee.data.3, let buffer = surface.pointee.buf.0 else {
      throw PlaybackError.video("The decoded picture has no pixel buffer.")
    }
    lease = try SurfaceLease(buffer)
    nonisolated(unsafe) let pixels = Unmanaged<CVPixelBuffer>.fromOpaque(storage)
      .takeUnretainedValue()
    image = CVReadOnlyPixelBuffer(unsafeBuffer: pixels)
    let format = image.pixelFormatType.rawValue
    switch format {
    case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: (isTenBit, isFullRange) = (false, false)
    case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: (isTenBit, isFullRange) = (false, true)
    case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: (isTenBit, isFullRange) = (true, false)
    case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: (isTenBit, isFullRange) = (true, true)
    default: throw PlaybackError.video("The decoded surface is not bi-planar 4:2:0 video.")
    }
    hdr = HDRPresentation(frame: frame, parameters: stream.pointee.codecpar)
    let primaries =
      decoded.color_primaries == AVCOL_PRI_UNSPECIFIED
      ? stream.pointee.codecpar.pointee.color_primaries : decoded.color_primaries
    hdrPrimaries =
      switch primaries {
      case AVCOL_PRI_BT709: HDRPrimariesBT709
      case AVCOL_PRI_SMPTE432: HDRPrimariesDisplayP3
      default: HDRPrimariesBT2020
      }
    let sar = av_guess_sample_aspect_ratio(input, stream, frame)
    let pixelWidth = sar.num > 0 && sar.den > 0 ? CGFloat(sar.num) / CGFloat(sar.den) : 1
    let size = image.size
    let aperture = Self.visibleRect(decoded, in: stream, bufferSize: size)
    guard aperture.width > 0, aperture.height > 0 else {
      throw PlaybackError("The video has no visible picture area.")
    }
    let rect = CGRect(x: 0, y: 0, width: aperture.width * pixelWidth, height: aperture.height)
    let transform = Self.displayTransform(frame, stream)
    self.aperture = aperture
    self.transform = transform
    pixelAspectRatio = pixelWidth == 1 ? [1, 1] : [sar.num, sar.den]
    orientedStorageSize = aperture.applying(transform).size
    let bounds = rect.applying(transform)
    guard bounds.width > 0, bounds.height > 0 else {
      throw PlaybackError("The video has invalid display dimensions.")
    }
    displaySize = bounds.size

    func vertex(_ u: CGFloat, _ v: CGFloat) -> SIMD4<Float> {
      let p = CGPoint(x: u * rect.width, y: v * rect.height).applying(transform)
      return SIMD4(
        Float(2 * (p.x - bounds.minX) / bounds.width - 1),
        Float(1 - 2 * (p.y - bounds.minY) / bounds.height),
        Float((aperture.minX + u * aperture.width) / CGFloat(size.width)),
        Float((aperture.minY + v * aperture.height) / CGFloat(size.height)))
    }
    vertices = (vertex(0, 0), vertex(0, 1), vertex(1, 0), vertex(1, 1))

    matrix = try YCbCrMatrix(
      space: decoded.colorspace == AVCOL_SPC_UNSPECIFIED
        ? stream.pointee.codecpar.pointee.color_space : decoded.colorspace,
      imageHeight: Int(aperture.height), hdr: hdr != nil)
    var x: Int32 = 0
    var y: Int32 = 128
    let chromaLocation =
      decoded.chroma_location == AVCHROMA_LOC_UNSPECIFIED
      ? stream.pointee.codecpar.pointee.chroma_location : decoded.chroma_location
    if chromaLocation != AVCHROMA_LOC_UNSPECIFIED {
      try checkFFmpeg(av_chroma_location_enum_to_pos(&x, &y, chromaLocation))
    }
    chromaOffset = SIMD2(
      (0.5 - Float(x) / 256) / Float(size.width), (0.5 - Float(y) / 256) / Float(size.height))
  }

  private static func visibleRect(
    _ frame: AVFrame, in stream: UnsafeMutablePointer<AVStream>, bufferSize: CVImageSize
  ) -> CGRect {
    var left = Int(frame.crop_left)
    var top = Int(frame.crop_top)
    var right = min(Int(frame.width) - Int(frame.crop_right), bufferSize.width)
    var bottom = min(Int(frame.height) - Int(frame.crop_bottom), bufferSize.height)
    let parameters = stream.pointee.codecpar.pointee
    if let crop = av_packet_side_data_get(
      parameters.coded_side_data, parameters.nb_coded_side_data, AV_PKT_DATA_FRAME_CROPPING)?
      .pointee,
      crop.size >= 16, let bytes = crop.data
    {
      // MOV clean-aperture margins are four little-endian UInt32 values.
      func margin(_ index: Int) -> Int {
        Int(
          UInt32(
            littleEndian: UnsafeRawPointer(bytes).loadUnaligned(
              fromByteOffset: index * 4, as: UInt32.self)))
      }
      top += margin(0)
      bottom -= margin(1)
      left += margin(2)
      right -= margin(3)
    }
    guard right > left, bottom > top else { return .zero }
    return CGRect(x: left, y: top, width: right - left, height: bottom - top)
  }

  private static func displayTransform(
    _ frame: UnsafeMutablePointer<AVFrame>, _ stream: UnsafeMutablePointer<AVStream>
  ) -> CGAffineTransform {
    typealias Matrix = (Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32)
    guard
      let matrix = videoSideData(
        Matrix.self, frame: frame, parameters: stream.pointee.codecpar,
        frameType: AV_FRAME_DATA_DISPLAYMATRIX, packetType: AV_PKT_DATA_DISPLAYMATRIX)
    else { return .identity }
    return CGAffineTransform(
      a: CGFloat(matrix.0) / 65536, b: CGFloat(matrix.1) / 65536,
      c: CGFloat(matrix.3) / 65536, d: CGFloat(matrix.4) / 65536, tx: 0, ty: 0)
  }
}

/// Frame metadata can change during playback. The stream supplies defaults.
func videoSideData<T: BitwiseCopyable>(
  _ type: T.Type, frame: UnsafeMutablePointer<AVFrame>,
  parameters: UnsafePointer<AVCodecParameters>,
  frameType: AVFrameSideDataType, packetType: AVPacketSideDataType
) -> T? {
  if let side = av_frame_get_side_data(frame, frameType)?.pointee,
    side.size >= MemoryLayout<T>.size, let bytes = side.data
  {
    return UnsafeRawPointer(bytes).loadUnaligned(as: type)
  }
  let stream = parameters.pointee
  guard
    let side = av_packet_side_data_get(
      stream.coded_side_data, stream.nb_coded_side_data, packetType)?.pointee,
    side.size >= MemoryLayout<T>.size, let bytes = side.data
  else { return nil }
  return UnsafeRawPointer(bytes).loadUnaligned(as: type)
}
