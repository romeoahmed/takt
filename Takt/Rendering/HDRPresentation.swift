// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import Foundation
import QuartzCore

/// The transfer function and source metadata used for Core Animation’s HDR presentation.
enum HDRPresentation: Equatable {
  // Preserve the integer units from HEVC SEI. The inspector and Core Animation
  // consume the same values without decoding a serialized payload a second time.
  struct MasteringDisplay: Equatable {
    let green, blue, red, white: SIMD2<UInt16>
    let maximum: UInt32
    let minimum: UInt32
    var data: Data {
      // HEVC orders the primaries G, B, R and stores the white point last.
      let coordinates = [green.x, green.y, blue.x, blue.y, red.x, red.y, white.x, white.y].map(
        \.bigEndian)
      var result = coordinates.withUnsafeBytes { Data($0) }
      [maximum.bigEndian, minimum.bigEndian].withUnsafeBytes { result.append(contentsOf: $0) }
      return result
    }
  }

  struct ContentLight: Equatable {
    let maxCLL: UInt16
    let maxFALL: UInt16
    var data: Data {
      [maxCLL.bigEndian, maxFALL.bigEndian].withUnsafeBytes { Data($0) }
    }
  }

  case pq(masteringDisplay: MasteringDisplay?, contentLight: ContentLight?)
  case hlg

  var transfer: VideoTransfer {
    switch self {
    case .pq: VideoTransferPQ
    case .hlg: VideoTransferHLG
    }
  }

  var metadata: CAEDRMetadata {
    switch self {
    case .pq(let display, let light):
      .hdr10(displayInfo: display?.data, contentInfo: light?.data, opticalOutputScale: 100)
    case .hlg: .hlg
    }
  }

  init?(frame: UnsafeMutablePointer<AVFrame>, parameters: UnsafePointer<AVCodecParameters>) {
    let transfer =
      frame.pointee.color_trc == AVCOL_TRC_UNSPECIFIED
      ? parameters.pointee.color_trc : frame.pointee.color_trc
    switch transfer {
    case AVCOL_TRC_ARIB_STD_B67: self = .hlg
    case AVCOL_TRC_SMPTE2084:
      let display = videoSideData(
        AVMasteringDisplayMetadata.self, frame: frame, parameters: parameters,
        frameType: AV_FRAME_DATA_MASTERING_DISPLAY_METADATA,
        packetType: AV_PKT_DATA_MASTERING_DISPLAY_METADATA
      ).flatMap(Self.masteringDisplay)
      let light = videoSideData(
        AVContentLightMetadata.self, frame: frame, parameters: parameters,
        frameType: AV_FRAME_DATA_CONTENT_LIGHT_LEVEL, packetType: AV_PKT_DATA_CONTENT_LIGHT_LEVEL
      ).map {
        ContentLight(maxCLL: UInt16(clamping: $0.MaxCLL), maxFALL: UInt16(clamping: $0.MaxFALL))
      }
      self = .pq(masteringDisplay: display, contentLight: light)
    default: return nil
    }
  }

  static func masteringDisplay(_ value: AVMasteringDisplayMetadata) -> MasteringDisplay? {
    guard value.has_luminance != 0, value.has_primaries != 0 else { return nil }
    let colors = value.display_primaries
    func scaled<T: FixedWidthInteger>(_ rational: AVRational, by scale: Int64) -> T? {
      guard rational.den > 0, rational.num >= 0 else { return nil }
      return T(exactly: av_rescale(Int64(rational.num), scale, Int64(rational.den)))
    }
    func point(_ xy: (AVRational, AVRational)) -> SIMD2<UInt16>? {
      guard let x: UInt16 = scaled(xy.0, by: 50_000),
        let y: UInt16 = scaled(xy.1, by: 50_000)
      else { return nil }
      return [x, y]
    }
    guard let green = point(colors.1), let blue = point(colors.2), let red = point(colors.0),
      let white = point(value.white_point),
      let maximum: UInt32 = scaled(value.max_luminance, by: 10_000),
      let minimum: UInt32 = scaled(value.min_luminance, by: 10_000), maximum > minimum
    else { return nil }
    return MasteringDisplay(
      green: green, blue: blue, red: red, white: white, maximum: maximum, minimum: minimum)
  }
}
