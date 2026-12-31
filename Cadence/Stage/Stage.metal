// The poster: a pattern the song prints, a flat block for the type, covers as cards, letters cut to
// their lines. Everything is a hard edge or a clean gradient; nothing bends.

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float hash(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
static float edge(float d, float px) { return 1.0 - smoothstep(-px * 0.6, px * 0.6, d); }

// ---------- Patterns ----------
// `at` is where the song stands, in steps. The newest step is printed at the foot (or in the middle)
// and every beat moves the lot on by one. `val(step, band)` is how loud that band was on that step.

template <typename V>
static float3 pattern(float2 p, float2 area, float2 mid, int kind, float at, float flash, V val, float3 bg, float3 a, float3 b, float px) {
    float now = floor(at + 0.001);
    float ink = 0, tone = 0, newest = 0;
    float3 colour = bg;
    switch (kind) {
    case 0: {                                   // stripes that widen step by step, the same on both sides
        float cw = area.x / 15, c = floor(p.x / cw), x = at - (area.y - p.y) / 42;
        float r = floor(x), v = val(int(r), int(abs(c - 7) * 2.1));
        ink = edge((abs(fract(p.x / cw) - 0.5) - mix(0.05, 0.47, v)) * cw, px);
        tone = p.y / area.y; newest = r >= now - 1;
        break;
    }
    case 1: {                                   // rays
        float2 d = p - mid; float len = length(d), turn = atan2(d.x, d.y) / (2 * M_PI_F) + 0.5, n = 40;
        float x = at - (len - 90) / 62, r = floor(x), v = val(int(r), int(abs(fract((floor(turn * n) + 0.5) / n) - 0.5) * 31.9));
        ink = edge((abs(fract(turn * n) - 0.5) - mix(0.07, 0.46, v)) * 2 * M_PI_F * len / n, px);
        tone = 1 - fract(x); newest = r >= now - 1;
        break;
    }
    case 2: {                                   // discs
        float cw = area.x / 7, c = floor(p.x / cw), x = at - (area.y - p.y) / cw, r = floor(x);
        float2 q = float2(fract(p.x / cw) - 0.5, fract(x) - 0.5) * cw;
        ink = edge(length(q) - cw * 0.5 * mix(0.2, 1.0, val(int(r), int(c * 2.2))), px);
        tone = q.y / cw + 0.5; newest = r >= now - 1;
        break;
    }
    case 3: {                                   // slanting stripes, cut into columns that slip against each other
        float cw = area.x / 8, c = floor(p.x / cw), per = 44;
        float slip = mix(val(int(floor(at)), int(c * 2)), val(int(floor(at)) + 1, int(c * 2)), fract(at));
        float t = fract((p.y + p.x * 0.62 + slip * per * 2.6) / per);
        ink = edge((abs(t - 0.5) - 0.26) * per * 0.85, px);
        tone = clamp((t - 0.24) / 0.52, 0.0, 1.0); newest = c == 2 || c == 5;
        break;
    }
    case 4: {                                   // scales, each row lying on the one before
        float R = area.x / 10, x = at - (area.y - p.y) / (R * 0.62), r0 = floor(x);
        for (int i = 2; i >= -1; i--) {
            float r = r0 + i, yc = area.y - (at - r) * R * 0.62, odd = fmod(abs(r), 2.0) * R;
            float c = floor((p.x + odd) / (2 * R)), xc = (c + 0.5) * 2 * R - odd;
            float d = length(p - float2(xc, yc));
            if (d > R) continue;
            float v = val(int(r), int(clamp(c, 0.0, 5.0) * 3));
            tone = d / R;
            ink = edge(d - R + 2.5, px) * (1 - edge(abs(d - R * mix(0.25, 0.8, v)) - 1.6, px));
            newest = r >= now;
            break;
        }
        break;
    }
    case 5: {                                   // blinds: one long gradient, cut into columns at different heights
        float cw = area.x / 9, c = floor(p.x / cw); int k = int(c * 1.8);
        float slip = mix(val(int(floor(at)), k), val(int(floor(at)) + 1, k), fract(at));
        float t = fract(p.y / area.y * 1.15 + slip * 0.9 + c * 0.11) * 3;
        colour = t < 1 ? mix(bg, a, smoothstep(0.0, 1.0, t)) : t < 2 ? mix(a, b, smoothstep(1.0, 2.0, t)) : mix(b, bg, smoothstep(2.0, 3.0, t));
        break;
    }
    case 6: {                                   // chevrons
        float side = abs(p.x - area.x * 0.5), x = at - (area.y - p.y + side * 0.75) / 48, r = floor(x);
        float v = val(int(r), int(side / area.x * 2 * 7.9) * 2);
        ink = edge((abs(fract(x) - 0.5) - mix(0.08, 0.44, v)) * 38, px);
        tone = side / area.x * 2; newest = r >= now - 1;
        break;
    }
    default: {                                  // squares inside squares, running out from the cover
        float2 d = abs(p - mid); float m = max(d.x, d.y), x = at - (m - 110) / 46, r = floor(x);
        int k = d.x > d.y ? (p.x > mid.x ? 2 : 7) : (p.y > mid.y ? 10 : 14);
        ink = edge((fract(x) - mix(0.15, 0.9, val(int(r), k))) * 46, px);
        tone = fract(x); newest = r >= now - 1;
        break;
    }
    }
    float3 print = mix(a, b, clamp(tone, 0.0, 1.0)) * (1 + flash * newest);
    return kind == 5 ? colour * (1 + flash * 0.25) : mix(bg, print, ink);
}

static float grain(float2 p) { return 1 + (hash(floor(p)) - 0.5) * 0.13; }

// ---------- The page ----------

struct Page {
    float4 size;        // width, height, where the block begins, points per pixel
    float4 place;       // where the page has got to (x, y), the middle of the cover
    float4 song;        // which pattern, where the song stands, flash, how awake
    float4 live[4];
    float4 ground, first, second, block;
    float4 hidden;      // left, top, right, bottom of what the cover lies on
    float4 parts;       // where the pattern ends to the right, and where the strip along the foot begins
    float4 third;       // the strip
};
struct Flat { float4 at [[position]]; float2 p; };

vertex Flat pageV(uint v [[vertex_id]], constant Page &g [[buffer(0)]]) {
    float2 c = float2((v << 1) & 2, v & 2);
    return { float4(c * float2(2, -2) + float2(-1, 1), 0, 1), c * g.size.xy };
}

struct Steps {
    constant uchar *rows; constant float4 *live; float awake;
    float operator()(int r, int b) const {
        b = clamp(b, 0, 15);
        float v = float(rows[((r + 1) & 63) * 16 + b]) / 255.0;
        return v * (0.72 + 0.28 * live[b >> 2][b & 3]) * awake;
    }
};

fragment float4 pageF(Flat in [[stage_in]], constant Page &g [[buffer(0)]], constant uchar *rows [[buffer(1)]]) {
    float2 p = in.p - g.place.xy;
    float px = g.size.w;
    float3 colour;
    if (all(in.p > g.hidden.xy) && all(in.p < g.hidden.zw)) return float4(0, 0, 0, 1);         // the cover is printed over this
    if (p.y >= g.parts.y) colour = g.third.rgb;
    else if (p.y < g.size.z && p.x < g.parts.x) {
        Steps val = { rows, g.live, g.song.w };
        colour = pattern(p, float2(g.parts.x, g.size.z), g.place.zw, int(g.song.x), g.song.y, g.song.z, val, g.ground.rgb, g.first.rgb, g.second.rgb, px) * grain(in.p / px * 0.6);
    } else colour = g.block.rgb;
    return float4(colour, 1);
}

// ---------- Cards: the covers ----------

struct Card { float4 box; float4 screen; float4 ink, paper; };          // box: x, y, side, how much of it is colour; screen: width, height, points per pixel; paper.a: how much it is there
struct CardV { float4 at [[position]]; float2 uv; };

vertex CardV cardV(uint v [[vertex_id]], constant Card &c [[buffer(0)]]) {
    float2 k = float2(v & 1, v >> 1), p = c.box.xy + k * c.box.z;
    return { float4(p.x / c.screen.x * 2 - 1, 1 - p.y / c.screen.y * 2, 0, 1), k };
}

// sRGB's red, green and blue as this display's wider ones.
static float3 wide(float3 c) { return float3(dot(c, float3(0.8225, 0.1774, 0.0)), dot(c, float3(0.0332, 0.9669, 0.0)), dot(c, float3(0.0171, 0.0724, 0.9108))); }

fragment float4 cardF(CardV in [[stage_in]], constant Card &c [[buffer(0)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) {
    float there = c.paper.a;
    if (in.uv.y < c.box.w) return float4(wide(t.sample(s, in.uv).rgb) * there, there);
    // Stopped: the same picture as a newspaper would print it, dots of one ink on one paper.
    float cell = 6.4, k = 0.70710678;
    float2 p = in.uv * c.box.z, q = float2(p.x + p.y, p.y - p.x) * k / cell, middle = floor(q) + 0.5;
    float2 back = float2(middle.x - middle.y, middle.x + middle.y) * k * cell / c.box.z;
    float grey = sqrt(dot(t.sample(s, back, level(2.5)).rgb, float3(0.2126, 0.7152, 0.0722)));
    float d = length(q - middle) - 0.74 * sqrt(clamp(1.06 - grey * 1.1, 0.0, 1.0));
    return float4(mix(c.paper.rgb, c.ink.rgb, edge(d * cell, c.screen.z)) * there, there);
}

// ---------- Letters ----------

struct Type {
    float4 box;                 // x, y, width, height of the whole setting
    float4 screen;              // width, height, points per pixel, the gap between lines
    float4 colour;
    float4 cut[5];              // the cuts between the lines: height at the left, height at the right
};
struct Letter { float4 uv; float4 place; };              // place: left, right (0...1 of the box), line, is there another line under it
struct TypeV { float4 at [[position]]; float2 p; float4 uv [[flat]]; float4 place [[flat]]; };

vertex TypeV typeV(uint v [[vertex_id]], uint i [[instance_id]], constant Type &t [[buffer(0)]], constant Letter *l [[buffer(1)]]) {
    Letter k = l[i]; int n = int(k.place.z);
    float2 c = float2(v & 1, v >> 1);
    float top = min(t.cut[n].x, t.cut[n].y), bottom = max(t.cut[n + 1].x, t.cut[n + 1].y);
    float2 p = float2(mix(k.place.x, k.place.y, c.x) * t.box.z + (c.x * 2 - 1), mix(top, bottom, c.y) * t.box.w + (c.y * 2 - 1));
    float2 at = t.box.xy + p;
    return { float4(at.x / t.screen.x * 2 - 1, 1 - at.y / t.screen.y * 2, 0, 1), p, k.uv, k.place };
}

fragment float4 typeF(TypeV in [[stage_in]], constant Type &t [[buffer(0)]], texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]]) {
    int n = int(in.place.z);
    float u = clamp(in.p.x / t.box.z, 0.0, 1.0), px = t.screen.z;
    float top = mix(t.cut[n].x, t.cut[n].y, u) * t.box.w + (n > 0 ? t.screen.w * 0.5 : 0.0);
    float bottom = mix(t.cut[n + 1].x, t.cut[n + 1].y, u) * t.box.w - (in.place.w > 0.5 ? t.screen.w * 0.5 : 0.0);
    float v = (in.p.y - top) / max(1.0, bottom - top), x = (in.p.x / t.box.z - in.place.x) / (in.place.y - in.place.x);
    float a = tex.sample(s, mix(in.uv.xy, in.uv.zw, float2(x, clamp(v, 0.002, 0.998)))).r;
    a *= edge(top - in.p.y, px) * edge(in.p.y - bottom, px);
    return float4(t.colour.rgb * a, a);
}

// ---------- The badge ----------

struct Shape { float4 box; float4 screen; float4 kind; float4 colour; };      // kind: petals, how deep the dents between them, turn
struct ShapeV { float4 at [[position]]; float2 p; };

vertex ShapeV shapeV(uint v [[vertex_id]], constant Shape &f [[buffer(0)]]) {
    float2 k = float2(v & 1, v >> 1), p = f.box.xy + k * f.box.zw;
    return { float4(p.x / f.screen.x * 2 - 1, 1 - p.y / f.screen.y * 2, 0, 1), (k - 0.5) * f.box.zw };
}

fragment float4 shapeF(ShapeV in [[stage_in]], constant Shape &f [[buffer(0)]]) {
    // A flower: broad round petals, and between them valleys that are narrower but just as soft.
    float R = f.box.z * 0.5 - 1, c = cos((atan2(in.p.y, in.p.x) + f.kind.z) * f.kind.x * 0.5), soft = 0.07;
    float petal = (sqrt(c * c + soft) - sqrt(soft)) / (sqrt(1 + soft) - sqrt(soft));
    float d = length(in.p) - R * (1 - f.kind.y + f.kind.y * petal);
    float k = saturate(0.5 - d / max(1e-4, length(float2(dfdx(d), dfdy(d)))));
    return float4(f.colour.rgb * k, k);
}

// ---------- The same patterns, standing still, for the lists ----------

struct Still {
    float seed;
    float operator()(int r, int b) const { return 0.12 + 0.88 * hash(float2(float(r) * 0.137 + seed * 0.0173, float(b) * 0.291 + 0.7)); }
};

/// A slice of the strip that runs down beside an album's songs: a narrow window on the middle of a pattern as large as the player's.
/// `from` is where the slice begins in the whole of it, `at` the step the pattern has got to.
[[stitchable]] half4 spinePattern(float2 p, half4 c, float2 size, float from, float kind, float seed, float at, half4 bg, half4 a, half4 b) {
    Still val = { seed };
    float2 area = float2(402, size.y);
    p += float2((area.x - size.x) * 0.5, from);
    float3 colour = pattern(p, area, area * 0.5, int(kind), at, 0.0, val, float3(bg.rgb), float3(a.rgb), float3(b.rgb), 0.34) * grain(p * 1.8);
    return half4(half3(colour), 1) * c.a;
}

[[stitchable]] half4 posterPattern(float2 p, half4 c, float2 size, float kind, float seed, half4 bg, half4 a, half4 b) {
    Still val = { seed };
    float3 colour = pattern(p, size, size * 0.5, int(kind), 20.0, 0.0, val, float3(bg.rgb), float3(a.rgb), float3(b.rgb), 0.34) * grain(p * 1.8);
    return half4(half3(colour), 1) * c.a;
}

// ---------- Crescendo's curve ----------

static float3 lab(float3 c) {
    c = pow(max(c, 0.0), 2.2);
    float3 l = pow(float3(dot(c, float3(0.4122, 0.5363, 0.0515)), dot(c, float3(0.2119, 0.6807, 0.1074)), dot(c, float3(0.0883, 0.2817, 0.6300))), 1 / 3.0);
    return float3(dot(l, float3(0.2105, 0.7936, -0.0041)), dot(l, float3(1.9780, -2.4286, 0.4506)), dot(l, float3(0.0259, 0.7828, -0.8087)));
}
static float3 unlab(float3 c) {
    float3 l = float3(c.x + 0.3963 * c.y + 0.2158 * c.z, c.x - 0.1056 * c.y - 0.0639 * c.z, c.x - 0.0895 * c.y - 1.2915 * c.z);
    l = l * l * l;
    return pow(max(float3(dot(l, float3(4.0767, -3.3077, 0.2310)), dot(l, float3(-1.2684, 2.6098, -0.3413)), dot(l, float3(-0.0042, -0.7034, 1.7076))), 0.0), 1 / 2.2);
}

/// The ground the curve is made of. Its colour runs down from the edge, whatever way that goes: the loud ink where the sound is raised,
/// the cover's own where it is left alone, and the deep one at the foot. With the grain of the player's prints.
[[stitchable]] half4 hill(float2 p, half4 c, float2 size, float zero, float top, half4 base, half4 deep, half4 hot, float live, device const float *edge, int n) {
    if (c.a <= 0) return half4(0);
    float at = clamp(p.x / size.x, 0.0, 1.0) * (n - 1); int i = min(int(at), n - 2);
    float e = mix(edge[i], edge[i + 1], at - i), under = clamp((p.y - e) / max(1.0, size.y - e), 0.0, 1.0);
    float raised = smoothstep(0.0, 0.75, (zero - e) / max(1.0, zero - top));
    float3 b = lab(float3(base.rgb)), d = lab(float3(deep.rgb)), h = lab(float3(hot.rgb));
    float3 col = mix(mix(b, h, raised), b, smoothstep(0.0, 0.5, under));
    col = mix(col, d, smoothstep(0.25, 1.0, under));
    float3 rgb = unlab(col) * grain(p * 1.8);
    return half4(half3(rgb) * half(live), half(live)) * c.a;
}
