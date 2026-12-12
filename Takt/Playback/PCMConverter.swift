// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AudioToolbox
import CFFmpeg
import CoreMedia

typealias PCMSampleBuffer = CMReadySampleBuffer<CMReadOnlyDataBlockBuffer>

final class PCMConverter {
  private var context: OpaquePointer?
  private let format: CMAudioFormatDescription
  private let sampleFormat: Int32
  private var inputLayout = AVChannelLayout()
  private let sampleRate: Int32
  private let bytesPerFrame: Int
  private var nextOutputTime = CMTime.zero

  deinit {
    swr_free(&context)
    av_channel_layout_uninit(&inputLayout)
  }

  func accepts(_ frame: AVFrame) -> Bool {
    var layout = frame.ch_layout
    return sampleRate == frame.sample_rate && sampleFormat == frame.format
      && av_channel_layout_compare(&layout, &inputLayout) == 0
  }

  init(_ frame: AVFrame) throws {
    var input = frame.ch_layout
    sampleRate = frame.sample_rate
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
    bytesPerFrame = Int(bytes)
    let stream = AudioStreamBasicDescription(
      mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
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
        &context, &layout, AV_SAMPLE_FMT_FLT, sampleRate, &input,
        AVSampleFormat(rawValue: frame.format), sampleRate, 0, nil))
    try checkFFmpeg(swr_init(context))
  }

  func output(
    _ frame: UnsafeMutablePointer<AVFrame>?, at time: CMTime? = nil, from target: CMTime,
    until end: CMTime
  ) throws -> PCMSampleBuffer? {
    if let time { nextOutputTime = time }
    let capacity = swr_get_out_samples(context, frame?.pointee.nb_samples ?? 0)
    try checkFFmpeg(capacity)
    guard capacity > 0 else { return nil }
    // Let swresample write into the block that the audio renderer will own.
    var samples = CMMutableDataBlockBuffer(count: Int(capacity) * bytesPerFrame)
    guard
      let count = samples.withContiguousMutableStorageIfAvailable({ bytes in
        taktConvertInterleavedPCM(
          context, bytes.bindMemory(to: UInt8.self).baseAddress, capacity, frame)
      })
    else {
      throw PlaybackError.decoding("Could not obtain contiguous PCM storage.")
    }
    try checkFFmpeg(count)
    let start = nextOutputTime
    nextOutputTime = start + CMTime(value: Int64(count), timescale: sampleRate)
    // Only boundary buffers need sample-accurate trimming. Round up to keep starts in [target, end).
    guard count > 0, nextOutputTime > target else { return nil }
    let first =
      start < target
      ? (target - start).convertScale(sampleRate, method: .roundTowardPositiveInfinity).value : 0
    let last =
      end.isNumeric && end < nextOutputTime
      ? (end - start).convertScale(sampleRate, method: .roundTowardPositiveInfinity).value
      : Int64(count)
    guard first < last else { return nil }
    var bytes = CMReadOnlyDataBlockBuffer(samples)
    if first != 0 || last < capacity {
      bytes = bytes[Int(first) * bytesPerFrame..<Int(last) * bytesPerFrame]
    }
    return PCMSampleBuffer(
      audioDataBuffer: bytes, formatDescription: format,
      sampleCount: Int(last - first),
      presentationTimeStamp: first == 0
        ? start : start + CMTime(value: first, timescale: sampleRate))
  }
}
