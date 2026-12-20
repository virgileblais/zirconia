#include <metal_stdlib>
using namespace metal;

struct Vertex { packed_float3 position, normal; };
struct Uniforms {
    float4x4 rotation;
    float4 viewport; // x/y correction, zoom, dark appearance
};
struct Raster {
    float4 position [[position]];
    float3 normal;
    float3 world;
};

vertex Raster modelVertex(uint id [[vertex_id]], const device Vertex *vertices [[buffer(0)]],
                         constant Uniforms &u [[buffer(1)]]) {
    Vertex v = vertices[id];
    float3 p = (u.rotation * float4(v.position, 1)).xyz;
    float3 n = (u.rotation * float4(v.normal, 0)).xyz;
    float d = 3.3 - p.z;
    float4 clip = float4(p.xy * u.viewport.xy * u.viewport.z, d * 1.05 - 0.6, d);
    return {clip, n, p};
}

fragment float4 modelColor(Raster in [[stage_in]]) {
    float3 n = normalize(in.normal);
    float3 v = normalize(float3(0, 0, 3.3) - in.world);
    if (dot(n, v) < 0) n = -n;
    float3 l = normalize(float3(-0.48, 0.81, 0.72));
    float3 r = normalize(float3(0.85, 0.35, -0.2));
    float diffuse = max(dot(l,n), 0.0);
    float edge = pow(1.0 - max(0.0, dot(n,v)), 3.0);
    float gloss = pow(max(dot(n, normalize(l+v)), 0.0), 28.0);
    float3 base = mix(float3(0.24,0.20,0.63), float3(0.6,0.84,1.0), n.y*0.5+0.5);
    float3 rgb = base * (0.52 + diffuse*0.65) + float3(0.23,0.40,0.47)*max(dot(n,r),0.0);
    return float4(rgb + (0.18*edge + 0.4*gloss), 1);
}
