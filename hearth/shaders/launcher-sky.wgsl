// The launcher's sky over the night of tree-scene.wgsl: the moon in its belt of stained
// glass, the planets of the filters, castles adrift in cloud, and a meteor. Transparent
// where there is none. Everything composites in sRGB and is converted to linear at the end.
// image0 sky clouds, image1 veil clouds (8x4 frames), image2 two castles above the ringed
// planet and the moon, image3 a cloud island and glass shards.
// progress 0 to 1 climbs from the tree; 1 to 2 flies from one planet to another.
// params[0] 1 to hold the clock still, the moon's phase, the planet flown from and the one
// flown to: an index of WORLDS, or -1 for the whole sky.
// params[1] how far the planets are along their orbits, in turns, this opening's dice, and
// how near the planet flown from was at the start.

const TAU: f32 = 6.28318530718;
const CLIMB: f32 = 1.12;

// Centre as fractions of the screen, radius as one of its height, kind.
// `planet-scopes` in (burl launcher planets) names them in this order.
const MOON: i32 = 0;
const RINGED: i32 = 1;
const COUNT: i32 = 7;
const WORLDS = array<vec3<f32>, 7>(
    vec3(0.715, 0.300, 0.150),
    vec3(0.125, 0.215, 0.096),
    vec3(0.045, 0.560, 0.046),
    vec3(0.300, 0.085, 0.034),
    vec3(0.930, 0.690, 0.054),
    vec3(0.520, 0.070, 0.022),
    vec3(0.965, 0.120, 0.030));

// params[0].x holds the clock still.
fn clock() -> f32 {
    return select(u.age, 0.0, u.params[0].x > 0.5);
}

fn to_srgb(c: vec3<f32>) -> vec3<f32> {
    return select(1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, c * 12.92, c <= vec3(0.0031308));
}

fn to_linear(c: vec3<f32>) -> vec3<f32> {
    return select(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, c <= vec3(0.04045));
}

// Premultiplied sRGB from a premultiplied linear texture.
fn texel(image: texture_2d<f32>, uv: vec2<f32>) -> vec4<f32> {
    let s = textureSampleLevel(image, samp, uv, 0.0);
    if s.a <= 0.0001 {
        return vec4(0.0);
    }
    return vec4(to_srgb(s.rgb / s.a) * s.a, s.a);
}

fn over(dst: vec4<f32>, src: vec4<f32>) -> vec4<f32> {
    return src + dst * (1.0 - src.a);
}

fn tinted(art: vec4<f32>, colour: vec3<f32>, amount: f32) -> vec4<f32> {
    return vec4(mix(art.rgb, colour * art.a, amount), art.a);
}

fn turn(v: vec2<f32>, a: f32) -> vec2<f32> {
    return vec2(v.x * cos(a) - v.y * sin(a), v.x * sin(a) + v.y * cos(a));
}

// Position of `p` inside a square sprite, 0..1 when it hits.
fn sprite(p: vec2<f32>, centre: vec2<f32>, side: f32, angle: f32) -> vec2<f32> {
    return turn(p - centre, -angle) / side + 0.5;
}

fn inside(q: vec2<f32>) -> bool {
    return all(q >= vec2(0.002)) && all(q <= vec2(0.998));
}

fn hash3(p: vec3<f32>) -> f32 {
    let q = fract(p * 0.1031);
    let r = q + dot(q, q.zyx + 31.32);
    return fract((r.x + r.y) * r.z);
}

fn noise(p: vec3<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let s = f * f * (3.0 - 2.0 * f);
    let e = vec2(0.0, 1.0);
    let low = mix(mix(hash3(i), hash3(i + e.yxx), s.x),
                  mix(hash3(i + e.xyx), hash3(i + e.yyx), s.x), s.y);
    let high = mix(mix(hash3(i + e.xxy), hash3(i + e.yxy), s.x),
                   mix(hash3(i + e.xyy), hash3(i + e.yyy), s.x), s.y);
    return mix(low, high, s.z);
}

