// Adapted from VHS Productions, © 2026 Dmitry Kurash (MIT).
// engine/crt/gl/shaders.ts: SIGNAL, tube's scan-line beam, down and up.
// Hash without Sine by Dave Hoskins (MIT). See bundled VHS-Productions-LICENSE.txt.
#include <metal_stdlib>
#include <CoreImage/CoreImage.h>
using namespace metal;

extern "C" { namespace coreimage {

float ah11(float p) { p = fract(p * 0.1031); p *= p + 33.33; p *= p + p; return fract(p); }
float ah21(float2 p) {
    float3 q = fract(float3(p.x, p.y, p.x) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}
float aluma(float3 c) { return dot(c, float3(0.299, 0.587, 0.114)); }
float3 apicture(sampler image, float2 p, float2 size) {
    float4 c = image.sample(image.transform(float2(p.x, 1.0 - p.y) * size));
    return c.a > 0.00001 ? c.rgb / c.a : float3(0.0);
}

float4 analogSignal(sampler image, float2 size, float2 res, float frame,
                    float tape, float track, float hold, float lag, float snow, destination dest) {
    float2 uv = dest.coord() / size;
    uv.y = 1.0 - uv.y;
    float2 p = uv;
    float line = floor(p.y * 480.0);
    float ts = floor(frame / hold);
    float tband = 0.0, heads = 0.0;
    if (tape > 0.0) {
        float tb = ah21(float2(line, ts * 1.7)) - 0.5;
        p.x += tape * (tb * 0.0022 + 0.0035 * sin(p.y * 23.0 + ts * 0.9) + 0.002 * sin(p.y * 61.0 - ts * 1.3));
        p.x += tape * 0.045 * exp(-p.y * 26.0) * (0.6 + 0.4 * sin(ts * 2.1));
        heads = smoothstep(0.962, 0.972, p.y);
        p.x += tape * heads * (0.035 + 0.05 * ah11(ts * 3.3) + 0.012 * tb);
        float by = fract(0.83 - ts * 0.061);
        float bh = 0.02 + 0.1 * track;
        tband = (1.0 - smoothstep(bh * 0.35, bh, abs(p.y - by))) * step(0.02, track);
        p.x += tband * track * (0.05 * (ah21(float2(line, ts)) - 0.5) + 0.06 * sin((p.y - by) / bh * 3.0));
    }
    // Keep the original bandwidth-weighted red/blue delay; green carries the luminance detail.
    float3 col = apicture(image, p, size);
    if (lag > 0.0) {
        float s = 1.1, cs = lag / s;
        float3 acc = float3(0.0), wsum = float3(0.0);
        for (int i = -3; i <= 3; i++) {
            float fi = float(i);
            float3 c = apicture(image, p + float2(fi * s / res.x, 0.0), size);
            float3 x = float3(fi + cs, fi, fi - cs);
            float3 w = exp(-0.5 * x * x / 1.4);
            acc += c * w;
            wsum += w;
        }
        col = acc / max(wsum, float3(1e-30));
    }
    float sn = ah21(floor(uv * res * float2(0.5, 1.0)) + frame * 13.7);
    col += snow * (sn - 0.42);
    if (tape > 0.0) {
        float wpx = 5.5 / res.x;
        float3 cl = apicture(image, p - float2(wpx * 1.6, 0), size);
        float3 cr = apicture(image, p + float2(wpx * 1.6, 0), size);
        float3 cw = (apicture(image, p - float2(wpx * 3.5, 0), size) + cl + cr + apicture(image, p + float2(wpx * 3.5, 0), size)) * 0.25;
        float y0 = aluma(col);
        float3 chroma = float3(cl.r, cw.g, cr.b);
        chroma -= aluma(chroma);
        float3 taped = float3(y0 + 0.35 * (y0 - aluma(cw))) + chroma * 1.25;
        taped += max(aluma(apicture(image, p - float2(0.012, 0), size)) - 0.75, 0.0) * 0.5;
        float fc = sin(uv.y * 37.0 + ts * 0.7 + sin(uv.x * 2.3 + ts)) * sin(uv.y * 5.0 - ts * 0.3);
        taped += 0.035 * fc * float3(1.0, -0.4, -0.9);
        float st = ah21(float2(floor(uv.x * res.x / 14.0), line + ts * 7.0)) - 0.5;
        taped += st * (0.05 + 0.5 * tband * track + 0.3 * heads);
        float dropLine = step(0.9965 - 0.004 * track, ah21(float2(line, ts * 5.1)));
        float dropAt = ah21(float2(line, ts * 9.7));
        taped += dropLine * smoothstep(0.0, 0.01, uv.x - dropAt) * (1.0 - smoothstep(0.02, 0.16, uv.x - dropAt)) * 0.8;
        float2 cn = float2(floor(uv.x * res.x / 26.0), floor(line / 2.0));
        taped += (float3(ah21(cn + ts * 3.1), ah21(cn + ts * 4.7), ah21(cn + ts * 6.3)) - 0.5) * float3(0.055, 0.025, 0.07);
        float2 sq = float2(uv.x * 5.0, uv.y * 21.0) + ts * 0.37;
        float2 si = floor(sq), sf = fract(sq);
        sf = sf * sf * (3.0 - 2.0 * sf);
        float blot = mix(mix(ah21(si), ah21(si + float2(1, 0)), sf.x), mix(ah21(si + float2(0, 1)), ah21(si + float2(1, 1)), sf.x), sf.y);
        taped += smoothstep(0.74, 0.92, blot) * (ah21(float2(floor(uv.x * res.x / 5.0), line + ts)) - 0.35) * 0.2 * (0.3 + track);
        float hw = 0.07 * sin(ts * 0.53 + uv.y * 3.0);
        taped = mix(taped, taped.gbr, max(hw, 0.0));
        taped = mix(taped, taped.brg, max(-hw, 0.0));
        taped = taped * (0.93 + 0.07 * sin(ts * 1.9)) + float3(0.03, 0.032, 0.055);
        col = mix(col, taped, tape);
    }
    float a = image.sample(image.transform(dest.coord())).a;
    return float4(max(col, 0.0) * a, a);
}

float4 analogLines(sampler image, float2 size, float scale, float depth, destination dest) {
    float2 uv = dest.coord() / size;
    float count = 240.0 / scale;
    float y = uv.y * count, yi = floor(y - 0.5);
    float4 original = image.sample(image.transform(dest.coord()));
    float3 even = original.a > 0.00001 ? original.rgb / original.a : float3(0);
    float3 lines = float3(0);
    for (int k = 0; k < 2; k++) {
        float yc = yi + 0.5 + float(k), d = y - yc;
        float4 px = image.sample(image.transform(float2(dest.coord().x, clamp(yc / count, 0.002, 0.998) * size.y)));
        float3 s = px.a > 0.00001 ? px.rgb / px.a : float3(0);
        float3 bw = mix(float3(0.18), float3(0.32), sqrt(clamp(s, 0.0, 1.0))) / sqrt(max(depth, 1.0));
        lines += s * exp(-0.5 * d * d / (bw * bw)) / (bw * 2.5066);
    }
    // Suppress unresolved lines at low preview quality instead of showing moiré.
    float cut = min(depth, 1.0) * (1.0 - smoothstep(0.3, 0.75, count / size.y));
    return float4(mix(even, lines, cut) * original.a, original.a);
}

float4 analogDown(sampler image, float2 ratio, destination dest) {
    float2 p = dest.coord() * ratio;
    float4 sum = image.sample(image.transform(p)) * 0.125;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            if (x != 0 || y != 0) {
                float w = (x != 0 && y != 0) ? 0.03125 : 0.0625;
                sum += image.sample(image.transform(p + float2(x, y) * 2.0)) * w;
            }
        }
    }
    for (int y = -1; y <= 1; y += 2) {
        for (int x = -1; x <= 1; x += 2) {
            sum += image.sample(image.transform(p + float2(x, y))) * 0.125;
        }
    }
    return sum;
}

float4 analogUp(sampler coarse, sampler base, float2 ratio, float weight, float coarseWeight, destination dest) {
    float2 p = dest.coord() * ratio;
    float4 sum = float4(0);
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            float w = float((x == 0 ? 2 : 1) * (y == 0 ? 2 : 1)) / 16.0;
            sum += coarse.sample(coarse.transform(p + float2(x, y))) * w;
        }
    }
    return sum * coarseWeight + base.sample(base.transform(dest.coord())) * weight;
}

float4 analogGlow(sampler original, sampler linear, sampler glow, float2 ratio, destination dest) {
    float4 src = original.sample(original.transform(dest.coord()));
    float3 c = linear.sample(linear.transform(dest.coord())).rgb + glow.sample(glow.transform(dest.coord() * ratio)).rgb;
    c /= max(src.a, 0.00001);
    // Linear to sRGB, without a shoulder that would alter the unfiltered picture or clip HDR highlights.
    c = select(1.055 * pow(max(c, 0.0), float3(1.0 / 2.4)) - 0.055, c * 12.92, c <= 0.0031308);
    return float4(c * src.a, src.a);
}

} }
