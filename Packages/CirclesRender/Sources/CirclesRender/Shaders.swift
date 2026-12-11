/// Metal Shading Language source, compiled at run time so the package needs no build-tool step and
/// works the same in the app, in tests and in exports.
///
/// Dot colors are never uploaded: each dot samples the picture's mip chain at the level where one
/// texel covers exactly its cell, so the texture can be a photo, a video frame or a camera frame,
/// and two pictures can be cross-faded with one uniform.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float4 canvasRect;   // x, y, width, height in target pixels, origin top-left
    float4 background;   // linear rgb
    float2 viewport;     // target size in pixels
    float2 grid;         // root columns, rows
    float  time;
    float  popDuration;
    float  depthClamp;   // dots deeper than this draw as their ancestor at this level
    float  texLod;       // mip level where one texel covers one root cell
    float  mixAB;        // 0 = picture A, 1 = picture B
    float  gap;
    float  roundness;
    float  maxLod;
    int    shape;
    int    style;
    int    filter;
    int    reserved;
    float  motion;
    float  pad0;
    float  pad1;
    float  pad2;
};

struct Dot {
    ushort2 cell;
    short   level;
    ushort  seed;
    float   birth;
    float   reserved;
};

struct DotOut {
    float4 position [[position]];
    float2 local;
    float3 color [[flat]];
    float  pixelRadius [[flat]];
    float  scale [[flat]];
};

struct State { float2 center; float size; float3 color; };

static float3 pictureColor(float2 uv, float lod, float mixAB, texture2d<float> a, texture2d<float> b, sampler s) {
    float3 ca = a.sample(s, uv, level(lod)).rgb;
    if (mixAB <= 0.0) return ca;
    return mix(ca, b.sample(s, uv, level(lod)).rgb, mixAB);
}

// Where a dot's ancestor at `level` sits and what color it has. Units are root cells.
static State stateAt(int level, uint2 cell, int ownLevel, constant Uniforms &u,
                     texture2d<float> a, texture2d<float> b, sampler s) {
    State st;
    if (level < 0) {
        st.size = min(u.grid.x, u.grid.y);
        st.center = u.grid * 0.5;
        st.color = pictureColor(float2(0.5), u.maxLod, u.mixAB, a, b, s);
    } else {
        uint shift = uint(ownLevel - level);
        st.size = exp2(-float(level));
        st.center = (float2(cell >> shift) + 0.5) * st.size;
        st.color = pictureColor(st.center / u.grid, max(u.texLod - float(level), 0.0), u.mixAB, a, b, s);
    }
    return st;
}

static float3 applyFilter(float3 c, int filter) {
    float lum = dot(c, float3(0.2126, 0.7152, 0.0722));
    switch (filter) {
        case 1: return float3(lum);
        case 2: return saturate(mix(float3(lum), c, 1.6));
        case 3: return mix(mix(float3(lum), c, 0.8), float3(1.0), 0.38);
        case 4: return saturate(c * float3(1.10, 1.0, 0.82));
        case 5: return saturate(c * float3(0.86, 1.0, 1.14));
        default: return c;
    }
}

