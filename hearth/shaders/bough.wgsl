// The workspace popout's bough: strands that leave the bar trunk along its grain, twist
// together, part, and each coil round one window's icon. Composites in sRGB, as the trunk
// art was made, and is converted to linear once at the end.
// image0 is the bar's trunk at twice its logical size, so the bark matches the bar's.
// params[0..1] strand tips, packed as `pack-tip` in panels/workspace.scm has them: 0 is
// none, a negative one bears leaves instead of a window.
// params[2] root x and y in pixels, seed, 1 when mirrored for a bar on the right.
// params[3] accent (linear) and the hues of the bark's shadows and lights, packed by
// `pack-color` and `bark-hues` in tokens.scm; mode: 0 still, 1 ambient, 2 embers along the strand in
// params[0].x; its fraction is half of how far the strands gather into one forking limb.
// RING, `strand_start` and SPAN must match panels/workspace.scm.

const TAU: f32 = 6.28318530718;
const PI: f32 = 3.14159265359;
const RING: f32 = 29.0;
const SPAN: f32 = 0.62;
// The share of a strand that is not its coil.
const REACH: f32 = 0.74;
const STEPS: i32 = 22;
const COIL: f32 = 5.76;
// `bark-tone`'s strength in tokens.scm.
const BARK: f32 = 0.4;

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

fn ease_sine(t: f32) -> f32 {
    return 0.5 - 0.5 * cos(PI * clamp(t, 0.0, 1.0));
}

struct Strand {
    a: vec2<f32>,
    b: vec2<f32>,
    c: vec2<f32>,
    d: vec2<f32>,
    centre: vec2<f32>,
    turn: f32,
    coils: bool,
    girth: f32,
    seed: f32,
    start: f32,
}

fn strand_start(x: f32) -> f32 {
    return 0.22 * clamp(x / 760.0, 0.0, 1.0);
}

fn gathered() -> f32 {
    return fract(u.params[3].w) * 2.0;
}

// The bough's size in logical pixels, which everything here is measured in.
fn extent() -> vec2<f32> {
    return u.size / u.scale;
}

fn strand(packed: f32, index: i32) -> Strand {
    let root = u.params[2].xy;
    let whole = abs(packed);
    let tip = vec2(floor(whole / 4096.0) / 2047.0, (whole % 4096.0) / 4095.0) * extent();
    let up = tip.y < root.y;
    let side = select(-1.0, 1.0, up);
    let seed = u.params[2].z + f32(index) * 7.0;
    let coils = packed > 0.0;
    var s: Strand;
    s.seed = seed;
    s.coils = coils;
    s.turn = -side;
    s.centre = tip;
    // An upper strand rises along the grain from below the root and a lower one drops from
    // above it, so the two cross where they leave the trunk.
    let g = gathered();
    let run = tip.x - root.x;
    // A few strands instead share one limb that rises off the trunk and forks further out.
    s.a = root + mix(vec2(-5.0 + 6.0 * hash(seed), side * (58.0 + 34.0 * hash(seed + 1.0))),
                     vec2(-5.0, 74.0 + 5.0 * hash(seed + 1.0)), g);
    s.b = root + mix(vec2(-1.0, side * (4.0 + 14.0 * hash(seed + 2.0))),
                     vec2(min(24.0, run * 0.3), 4.0), g);
    s.d = select(tip, tip + vec2(0.0, side * RING), coils);
    s.c = s.d - vec2(clamp(run * 0.42, 24.0, 170.0), select(0.0, -side * 16.0, !coils));
    s.girth = select(4.6, 6.2, coils) + 4.0 * clamp(run / 700.0, 0.0, 1.0);
    s.girth *= 1.0 + 0.25 * g;
    s.start = strand_start(tip.x);
    return s;
}

