// What lies behind the tree and the launcher's sky: night, stars, drifting clouds and ruins,
// a warm bloom behind the trunk and the ground it stands on; or, as `veil`, the fog over
// its roots. The camera climbs with `progress`, every layer sinking and growing by its
// nearness. While `progress` goes from -1 to 0 the trunk brings the night with it from the
// bar, and the camera then draws back.
// Composites in sRGB and is converted to linear once at the end.
// image0 cloud frames (8x4), image1 scenery (two 768px ruins, then a 512px cloud above a
// 256px planet).
// params[0] 1 to hold the clock still, 1 for the veil, 1 when `progress` is the camera:
// 0 at the tree, 1 and more in the sky; then how far left the tree has moved, in pixels,
// which every layer follows by its nearness; for the veil, how thick it is.
// params[1] the painting's place in logical pixels: x, y, width, height.
// params[2].x the middle of the bar.

const TAU: f32 = 6.28318530718;
// As far as the rooms move, in heights; `pan-heights` in (burl launcher world).
const CLIMB: f32 = 1.12;
// Where the painted trunk stands across the painting, as in tree.wgsl.
const AXIS: f32 = 0.511;
const TRUNK: f32 = 0.151;
const BAR_TRUNK: f32 = 60.0;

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

// How far the trunk has come from the bar; also in tree.wgsl.
fn travel(q: f32) -> f32 {
    let t = clamp((q - 0.03) / 0.67, 0.0, 1.0);
    return t * t * t * (t * (t * 6.0 - 15.0) + 10.0);
}

// The tree's size; also in tree.wgsl.
fn nearness(q: f32, small: f32) -> f32 {
    let rise = smoothstep(0.03, 0.52, q);
    let back = 1.0 - pow(1.0 - clamp((q - 0.40) / 0.60, 0.0, 1.0), 3.0);
    return pow(small, 1.0 - rise) * pow(1.75, rise * (1.0 - back));
}

// How much of the night covers the desktop at P: it spreads as smoke from the trunk at X.
fn cover(p: vec2<f32>, screen: vec2<f32>, t: f32, q: f32, x: f32) -> f32 {
    let mist = clouds(p / screen, t, 1.0).a - 0.5;
    let swirl = 0.03 * sin(p.y / screen.y * 7.0 + q * 5.0) + 0.02 * sin(p.y / screen.y * 17.0 - q * 8.0);
    let edge = mix(-0.12, 1.35, smoothstep(0.0, 0.60, q));
    let off = abs(p.x - x) / screen.x + 0.22 * mist + swirl;
    return 1.0 - smoothstep(edge - 0.34, edge, off);
}

// P as a layer of NEARNESS sees it when the camera has come closer by ZOOM.
fn closer(p: vec2<f32>, eye: vec2<f32>, zoom: f32, nearness: f32) -> vec2<f32> {
    return eye + (p - eye) / pow(zoom, nearness);
}

