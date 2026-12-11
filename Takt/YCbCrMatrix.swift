// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg

/// Non-constant-luminance matrices supported by the video shader and ASS color conversion.
struct YCbCrMatrix: Equatable, Sendable {
  let coefficients: SIMD2<Float>

  private init(_ space: AVColorSpace) {
    let weights = av_csp_luma_coeffs_from_avcsp(space)!.pointee
    coefficients = SIMD2(Float(av_q2d(weights.cr)), Float(av_q2d(weights.cb)))
  }

  static let bt601 = Self(AVCOL_SPC_SMPTE170M)
  static let bt709 = Self(AVCOL_SPC_BT709)
  static let bt2020 = Self(AVCOL_SPC_BT2020_NCL)
  static let fcc = Self(AVCOL_SPC_FCC)
  static let smpte240M = Self(AVCOL_SPC_SMPTE240M)

  init(space: AVColorSpace, imageHeight: Int, hdr: Bool) throws {
    switch space {
    case AVCOL_SPC_BT470BG, AVCOL_SPC_SMPTE170M: self = .bt601
    case AVCOL_SPC_BT709: self = .bt709
    case AVCOL_SPC_BT2020_NCL: self = .bt2020
    case AVCOL_SPC_FCC: self = .fcc
    case AVCOL_SPC_SMPTE240M: self = .smpte240M
    case AVCOL_SPC_UNSPECIFIED: self = hdr ? .bt2020 : (imageHeight > 576 ? .bt709 : .bt601)
    default: throw PlaybackError("The video uses an unsupported color matrix.")
    }
  }
}
