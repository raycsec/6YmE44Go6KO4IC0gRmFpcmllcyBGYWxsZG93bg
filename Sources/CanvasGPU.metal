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

// Convert a fully composited SDR reference image before floating-point scaling.
// One is reference white. No expansion of SDR highlights is performed.
kernel void canvasLinearize(texture2d<float, access::read> src [[texture(0)]],
                            texture2d<float, access::write> dst [[texture(1)]],
                            uint2 p [[thread_position_in_grid]]) {
    if (p.x >= dst.get_width() || p.y >= dst.get_height()) return;
    float4 rgba = src.read(p);
    float3 encoded = saturate(rgba.rgb);
    float3 linear = select(pow((encoded + 0.055f) / 1.055f, float3(2.4f)),
                           encoded / 12.92f, encoded <= 0.04045f);
    dst.write(float4(linear, rgba.a), p);
}

// The ordinary compositing layer and original artwork have an SDR output.
kernel void canvasEncode(texture2d<float, access::read> src [[texture(0)]],
                         texture2d<float, access::write> dst [[texture(1)]],
                         uint2 p [[thread_position_in_grid]]) {
    if (p.x >= dst.get_width() || p.y >= dst.get_height()) return;
    float4 rgba = src.read(p);
    float3 linear = saturate(rgba.rgb);
    float3 encoded = select(1.055f * pow(linear, float3(1.0f/2.4f)) - 0.055f,
                            12.92f * linear, linear <= 0.0031308f);
    dst.write(float4(saturate(encoded), 1.0f), p);
}

// Optional EDR output of this SDR artwork. The display pass alone expands
// bright areas. Preserve dark tones, hue and opacity, and bound output to the
// headroom currently available from the screen.
fragment half4 canvasEDR(VertexOut in [[stage_in]], texture2d<half> source [[texture(0)]],
                         constant float& headroom [[buffer(0)]]) {
    constexpr sampler stageImage(min_filter::linear, mag_filter::linear, address::clamp_to_edge);
    const half4 src = source.sample(stageImage, in.uv);
    half3 rgb = saturate(src.rgb / max(half(0.0001), src.a));
    half3 linear = select(pow((rgb + 0.055h) / 1.055h, half3(2.4h)),
                          rgb / 12.92h, rgb <= 0.04045h);
    half light = dot(linear,half3(0.2126h, 0.7152h, 0.0722h));
    half gain = 1.0h + smoothstep(0.46h,1.0h,light) * (half(headroom) - 1.0h);
    return half4(linear * gain * src.a,src.a);
}
