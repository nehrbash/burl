// The workspace popout's bough: PaintedTree's tree-growth.frag with the limbs, runes,
// embers and medallion rings drawn around it. Everything composites in sRGB, as Qt
// Quick blends it, and is converted to linear once at the end.
// image0 bough art, image1 arrival map (raw values in RGB).
// params[0..1] limb tips, packed (x * 2047) * 4096 + y * 4095; 0 is none.
// params[2] bough top and height as fractions of the node, flipped, bend.
// params[3] accent (linear), mode: 0 still, 1 ambient, 2 embers along the limb in params[0].x.

const TAU: f32 = 6.28318530718;
const PI: f32 = 3.14159265359;

fn to_srgb(c: vec3<f32>) -> vec3<f32> {
    return select(1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, c * 12.92, c <= vec3(0.0031308));
}

fn to_linear(c: vec3<f32>) -> vec3<f32> {
    return select(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, c <= vec3(0.04045));
}

fn over(dst: vec4<f32>, colour: vec3<f32>, alpha: f32) -> vec4<f32> {
    let a = clamp(alpha, 0.0, 1.0);
    return vec4(colour * a, a) + dst * (1.0 - a);
}

fn hash(n: f32) -> f32 {
    return fract(sin(n * 127.1 + 311.7) * 43758.5453);
}

// (u, v of the art, arrival) knots sampled from the growth map.
fn knot(i: i32) -> vec3<f32> {
    var knots = array<vec3<f32>, 11>(
        vec3(0.01, 0.53, 0.0), vec3(0.1, 0.57, 0.098), vec3(0.2, 0.57, 0.2),
        vec3(0.3, 0.53, 0.298), vec3(0.4, 0.59, 0.4078), vec3(0.5, 0.57, 0.5098),
        vec3(0.6, 0.61, 0.6196), vec3(0.7, 0.52, 0.7216), vec3(0.8, 0.55, 0.8235),
        vec3(0.9, 0.49, 0.9294), vec3(0.95, 0.425, 0.9922));
    return knots[i];
}

// Node-relative position of the bough at u, and when growth reaches it.
fn bough_point(x: f32) -> vec3<f32> {
    var before = knot(0);
    var after = knot(10);
    for (var i = 1; i < 11; i += 1) {
        after = knot(i);
        if x <= after.x {
            break;
        }
        before = after;
    }
    let p = clamp((x - before.x) / max(0.001, after.x - before.x), 0.0, 1.0);
    let flipped = u.params[2].z > 0.5;
    let sampled = mix(before.y, after.y, p);
    let base = select(sampled, 1.0 - sampled, flipped);
    let v = base + select(-1.0, 1.0, flipped) * u.params[2].w * sin(PI * x);
    return vec3(x, u.params[2].x + v * u.params[2].y, mix(before.z, after.z, p));
}

fn tip_of(packed: f32) -> vec2<f32> {
    return vec2(floor(packed / 4096.0) / 2047.0, (packed % 4096.0) / 4095.0);
}

struct Limb {
    a: vec2<f32>,
    b: vec2<f32>,
    c: vec2<f32>,
    d: vec2<f32>,
    start: f32,
    span: f32,
}

fn limb(packed: f32) -> Limb {
    let tip = tip_of(packed);
    let root = bough_point(max(0.08, tip.x - 0.09));
    let up = tip.y < 0.5;
    let start = min(0.72, (root.z + 0.038) / 1.04 * 0.72);
    return Limb(root.xy,
                root.xy + vec2(0.10, select(0.10, -0.08, up)),
                vec2(tip.x - 0.04, tip.y + select(-0.14, 0.12, up)),
                tip, start, min(0.38, 1.0 - start));
}

fn along(l: Limb, t: f32) -> vec2<f32> {
    let s = 1.0 - t;
    return s * s * s * l.a + 3.0 * s * s * t * l.b + 3.0 * s * t * t * l.c + t * t * t * l.d;
}

fn segment(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>) -> vec2<f32> {
    let ab = b - a;
    let t = clamp(dot(p - a, ab) / max(0.0001, dot(ab, ab)), 0.0, 1.0);
    return vec2(length(p - a - ab * t), t);
}

