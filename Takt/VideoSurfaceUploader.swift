// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg

/// Converts a software-decoded frame to NV12 in a VideoToolbox pixel buffer.
final class VideoSurfaceUploader {
  private var device: UnsafeMutablePointer<AVBufferRef>?
  private var pool: UnsafeMutablePointer<AVBufferRef>?
  private var scaler = sws_alloc_context()
  private var converted = av_frame_alloc()
  private var uploaded = av_frame_alloc()
  private var poolRange = AVCOL_RANGE_UNSPECIFIED

  deinit {
    av_buffer_unref(&device)
    av_buffer_unref(&pool)
    sws_free_context(&scaler)
    av_frame_free(&converted)
    av_frame_free(&uploaded)
  }

  func upload(_ frame: UnsafeMutablePointer<AVFrame>) throws -> UnsafeMutablePointer<AVFrame> {
    let f = frame.pointee
    guard f.format == AV_PIX_FMT_YUV420P.rawValue || f.format == AV_PIX_FMT_YUVJ420P.rawValue else {
      throw PlaybackError("This version displays 8-bit 4:2:0 H.264 video.")
    }
    guard let converted, let uploaded, let scaler else {
      throw PlaybackError("Could not allocate a video surface.")
    }
    if device == nil {
      try checkFFmpeg(av_hwdevice_ctx_create(&device, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, nil, nil, 0))
    }
    // YUVJ420P carries full-range samples even when color_range is unspecified.
    let range = f.format == AV_PIX_FMT_YUVJ420P.rawValue ? AVCOL_RANGE_JPEG : f.color_range
    if pool == nil || converted.pointee.width != f.width || converted.pointee.height != f.height
      || poolRange != range
    {
      av_buffer_unref(&pool)
      pool = av_hwframe_ctx_alloc(device)
      guard let data = pool?.pointee.data else {
        throw PlaybackError("Could not allocate the pixel buffer pool.")
      }
      let context = UnsafeMutableRawPointer(data).assumingMemoryBound(to: AVHWFramesContext.self)
      context.pointee.width = f.width
      context.pointee.height = f.height
      context.pointee.format = AV_PIX_FMT_VIDEOTOOLBOX
      context.pointee.sw_format = AV_PIX_FMT_NV12
      context.pointee.hwctx.assumingMemoryBound(to: AVVTFramesContext.self).pointee.color_range =
        range
      try checkFFmpeg(av_hwframe_ctx_init(pool))
      poolRange = range
    }
    av_frame_unref(converted)
    converted.pointee.width = f.width
    converted.pointee.height = f.height
    converted.pointee.format = AV_PIX_FMT_NV12.rawValue
    try checkFFmpeg(av_frame_copy_props(converted, frame))
    converted.pointee.color_range = range
    try checkFFmpeg(sws_scale_frame(scaler, converted, frame))
    av_frame_unref(uploaded)
    try checkFFmpeg(av_hwframe_get_buffer(pool, uploaded, 0))
    try checkFFmpeg(av_hwframe_transfer_data(uploaded, converted, 0))
    return uploaded
  }
}