fn fbm(p: vec3<f32>, octaves: i32) -> f32 {
    var sum = 0.0;
    var gain = 0.5;
    var q = p;
    for (var i = 0; i < octaves; i++) {
        sum += gain * noise(q);
        q = q.yzx * 2.03 + 7.1;
        gain *= 0.5;
    }
    return sum;
}

// Bright along the creases of the noise.
fn veins(p: vec3<f32>, octaves: i32) -> f32 {
    return 1.0 - abs(2.0 * fbm(p, octaves) / (1.0 - pow(0.5, f32(octaves))) - 1.0);
}

struct Flight {
    // The planet in view, -1 for none, and how near it is.
    world: i32,
    near: f32,
    zoom: f32,
    origin: vec2<f32>,
    centre: vec2<f32>,
}

fn climb() -> f32 {
    return clamp(u.progress, 0.0, 1.0);
}

// Where a planet rests: its place, its slow orbit, and a last stretch of it as the sky opens.
fn rest(i: i32, screen: vec2<f32>) -> vec2<f32> {
    let f = f32(i);
    let still = u.params[0].x > 0.5;
    let late = select(1.3 * exp(-1.5 * u.age), 0.0, still);
    let angle = TAU * u.params[1].x * (1.0 + 0.37 * f) + f * 2.4 - late;
    let reach = select(vec2(0.022, 0.026), vec2(0.004), i == MOON) * (1.0 + 2.2 * late);
    return (WORLDS[i].xy + reach * vec2(cos(angle), sin(angle))) * screen
        + u.camera.xy * 0.07 * (0.6 + 4.0 * WORLDS[i].z)
        - vec2(0.0, (1.0 - climb()) * screen.y * CLIMB * 0.86);
}

fn flight(screen: vec2<f32>) -> Flight {
    let a = i32(round(u.params[0].z));
    let b = i32(round(u.params[0].w));
    let t = clamp(u.progress - 1.0, 0.0, 1.0);
    var f: Flight;
    f.world = -1;
    f.zoom = 1.0;
    let held = u.params[1].z;
    // `flight-hold' in (burl launcher planets) follows the same path.
    if a >= 0 && a == b {
        f.world = a;
        f.near = mix(held, 1.0, t);
    } else if a >= 0 && (b < 0 || t < 0.5) {
        f.world = a;
        f.near = held * select(1.0 - 2.0 * t, 1.0 - t, b < 0);
    } else if b >= 0 {
        f.world = b;
        f.near = select(2.0 * t - 1.0, t, a < 0);
    }
    f.near *= climb();
    if f.world >= 0 {
        let full = select(0.47, 0.36, f.world == RINGED || f.world == MOON) / WORLDS[f.world].z;
        f.zoom = pow(full, f.near);
        f.origin = rest(f.world, screen);
        // Even in the zoom's own time, the way a camera closes in.
        f.centre = mix(f.origin, screen * vec2(0.875, 0.33), (f.zoom - 1.0) / (full - 1.0));
    }
    return f;
}

// Where the flight carries a point; `nearness` 1 moves with the planet in view, more
// overtakes it, less stays behind.
fn carried(f: Flight, p: vec2<f32>, nearness: f32) -> vec2<f32> {
    if f.world < 0 {
        return p;
    }
    return f.centre + (p - f.origin) * pow(f.zoom, nearness);
}

// The backdrop only leans towards the flight.
fn leaned(f: Flight, p: vec2<f32>, screen: vec2<f32>, nearness: f32) -> vec2<f32> {
    if f.world < 0 {
        return p;
    }
    let away = p - vec2(0.62, 0.4) * screen;
    return p + (f.centre - f.origin) * 0.10 * nearness + away * 0.42 * nearness * f.near;
}

struct Surface {
    colour: vec3<f32>,
    glow: vec3<f32>,
    // Light of its own, seen on the dark side.
    ember: vec3<f32>,
}

