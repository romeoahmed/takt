// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CoreVideo
import Foundation

struct PictureError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

private func check(_ result: Int32) throws {
  guard result < 0 else { return }
  try Task.checkCancellation()
  let message = withUnsafeTemporaryAllocation(
    of: CChar.self, capacity: Int(AV_ERROR_MAX_STRING_SIZE)
  ) { buffer in
    String(cString: av_make_error_string(buffer.baseAddress, buffer.count, result))
  }
  throw PictureError(message)
}

struct FirstPicture: Sendable {
  let image: CVReadOnlyPixelBuffer
  let displaySize: CGSize
  // Clip-space position and top-left-origin texture coordinates in strip order.
  let vertices:
    (
      topLeft: SIMD4<Float>, bottomLeft: SIMD4<Float>, topRight: SIMD4<Float>,
      bottomRight: SIMD4<Float>
    )
  let lumaCoefficients: SIMD2<Float>
  let chromaOffset: SIMD2<Float>

  @concurrent
  static func read(from url: URL) async throws -> Self {
    try Task.checkCancellation()
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
    else {
      throw PictureError("Choose a local movie file.")
    }

    var input = avformat_alloc_context()
    guard input != nil else { throw PictureError("Could not allocate the media reader.") }
    defer { avformat_close_input(&input) }
    input?.pointee.interrupt_callback.callback = { _ in Task.isCancelled ? 1 : 0 }
    try url.withUnsafeFileSystemRepresentation { path in
      try check(avformat_open_input(&input, path, nil, nil))
    }
    try check(avformat_find_stream_info(input, nil))
    var selectedCodec: UnsafePointer<AVCodec>?
    let index = av_find_best_stream(input, AVMEDIA_TYPE_VIDEO, -1, -1, &selectedCodec, 0)
    guard index >= 0, let stream = input?.pointee.streams[Int(index)],
      let parameters = stream.pointee.codecpar, parameters.pointee.codec_id == AV_CODEC_ID_H264,
      let codec = selectedCodec
    else { throw PictureError("Choose a movie with an H.264 video track.") }

    var context = avcodec_alloc_context3(codec)
    defer { avcodec_free_context(&context) }
    guard let decoder = context else { throw PictureError("Could not allocate the video decoder.") }
    try check(avcodec_parameters_to_context(decoder, parameters))
    decoder.pointee.apply_cropping = 0
    try check(
      av_hwdevice_ctx_create(
        &decoder.pointee.hw_device_ctx, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, nil, nil, 0))
    decoder.pointee.get_format = { _, formats in
      var candidate = formats
      while let current = candidate, current.pointee != AV_PIX_FMT_NONE {
        if current.pointee == AV_PIX_FMT_VIDEOTOOLBOX { return current.pointee }
        candidate = current.advanced(by: 1)
      }
      return AV_PIX_FMT_NONE
    }
    try check(avcodec_open2(decoder, codec, nil))

    return try decodeFirstPicture(input: input, stream: stream, decoder: decoder)
  }

  private static func decodeFirstPicture(
    input: UnsafeMutablePointer<AVFormatContext>?, stream: UnsafeMutablePointer<AVStream>,
    decoder: UnsafeMutablePointer<AVCodecContext>
  ) throws -> Self {
    var packetStorage = av_packet_alloc()
    var frameStorage = av_frame_alloc()
    defer {
      av_packet_free(&packetStorage)
      av_frame_free(&frameStorage)
    }
    guard let packet = packetStorage, let frame = frameStorage else {
      throw PictureError("Could not allocate a video frame.")
    }
    while true {
      try Task.checkCancellation()
      let status = avcodec_receive_frame(decoder, frame)
      if status == 0 {
        return try Self(frame: frame, stream: stream, input: input)
      }
      if status == TaktEndOfFile { throw PictureError("The video track contains no pictures.") }
      if status != TaktNeedsInput { try check(status) }

      var read: Int32
      repeat {
        try Task.checkCancellation()
        av_packet_unref(packet)
        read = av_read_frame(input, packet)
      } while read >= 0 && packet.pointee.stream_index != stream.pointee.index
      if read != TaktEndOfFile { try check(read) }
      // A receive that needs input guarantees that send can accept a packet.
      try check(avcodec_send_packet(decoder, read == TaktEndOfFile ? nil : packet))
    }
  }

