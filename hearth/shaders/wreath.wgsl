// Vines that leave the bar's trunk and twine round the canopy's preview: one pair over the
// top and down the far side, its mirror image from below, and a shoot of each down the near
// side. Composites in sRGB and is converted to linear once at the end, as bough.wgsl.
// image0 is painted bark, its grain running down.
// params[0] the preview's x, y, width and height in pixels.
// params[1] where the upper and the lower vines leave the trunk: x, y, x, y.
// params[2] seed, 1 to sway, and the heights at which the upper and the lower vines pass
// the windows, a third of the way to the preview.
// params[3] accent (linear).
// Every vine is worked out in its own frame, whose origin is the preview's corner nearest
// its root, with x along the edge the vine takes first and y into the preview.

const TAU: f32 = 6.28318530718;
const PI: f32 = 3.14159265359;
const CORNER: f32 = 30.0;
const JOIN: f32 = 46.0;
const TWINE: f32 = 190.0;
const LEAF_GAP: f32 = 44.0;
const STEPS: i32 = 44;
const VINES: i32 = 6;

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

struct Vine {
    size: vec2<f32>,
    a: vec2<f32>,
    b: vec2<f32>,
    c: vec2<f32>,
    lead: f32,
    total: f32,
    girth: f32,
    phase: f32,
    swing: f32,
    clear: f32,
    seed: f32,
    low: bool,
    near: bool,
}

fn vine(index: i32) -> Vine {
    let card = u.params[0];
    var v: Vine;
    v.low = index % 2 == 1;
    let kind = index / 2;
    v.near = kind == 2;
    v.seed = u.params[2].x + f32(index) * 17.0;
    let root = select(u.params[1].xy, u.params[1].zw, v.low);
    v.size = card.zw;
    var from_corner = to_frame(v, root);
    v.size = select(card.zw, card.wz, v.near);
    v.a = from_corner;
    let join = vec2(JOIN, 0.0);
    let run = distance(from_corner, join);
    let pass_at = to_frame(v, vec2(0.0, select(u.params[2].z, u.params[2].w, v.low)));
    if v.near {
        v.c = join - vec2(run * 0.22, 0.0);
        v.b = vec2((pass_at.x - 0.30 * v.a.x - 0.22 * v.c.x) / 0.44, v.a.y + run * 0.42);
    } else {
        v.c = join - vec2(run * 0.42, select(min(210.0, card.y * 0.55), 0.0, v.low));
        // The curve is at (0.30 a + 0.44 b + 0.22 c + 0.04 join) there.
        v.b = vec2(v.a.x + run * 0.34, (pass_at.y - 0.30 * v.a.y - 0.22 * v.c.y) / 0.44);
    }
    v.lead = run * 1.04;
    let round = v.size.x - CORNER - JOIN + CORNER * PI / 2.0;
    v.total = v.lead + select(round + v.size.y * select(0.66, 0.52, kind == 1), v.size.x * 0.62, v.near);
    v.girth = select(select(9.0, 4.6, kind == 1), 6.0, v.near);
    v.phase = select(0.0, PI, kind == 1) + select(0.0, 1.3, v.low) + select(0.0, 2.2, v.near);
    v.swing = select(10.0, 13.0, kind == 1);
    // The preview's title runs along its lower edge.
    v.clear = select(1.0, 7.0, v.low && !v.near);
    return v;
}

fn to_frame(v: Vine, px: vec2<f32>) -> vec2<f32> {
    let card = u.params[0];
    var q = px - card.xy;
    if v.low {
        q.y = card.w - q.y;
    }
    return select(q, q.yx, v.near);
}

fn turn(v: Vine, way: vec2<f32>) -> vec2<f32> {
    let q = vec2(way.x, select(way.y, -way.y, v.low));
    return select(q, q.yx, v.near);
}

fn sway(v: Vine, share: f32) -> f32 {
    return u.params[2].y * u.progress * 3.0 * sin(PI * share) * sin(u.age * 0.8 + v.seed + share * 5.0);
}

fn lead_at(v: Vine, p: f32) -> vec2<f32> {
    let q = 1.0 - p;
    var at = q * q * q * v.a + 3.0 * q * q * p * v.b + 3.0 * q * p * p * v.c + p * p * p * vec2(JOIN, 0.0);
    at.y -= (v.clear + v.swing * sin((p - 1.0) * v.lead / TWINE * TAU + v.phase))
        * smoothstep(0.05, 0.4, p) + sway(v, p);
    return at;
}