// `n` is the point on the unit ball, `px` a pixel's size there.
fn surface(kind: i32, n: vec3<f32>, detail: i32, px: f32) -> Surface {
    var s: Surface;
    s.ember = vec3(0.0);
    switch kind {
        case 2: {
            // Sea under torn cloud.
            let land = smoothstep(0.50, 0.58, fbm(n * 2.1 + 3.0, detail));
            let sea = mix(vec3(0.02, 0.13, 0.25), vec3(0.07, 0.42, 0.52),
                          fbm(n * 5.0, detail));
            let cloud = smoothstep(0.50, 0.72, fbm(vec3(n.x * 2.4, n.y * 5.2, n.z * 2.4) + 11.0,
                                                   detail));
            s.colour = mix(mix(sea, vec3(0.22, 0.38, 0.26), land), vec3(0.88, 0.95, 0.98),
                           cloud * 0.8);
            s.glow = vec3(0.33, 0.78, 0.92);
        }
        case 3: {
            // Storm bands, folded where they meet.
            let fold = fbm(n * 3.2, detail) - 0.5;
            let band = n.y * 13.0 + fold * 3.0;
            let tone = 0.5 + 0.5 * sin(band);
            let fine = 0.5 + 0.5 * sin(band * 3.7 + fold * 9.0);
            s.colour = mix(mix(vec3(0.34, 0.13, 0.25), vec3(0.78, 0.52, 0.48), tone),
                           vec3(0.93, 0.78, 0.66), 0.34 * fine * tone);
            let eye = length((n - normalize(vec3(0.35, -0.32, 0.88))) * vec3(1.0, 1.9, 1.0));
            s.colour = mix(s.colour, vec3(0.62, 0.13, 0.22), 1.0 - smoothstep(0.12, 0.24, eye));
            s.glow = vec3(0.98, 0.56, 0.62);
        }
        case 4: {
            // Forest with roots of light.
            let height = fbm(n * 3.1, detail);
            let root = pow(veins(n * 2.3 + 5.0, detail), 14.0);
            s.colour = mix(vec3(0.04, 0.12, 0.11), vec3(0.20, 0.34, 0.18),
                           smoothstep(0.3, 0.66, height));
            s.ember = vec3(0.93, 0.80, 0.42) * root * 0.8;
            s.glow = vec3(0.46, 0.72, 0.46);
        }
        case 5: {
            // Ice, cracked.
            let crack = pow(veins(n * 3.4, detail), 22.0);
            s.colour = mix(vec3(0.26, 0.36, 0.56), vec3(0.76, 0.83, 0.95), fbm(n * 2.6, detail));
            s.colour = mix(s.colour, vec3(0.12, 0.20, 0.42), crack * 0.8);
            s.glow = vec3(0.72, 0.82, 1.0);
        }
        default: {
            // Engraved brass: a graticule, finer lines between its lines and an ecliptic.
            let grain = fbm(n * 6.0, detail);
            let lat = asin(clamp(n.y, -1.0, 1.0)) / TAU * 24.0;
            let lon = atan2(n.x, n.z) / TAU * 24.0;
            let soft = max(px * 24.0 / TAU, 0.006);
            let squeeze = 1.0 / max(0.12, cos(lat / 24.0 * TAU));
            let across = vec2(lat, lon);
            let widths = vec2(1.0, squeeze) * soft * 1.6;
            let bold = 1.0 - smoothstep(vec2(0.0), widths + 0.012,
                                        abs(fract(across + 0.5) - 0.5));
            let fine = 1.0 - smoothstep(vec2(0.0), widths * 4.0,
                                        abs(fract(across * 4.0 + 0.5) - 0.5));
            let ring = abs(dot(n, normalize(vec3(0.38, 0.9, 0.2)))) * 24.0 / TAU;
            let ecliptic = 1.0 - smoothstep(0.0, soft * 1.6 + 0.02, abs(ring - 0.16));
            let line = max(max(max(bold.x, bold.y), ecliptic),
                           max(fine.x, fine.y) * 0.30 * clamp(0.04 / soft, 0.0, 1.0));
            s.colour = mix(vec3(0.15, 0.10, 0.07), vec3(0.44, 0.31, 0.15), grain);
            s.colour = mix(s.colour, vec3(0.90, 0.74, 0.44), line * 0.8);
            s.ember = vec3(0.90, 0.62, 0.26) * line * 0.18;
            s.glow = vec3(0.96, 0.76, 0.42);
        }
    }
    return s;
}

