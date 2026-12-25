#include <metal_stdlib>
using namespace metal;

float hash(float2 p) {
    float3 v = fract(p.xyx * float3(0.1031, 0.1030, 0.0973));
    v += dot(v, v.yzx + 33.33);
    return fract((v.x + v.y) * v.z);
}

float noise(float2 p) {
    float2 c = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(c), hash(c + float2(1, 0)), f.x),
               mix(hash(c + float2(0, 1)), hash(c + 1.0), f.x), f.y);
}

float ridge(float2 v) {
    return 1.0 - abs(2.0 * noise(v) - 1.0);
}

float course(float z) {
    return 2.1 * sin(0.16 * z) + 0.6 * sin(0.43 * z);
}

float altitude(float2 p) {
    float bank = max(0.0, abs(p.x - course(p.y)) - 3.8);
    float2 q = float2(p.x * 0.11 + p.y * 0.035, p.y * 0.113) + 3.14;
    float rock = 0.65 * ridge(q) + 0.24 * ridge(q * 2.63 + 1.2) +
                 0.09 * ridge(q * 7.7) + 0.035 * ridge(q * 18.1);
    return min(bank * 1.1, 14.0) * (0.28 + 1.25 * rock) - 0.55;
}

float3 sky(float3 ray, float3 sun) {
    float height = max(0.0, ray.y);
    float3 col = mix(float3(1.0, 0.78, 0.61), float3(0.15, 0.48, 0.70),
                     smoothstep(0.0, 0.45, height));
    float2 p = ray.xz / (0.045 + height) * float2(1.7, 4.0);
    float cloud = noise(p) + 0.45 * noise(p * 2.8) + 0.2 * noise(p * 7.0);
    col = mix(col, float3(1, 0.89, 0.74), smoothstep(0.85, 1.34, cloud) * 0.63);
    float d = length(ray - sun);
    col += float3(1, 0.68, 0.35) * (0.6 * exp(-6.0 * d) + 0.49 * exp(-31.0 * d));
    return mix(col, float3(1.0, 1.0, 0.95), 1.0 - smoothstep(0.042, 0.044, d));
}

float3 mountain(float3 p, float t, float3 sun) {
    float e = max(0.007, 0.0007 * t);
    float2 dx = float2(e, 0), dz = dx.yx;
    float3 n = normalize(float3(altitude(p.xz - dx) - altitude(p.xz + dx), 2.0 * e,
                                 altitude(p.xz - dz) - altitude(p.xz + dz)));
    float2 uv = p.xz + float2(0.48, 1.0) * p.y;
    float detail = noise(uv * 4.0) * 0.65 + noise(uv * 19.0) * 0.35;
    float light = saturate(dot(n, normalize(sun + float3(-0.5, 0.52, -0.8))));
    float snow = smoothstep(6.4, 7.8, p.y + 3.1 * n.y + 1.5 * detail);
    float3 rock = mix(float3(0.12, 0.14, 0.22), float3(0.84, 0.46, 0.28), light);
    float3 trees = mix(float3(0.026, 0.13, 0.17), float3(0.28, 0.40, 0.29), light);
    float3 col = mix(trees, rock, smoothstep(1.7, 3.0, p.y + detail - n.y));
    col = mix(col, mix(float3(0.52, 0.63, 0.78), float3(1.14, 0.96, 0.78), light), snow);
    col *= 0.79 + 0.37 * detail;
    return col;
}

float3 lake(float3 p, float3 ray, float3 sun, float time) {
    float2 uv = p.xz * float2(3.5, 42.0);
    float ripples = noise(uv + time) + 0.38 * noise(uv * 2.6 - time);
    float facing = saturate(1.0 + ray.y);
    float3 water = mix(float3(0.015, 0.19, 0.25), float3(0.28, 0.73, 0.75),
                       pow(facing, 2.0) + 0.12 * ripples);
    float bank = abs(p.x - course(p.z));
    water *= 1.0 - 0.51 * smoothstep(1.4, 4.0, bank + 0.6 * ripples);
    float glint = exp(-14.0 * abs(ray.x - sun.x + 0.15 * (ripples - 0.7)));
    water += float3(1.0, 0.72, 0.42) * glint * (0.16 + 1.7 * smoothstep(0.79, 1.24, ripples));
    return water + (ripples - 0.65) * 0.07;
}