// The middle of the vine `along` pixels past the join, and the way out of the preview there.
struct Rim {
    at: vec2<f32>,
    out: vec2<f32>,
}

fn rim_at(v: Vine, along: f32) -> Rim {
    let straight = v.size.x - CORNER - JOIN;
    let bend = CORNER * PI / 2.0;
    if along <= straight {
        return Rim(vec2(JOIN + along, 0.0), vec2(0.0, -1.0));
    }
    if along <= straight + bend {
        let angle = (along - straight) / CORNER;
        let out = vec2(sin(angle), -cos(angle));
        return Rim(vec2(v.size.x - CORNER, CORNER) + out * CORNER, out);
    }
    return Rim(vec2(v.size.x, CORNER + along - straight - bend), vec2(1.0, 0.0));
}

fn twine(v: Vine, along: f32) -> f32 {
    return v.clear + v.swing * sin(along / TWINE * TAU + v.phase);
}

fn place(v: Vine, s: f32) -> vec2<f32> {
    if s < v.lead {
        return lead_at(v, s / v.lead);
    }
    let rim = rim_at(v, s - v.lead);
    return rim.at + rim.out * twine(v, s - v.lead);
}

struct Near {
    distance: f32,
    side: f32,
    s: f32,
    normal: vec2<f32>,
}

// Whether Q may be near the lead: the full search is too dear for a whole screen.
fn by_lead(v: Vine, q: vec2<f32>) -> bool {
    var before = v.a;
    for (var i = 1; i <= 8; i += 1) {
        let after = lead_at(v, f32(i) / 8.0);
        let ab = after - before;
        let p = clamp(dot(q - before, ab) / max(dot(ab, ab), 0.0001), 0.0, 1.0);
        if distance(q, before + ab * p) < 90.0 {
            return true;
        }
        before = after;
    }
    return false;
}

fn nearest(v: Vine, q: vec2<f32>, grown: f32) -> Near {
    var best = Near(1.0e6, 0.0, 0.0, vec2(0.0, -1.0));
    let lo = min(min(v.a, v.b), min(v.c, vec2(JOIN, 0.0))) - 40.0;
    let hi = max(max(v.a, v.b), max(v.c, vec2(JOIN, 0.0))) + 40.0;
    if all(q >= lo) && all(q <= hi) && by_lead(v, q) {
        let drawn = min(grown / v.lead, 1.0);
        var before = lead_at(v, 0.0);
        for (var i = 1; i <= STEPS; i += 1) {
            let after = lead_at(v, drawn * f32(i) / f32(STEPS));
            let ab = after - before;
            let size = max(length(ab), 0.0001);
            let p = clamp(dot(q - before, ab) / (size * size), 0.0, 1.0);
            let offset = q - before - ab * p;
            let d = length(offset);
            if d < best.distance {
                let normal = vec2(ab.y, -ab.x) / size;
                best = Near(d, dot(offset, normal), v.lead * drawn * (f32(i - 1) + p) / f32(STEPS), normal);
            }
            before = after;
        }
    }
    if grown <= v.lead {
        return best;
    }
    let straight = v.size.x - CORNER - JOIN;
    let bend = CORNER * PI / 2.0;
    let from_corner = q - vec2(v.size.x - CORNER, CORNER);
    var along: f32;
    if from_corner.x > 0.0 && from_corner.y < 0.0 {
        along = straight + CORNER * atan2(from_corner.x, -from_corner.y);
    } else if from_corner.y >= 0.0 && abs(q.x - v.size.x) < abs(q.y) {
        along = straight + bend + from_corner.y;
    } else {
        along = min(q.x - JOIN, straight);
    }
    along = clamp(along, 0.0, grown - v.lead);
    let rim = rim_at(v, along);
    let offset = q - rim.at;
    let slope = v.swing * TAU / TWINE * cos(along / TWINE * TAU + v.phase);
    let lean = inverseSqrt(1.0 + slope * slope);
    let aside = (dot(offset, rim.out) - twine(v, along)) * lean;
    // Past either end of the run the way along counts too.
    let past = dot(offset, vec2(-rim.out.y, rim.out.x));
    let d = length(vec2(aside, past));
    if d < best.distance {
        let normal = normalize(rim.out - vec2(-rim.out.y, rim.out.x) * slope);
        best = Near(d, aside, v.lead + along, normal);
    }
    return best;
}