const SUN = vec3<f32>(-0.62, -0.42, 0.66);

// A lit ball, `p` in its radii.
fn ball(kind: i32, p: vec2<f32>, radius: f32, moon_side: vec2<f32>, dim: f32) -> vec4<f32> {
    let r = length(p);
    if r > 1.6 {
        return vec4(0.0);
    }
    let px = 1.0 / radius;
    let z = sqrt(max(0.0, 1.0 - r * r));
    let normal = vec3(p, z);
    let still = u.params[0].x > 0.5;
    let spin = clock() * 0.035 + u.params[1].x * TAU + f32(kind)
        - select(2.4 * exp(-1.4 * u.age), 0.0, still);
    let tilt = 0.32 * sin(f32(kind) * 2.1);
    let q = turn(p, tilt);
    let around = turn(vec2(q.x, z), spin);
    let detail = select(select(3, 4, radius > 60.0), 6, radius > 160.0);
    let s = surface(kind, vec3(around.x, q.y, around.y), detail, px);

    let sun = dot(normal, normalize(SUN));
    let day = smoothstep(-0.12, 0.75, sun);
    let rim = pow(1.0 - z, 2.6);
    var rgb = s.colour * (0.05 + 1.05 * day) + s.ember * (1.0 - 0.7 * day);
    rgb += s.glow * rim * (0.10 + 0.75 * smoothstep(-0.35, 0.6, sun));
    // The red moon lights the side towards it.
    rgb += vec3(0.62, 0.10, 0.16) * rim * 0.8 * max(0.0, dot(p, moon_side));
    let disc = clamp((1.0 - r) / px + 0.5, 0.0, 1.0);
    let lit = 0.25 + 0.75 * smoothstep(-0.9, 0.9, dot(p / max(r, 0.001), normalize(SUN.xy)));
    let air = pow(clamp((1.6 - r) / 0.6, 0.0, 1.0), 3.8) * 0.24 * lit * (1.0 - disc);
    return vec4(min(rgb, vec3(1.0)) * disc + s.glow * air, disc + air * 0.6)
        * vec4(vec3(dim), 1.0);
}

fn stroke(distance: f32, px: f32) -> f32 {
    return clamp(1.0 - abs(distance) / px, 0.0, 1.0);
}

// A celestial seal in units of the moon's diameter; `px` is one pixel.
fn seal(p: vec2<f32>, diameter: f32, rotation: f32, px: f32) -> f32 {
    let q = turn(p, -rotation);
    let r = length(q);
    var cover = 0.0;
    var rings = array<f32, 3>(0.98, 0.88, 0.65);
    for (var i = 0; i < 3; i++) {
        cover = max(cover, 0.55 * stroke(r - diameter * rings[i] * 0.5, px));
    }
    for (var i = 0; i < 12; i++) {
        let angle = f32(i) * TAU / 12.0;
        let rel = turn(q - vec2(cos(angle), sin(angle)) * diameter * 0.465, -angle);
        let extent = vec2(select(1.5, 3.5, i % 3 == 0) * px, 0.5 * px);
        if all(abs(rel) <= extent + vec2(0.5 * px)) {
            cover = 1.0;
        }
    }
    let diamond = (abs(q.x) + abs(q.y) - diameter * 0.48 * 0.70711) * 0.70711;
    return max(cover, 0.5 * stroke(diamond, px));
}

