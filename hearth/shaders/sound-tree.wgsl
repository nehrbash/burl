// A painted tree whose branches are a spectrum: light runs out along each as far as its band is
// loud, bass at the roots and treble at the crown.
// Composites in sRGB, as the art was painted, and is converted to linear once at the end.
// image0 is the tree; image1's red is how far along its branch each part is, green which
// branch, and blue how near the wood is.
// params[0..12] the branches' levels from the lowest, 0..1.
// params[13] accent as `pack-color` in tokens.scm packs it, or -1 less it to mirror the tree,
// so that it grows rightwards.
// params[14] and params[15] the hues of the bark's shadows and lights, from `bark-hues` there.

const BRANCHES: f32 = 13.0;
// Clear pixels round the painting, as in sound-trees.scm.
const PAD: f32 = 40.0;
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

fn unpack(packed: f32) -> vec3<f32> {
    let bits = i32(packed);
    return vec3(f32(bits >> 16u), f32((bits >> 8u) & 255), f32(bits & 255)) / 255.0;
}

fn hue(packed: f32) -> vec3<f32> {
    let colour = unpack(packed);
    return colour / max(dot(colour, vec3(0.2126, 0.7152, 0.0722)), 1e-4);
}

// Linear COLOUR in the scheme's hues at its own luminance, as limb.wgsl tones the limbs.
fn toned(colour: vec3<f32>) -> vec3<f32> {
    if u.params[3].z < 0.0 {
        return colour;
    }
    let luminance = dot(colour, vec3(0.2126, 0.7152, 0.0722));
    let tint = mix(hue(u.params[3].z), hue(u.params[3].w), smoothstep(0.03, 0.35, luminance));
    return mix(colour, min(luminance * tint, vec3(1.0)), BARK);
}

fn level(branch: i32) -> f32 {
    return u.params[branch / 4][branch % 4];
}

struct Part {
    along: f32,
    level: f32,
    near: f32,
}

fn part(uv: vec2<f32>) -> Part {
    let map = textureSampleLevel(image1, samp, clamp(uv, vec2(0.002), vec2(0.998)), 0.0).rgb;
    let branch = clamp(i32(round(map.g * BRANCHES)), 0, 12);
    return Part(map.r, level(branch), map.b);
}

// How much light reaches ALONG a branch that is LEVEL loud.
fn lit(along: f32, level: f32) -> f32 {
    return (1.0 - smoothstep(level * 1.08 - 0.10, level * 1.08 + 0.04, along)) * smoothstep(0.0, 0.10, level);
}

// Premultiplied linear, four samples a pixel, as the art is drawn under its own size.
fn painting(uv: vec2<f32>, size: vec2<f32>) -> vec4<f32> {
    if any(uv <= vec2(0.0)) || any(uv >= vec2(1.0)) {
        return vec4(0.0);
    }
    let reach = 0.25 / u.scale / size;
    var texel = vec4(0.0);
    for (var i = 0; i < 4; i += 1) {
        let offset = reach * vec2(f32(i % 2) * 2.0 - 1.0, f32(i / 2) * 2.0 - 1.0);
        texel += 0.25 * textureSampleLevel(image0, samp, uv + offset, 0.0);
    }
    return texel;
}

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let size = u.size / u.scale - 2.0 * PAD;
    var px = input.uv * u.size / u.scale - PAD;
    let mirrored = u.params[3].y < 0.0;
    px.x = select(px.x, size.x - px.x, mirrored);
    let accent = to_srgb(unpack(select(u.params[3].y, -1.0 - u.params[3].y, mirrored)));

    let here = part(px / size);
    // A branch lifts with its sound, and stirs a little without.
    let lift = here.along * here.along
        * vec2(1.5 * sin(u.age * 0.8 + px.y * 0.01), 7.0 * here.level + 1.5 * sin(u.age * 0.6 + px.y * 0.013));
    let uv = (px + lift) / size;
    let at = part(uv);

    // The trunk climbs from its roots, and each branch then follows.
    let grown = smoothstep(0.0, 0.06, u.progress * 1.7 - (1.0 - uv.y) * 0.9 - at.along * 0.7);
    let light = lit(at.along, at.level);
    // The trunk is every branch's start, so it only glimmers.
    let limb = smoothstep(0.0, 0.12, at.along);
    let edge = smoothstep(-12.0, 0.0, px.x) * (1.0 - smoothstep(size.x, size.x + 4.0, px.x));

    // A soft dusk in the tree's outline, so that it stands clear of a busy window behind it.
    let reach = mix(0.80, 0.02, smoothstep(0.02, 0.88, px.y / size.y));
    let dusk = smoothstep(reach - 0.22, reach + 0.22, px.x / size.x)
        * smoothstep(-0.03, 0.10, px.y / size.y) * (1.0 - smoothstep(0.96, 1.03, px.y / size.y))
        * smoothstep(-PAD, 0.0, px.x) * (1.0 - smoothstep(size.x - 1.0, size.x, px.x));
    var out = vec4(0.0, 0.0, 0.0, 0.78 * smoothstep(0.0, 0.8, u.progress) * dusk);
    out = over(out, vec3(0.0), 0.55 * grown * painting((px + lift - vec2(2.0, 5.0)) / size, size).a);
    out = over(out, accent, 0.42 * grown * light * limb * edge * at.near * at.near * (0.4 + 0.6 * at.level));

    let texel = painting(uv, size) * grown;
    if texel.a > 0.0 {
        let plain = to_srgb(texel.rgb / texel.a);
        let paint = to_srgb(toned(texel.rgb / texel.a));
        let grey = dot(paint, vec3(0.2126, 0.7152, 0.0722));
        let leaf = smoothstep(0.72, 0.86, plain.g / max(plain.r, 0.01)) * smoothstep(0.15, 0.3, grey);
        let wood = max(mix(vec3(grey), paint, 0.66) - 0.06, vec3(0.0)) * 0.76;
        // Brightest where the light has got to.
        let head = light * exp(-pow((at.along - at.level * 1.02) / 0.09, 2.0));
        let glow = mix(accent, vec3(1.0), 0.08 * at.level) * (0.38 + 1.25 * grey);
        var colour = mix(wood, glow, light * mix(0.22, mix(0.62, 0.9, leaf), limb));
        colour += accent * head * limb * (0.25 + 0.35 * grey);
        out = over(out, min(colour, vec3(1.0)), texel.a);
    }

    // Motes that rise off the tips of the loud branches.
    for (var i = 0; i < 13; i += 1) {
        let n = f32(i);
        let clock = u.age / (2.4 + 1.6 * hash(n)) + hash(n + 5.0);
        let turn_ = floor(clock);
        let t = clock - turn_;
        let loud = smoothstep(0.55, 0.9, level(i));
        let tip = size * vec2(mix(0.10, 0.86, n / 12.0), mix(0.86, 0.05, n / 12.0));
        let start = tip + vec2(size.x * 0.30 * hash(n + turn_ * 3.0), 0.0);
        let mote = start + vec2(8.0 * sin(t * 7.0 + n), -70.0 * t);
        let r = length(px - mote);
        let shine = loud * sin(3.14159 * t) * (exp(-r * r / 2.0) + 0.25 * exp(-r * r / 28.0));
        out = over(out, mix(accent, vec3(1.0), 0.35), shine * grown);
    }
    if out.a <= 0.0001 {
        return vec4(0.0);
    }
    return vec4(to_linear(out.rgb / out.a) * out.a, out.a);
}
