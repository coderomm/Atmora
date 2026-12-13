// runtime with makeLibrary(source:), does).
let shaderSource = #"""
#include <metal_stdlib>
using namespace metal;

// One textured quad per particle, drawn with instancing.
// Must match `SnowInstance` in SnowRenderer.swift (24 bytes).
struct SnowInstance {
    float2 position;   // centre, points, origin top-left, y down (simulation coordinates)
    float  size;       // quad width and height, points
    float  alpha;      // 0…1
    float2 streak;     // blizzard: stretched this far along this direction (zero: round)
};

struct SnowUniforms {
    float2 viewSize;   // points
};

struct SnowVertexOut {
    float4 position [[position]];
    float2 uv;
    float  alpha;
    float  taper;      // 1: a blizzard streak (bright head, fading tail); 0: round
};

vertex SnowVertexOut snowVertex(uint vid [[vertex_id]],
                                uint iid [[instance_id]],
                                const device SnowInstance *instances [[buffer(0)]],
                                constant SnowUniforms &u [[buffer(1)]]) {
    SnowInstance inst = instances[iid];
    float2 corner = float2(float(vid & 1), float(vid >> 1));        // triangle strip: 4 corners
    float2 p = inst.position + (corner - 0.5) * inst.size;
    float len = length(inst.streak);
    float taper = 0.0;
    if (len > 0.5) {
        taper = 1.0;
        // A streak: the round sprite stretched along the flake's path (blizzard).
        float2 along = inst.streak / len, across = float2(-along.y, along.x);
        p = inst.position + along * (corner.x - 0.5) * (inst.size + len) + across * (corner.y - 0.5) * inst.size * 0.7;
    }
    SnowVertexOut out;
    // Simulation (top-left, y down) to clip space (centre, y up).
    out.position = float4(p.x / u.viewSize.x * 2.0 - 1.0, 1.0 - p.y / u.viewSize.y * 2.0, 0.0, 1.0);
    out.uv = corner;
    out.alpha = inst.alpha;
    out.taper = taper;
    return out;
}

// Textures are premultiplied, and so is the output (the overlay layer is transparent).
fragment float4 snowFragment(SnowVertexOut in [[stage_in]],
                             texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
    // A streak is motion blur: brightest at the flake (its leading end, uv.x = 1), fading
    // along the tail behind it.
    float tail = mix(1.0, mix(0.1, 1.0, smoothstep(0.0, 0.85, in.uv.x)), in.taper);
    return tex.sample(s, in.uv) * in.alpha * tail;
}

// Snow piles: one triangle strip mesh per frame (body, shadow and highlight strips joined
// by degenerate triangles). Colours are computed on the CPU, premultiplied.
// Must match `PileVertex` in SnowRenderer.swift (32 bytes).
struct PileVertex {
    float4 color;
    float2 position;   // simulation coordinates (top-left, y down), points
};

struct PileVertexOut {
    float4 position [[position]];
    float4 color;
};

vertex PileVertexOut pileVertex(uint vid [[vertex_id]],
                                const device PileVertex *vertices [[buffer(0)]],
                                constant SnowUniforms &u [[buffer(1)]]) {
    PileVertex v = vertices[vid];
    PileVertexOut out;
    out.position = float4(v.position.x / u.viewSize.x * 2.0 - 1.0, 1.0 - v.position.y / u.viewSize.y * 2.0, 0.0, 1.0);
    out.color = v.color;
    return out;
}

fragment float4 pileFragment(PileVertexOut in [[stage_in]]) {
    return in.color;
}

// Snowballs (S4): a shaded sphere whose speckle texture turns with the ball, and a soft
// contact shadow. Must match `BallInstance` in SnowRenderer.swift (32 bytes).
struct BallInstance {
    float2 center;     // simulation coordinates
    float2 halfSize;   // ball: (r, r); shadow: a flat ellipse
    float  spin;       // radians
    float  kind;       // 0 ball, 1 shadow
    float  alpha;
    float  pad;
};

struct BallVertexOut {
    float4 position [[position]];
    float2 uv;
    float2 spinUV;
    float  kind;
    float  alpha;
};

