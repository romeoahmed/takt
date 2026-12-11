// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef TAKT_PICTURE_PARAMETERS_H
#define TAKT_PICTURE_PARAMETERS_H

#include <simd/simd.h>

typedef struct {
    simd_float4 vertices[4]; // Clip position (xy) and texture coordinates (zw).
    simd_float4 range;       // Luma offset, luma scale, chroma midpoint, chroma scale.
    simd_float2 lumaCoefficients;
    simd_float2 chromaOffset;
} PictureParameters;

#endif