fn moon_art(uv: vec2<f32>, phase: f32, ritual: f32) -> vec4<f32> {
    let art = texel(image2, (uv + vec2(1.0)) * 0.5);
    // The painted disc occupies 80% of the sprite; the corona stays emissive.
    let p = (uv - vec2(0.5, 0.485)) / 0.4;
    let radius = length(p);
    let normal = vec3(p.x, -p.y, sqrt(max(0.0, 1.0 - dot(p, p))));
    let angle = phase * TAU;
    let day = smoothstep(-0.025, 0.055, dot(normal, vec3(sin(angle), 0.0, -cos(angle))));
    let disc = 1.0 - smoothstep(0.96, 1.015, radius);
    let shade = mix(vec3(0.16, 0.12, 0.24), vec3(1.0), day) * (0.45 + 0.55 * normal.z);
    let gold = smoothstep(0.04, 0.2, art.g - art.b) * smoothstep(0.15, 0.55, art.g);
    let sweep = pow(0.5 + 0.5 * cos(atan2(p.y, p.x) - ritual), 10.0);
    let breath = 0.5 + 0.5 * sin(ritual * 8.0);
    var rgb = art.rgb * mix(vec3(1.12 + breath * 0.22), shade, disc);
    rgb += vec3(1.0, 0.62, 0.2) * gold * (0.3 + sweep * 0.85) * disc;
    return vec4(min(rgb, vec3(art.a)), art.a);
}

// Shards of the belt round the moon, `front` those on this side of it.
fn belt(dst: vec4<f32>, p: vec2<f32>, radius: f32, front: bool, dim: f32) -> vec4<f32> {
    if length(p) > 2.5 {
        return dst;
    }
    let t = clock();
    let still = u.params[0].x > 0.5;
    let rush = select(2.0 * exp(-1.3 * u.age), 0.0, still);
    var colour = dst;
    for (var i = 0; i < 8; i++) {
        let f = f32(i);
        let angle = f * TAU / 8.0 + 0.35 * sin(f * 5.3) + t * 0.045 + u.params[1].y * TAU - rush;
        let depth = sin(angle);
        if (depth > 0.0) != front {
            continue;
        }
        let lane = 1.0 + 0.09 * sin(f * 2.7);
        let at = turn(vec2(cos(angle) * 1.64, depth * 0.44) * lane, -0.30);
        let side = 0.40 * (1.0 + 0.34 * depth) * (0.8 + 0.2 * f32(i % 3));
        // It tumbles: seen edge on it narrows, and flashes as it faces the light.
        let tumble = t * (0.22 + 0.03 * f) + f * 1.9;
        let face = cos(tumble);
        var q = turn(p - at, -(f * 0.65 + 0.25 * sin(t * 0.11 + f))) / side;
        q.x /= select(-1.0, 1.0, face >= 0.0) * max(abs(face), 0.42);
        q += 0.5;
        if !inside(q) {
            continue;
        }
        let cell = vec2(1024.0 + f32(i % 4) * 256.0, f32(i / 4) * 256.0);
        // The sheets have no mipmaps, and these are drawn small.
        var art = vec4(0.0);
        let step = 0.25 / (side * radius) * 256.0;
        for (var k = 0; k < 4; k++) {
            let nudge = (vec2(f32(k % 2), f32(k / 2)) * 2.0 - 1.0) * step;
            let at = clamp(q * 256.0 + nudge, vec2(1.0), vec2(255.0));
            art += texel(image3, (cell + at) / vec2(2048.0, 1024.0)) * 0.25;
        }
        let light = 0.55 + 0.35 * abs(face) + 0.7 * pow(abs(cos(tumble - 0.5)), 24.0);
        art = vec4(min(art.rgb * light, vec3(art.a)), art.a);
        colour = over(colour, tinted(art, vec3(0.20, 0.07, 0.13), 0.42 - 0.30 * depth) * dim);
    }
    return colour;
}