vertex BallVertexOut ballVertex(uint vid [[vertex_id]],
                                uint iid [[instance_id]],
                                const device BallInstance *balls [[buffer(0)]],
                                constant SnowUniforms &u [[buffer(1)]]) {
    BallInstance b = balls[iid];
    float2 corner = float2(float(vid & 1), float(vid >> 1));
    float2 p = b.center + (corner * 2.0 - 1.0) * b.halfSize;
    BallVertexOut out;
    out.position = float4(p.x / u.viewSize.x * 2.0 - 1.0, 1.0 - p.y / u.viewSize.y * 2.0, 0.0, 1.0);
    out.uv = corner;
    float2 c = corner - 0.5;
    float cs = cos(b.spin), sn = sin(b.spin);
    // The snow texture keeps the same grain size on every ball: a big ball shows more of
    // it, not stretched blotches (one texture tile per ~22 pt).
    float tiles = max(0.6, b.halfSize.x / 11.0);
    out.spinUV = float2(c.x * cs - c.y * sn, c.x * sn + c.y * cs) * tiles + 0.5;
    out.kind = b.kind;
    out.alpha = b.alpha;
    return out;
}

fragment float4 ballFragment(BallVertexOut in [[stage_in]],
                             texture2d<float> shade [[texture(0)]],
                             texture2d<float> speckle [[texture(1)]]) {
    if (in.kind > 0.5) {
        // Contact shadow: a soft, faint, cool ellipse.
        float2 d = in.uv * 2.0 - 1.0;
        float a = saturate(1.0 - dot(d, d));
        a = a * a * 0.3 * in.alpha;
        return float4(0.08, 0.12, 0.2, 1.0) * a;
    }
    constexpr sampler clampS(filter::linear, address::clamp_to_edge);
    constexpr sampler wrapS(filter::linear, address::repeat);
    float4 c = shade.sample(clampS, in.uv);                 // premultiplied, soft edge
    // Packed-snow texture that turns with the ball: red = fine grain, green = soft lumps.
    float4 t = speckle.sample(wrapS, in.spinUV);
    float shadeHere = c.a > 0.0 ? dot(c.rgb, float3(0.333)) / c.a : 1.0;   // brighter on the lit side
    c.rgb *= 1.0 - 0.10 * t.r - 0.07 * t.g;                              // grain and lumps darken a little…
    c.rgb += c.a * 0.05 * t.g * shadeHere;                               // …and lumps catch light
    return c * in.alpha;
}

// Fireworks (Step 14). Light: additive glow sprites (a white centre in a coloured halo,
// like the prototype's glow sprite) and trail segments. Smoke: soft grey puffs, "over".
// Shapes are computed here, so no textures are needed.
// Must match `GlowInstance` in SnowRenderer.swift (32 bytes).
struct GlowInstance {
    float2 center;
    float  size;       // diameter, points
    float  white;      // 1: white centre (glow), 0: plain soft disc (smoke)
    float4 color;      // premultiplied: rgb × alpha, alpha
};

struct GlowVertexOut {
    float4 position [[position]];
    float2 uv;
    float4 color;
    float  white;
};

vertex GlowVertexOut glowVertex(uint vid [[vertex_id]],
                                uint iid [[instance_id]],
                                const device GlowInstance *glows [[buffer(0)]],
                                constant SnowUniforms &u [[buffer(1)]]) {
    GlowInstance g = glows[iid];
    float2 corner = float2(float(vid & 1), float(vid >> 1));
    float2 p = g.center + (corner - 0.5) * g.size;
    GlowVertexOut out;
    out.position = float4(p.x / u.viewSize.x * 2.0 - 1.0, 1.0 - p.y / u.viewSize.y * 2.0, 0.0, 1.0);
    out.uv = corner * 2.0 - 1.0;
    out.color = g.color;
    out.white = g.white;
    return out;
}

// Prototype glow: white at the centre, colour 0.95 at 10%, 0.32 at 32%, nothing at the edge.
fragment float4 glowFragment(GlowVertexOut in [[stage_in]]) {
    float d = length(in.uv);
    if (d >= 1.0) discard_fragment();
    float halo = d < 0.1 ? mix(1.0, 0.95, d / 0.1)
               : d < 0.32 ? mix(0.95, 0.32, (d - 0.1) / 0.22)
               : mix(0.32, 0.0, (d - 0.32) / 0.68);
    float whiteness = in.white * saturate(1.0 - d / 0.1);
    float3 rgb = mix(in.color.rgb, float3(in.color.a), whiteness) * halo;
    // Light adds up (additive blending); alpha is at least the brightest channel, so the
    // colour stays valid premultiplied and the system compositor shows it as it is (an
    // alpha below the colour gets clipped into hard white discs).
    return float4(rgb, max(rgb.r, max(rgb.g, rgb.b)));
}

