#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Geometry is design/app-icons/horizons.html in tile units: 0...1 across the icon's 16-unit square.
// Output is premultiplied light over a clear background, so the ground is where nothing is drawn.

// The camera moves toward this point, which stays fixed on screen.
static constant float2 focal = float2(0.5, 0.42);

// How fast each layer grows as the camera approaches; nearer things grow faster.
static constant float moonDepth = 0.55;
static constant float sunDepth = 0.85;
static constant float barDepth = 1.0;
static constant float groundDepth = 1.15;

static float hash(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static float4 over(float4 under, float3 color, float alpha) {
    alpha = saturate(alpha);
    return float4(color * alpha, alpha) + under * (1.0 - alpha);
}

static float2 dolly(float2 uv, float scale) {
    return focal + (uv - focal) / scale;
}

static float starfield(float2 uv, float zoom, float time, float pixel) {
    float light = 0.0;
    for (int i = 0; i < 3; i++) {
        float layer = float(i);
        float scale = pow(zoom, 0.3 + 0.5 * layer);
        float cell = 0.12;
        float2 p = dolly(uv, scale) / cell + layer * 31.7;
        float2 id = floor(p);
        float h = hash(id);
        if (h > 0.3) continue;
        float2 at = 0.15 + 0.7 * float2(hash(id + 3.1), hash(id + 7.7));
        float d = length(fract(p) - at) * cell * scale;
        float size = max((0.0016 + 0.003 * hash(id + 5.3)) * scale, 0.8 * pixel);
        float twinkle = 0.7 + 0.3 * sin(time * (1.3 + 2.5 * hash(id + 9.1)) + h * 60.0);
        float brightness = 0.35 + 0.65 * pow(hash(id + 1.9), 2.0);
        light += exp(-pow(d / size, 2.0)) * brightness * twinkle;
    }
    return saturate(light);
}

[[ stitchable ]] half4 horizon(float2 position, half4 current, float2 origin, float side, float time,
                               float zoom, float night, float moonWax, float sunLift, float horizonDrop,
                               float dawn, float star, float barSettle, float onLight,
                               half4 air, half4 rim, half4 sun, half4 moon, half4 glow) {
    float2 uv = (position - origin) / side;
    float pixel = 1.0 / side;

    float3 airC = float3(air.rgb);
    float3 rimC = float3(rim.rgb);
    float3 sunC = float3(sun.rgb);
    float3 moonC = float3(moon.rgb);
    float3 glowC = float3(glow.rgb) / max(float(glow.a), 0.001);
    float4 c = float4(0.0);

    // Stars: the night sky, fading as the sun comes up. White has no room for them.
    float stars = starfield(uv, zoom, time, pixel) * night * (1.0 - 0.75 * dawn) * (1.0 - onLight);
    c = over(c, mix(moonC, float3(1.0), 0.6), stars);

    // Atmosphere. It arrives with the sun and swells as it climbs.
    float sunScale = pow(zoom, sunDepth);
    float2 su = dolly(uv, sunScale);
    float sunAA = 0.5 * pixel / sunScale;
    float2 airCenter = float2(0.49, 0.79 - 0.6 * max(sunLift, 0.0));
    float2 airRadius = float2(0.68, 0.36) * (1.0 + 0.3 * dawn);
    float airT = smoothstep(0.0, 1.0, 1.0 - length((su - airCenter) / airRadius));
    float3 airTint = mix(mix(airC, rimC, 0.2 * dawn), mix(rimC, sunC, 0.5), onLight);
    c = over(c, airTint, airT * mix(1.0, 0.28, onLight) * 1.25 * dawn);
    c = over(c, mix(rimC, sunC, 0.3), airT * airT * 0.3 * dawn);

    // Moon halo, then the crescent: a disk with an offset bite.
    float moonScale = pow(zoom, moonDepth);
    float2 mu = dolly(uv, moonScale);
    float moonAA = 0.5 * pixel / moonScale;
    float moonSize = 1.0 + 0.22 * moonWax;
    float2 moonCenter = float2(0.31875, 0.359375);
    float haloT = saturate(1.0 - length(mu - moonCenter) / (0.125 * (1.0 + 0.6 * moonWax)));
    c = over(c, moonC, night * haloT * (0.10 + 0.16 * moonWax) * mix(1.0, 2.2, onLight));
    c = over(c, moonC, night * haloT * haloT * haloT * 0.35 * moonWax);

    float2 biteCenter = moonCenter + float2(-0.0175, -0.02) * moonSize * (1.0 + 0.55 * moonWax);
    float biteEdge = max(0.000575 * moonSize, moonAA);
    float disk = 1.0 - smoothstep(-moonAA, moonAA, length(mu - moonCenter) - 0.0625 * moonSize);
    float bite = smoothstep(-biteEdge, biteEdge, length(mu - biteCenter) - 0.0563 * moonSize);
    float3 moonFill = mix(mix(moonC, float3(1.0), 0.3 * moonWax), moonC * 0.8, onLight);
    c = over(c, moonFill, night * disk * bite);

    // Sun: the recipe's soft shadow, dawn bloom, then the disk.
    float2 sunCenter = float2(0.5, 0.9375 - sunLift);
    float sunD = length(su - sunCenter) - 0.25;
    float sunOut = max(sunD, 0.0);
    c = over(c, glowC, float(glow.a) * (1.0 - smoothstep(-0.045, 0.045, sunD - 0.008)) * mix(1.0, 1.6, onLight));
    c = over(c, glowC, exp(-sunOut / 0.11) * 0.62 * dawn);
    c = over(c, mix(sunC, rimC, onLight), exp(-sunOut / 0.022) * 0.55 * dawn);

    float sunT = saturate(((su.y - sunCenter.y + 0.25) / 0.5 - 0.06) / 0.79);
    sunT = mix(sunT, saturate(sunT * 1.5 + 0.12), onLight);
    float3 sunFill = mix(sunC, rimC, sunT);
    sunFill = mix(sunFill, mix(sunC, float3(1.0), 0.45), 0.6 * dawn * (1.0 - sunT) * (1.0 - onLight));
    c = over(c, sunFill, 1.0 - smoothstep(-sunAA, sunAA, sunD));

    // Light bar: what is left of the 32-unit circle outside a larger, offset one.
    float barScale = pow(zoom, barDepth);
    float2 bu = dolly(uv, barScale);
    float barAA = 0.5 * pixel / barScale;
    float2 pivot = float2(-0.05, 0.99);
    float2 arm = bu - pivot;
    float outerD = length(arm) - 1.0;
    float innerD = 1.0391 - length(bu - float2(-0.11, 1.02));
    float innerEdge = max(0.0009, barAA);
    float band = (1.0 - smoothstep(-barAA, barAA, outerD)) * (1.0 - smoothstep(-innerEdge, innerEdge, innerD));
    float bandD = max(max(outerD, innerD), 0.0);
    float3 barFill = mix(rimC, sunC, saturate(dot(arm, float2(0.788, 0.616)) / (2.808 * 0.42)));

    // s runs along the bar: 0 at the resting horizon, 1 near its tapered tip.
    float s = (atan2(-arm.y, arm.x) - 0.2) / 1.17;
    float tip = 1.0 - smoothstep(0.8, 1.06, s);
    // The icon's top edge cuts the bar at s = 1.05; past that it fades out instead.
    float edge = 1.0 - smoothstep(0.95, 1.1, s);
    band *= edge;
    // The star has drawn everything above it.
    float drawn = smoothstep(star - 0.004, star + 0.025, s);
    float flight = 1.0 - barSettle;
    float trail = drawn * edge * exp(-max(s - star, 0.0) / 0.22) * flight;
    float ripple = (0.5 + 0.5 * sin(s * 46.0 - time * 5.2)) * (0.5 + 0.5 * sin(s * 17.0 + time * 2.3));
    float shimmer = dawn * barSettle * ripple;
    float3 barLight = mix(mix(barFill, sunC, 0.5), barFill, onLight);
    float3 hot = mix(mix(sunC, float3(1.0), 0.7), rimC * 0.8, onLight);
    c = over(c, barLight, drawn * tip * exp(-bandD / 0.014) * (0.3 * dawn * barSettle + 0.35 * shimmer));
    c = over(c, barLight, drawn * tip * exp(-bandD / 0.06) * 0.1 * dawn * barSettle);
    c = over(c, mix(barLight, hot, 0.6), exp(-bandD / 0.012) * trail * 1.3);
    c = over(c, barLight, exp(-bandD / 0.05) * trail * 0.5);
    c = over(c, mix(barFill, hot, saturate(0.9 * trail + 0.3 * shimmer)), drawn * band);

    // The star itself: a hot core, bloom, and a four-point flare.
    float headAngle = 0.2 + 1.17 * star;
    float2 head = pivot + 0.997 * float2(cos(headAngle), -sin(headAngle));
    float2 toHead = (bu - head) * barScale;
    float headD = length(toHead);
    float alive = smoothstep(1.14, 0.98, star) * flight;
    float spikes = exp(-abs(toHead.y) / 0.0016) * exp(-abs(toHead.x) / 0.09)
        + exp(-abs(toHead.x) / 0.0016) * exp(-abs(toHead.y) / 0.07);
    float3 coreC = mix(float3(1.0), rimC, onLight);
    c = over(c, hot, alive * exp(-headD / 0.035) * 0.55);
    c = over(c, coreC, alive * saturate(exp(-headD / 0.005) * 1.4 + spikes * 0.8));

    // All light ends at the ground's curve, which flares where the star lands.
    float groundScale = pow(zoom, groundDepth);
    float2 gu = dolly(uv, groundScale);
    float groundAA = 0.5 * pixel / groundScale;
    float gx = clamp((gu.x - 0.5) / 2.0, -1.0, 1.0);
    float groundD = gu.y - (1.259375 + horizonDrop - 0.5 * sqrt(1.0 - gx * gx));
    float landing = exp(-pow((star + 0.03) / 0.06, 2.0)) * flight;
    float haze = exp(-max(-groundD, 0.0) / 0.02) * exp(-pow((gu.x - 0.5) / 0.4, 2.0)) * dawn;
    float splash = exp(-max(-groundD, 0.0) / 0.03) * exp(-pow((gu.x - 0.88) / 0.25, 2.0)) * landing;
    c = over(c, mix(rimC, sunC, 0.4), haze * 0.4 + splash * 0.6);
    c *= 1.0 - smoothstep(-groundAA, groundAA, groundD);

    if (c.a > 0.004) {
        c *= saturate(c.a + (hash(position * 3.0) - 0.5) / 255.0) / c.a;
    }
    return half4(c);
}

// Lights the wordmark left to right, from nothing to the icon's colors.
[[ stitchable ]] half4 wordmark(float2 position, half4 current, float2 size, float reveal, float onLight,
                                half4 rim, half4 sun) {
    float2 uv = position / size;
    float soft = 0.4;
    float front = mix(-0.2, 1.1 + soft, reveal);
    float lit = 1.0 - smoothstep(front - soft, front, uv.x);
    float flare = exp(-pow((uv.x - front + 0.06) / 0.13, 2.0))
        * smoothstep(0.0, 0.1, reveal) * (1.0 - smoothstep(0.8, 1.0, reveal));

    float3 rimC = float3(rim.rgb);
    float3 sunC = float3(sun.rgb);
    float t = saturate(0.7 * uv.x + 0.55 * (1.0 - uv.y) - 0.1);
    float3 fill = mix(rimC, sunC, t * mix(1.0, 0.3, onLight));
    float3 hot = mix(mix(sunC, float3(1.0), 0.65), rimC * 0.75, onLight);
    float alpha = saturate(lit + flare);
    return half4(half3(mix(fill, hot, saturate(flare)) * alpha), half(alpha)) * current.a;
}
