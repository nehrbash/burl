// A limb of the world tree that takes hold of the open book: the painted bough bent round
// one corner of it, with leaves on its twigs and sap running out along it.
// Composites in sRGB, as the art was painted, and is converted to linear once at the end.
// image0 is the painted limb, image1 how far along its growth each part of it comes.
// params[0] where it leaves the tree, x and y, then the corner it turns.
// params[1] where it ends, x and y, the radius of its turn and the painting's height.
// params[2] seed, 1 or -1 when upside down, how far it has grown and 1 to move.
// params[3] accent (linear), and 1 or -1 for the side the page is on.

const PI: f32 = 3.14159265359;
// The painted limb's own middle, down from the top of the painting.
const SPINE: f32 = 0.55;
// Where the painting is entered, past the flare at its base.
const FROM: f32 = 0.23;
const TWIGS: i32 = 44;
// The twigs' ends in bough.png, and their directions; as in limb.wgsl.
var<private> TWIG: array<vec3<f32>, 44> = array<vec3<f32>, 44>(
    vec3(0.409, 0.059, -0.74), vec3(0.373, 0.072, -1.37), vec3(0.408, 0.094, -0.08),
    vec3(0.442, 0.121, -1.18), vec3(0.478, 0.136, -1.00), vec3(0.458, 0.176, 0.30),
    vec3(0.299, 0.153, -2.21), vec3(0.314, 0.156, -0.96), vec3(0.493, 0.171, -0.17),
    vec3(0.491, 0.191, 0.50), vec3(0.329, 0.210, -0.46), vec3(0.411, 0.260, -1.18),
    vec3(0.393, 0.329, 0.11), vec3(0.880, 0.285, -1.14), vec3(0.846, 0.297, -1.74),
    vec3(0.891, 0.297, -0.32), vec3(0.455, 0.334, -0.53), vec3(0.692, 0.344, -0.63),
    vec3(0.642, 0.359, -1.33), vec3(0.973, 0.371, -0.67), vec3(0.941, 0.389, -1.25),
    vec3(0.696, 0.396, 0.00), vec3(0.978, 0.423, 0.08), vec3(0.475, 0.428, 0.17),
    vec3(0.980, 0.554, -0.17), vec3(0.975, 0.614, 0.88), vec3(0.889, 0.651, -0.32),
    vec3(0.882, 0.673, 0.46), vec3(0.514, 0.686, -0.39), vec3(0.897, 0.728, -0.24),
    vec3(0.837, 0.755, 1.65), vec3(0.920, 0.757, -0.08), vec3(0.858, 0.767, 1.41),
    vec3(0.580, 0.795, -0.84), vec3(0.595, 0.809, -0.17), vec3(0.915, 0.817, 1.04),
    vec3(0.633, 0.849, -0.50), vec3(0.437, 0.851, 1.89), vec3(0.497, 0.871, -0.08),
    vec3(0.633, 0.899, 0.17), vec3(0.526, 0.908, 1.74), vec3(0.573, 0.908, -0.08),
    vec3(0.481, 0.936, 1.49), vec3(0.639, 0.938, 1.04));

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

// Its course: straight to the corner, an arc round it, and straight on.
struct Course {
    out: vec2<f32>,     // directions before and after the turn
    on: vec2<f32>,
    a: vec2<f32>,       // where the turn starts and ends
    b: vec2<f32>,
    side: f32,          // 1 when it turns clockwise
    radius: f32,
    first: f32,         // lengths of the three parts
    arc: f32,
    last: f32,
}

fn course() -> Course {
    var c: Course;
    let from_ = u.params[0].xy;
    let corner = u.params[0].zw;
    let to = u.params[1].xy;
    c.out = normalize(corner - from_);
    c.on = normalize(to - corner);
    c.side = sign(c.out.x * c.on.y - c.out.y * c.on.x);
    c.radius = u.params[1].z;
    let turn = acos(clamp(dot(c.out, c.on), -1.0, 1.0));
    let reach = c.radius * tan(turn * 0.5);
    c.a = corner - c.out * reach;
    c.b = corner + c.on * reach;
    c.first = length(c.a - from_);
    c.arc = c.radius * turn;
    c.last = length(to - c.b);
    return c;
}

fn across(d: vec2<f32>, v: vec2<f32>) -> f32 {
    return d.x * v.y - d.y * v.x;
}

fn wander(s: f32) -> f32 {
    let seed = u.params[2].x;
    return 7.0 * sin(s / 118.0 + seed) + 3.0 * sin(s / 47.0 + seed * 2.0);
}

