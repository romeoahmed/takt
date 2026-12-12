// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CoreVideo

/// Writes software-decoded video directly into a bi-planar IOSurface for Metal.
final class VideoSurfaceConverter {
  private struct PoolFormat: Equatable {
    let width: Int32
    let height: Int32
    let pixelFormat: AVPixelFormat
    let range: AVColorRange
  }

  private var device: UnsafeMutablePointer<AVBufferRef>?
  private var pool: UnsafeMutablePointer<AVBufferRef>?
  private var scaler = sws_alloc_context()
  private var mapped = av_frame_alloc()
  private var surface = av_frame_alloc()
  private var poolFormat: PoolFormat?

  deinit {
    av_buffer_unref(&device)
    av_buffer_unref(&pool)
    sws_free_context(&scaler)
    av_frame_free(&mapped)
    av_frame_free(&surface)
  }

  func convert(_ frame: UnsafeMutablePointer<AVFrame>) throws -> UnsafeMutablePointer<AVFrame> {
    let decoded = frame.pointee
    guard let descriptor = av_pix_fmt_desc_get(AVPixelFormat(decoded.format)) else {
      throw PlaybackError.video("The decoded video has no pixel format.")
    }
    let pixelFormat = descriptor.pointee.comp.0.depth > 8 ? AV_PIX_FMT_P010LE : AV_PIX_FMT_NV12
    guard let mapped, let surface, let scaler else {
      throw PlaybackError.video("Could not allocate a video surface.")
    }
    // FFmpeg's legacy YUVJ formats carry full-range samples even without a range tag.
    let range =
      switch AVPixelFormat(decoded.format) {
      case AV_PIX_FMT_YUVJ420P, AV_PIX_FMT_YUVJ411P, AV_PIX_FMT_YUVJ422P, AV_PIX_FMT_YUVJ444P,
        AV_PIX_FMT_YUVJ440P:
        AVCOL_RANGE_JPEG
      default: decoded.color_range
      }
    let format = PoolFormat(
      width: decoded.width, height: decoded.height, pixelFormat: pixelFormat, range: range)
    try preparePool(for: format)

    av_frame_unref(surface)
    try checkFFmpeg(av_hwframe_get_buffer(pool, surface, 0))
    try checkFFmpeg(
      av_hwframe_map(mapped, surface, Int32(AV_HWFRAME_MAP_WRITE | AV_HWFRAME_MAP_OVERWRITE)))
    // Unreferencing the mapping unlocks the pixel buffer before the caller can submit it to Metal.
    defer { av_frame_unref(mapped) }
    try checkFFmpeg(av_frame_copy_props(mapped, frame))
    mapped.pointee.color_range = range
    try checkFFmpeg(sws_scale_frame(scaler, mapped, frame))
    let pixels = Unmanaged<CVPixelBuffer>.fromOpaque(surface.pointee.data.3!).takeUnretainedValue()
    try checkFFmpeg(av_vt_pixbuf_set_attachments(nil, pixels, mapped))
    return surface
  }

  private func preparePool(for format: PoolFormat) throws {
    guard poolFormat != format else { return }
    if device == nil {
      try checkFFmpeg(av_hwdevice_ctx_create(&device, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, nil, nil, 0))
    }
    poolFormat = nil
    av_buffer_unref(&pool)
    pool = av_hwframe_ctx_alloc(device)
    guard let data = pool?.pointee.data else {
      throw PlaybackError.video("Could not allocate the pixel buffer pool.")
    }
    let context = UnsafeMutableRawPointer(data).assumingMemoryBound(to: AVHWFramesContext.self)
    context.pointee.width = format.width
    context.pointee.height = format.height
    context.pointee.format = AV_PIX_FMT_VIDEOTOOLBOX
    context.pointee.sw_format = format.pixelFormat
    context.pointee.hwctx.assumingMemoryBound(to: AVVTFramesContext.self).pointee.color_range =
      format.range
    try checkFFmpeg(av_hwframe_ctx_init(pool))
    poolFormat = format
  }
}