// Still at both ends, which hold the trunk and the window.
fn sway(s: Strand, p: f32) -> f32 {
    let moving = select(0.0, 1.0, u.params[3].w >= 1.0 && u.params[3].w < 2.0);
    return moving * u.progress * 2.6 * sin(PI * p) * sin(u.age * 0.9 + s.seed + p * 3.0);
}

// Where the strand is at t in 0..1: its reach, then the coil.
fn along(s: Strand, t: f32) -> vec2<f32> {
    let reach = select(1.0, REACH, s.coils);
    if t <= reach {
        let p = t / reach;
        let q = 1.0 - p;
        var at = q * q * q * s.a + 3.0 * q * q * p * s.b + 3.0 * q * p * p * s.c + p * p * p * s.d;
        // Neighbours swing round each other until they part.
        let twist = sin(p * 11.0 + s.seed * 2.1) * mix(5.5, 3.0, gathered())
            * smoothstep(0.08, 0.3, p)
            * (1.0 - smoothstep(0.55, 0.95, p));
        at.y += twist;
        at.y += sway(s, p);
        return at;
    }
    let angle = (t - reach) / (1.0 - reach) * COIL;
    let grip = RING + 1.5 * sin(angle * 2.0 + s.seed);
    return s.centre + mix(RING, grip, smoothstep(0.0, 0.6, angle))
        * vec2(sin(angle), -s.turn * cos(angle));
}

// The strand's radius at t once it is `age` past the shoot's first arrival there.
fn radius_at(s: Strand, t: f32, age: f32) -> f32 {
    let taper = s.girth * (0.24 + 0.76 * pow(1.0 - t, 0.75));
    let flare = 1.0 + 0.8 * exp(-t * 9.0);
    let rough = 1.0 + 0.10 * sin(t * 41.0 + s.seed) + 0.07 * sin(t * 83.0 + s.seed * 3.0);
    return taper * flare * rough * (0.34 + 0.66 * smoothstep(0.0, 0.5, age));
}

struct Near {
    distance: f32,
    side: f32,
    t: f32,
    length: f32,
    normal: vec2<f32>,
}

fn nearest(s: Strand, px: vec2<f32>, progress: f32) -> Near {
    var best = Near(1.0e6, 0.0, 0.0, 0.0, vec2(0.0, -1.0));
    let reach = select(1.0, REACH, s.coils);
    let drawn = min(progress, reach);
    var before = along(s, 0.0);
    var length_so_far = 0.0;
    for (var i = 1; i <= STEPS; i += 1) {
        let after = along(s, drawn * f32(i) / f32(STEPS));
        let ab = after - before;
        let size = max(length(ab), 0.0001);
        let p = clamp(dot(px - before, ab) / (size * size), 0.0, 1.0);
        let offset = px - before - ab * p;
        let distance = length(offset);
        if distance < best.distance {
            let normal = vec2(ab.y, -ab.x) / size;
            best = Near(distance, dot(offset, normal), drawn * (f32(i - 1) + p) / f32(STEPS),
                        length_so_far + size * p, normal);
        }
        length_so_far += size;
        before = after;
    }
    if !s.coils || progress <= reach {
        return best;
    }
    let from_centre = px - s.centre;
    let turned = (atan2(from_centre.x, -s.turn * from_centre.y) + TAU) % TAU;
    let angle = min(turned, (progress - reach) / (1.0 - reach) * COIL);
    // Past the coil's end, the nearer of its two ends counts, and the reach has the first.
    let t = reach + angle / COIL * (1.0 - reach);
    let at = along(s, t);
    let offset = px - at;
    let normal = normalize(at - s.centre) * -s.turn;
    let distance = select(length(offset), abs(dot(offset, normal)), turned <= angle);
    if distance < best.distance {
        best = Near(distance, dot(offset, normal), t, length_so_far + angle * RING, normal);
    }
    return best;
}

fn unpacked(value: f32) -> vec3<f32> {
    let bits = i32(value);
    return vec3(f32(bits >> 16u), f32((bits >> 8u) & 255), f32(bits & 255)) / 255.0;
}