// How far along the course P lies, and how far to the right of it.
fn along(c: Course, p: vec2<f32>) -> vec2<f32> {
    let before = p - c.a;
    let after = p - c.b;
    var best = vec2(0.0, 1e6);
    if dot(before, c.out) <= 0.0 {
        best = vec2(c.first + dot(before, c.out), across(c.out, before));
    }
    if dot(after, c.on) >= 0.0 && abs(across(c.on, after)) < abs(best.y) {
        best = vec2(c.first + c.arc + dot(after, c.on), across(c.on, after));
    }
    if dot(before, c.out) > 0.0 && dot(after, c.on) < 0.0 {
        let hub = c.a + vec2(-c.out.y, c.out.x) * c.side * c.radius;
        let v = p - hub;
        let away = c.side * (c.radius - length(v));
        if abs(away) < abs(best.y) {
            let from_ = c.a - hub;
            let angle = acos(clamp(dot(normalize(v), normalize(from_)), -1.0, 1.0));
            best = vec2(c.first + angle * c.radius, away);
        }
    }
    return vec2(best.x, best.y - wander(best.x));
}

// The point S along the course, and the angle it runs at there.
fn place(c: Course, s: f32) -> vec3<f32> {
    var at = c.a + c.out * (s - c.first);
    var way = c.out;
    if s > c.first + c.arc {
        at = c.b + c.on * (s - c.first - c.arc);
        way = c.on;
    } else if s > c.first {
        let angle = (s - c.first) / c.radius * c.side;
        let hub = c.a + vec2(-c.out.y, c.out.x) * c.side * c.radius;
        let v = c.a - hub;
        at = hub + vec2(v.x * cos(angle) - v.y * sin(angle), v.x * sin(angle) + v.y * cos(angle));
        way = vec2(c.out.x * cos(angle) - c.out.y * sin(angle),
                   c.out.x * sin(angle) + c.out.y * cos(angle));
    }
    return vec3(at + vec2(-way.y, way.x) * wander(s), atan2(way.y, way.x));
}

fn total(c: Course) -> f32 {
    return c.first + c.arc + c.last;
}

// How far a part `out` from the limb's middle swings; the limb itself holds the book.
fn sway(x: f32, out: f32) -> f32 {
    let seed = u.params[2].x;
    let gust = sin(u.age * 0.9 + seed + x * 4.0) + 0.5 * sin(u.age * 1.7 + seed * 2.0 + x * 9.0);
    return u.params[2].w * gust * 4.0 * smoothstep(0.08, 0.5, abs(out));
}

// How thick the limb has grown at X of the painting: a thin shoot at its growing end.
fn girth(x: f32) -> f32 {
    let behind = 1.12 * u.params[2].z - x;
    let grown_up = smoothstep(0.85, 1.0, u.params[2].z);
    return mix(mix(0.10, 1.0, smoothstep(0.0, 0.50, behind)), 1.0, grown_up);
}

// Where in the painting a point S along and ASIDE from the course is.
fn painted(c: Course, at: vec2<f32>) -> vec2<f32> {
    let high = u.params[1].w;
    let x = FROM + at.x / total(c) * (1.0 - FROM);
    return vec2(x, SPINE + u.params[2].y * (at.y - sway(x, at.y / high)) / (high * girth(x)));
}

fn inside(uv: vec2<f32>) -> bool {
    return all(uv > vec2(FROM, 0.01)) && all(uv < vec2(0.985, 0.99));
}

fn grown(uv: vec2<f32>, front: f32) -> f32 {
    let texel = textureSampleLevel(image1, samp, uv, 0.0);
    let when = select(1.0, to_srgb(texel.rgb / max(texel.a, 0.001)).r, texel.a > 0.5);
    return front - when;
}

// Twigs over the page fade before they reach its writing.
fn clear_of_page(aside: f32) -> f32 {
    return 1.0 - smoothstep(20.0, 36.0, aside * u.params[3].w);
}

fn leaf(dst: vec4<f32>, px: vec2<f32>, at: vec2<f32>, angle: f32, size: f32, tone: f32) -> vec4<f32> {
    let p = px - at;
    if size < 0.5 || dot(p, p) > size * size * 1.3 {
        return dst;
    }
    let q = vec2(cos(angle) * p.x + sin(angle) * p.y, -sin(angle) * p.x + cos(angle) * p.y) / size;
    let bend = q.y - 0.10 * sin(PI * q.x);
    let half_width = 0.25 * pow(max(0.0, sin(PI * pow(clamp(q.x, 0.0, 1.0), 0.72))), 0.85);
    let within = select(-1.0, half_width - abs(bend), q.x > 0.0 && q.x < 1.0);
    let cover = clamp(within * size * u.scale + 0.5, 0.0, 1.0);
    if cover <= 0.0 {
        return dst;
    }
    // Gilded, like the lines in the tree's bark.
    let deep = mix(vec3(0.20, 0.16, 0.13), vec3(0.30, 0.21, 0.11), tone);
    let pale = mix(vec3(0.52, 0.42, 0.26), vec3(0.74, 0.58, 0.32), tone);
    var colour = mix(deep, pale, clamp(0.35 + 0.35 * q.x - bend * 1.6, 0.0, 1.0));
    colour = mix(colour, pale * 1.25, smoothstep(0.035, 0.0, abs(bend)) * 0.7);
    colour = mix(colour, deep * 0.45, smoothstep(0.05, 0.0, within) * 0.65);
    return over(dst, colour, cover);
}

