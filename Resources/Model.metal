#include <metal_stdlib>
using namespace metal;

struct Vertex { packed_float3 position, normal; };
struct Uniforms {
    float4x4 rotation;
    float4 viewport; // aspect correction and scale
    float4 offset;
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
    float2 xy = (p.xy * u.viewport.z + u.offset.xy) * u.viewport.xy;
    float4 clip = float4(xy, 0.5 - p.z * 0.45, 1.0);
    return {clip, n, p};
}

fragment float4 modelColor(Raster in [[stage_in]]) {
    float3 n = normalize(in.normal);
    float3 v = float3(0, 0, 1);
    if (dot(n, v) < 0) n = -n;
    float3 l = normalize(float3(-0.48, 0.81, 0.72));
    float3 r = normalize(float3(0.85, 0.35, -0.2));
    float diffuse = max(dot(l,n), 0.0);
    float edge = pow(1.0 - max(0.0, dot(n,v)), 3.0);
    float gloss = pow(max(dot(n, normalize(l+v)), 0.0), 28.0);
    float3 base = mix(float3(0.30,0.37,0.42), float3(0.66,0.73,0.78), n.y*0.5+0.5);
    float3 rgb = base * (0.55 + diffuse*0.55 + 0.045*in.world.y) + float3(0.21,0.26,0.30)*max(dot(n,r),0.0);
    float3 rim = mix(float3(0.48,0.86,1), float3(1,0.78,0.52), n.x*0.5+0.5);
    return float4(rgb + 0.35*edge*rim + 0.34*gloss, 1);
}