fn draw_limb(dst: vec4<f32>, px: vec2<f32>, l: Limb, progress: f32) -> vec4<f32> {
    if progress <= 0.0 {
        return dst;
    }
    let lo = min(min(l.a, l.b), min(l.c, l.d)) * u.size - 6.0;
    let hi = max(max(l.a, l.b), max(l.c, l.d)) * u.size + 6.0;
    if any(px < lo) || any(px > hi) {
        return dst;
    }
    var nearest = 1000.0;
    var at = 0.0;
    var previous = l.a * u.size;
    for (var i = 1; i <= 16; i += 1) {
        let next = along(l, progress * f32(i) / 16.0) * u.size;
        let found = segment(px, previous, next);
        if found.x < nearest {
            nearest = found.x;
            at = progress * (f32(i - 1) + found.y) / 16.0;
        }
        previous = next;
    }
    let rough = 1.0 + 0.16 * sin(at * 23.0 + l.d.x * 40.0) * sin(at * 9.0 + l.d.y * 31.0);
    let tip_length = 0.09 * min(1.0, (1.0 - progress) / 0.12);
    var radius = 0.008 * u.size.y * pow(max(0.0, 1.0 - at), 0.82) * rough + 0.2;
    if tip_length > 0.0 {
        radius *= smoothstep(0.0, 1.0, clamp((progress - at) / tip_length, 0.0, 1.0));
    }
    let dark = vec3(0.132, 0.100, 0.090);
    let mid = vec3(0.290, 0.204, 0.145);
    let light = vec3(0.536, 0.428, 0.318);
    let bark = mix(mid, dark, smoothstep(0.35, 1.0, nearest / max(radius, 0.001)));
    var out = over(dst, bark, (radius - nearest) * u.scale + 0.5);
    return over(out, light, 0.48 * clamp(1.0 - nearest * 1.2, 0.0, 1.0));
}

fn ease_sine(t: f32) -> f32 {
    return 0.5 - 0.5 * cos(PI * clamp(t, 0.0, 1.0));
}

// One ember of a procession: a soft halo around a bright point.
fn ember(dst: vec4<f32>, px: vec2<f32>, at: vec2<f32>, t: f32, index: f32, ink: vec3<f32>) -> vec4<f32> {
    let drift = vec2(sin(t * 19.0 + index * 2.4) * 7.0, cos(t * 13.0 + index * 1.7) * 3.5);
    let d = length(px - at - drift);
    if d >= 10.0 {
        return dst;
    }
    let fade = clamp(min(t * 10.0, (1.0 - t) * 10.0), 0.0, 1.0) * (1.0 - index * 0.035);
    let r = d / 10.0;
    let halo = select(mix(0.25, 0.0, (r - 0.25) / 0.75), mix(0.65, 0.25, r / 0.25), r < 0.25);
    let core = 2.0 * select(0.65, 1.0, i32(index) % 3 == 0);
    var out = over(dst, ink, halo * fade);
    return over(out, ink, clamp(core - d + 0.5, 0.0, 1.0) * fade);
}

fn rune_distance(q: vec2<f32>, even: bool) -> f32 {
    let s = vec2(11.0, 16.5);
    var d = segment(q, vec2(0.5, 0.08) * s, vec2(0.5, 0.92) * s).x;
    d = min(d, segment(q, vec2(0.18, 0.32) * s, vec2(0.5, 0.10) * s).x);
    d = min(d, segment(q, vec2(0.5, 0.10) * s, vec2(0.82, 0.32) * s).x);
    if even {
        d = min(d, segment(q, vec2(0.2, 0.60) * s, vec2(0.5, 0.80) * s).x);
        d = min(d, segment(q, vec2(0.5, 0.80) * s, vec2(0.8, 0.60) * s).x);
    } else {
        d = min(d, segment(q, vec2(0.5, 0.38) * s, vec2(0.82, 0.55) * s).x);
        d = min(d, segment(q, vec2(0.82, 0.55) * s, vec2(0.5, 0.72) * s).x);
    }
    return d;
}