// Smoke: 0.9 at the centre, 0.42 halfway, nothing at the edge (prototype S_SMOKE).
fragment float4 smokeFragment(GlowVertexOut in [[stage_in]]) {
    float d = length(in.uv);
    if (d >= 1.0) discard_fragment();
    float a = d < 0.5 ? mix(0.9, 0.42, d / 0.5) : mix(0.42, 0.0, (d - 0.5) / 0.5);
    return in.color * a;
}

// One trail segment: a quad from p0 to p1, soft across its width.
// Must match `TrailInstance` in SnowRenderer.swift (48 bytes).
struct TrailInstance {
    float2 p0;
    float2 p1;
    float4 color;      // premultiplied
    float  width;
    float  pad0;
    float  pad1;
    float  pad2;
};

struct TrailVertexOut {
    float4 position [[position]];
    float  across;     // −1…1
    float4 color;
};

vertex TrailVertexOut trailVertex(uint vid [[vertex_id]],
                                  uint iid [[instance_id]],
                                  const device TrailInstance *trails [[buffer(0)]],
                                  constant SnowUniforms &u [[buffer(1)]]) {
    TrailInstance t = trails[iid];
    float2 dir = t.p1 - t.p0;
    float len = length(dir);
    dir = len > 0.001 ? dir / len : float2(1.0, 0.0);
    float2 normal = float2(-dir.y, dir.x);
    float along = float(vid & 1), side = float(vid >> 1) * 2.0 - 1.0;
    float w = t.width + 1.0;                                    // a pixel of soft edge
    float2 p = mix(t.p0 - dir * 0.5, t.p1 + dir * 0.5, along) + normal * side * w * 0.5;
    TrailVertexOut out;
    out.position = float4(p.x / u.viewSize.x * 2.0 - 1.0, 1.0 - p.y / u.viewSize.y * 2.0, 0.0, 1.0);
    out.across = side;
    out.color = t.color;
    return out;
}

// A fairy-light bulb's glass (Step 15): a small drop, pointing down, solid ("over") so it
// shows on light title bars too, shaded with a highlight. Colour is premultiplied.
fragment float4 bulbFragment(GlowVertexOut in [[stage_in]]) {
    float2 p = in.uv;                                           // −1…1, y down
    float2 q = float2(p.x / (0.62 - 0.12 * p.y), (p.y - 0.05) / 0.92);
    float d = length(q);
    float a = saturate((1.0 - d) * 6.0);                       // soft one-pixel edge
    if (a <= 0.0) discard_fragment();
    float shade = 0.72 + 0.28 * (1.0 - d);
    float spot = saturate(1.0 - length(p - float2(-0.22, -0.32)) / 0.32) * 0.55;
    float3 rgb = in.color.rgb * shade + spot;
    return float4(min(rgb, float3(1.0)) * a, a);
}

// Leaves and petals (Steps 17 and 18, made real): each is a picture (the owner's painted
// leaves, or ones painted in code) on a small curved sheet in 3D. Its pose (FoliagePose)
// places its axes on the screen; the sheet is cupped across and curled along, so its edges
// lift and the light falls unevenly across it. Each pixel is lit from above: the face is a
// little waxy and catches a highlight, the back is paler and duller, and with the light
// behind it, light glows through (more through a thin petal). Far and close ones sample a
// smaller copy of the picture, so they look out of focus. A shadow mode draws the soft
// shadow under a resting one.
// Must match `FoliageInstance` in FoliageDrawing.swift (96 bytes).
struct FoliageInstance {
    float2 center;
    float2 axisX;      // points per unit across (to the leaf's right)
    float2 axisY;      // points per unit along (towards the tip)
    float2 axisN;      // points per unit out of its face (the curl)
    float4 cell;       // where its picture is: u, v, width, height
    float4 light;      // xyz: the light in the leaf's own axes; w: alpha
    float4 view;       // xyz: the viewer in the leaf's own axes; w: blur 0 … 1
    float4 look;       // x cup, y curl, z tone 0 … 1, w flags: 1 petal, 2 shadow, 4 mirrored
};

