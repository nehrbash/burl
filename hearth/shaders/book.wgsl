// A grimoire seen from above, from a closed cover to its open page. image0 is the cover.
// params[0] the book's x, y, width and height in the node; params[1] its clockwise turn in
// radians, how far the cover has opened, opacity and whether it casts a shadow; params[2]
// the ribbon's colour, and how far the runes round the page are lit from its left edge;
// params[3] 1 to move, then how many runes spell the book's name; params[4] on, those runes
// as places in RUNE.

const EYE = 4.0;     // the eye's height over the page, in book widths
const EDGE_ON = 1.4464413; // atan(2 * EYE): the turn at which the eye sees a leaf edge-on
const MARGIN = 17.0; // the board and leaf edges showing round the page
const RIM = 29.0;    // the middle of the rune band, in from the page's edge

// Elder Futhark, five strokes to a letter in a cell 5 wide and 10 tall: a to x without k, q
// and v.  `runes` in ornament.scm has the same.
var<private> RUNE: array<vec4<f32>, 105> = array<vec4<f32>, 105>(
    vec4(0.0, 0.0, 0.0, 10.0), vec4(0.0, 0.0, 5.0, 4.0), vec4(0.0, 3.5, 5.0, 7.5), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(0.0, 0.0, 0.0, 10.0), vec4(0.0, 0.0, 4.0, 2.5), vec4(4.0, 2.5, 0.0, 5.0), vec4(0.0, 5.0, 4.0, 7.5), vec4(4.0, 7.5, 0.0, 10.0),
    vec4(4.0, 1.0, 0.0, 5.0), vec4(0.0, 5.0, 4.0, 9.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(0.0, 0.0, 0.0, 10.0), vec4(5.0, 0.0, 5.0, 10.0), vec4(0.0, 1.0, 5.0, 9.0), vec4(5.0, 1.0, 0.0, 9.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(0.0, 10.0, 0.0, 0.0), vec4(0.0, 0.0, 2.5, 3.0), vec4(2.5, 3.0, 5.0, 0.0), vec4(5.0, 0.0, 5.0, 10.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(0.0, 0.0, 0.0, 10.0), vec4(0.0, 5.0, 5.0, 1.0), vec4(0.0, 8.0, 5.0, 4.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(0.0, 0.0, 5.0, 10.0), vec4(5.0, 0.0, 0.0, 10.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(0.0, 0.0, 0.0, 10.0), vec4(5.0, 0.0, 5.0, 10.0), vec4(0.0, 3.5, 5.0, 6.5), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(2.5, 0.0, 2.5, 10.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(3.0, 1.0, 0.0, 4.0), vec4(0.0, 4.0, 3.0, 7.0), vec4(2.0, 3.0, 5.0, 6.0), vec4(5.0, 6.0, 2.0, 9.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(0.0, 10.0, 0.0, 0.0), vec4(0.0, 0.0, 4.0, 4.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(0.0, 10.0, 0.0, 0.0), vec4(0.0, 0.0, 5.0, 5.0), vec4(5.0, 10.0, 5.0, 0.0), vec4(5.0, 0.0, 0.0, 5.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(2.5, 0.0, 2.5, 10.0), vec4(0.0, 3.5, 5.0, 6.5), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(0.0, 10.0, 5.0, 4.0), vec4(5.0, 4.0, 2.5, 0.0), vec4(2.5, 0.0, 0.0, 4.0), vec4(0.0, 4.0, 5.0, 10.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(5.0, 0.0, 3.0, 2.5), vec4(3.0, 2.5, 0.0, 0.0), vec4(0.0, 0.0, 0.0, 10.0), vec4(0.0, 10.0, 3.0, 7.5), vec4(3.0, 7.5, 5.0, 10.0),
    vec4(0.0, 10.0, 0.0, 0.0), vec4(0.0, 0.0, 4.0, 2.5), vec4(4.0, 2.5, 0.0, 5.0), vec4(0.0, 5.0, 5.0, 10.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(4.0, 0.0, 0.0, 3.5), vec4(0.0, 3.5, 4.0, 6.5), vec4(4.0, 6.5, 0.0, 10.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(2.5, 10.0, 2.5, 0.0), vec4(0.0, 3.0, 2.5, 0.0), vec4(2.5, 0.0, 5.0, 3.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(0.0, 10.0, 0.0, 0.0), vec4(0.0, 0.0, 5.0, 4.0), vec4(5.0, 4.0, 5.0, 10.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(0.0, 10.0, 0.0, 0.0), vec4(0.0, 0.0, 4.0, 2.5), vec4(4.0, 2.5, 0.0, 5.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0),
    vec4(2.5, 0.0, 2.5, 10.0), vec4(0.0, 0.0, 2.5, 4.0), vec4(2.5, 4.0, 5.0, 0.0), vec4(-9.0, -9.0, -9.0, -9.0), vec4(-9.0, -9.0, -9.0, -9.0)
);

fn lin(r: f32, g: f32, b: f32) -> vec3<f32> {
    return pow(vec3(r, g, b) / 255.0, vec3(2.2));
}

fn hash(p: vec2<f32>) -> f32 {
    return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

fn noise(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = p - i;
    let w = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), w.x),
               mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), w.x), w.y);
}

fn clouds(p: vec2<f32>) -> f32 {
    return 0.5 * noise(p) + 0.3 * noise(p * 2.3 + 7.0) + 0.2 * noise(p * 5.1 + 19.0);
}

fn art(at: vec2<f32>, texels: f32) -> vec3<f32> {
    return textureSampleLevel(image0, samp, clamp(at, vec2(0.002), vec2(0.998)),
                              max(0.0, log2(texels))).rgb;
}

fn box(p: vec2<f32>, size: vec2<f32>, r: f32) -> f32 {
    let q = abs(p - size * 0.5) - size * 0.5 + r;
    return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

// How much of a line HALF wide lies at distance D from its middle, in book units.
fn line(d: f32, half_width: f32, q: f32) -> f32 {
    let soft = 0.6 / (u.scale * q);
    return 1.0 - smoothstep(half_width - soft, half_width + soft, abs(d));
}

fn stroke(p: vec2<f32>, s: vec4<f32>) -> f32 {
    let along = s.zw - s.xy;
    let h = clamp(dot(p - s.xy, along) / max(dot(along, along), 0.001), 0.0, 1.0);
    return length(p - s.xy - along * h);
}

// The frame round a page SIZE across, at P: two rules with the book's name in runes between
// them, over and over, and a star in each corner.
fn rim(under: vec3<f32>, p: vec2<f32>, size: vec2<f32>, x: f32, q: f32) -> vec3<f32> {
    let gold = lin(196.0, 160.0, 100.0);
    let gap = min(p, size - p);
    let edge = min(gap.x, gap.y);
    if edge > 60.0 { return under; }
    var c = under;
    let star = gap - vec2(RIM);
    let from_star = length(star);
    if from_star > 25.0 {
        c = mix(c, gold, 0.85 * line(edge - 12.0, 0.9, q));
        c = mix(c, gold, 0.65 * line(box(p - vec2(46.0), size - vec2(92.0), 0.0), 0.6, q));
    }

    // Read clockwise, feet to the page.
    var along = p.x;
    var down = gap.y;
    var side = size.x;
    if gap.x < gap.y {
        side = size.y;
        down = gap.x;
        along = select(p.y, size.y - p.y, p.x < size.x * 0.5);
    } else if p.y > size.y * 0.5 {
        along = size.x - p.x;
    }
    let count = i32(u.params[3].y);
    let word = count + 1;
    let room = side - 2.0 * (RIM + 34.0);
    let cells = max(1.0, round(room / (17.0 * f32(word)))) * f32(word) - 1.0;
    let step_ = room / cells;
    let t = (along - RIM - 34.0) / step_;
    var ink = 0.0;
    if t > 0.0 && t < cells && count > 0 {
        let letter = i32(t) % word;
        let cell = vec2((fract(t) - 0.5) * step_, down - RIM);
        if letter == count {
            ink = 1.0 - smoothstep(2.4, 3.4, abs(cell.x) + abs(cell.y));
        } else {
            let rune = i32(u.params[4 + letter / 4][letter % 4]);
            var d = 9.0;
            for (var i = 0; i < 5; i++) {
                d = min(d, stroke(cell / 1.35 + vec2(2.5, 5.0), RUNE[rune * 5 + i]));
            }
            ink = line(d * 1.35, 0.75, q);
        }
    }
    let ring = line(from_star - 20.0, 0.8, q) + 0.7 * line(from_star - 15.5, 0.5, q);
    let turned = vec2(star.x + star.y, star.y - star.x) * 0.7071;
    let rays = max(1.0 - smoothstep(0.6, 1.0, abs(star.x * star.y) / 9.0 + from_star / 13.5),
                   0.6 * (1.0 - smoothstep(0.6, 1.0, abs(turned.x * turned.y) / 7.0 + from_star / 9.0)));
    ink = max(ink, clamp(ring + rays, 0.0, 1.0));

    // Lit from the tree outwards, and after that by a slow gleam.
    let front = u.params[2].w * 1.25 - x;
    let shown = smoothstep(0.0, 0.12, front);
    let burn = (front - 0.08) / 0.07;
    let flare = exp(-burn * burn) * (1.0 - smoothstep(0.96, 1.0, u.params[2].w));
    let gleam = fract(u.age / 14.0) * 1.8 - 0.3 - x + 0.12 * p.y / size.y;
    let glow = flare + 0.5 * u.params[3].x * exp(-gleam * gleam / 0.006);
    return mix(c, gold * (1.0 + 1.1 * glow), ink * mix(0.16, 0.62 + 0.38 * glow, shown));
}

// The vellum at UV of a leaf SIZE across, framed in runes.
fn vellum(uv: vec2<f32>, size: vec2<f32>, q: f32) -> vec3<f32> {
    let p = uv * size / q;
    let grain = clouds(p / 190.0) - 0.5;
    let fibre = noise(p * vec2(0.55, 0.16)) - 0.5;
    let centre = length((uv - 0.5) * vec2(1.05, 1.15));
    var c = mix(lin(37.0, 30.0, 27.0), lin(19.0, 15.0, 15.0), smoothstep(0.1, 0.72, centre));
    c *= 1.0 + 0.42 * grain + 0.07 * fibre;

    let texels = f32(textureDimensions(image0).x) / (size.x * u.scale);
    c = rim(c, p, size / q, uv.x, q);

    // The cover's seal, pressed faintly into the middle of the page.
    let seal = art(uv, texels);
    let lit = smoothstep(0.05, 0.5, max(seal.r, max(seal.g, seal.b)));
    c += lin(150.0, 120.0, 78.0) * lit * 0.036 * (1.0 - smoothstep(0.30, 0.44, abs(uv.x - 0.5)));
    return c;
}

fn over(top: vec4<f32>, under: vec4<f32>) -> vec4<f32> {
    return top + under * (1.0 - top.a);
}

// Where the pixel at P, from the book's centre, meets a leaf turned ANGLE about the spine.
fn leaf(p: vec2<f32>, size: vec2<f32>, angle: f32) -> vec2<f32> {
    let eye = EYE * size.x;
    let reach = eye * (p.x + size.x * 0.5) / (eye * cos(angle) + p.x * sin(angle));
    return vec2(reach / size.x, p.y * (eye - reach * sin(angle)) / (eye * size.y) + 0.5);
}

fn inside(at: vec2<f32>, size: vec2<f32>, angle: f32, q: f32) -> f32 {
    let d = box(at * size, size, 7.0 * q);
    return 1.0 - smoothstep(-0.7 / u.scale, 0.7 / u.scale, d * max(cos(angle), 0.06));
}

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let node = u.size / u.scale;
    let book = u.params[0];
    let size = book.zw;
    let q = size.x / 1500.0;
    let from_centre = input.uv * node - book.xy - size * 0.5;
    let c = cos(u.params[1].x);
    let s = sin(u.params[1].x);
    let p = vec2(from_centre.x * c + from_centre.y * s, from_centre.y * c - from_centre.x * s);
    let open = u.params[1].y;
    let at = p + size * 0.5;
    var out = vec4(0.0);

    // Shadow and ribbon lie under the book.
    let fall = box(at - vec2(0.0, 12.0 * q), size, 14.0 * q);
    out.a = u.params[1].w * 0.62 * exp(-max(fall, 0.0) / (24.0 * q));
    let tail = vec2(at.x - size.x * 0.885, at.y - size.y) / q;
    let notch = 44.0 - 9.0 * (1.0 - abs(tail.x) / 9.0);
    if abs(tail.x) < 9.0 && tail.y > -8.0 && tail.y < notch && u.params[1].w > 0.0 {
        let fold = 0.62 + 0.38 * cos(tail.x * 0.35 - 0.8);
        out = vec4(u.params[2].rgb * 0.34 * fold * (0.55 + 0.45 * smoothstep(0.0, 16.0, tail.y)), 1.0);
    }

    let body = 1.0 - smoothstep(-0.7 / u.scale, 0.7 / u.scale, box(at, size, 7.0 * q));
    if body > 0.0 {
        // Back board, then the stacked leaves at the right and foot, then the page.
        let r = (size - at) / q;
        let rest = min(min(at.x, at.y) / q, min(r.x, r.y));
        var ink = lin(24.0, 20.0, 18.0) * (0.75 + 0.5 * noise(at / q * 0.35));
        ink += lin(120.0, 96.0, 60.0) * 0.5 * (1.0 - smoothstep(0.4, 1.4, abs(rest - 2.4)));
        let depth = min(r.x, r.y) - 6.0;
        if depth > 0.0 && depth < 11.0 && min(at.x, at.y) > MARGIN * q {
            let along = select(at.x, at.y, r.x < r.y) / q;
            let line = 0.5 + 0.5 * cos(depth * 3.4 + 0.8 * noise(vec2(along * 0.02, 3.0)));
            ink = mix(lin(36.0, 26.0, 17.0), lin(148.0, 120.0, 80.0), line * (0.35 + 0.05 * depth));
        }
        let leaf_at = at - vec2(MARGIN) * q;
        let leaf_size = size - vec2(2.0 * MARGIN) * q;
        if all(leaf_at > vec2(0.0)) && all(leaf_at < leaf_size) {
            ink = vellum(leaf_at / leaf_size, leaf_size, q);
            // The page dips into the spine, and the turning cover keeps the light off it.
            ink *= 1.0 - 0.5 * exp(-leaf_at.x / (14.0 * q));
            ink *= mix(0.25, 1.0, smoothstep(0.1, 0.95, open));
        }
        out = over(vec4(ink, 1.0) * body, out);
    }

    // Two loose leaves follow the cover round to where the eye sees them edge-on.
    if open < 1.0 {
        for (var i = 2; i >= 0; i--) {
            let lag = 0.13 * f32(i);
            let turned = smoothstep(0.0, 1.0, clamp((open - lag) / (1.0 - 0.26), 0.0, 1.0));
            let angle = EDGE_ON * turned;
            if angle > EDGE_ON - 0.004 { continue; }
            let on = leaf(p, size, angle);
            let there = inside(on, size, angle, q);
            if there <= 0.0 { continue; }
            let shade = mix(1.0, 0.34, turned);
            if i > 0 {
                let ink = vellum(on, size, q) * shade * 1.5;
                out = over(vec4(ink, 1.0) * there, out);
            } else {
                let texels = f32(textureDimensions(image0).x) / (size.x * u.scale);
                var ink = art(on, texels / max(cos(angle), 0.15));
                let bright = smoothstep(0.04, 0.3, max(ink.r, max(ink.g, ink.b)));
                let glint = on.x + 0.35 * on.y - 1.5 * turned - 0.1;
                ink *= shade * (1.0 + 1.3 * bright * exp(-glint * glint * 18.0));
                out = over(vec4(ink, 1.0) * there, out);
            }
        }
    }
    return out * u.params[1].z;
}
