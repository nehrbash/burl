// Boughs of the crown rushing past as the camera climbs from the tree to the launcher's sky.
// `progress` is the world's camera: 0 at the tree, 1 in the sky.
// Composites in sRGB, as the art was painted, and is converted to linear once at the end.
// image0 and image1 are painted limbs, their base on the left.

const ASPECT: f32 = 0.4166;
// How far the camera flies, in heights of the screen at which a bough is as painted.
const FLIGHT: f32 = 3.5;
const COUNT: i32 = 7;
const TAPS: i32 = 7;
// Each from the farthest to the nearest: its place about the line of flight, its distance
// and its length. It reaches inward from its own side.
const PLACES = array<vec4<f32>, 7>(
    vec4(0.80, -0.62, 3.75, 1.25), vec4(-0.86, 0.30, 3.45, 1.30), vec4(0.92, 0.42, 3.10, 1.45),
    vec4(-0.78, -0.56, 2.80, 1.25), vec4(0.98, -0.10, 2.45, 1.35), vec4(-0.96, 0.02, 2.15, 1.30),
    vec4(0.74, 0.78, 1.95, 1.20));
const TURNS = array<f32, 7>(0.42, -0.34, -0.50, 0.48, 0.06, -0.10, -0.72);

fn to_srgb(c: vec3<f32>) -> vec3<f32> {
    return select(1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, c * 12.92, c <= vec3(0.0031308));
}

fn to_linear(c: vec3<f32>) -> vec3<f32> {
    return select(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, c <= vec3(0.04045));
}

fn limb(i: i32, uv: vec2<f32>) -> vec4<f32> {
    if any(uv <= vec2(0.0)) || any(uv >= vec2(1.0)) {
        return vec4(0.0);
    }
    if i % 2 == 0 {
        return textureSampleLevel(image0, samp, uv, 0.0);
    }
    return textureSampleLevel(image1, samp, uv, 0.0);
}

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let c = u.progress;
    if c <= 0.0 || c >= 1.0 {
        return vec4(0.0);
    }
    let screen = u.size / u.scale;
    let p = (input.uv * screen - screen * vec2(0.5, 0.46)) / screen.y;
    let speed = 4.0 * c * (1.0 - c);
    let grain = fract(52.9829189 * fract(dot(input.position.xy, vec2(0.06711056, 0.00583715))));
    var sum = vec4(0.0);
    for (var i = 0; i < COUNT; i++) {
        let place = PLACES[i];
        let distance = place.z - c * FLIGHT;
        let seen = smoothstep(0.16, 0.34, distance) * (1.0 - smoothstep(1.7, 2.6, distance))
            * smoothstep(0.05, 0.30, c);
        if seen <= 0.0 {
            continue;
        }
        let side = sign(place.x);
        let a = TURNS[i] * side;
        var limbs = vec4(0.0);
        // Smeared along the flight, more the nearer it is.
        let smear = 0.035 * speed / max(distance, 0.35);
        for (var j = 0; j < TAPS; j++) {
            let back = 1.0 - smear * (f32(j) + grain) / f32(TAPS);
            let v = (p * back * distance - place.xy) / place.w;
            var q = vec2(v.x * cos(a) + v.y * sin(a), v.y * cos(a) - v.x * sin(a));
            q.x *= -side;
            limbs += limb(i, vec2(q.x + 0.5, q.y / ASPECT + 0.5));
        }
        limbs /= f32(TAPS);
        if limbs.a <= 0.001 {
            continue;
        }
        let bark = to_srgb(limbs.rgb / limbs.a);
        let luminance = dot(bark, vec3(0.299, 0.587, 0.114));
        // The tree's mauve wood, against the light when it is close.
        let wood = mix(vec3(luminance) * vec3(0.98, 0.90, 1.02), bark, 0.30)
            * mix(0.22, 0.80, smoothstep(0.30, 1.8, distance));
        let alpha = limbs.a * seen;
        sum = vec4(wood * alpha, alpha) + sum * (1.0 - alpha);
    }
    if sum.a <= 0.0 {
        return vec4(0.0);
    }
    return vec4(to_linear(sum.rgb / sum.a) * sum.a, sum.a);
}
