// Живой 3D-глаз Sguardo: белое глянцевое яблоко, радужка голубой → сиреневый → розовый, перламутровое кольцо.
// Считается лучами на видеочипе, без картинок и моделей. Проверяется в браузере: код сцены одинаков для GLSL и Metal.
#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float eyeHash(float n) { return fract(sin(n) * 43758.5453); }
static float eyeNoise(float x) { float i = floor(x); float f = fract(x); f = f * f * (3.0 - 2.0 * f); return mix(eyeHash(i), eyeHash(i + 1.0), f); }
static float3 eyeRotX(float3 p, float a) { float c = cos(a); float s = sin(a); return float3(p.x, c * p.y - s * p.z, s * p.y + c * p.z); }
static float3 eyeRotY(float3 p, float a) { float c = cos(a); float s = sin(a); return float3(c * p.x + s * p.z, p.y, -s * p.x + c * p.z); }
// мягкая студия: светлый верх, окно-софтбокс слева сверху, розовый отсвет справа снизу
static float3 eyeEnv(float3 r) {
    float3 c = mix(float3(0.62, 0.55, 0.80), float3(0.93, 0.95, 1.0), smoothstep(-0.7, 0.8, r.y));
    c += float3(0.30, 0.08, 0.20) * smoothstep(0.2, 1.0, dot(r, normalize(float3(0.8, -0.35, 0.3))));
    float3 w = normalize(float3(-0.50, 0.62, 0.62));
    float3 wx = normalize(cross(float3(0.0, 1.0, 0.0), w));
    float3 wy = cross(w, wx);
    float2 q = float2(dot(r, wx), dot(r, wy));
    float box = smoothstep(0.26, 0.20, abs(q.x)) * smoothstep(0.30, 0.24, abs(q.y)) * step(0.0, dot(r, w));
    float bar = smoothstep(0.012, 0.024, abs(q.x + 0.02)) * smoothstep(0.012, 0.024, abs(q.y));
    c += box * bar * 3.2;
    float3 w2 = normalize(float3(0.75, 0.25, 0.45));
    c += 0.9 * smoothstep(0.965, 0.985, dot(r, w2));
    return c;
}
static float eyeRingD(float3 p, float3 ax, float R, float r) {
    float h = dot(p, ax);
    float d = length(p - ax * h) - R;
    return sqrt(d * d + h * h) - r;
}
static float3 eyeIris(float2 uv, float pupil, float time) {
    float d = length(uv);
    float a = atan2(uv.y, uv.x);
    float3 c = mix(float3(0.42, 0.76, 1.0), float3(0.50, 0.56, 1.0), smoothstep(0.28, 0.55, d));
    c = mix(c, float3(0.68, 0.46, 0.98), smoothstep(0.48, 0.74, d));
    c = mix(c, float3(0.96, 0.50, 0.80), smoothstep(0.70, 0.90, d));
    float w = a * 57.2958;
    float f1 = eyeNoise(w * 0.42 + 40.0 + 2.0 * sin(d * 7.0));
    float f2 = eyeNoise(w * 1.10 + 300.0);
    float ray = f1 * 0.6 + f2 * 0.4;
    float band = smoothstep(pupil, pupil + 0.16, d) * smoothstep(1.0, 0.72, d);
    c += (ray - 0.42) * 0.75 * band;
    c += float3(0.75, 0.90, 1.0) * 0.45 * smoothstep(pupil + 0.20, pupil + 0.01, d);
    c *= mix(1.0, 0.30, smoothstep(0.87, 1.0, d));
    return max(c, float3(0.0));
}
// uv: -1…1, центр кадра; look: взгляд -1…1; lid: 0 закрыт … 1 открыт; ring: 0…1 появление; px: размер точки
static float4 eyeShade(float2 uv, float time, float2 look, float lid, float pupil, float ringIn, float px) {
    float R = 0.60;
    float3 ro = float3(uv * 4.6 * 0.22, 4.6);
    float3 rd = normalize(float3(uv * 0.0 + (uv - uv * 4.6 * 0.22) , -4.6));
    float b = dot(ro, rd);
    float disc = b * b - (dot(ro, ro) - R * R);
    float3 L = normalize(float3(-0.50, 0.75, 0.62));
    // кольцо: наклон медленно дышит
    float3 ax = normalize(float3(0.30 + 0.10 * sin(time * 0.7), 1.0, -0.42 + 0.12 * cos(time * 0.53)));
    ax = normalize(mix(normalize(float3(1.0, 0.25, 0.9)), ax, ringIn));
    float RR = mix(0.62, 0.855, ringIn);
    float rr = 0.036 * smoothstep(0.0, 0.25, ringIn);
    float4 ball = float4(0.0);
    float tb = 1e5;
    float closest = length(ro - rd * b);
    float cover = smoothstep(R + px, R - px, closest);
    if (cover > 0.0) {
        float t = -b - sqrt(max(disc, 0.0));
        float3 p = ro + rd * t;
        float3 n = normalize(p);
        tb = t;
        // точка яблока в системе взгляда
        float3 e = eyeRotX(eyeRotY(n, -look.x * 0.62), look.y * -0.50);
        float irisR = 0.60;
        float ang = acos(clamp(e.z, -1.0, 1.0));
        float2 dir = e.xy / max(length(e.xy), 1e-4);
        // радужка лежит глубже роговицы: параллакс по углу зрения
        float3 ve = eyeRotX(eyeRotY(rd, -look.x * 0.62), look.y * -0.50);
        float2 iuv = dir * (ang / irisR);
        iuv += ve.xy * 0.22 * smoothstep(1.0, 0.2, ang / irisR);
        float id = length(iuv);
        float dif = clamp(dot(n, L), 0.0, 1.0);
        float wrap = clamp(dot(n, L) * 0.5 + 0.5, 0.0, 1.0);
        float3 white = mix(float3(0.66, 0.58, 0.82), float3(1.0, 0.995, 1.0), smoothstep(0.05, 0.85, wrap));
        white += float3(0.10, 0.03, 0.08) * smoothstep(0.3, 1.0, dot(n, normalize(float3(0.7, -0.6, 0.3))));
        float3 ic = eyeIris(iuv, pupil, time);
        float shade = 0.62 + 0.48 * wrap;
        // каустика: свет, прошедший роговицу, собирается напротив источника
        ic *= shade * (1.0 + 0.55 * smoothstep(-0.2, 0.9, dot(iuv, normalize(float2(0.5, -0.75)))));
        float pw = 0.02 + px * 2.0;
        ic = mix(float3(0.045, 0.035, 0.085), ic, smoothstep(pupil - pw, pupil + pw, id));
        float isIris = smoothstep(irisR + 0.012 + px, irisR - 0.012 - px, ang);
        float3 col = mix(white, ic, isIris);
        col *= mix(1.0, 0.86, smoothstep(irisR + 0.10, irisR, ang) * (1.0 - isIris));
        // роговица чуть выпуклее: блик от окна
        float3 cn = normalize(n + eyeRotY(eyeRotX(float3(0.0, 0.0, 1.0), look.y * 0.50), look.x * 0.62) * -0.10 * isIris);
        float3 rf = reflect(rd, cn);
        float fr = 0.04 + 0.70 * pow(1.0 - clamp(dot(cn, -rd), 0.0, 1.0), 4.0);
        float3 env = eyeEnv(rf);
        col = mix(col, env, fr * 0.55) + max(env - 1.0, float3(0.0)) * mix(0.16, 0.34, isIris);
        // веки: сферические шторки, открытые уходят за яблоко
        float el = atan2(n.y, n.z);
        float up = mix(-0.10, 1.95, lid);
        float dn = mix(0.10, 1.95, lid);
        float edgeU = el - up;
        float edgeD = -el - dn;
        float lm = max(edgeU, edgeD);
        float lidM = smoothstep(-px * 1.5, px * 1.5, lm) * step(lid, 0.985);
        float bev = smoothstep(0.10, 0.0, lm);
        float3 ln = normalize(n + float3(0.0, (edgeU > edgeD ? -1.0 : 1.0) * bev * 0.55, bev * 0.12));
        float lw = clamp(dot(ln, L) * 0.5 + 0.5, 0.0, 1.0);
        float3 lc = mix(float3(0.62, 0.52, 0.84), float3(0.97, 0.93, 1.0), lw);
        lc += max(eyeEnv(reflect(rd, ln)) - 1.0, float3(0.0)) * 0.16;
        col *= mix(1.0, 0.72, smoothstep(-0.30, 0.0, lm) * (1.0 - lidM) * step(lid, 0.985));
        col = mix(col, lc, lidM);
        // тень кольца
        float sh = 1.0; float ts = 0.02;
        for (int i = 0; i < 14; i++) { float h = eyeRingD(p + L * ts, ax, RR, rr); sh = min(sh, 7.0 * h / ts); ts += max(h, 0.02); }
        col *= mix(float3(0.74, 0.68, 0.90), float3(1.0), mix(1.0, clamp(sh, 0.0, 1.0), smoothstep(0.0, 0.25, dif) * smoothstep(0.1, 0.4, ringIn)));
        // кромка светится
        col += float3(0.55, 0.45, 0.85) * 0.35 * pow(1.0 - clamp(dot(n, -rd), 0.0, 1.0), 3.5);
        ball = float4(col, cover);
    }
    // кольцо маршем
    float4 ring = float4(0.0);
    float tr = 0.0;
    if (rr > 0.001) {
        float t = 3.4; float best = 1e5; float bt = t;
        for (int i = 0; i < 80; i++) {
            float d = eyeRingD(ro + rd * t, ax, RR, rr);
            if (d < best) { best = d; bt = t; }
            if (d < px * 0.08 || t > 5.9) { break; }
            t += d * 0.92;
        }
        float rc = smoothstep(px * 1.3, px * 0.25, best);
        if (rc > 0.0) {
            float3 p = ro + rd * bt;
            float h = dot(p, ax);
            float3 c0 = normalize(p - ax * h) * RR;
            float3 n = normalize(p - c0);
            float w = clamp(dot(n, L) * 0.5 + 0.5, 0.0, 1.0);
            float3 rf = reflect(rd, n);
            float a = atan2(dot(c0, normalize(cross(ax, float3(0.0, 0.0, 1.0)))), c0.z);
            float3 irid = 0.5 + 0.5 * cos(float3(0.0, 1.7, 3.6) + a * 1.0 + dot(n, -rd) * 3.0 + time * 0.35);
            float3 base = mix(float3(0.40, 0.30, 0.74), float3(0.80, 0.74, 1.0), w);
            base = mix(base, base * (0.72 + 0.55 * irid), 0.55);
            float fr = 0.10 + 0.70 * pow(1.0 - clamp(dot(n, -rd), 0.0, 1.0), 3.0);
            float3 env = eyeEnv(rf);
            base = mix(base, env, fr * 0.6) + max(env - 1.0, float3(0.0)) * 0.40;
            ring = float4(base, rc);
            tr = bt;
        }
    }
    float4 back = ball; float4 front = ring;
    if (tr > tb) { back = ring; front = ball; }
    float al = front.a + back.a * (1.0 - front.a);
    float3 col = (front.rgb * front.a + back.rgb * back.a * (1.0 - front.a));
    // мягкая сжимающая кривая, чтобы блики не резались
    float3 un = col / max(al, 1e-4);
    un = mix(un, 1.0 - exp(-un * 1.6), smoothstep(0.75, 1.3, max(un.r, max(un.g, un.b))));
    return float4(clamp(un, 0.0, 1.0) * al, al);
}

[[ stitchable ]] half4 sguardoEye(float2 pos, half4 color, float2 size, float time, float2 look, float lid, float pupil, float ringIn, float scale) {
    float2 uv = (pos / size) * 2.0 - 1.0;
    uv.y = -uv.y;
    if (dot(uv, uv) > 1.0) { return half4(0.0); }
    return half4(eyeShade(uv, time, look, lid, pupil, ringIn, 2.0 / (size.x * scale)));
}
