#include <metal_stdlib>
using namespace metal;

struct GalVertexUniforms {
    float2 scale;
    float2 offset;
};

struct GalAlphaUniforms {
    int32_t layoutMode; /* 0 = normal RGBA/BGRA, 1 = side-by-side alpha, 2 = top-bottom alpha */
};

struct GalVertexOut {
    float4 position [[position]];
    float2 texCoord;
};

vertex GalVertexOut gal_vertex_quad(
    uint vertexID [[vertex_id]],
    constant GalVertexUniforms &uniforms [[buffer(0)]]
) {
    constexpr float2 positions[4] = {
        float2(-1.0,  1.0),
        float2( 1.0,  1.0),
        float2(-1.0, -1.0),
        float2( 1.0, -1.0)
    };
    constexpr float2 uvs[4] = {
        float2(0.0, 0.0),
        float2(1.0, 0.0),
        float2(0.0, 1.0),
        float2(1.0, 1.0)
    };

    GalVertexOut out;
    out.position = float4(positions[vertexID] * uniforms.scale + uniforms.offset, 0.0, 1.0);
    out.texCoord = uvs[vertexID];
    return out;
}

fragment float4 gal_vn_fragment(
    GalVertexOut in [[stage_in]],
    texture2d<float> tex [[texture(0)]],
    constant GalAlphaUniforms &params [[buffer(0)]]
) {
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);

    if (params.layoutMode == 1) {
        /* Side-by-side transparent movie: left half RGB, right half alpha luma */
        float2 colorUV = float2(in.texCoord.x * 0.5, in.texCoord.y);
        float2 alphaUV = float2(0.5 + in.texCoord.x * 0.5, in.texCoord.y);
        float3 rgb = tex.sample(linearSampler, colorUV).rgb;
        float3 mask = tex.sample(linearSampler, alphaUV).rgb;
        float alpha = dot(mask, float3(0.299, 0.587, 0.114));
        return float4(rgb, alpha);
    } else if (params.layoutMode == 2) {
        /* Top-bottom transparent movie: top half RGB, bottom half alpha luma */
        float2 colorUV = float2(in.texCoord.x, in.texCoord.y * 0.5);
        float2 alphaUV = float2(in.texCoord.x, 0.5 + in.texCoord.y * 0.5);
        float3 rgb = tex.sample(linearSampler, colorUV).rgb;
        float3 mask = tex.sample(linearSampler, alphaUV).rgb;
        float alpha = dot(mask, float3(0.299, 0.587, 0.114));
        return float4(rgb, alpha);
    }

    return tex.sample(linearSampler, in.texCoord);
}
