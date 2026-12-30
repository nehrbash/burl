// A grimoire seen from above, from a closed cover to its open page. image0 is the cover.
// params[0] the book's x, y, width and height in the node; params[1] its clockwise turn in
// radians, how far the cover has opened, opacity and whether it casts a shadow; params[2]
// the ribbon's colour.

const EYE = 4.0;     // the eye's height over the page, in book widths
const EDGE_ON = 1.4464413; // atan(2 * EYE): the turn at which the eye sees a leaf edge-on
const BORDER = 0.56; // the size of the cover's engraving where it frames the page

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

// Where along one axis of the cover a page point samples: corners keep their size, the
// middle stretches.
fn slice(x: f32, corner: f32) -> f32 {
    let far = corner / BORDER;
    if x < corner { return x / BORDER; }
    if x > 1.0 - corner { return 1.0 - (1.0 - x) / BORDER; }
    return mix(far, 1.0 - far, (x - corner) / (1.0 - 2.0 * corner));
}

fn box(p: vec2<f32>, size: vec2<f32>, r: f32) -> f32 {
    let q = abs(p - size * 0.5) - size * 0.5 + r;
    return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

// The vellum at UV of a leaf SIZE across, with the cover's engraving round its edge.
fn vellum(uv: vec2<f32>, size: vec2<f32>, q: f32) -> vec3<f32> {
    let p = uv * size / q;
    let grain = clouds(p / 190.0) - 0.5;
    let fibre = noise(p * vec2(0.55, 0.16)) - 0.5;
    let centre = length((uv - 0.5) * vec2(1.05, 1.15));
    var c = mix(lin(37.0, 30.0, 27.0), lin(19.0, 15.0, 15.0), smoothstep(0.1, 0.72, centre));
    c *= 1.0 + 0.42 * grain + 0.07 * fibre;

    let texels = f32(textureDimensions(image0).x) / (size.x * u.scale);
    let gold = art(vec2(slice(uv.x, 0.09), slice(uv.y, 0.13)), texels / BORDER);
    let edge = min(min(p.x, size.x / q - p.x), min(p.y, size.y / q - p.y));
    let corner = length(min(p, size / q - p));
    let framed = max(1.0 - smoothstep(26.0, 34.0, edge), 1.0 - smoothstep(92.0, 112.0, corner));
    let bright = max(gold.r, max(gold.g, gold.b));
    c = mix(c, gold * 0.8, framed * smoothstep(0.03, 0.16, bright));

    // The cover's seal, pressed faintly into the middle of the page.
    let seal = art(uv, texels);
    let lit = smoothstep(0.05, 0.5, max(seal.r, max(seal.g, seal.b)));
    c += lin(150.0, 120.0, 78.0) * lit * 0.045 * (1.0 - smoothstep(0.30, 0.44, abs(uv.x - 0.5)));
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
        var board = lin(24.0, 20.0, 18.0) * (0.75 + 0.5 * noise(at / q * 0.35));
        board += lin(120.0, 96.0, 60.0) * 0.5
            * (1.0 - smoothstep(0.4, 1.4, abs(min(min(at.x, at.y) / q, min(r.x, r.y)) - 2.4)));
        var ink = board;
        let depth = min(r.x, r.y) - 6.0;
        if depth > 0.0 && depth < 11.0 && min(at.x, at.y) > 6.0 * q {
            let along = select(at.x, at.y, r.x < r.y) / q;
            let line = 0.5 + 0.5 * cos(depth * 3.4 + 0.8 * noise(vec2(along * 0.02, 3.0)));
            ink = mix(lin(36.0, 26.0, 17.0), lin(148.0, 120.0, 80.0), line * (0.35 + 0.05 * depth));
        }
        let leaf_at = at - vec2(16.0, 6.0) * q;
        let leaf_size = size - vec2(33.0, 23.0) * q;
        if all(leaf_at > vec2(0.0)) && all(leaf_at < leaf_size) {
            ink = vellum(leaf_at / leaf_size, leaf_size, q);
            // The page dips into the spine, and the turning cover keeps the light off it.
            ink *= 1.0 - 0.62 * exp(-leaf_at.x / (26.0 * q));
            ink *= mix(0.25, 1.0, smoothstep(0.1, 0.95, open));
        } else if at.x < 16.0 * q {
            let round = sin(3.14159 * clamp(at.x / (16.0 * q), 0.0, 1.0));
            let band = abs(fract(at.y / size.y * 5.0) - 0.5) * size.y / 5.0 / q;
            ink = mix(lin(20.0, 16.0, 15.0), lin(66.0, 54.0, 44.0), round * round);
            ink = mix(ink, lin(196.0, 160.0, 100.0) * (0.2 + 0.8 * round),
                      (1.0 - smoothstep(1.0, 2.0, abs(band - 7.0))));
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