struct FoliageVertexOut {
    float4 position [[position]];
    float2 local;      // −1 … 1 across and along
    float2 uv;
    float4 light;
    float4 view;
    float4 look;
};

constant int foliageGrid = 4;   // 4 × 4 quads: enough to curve it smoothly

vertex FoliageVertexOut foliageVertex(uint vid [[vertex_id]],
                                      uint iid [[instance_id]],
                                      const device FoliageInstance *items [[buffer(0)]],
                                      constant SnowUniforms &u [[buffer(1)]]) {
    FoliageInstance f = items[iid];
    const uint2 corners[6] = { uint2(0, 0), uint2(1, 0), uint2(0, 1), uint2(1, 0), uint2(1, 1), uint2(0, 1) };
    uint quad = vid / 6;
    uint2 c = corners[vid % 6] + uint2(quad % foliageGrid, quad / foliageGrid);
    float2 q = float2(c) / float(foliageGrid) * 2.0 - 1.0;
    // Cupped across and curled along, about its middle (edges lift towards its face).
    float z = f.look.x * (q.x * q.x - 1.0 / 3.0) + f.look.y * (q.y * q.y - 1.0 / 3.0);
    float2 p = f.center + f.axisX * q.x + f.axisY * q.y + f.axisN * z;
    FoliageVertexOut out;
    out.position = float4(p.x / u.viewSize.x * 2.0 - 1.0, 1.0 - p.y / u.viewSize.y * 2.0, 0.0, 1.0);
    out.local = q;
    uint flags = uint(f.look.w + 0.5);
    float s = (q.x + 1.0) * 0.5;
    if (flags & 4u) s = 1.0 - s;
    out.uv = f.cell.xy + float2(s, (1.0 - q.y) * 0.5) * f.cell.zw;     // tip at the top of the picture
    out.light = f.light;
    out.view = f.view;
    out.look = f.look;
    return out;
}

fragment float4 foliageFragment(FoliageVertexOut in [[stage_in]],
                                texture2d<float> tex [[texture(0)]]) {
    constexpr sampler smp(filter::linear, mip_filter::linear, address::clamp_to_edge, lod_clamp(0.0, 3.0));
    uint flags = uint(in.look.w + 0.5);
    bool petal = (flags & 1u) != 0, shadow = (flags & 2u) != 0;
    float blur = in.view.w;
    float4 c = tex.sample(smp, in.uv, bias(shadow ? 2.5 : blur * 2.5));
    if (c.a < 0.004) discard_fragment();
    if (shadow) {
        float sa = c.a * in.light.w * 0.2;
        return float4(float3(0.18, 0.10, 0.06) * sa, sa);
    }
    // The curved sheet's normal here, in the leaf's own axes; the side we see.
    float3 n = normalize(float3(-2.0 * in.look.x * in.local.x, -2.0 * in.look.y * in.local.y, 1.0));
    float3 view = normalize(in.view.xyz);
    bool back = dot(n, view) < 0.0;
    if (back) n = -n;
    float3 base = c.rgb / c.a;
    if (back) {
        // The back: paler and duller (a petal's is just a little paler).
        float lum = dot(base, float3(0.3, 0.55, 0.15));
        base = petal ? mix(base, float3(1.0), 0.15) : mix(base, lum * float3(1.06, 1.0, 0.82) + 0.07, 0.38);
    }
    float3 light = normalize(in.light.xyz);
    float d = dot(n, light);
    // A thin petal is never dark: light reaches it from all round and through it.
    float3 rgb = base * (petal ? 0.9 + 0.2 * max(d, 0.0) : 0.66 + 0.44 * max(d, 0.0));
    // Light from behind glows through: warmer and richer in a leaf, soft pink in a petal.
    float through = max(-d, 0.0);
    rgb += (petal ? base * 0.3 : base * base * 0.9) * through;
    // A waxy highlight on a leaf's face; a soft sheen on a petal.
    float3 h = normalize(light + view);
    float sheen = pow(saturate(dot(n, h)), petal ? 10.0 : 28.0) * (petal ? 0.06 : (back ? 0.03 : 0.14));
    rgb = rgb * (0.92 + 0.16 * in.look.z) + sheen;
    float alpha = c.a * in.light.w;
    return float4(min(rgb, float3(1.0)) * alpha, alpha);
}

