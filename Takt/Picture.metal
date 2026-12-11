// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include <metal_stdlib>
#include "PictureParameters.h"
using namespace metal;

struct Vertex {
    float4 position [[position]];
    float2 uv;
};

vertex Vertex pictureVertex(uint index [[vertex_id]], constant PictureParameters &p [[buffer(0)]]) {
    float4 v = p.vertices[index];
    return {float4(v.xy, 0, 1), v.zw};
}

fragment float4 pictureFragment(Vertex v [[stage_in]], constant PictureParameters &p [[buffer(0)]],
                                texture2d<float> luma [[texture(0)]], texture2d<float> chroma [[texture(1)]]) {
    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
    // Clamp filter footprints to the clean aperture, including on padded software surfaces.
    float2 first = p.vertices[0].zw;
    float2 last = p.vertices[3].zw;
    float2 yInset = 0.5 / float2(luma.get_width(), luma.get_height());
    float2 cInset = min(0.5 / float2(chroma.get_width(), chroma.get_height()), (last - first) * 0.5);
    float2 yUV = clamp(v.uv, first + yInset, last - yInset);
    float2 cUV = clamp(v.uv + p.chromaOffset, first + cInset, last - cInset);
    float y = (luma.sample(linearSampler, yUV).r - p.range.x) * p.range.y;
    float2 cbcr = (chroma.sample(linearSampler, cUV).rg - p.range.z) * p.range.w;
    float r = y + 2 * (1 - p.lumaCoefficients.x) * cbcr.y;
    float b = y + 2 * (1 - p.lumaCoefficients.y) * cbcr.x;
    float g = (y - p.lumaCoefficients.x * r - p.lumaCoefficients.y * b) / (1 - p.lumaCoefficients.x - p.lumaCoefficients.y);
    return float4(r, g, b, 1);
}
