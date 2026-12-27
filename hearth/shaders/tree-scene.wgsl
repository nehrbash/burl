// The room round the dashboard tree: night sky, drifting clouds and ruins, a warm bloom
// behind the trunk and the ground it stands on; or, as `veil`, the fog over its roots.
// Composites in sRGB and is converted to linear once at the end.
// image0 cloud frames (8x4), image1 scenery (two 768px ruins, then a 512px cloud above a
// 256px planet).
// params[0] 1 to hold the clock still, 1 for the veil.
// params[1] the painting's place in logical pixels: x, y, width, height.

const TAU: f32 = 6.28318530718;

fn to_srgb(c: vec3<f32>) -> vec3<f32> {
    return select(1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, c * 12.92, c <= vec3(0.0031308));
}

fn to_linear(c: vec3<f32>) -> vec3<f32> {
    return select(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, c <= vec3(0.04045));
}

// Premultiplied sRGB from a premultiplied linear texture.
fn texel(image: texture_2d<f32>, uv: vec2<f32>) -> vec4<f32> {
    let s = textureSampleLevel(image, samp, uv, 0.0);
    if s.a <= 0.0001 {
        return vec4(0.0);
    }
    return vec4(to_srgb(s.rgb / s.a) * s.a, s.a);
}

fn over(dst: vec3<f32>, src: vec4<f32>, opacity: f32) -> vec3<f32> {
    return src.rgb * opacity + dst * (1.0 - src.a * opacity);
}