// Fireflies (Step 19): a pale centre, a yellow-green core and a soft halo (prototype S_FLY),
// drawn "over" with alpha equal to the brightness, so a firefly adds light on a dark desktop
// and still shows as a green-gold glow on a light window. `white` = 1: close and out of
// focus, a soft even disc. Colour alpha carries the brightness.
fragment float4 fireflyFragment(GlowVertexOut in [[stage_in]]) {
    float d = length(in.uv);
    if (d >= 1.0) discard_fragment();
    float a;
    if (in.white > 0.5) {
        a = (1.0 - smoothstep(0.45, 1.0, d)) * 0.7;
    } else {
        a = d < 0.1 ? mix(1.0, 0.92, d / 0.1)
          : d < 0.38 ? mix(0.92, 0.26, (d - 0.1) / 0.28)
          : mix(0.26, 0.0, (d - 0.38) / 0.62);
    }
    float3 c = d < 0.1 ? mix(float3(0.98, 1.0, 0.84), float3(0.87, 1.0, 0.47), d / 0.1)
                       : mix(float3(0.87, 1.0, 0.47), float3(0.67, 1.0, 0.24), saturate((d - 0.1) / 0.5));
    float k = saturate(in.color.a * a);
    return float4(c * k, k);
}

// Lightning's screen flash (Step 16): one quad covering the display, a flat tint.
fragment float4 flashFragment(GlowVertexOut in [[stage_in]]) {
    return in.color;
}

// Fairy-light wire and sockets (Step 15): dark, drawn "over", soft across their width.
fragment float4 wireFragment(TrailVertexOut in [[stage_in]]) {
    float a = saturate(1.0 - in.across * in.across * in.across * in.across);
    return in.color * a;
}

fragment float4 trailFragment(TrailVertexOut in [[stage_in]]) {
    float a = saturate(1.0 - in.across * in.across);
    float3 rgb = in.color.rgb * a;
    return float4(rgb, max(rgb.r, max(rgb.g, rgb.b)));
}

// Aurora (Step 22): one full-screen triangle in the aurora window behind the app windows,
// drawn at half resolution. Three rayed curtains (effects spec "Aurora"); the maths
// matches `Aurora.lowerEdge` and `Aurora.rays` in the Engine, and the curtains come from
// `Aurora.curtains` through the uniforms. Must match `AuroraUniforms` in
// AuroraWindow.swift (128 bytes).
struct AuroraUniforms {
    float2 viewSize;      // points
    float  designScale;   // points per design unit (height ÷ 956)
    float  time;
    float  rayClock;
    float  strength;      // fade × brightness × surge boost
    float  sky;           // night sky: 0 off … 1 fully faded in
    float  topInset;      // menu bar height (points): nothing drawn behind it
    float4 shape[3];      // y0, amplitude, frequency, speed
    float4 look[3];       // height, brightness, seed, unused
};

struct AuroraVertexOut {
    float4 position [[position]];
    float2 uv;            // 0…1, y down
};

vertex AuroraVertexOut auroraVertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));   // (0,0) (2,0) (0,2)
    AuroraVertexOut out;
    out.position = float4(p.x * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0);
    out.uv = p;
    return out;
}

static float auroraHash(float n) { return fract(sin(n * 127.1) * 43758.5453); }

// Blizzard fog (X-j): soft white mist in rolling waves, blowing with the wind, in the
// aurora window behind the app windows (so never over what the user reads), half
// resolution. Thicker in the wind's bursts and a little towards the bottom; "medium":
// the wallpaper always shows through. Must match `FogUniforms` in AuroraWindow.swift.
struct FogUniforms {
    float2 viewSize;
    float  time;
    float  drift;      // points blown along
    float  level;      // 0…1 fade
    float  surge;      // 0…1 burst
    float  topInset;
    float  unused;
};

