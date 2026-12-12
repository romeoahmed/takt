// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "VideoShaderTypes.h"
#include <metal_stdlib>
using namespace metal;

struct Vertex {
    float4 position [[position]];
    float2 uv;
};

vertex Vertex pictureVertex(uint index [[vertex_id]], constant PictureParameters &p [[buffer(0)]]) {
    float4 v = p.vertices[index];
    return {float4(v.xy, 0, 1), v.zw};
}

// Metal matrix constructors take columns, one per input primary.
constant float3x3 bt709To2020(float3(.627404, .069097, .016391), float3(.329283, .919540, .088013),
                              float3(.043313, .011362, .895595));
constant float3x3 p3To2020(float3(.753833, .045744, -.001210), float3(.198597, .941777, .017602),
                           float3(.047570, .012479, .983608));

// PQ output is relative to 100 cd/m². HLG output is scene-linear in the range 0–12.
static float3 linearPQ(float3 signal) {
    constexpr float m1 = 2610.0f / 16384, m2 = 2523.0f / 32;
    constexpr float c1 = 3424.0f / 4096, c2 = 2413.0f / 128, c3 = 2392.0f / 128;
    float3 power = pow(saturate(signal), 1 / m2);
    return 100 * pow(max(power - c1, 0.0f) / (c2 - c3 * power), 1 / m1);
}

static float3 linearHLG(float3 signal) {
    constexpr float a = 0.17883277f, b = 0.28466892f, c = 0.55991073f;
    signal = max(signal, 0.0f);
    return select(exp((signal - c) / a) + b, 4 * signal * signal, signal <= 0.5f);
}

constant uint transfer [[function_constant(0)]];
constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);

// Combine the two inner Catmull–Rom weights into one bilinear tap on each axis.
struct CubicAxis {
    float3 positions;
    float3 weights;
};

static CubicAxis cubicAxis(float uv, float size) {
    float base = floor(uv * size - 0.5f) + 0.5f;
    float t = uv * size - base;
    float left = -0.5f * t * (1 - t) * (1 - t);
    float right = -0.5f * t * t * (1 - t);
    float middle = 1 - left - right;
    float offset = t * (0.5f + t * (2 - 1.5f * t)) / middle;
    return {(base + float3(-1, offset, 2)) / size, float3(left, middle, right)};
}

static float2 reconstruct(texture2d<float> plane, float2 uv, float2 first, float2 last,
                          float2 footprint, bool highQuality) {
    float2 size(plane.get_width(), plane.get_height());
    float2 inset = min(0.5f / size, (last - first) * 0.5f);
    float2 lo = first + inset, hi = last - inset;
    float2 ratio = footprint * size;
    if (!highQuality || all(abs(ratio - 1) < 0.001f))
        return plane.sample(linearSampler, clamp(uv, lo, hi), level(0)).rg;

    float2 value = 0;
    if (any(ratio > 1.001f)) {
        // Integrate the source footprint. Cap the work for very small windows.
        int2 grid = int2(clamp(ceil(ratio), 1.0f, 6.0f));
        for (int y = 0; y < grid.y; ++y)
            for (int x = 0; x < grid.x; ++x) {
                float2 delta = (float2(x, y) + 0.5f) / float2(grid) - 0.5f;
                value +=
                    plane.sample(linearSampler, clamp(uv + delta * footprint, lo, hi), level(0)).rg;
            }
        return value / float(grid.x * grid.y);
    }
    CubicAxis x = cubicAxis(uv.x, size.x), y = cubicAxis(uv.y, size.y);
    for (int j = 0; j < 3; ++j)
        for (int i = 0; i < 3; ++i) {
            float2 pos(x.positions[i], y.positions[j]);
            value += plane.sample(linearSampler, clamp(pos, lo, hi), level(0)).rg * x.weights[i] *
                     y.weights[j];
        }
    return saturate(value);
}

