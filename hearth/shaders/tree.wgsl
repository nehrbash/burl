// The world tree: a painting that sways, with light running through its gold lines. As
// `progress` goes from 0 to 1 the bar's trunk steps out from the screen's edge, widens as
// the view turns to face it, and becomes the tree.
// image0 is the painting with goldMix and brightness already applied, image1 the arrival
// map it grows by, image2 its gold lines (red) and the glow round them (green), image3 the
// bar's trunk.
// params[0] gilt accent (linear rgb), 1 when it may move.
// params[1] the hue of the light sent up a limb (linear rgb), its strength.
// params[2] that light's head and middle, params[3].xy its tail, in uv; params[3].zw the
// hues of the bar's bark, from `bark-hues` in tokens.scm.
// params[4] the painting's place in logical pixels: x, y, width, height.
// params[5] the middle of the bar, the node's own place, x and y, and the output's height.

const SWAY = 0.0068;
const PULSE_SECONDS = 11.0;
const EMBER = vec3(1.0, 0.72, 0.30);
const GILT = vec3(1.0, 0.86, 0.55);

// `bark-tone`'s strength in tokens.scm.
const BARK = 0.4;
// The bar's trunk picture: its width and its trunk's middle, in logical pixels.
const BAR_WIDTH = 359.0;
const BAR_AXIS = 95.0;
// Where the painted trunk stands across the painting, and how wide it is.
const AXIS = 0.511;
const TRUNK = 0.151;
const BAR_TRUNK = 60.0;

// The orbs, which the wood holds still. Keep in step with the ends in routes.json.
const ORBS = array<vec2<f32>, 6>(
    vec2(0.2545, 0.2072), vec2(0.6460, 0.2132), vec2(0.6860, 0.3894),
    vec2(0.1648, 0.4070), vec2(0.8200, 0.5273), vec2(0.2115, 0.5926));

fn encode(c: vec3<f32>) -> vec3<f32> {
    let low = c * 12.92;
    let high = 1.055 * pow(max(c, vec3(0.0)), vec3(1.0 / 2.4)) - 0.055;
    return select(high, low, c <= vec3(0.0031308));
}

fn decode(c: vec3<f32>) -> vec3<f32> {
    let low = c / 12.92;
    let high = pow((max(c, vec3(0.0)) + 0.055) / 1.055, vec3(2.4));
    return select(high, low, c <= vec3(0.04045));
}

// How far the trunk has come from the bar; also in tree-scene.wgsl.
fn travel(q: f32) -> f32 {
    let t = clamp((q - 0.05) / 0.60, 0.0, 1.0);
    return t * t * t * (t * (t * 6.0 - 15.0) + 10.0);
}

// How far the tree has grown; `growth-at` in (burl tree).
fn grown(q: f32) -> f32 {
    return 1.0 - pow(1.0 - clamp((q - 0.28) / 0.72, 0.0, 1.0), 1.6);
}

fn hue_of(packed: f32) -> vec3<f32> {
    let bits = i32(packed);
    let colour = vec3(f32(bits >> 16u), f32((bits >> 8u) & 255), f32(bits & 255));
    return colour / max(dot(colour, vec3(0.2126, 0.7152, 0.0722)), 1e-4);
}

// Linear COLOUR in the scheme's hues, as limb.wgsl tones the limbs.
fn toned(colour: vec3<f32>) -> vec3<f32> {
    if u.params[3].z < 0.0 {
        return colour;
    }
    let luminance = dot(colour, vec3(0.2126, 0.7152, 0.0722));
    let tint = mix(hue_of(u.params[3].z), hue_of(u.params[3].w), smoothstep(0.03, 0.35, luminance));
    return mix(colour, min(luminance * tint, vec3(1.0)), BARK);
}

