// A painted tree whose boughs are a spectrum, bass at the roots and treble at the crown. Every
// beat of a band runs out along its bough as a pulse of light, and leaves and then blossom open
// as the music goes on. Nothing goes back and forth with the beat, which looks like shaking.
// Composites in sRGB, as the art was painted, and is converted to linear once at the end.
// image0 is the tree; image1's red is how far along its bough each part is, green which
// bough, between two where they fork, and blue how near the wood is.
// image2 is the foliage; image3's red is how much bloom opens each leaf or blossom, and green
// and blue the way from each part of it to where it grows from.
// params[0..12] the boughs from the lowest: a thousand times its level, rounded, and as the
// fraction how far it is in bloom.
// params[13] accent as `pack-color` in tokens.scm packs it, or -1 less it to mirror the tree,
// so that it grows rightwards.
// params[16..54] the beats that each bough lately had, TRAIL of them from the newest, three to
// a number as bytes; params[55] how far through the newest's time it is.
// params[14] and params[15] the hues of the bark's shadows and lights, from `bark-hues` there.

// LEVELS in ../assets/woodland/limbs.py.
const BOUGHS: f32 = 13.0;
// As in sound-trees.scm.
const TRAIL: i32 = 9;
// Twice LEAF_REACH there.
const LEAF_SPAN: f32 = 128.0;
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

// The level and the bloom.
fn sound(bough: i32) -> vec2<f32> {
    let at = clamp(bough, 0, 12);
    let packed = u.params[at / 4][at % 4];
    return vec2(floor(packed) / 1000.0, fract(packed));
}

// How strong the beat was that BOUGH had AT beats ago.
fn beat(bough: i32, at: i32) -> f32 {
    let index = 16 + clamp(bough, 0, 12) * 3 + clamp(at, 0, TRAIL - 1) / 3;
    let bits = i32(u.params[index / 4][index % 4]);
    return f32((bits >> u32(16 - 8 * (clamp(at, 0, TRAIL - 1) % 3))) & 255) / 255.0;
}

struct Part {
    along: f32,
    level: f32,
    near: f32,
    bloom: f32,
    bough: f32,
}

fn part(uv: vec2<f32>) -> Part {
    let map = textureSampleLevel(image1, samp, clamp(uv, vec2(0.002), vec2(0.998)), 0.0).rgb;
    let bough = map.g * BOUGHS;
    let first = i32(floor(bough));
    let heard = mix(sound(first), sound(first + 1), fract(bough));
    return Part(map.r, heard.x, map.b, heard.y, bough);
}

// The beats on their way out along a bough, each reaching its twigs a while after it was heard.
fn pulse(at: Part) -> f32 {
    let ago = at.along * (f32(TRAIL) - 1.6) + 0.5 - u.params[13].w;
    let newer = i32(floor(ago));
    let between = smoothstep(0.0, 1.0, fract(ago));
    let bough = i32(floor(at.bough));
    let near = mix(beat(bough, newer), beat(bough, newer + 1), between);
    let next = mix(beat(bough + 1, newer), beat(bough + 1, newer + 1), between);
    return mix(near, next, fract(at.bough));
}

// The steady light in a bough, which runs out along it once, as it comes into bloom.
fn lit(at: Part) -> f32 {
    let front = 1.5 * smoothstep(0.0, 0.34, at.bloom);
    return smoothstep(0.0, 0.4, front - at.along) * (0.16 + 0.34 * at.level);
}

// Premultiplied linear, four samples a pixel, as the art is drawn under its own size.
fn painting(art: texture_2d<f32>, uv: vec2<f32>, size: vec2<f32>) -> vec4<f32> {
    if any(uv <= vec2(0.0)) || any(uv >= vec2(1.0)) {
        return vec4(0.0);
    }
    let reach = 0.25 / u.scale / size;
    var texel = vec4(0.0);
    for (var i = 0; i < 4; i += 1) {
        let offset = reach * vec2(f32(i % 2) * 2.0 - 1.0, f32(i / 2) * 2.0 - 1.0);
        texel += 0.25 * textureSampleLevel(art, samp, clamp(uv + offset, vec2(0.001), vec2(0.999)), 0.0);
    }
    return texel;
}

fn leaf_map(uv: vec2<f32>) -> vec3<f32> {
    let texels = vec2<i32>(textureDimensions(image3));
    return textureLoad(image3, clamp(vec2<i32>(uv * vec2<f32>(texels)), vec2(0), texels - 1), 0).rgb;
}