  private init(
    frame: UnsafeMutablePointer<AVFrame>, stream: UnsafeMutablePointer<AVStream>,
    input: UnsafeMutablePointer<AVFormatContext>?
  ) throws {
    let f = frame.pointee
    guard f.format == AV_PIX_FMT_VIDEOTOOLBOX.rawValue, let storage = f.data.3 else {
      throw PictureError("VideoToolbox could not decode this H.264 picture.")
    }
    // VideoToolbox has finished writing. The read-only wrapper retains the surface
    // before the AVFrame releases its reference.
    nonisolated(unsafe) let pixels = Unmanaged<CVPixelBuffer>.fromOpaque(storage)
      .takeUnretainedValue()
    image = CVReadOnlyPixelBuffer(unsafeBuffer: pixels)
    let format = image.pixelFormatType.rawValue
    guard
      [
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
      ].contains(format),
      f.color_trc != AVCOL_TRC_SMPTE2084, f.color_trc != AVCOL_TRC_ARIB_STD_B67
    else { throw PictureError("This version displays 8-bit SDR H.264 video.") }

    let sar = av_guess_sample_aspect_ratio(input, stream, frame)
    let pixelWidth = sar.num > 0 && sar.den > 0 ? CGFloat(sar.num) / CGFloat(sar.den) : 1
    let size = image.size
    let aperture = Self.visibleRect(f, in: stream, bufferSize: size)
    guard aperture.width > 0, aperture.height > 0 else {
      throw PictureError("The video has no visible picture area.")
    }
    let rect = CGRect(x: 0, y: 0, width: aperture.width * pixelWidth, height: aperture.height)
    let transform = Self.displayTransform(frame, stream)
    let bounds = rect.applying(transform)
    guard bounds.width > 0, bounds.height > 0 else {
      throw PictureError("The video has invalid display dimensions.")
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

    lumaCoefficients = try Self.lumaCoefficients(for: f.colorspace, imageHeight: size.height)
    var x: Int32 = 0
    var y: Int32 = 128
    if f.chroma_location != AVCHROMA_LOC_UNSPECIFIED {
      try check(av_chroma_location_enum_to_pos(&x, &y, f.chroma_location))
    }
    chromaOffset = SIMD2(
      (0.5 - Float(x) / 256) / Float(size.width), (0.5 - Float(y) / 256) / Float(size.height))
  }

  private static func lumaCoefficients(
    for space: AVColorSpace, imageHeight: Int
  ) throws -> SIMD2<Float> {
    switch space {
    case AVCOL_SPC_BT709: [0.2126, 0.0722]
    case AVCOL_SPC_BT2020_NCL: [0.2627, 0.0593]
    case AVCOL_SPC_SMPTE170M, AVCOL_SPC_BT470BG: [0.299, 0.114]
    case AVCOL_SPC_UNSPECIFIED: imageHeight > 576 ? [0.2126, 0.0722] : [0.299, 0.114]
    default: throw PictureError("The video uses an unsupported color matrix.")
    }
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
    let parameters = stream.pointee.codecpar.pointee
    let matrix = av_frame_get_side_data(frame, AV_FRAME_DATA_DISPLAYMATRIX)?.pointee
    let trackMatrix = av_packet_side_data_get(
      parameters.coded_side_data, parameters.nb_coded_side_data, AV_PKT_DATA_DISPLAYMATRIX)?.pointee
    guard (matrix?.size ?? trackMatrix?.size ?? 0) >= 9 * MemoryLayout<Int32>.size,
      let data = matrix?.data ?? trackMatrix?.data
    else { return .identity }
    func coefficient(_ index: Int) -> CGFloat {
      let value = UnsafeRawPointer(data).loadUnaligned(
        fromByteOffset: index * MemoryLayout<Int32>.stride, as: Int32.self)
      return CGFloat(value) / 65536
    }
    return CGAffineTransform(
      a: coefficient(0), b: coefficient(1), c: coefficient(3), d: coefficient(4), tx: 0, ty: 0)
  }
}