// A square of the scenery sheet, `side` across at `corner`, turned by `degrees` and
// `haze` of the way into the night's colour.
fn scenery(dst: vec3<f32>, p: vec2<f32>, corner: vec2<f32>, side: f32, degrees: f32,
           cell: vec3<f32>, mirror: bool, haze: f32, opacity: f32) -> vec3<f32> {
    let v = p - corner - vec2(side * 0.5);
    let a = -radians(degrees);
    var q = vec2(v.x * cos(a) - v.y * sin(a), v.x * sin(a) + v.y * cos(a)) / side + 0.5;
    if any(q < vec2(0.003)) || any(q > vec2(0.997)) {
        return dst;
    }
    if mirror {
        q.x = 1.0 - q.x;
    }
    var art = texel(image1, (cell.xy + q * cell.z) / vec2(2048.0, 768.0));
    art = vec4(mix(art.rgb, vec3(0.098, 0.106, 0.169) * art.a, haze), art.a);
    return over(dst, art, opacity);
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

fn night(y: f32) -> vec3<f32> {
    let top = vec3(0.027, 0.047, 0.114);
    let middle = vec3(0.090, 0.141, 0.208);
    let bottom = vec3(0.149, 0.110, 0.188);
    return mix(mix(top, middle, clamp(y * 2.0, 0.0, 1.0)), bottom, clamp(y * 2.0 - 1.0, 0.0, 1.0));
}

fn stars(dst: vec3<f32>, p: vec2<f32>, t: f32) -> vec3<f32> {
    let cell = floor(p / 84.0);
    let seed = hash(cell);
    if seed < 0.42 {
        return dst;
    }
    let at = (cell + 0.1 + 0.8 * vec2(hash(cell + 17.0), hash(cell + 41.0))) * 84.0;
    let size = 0.55 + 0.75 * pow(hash(cell + 5.0), 4.0);
    let glint = 0.75 + 0.25 * sin(t * (0.35 + seed) + seed * 40.0);
    let tint = mix(vec3(0.98, 0.86, 0.74), vec3(0.74, 0.84, 1.0), hash(cell + 9.0));
    let light = clamp(size + 0.5 - length(p - at), 0.0, 1.0) * (0.16 + 0.5 * seed * seed) * glint;
    return mix(dst, tint, light);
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
        let fog = clouds(input.uv, t, 0.55) * 0.38 * u.params[0].w;
        return vec4(to_linear(fog.rgb / max(fog.a, 0.0001)) * fog.a, fog.a);
    }
    let pan = select(0.0, clamp(u.progress, 0.0, 1.0), u.params[0].z > 0.5);
    let uv = input.uv;
    let p = uv * screen;
    let w = screen.x;
    let climb = CLIMB * screen.y * pan;
    let opening = 1.0 + min(u.progress, 0.0);
    let entering = u.params[0].z > 0.5 && opening < 1.0;
    var art = art_place();
    var turn = u.params[0].w;
    var covered = 1.0;
    var zoom = pow(3.2, pan);
    let eye = screen * vec2(0.5, 0.52);
    if entering {
        let axis = art.x + AXIS * art.z;
        covered = cover(input.uv * screen, screen, t, opening,
                        mix(u.params[2].x, axis, travel(opening)));
        if covered <= 0.0 {
            return vec4(0.0);
        }
        zoom = max(1.0, nearness(opening, BAR_TRUNK / (TRUNK * art.z)));
        let away = (1.0 - travel(opening)) * (axis - u.params[2].x);
        art.x -= away;
        turn += away;
    }

    // The gradients differ by little, so blending them shows no edge on the way up.
    let edge = vec3(0.067, 0.071, 0.106);
    let heart = vec3(0.145, 0.129, 0.176);
    let room = mix(mix(edge, heart, clamp(uv.y / 0.45, 0.0, 1.0)), edge,
                   clamp((uv.y - 0.45) / 0.55, 0.0, 1.0));
    let sky = night(uv.y);
    var c = mix(mix(room, sky, 0.58), sky, pan);
    c = stars(c, p - vec2(-0.03 * turn, climb * 0.04), t);
    c = scenery(c, p, screen * vec2(0.82, 0.06 + 0.98 * pan)
                    + vec2(-1.2 * sway(t, 243.0) - 0.06 * turn, 3.0 * sway(t, 180.0)),
                w * 0.11, 18.0 - 0.4 * sway(t, 209.0), vec3(1536.0, 512.0, 256.0), false,
                0.35, 1.0);

    if pan < 1.0 {
        // Each lies wholly below the frame once the camera is up.
        c = over(c, clouds(uv - vec2(0.0, pan * 0.5), t, 0.65), 0.2 * (1.0 - pan));
        let left = w * 0.68 * (1.0 - 0.035 * sway(t, 52.0));
        let right = w * 0.63 * (1.0 - 0.035 * sway(t, 54.0));
        let ruins = closer(p, eye, zoom, 0.45);
        let banks = closer(p, eye, zoom, 0.70);
        c = scenery(c, ruins, screen * vec2(-0.16, 0.28) + vec2(-3.4 * sway(t, 248.0) - 0.20 * turn,
                                                            3.0 * sway(t, 184.0) + climb * 0.78),
                    w * 0.40, -8.0 - 0.4 * sway(t, 214.0), vec3(0.0, 0.0, 768.0), false, 0.6, 1.0);
        c = scenery(c, ruins, screen * vec2(0.84, 0.25) + vec2(3.4 * sway(t, 265.0) - 0.20 * turn,
                                                           3.0 * sway(t, 196.0) + climb * 0.80),
                    w * 0.30, 10.0 - 0.4 * sway(t, 228.0), vec3(768.0, 0.0, 768.0), false, 0.66,
                    1.0);
        c = scenery(c, banks, screen * vec2(-0.26, 0.42) + vec2(-0.32 * turn, climb * 0.88)
                        + screen * 0.008 * vec2(-sway(t, 105.0), sway(t, 84.0)),
                    left, -9.0, vec3(1536.0, 0.0, 512.0), false, 0.62, 0.92);
        c = scenery(c, banks, screen * vec2(0.68, 0.40) + vec2(-0.32 * turn, climb * 0.88)
                        + screen * 0.008 * vec2(sway(t, 108.0), sway(t, 86.0)),
                    right, 12.0, vec3(1536.0, 0.0, 512.0), true, 0.62, 0.92);
        let soil = closer(p, vec2(art.x + art.z * 0.5, eye.y), zoom, 1.0);
        c = ground(c, soil - vec2(0.0, climb), screen, art);
    }

    let far = length(p - vec2(art.x + art.z * 0.5, screen.y * 0.574 + climb))
        / (0.62 * max(screen.x, screen.y));
    let bark = vec3(0.420, 0.314, 0.251);
    c = mix(c, mix(vec3(0.847, 0.816, 0.682), bark, clamp(far / 0.42, 0.0, 1.0)),
            (1.0 - pan) * select(mix(0.09, 0.0, clamp((far - 0.42) / 0.58, 0.0, 1.0)),
                                 mix(0.16, 0.09, far / 0.42), far < 0.42));
    // The frame's edges darken; it belongs to the lens, so it fades instead of sinking.
    let rim = length(p - screen * vec2(0.5, 0.46)) / (0.58 * max(screen.x, screen.y));
    c = mix(c, vec3(0.184, 0.129, 0.090),
            0.58 * (1.0 - pan) * clamp((rim - 0.58) / 0.42, 0.0, 1.0));
    // A dither hides the banding of the dark gradients.
    c += (hash(floor(uv * u.size)) - 0.5) / 255.0;
    return vec4(to_linear(max(c, vec3(0.0))), 1.0) * covered;
}

fn art_place() -> vec4<f32> {
    return u.params[1];
}
