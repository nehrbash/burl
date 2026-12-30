// The limb that leaves the bar's trunk above the cards and arches over and round the canopy's
// preview, with leaves that fall from it now and then.
// Composites in sRGB, as the art was painted, and is converted to linear once at the end.
// image0 is the painted arch, image1 how far along its growth each part of it comes.
// params[0] the painting's x, y, width and height in pixels.
// params[1] the preview's, which leaves fall behind.
// params[2] seed, 1 to sway, and last the hue of the bark's shadows as `bark-hues` in
// tokens.scm packs it.
// params[3] accent (linear), and the hue of the bark's lights.

const PI: f32 = 3.14159265359;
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

fn hue(packed: f32) -> vec3<f32> {
    let bits = i32(packed);
    let colour = vec3(f32(bits >> 16u), f32((bits >> 8u) & 255), f32(bits & 255));
    return colour / max(dot(colour, vec3(0.2126, 0.7152, 0.0722)), 1e-4);
}

// Linear COLOUR in the scheme's hues at its own luminance, as Hearth's image.wgsl tones art.
fn toned(colour: vec3<f32>) -> vec3<f32> {
    if u.params[2].w < 0.0 {
        return colour;
    }
    let luminance = dot(colour, vec3(0.2126, 0.7152, 0.0722));
    let tint = mix(hue(u.params[2].w), hue(u.params[3].w), smoothstep(0.03, 0.35, luminance));
    return mix(colour, min(luminance * tint, vec3(1.0)), BARK);
}

fn hash(n: f32) -> f32 {
    return fract(sin(n * 127.1 + 311.7) * 43758.5453);
}

fn uv_along(px: vec2<f32>) -> f32 {
    return (px.x - u.params[0].x) / u.params[0].z;
}

// Premultiplied, linear; none where the arch has yet to grow.
fn arch(px: vec2<f32>) -> vec4<f32> {
    let frame = u.params[0];
    let uv = (px - frame.xy) / frame.zw;
    if any(uv <= vec2(0.0)) || any(uv >= vec2(1.0)) {
        return vec4(0.0);
    }
    let along = textureSampleLevel(image1, samp, uv, 0.0).r;
    let shown = smoothstep(0.0, 0.03, u.progress * 1.04 - along);
    if shown <= 0.0 {
        return vec4(0.0);
    }
    // The whole arch breathes, most at its tip.
    let sway = u.params[2].y * u.progress * (0.6 + 4.0 * along)
        * vec2(sin(u.age * 0.7 + along * 5.0), sin(u.age * 0.9 + along * 7.0 + 1.0));
    let at = uv + sway / frame.zw;
    // Four samples a pixel, as an unscaled screen draws the art under its own size.
    let reach = 0.25 / u.scale / frame.zw;
    var texel = vec4(0.0);
    for (var i = 0; i < 4; i += 1) {
        let offset = reach * vec2(f32(i % 2) * 2.0 - 1.0, f32(i / 2) * 2.0 - 1.0);
        texel += 0.25 * textureSampleLevel(image0, samp, at + offset, 0.0);
    }
    return texel * shown;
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

fn falling(dst: vec4<f32>, px: vec2<f32>) -> vec4<f32> {
    let frame = u.params[0];
    let card = u.params[1];
    if all(px > card.xy) && all(px < card.xy + card.zw) {
        return dst;
    }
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
        let from_x = frame.x + frame.z * mix(0.12, 0.94, hash(n + 2.0 + turn_ * 7.0));
        let at = vec2(from_x + 26.0 * sin(t * 13.0 + n) + 60.0 * t, frame.y + frame.w * (0.12 + 0.8 * t));
        let size = 15.0 * smoothstep(0.0, 0.06, t) * (1.0 - smoothstep(0.85, 1.0, t));
        out = leaf(out, px, at, 1.2 * sin(t * 13.0 + n + 0.8) + 1.2, size, hash(n + 4.0));
    }
    return out;
}

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let px = input.uv * u.size / u.scale;
    var out = vec4(0.0, 0.0, 0.0, 0.5 * arch(px - vec2(3.0, 10.0)).a);
    let texel = arch(px);
    if texel.a > 0.0 {
        let colour = to_srgb(toned(texel.rgb / texel.a));
        let grey = dot(colour, vec3(0.2126, 0.7152, 0.0722));
        let growing = 1.0 - smoothstep(0.97, 1.0, u.progress);
        // The tone of the limbs under it, darkest at the trunk.
        let clear = smoothstep(0.0, 0.7, uv_along(px));
        let wood = max(mix(vec3(grey), colour, 0.66) - mix(0.11, 0.05, clear), vec3(0.0))
            * mix(0.72, 0.92, clear);
        out = over(out, wood + to_srgb(u.params[3].rgb) * growing * 0.25 * grey, texel.a);
    }
    if u.params[2].y > 0.5 {
        out = falling(out, px);
    }
    if out.a <= 0.0001 {
        return vec4(0.0);
    }
    return vec4(to_linear(out.rgb / out.a) * out.a, out.a);
}
