// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import Foundation
import QuartzCore

/// The transfer function and source metadata used for Core Animation’s HDR presentation.
enum HDRPresentation: Equatable {
  case pq(masteringDisplay: Data?, contentLight: Data?)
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
      .hdr10(displayInfo: display, contentInfo: light, opticalOutputScale: 100)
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
        [UInt16(clamping: $0.MaxCLL).bigEndian, UInt16(clamping: $0.MaxFALL).bigEndian]
          .withUnsafeBytes { Data($0) }
      }
      self = .pq(masteringDisplay: display, contentLight: light)
    default: return nil
    }
  }

  static func masteringDisplay(_ value: AVMasteringDisplayMetadata) -> Data? {
    guard value.has_luminance != 0, value.has_primaries != 0 else { return nil }
    // HEVC SEI orders the primaries G, B, R and stores each field big-endian.
    let colors = value.display_primaries
    var bytes = Data(capacity: 24)
    func append<T: FixedWidthInteger>(_ rational: AVRational, scale: Int64, as type: T.Type) -> Bool
    {
      guard rational.den > 0, rational.num >= 0 else { return false }
      guard let field = T(exactly: av_rescale(Int64(rational.num), scale, Int64(rational.den)))
      else { return false }
      withUnsafeBytes(of: field.bigEndian) { bytes.append(contentsOf: $0) }
      return true
    }
    for (x, y) in [colors.1, colors.2, colors.0, value.white_point] {
      guard append(x, scale: 50_000, as: UInt16.self), append(y, scale: 50_000, as: UInt16.self)
      else { return nil }
    }
    guard append(value.max_luminance, scale: 10_000, as: UInt32.self),
      append(value.min_luminance, scale: 10_000, as: UInt32.self)
    else { return nil }
    return bytes
  }
}