fragment float4 pictureFragment(Vertex v [[stage_in]], constant PictureParameters &p [[buffer(0)]],
                                texture2d<float> luma [[texture(0)]],
                                texture2d<float> chroma [[texture(1)]]) {
    // Opaque source and padded software surfaces share the same aperture limits.
    float2 first = p.vertices[0].zw, last = p.vertices[3].zw;
    float2 footprint = fwidth(v.uv);
    float y =
        (reconstruct(luma, v.uv, first, last, footprint, p.highQuality).r - p.range.x) * p.range.y;
    float2 cbcr =
        (reconstruct(chroma, v.uv + p.chromaOffset, first, last, footprint, p.highQuality) -
         p.range.z) *
        p.range.w;
    float r = y + 2 * (1 - p.lumaCoefficients.x) * cbcr.y;
    float b = y + 2 * (1 - p.lumaCoefficients.y) * cbcr.x;
    float g = (y - p.lumaCoefficients.x * r - p.lumaCoefficients.y * b) /
              (1 - p.lumaCoefficients.x - p.lumaCoefficients.y);
    float3 rgb(r, g, b);
    if (transfer == VideoTransferSDR) {
        rgb = saturate(rgb);
        if (p.scalerTransfer == ScalerTransferBT709)
            rgb = select(pow((rgb + 0.099f) / 1.099f, 1 / 0.45f), rgb / 4.5f, rgb < 0.081f);
        if (p.scalerTransfer == ScalerTransferSRGB)
            rgb = select(pow((rgb + 0.055f) / 1.055f, 2.4f), rgb / 12.92f, rgb <= 0.04045f);
        return float4(rgb, 1);
    }
    if (transfer == VideoTransferPQ) {
        rgb = linearPQ(rgb);
    } else {
        rgb = linearHLG(rgb);
    }
    if (p.primaries == HDRPrimariesBT709)
        rgb = bt709To2020 * rgb;
    if (p.primaries == HDRPrimariesDisplayP3)
        rgb = p3To2020 * rgb;
    if (p.forExport) {
        // Core Image expects display light relative to 203 cd/m². On screen, Core Animation
        // handles the HLG OOTF. For a still use the BT.2100 reference display (1000 cd/m²).
        if (transfer == VideoTransferPQ) {
            rgb *= 100.0f / 203;
        } else {
            float3 scene = rgb / 12;
            float luminance = dot(scene, float3(0.2627f, 0.6780f, 0.0593f));
            rgb = scene * pow(max(luminance, 0.0f), 0.2f) * (1000.0f / 203);
        }
    }
    return float4(rgb, 1);
}

// Rotation and pixel aspect are already baked into the scaler input.
vertex Vertex scaledVertex(uint index [[vertex_id]]) {
    float2 uv(index >> 1, index & 1);
    return {float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv};
}

fragment float4 scaledFragment(Vertex v [[stage_in]], constant PictureParameters &p [[buffer(0)]],
                               texture2d<float> image [[texture(0)]]) {
    float3 rgb = saturate(image.sample(linearSampler, v.uv).rgb);
    if (p.scalerTransfer == ScalerTransferBT709)
        rgb = select(1.099f * pow(rgb, 0.45f) - 0.099f, 4.5f * rgb, rgb < 0.018f);
    else
        rgb = select(1.055f * pow(rgb, 1 / 2.4f) - 0.055f, 12.92f * rgb, rgb <= 0.0031308f);
    return float4(rgb, 1);
}

vertex Vertex subtitleVertex(uint index [[vertex_id]],
                             constant SubtitleParameters &p [[buffer(0)]]) {
    float2 uv(index >> 1, index & 1);
    float2 pos = p.bounds.xy + uv * p.bounds.zw;
    return {float4(pos * float2(2, -2) + float2(-1, 1), 0, 1), uv};
}

fragment float4 subtitleFragment(Vertex v [[stage_in]],
                                 constant SubtitleParameters &p [[buffer(0)]],
                                 texture2d<float> image [[texture(0)]]) {
    float4 sample = image.sample(linearSampler, v.uv);
    float4 color = p.tint.a < 0 ? sample : float4(p.tint.rgb, p.tint.a * sample.r);
    if (p.transfer != VideoTransferSDR) {
        float3 linear = select(pow((max(color.rgb, 0.0f) + 0.055f) / 1.055f, 2.4f),
                               color.rgb / 12.92f, color.rgb <= 0.04045f);
        // BT.2408 graphics white is 203 cd/m² in PQ and 75% signal in HLG.
        float white = p.transfer == VideoTransferPQ ? 203.0f / 100 : linearHLG(float3(0.75f)).x;
        color.rgb = bt709To2020 * linear * (p.forExport ? 1.0f : white);
    }
    return color;
}