fn hash(p: vec2<f32>) -> f32 {
    return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

fn sway(t: f32, period: f32) -> f32 {
    return cos(TAU * t / period);
}

// A square of the scenery sheet, `side` across at `corner`, turned by `degrees`.
fn scenery(dst: vec3<f32>, p: vec2<f32>, corner: vec2<f32>, side: f32, degrees: f32,
           cell: vec3<f32>, mirror: bool, opacity: f32) -> vec3<f32> {
    let v = p - corner - vec2(side * 0.5);
    let a = -radians(degrees);
    var q = vec2(v.x * cos(a) - v.y * sin(a), v.x * sin(a) + v.y * cos(a)) / side + 0.5;
    if any(q < vec2(0.003)) || any(q > vec2(0.997)) {
        return dst;
    }
    if mirror {
        q.x = 1.0 - q.x;
    }
    return over(dst, texel(image1, (cell.xy + q * cell.z) / vec2(2048.0, 768.0)), opacity);
}

// The cloud frames cross-fading once round in 90 seconds.
fn clouds(uv: vec2<f32>, t: f32, density: f32) -> vec4<f32> {
    let position = fract(t / 90.0) * 32.0;
    let index = i32(position) % 32;
    let next = (index + 1) % 32;
    let q = clamp(uv, vec2(0.004), vec2(0.996));
    let sheet = vec2(8.0, 4.0);
    let cloud = mix(texel(image0, (vec2(f32(index % 8), f32(index / 8)) + q) / sheet),
                    texel(image0, (vec2(f32(next % 8), f32(next / 8)) + q) / sheet),
                    fract(position));
    return cloud * min(density, 1.0 / max(cloud.a, 0.0001));
}

fn sky(uv: vec2<f32>, p: vec2<f32>, screen: vec2<f32>, t: f32) -> vec3<f32> {
    let top = vec3(0.027, 0.047, 0.114);
    let middle = vec3(0.090, 0.141, 0.208);
    let bottom = vec3(0.149, 0.110, 0.188);
    var c = mix(mix(top, middle, clamp(uv.y * 2.0, 0.0, 1.0)), bottom,
                clamp(uv.y * 2.0 - 1.0, 0.0, 1.0));
    for (var i = 0; i < 20; i += 1) {
        let star = vec2(f32((i * 197 + 37) % 997) / 997.0, f32((i * 137 + 81) % 991) / 991.0)
            * screen;
        let side = select(1.0, 2.0, i % 4 == 0);
        if all(p >= star) && all(p < star + vec2(side)) {
            c = mix(c, vec3(0.902, 0.867, 0.812), 0.2 + f32(i % 5) * 0.1);
        }
    }
    let w = screen.x;
    c = scenery(c, p, screen * vec2(0.82, 0.06) + vec2(-1.2 * sway(t, 243.0), 3.0 * sway(t, 180.0)),
                w * 0.11, 18.0 - 0.4 * sway(t, 209.0), vec3(1536.0, 512.0, 256.0), false, 0.8);
    c = over(c, clouds(uv, t, 0.65), 0.35);
    c = scenery(c, p, screen * vec2(-0.16, 0.28) + vec2(-3.4 * sway(t, 248.0), 3.0 * sway(t, 184.0)),
                w * 0.40, -8.0 - 0.4 * sway(t, 214.0), vec3(0.0, 0.0, 768.0), false, 0.65);
    c = scenery(c, p, screen * vec2(0.84, 0.25) + vec2(3.4 * sway(t, 265.0), 3.0 * sway(t, 196.0)),
                w * 0.30, 10.0 - 0.4 * sway(t, 228.0), vec3(768.0, 0.0, 768.0), false, 0.65);
    let left = w * 0.68 * (1.0 - 0.035 * sway(t, 52.0));
    c = scenery(c, p, screen * vec2(-0.22, 0.42)
                    + screen * 0.008 * vec2(-sway(t, 105.0), sway(t, 84.0)),
                left, -9.0, vec3(1536.0, 0.0, 512.0), false, 0.3);
    let right = w * 0.63 * (1.0 - 0.035 * sway(t, 54.0));
    return scenery(c, p, screen * vec2(0.64, 0.40)
                       + screen * 0.008 * vec2(sway(t, 108.0), sway(t, 86.0)),
                   right, 12.0, vec3(1536.0, 0.0, 512.0), true, 0.3);
}

fn ground(dst: vec3<f32>, p: vec2<f32>, screen: vec2<f32>, art: vec4<f32>) -> vec3<f32> {
    let root = vec2(art.x + art.z * 0.5, art.y + art.w * 0.94);
    let x = (p.x - root.x) / screen.x;
    let horizon = root.y - screen.y * (0.19 - 0.012 * sin(x * 9.0) - 0.006 * sin(x * 23.0 + 1.0));
    let depth = (p.y - horizon) / (screen.y - horizon);
    var c = dst;
    if depth > 0.0 {
        let soil = vec3(0.098, 0.086, 0.110);
        let cover = select(mix(0.5, 1.0, clamp((depth - 0.18) / 0.27, 0.0, 1.0)),
                           depth / 0.18 * 0.5, depth < 0.18);
        c = mix(c, mix(soil, vec3(0.063, 0.055, 0.075), clamp((depth - 0.45) / 0.55, 0.0, 1.0)),
                cover);
        // Grit, coarser towards the front.
        let grain = p / vec2(3.0 + 9.0 * depth, 1.5 + 2.0 * depth);
        c += vec3(0.85, 0.76, 0.57) * 0.05 * depth * step(0.965, hash(floor(grain)));
    }
    let shade = length((p - root) / vec2(art.z * 0.6, screen.y * 0.065));
    let dark = select(mix(0.65, 0.0, clamp(shade * 2.0 - 1.0, 0.0, 1.0)),
                      mix(0.9, 0.65, shade * 2.0), shade < 0.5);
    return mix(c, vec3(0.035, 0.031, 0.043), dark);
}

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let t = select(u.age, 0.0, u.params[0].x > 0.5);
    let screen = u.size / u.scale;
    if u.params[0].y > 0.5 {
        let fog = clouds(input.uv, t, 0.55) * 0.38;
        return vec4(to_linear(fog.rgb / max(fog.a, 0.0001)) * fog.a, fog.a);
    }
    let p = input.uv * screen;
    let art = u.params[1];
    let edge = vec3(0.067, 0.071, 0.106);
    let heart = vec3(0.145, 0.129, 0.176);
    let room = mix(mix(edge, heart, clamp(input.uv.y / 0.45, 0.0, 1.0)), edge,
                   clamp((input.uv.y - 0.45) / 0.55, 0.0, 1.0));
    var c = mix(room, sky(input.uv, p, screen, t), 0.58);
    c = ground(c, p, screen, art);

    let far = length(p - vec2(art.x + art.z * 0.5, screen.y * 0.574))
        / (0.62 * max(screen.x, screen.y));
    let bark = vec3(0.420, 0.314, 0.251);
    c = mix(c, mix(vec3(0.847, 0.816, 0.682), bark, clamp(far / 0.42, 0.0, 1.0)),
            select(mix(0.09, 0.0, clamp((far - 0.42) / 0.58, 0.0, 1.0)),
                   mix(0.16, 0.09, far / 0.42), far < 0.42));
    // A dither hides the banding of the dark gradients.
    c += (hash(floor(input.uv * u.size)) - 0.5) / 255.0;
    return vec4(to_linear(max(c, vec3(0.0))), 1.0);
}