// The bar's trunk, its middle at X, WIDER than on the bar, until the growing tree has
// taken its place at each height.
fn bar_trunk(p: vec2<f32>, x: f32, wider: f32, threshold: f32) -> vec4<f32> {
    let art = u.params[4];
    let high = (p.y - art.y) / art.w;
    let arrives = select(0.58 + (0.3 - high) * 0.2, max(0.0, (0.92 - high) * 0.93), high > 0.3);
    let taper = mix(1.0, 0.3, smoothstep(arrives - 0.22, arrives + 0.06, threshold));
    let at = vec2(((p.x - x) / (wider * taper) + BAR_AXIS) / BAR_WIDTH, p.y / u.params[5].w);
    if at.x <= 0.0 || at.x >= 1.0 {
        return vec4(0.0);
    }
    let texel = textureSampleLevel(image3, samp, at, 0.0);
    if texel.a <= 0.001 {
        return vec4(0.0);
    }
    let near = (threshold - arrives) / 0.09;
    let bark = encode(toned(texel.rgb / texel.a));
    let lit = exp(-near * near) * smoothstep(0.0, 0.05, threshold);
    let straight = 1.0 - (1.0 - bark) * exp(-lit * (EMBER * 0.10 + bark * GILT * 2.6));
    let left = 1.0 - smoothstep(arrives - 0.02, arrives + 0.08, threshold);
    return vec4(decode(straight), 1.0) * texel.a * left * smoothstep(0.0, 0.05, u.progress);
}

// The painting is smaller than a scaled output, so it is enlarged with a Catmull-Rom
// curve: five bilinear reads, as its corners weigh next to nothing.
fn painting(uv: vec2<f32>) -> vec4<f32> {
    let size = vec2<f32>(textureDimensions(image0));
    let at = uv * size;
    let middle = floor(at - 0.5) + 0.5;
    let f = at - middle;
    let w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
    let w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    let w2 = f * (0.5 + f * (2.0 - 1.5 * f));
    let w3 = f * f * (-0.5 + 0.5 * f);
    let w12 = w1 + w2;
    let a = (middle - 1.0) / size;
    let b = (middle + w2 / w12) / size;
    let c = (middle + 2.0) / size;
    let sum = textureSampleLevel(image0, samp, b, 0.0) * w12.x * w12.y
        + textureSampleLevel(image0, samp, vec2(b.x, a.y), 0.0) * w12.x * w0.y
        + textureSampleLevel(image0, samp, vec2(a.x, b.y), 0.0) * w0.x * w12.y
        + textureSampleLevel(image0, samp, vec2(c.x, b.y), 0.0) * w3.x * w12.y
        + textureSampleLevel(image0, samp, vec2(b.x, c.y), 0.0) * w12.x * w3.y;
    let weight = w12.x * w12.y + w12.x * w0.y + w0.x * w12.y + w3.x * w12.y + w12.x * w3.y;
    let texel = clamp(sum / weight, vec4(0.0), vec4(1.0));
    return vec4(min(texel.rgb, vec3(texel.a)), texel.a);
}

// How far the wood at P has bent, in uv: nothing at the roots, most at the twigs.
fn bend(p: vec2<f32>, t: f32) -> vec2<f32> {
    let aspect = vec2(u.params[4].z / u.params[4].w, 1.0);
    let arm = (p - vec2(0.51, 0.60)) * aspect;
    let reach = length(arm);
    var give = pow(smoothstep(0.10, 0.75, reach), 1.3) * (1.0 - smoothstep(0.62, 0.78, p.y));
    for (var i = 0; i < 6; i++) {
        let d = (p - ORBS[i]) * aspect;
        give *= 1.0 - exp(-dot(d, d) / 0.0036);
    }
    // A gust crosses from the left; each limb answers a little after its neighbour.
    let gust = 0.65 + 0.35 * sin(t * 0.23 - p.x * 2.2);
    let limb = sin(t * 0.85 - p.x * 3.1 + p.y * 1.7) + 0.35 * sin(t * 1.37 + p.x * 5.0);
    let twig = sin(t * 2.3 + p.x * 23.0 + p.y * 17.0) * smoothstep(0.35, 0.8, reach);
    let across = vec2(-arm.y, arm.x) / max(reach, 0.001);
    let push = across * (limb * gust + 0.22 * twig) + vec2(0.35 * gust * limb, 0.0);
    return push * give * SWAY / aspect;
}