// Linear COLOUR in the scheme's hues at its own luminance, as Hearth's image.wgsl tones art.
fn toned(colour: vec3<f32>) -> vec3<f32> {
    if u.params[3].y < 0.0 {
        return colour;
    }
    let weights = vec3(0.2126, 0.7152, 0.0722);
    let shade = unpacked(u.params[3].y);
    let light = unpacked(u.params[3].z);
    let luminance = dot(colour, weights);
    let tint = mix(shade / max(dot(shade, weights), 1e-4), light / max(dot(light, weights), 1e-4),
                   smoothstep(0.03, 0.35, luminance));
    return mix(colour, min(luminance * tint, vec3(1.0)), BARK);
}

// The bar's bark `down` pixels along its grain and `across` from the middle of it.
fn bark(down: f32, across: f32) -> vec3<f32> {
    // Turns back at the ends of the clean stretch of trunk instead of running into its hollow.
    let stretch = 850.0;
    let y = 290.0 + stretch - abs((down % (2.0 * stretch)) - stretch);
    let at = vec2(92.0 + across, y) / vec2(359.0, 1440.0);
    let texel = textureSampleLevel(image0, samp, at, 0.0);
    return to_srgb(toned(texel.rgb / max(texel.a, 0.001)));
}

fn touches(s: Strand, px: vec2<f32>, margin: f32) -> bool {
    let coil = select(0.0, RING, s.coils);
    let lo = min(min(s.a, s.b), min(s.c, s.centre - coil)) - margin;
    let hi = max(max(s.a, s.b), max(s.c, s.centre + coil)) + margin;
    return all(px >= lo) && all(px <= hi);
}

fn shadow(dst: vec4<f32>, px: vec2<f32>, s: Strand, progress: f32, growth: f32) -> vec4<f32> {
    if progress <= 0.0 || !touches(s, px, 26.0) {
        return dst;
    }
    let found = nearest(s, px - vec2(2.0, 6.0), progress);
    let r = radius_at(s, found.t, progress - found.t + growth * 0.3);
    let rooted = smoothstep(0.10, 0.24, found.t);
    let tip = smoothstep(0.0, 0.12, progress - found.t);
    let dark = 0.5 * rooted * tip * (1.0 - smoothstep(-2.0, 11.0, found.distance - r));
    return vec4(0.0, 0.0, 0.0, max(dst.a, dark));
}

fn draw_strand(dst: vec4<f32>, px: vec2<f32>, s: Strand, progress: f32, accent: vec3<f32>,
               lit: f32) -> vec4<f32> {
    if progress <= 0.0 || !touches(s, px, 20.0) {
        return dst;
    }
    let found = nearest(s, px, progress);
    let behind = progress - found.t;
    var r = radius_at(s, found.t, behind + select(0.0, 1.0, progress >= 1.0));
    // The end of a shoot, and of the finished coil, comes to a point.
    r *= smoothstep(-0.01, 0.10, behind + 0.004);
    let cover = clamp((r - found.distance) * u.scale + 0.5, 0.0, 1.0);
    if cover <= 0.0 {
        return dst;
    }
    let across = clamp(found.side / max(r, 0.01), -1.0, 1.0);
    let roundness = sqrt(max(0.0, 1.0 - across * across));
    // Lit from above and a little to the left, as the bar is.
    let facing = dot(found.normal * across, normalize(vec2(-0.45, -0.9)));
    let grain = bark(found.length + s.seed * 53.0, across * max(r, 5.0) * 1.15);
    let light = 0.55 + 0.68 * roundness + 0.36 * facing;
    var wood = grain * light * 1.42;
    let edge = smoothstep(0.7, 1.0, abs(across));
    wood = mix(wood, vec3(0.055, 0.04, 0.03), edge * 0.6);
    // Sap light runs just behind the tip while it grows, and stays faintly in the furrows.
    let front = exp(-pow(behind * 11.0, 2.0)) * (1.0 - smoothstep(0.96, 1.0, progress));
    let ridge = dot(grain, vec3(0.2126, 0.7152, 0.0722));
    wood += accent * (front * 0.6 * roundness + lit * ridge * roundness);
    // Melts into the trunk instead of ending on it.
    let rooted = smoothstep(0.02, 0.10, found.t);
    return over(dst, wood, cover * rooted);
}

