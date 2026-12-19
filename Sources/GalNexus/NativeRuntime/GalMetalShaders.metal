#include <metal_stdlib>
using namespace metal;

struct GalVertexUniforms {
    float2 scale;
    float2 offset;
};

struct GalFragmentUniforms {
    int32_t layoutMode;    /* 0 = normal RGBA/BGRA, 1 = side-by-side alpha, 2 = top-bottom alpha */
    int32_t scalingFilter; /* 0 = linear, 1 = nearest, 2 = CAS sharpen */
    float brightness;
    float contrast;
    float saturation;
    float gamma;
    float sharpness;
    float texelW;
    float texelH;
    float _pad0;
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

static inline float3 gal_apply_color_grade(float3 rgb, constant GalFragmentUniforms &p) {
    float invGamma = 1.0 / max(p.gamma, 0.25);
    float3 graded = pow(max(rgb, float3(0.0)), float3(invGamma));
    graded = (graded - 0.5) * p.contrast + 0.5 + p.brightness;
    float luma = dot(graded, float3(0.299, 0.587, 0.114));
    graded = mix(float3(luma), graded, p.saturation);
    return clamp(graded, 0.0, 1.0);
}

static inline float3 gal_sample_cas(
    texture2d<float> tex,
    sampler linSampler,
    float2 uv,
    float2 texel,
    float sharpness
) {
    float3 c = tex.sample(linSampler, uv).rgb;
    float3 n = tex.sample(linSampler, uv + float2(0.0, -texel.y)).rgb;
    float3 s = tex.sample(linSampler, uv + float2(0.0,  texel.y)).rgb;
    float3 e = tex.sample(linSampler, uv + float2( texel.x, 0.0)).rgb;
    float3 w = tex.sample(linSampler, uv + float2(-texel.x, 0.0)).rgb;

    float3 minRGB = min(min(min(n, s), min(e, w)), c);
    float3 maxRGB = max(max(max(n, s), max(e, w)), c);

    float3 amp = clamp(min(minRGB, 2.0 - maxRGB) / max(maxRGB, float3(1e-4)), 0.0, 1.0);
    amp = sqrt(amp);
    float peak = mix(-0.125, -0.20, clamp(sharpness, 0.0, 1.0));
    float3 weight = amp * peak;
    float3 rcpWeight = 1.0 / (1.0 + 4.0 * weight);
    float3 sharpened = ((n + s + e + w) * weight + c) * rcpWeight;
    return clamp(sharpened, 0.0, 1.0);
}

fragment float4 gal_vn_fragment(
    GalVertexOut in [[stage_in]],
    texture2d<float> tex [[texture(0)]],
    constant GalFragmentUniforms &params [[buffer(0)]]
) {
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr sampler nearestSampler(coord::normalized, address::clamp_to_edge, filter::nearest);

    if (params.layoutMode == 1) {
        /* Side-by-side transparent movie: left half RGB, right half alpha luma */
        float2 colorUV = float2(in.texCoord.x * 0.5, in.texCoord.y);
        float2 alphaUV = float2(0.5 + in.texCoord.x * 0.5, in.texCoord.y);
        float3 rgb = (params.scalingFilter == 1)
            ? tex.sample(nearestSampler, colorUV).rgb
            : tex.sample(linearSampler, colorUV).rgb;
        float3 mask = (params.scalingFilter == 1)
            ? tex.sample(nearestSampler, alphaUV).rgb
            : tex.sample(linearSampler, alphaUV).rgb;
        float alpha = dot(mask, float3(0.299, 0.587, 0.114));
        return float4(gal_apply_color_grade(rgb, params), alpha);
    } else if (params.layoutMode == 2) {
        /* Top-bottom transparent movie: top half RGB, bottom half alpha luma */
        float2 colorUV = float2(in.texCoord.x, in.texCoord.y * 0.5);
        float2 alphaUV = float2(in.texCoord.x, 0.5 + in.texCoord.y * 0.5);
        float3 rgb = (params.scalingFilter == 1)
            ? tex.sample(nearestSampler, colorUV).rgb
            : tex.sample(linearSampler, colorUV).rgb;
        float3 mask = (params.scalingFilter == 1)
            ? tex.sample(nearestSampler, alphaUV).rgb
            : tex.sample(linearSampler, alphaUV).rgb;
        float alpha = dot(mask, float3(0.299, 0.587, 0.114));
        return float4(gal_apply_color_grade(rgb, params), alpha);
    }

    float4 sampled;
    if (params.scalingFilter == 1) {
        sampled = tex.sample(nearestSampler, in.texCoord);
    } else if (params.scalingFilter == 2 && params.texelW > 0.0 && params.texelH > 0.0) {
        float3 sharp = gal_sample_cas(tex, linearSampler, in.texCoord, float2(params.texelW, params.texelH), params.sharpness);
        float alpha = tex.sample(linearSampler, in.texCoord).a;
        sampled = float4(sharp, alpha);
    } else {
        sampled = tex.sample(linearSampler, in.texCoord);
    }

    return float4(gal_apply_color_grade(sampled.rgb, params), sampled.a);
}