vertex DotOut dotVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                        const device Dot *dots [[buffer(0)]],
                        constant Uniforms &u [[buffer(1)]],
                        texture2d<float> texA [[texture(0)]],
                        texture2d<float> texB [[texture(1)]],
                        sampler nearest [[sampler(0)]]) {
    Dot d = dots[iid];
    int level = int(d.level);
    uint2 cell = uint2(d.cell);
    State st = stateAt(level, cell, level, u, texA, texB, nearest);
    bool visible = true;

    float age = u.popDuration > 0.0 ? (u.time - d.birth) / u.popDuration : 1.0;
    if (float(level) > u.depthClamp) {
        // Collapsed for a transition: draw the ancestor, blending toward the next level down.
        int lo = int(floor(u.depthClamp));
        float f = u.depthClamp - floor(u.depthClamp);
        int hi = f > 0.0 ? min(lo + 1, level) : lo;
        // One descendant stands in for the ancestor; the rest are skipped so nothing overdraws.
        uint mask = (1u << uint(level - hi)) - 1u;
        visible = ((cell.x & mask) == 0u) && ((cell.y & mask) == 0u);
        if (visible) {
            State a = stateAt(lo, cell, level, u, texA, texB, nearest);
            State b = stateAt(hi, cell, level, u, texA, texB, nearest);
            float t = smoothstep(0.0, 1.0, f);
            st.center = mix(a.center, b.center, t);
            st.size = mix(a.size, b.size, t);
            st.color = mix(a.color, b.color, t);
        }
    } else if (age < 1.0) {
        float t = saturate(age);
        float spring = 1.0 - exp(-6.0 * t) * cos(9.0 * t);
        if (level >= 0) {
            State p = stateAt(level - 1, cell, level, u, texA, texB, nearest);
            st.center = mix(p.center, st.center, spring);
            st.size = mix(p.size * 0.5, st.size, spring);
            st.color = mix(p.color, st.color, smoothstep(0.0, 0.6, t));
        } else {
            st.size *= mix(0.4, 1.0, spring);
        }
    }

    float breathe = u.motion * 0.04 * sin(u.time * 1.7 + float(d.seed) * 0.0004);
    // Neon glows past the cell edge, paper casts a shadow; give those quads room.
    float quad = (u.style == 2) ? 1.6 : ((u.style == 5) ? 1.15 : 1.0);
    float2 corner = float2(float(vid & 1u), float(vid >> 1u)) * 2.0 - 1.0;
    float2 cellPixels = u.canvasRect.zw / u.grid;
    float2 pixel = u.canvasRect.xy + (st.center + corner * st.size * 0.5 * quad) * cellPixels;

    DotOut out;
    out.position = visible
        ? float4(pixel.x / u.viewport.x * 2.0 - 1.0, 1.0 - pixel.y / u.viewport.y * 2.0, 0.0, 1.0)
        : float4(2.0, 2.0, 0.0, 1.0);
    out.local = corner * quad;
    out.color = applyFilter(st.color, u.filter);
    out.pixelRadius = st.size * 0.5 * cellPixels.x;
    out.scale = max(0.05, 1.0 - u.gap + breathe);
    return out;
}

// Signed distance functions. p is in -1...1 with y pointing up; negative is inside.