// Light round the stretch from A to B, its brightness going from KA to KB.
fn stretch(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>, ka: f32, kb: f32) -> f32 {
    let aspect = vec2(u.params[4].z / u.params[4].w, 1.0);
    let along = (b - a) * aspect;
    let from_a = (p - a) * aspect;
    let h = clamp(dot(from_a, along) / max(dot(along, along), 0.00001), 0.0, 1.0);
    let off = from_a - along * h;
    return mix(ka, kb, h) * exp(-dot(off, off) / 0.0021);
}

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let moving = u.params[0].w;
    let p = u.params[5].yz + input.uv * u.size / u.scale;
    let art = u.params[4];
    let gone = travel(u.progress);
    let x = mix(u.params[5].x, art.x + AXIS * art.z, gone);
    let progress = grown(u.progress);
    let threshold = progress * 1.04 - 0.02;
    // Seen from the bar's side the tree is as narrow as the bar's trunk.
    let narrow = BAR_TRUNK / (TRUNK * art.z);
    let place = vec2((p.x - x) / (art.z * mix(narrow, 1.0, gone)) + AXIS, (p.y - art.y) / art.w);
    var under = vec4(0.0);
    if u.progress < 1.0 {
        under = bar_trunk(p, x, mix(1.0, 0.9 / narrow, gone), threshold);
    }
    if any(place <= vec2(0.0)) || any(place >= vec2(1.0)) {
        return under;
    }
    let uv = place - bend(place, u.age) * moving * smoothstep(0.0, 4.0, u.age);
    let texel = painting(uv);
    let alpha = texel.a;
    let arrival = encode(textureSampleLevel(image1, samp, uv, 0.0).rgb).r;

    let reveal = smoothstep(arrival - 0.018, arrival + 0.018, threshold)
        * smoothstep(0.0, 0.025, progress);
    let shown = alpha * reveal;
    if shown <= 0.0 {
        return under;
    }

    // The arithmetic works on gamma-encoded colour.
    let bark = encode(texel.rgb / alpha);
    let masks = encode(textureSampleLevel(image2, samp, uv, 0.0).rgb);
    let vein = masks.r;
    let glow = masks.g;

    let edge = (arrival - threshold + 0.018) / 0.05;
    let front = exp(-edge * edge) * (1.0 - smoothstep(0.92, 1.0, progress));

    // Sap rising from the roots: a sharp head and a long tail.
    let head = fract(u.age / PULSE_SECONDS) * 1.75 - 0.15;
    let behind = head - arrival;
    let rise = select(exp(-behind * behind / 0.0010), exp(-behind / 0.11), behind > 0.0)
        * moving;
    let flow = 0.78 + 0.22 * sin(arrival * 95.0 - u.age * 2.6);
    let rest = 0.03 + 0.03 * sin(u.age * 0.7 - arrival * 5.0) * moving;

    let sap = (rest + rise * 2.0 * flow + front * 1.6);
    let sent = u.params[1].w * max(stretch(uv, u.params[2].xy, u.params[2].zw, 1.0, 0.75),
                                   stretch(uv, u.params[2].zw, u.params[3].xy, 0.75, 0.0));
    let hue = encode(u.params[1].rgb);

    // Lines burn, and the bark beside them catches the light.
    let lit = sap * (vein * GILT + glow * (EMBER * 0.16 + bark * EMBER * 1.7))
        + sent * (vein * mix(GILT, hue, 0.5) * 2.4
                  + glow * (hue * 0.4 + bark * hue * 3.0) + bark * hue * 0.9);
    let straight = 1.0 - (1.0 - min(bark, vec3(1.0))) * exp(-lit);
    return vec4(decode(straight) * shown, shown) + under * (1.0 - shown);
}