// The light at the tip of a growing strand.
fn glow(dst: vec4<f32>, px: vec2<f32>, s: Strand, progress: f32, accent: vec3<f32>) -> vec4<f32> {
    let strength = smoothstep(0.08, 0.2, progress) * (1.0 - smoothstep(0.9, 1.0, progress));
    if strength <= 0.0 {
        return dst;
    }
    let d = length(px - along(s, progress));
    let halo = 0.45 * exp(-d * d / 60.0) + 0.7 * exp(-d * d / 4.0);
    return over(dst, mix(accent, vec3(1.0, 0.95, 0.8), exp(-d * d / 9.0)), halo * strength);
}

// A leaf from its stem at `at`, `size` long towards `angle`.
fn leaf(dst: vec4<f32>, px: vec2<f32>, at: vec2<f32>, angle: f32, size: f32, tone: f32) -> vec4<f32> {
    if size < 0.5 {
        return dst;
    }
    let p = px - at;
    if dot(p, p) > size * size * 1.3 {
        return dst;
    }
    let q = vec2(cos(angle) * p.x + sin(angle) * p.y, -sin(angle) * p.x + cos(angle) * p.y) / size;
    // A curved midrib keeps the leaves from looking stamped.
    let bend = q.y - 0.10 * sin(PI * q.x);
    let half_width = 0.25 * pow(max(0.0, sin(PI * pow(clamp(q.x, 0.0, 1.0), 0.72))), 0.85);
    let inside = select(-1.0, half_width - abs(bend), q.x > 0.0 && q.x < 1.0);
    let cover = clamp(inside * size * u.scale + 0.5, 0.0, 1.0);
    if cover <= 0.0 {
        return dst;
    }
    let deep = mix(vec3(0.19, 0.23, 0.11), vec3(0.30, 0.25, 0.10), tone);
    let pale = mix(vec3(0.42, 0.47, 0.22), vec3(0.62, 0.48, 0.20), tone);
    var colour = mix(deep, pale, clamp(0.35 + 0.35 * q.x - bend * 1.6, 0.0, 1.0));
    let vein = abs(fract((q.x + abs(bend) * 0.9) * 6.0) - 0.5);
    colour *= 0.9 + 0.2 * smoothstep(0.0, 0.2, vein);
    colour = mix(colour, pale * 1.25, smoothstep(0.035, 0.0, abs(bend)) * 0.7);
    colour = mix(colour, deep * 0.45, smoothstep(0.05, 0.0, inside) * 0.65);
    return over(dst, colour, cover);
}

// Leaves open in turn once the wood has passed them.
fn draw_leaves(dst: vec4<f32>, px: vec2<f32>, s: Strand, progress: f32, ambient: bool) -> vec4<f32> {
    if progress < 0.5 || !touches(s, px, 26.0) {
        return dst;
    }
    var out = dst;
    let count = select(7, 4, s.coils);
    let reach = select(1.0, REACH, s.coils);
    for (var i = 0; i < count; i += 1) {
        let n = s.seed * 3.0 + f32(i) * 11.0;
        let last = !s.coils && i == count - 1;
        let where_ = select(mix(0.44, 0.97, (f32(i) + 0.6 * hash(n)) / f32(count)), 0.985, last);
        let t = where_ * reach;
        let open = clamp((progress - t - 0.06) / 0.16, 0.0, 1.0);
        if open <= 0.0 {
            continue;
        }
        let at = along(s, t);
        let ahead = along(s, min(t + 0.02, reach)) - along(s, max(t - 0.02, 0.0));
        let way = atan2(ahead.y, ahead.x);
        let hand = select(-1.0, 1.0, i % 2 == 0);
        var angle = way + select(hand * (0.75 + 0.5 * hash(n + 1.0)), 0.0, last);
        if ambient {
            angle += 0.07 * sin(u.age * (0.7 + 0.5 * hash(n + 2.0)) + n);
        }
        // Slightly past full size, then back.
        let spring = open * (1.0 + 0.35 * sin(PI * open) * open);
        let stem = 0.6 * radius_at(s, t, 1.0);
        let foot = at + vec2(cos(angle), sin(angle)) * stem;
        out = leaf(out, px, foot, angle, (12.0 + 8.0 * hash(n + 3.0)) * spring, hash(n + 4.0));
    }
    return out;
}