static float sdBox(float2 p, float halfSide, float r) {
    float2 q = abs(p) - (halfSide - r);
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

static float sdHexagon(float2 p, float r) {
    const float3 k = float3(-0.866025404, 0.5, 0.577350269);
    p = abs(p);
    p -= 2.0 * min(dot(k.xy, p), 0.0) * k.xy;
    p -= float2(clamp(p.x, -k.z * r, k.z * r), r);
    return length(p) * sign(p.y);
}

static float sdTriangle(float2 p, float r) {
    const float k = 1.7320508;
    p.x = abs(p.x) - r;
    p.y = p.y + r / k;
    if (p.x + k * p.y > 0.0) p = float2(p.x - k * p.y, -k * p.x - p.y) / 2.0;
    p.x -= clamp(p.x, -2.0 * r, 0.0);
    return -length(p) * sign(p.y);
}

static float sdStar(float2 p, float r, float rf) {
    const float2 k1 = float2(0.809016994, -0.587785252);
    const float2 k2 = float2(-0.809016994, -0.587785252);
    p.x = abs(p.x);
    p -= 2.0 * max(dot(k1, p), 0.0) * k1;
    p -= 2.0 * max(dot(k2, p), 0.0) * k2;
    p.x = abs(p.x);
    p.y -= r;
    float2 ba = rf * float2(-k1.y, k1.x) - float2(0.0, 1.0);
    float h = clamp(dot(p, ba) / dot(ba, ba), 0.0, r);
    return length(p - ba * h) * sign(p.y * ba.x - p.x * ba.y);
}

static float dot2(float2 v) { return dot(v, v); }

static float sdHeart(float2 p) {
    p.x = abs(p.x);
    if (p.y + p.x > 1.0) return sqrt(dot2(p - float2(0.25, 0.75))) - 0.35355339;
    return sqrt(min(dot2(p - float2(0.0, 1.0)), dot2(p - 0.5 * max(p.x + p.y, 0.0)))) * sign(p.x - p.y);
}

static float sdDrop(float2 p, float r1, float r2, float h) {
    p.x = abs(p.x);
    float b = (r1 - r2) / h;
    float a = sqrt(1.0 - b * b);
    float k = dot(p, float2(-b, a));
    if (k < 0.0) return length(p) - r1;
    if (k > a * h) return length(p - float2(0.0, h)) - r2;
    return dot(p, float2(a, b)) - r1;
}

static float shapeDistance(float2 p, int shape, float roundness) {
    switch (shape) {
        case 1: { // squircle
            float2 q = abs(p);
            float n = mix(5.0, 2.6, roundness);
            return pow(pow(q.x, n) + pow(q.y, n), 1.0 / n) - 1.0;
        }
        case 2: return sdBox(p, 1.0, mix(0.02, 0.45, roundness));
        case 3: { // diamond
            float2 q = float2(p.x + p.y, p.y - p.x) * 0.70710678;
            return sdBox(q, 0.70710678, roundness * 0.3);
        }
        case 4: { float r = roundness * 0.25; return sdHexagon(p, 0.866 - r) - r; }
        case 5: { float r = roundness * 0.22; return sdTriangle(p + float2(0.0, 0.26), 0.94 - r * 1.732) - r; }
        case 6: { float r = roundness * 0.12; return sdStar(p + float2(0.0, 0.06), 0.96 - r, 0.47) - r; }
        case 7: return sdHeart(p / 1.65 + float2(0.0, 0.55)) * 1.65;
        case 8: { // flower
            float petals = 0.74 + (0.26 - 0.12 * roundness) * cos(atan2(p.y, p.x) * 5.0 + 1.5707963);
            return length(p) - petals;
        }
        case 9: return sdDrop(p + float2(0.0, 0.36), 0.62, 0.03 + 0.12 * roundness, 1.22);
        default: return length(p) - 1.0;
    }
}

fragment float4 dotFragment(DotOut in [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
    float2 p = float2(in.local.x, -in.local.y) / in.scale;
    float3 color = in.color;
    float pixel = 1.0 / max(in.pixelRadius * in.scale, 0.5);   // one target pixel in shape units
    float shrink = 1.0;
    if (u.style == 4) {
        // Halftone: darker dots are bigger.
        float lum = dot(color, float3(0.2126, 0.7152, 0.0722));
        shrink = mix(1.0, 0.3, saturate(lum));
    }
    float d = shapeDistance(p / shrink, u.shape, u.roundness) * shrink;
    float inside = saturate(0.5 - d / pixel);
    float alpha = inside;

    switch (u.style) {
        case 1: { // glossy
            float2 h = p - float2(-0.32, 0.36);
            float shade = mix(1.12, 0.7, smoothstep(-1.0, 1.0, -p.y + p.x * 0.3));
            float rim = mix(0.78, 1.0, smoothstep(0.0, 0.4, -d));
            color = color * shade * rim + exp(-dot(h, h) * 7.0) * 0.5;
            break;
        }
        case 2: { // neon
            float tube = smoothstep(0.22, 0.0, abs(d + 0.14));
            float glow = exp(-max(d, 0.0) * 7.0) * 0.5;
            color = color * (0.5 + 1.1 * tube) + tube * 0.28;
            alpha = max(inside * 0.92, glow);
            break;
        }
        case 3: { // outline
            float width = 0.17;
            float ring = saturate(0.5 - (abs(d + width * 0.5) - width * 0.5) / pixel);
            alpha = max(ring, inside * 0.16);
            break;
        }
        case 5: { // paper
            float body = saturate(0.5 - (d + 0.06) / pixel);
            float shadow = saturate(0.5 - shapeDistance((p - float2(0.07, -0.09)) / shrink, u.shape, u.roundness) / 0.14) * 0.3;
            float lit = mix(1.06, 0.92, smoothstep(-1.0, 1.0, -p.y));
            // Premultiplied: the lit body over a soft black shadow.
            return float4(color * lit * body, body + shadow * (1.0 - body));
        }
        default: break;
    }
    return float4(color * alpha, alpha);
}

struct PhotoUniforms {
    float4 rect;      // destination in target pixels
    float4 uvRect;    // u0, v0, u1, v1
    float2 viewport;
    float  lod;
    float  alpha;
    float  dim;
    float  mixAB;
    float  pad0;
    float  pad1;
};

struct PhotoOut {
    float4 position [[position]];
    float2 uv;
};

vertex PhotoOut photoVertex(uint vid [[vertex_id]], constant PhotoUniforms &u [[buffer(0)]]) {
    float2 corner = float2(float(vid & 1u), float(vid >> 1u));
    float2 pixel = u.rect.xy + corner * u.rect.zw;
    PhotoOut out;
    out.position = float4(pixel.x / u.viewport.x * 2.0 - 1.0, 1.0 - pixel.y / u.viewport.y * 2.0, 0.0, 1.0);
    out.uv = mix(u.uvRect.xy, u.uvRect.zw, corner);
    return out;
}

fragment float4 photoFragment(PhotoOut in [[stage_in]], constant PhotoUniforms &u [[buffer(0)]],
                              texture2d<float> texA [[texture(0)]],
                              texture2d<float> texB [[texture(1)]],
                              sampler smooth [[sampler(0)]]) {
    float3 c = texA.sample(smooth, in.uv, level(u.lod)).rgb;
    if (u.mixAB > 0.0) c = mix(c, texB.sample(smooth, in.uv, level(u.lod)).rgb, u.mixAB);
    return float4(c * u.dim * u.alpha, u.alpha);
}
"""