fn draw_leaves(c: Course, dst: vec4<f32>, px: vec2<f32>, uv: vec2<f32>, front: f32) -> vec4<f32> {
    var out = dst;
    let stretch = vec2(total(c) / (1.0 - FROM), u.params[1].w);
    for (var i = 0; i < TWIGS; i += 1) {
        let twig = TWIG[i];
        let near = abs(twig.xy - uv) * stretch * vec2(1.0, girth(twig.x));
        if near.x > 40.0 || near.y > 40.0 {
            continue;
        }
        let open = clamp((front - twig.x - 0.04) / 0.2, 0.0, 1.0);
        let off = u.params[2].y * (twig.y - SPINE);
        let aside = off * u.params[1].w * girth(twig.x) + sway(twig.x, off);
        let size = open * (1.0 + 0.35 * sin(PI * open)) * clear_of_page(aside + 14.0 * u.params[3].w);
        if size <= 0.0 {
            continue;
        }
        let stem = place(c, (twig.x - FROM) * stretch.x);
        let at = stem.xy + vec2(-sin(stem.z), cos(stem.z)) * aside;
        let n = u.params[2].x * 3.0 + f32(i) * 11.0;
        for (var j = 0; j < 2; j += 1) {
            let m = n + f32(j) * 5.0;
            if j == 1 && hash(m) < 0.45 {
                continue;
            }
            var angle = u.params[2].y * twig.z + stem.z + (hash(m + 1.0) - 0.5) + f32(j) * 1.2 - 0.5;
            angle += 0.16 * u.params[2].w * sin(u.age * (0.9 + 0.8 * hash(m + 2.0)) + m);
            out = leaf(out, px, at, angle, (10.0 + 7.0 * hash(m + 3.0)) * size, hash(m + 4.0));
        }
    }
    return out;
}

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let front = 1.12 * u.params[2].z;
    if front <= 0.0 {
        return vec4(0.0);
    }
    let accent = to_srgb(u.params[3].rgb);
    let px = input.uv * u.size / u.scale;
    let c = course();
    let at = along(c, px);
    let uv = painted(c, at);
    let high = u.params[1].w;
    var out = vec4(0.0);

    let rooted = smoothstep(0.0, 110.0, at.x) * clear_of_page(at.y);
    let shade = painted(c, along(c, px - vec2(4.0, 9.0)));
    if inside(shade) {
        let soft = vec2(3.0 / total(c), 3.0 / high);
        var dark = 0.0;
        for (var i = 0; i < 4; i += 1) {
            let from_ = shade + soft * vec2(f32(i % 2) * 2.0 - 1.0, f32(i / 2) * 2.0 - 1.0);
            dark += 0.25 * textureSampleLevel(image0, samp, from_, 0.0).a
                * smoothstep(0.0, 0.03, grown(from_, front));
        }
        out = vec4(0.0, 0.0, 0.0, 0.7 * dark * rooted);
    }
    if inside(uv) {
        let reach = 0.25 / u.scale / vec2(total(c), high);
        var texel = vec4(0.0);
        for (var i = 0; i < 4; i += 1) {
            let offset = reach * vec2(f32(i % 2) * 2.0 - 1.0, f32(i / 2) * 2.0 - 1.0);
            texel += 0.25 * textureSampleLevel(image0, samp, uv + offset, 0.0);
        }
        let paint = to_srgb(texel.rgb / max(texel.a, 0.001));
        let ahead = grown(uv, front);
        // The world tree's violet bark, gold only along its ridges.
        let grey = dot(paint, vec3(0.2126, 0.7152, 0.0722));
        let ridge = smoothstep(0.40, 0.68, grey);
        var wood = vec3(0.90, 0.76, 0.84) * max(1.05 * grey - 0.05, 0.0);
        wood = mix(wood, vec3(0.84, 0.66, 0.40) * (0.6 + 0.6 * grey), 0.7 * ridge);
        let growing = 1.0 - smoothstep(0.92, 1.0, u.params[2].z);
        wood += accent * growing * 0.8 * exp(-pow(ahead * 13.0, 2.0));
        // Sap, a sharp head and a long tail.
        let head = (fract(u.age / 9.0 + u.params[2].x * 0.31) * 1.9 - 0.2) - uv.x;
        let sap = select(exp(-head * head / 0.0012), exp(-head / 0.13), head > 0.0) * u.params[2].w;
        let core = 1.0 - smoothstep(0.10, 0.22, abs(uv.y - SPINE));
        wood += mix(accent, vec3(1.0, 0.86, 0.55), 0.5) * sap * core * smoothstep(0.34, 0.75, grey) * 0.55;
        out = over(out, wood, texel.a * smoothstep(0.0, 0.03, ahead) * rooted);
    }
    out = draw_leaves(c, out, px, uv, front);
    if out.a <= 0.0001 {
        return vec4(0.0);
    }
    return vec4(to_linear(out.rgb / out.a) * out.a, out.a);
}
