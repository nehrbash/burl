// The world tree revealed from its arrival map, a port of the Qt tree-growth
// shader. image0 is the painting with goldMix and brightness already applied,
// image1 the arrival map. params[0] = gilt accent (linear rgb), params[1].x = 1
// when the resting light pulse may travel.

const GOLD_MIX = 0.16;
const BRIGHTNESS = 0.78;
const PULSE_SECONDS = 48.0;
const LUMA = vec3(0.2126, 0.7152, 0.0722);
const GOLD = vec3(1.55, 1.08, 0.46);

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

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let texel = painting(input.uv);
    // The Qt arithmetic works on gamma-encoded premultiplied colour.
    let alpha = texel.a;
    let bark = encode(texel.rgb) * alpha;
    let arrival = encode(textureSampleLevel(image1, samp, input.uv, 0.0).rgb).r;

    // Undoes the baked gilding for the masks that read the raw painting.
    let graded = bark / BRIGHTNESS;
    let ridge = dot(graded, LUMA) / ((1.0 - GOLD_MIX) + GOLD_MIX * dot(LUMA, GOLD));
    let raw = (graded - GOLD_MIX * GOLD * ridge) / (1.0 - GOLD_MIX);

    let progress = u.progress;
    let threshold = progress * 1.04 - 0.02;
    let reveal = smoothstep(arrival - 0.018, arrival + 0.018, threshold)
        * smoothstep(0.0, 0.025, progress);
    let edge = (arrival - threshold + 0.018) / 0.026;
    let front = exp(-edge * edge) * (1.0 - smoothstep(0.92, 1.0, progress));
    var phase = 0.0;
    if u.params[1].x > 0.5 && progress > 0.98 {
        phase = fract(u.age / PULSE_SECONDS);
    }
    let pulse = pow(0.5 + 0.5 * cos(6.283185 * (arrival * 1.5 - phase)), 18.0);
    let inscription = smoothstep(0.025, 0.13, raw.r - raw.b);
    let light = encode(u.params[0].rgb) * alpha
        * (front * 0.45 + pulse * (ridge * 0.24 + inscription * 0.32));

    let shown = alpha * reveal;
    if shown <= 0.0 {
        return vec4(0.0);
    }
    let straight = min(bark + light, vec3(alpha)) / alpha;
    return vec4(decode(straight) * shown, shown);
}