// Intersect each gate in its own plane, back to front.
float3 gates(float3 col, float3 eye, float3 ray, float hit, float pixel) {
    float next = floor((eye.z - 8.0) / 11.0) * 11.0 + 19.0;
    for (int i = 3; i >= 0; i--) {
        float z = next + 11.0 * i;
        float t = (z - eye.z) / ray.z;
        if (t > hit) continue;
        float2 p = (eye + ray * t).xy - float2(course(z), 2.35 + 0.38 * cos(0.25 * z));
        float d = length(p) - 1.57, aa = pixel * t;
        if (abs(d) > 0.42) continue;
        float phase = atan2(p.y, p.x) / 6.2831853;
        float bracket = step(0.455, abs(fract(phase * 8.0) - 0.5));
        float tick = step(0.398, abs(fract(phase * 96.0) - 0.5));
        float3 gold = i == 0 ? float3(1, 0.57, 0.075) : float3(0.48, 1.0, 0.92);
        float3 metal = float3(0.04, 0.09, 0.14) + saturate(p.y * 0.33 + 0.3) * 0.28;
        float3 shell = mix(metal, gold, bracket * 0.97);
        float inner = 1.0 - smoothstep(0.014, 0.014 + aa, abs(d + 0.022));
        shell = mix(shell, mix(gold, float3(1, 0.97, 0.81), 0.67), inner);
        shell += gold * tick * smoothstep(0.021, 0.028, d);
        float edge = 1.0 - smoothstep(0.053, 0.053 + aa, abs(d) - 0.054 * bracket);
        col = mix(col, shell, edge * exp(-0.009 * t));
        col += gold * (0.54 * exp(-19.0 * abs(d + 0.02)));
    }
    return col;
}

kernel void world(texture2d<float, access::write> target [[texture(0)]],
                  constant float &time [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= target.get_width() || gid.y >= target.get_height()) return;
    float2 size = float2(target.get_width(), target.get_height());
    float2 uv = (float2(gid) + 0.5 - 0.5 * size) / size.y;
    float z = time * 2.35;
    float3 eye = float3(course(z), 2.35 + 0.38 * cos(0.25 * z), z);
    float3 ray = normalize(float3(uv.x + 0.06 * cos(0.16 * z), -uv.y - 0.115, 1.02));
    float3 sun = normalize(float3(-0.265, 0.122, 1.0));
    float water = ray.y < 0 ? -eye.y / ray.y : 150.0;
    float end = min(115.0, water);
    float t = 0.5;
    float prev = t;
    for (int i = 0; i < 105 && t < end; i++) {
        float3 p = eye + t * ray;
        float gap = p.y - altitude(p.xz);
        if (gap < 0.0) break;
        prev = t;
        t += clamp(gap * 0.31, 0.015 + t * 0.006, 0.36 + t * 0.085);
    }
    float3 col;
    if (t < end) {
        for (int i = 0; i < 6; i++) {
            float mid = (prev + t) * 0.5;
            float3 sample = eye + mid * ray;
            if (sample.y < altitude(sample.xz)) t = mid;
            else prev = mid;
        }
        col = mountain(eye + ray * t, t, sun);
    } else if (water < 115.0) {
        t = water;
        col = lake(eye + ray * t, ray, sun, time);
    } else {
        t = 150.0;
        col = sky(ray, sun);
    }
    if (t < 150.0) {
        float3 haze = mix(float3(0.6, 0.73, 0.85), float3(1.0, 0.78, 0.59),
                           pow(saturate(dot(ray, sun)), 20.0));
        col = mix(col, haze, 1.0 - exp(-0.026 * t));
    }
    col = gates(col, eye, ray, t, 0.8 / size.y);
    col *= 1.04 - 0.26 * dot(uv, uv);
    target.write(float4(col, 1), gid);
}

kernel void composite(texture2d<float, access::sample> scene [[texture(0)]],
                      texture2d<float, access::read> hud [[texture(1)]],
                      texture2d<float, access::write> dst [[texture(2)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5) / float2(dst.get_width(), dst.get_height());
    float4 overlay = hud.read(gid);
    dst.write(overlay + (1.0 - overlay.a) * scene.sample(linear, uv), gid);
}
