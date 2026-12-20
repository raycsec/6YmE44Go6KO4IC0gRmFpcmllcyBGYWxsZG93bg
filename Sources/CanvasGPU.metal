#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

// The scene uses top-left coordinates, already normalized to the authored canvas.
// Clipping here applies only to an intentionally offset layer.
vertex VertexOut canvasQuad(uint index [[vertex_id]], constant float4 &bounds [[buffer(0)]]) {
    float2 uv = float2(index & 1u, index >> 1u);
    float2 relative = bounds.xy + uv * bounds.zw;
    VertexOut out;
    out.position = float4(2.0f * relative.x - 1.0f, 1.0f - 2.0f * relative.y, 0.0f, 1.0f);
    out.uv = uv;
    return out;
}

fragment half4 canvasInk(VertexOut in [[stage_in]], texture2d<half> source [[texture(0)]]) {
    constexpr sampler sampleImage(min_filter::linear, mag_filter::linear, address::clamp_to_edge);
    return source.sample(sampleImage, in.uv);
}