fn arc(px: vec2<f32>, centre: vec2<f32>, radius: f32, width: f32, start: f32, sweep: f32) -> f32 {
    let p = px - centre;
    let turn = fract((atan2(p.y, p.x) - radians(start)) / TAU) * 360.0;
    if turn > sweep {
        return 0.0;
    }
    return clamp(width * 0.5 - abs(length(p) - radius) + 0.5, 0.0, 1.0);
}

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let accent = to_srgb(u.params[3].rgb);
    let mode = u.params[3].w;
    let px = input.uv * u.size;
    let ink = mix(vec3(0.953, 0.906, 0.788), accent, 0.35);
    let flipped = u.params[2].z > 0.5;
    let art_v = (input.uv.y - u.params[2].x) / u.params[2].y;
    let uv = vec2(input.uv.x,
                  select(art_v, 1.0 - art_v, flipped) + u.params[2].w * sin(PI * input.uv.x));
    // Sampled before any branch: implicit derivatives need uniform control flow.
    let texel = textureSample(image0, samp, uv);
    let map = textureSample(image1, samp, uv);
    var out = vec4(0.0);

    if mode > 1.5 {
        let l = limb(u.params[0].x);
        let t0 = u.age % 4.4;
        if t0 < 2.3 {
            let travel = 1.3 * ease_sine(t0 / 2.3);
            for (var i = 0; i < 11; i += 1) {
                let t = travel - f32(i) * 0.025;
                if t > 0.0 && t < 1.0 {
                    out = ember(out, px, along(l, t) * u.size, t, f32(i), ink);
                }
            }
        }
    } else {
        let growth = u.progress;
        for (var i = 0; i < 8; i += 1) {
            let packed = u.params[i / 4][i % 4];
            if packed > 0.0 {
                let l = limb(packed);
                let progress = clamp((growth - l.start) / l.span, 0.0, 1.0);
                out = draw_limb(out, px, l, progress);
                let bloom = clamp((progress - 0.42) / 0.58, 0.0, 1.0);
                let centre = l.d * u.size;
                if bloom > 0.0 && distance(px, centre) < 30.0 {
                    let phase = f32(i + 1);
                    var spin = phase * 37.0;
                    if mode > 0.5 {
                        spin += 360.0 * u.age / (22.0 + phase * 1.7);
                    }
                    out = over(out, ink, 0.6 * bloom * arc(px, centre, 24.6, 1.25, 12.0 + spin, 252.0));
                    out = over(out, accent, 0.53 * bloom * arc(px, centre, 27.4, 1.5, 110.0 + spin, 128.0));
                }
            }
        }

        let progress = min(1.0, growth / 0.72);
        if all(uv >= vec2(0.0)) && all(uv <= vec2(1.0)) && texel.a > 0.0 {
            let wood = vec4(to_srgb(texel.rgb / texel.a) * texel.a, texel.a);
            let arrival = to_srgb(map.rgb).r;
            let threshold = progress * 1.04 - 0.02;
            let reveal = smoothstep(arrival - 0.018, arrival + 0.018, threshold)
                * smoothstep(0.0, 0.025, progress);
            let edge = (arrival - threshold + 0.018) / 0.026;
            let front = exp(-edge * edge) * (1.0 - smoothstep(0.92, 1.0, progress));
            var phase = 0.0;
            if mode > 0.5 {
                phase = fract(max(0.0, u.age - 1.25) / 12.0);
            }
            let pulse = pow(0.5 + 0.5 * cos(TAU * (arrival * 1.5 - phase)), 18.0);
            let ridge = dot(wood.rgb, vec3(0.2126, 0.7152, 0.0722));
            let inscription = smoothstep(0.025, 0.13, wood.r - wood.b);
            let gold = vec3(1.55, 1.08, 0.46) * ridge;
            let bark = mix(wood.rgb, gold, 0.06) * 0.78;
            let light = accent * wood.a * (front * 0.45 + pulse * (ridge * 0.24 + inscription * 0.32));
            let painted = vec4(min(bark + light, vec3(wood.a)), wood.a) * reveal;
            out = painted + out * (1.0 - painted.a);
        }

        if mode > 0.5 && growth > 0.98 {
            let since = u.age - 1.25;
            if since > 2.0 {
                let cycle = floor((since - 2.0) / 7.0);
                let local = since - 2.0 - cycle * 7.0;
                var light = 0.0;
                if local < 1.3 {
                    light = ease_sine(local / 1.3);
                } else if local < 1.75 {
                    light = 1.0;
                } else {
                    light = 1.0 - ease_sine((local - 1.75) / 2.3);
                }
                let chosen = min(2, i32(hash(cycle) * 3.0));
                let site = bough_point(0.22 + 0.26 * f32(chosen)).xy * u.size;
                let q = px - site + vec2(5.5, 8.25);
                if light > 0.0 && all(q > vec2(-2.0)) && all(q < vec2(13.0, 18.5)) {
                    out = over(out, accent, light * clamp(0.9 - rune_distance(q, chosen % 2 == 0), 0.0, 1.0));
                }
            }
            let t0 = since % 4.4;
            if since > 0.0 && t0 < 2.3 {
                let travel = 1.3 * ease_sine(t0 / 2.3);
                for (var i = 0; i < 11; i += 1) {
                    let t = travel - f32(i) * 0.025;
                    if t > 0.0 && t < 1.0 {
                        out = ember(out, px, bough_point(0.01 + t * 0.93).xy * u.size, t, f32(i), ink);
                    }
                }
            }
        }
    }

    if out.a <= 0.0001 {
        return vec4(0.0);
    }
    return vec4(to_linear(out.rgb / out.a) * out.a, out.a);
}
