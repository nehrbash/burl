// One of the canopy's limbs: the painted bough bent along a curve from the bar's trunk, with
// leaves on its twigs, or the sap that runs out along it to the chosen window.
// Composites in sRGB, as the art was painted, and is converted to linear once at the end.
// image0 is the painted bough, image1 how far along its growth each part of it comes.
// params[0] where the limb leaves the bar, x and y, its length, and the y it ends at.
// params[1] the painting's height, seed, 1 or -1 when upside down, and what to draw: 0 the
// limb at rest, 1 the limb swaying, 2 its sap.
// params[2] how brightly it is lit, and the x at which the sap ends.
// params[3] accent (linear).
// `middle` must match `limb-y` in panels/canopy.scm.

const PI: f32 = 3.14159265359;
// The painted limb's own middle, down from the top of the painting.
const SPINE: f32 = 0.55;
const TWIGS: i32 = 44;
// The twigs' ends in the painting, and their directions.
const TWIG = array<vec3<f32>, 44>(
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

fn middle(x: f32) -> f32 {
    let limb = u.params[0];
    return limb.y + (limb.w - limb.y) * smoothstep(0.0, 0.8, (x - limb.x) / limb.z);
}

fn slope(x: f32) -> f32 {
    return (middle(x + 2.0) - middle(x - 2.0)) / 4.0;
}

// How far a part `out` from the limb's middle swings; the limb itself, which holds the
// windows, stays all but still.
fn sway(along: f32, out: f32) -> f32 {
    let swaying = select(0.0, 1.0, u.params[1].w == 1.0);
    let seed = u.params[1].y;
    let gust = sin(u.age * 0.9 + seed + along * 4.0) + 0.5 * sin(u.age * 1.7 + seed * 2.0 + along * 9.0);
    return swaying * u.progress * gust * (1.2 * along + 5.0 * smoothstep(0.08, 0.5, abs(out)));
}

// Where in the painting PX is.
fn painted(px: vec2<f32>) -> vec2<f32> {
    let limb = u.params[0];
    let high = u.params[1].x;
    var x = px.x;
    var aside = 0.0;
    for (var i = 0; i < 3; i += 1) {
        let lean = slope(x);
        aside = (px.y - middle(x)) / sqrt(1.0 + lean * lean);
        x = px.x + aside * lean / sqrt(1.0 + lean * lean);
    }
    let along = (x - limb.x) / limb.z;
    aside -= sway(along, aside / high);
    return vec2(along, SPINE + u.params[1].z * aside / high);
}

// Where the painting's UV is drawn, and which way its x runs there.
fn drawn(uv: vec2<f32>) -> vec3<f32> {
    let limb = u.params[0];
    let out = u.params[1].z * (uv.y - SPINE);
    let aside = out * u.params[1].x + sway(uv.x, out);
    let x = limb.x + uv.x * limb.z;
    let lean = slope(x);
    return vec3(vec2(x, middle(x)) + vec2(-lean, 1.0) / sqrt(1.0 + lean * lean) * aside, atan(lean));
}

fn paint(uv: vec2<f32>) -> vec4<f32> {
    let texel = textureSampleLevel(image0, samp, uv, 0.0);
    return vec4(to_srgb(texel.rgb / max(texel.a, 0.001)), texel.a);
}

// Clear of the painting's edges, over which the sampler wraps.
fn inside(uv: vec2<f32>) -> bool {
    return all(uv > vec2(0.002, 0.01)) && all(uv < vec2(0.985, 0.99));
}

// How much of the limb is there at UV once it has grown to `front`.
fn grown(uv: vec2<f32>, front: f32) -> vec2<f32> {
    let texel = textureSampleLevel(image1, samp, uv, 0.0);
    let when = select(1.0, to_srgb(texel.rgb / max(texel.a, 0.001)).r, texel.a > 0.5);
    return vec2(smoothstep(0.0, 0.03, front - when), when);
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
    let within = select(-1.0, half_width - abs(bend), q.x > 0.0 && q.x < 1.0);
    let cover = clamp(within * size * u.scale + 0.5, 0.0, 1.0);
    if cover <= 0.0 {
        return dst;
    }
    let light = 0.62 + 0.38 * u.params[2].x;
    let deep = mix(vec3(0.19, 0.23, 0.11), vec3(0.34, 0.25, 0.09), tone) * light;
    let pale = mix(vec3(0.42, 0.47, 0.22), vec3(0.70, 0.52, 0.21), tone) * light;
    var colour = mix(deep, pale, clamp(0.35 + 0.35 * q.x - bend * 1.6, 0.0, 1.0));
    let vein = abs(fract((q.x + abs(bend) * 0.9) * 6.0) - 0.5);
    colour *= 0.9 + 0.2 * smoothstep(0.0, 0.2, vein);
    colour = mix(colour, pale * 1.25, smoothstep(0.035, 0.0, abs(bend)) * 0.7);
    colour = mix(colour, deep * 0.45, smoothstep(0.05, 0.0, within) * 0.65);
    return over(dst, colour, cover);
}

fn draw_leaves(dst: vec4<f32>, px: vec2<f32>, uv: vec2<f32>, front: f32) -> vec4<f32> {
    var out = dst;
    var twigs = TWIG;
    for (var i = 0; i < TWIGS; i += 1) {
        let twig = twigs[i];
        let near = abs(twig.xy - uv) * vec2(u.params[0].z, u.params[1].x);
        if near.x > 44.0 || near.y > 44.0 {
            continue;
        }
        let n = u.params[1].y * 3.0 + f32(i) * 11.0;
        let open = clamp((front - twig.x - 0.04) / 0.2, 0.0, 1.0);
        if open <= 0.0 {
            continue;
        }
        let at = drawn(twig.xy);
        let spring = open * (1.0 + 0.35 * sin(PI * open) * open);
        for (var j = 0; j < 2; j += 1) {
            let m = n + f32(j) * 5.0;
            if j == 1 && hash(m) < 0.35 {
                continue;
            }
            var angle = u.params[1].z * twig.z + at.z + (hash(m + 1.0) - 0.5) + f32(j) * 1.2 - 0.5;
            angle += select(0.0, 0.16, u.params[1].w == 1.0) * sin(u.age * (0.9 + 0.8 * hash(m + 2.0)) + m);
            out = leaf(out, px, at.xy, angle, (11.0 + 8.0 * hash(m + 3.0)) * spring, hash(m + 4.0));
        }
    }
    return out;
}

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let accent = to_srgb(u.params[3].rgb);
    let px = input.uv * u.size / u.scale;
    let limb = u.params[0];
    let lit = u.params[2].x;
    let front = 1.12 * u.progress;
    let uv = painted(px);
    var out = vec4(0.0);

    if u.params[1].w == 2.0 {
        let texel = paint(uv);
        if !inside(uv) || texel.a < 0.5 {
            return vec4(0.0);
        }
        let run = 2600.0 * u.age;
        let ridge = pow(smoothstep(0.38, 0.86, dot(texel.rgb, vec3(0.2126, 0.7152, 0.0722))), 1.4);
        let head = exp(-pow((px.x - limb.x - run) / 70.0, 2.0));
        let beat = 0.62 + 0.38 * sin(u.age * 3.2 - (px.x - limb.x) / 46.0);
        // Only the wood's own strands carry it, and none past the window it feeds.
        let core = 1.0 - smoothstep(0.16, 0.30, abs(uv.y - SPINE));
        let reach = smoothstep(run, run - 60.0, px.x - limb.x) * smoothstep(u.params[2].y + 10.0, u.params[2].y - 40.0, px.x);
        let glow = reach * core * (ridge * beat + 0.5 * head) * smoothstep(-4.0, 30.0, px.x - limb.x);
        out = over(out, mix(accent, vec3(1.0, 0.93, 0.74), 0.35 * ridge), 0.85 * glow);
        return vec4(to_linear(out.rgb / max(out.a, 0.0001)) * out.a, out.a);
    }

    let rooted = smoothstep(-2.0, 26.0, px.x - limb.x);
    let shade = painted(px - vec2(3.0, 9.0));
    if inside(shade) {
        let soft = vec2(3.0 / limb.z, 3.0 / u.params[1].x);
        var dark = 0.0;
        for (var i = 0; i < 4; i += 1) {
            let at = shade + soft * vec2(f32(i % 2) * 2.0 - 1.0, f32(i / 2) * 2.0 - 1.0);
            dark += 0.25 * textureSampleLevel(image0, samp, at, 0.0).a * grown(at, front).x;
        }
        out = vec4(0.0, 0.0, 0.0, 0.6 * dark * rooted);
    }
    if inside(uv) {
        let texel = paint(uv);
        let there = grown(uv, front);
        // The trunk's own grading, easing off as the limb comes out into the light.
        let clear = smoothstep(10.0, 170.0, px.x - limb.x);
        let grey = dot(texel.rgb, vec3(0.2126, 0.7152, 0.0722));
        var wood = mix(vec3(grey), texel.rgb, 0.78);
        wood = max(wood - mix(0.17, 0.05, clear), vec3(0.0)) * mix(0.85, mix(0.66, 1.0, lit), clear);
        let growing = 1.0 - smoothstep(0.97, 1.0, u.progress);
        wood += accent * growing * 0.8 * exp(-pow((front - there.y) * 13.0, 2.0));
        out = over(out, wood, texel.a * there.x * rooted);
    }
    out = draw_leaves(out, px, uv, front);
    if out.a <= 0.0001 {
        return vec4(0.0);
    }
    return vec4(to_linear(out.rgb / out.a) * out.a, out.a);
}