fn radius_at(v: Vine, s: f32, behind: f32) -> f32 {
    let share = clamp(s / v.total, 0.0, 1.0);
    let taper = v.girth * (0.26 + 0.74 * pow(1.0 - share, 0.7));
    let flare = 1.0 + 0.9 * exp(-s / 60.0);
    let rough = 1.0 + 0.10 * sin(s * 0.061 + v.seed) + 0.07 * sin(s * 0.137 + v.seed * 3.0);
    return taper * flare * rough * (0.34 + 0.66 * smoothstep(0.0, 260.0, behind))
        * smoothstep(-2.0, 60.0, behind);
}

// Of its turns over the preview's edge, every other one passes behind.
fn hidden(v: Vine, s: f32, q: vec2<f32>) -> bool {
    let inside = all(q > vec2(0.0)) && all(q < v.size);
    let turns = (s - v.lead) / TWINE + v.phase / TAU - 0.25;
    return inside && s > v.lead - 60.0 && floor(turns) % 2.0 != 0.0;
}

fn bark(down: f32, across: f32) -> vec3<f32> {
    let stretch = 600.0;
    let y = 10.0 + stretch - abs((down % (2.0 * stretch)) - stretch);
    let texel = textureSampleLevel(image0, samp, vec2(60.0 + across * 1.6, y) / vec2(120.0, 620.0), 0.0);
    return to_srgb(texel.rgb / max(texel.a, 0.001));
}

fn draw_wood(dst: vec4<f32>, px: vec2<f32>, v: Vine, grown: f32, accent: vec3<f32>) -> vec4<f32> {
    let q = to_frame(v, px);
    let found = nearest(v, q, grown);
    if found.distance > 30.0 || hidden(v, found.s, q) {
        return dst;
    }
    let behind = grown - found.s;
    let r = radius_at(v, found.s, behind);
    let cover = clamp((r - found.distance) * u.scale + 0.5, 0.0, 1.0);
    if cover <= 0.0 {
        return dst;
    }
    let across = clamp(found.side / max(r, 0.01), -1.0, 1.0);
    let roundness = sqrt(max(0.0, 1.0 - across * across));
    let facing = dot(found.normal * across, turn(v, normalize(vec2(-0.45, -0.9))));
    let grain = bark(found.s + v.seed * 53.0, across * max(r, 5.0) * 1.15);
    var wood = grain * (0.55 + 0.68 * roundness + 0.36 * facing) * 0.62;
    wood = mix(wood, vec3(0.055, 0.04, 0.03), smoothstep(0.7, 1.0, abs(across)) * 0.6);
    let growing = 1.0 - smoothstep(0.97, 1.0, u.progress);
    let front = exp(-pow(behind / 90.0, 2.0)) * growing;
    let pulse = 0.5 + 0.5 * cos(TAU * (found.s / 1100.0 - u.age / 7.0));
    let ridge = dot(grain, vec3(0.2126, 0.7152, 0.0722));
    let lit = u.params[2].y * (1.0 - growing) * 0.55 * pow(pulse, 14.0);
    wood += accent * (front * 0.6 * roundness + lit * ridge * roundness);
    return over(dst, wood, cover * smoothstep(0.0, 26.0, found.s));
}

fn shadow(dst: vec4<f32>, px: vec2<f32>, v: Vine, grown: f32) -> vec4<f32> {
    let q = to_frame(v, px - vec2(2.0, 6.0));
    let found = nearest(v, q, grown);
    if found.distance > 30.0 || hidden(v, found.s, q) {
        return dst;
    }
    let r = radius_at(v, found.s, grown - found.s);
    let dark = 0.55 * smoothstep(20.0, 60.0, found.s) * smoothstep(0.0, 60.0, grown - found.s)
        * (1.0 - smoothstep(-2.0, 11.0, found.distance - r));
    return vec4(dst.rgb, max(dst.a, dark));
}

