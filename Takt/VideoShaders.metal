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

fragment float4 pictureFragment(Vertex v [[stage_in]], constant PictureParameters &p [[buffer(0)]],
                                texture2d<float> luma [[texture(0)]],
                                texture2d<float> chroma [[texture(1)]]) {
    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
    // Clamp filter footprints to the clean aperture, including on padded software surfaces.
    float2 first = p.vertices[0].zw;
    float2 last = p.vertices[3].zw;
    float2 yInset = 0.5 / float2(luma.get_width(), luma.get_height());
    float2 cInset =
        min(0.5 / float2(chroma.get_width(), chroma.get_height()), (last - first) * 0.5);
    float2 yUV = clamp(v.uv, first + yInset, last - yInset);
    float2 cUV = clamp(v.uv + p.chromaOffset, first + cInset, last - cInset);
    float y = (luma.sample(linearSampler, yUV).r - p.range.x) * p.range.y;
    float2 cbcr = (chroma.sample(linearSampler, cUV).rg - p.range.z) * p.range.w;
    float r = y + 2 * (1 - p.lumaCoefficients.x) * cbcr.y;
    float b = y + 2 * (1 - p.lumaCoefficients.y) * cbcr.x;
    float g = (y - p.lumaCoefficients.x * r - p.lumaCoefficients.y * b) /
              (1 - p.lumaCoefficients.x - p.lumaCoefficients.y);
    float3 rgb(r, g, b);
    if (p.transfer == VideoTransferSDR)
        return float4(saturate(rgb), 1);
    if (p.transfer == VideoTransferPQ) {
        rgb = linearPQ(rgb);
    } else {
        rgb = linearHLG(rgb);
    }
    if (p.primaries == HDRPrimariesBT709)
        rgb = bt709To2020 * rgb;
    if (p.primaries == HDRPrimariesDisplayP3)
        rgb = p3To2020 * rgb;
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
    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
    float4 sample = image.sample(linearSampler, v.uv);
    float4 color = p.tint.a < 0 ? sample : float4(p.tint.rgb, p.tint.a * sample.r);
    if (p.transfer != VideoTransferSDR) {
        float3 linear = select(pow((max(color.rgb, 0.0f) + 0.055f) / 1.055f, 2.4f),
                               color.rgb / 12.92f, color.rgb <= 0.04045f);
        // BT.2408 graphics white is 203 cd/m² in PQ and 75% signal in HLG.
        color.rgb = bt709To2020 * linear *
                    (p.transfer == VideoTransferPQ ? 203.0f / 100 : linearHLG(float3(0.75f)).x);
    }
    return color;
}