fn moon(dst: vec4<f32>, screen_p: vec2<f32>, centre: vec2<f32>, radius: f32,
        dim: f32) -> vec4<f32> {
    // The painted disc is 80% of its sprite.
    let diameter = radius * 2.5;
    let p = (screen_p - centre) / diameter;
    let reach = length(p) / 1.55;
    if reach > 1.0 {
        return dst;
    }
    let phase = u.params[0].y;
    let ritual = fract(clock() / 48.0) * TAU;
    let glow = 0.5 + 0.5 * sin(ritual * 8.0);
    let lit = (1.0 - cos(phase * TAU)) / 2.0;
    let px = 1.0 / diameter;
    var sum = dst;
    let halo = (0.75 * pow(1.0 - reach, 2.2) + 0.25 * exp(-9.0 * reach * reach))
        * (0.22 + lit * 0.14 + glow * 0.06);
    sum = over(sum, vec4(vec3(0.678, 0.231, 0.345) * halo, halo) * dim);
    let belted = (screen_p - centre) / radius;
    sum = belt(sum, belted, radius, false, dim);
    let outer = seal(p, 1.08, radians(15.0) + ritual, px) * (0.42 + glow * 0.16) * dim;
    sum = over(sum, vec4(vec3(0.929, 0.667, 0.475) * outer, outer));
    let uv = p + vec2(0.5, 0.485);
    if inside(uv) {
        sum = over(sum, moon_art(uv, phase, ritual) * vec4(vec3(dim), 1.0));
    }
    let inner = seal(p, 0.76, -ritual * 2.0, px) * (0.18 + glow * 0.16) * dim;
    sum = over(sum, vec4(vec3(1.0, 0.824, 0.557) * inner, inner));
    return belt(sum, belted, radius, true, dim);
}

// The painted ringed planet; its disc is 38% of the sprite across.
fn ringed(dst: vec4<f32>, p: vec2<f32>, centre: vec2<f32>, radius: f32, dim: f32) -> vec4<f32> {
    let t = clock();
    let q = sprite(p, centre, radius / 0.385, -0.42 + 0.05 * sin(TAU * t / 140.0))
        + vec2(0.02, 0.033);
    let r = length(p - centre) / radius;
    let air = pow(clamp((1.7 - r) / 0.7, 0.0, 1.0), 3.4) * 0.17 * step(0.94, r);
    var sum = over(dst, vec4(vec3(0.50, 0.34, 0.95) * air, air * 0.6) * dim);
    if inside(q) {
        var art = texel(image2, (q + vec2(0.0, 1.0)) * 0.5);
        let ball = (p - centre) / radius;
        let z = sqrt(max(0.0, 1.0 - dot(ball, ball)));
        let sun = dot(vec3(ball, z), normalize(SUN));
        let shade = select(1.0, 0.42 + 0.75 * smoothstep(-0.2, 0.8, sun), r < 1.0);
        art = vec4(min(art.rgb * shade * dim, vec3(art.a)), art.a);
        sum = over(sum, art);
    }
    return sum;
}

fn worlds(p: vec2<f32>, screen: vec2<f32>, f: Flight) -> vec4<f32> {
    var sum = vec4(0.0);
    let red = carried(f, rest(MOON, screen), select(0.86, 1.0, f.world == MOON));
    // Farther ones first, the one in view last.
    for (var k = 0; k < COUNT; k++) {
        var i = COUNT - 1 - k;
        if f.world >= 0 {
            // The world in view trades places with the last drawn.
            i = select(select(i, f.world, i == 0), 0, i == f.world);
        }
        let own = i == f.world;
        let centre = select(carried(f, rest(i, screen), 0.86), f.centre, own);
        let radius = WORLDS[i].z * screen.y * pow(f.zoom, select(0.55, 1.0, own))
            * select(pow(max(u.camera.z, 0.01), 0.10), 1.0, u.camera.z <= 0.0);
        let dim = select(1.0, 1.0 - 0.45 * f.near, own);
        if length(p - centre) > radius * 4.2 {
            continue;
        }
        if i == MOON {
            sum = moon(sum, p, centre, radius, dim);
        } else if i == RINGED {
            sum = ringed(sum, p, centre, radius, dim);
        } else {
            sum = over(sum, ball(i, (p - centre) / radius, radius,
                                 normalize(red - centre + vec2(0.001)), dim));
        }
    }
    return sum;
}