// A leaf from its stem at `at`, `size` long towards `angle`.
fn leaf(dst: vec4<f32>, px: vec2<f32>, at: vec2<f32>, angle: f32, size: f32, tone: f32) -> vec4<f32> {
    let p = px - at;
    if size < 0.5 || dot(p, p) > size * size * 1.3 {
        return dst;
    }
    let q = vec2(cos(angle) * p.x + sin(angle) * p.y, -sin(angle) * p.x + cos(angle) * p.y) / size;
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

fn draw_leaves(dst: vec4<f32>, px: vec2<f32>, v: Vine, grown: f32) -> vec4<f32> {
    let q = to_frame(v, px);
    let found = nearest(v, q, grown);
    if found.distance > 34.0 {
        return dst;
    }
    var out = dst;
    let nearby = i32(floor(found.s / LEAF_GAP));
    for (var i = nearby - 1; i <= nearby + 2; i += 1) {
        let n = v.seed * 3.0 + f32(i) * 11.0;
        let s = (f32(i) + 0.7 * hash(n)) * LEAF_GAP;
        let open = clamp((grown - s - 30.0) / 170.0, 0.0, 1.0);
        if s < 70.0 || s > v.total || open <= 0.0 {
            continue;
        }
        let at = place(v, s);
        let ahead = place(v, s + 4.0) - at;
        let way = atan2(ahead.y, ahead.x);
        // Mostly away from the preview, which they would cover.
        let hand = select(1.0, -1.0, hash(n + 5.0) < 0.72);
        if hidden(v, s, q) || (hand > 0.0 && s > v.lead && hidden(v, s, at + vec2(0.0, 1.0))) {
            continue;
        }
        var angle = way + hand * (0.7 + 0.6 * hash(n + 1.0));
        angle += u.params[2].y * 0.10 * sin(u.age * (0.7 + 0.5 * hash(n + 2.0)) + n);
        let spring = open * (1.0 + 0.35 * sin(PI * open) * open);
        let foot = at + vec2(cos(angle), sin(angle)) * 0.6 * radius_at(v, s, 1000.0);
        out = leaf(out, q, foot, angle, (13.0 + 10.0 * hash(n + 3.0)) * spring, hash(n + 4.0));
    }
    return out;
}

// Now and then a leaf lets go of the upper vine and drifts down.
fn falling(dst: vec4<f32>, px: vec2<f32>) -> vec4<f32> {
    let card = u.params[0];
    var out = dst;
    for (var i = 0; i < 7; i += 1) {
        let n = u.params[2].x + f32(i) * 23.0;
        let life = 9.0 + 5.0 * hash(n);
        let clock = (u.age - 1.5) / life + hash(n + 1.0) - 1.0;
        if clock < 0.0 {
            continue;
        }
        let turn_ = floor(clock);
        let t = clock - turn_;
        let from_x = mix(u.params[1].x + 120.0, card.x + card.z, hash(n + 2.0 + turn_ * 7.0));
        let at = vec2(from_x + 26.0 * sin(t * 13.0 + n) + 60.0 * t, card.y - 20.0 + t * (card.w + 200.0));
        let size = 15.0 * smoothstep(0.0, 0.06, t) * (1.0 - smoothstep(0.85, 1.0, t));
        if !(all(px > card.xy) && all(px < card.xy + card.zw)) {
            out = leaf(out, px, at, 1.2 * sin(t * 13.0 + n + 0.8) + 1.2, size, hash(n + 4.0));
        }
    }
    return out;
}

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let accent = to_srgb(u.params[3].rgb);
    let px = input.uv * u.size / u.scale;
    var out = vec4(0.0);
    for (var i = 0; i < VINES; i += 1) {
        let v = vine(i);
        out = shadow(out, px, v, u.progress * v.total);
    }
    for (var i = VINES - 1; i >= 0; i -= 1) {
        let v = vine(i);
        let grown = u.progress * v.total;
        out = draw_wood(out, px, v, grown, accent);
        out = draw_leaves(out, px, v, grown);
    }
    if u.params[2].y > 0.5 {
        out = falling(out, px);
    }
    if out.a <= 0.0001 {
        return vec4(0.0);
    }
    return vec4(to_linear(out.rgb / out.a) * out.a, out.a);
}