// One ember of a procession: a soft halo around a bright point.
fn ember(dst: vec4<f32>, px: vec2<f32>, at: vec2<f32>, t: f32, index: f32, ink: vec3<f32>) -> vec4<f32> {
    let drift = vec2(sin(t * 19.0 + index * 2.4), cos(t * 13.0 + index * 1.7)) * 3.0;
    let d = length(px - at - drift);
    if d >= 10.0 {
        return dst;
    }
    let fade = clamp(min(t * 10.0, (1.0 - t) * 10.0), 0.0, 1.0) * (1.0 - index * 0.05);
    let r = d / 10.0;
    let halo = select(mix(0.25, 0.0, (r - 0.25) / 0.75), mix(0.65, 0.25, r / 0.25), r < 0.25);
    let core = 1.6 * select(0.65, 1.0, i32(index) % 3 == 0);
    return over(over(dst, ink, halo * 0.45 * fade), ink, clamp(core - d + 0.5, 0.0, 1.0) * fade);
}

fn strand_progress(s: Strand, growth: f32) -> f32 {
    return clamp((growth - s.start) / SPAN, 0.0, 1.0);
}

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let accent = to_srgb(unpacked(u.params[3].x));
    let mode = floor(u.params[3].w);
    let ink = mix(vec3(0.953, 0.906, 0.788), accent, 0.6);
    var px = input.uv * extent();
    if u.params[2].w > 0.5 {
        px.x = extent().x - px.x;
    }
    var out = vec4(0.0);

    if mode > 1.5 {
        let s = strand(u.params[0].x, 0);
        let travel = 1.25 * ease_sine((u.age % 2.6) / 2.0);
        for (var i = 0; i < 9; i += 1) {
            let t = travel - f32(i) * 0.025;
            if t > 0.0 && t < 1.0 {
                out = ember(out, px, along(s, t), t, f32(i), ink);
            }
        }
    } else {
        let growth = u.progress;
        for (var i = 0; i < 8; i += 1) {
            let packed = u.params[i / 4][i % 4];
            if packed != 0.0 {
                let s = strand(packed, i);
                out = shadow(out, px, s, strand_progress(s, growth), growth);
            }
        }
        // Farthest first, so the nearer strands cross over the bough.
        for (var i = 7; i >= 0; i -= 1) {
            let packed = u.params[i / 4][i % 4];
            if packed != 0.0 {
                let s = strand(packed, i);
                let progress = strand_progress(s, growth);
                var lit = 0.0;
                if mode > 0.5 && progress >= 1.0 {
                    let pulse = 0.5 + 0.5 * cos(TAU * (px.x / 520.0 - u.age / 9.0));
                    lit = 0.5 * pow(pulse, 12.0);
                }
                out = draw_strand(out, px, s, progress, accent, lit);
                out = draw_leaves(out, px, s, progress, mode > 0.5);
                out = glow(out, px, s, progress, accent);
            }
        }
    }

    if out.a <= 0.0001 {
        return vec4(0.0);
    }
    return vec4(to_linear(out.rgb / out.a) * out.a, out.a);
}