const NIGHT = vec3<f32>(0.125, 0.125, 0.205);

// How far above its place a cloud or castle waits at the foot of the climb, in heights:
// out of the frame, the nearer the faster down.
fn above(near: f32) -> f32 {
    return (1.0 - climb()) * (1.48 + 0.12 * near);
}

// A floating castle, hazier the farther off, its rock sunk in cloud.
fn castle(dst: vec4<f32>, p: vec2<f32>, screen: vec2<f32>, f: Flight, cell: f32, at: vec2<f32>,
          size: f32, mirror: bool, haze: f32) -> vec4<f32> {
    let t = clock();
    let near = 1.0 - haze;
    let bob = vec2(0.004 * sin(TAU * t / 71.0 + haze * 9.0), 0.007 * sin(TAU * t / 53.0 + haze * 5.0));
    let home = (at + bob) * screen + u.camera.xy * (0.05 + 0.20 * near)
        - vec2(0.0, screen.y * above(near));
    let side = screen.y * size * (1.0 + 0.5 * near * f.near);
    var q = sprite(p, leaned(f, home, screen, 0.4 + near), side,
                   0.018 * sin(TAU * t / 61.0 + haze * 7.0));
    if !inside(q) {
        return dst;
    }
    let low = q.y;
    q.x = select(q.x, 1.0 - q.x, mirror);
    var art = texel(image2, (q + vec2(cell, 0.0)) * 0.5);
    // Moonlight from above, dusk gathering under it.
    let shade = 1.05 - 0.55 * smoothstep(0.45, 1.0, low);
    art = vec4(min(art.rgb * shade, vec3(art.a)), art.a);
    return over(dst, tinted(art, NIGHT, haze + 0.25 * smoothstep(0.6, 1.0, low)));
}

fn cloud_bank(dst: vec4<f32>, p: vec2<f32>, screen: vec2<f32>, f: Flight, cell: i32,
              at: vec2<f32>, span: f32, haze: f32, opacity: f32) -> vec4<f32> {
    let t = clock();
    let near = 1.0 - haze;
    let odd = cell % 2 == 1;
    let period = 46.0 + f32(cell) * 5.3;
    let direction = select(1.0, -1.0, odd);
    let drift = vec2(-direction * 0.016 * cos(TAU * t / period),
                     0.012 * cos(TAU * t / (period * 0.8)));
    let side = screen.x * span * (1.0 - 0.03 * cos(TAU * t * 2.0 / period));
    let home = (at + drift) * screen + u.camera.xy * (0.05 + 0.22 * near)
        - vec2(0.0, screen.y * above(near));
    var q = sprite(p, leaned(f, home, screen, 0.4 + near), side * (1.0 + 0.4 * near * f.near),
                   select(-0.10, 0.12, odd));
    if !inside(q) {
        return dst;
    }
    q.x = select(q.x, 1.0 - q.x, odd);
    let art = texel(image3, q * vec2(0.5, 1.0));
    return over(dst, tinted(art, NIGHT, haze) * opacity);
}

fn cloud_frame(image: texture_2d<f32>, index: i32, uv: vec2<f32>) -> vec4<f32> {
    let tile = vec2(f32(index % 8), f32(index / 8));
    return texel(image, (tile + clamp(uv, vec2(0.002), vec2(0.998))) / vec2(8.0, 4.0));
}