static float fogHash(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

static float fogNoise(float2 p) {
    float2 i = floor(p), f = p - i, u = f * f * (3.0 - 2.0 * f);
    return mix(mix(fogHash(i), fogHash(i + float2(1, 0)), u.x),
               mix(fogHash(i + float2(0, 1)), fogHash(i + float2(1, 1)), u.x), u.y);
}

fragment float4 fogFragment(AuroraVertexOut in [[stage_in]], constant FogUniforms &u [[buffer(0)]]) {
    float2 p = in.uv * u.viewSize;                         // points, y down
    if (p.y < u.topInset) return float4(0.0);
    // Two layers of billows drifting at different speeds, so it rolls rather than slides.
    float2 q = float2((p.x - u.drift) * 0.0026, p.y * 0.0055 + u.time * 0.015);
    float n = 0.55 * fogNoise(q) + 0.28 * fogNoise(q * 2.1 + 5.2) + 0.17 * fogNoise(q * 4.3 - 1.7);
    float2 r = float2((p.x - u.drift * 1.6) * 0.0011, p.y * 0.0021 - u.time * 0.01);
    float waves = fogNoise(r);
    float billow = smoothstep(0.25, 0.85, 0.6 * n + 0.4 * waves);
    float low = 0.75 + 0.35 * (p.y / u.viewSize.y);       // a little thicker lower down
    float a = u.level * (0.16 + 0.40 * billow) * (0.7 + 0.45 * u.surge) * low;
    // In the hardest bursts a whiteout veil sweeps across, fast, with the wind.
    float veil = fogNoise(float2((p.x - u.drift * 2.4) * 0.0009, p.y * 0.0012 + u.time * 0.05));
    a += u.level * smoothstep(0.7, 1.0, u.surge) * 0.22 * smoothstep(0.45, 0.85, veil);
    a = min(a, 0.6);
    float3 colour = float3(0.93, 0.95, 0.99);
    return float4(colour * a, a);
}

static float auroraNoise(float x) {
    float i = floor(x), f = x - i, u = f * f * (3.0 - 2.0 * f);
    return mix(auroraHash(i), auroraHash(i + 1.0), u);
}

// The curtain's colour from its top (t = 0) to its lower edge (t = 1): faint red-pink
// top, fading green, bright green edge, a thin purple fringe under it (prototype S_AUR).
static float4 auroraColour(float t) {
    const float  at[7] = { 0.0, 0.2, 0.45, 0.78, 0.93, 0.97, 1.0 };
    const float3 rgb[7] = { float3(200, 60, 140), float3(215, 70, 140), float3(110, 235, 150), float3(90, 255, 160),
                            float3(160, 255, 195), float3(200, 110, 255), float3(170, 80, 255) };
    const float  a[7] = { 0.0, 0.15, 0.2, 0.6, 1.0, 0.7, 0.0 };
    if (t <= 0.0 || t >= 1.0) return float4(0.0);
    for (int k = 1; k < 7; k++) {
        if (t <= at[k]) {
            float u = (t - at[k - 1]) / (at[k] - at[k - 1]);
            return float4(mix(rgb[k - 1], rgb[k], u) / 255.0, mix(a[k - 1], a[k], u));
        }
    }
    return float4(0.0);
}

fragment float4 auroraFragment(AuroraVertexOut in [[stage_in]], constant AuroraUniforms &u [[buffer(0)]]) {
    float2 pt = in.uv * u.viewSize;                       // points
    float x = pt.x / u.designScale, y = pt.y / u.designScale;
    float width = u.viewSize.x / u.designScale;
    float T = u.time, R = u.rayClock;
    float edge = clamp(min(x + 60.0, width + 60.0 - x) / 220.0, 0.0, 1.0);
    float3 light = float3(0.0);
    for (int k = 0; k < 3; k++) {
        float y0 = u.shape[k].x, A = u.shape[k].y, f = u.shape[k].z, s = u.shape[k].w;
        float h0 = u.look[k].x, br = u.look[k].y, seed = u.look[k].z;
        float base = y0 + A * sin(x * f + T * s + seed) + A * 0.4 * sin(x * f * 2.7 - T * s * 1.6 + seed * 2.0);
        if (y > base + 4.0) continue;                     // below this curtain
        float rays = auroraNoise(x * 0.045 + R * 0.12 + seed * 10.0);
        float fine = auroraNoise(x * 0.25 + R * 0.3 + seed * 20.0 + 77.0);
        float I = br * (0.18 + 0.82 * rays * rays) * (0.72 + 0.28 * fine) * edge * (0.85 + 0.15 * sin(T * 0.5 + seed));
        float h = h0 * (0.7 + 0.5 * auroraNoise(x * 0.02 + T * 0.1 + seed));
        float4 col = auroraColour(1.0 - (base - y) / h);
        light += col.rgb * col.a * I;
        // A wider, softer haze around the rays.
        float4 haze = auroraColour(1.0 - (base - y) / (h * 1.1));
        light += haze.rgb * haze.a * I * 0.22;
    }
    light = min(light * u.strength, float3(1.0));
    float la = max(light.r, max(light.g, light.b));

    // Night sky: a deep blue wash over the top of the wallpaper, with a few stars.
    float skyA = 0.0;
    float3 sky = float3(0.0);
    if (u.sky > 0.0) {
        float yN = pt.y / u.viewSize.y;
        skyA = u.sky * 0.62 * (1.0 - smoothstep(0.0, 0.7, yN));
        sky = float3(0.012, 0.03, 0.07) * skyA;
        float2 cell = floor(pt / 4.0);
        float hsh = fract(sin(dot(cell, float2(12.9898, 78.233))) * 43758.5453);
        if (hsh > 0.988) {
            float2 centre = (cell + 0.5) * 4.0;
            float d = length(pt - centre);
            float twinkle = 0.65 + 0.35 * sin(T * 2.6 + hsh * 900.0);
            float star = (1.0 - smoothstep(0.3, 1.1, d)) * (hsh - 0.988) / 0.012 * twinkle * skyA / 0.62 * 0.9;
            sky += float3(star);
        }
    }
    float3 rgb = light + sky * (1.0 - la);
    float alpha = la + skyA * (1.0 - la);
    // Nothing behind the menu bar (its text colour follows the wallpaper); fade in below it.
    float below = u.topInset > 0.0 ? smoothstep(u.topInset, u.topInset + 36.0, pt.y) : 1.0;
    rgb *= below;
    alpha *= below;
    alpha = clamp(max(alpha, max(rgb.r, max(rgb.g, rgb.b))), 0.0, 1.0);
    return float4(min(rgb, float3(alpha)), alpha);
}

// Character art (docs/08, X-c): one picture (or picture part) per instance, mapped by an
// affine transform from its picture px to points. Textures are premultiplied; the tint
// darkens parts on the far side and the alpha fades a picture in or out.
struct SpriteInstance {
    float2 col0;     // transform: a, b
    float2 col1;     // transform: c, d
    float2 origin;   // transform: tx, ty (points, origin top-left, y down)
    float2 size;     // the picture's box, px
    float4 tint;     // rgb multiplier, alpha
};

struct SpriteVertexOut {
    float4 position [[position]];
    float2 uv;
    float4 tint;
};

vertex SpriteVertexOut spriteVertex(uint vid [[vertex_id]],
                                    uint iid [[instance_id]],
                                    const device SpriteInstance *sprites [[buffer(0)]],
                                    constant SnowUniforms &u [[buffer(1)]]) {
    SpriteInstance s = sprites[iid];
    float2 corner = float2(float(vid & 1), float(vid >> 1));
    float2 px = corner * s.size;
    float2 p = s.col0 * px.x + s.col1 * px.y + s.origin;
    SpriteVertexOut out;
    out.position = float4(p.x / u.viewSize.x * 2.0 - 1.0, 1.0 - p.y / u.viewSize.y * 2.0, 0.0, 1.0);
    out.uv = corner;
    out.tint = s.tint;
    return out;
}

// Clears a box to see-through (a window or the Dock in front of a Christmas tree: the
// real window then shows where the tree was drawn).
fragment float4 eraseFragment(SpriteVertexOut in [[stage_in]]) {
    return float4(0.0);
}

fragment float4 spriteFragment(SpriteVertexOut in [[stage_in]],
                               texture2d<float> tex [[texture(0)]]) {
    constexpr sampler smp(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float4 c = tex.sample(smp, in.uv);
    return float4(c.rgb * in.tint.rgb, c.a) * in.tint.a;
}
"""#