// The foliage at UV, each leaf as large as BLOOM has opened it.
fn foliage(uv: vec2<f32>, size: vec2<f32>, bloom: f32) -> vec4<f32> {
    let leaf = leaf_map(uv);
    let way = (leaf.gb - 0.5) * LEAF_SPAN / vec2<f32>(textureDimensions(image3));
    // From the inside of a bough outwards.
    let opens = 0.05 + 0.36 * (0.45 * part(uv + way).along + 0.55 * leaf.r);
    let open = smoothstep(opens, opens + 0.18, bloom);
    if open < 0.04 {
        return vec4(0.0);
    }
    let at = uv + way * (1.0 - 1.0 / open);
    if abs(leaf_map(at).r - leaf.r) > 0.002 {
        return vec4(0.0);
    }
    return painting(image2, at, size);
}

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let size = u.size / u.scale - 2.0 * PAD;
    var px = input.uv * u.size / u.scale - PAD;
    let mirrored = u.params[3].y < 0.0;
    px.x = select(px.x, size.x - px.x, mirrored);
    let accent = to_srgb(unpack(select(u.params[3].y, -1.0 - u.params[3].y, mirrored)));

    let here = part(px / size);
    // A slow wind.
    let lift = here.along * here.along
        * vec2(1.6 * sin(u.age * 0.5 + px.y * 0.006), 2.4 * sin(u.age * 0.37 + px.y * 0.008));
    let uv = (px + lift) / size;
    let at = part(uv);

    // The trunk climbs from its roots, and each bough then follows.
    let grown = smoothstep(0.0, 0.06, u.progress * 1.7 - (1.0 - uv.y) * 0.9 - at.along * 0.7);
    let beats = pulse(at);
    let light = min(lit(at) + beats, 1.15);
    // The trunk is every bough's start, so it only glimmers.
    let limb = smoothstep(0.0, 0.12, at.along);
    let edge = smoothstep(-12.0, 0.0, px.x) * (1.0 - smoothstep(size.x, size.x + 4.0, px.x))
        * smoothstep(-14.0, 2.0, px.y);

    // A soft dusk, so that the tree stands clear of a busy window behind it.
    let dusk = pow(at.near, 0.42)
        * smoothstep(-0.03, 0.10, px.y / size.y) * (1.0 - smoothstep(0.96, 1.03, px.y / size.y))
        * smoothstep(-PAD, 0.0, px.x) * (1.0 - smoothstep(size.x - 1.0, size.x, px.x));
    var out = vec4(0.0, 0.0, 0.0, 0.78 * grown * dusk);
    out = over(out, vec3(0.0), 0.55 * grown * painting(image0, (px + lift - vec2(2.0, 5.0)) / size, size).a);
    let halo = 0.66 * at.near * at.near + 0.20 * sqrt(at.near);
    out = over(out, mix(accent, vec3(1.0), 0.08 * beats), halo * grown * light * limb * edge);

    let texel = painting(image0, uv, size) * grown;
    if texel.a > 0.0 {
        let paint = to_srgb(toned(texel.rgb / texel.a));
        let grey = dot(paint, vec3(0.2126, 0.7152, 0.0722));
        let twig = smoothstep(0.35, 0.85, at.along);
        let wood = max(mix(vec3(grey), paint, 0.66) - 0.06, vec3(0.0)) * mix(0.76, 1.25, twig);
        let glow = mix(accent, vec3(1.0), 0.14 * beats) * (0.38 + 1.25 * grey + 0.35 * beats);
        let colour = mix(wood, glow, light * mix(0.12, mix(0.66, 0.92, twig), limb));
        out = over(out, min(colour, vec3(1.0)), texel.a);
    }

    let leaf = foliage(uv, size, at.bloom) * grown * smoothstep(0.0, 6.0, px.x) * smoothstep(0.0, 6.0, px.y);
    if leaf.a > 0.0 {
        let paint = to_srgb(leaf.rgb / leaf.a);
        let sunlit = paint * (0.78 + 0.55 * light) + accent * paint.g * 0.45 * light;
        out = over(out, min(sunlit, vec3(1.0)), leaf.a);
    }

    // Motes that rise off the twigs of the loud boughs, and petals that fall from those in bloom.
    for (var i = 0; i < 21; i += 1) {
        let n = f32(i);
        let clock = u.age / (2.4 + 1.6 * hash(n)) + hash(n + 5.0);
        let turn_ = floor(clock);
        let t = clock - turn_;
        let start = vec2(0.05 + 0.85 * hash(n + turn_ * 3.0), (n + hash(n + turn_ * 5.0)) / 21.0 * 0.86);
        let twig = part(start);
        let loud = min(lit(twig) + 1.4 * pulse(twig), 1.0)
            * smoothstep(0.35, 0.5, twig.along) * smoothstep(0.4, 0.6, twig.near);
        if i % 3 == 2 {
            let petal = start * size + vec2(16.0 * sin(t * 5.0 + n), 90.0 * t);
            let turn = t * 6.0 + n;
            let d = px - petal;
            let across = vec2(d.x * cos(turn) + d.y * sin(turn), d.y * cos(turn) - d.x * sin(turn));
            let shape = 1.0 - smoothstep(0.7, 1.15, length(across / vec2(3.2, 1.9)));
            let falling = smoothstep(0.5, 0.75, twig.bloom) * smoothstep(0.35, 0.5, twig.along)
                * smoothstep(0.4, 0.6, twig.near) * smoothstep(0.0, 0.15, t) * (1.0 - smoothstep(0.6, 1.0, t));
            out = over(out, vec3(0.93, 0.85, 0.68), 0.9 * shape * falling * grown);
            continue;
        }
        let mote = start * size + vec2(8.0 * sin(t * 7.0 + n), -70.0 * t);
        let r = length(px - mote);
        let shine = loud * sin(3.14159 * t) * (exp(-r * r / 2.0) + 0.25 * exp(-r * r / 28.0));
        out = over(out, mix(accent, vec3(1.0), 0.35), shine * grown);
    }
    if out.a <= 0.0001 {
        return vec4(0.0);
    }
    return vec4(to_linear(out.rgb / out.a) * out.a, out.a);
}