fn spectral(dst: vec4<f32>, image: texture_2d<f32>, uv: vec2<f32>, period: f32, density: f32,
            opacity: f32) -> vec4<f32> {
    if any(uv < vec2(0.0)) || any(uv > vec2(1.0)) || opacity <= 0.0 {
        return dst;
    }
    let position = fract(clock() / period) * 32.0;
    let index = i32(floor(position)) % 32;
    var cloud = mix(cloud_frame(image, index, uv), cloud_frame(image, (index + 1) % 32, uv),
                    fract(position));
    cloud *= min(density, 1.0 / max(cloud.a, 0.0001));
    return over(dst, cloud * opacity);
}

fn meteor(dst: vec4<f32>, p: vec2<f32>, screen: vec2<f32>) -> vec4<f32> {
    // It falls once the climb is over.
    let t = (clock() - 0.65) / 0.75;
    if t < 0.0 || t > 1.0 {
        return dst;
    }
    let dice = u.params[1].y;
    let flip = dice > 0.5;
    let high = 0.06 + 0.22 * fract(dice * 7.3);
    var start = vec2(0.10 + 0.2 * fract(dice * 3.1), high);
    var finish = start + vec2(0.46, 0.12 + 0.12 * fract(dice * 5.7));
    if flip {
        start.x = 1.0 - start.x;
        finish.x = 1.0 - finish.x;
    }
    start *= screen;
    finish *= screen;
    let head = mix(start, finish, t);
    let back = -normalize(finish - start);
    // The tail grows out of the head and burns away behind it.
    let span = screen.y * 0.16 * sin(t * 0.5 * TAU) + 1.0;
    let rel = p - head;
    let along = dot(rel, back);
    let across = abs(rel.x * back.y - rel.y * back.x);
    let fade = smoothstep(0.0, 0.2, t) * (1.0 - smoothstep(0.55, 1.0, t));
    let tail = clamp(1.0 - along / span, 0.0, 1.0) * step(0.0, along);
    let core = tail * tail * clamp(1.6 * tail + 0.4 - across, 0.0, 1.0);
    let glow = 0.5 * exp(-dot(rel, rel) / 14.0);
    let alpha = clamp(0.6 * core + glow, 0.0, 1.0) * fade;
    return over(dst, vec4(vec3(0.953, 0.906, 0.788) * alpha, alpha));
}

@fragment
fn fragment(in: VertexOut) -> @location(0) vec4<f32> {
    let screen = u.size / u.scale;
    let p = in.uv * screen;
    let f = flight(screen);
    let arrived = climb();
    let lift = vec2(0.0, (1.0 - arrived) * 0.35);

    var c = spectral(vec4(0.0), image0, in.uv + lift, 60.0, 1.25, 0.26 * arrived);
    c = meteor(c, p, screen);
    c = over(c, worlds(p, screen, f));
    c = cloud_bank(c, p, screen, f, 0, vec2(0.06, 0.93), 0.52, 0.66, 0.9);
    c = cloud_bank(c, p, screen, f, 1, vec2(0.96, 0.95), 0.44, 0.70, 0.9);
    c = castle(c, p, screen, f, 0.0, vec2(0.895, 0.865), 0.17, true, 0.55);
    c = castle(c, p, screen, f, 0.0, vec2(0.105, 0.80), 0.34, false, 0.24);
    c = spectral(c, image1, (in.uv + lift - vec2(-0.08, 0.18)) / vec2(1.16, 1.0), 48.0, 1.35,
                 0.22 * arrived);
    c = cloud_bank(c, p, screen, f, 2, vec2(0.075, 1.075), 0.50, 0.34, 1.0);
    c = cloud_bank(c, p, screen, f, 3, vec2(0.925, 1.085), 0.46, 0.40, 1.0);

    if c.a <= 0.0001 {
        return vec4(0.0);
    }
    return vec4(to_linear(clamp(c.rgb / c.a, vec3(0.0), vec3(1.0))) * c.a, c.a);
}
