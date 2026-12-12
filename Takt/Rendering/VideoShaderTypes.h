// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef TAKT_VIDEO_SHADER_TYPES_H
#define TAKT_VIDEO_SHADER_TYPES_H

#include <simd/simd.h>

typedef enum VideoTransfer : unsigned int {
    VideoTransferSDR,
    VideoTransferPQ,
    VideoTransferHLG,
} VideoTransfer;

typedef enum HDRPrimaries : unsigned int {
    HDRPrimariesBT2020,
    HDRPrimariesBT709,
    HDRPrimariesDisplayP3,
} HDRPrimaries;

typedef enum ScalerTransfer : unsigned int {
    ScalerTransferNone,
    ScalerTransferBT709,
    ScalerTransferSRGB,
} ScalerTransfer;

typedef struct {
    simd_float4 vertices[4]; // Clip position (xy) and texture coordinates (zw).
    simd_float4 range;       // Luma offset, luma scale, chroma midpoint, chroma scale.
    simd_float2 lumaCoefficients;
    simd_float2 chromaOffset;
    HDRPrimaries primaries;
    unsigned int highQuality;
    ScalerTransfer scalerTransfer;
    unsigned int forExport;
} PictureParameters;

typedef struct {
    simd_float4 bounds; // Origin and extent in normalized display coordinates.
    simd_float4 tint;   // Negative alpha selects a bitmap instead of a coverage mask.
    VideoTransfer transfer;
    unsigned int forExport;
} SubtitleParameters;

#endif // TAKT_VIDEO_SHADER_TYPES_H
