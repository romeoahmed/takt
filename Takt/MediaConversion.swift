// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import CFFmpeg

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

typealias PCMSample = CMReadySampleBuffer<CMReadOnlyDataBlockBuffer>

final class PCMConverter {
  private var context: OpaquePointer?
  private let format: CMAudioFormatDescription
  private let sampleFormat: Int32
  private var inputLayout = AVChannelLayout()
  private let rate: Int32
  private let stride: Int
  private var nextTime = CMTime.zero

  deinit {
    swr_free(&context)
    av_channel_layout_uninit(&inputLayout)
  }

  func accepts(_ frame: AVFrame) -> Bool {
    var layout = frame.ch_layout
    return rate == frame.sample_rate && sampleFormat == frame.format
      && av_channel_layout_compare(&layout, &inputLayout) == 0
  }

  init(_ frame: AVFrame) throws {
    var input = frame.ch_layout
    rate = frame.sample_rate
    sampleFormat = frame.format
    // Native speaker masks through top-back-right use Core Audio's bitmap order.
    let nativeMask = input.order == AV_CHANNEL_ORDER_NATIVE ? input.u.mask : 0
    var layout = AVChannelLayout()
    if nativeMask > 0 && nativeMask < 1 << 18 {
      try checkFFmpeg(av_channel_layout_from_mask(&layout, nativeMask))
    } else {
      av_channel_layout_default(&layout, min(2, input.nb_channels))
    }
    defer { av_channel_layout_uninit(&layout) }
    let channels = UInt32(layout.nb_channels)
    let bytes = channels * 4
    stride = Int(bytes)
    let stream = AudioStreamBasicDescription(
      mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: bytes, mFramesPerPacket: 1,
      mBytesPerFrame: bytes, mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
    var speakers = AudioChannelLayout()
    speakers.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelBitmap
    speakers.mChannelBitmap = AudioChannelBitmap(rawValue: UInt32(layout.u.mask))
    format = try CMAudioFormatDescription(
      audioStreamBasicDescription: stream,
      layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &speakers, magicCookie: nil)
    try checkFFmpeg(av_channel_layout_copy(&inputLayout, &input))
    try checkFFmpeg(
      swr_alloc_set_opts2(
        &context, &layout, AV_SAMPLE_FMT_FLT, rate, &input,
        AVSampleFormat(rawValue: frame.format), rate, 0, nil))
    try checkFFmpeg(swr_init(context))
  }

  func output(
    _ frame: UnsafeMutablePointer<AVFrame>?, at time: CMTime? = nil, from target: CMTime,
    until end: CMTime
  ) throws -> PCMSample? {
    if let time { nextTime = time }
    let capacity = swr_get_out_samples(context, frame?.pointee.nb_samples ?? 0)
    try checkFFmpeg(capacity)
    guard capacity > 0 else { return nil }
    var bytes = Data(count: Int(capacity) * stride)
    let count = bytes.withUnsafeMutableBytes {
      taktConvertPCM(context, $0.bindMemory(to: UInt8.self).baseAddress, capacity, frame)
    }
    try checkFFmpeg(count)
    let start = nextTime
    nextTime = start + CMTime(value: Int64(count), timescale: rate)
    let first = max(
      0, (target - start).convertScale(rate, method: .roundTowardPositiveInfinity).value)
    let last =
      end.isNumeric
      ? min(
        Int64(count), (end - start).convertScale(rate, method: .roundTowardPositiveInfinity).value)
      : Int64(count)
    guard first < last else { return nil }
    return PCMSample(
      audioDataBuffer: CMReadOnlyDataBlockBuffer(bytes[Int(first) * stride..<Int(last) * stride]),
      formatDescription: format, sampleCount: Int(last - first),
      presentationTimeStamp: start + CMTime(value: first, timescale: rate))
  }
}
