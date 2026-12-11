// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import CFFmpeg
import Testing
import VideoToolbox

@testable import Takt

struct MediaFormatTests {
  @Test(arguments: [true, false])
  func seeksAcrossAudioTracks(useHardware: Bool) async throws {
    let reader = MediaReader()
    let info = try await reader.open(
      TestMedia.url("Transit.mkv"), allowingHardwareDecoding: useHardware)
    #expect(info.videoTrack?.codec == "AV1")
    try #require(info.audioTracks.map(\.codec) == ["Opus", "FLAC"])
    #expect(info.chapters.map(\.title) == ["Start", "Return"])
    let target = try #require(info.chapters.last).start
    #expect(abs(target.seconds - 2) < 0.02)
    try await reader.seekVideo(to: target)
    let frame = try #require(try await reader.nextPicture())
    #expect(
      frame.isHardwareDecoded == (useHardware && VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1))
    )
    #expect(frame.time <= target && target < frame.time + frame.duration)

    for (track, frequencies) in zip(info.audioTracks.reversed(), [[880.0, 660.0], [440.0]]) {
      try await reader.seekAudio(to: target, trackID: track.id)
      var samples: [Float] = []
      while samples.count < 2048 * frequencies.count {
        let pcm = try #require(try await reader.nextAudioBuffer())
        if samples.isEmpty { #expect(abs((pcm.presentationTimeStamp - target).seconds) < 0.001) }
        let count = try #require(
          pcm.content.withContiguousStorageIfAvailable { bytes in
            let block = bytes.bindMemory(to: Float.self)
            samples.append(contentsOf: block)
            return block.count
          })
        #expect(count == pcm.sampleCount * frequencies.count)
      }
      for (index, frequency) in frequencies.enumerated() {
        let channel = stride(from: index, to: samples.count, by: frequencies.count).map {
          samples[$0]
        }
        let crossings = zip(channel, channel.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
        #expect(abs(Double(crossings) * 48000 / Double(channel.count) - frequency) < 25)
      }
    }
    let next = try #require(try await reader.nextPicture())
    #expect(next.time == frame.time + frame.duration)
  }

  @Test(arguments: ["Seek.mpg", "Seek.m2ts"])
  func seeksWithinAnMPEGGroupOfPictures(name: String) async throws {
    let reader = MediaReader()
    _ = try await reader.open(TestMedia.url(name))
    let target = CMTime(value: 1, timescale: 1)
    try await reader.seekVideo(to: target)
    try await reader.seekAudio(to: target)
    let picture = try #require(try await reader.nextPicture())
    let pcm = try #require(try await reader.nextAudioBuffer())
    #expect(picture.time <= target && target < picture.time + picture.duration)
    #expect(abs((pcm.presentationTimeStamp - target).seconds) < 0.001)
  }

  @Test func seeksHighBitDepthAV1AndVorbis() async throws {
    let reader = MediaReader()
    _ = try await reader.open(TestMedia.url("Sparse.webm"))
    let target = CMTime(value: 1, timescale: 1)
    try await reader.seekVideo(to: target)
    try await reader.seekAudio(to: target)
    let picture = try #require(try await reader.nextPicture())
    #expect(picture.isTenBit && picture.time == target)
    let pcm = try #require(try await reader.nextAudioBuffer())
    #expect(pcm.presentationTimeStamp == target)
  }

  @Test func rejectsInvalidTimeBases() {
    #expect(!mediaTime(1, in: AVRational(num: 1, den: 0)).isNumeric)
    #expect(!mediaTime(1, in: AVRational(num: 0, den: 1)).isNumeric)
  }

  @Test func omitsIncompleteMasteringDisplay() {
    var mastering = AVMasteringDisplayMetadata()
    mastering.has_primaries = 1
    mastering.has_luminance = 1
    #expect(HDRPresentation.masteringDisplay(mastering) == nil)
  }

  @Test(arguments: ["Peak.mp4", "Transit.mkv"], [true, false])
  func preservesHDRCodeValues(name: String, useHardware: Bool) async throws {
    let reader = MediaReader()
    _ = try await reader.open(TestMedia.url(name), allowingHardwareDecoding: useHardware)
    let picture = try #require(try await reader.nextPicture())
    #expect(picture.isTenBit && !picture.isFullRange)
    let expectedCodes: [Int]
    if name == "Peak.mp4" {
      // Peak's mastering-display payload in HEVC wire order.
      let display = Data([
        0x21, 0x34, 0x9B, 0xAA, 0x19, 0x96, 0x08, 0xFC,  // Green and blue.
        0x8A, 0x48, 0x39, 0x08, 0x3D, 0x13, 0x40, 0x42,  // Red and white point.
        0x00, 0x98, 0x96, 0x80, 0x00, 0x00, 0x00, 0x01,  // Maximum and minimum luminance.
      ])
      #expect(picture.hdr == .pq(masteringDisplay: display, contentLight: Data([3, 232, 1, 144])))
      expectedCodes = [64, 283, 573, 721]
    } else {
      #expect(picture.hdr == .hlg)
      expectedCodes = [64, 283, 721, 896]
    }
    let codes = picture.image.accessUnsafeRawPlaneBytes {
      let row = $0[0].bytes.bindMemory(to: UInt16.self)
      return [1, 3, 5, 7].map { Int(row[$0 * picture.image.size.width / 8] >> 6) }
    }
    for (code, expected) in zip(codes, expectedCodes) { #expect(abs(code - expected) <= 2) }
  }
}
