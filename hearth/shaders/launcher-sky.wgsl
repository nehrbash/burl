// The launcher sky, with its meteor and ground haze. Everything composites in
// sRGB and is converted to linear once at the end.
// image0 sky clouds, image1 veil clouds (8x4 frames), image2 fragments
// (2x2 of cells 1,4,6,7), image3 cloud island and glass shards.

const TAU: f32 = 6.28318530718;

// params[0].x holds the clock still.
fn clock() -> f32 {
    return select(u.age, 0.0, u.params[0].x > 0.5);
}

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

fn paint(dst: vec3<f32>, colour: vec3<f32>, alpha: f32) -> vec3<f32> {
    return mix(dst, colour, clamp(alpha, 0.0, 1.0));
}

fn turn(v: vec2<f32>, degrees: f32) -> vec2<f32> {
    let a = radians(degrees);
    return vec2(v.x * cos(a) - v.y * sin(a), v.x * sin(a) + v.y * cos(a));
}

// Position of `p` inside a square sprite, 0..1 when it hits.
fn sprite(p: vec2<f32>, centre: vec2<f32>, side: f32, degrees: f32) -> vec2<f32> {
    return turn(p - centre, -degrees) / side + 0.5;
}

fn inside(q: vec2<f32>) -> bool {
    return all(q >= vec2(0.002)) && all(q <= vec2(0.998));
}

fn fragment_sprite(dst: vec3<f32>, p: vec2<f32>, screen: vec2<f32>, slot: i32, at: vec2<f32>,
                   size: f32, angle: f32, index: i32, depth: f32, opacity: f32) -> vec3<f32> {
    let t = clock();
    let zoom = select(u.camera.z, 1.0, u.camera.z <= 0.0);
    let parallax = 0.1 + depth * 0.3;
    let side = screen.x * size;
    let scale = pow(zoom, parallax);
    let origin = screen * at + u.camera.xy * parallax
        - vec2(0.0, (1.0 - u.progress) * screen.y * (0.8 + depth));
    let period = 90.0 + f32(index) * 17.0 + depth * 50.0;
    let direction = select(1.0, -1.0, index % 2 == 1);
    let drift = vec2(-direction * screen.x * 0.014 * cos(TAU * t / period),
                     screen.y * 0.02 * cos(TAU * t / (period * 0.74)));
    let rotation = angle - depth * 9.0 * cos(TAU * t / (period * 0.86));
    let centre = origin + vec2(side * 0.5) + turn(drift, angle) * scale;
    let q = sprite(p, centre, side * scale, rotation);
    if !inside(q) {
        return dst;
    }
    let cell = vec2(f32(slot % 2), f32(slot / 2));
    return over(dst, texel(image2, (cell + q) * 0.5), opacity);
}

fn cloud_bank(dst: vec3<f32>, p: vec2<f32>, screen: vec2<f32>, cell: i32, base: vec2<f32>,
              span: f32, depth: f32, opacity: f32) -> vec3<f32> {
    let t = clock();
    let side = screen.x * span;
    let odd = cell % 2 == 1;
    let period = 28.0 + f32(cell) * 2.7;
    let direction = select(1.0, -1.0, odd);
    let drift = vec2(-direction * screen.x * 0.022 * cos(TAU * t / period),
                     screen.y * 0.025 * cos(TAU * t / (period * 0.8)));
    let scale = 1.0 - 0.035 * cos(TAU * t * 2.0 / period);
    let origin = screen * base - vec2(0.0, (1.0 - u.progress) * screen.y * (0.7 + depth));
    let rotation = select(-9.0, 12.0, odd);
    var q = sprite(p, origin + vec2(side * 0.5) + drift, side * scale, rotation);
    if !inside(q) {
        return dst;
    }
    if odd {
        q.x = 1.0 - q.x;
    }
    return over(dst, texel(image3, q * vec2(0.5, 1.0)), opacity);
}

fn cloud_frame(image: texture_2d<f32>, index: i32, uv: vec2<f32>) -> vec4<f32> {
    let tile = vec2(f32(index % 8), f32(index / 8));
    return texel(image, (tile + clamp(uv, vec2(0.002), vec2(0.998))) / vec2(8.0, 4.0));
}

fn spectral(dst: vec3<f32>, image: texture_2d<f32>, uv: vec2<f32>, period: f32, density: f32,
            opacity: f32) -> vec3<f32> {
    if any(uv < vec2(0.0)) || any(uv > vec2(1.0)) {
        return dst;
    }
    let position = fract(clock() / period) * 32.0;
    let index = i32(floor(position)) % 32;
    var cloud = mix(cloud_frame(image, index, uv), cloud_frame(image, (index + 1) % 32, uv),
                    fract(position));
    cloud *= min(density, 1.0 / max(cloud.a, 0.0001));
    return over(dst, cloud, opacity);
}

fn glass(dst: vec3<f32>, p: vec2<f32>, screen: vec2<f32>) -> vec3<f32> {
    var places = array<vec2<f32>, 8>(
        vec2(0.06, 0.2), vec2(0.17, 0.73), vec2(0.87, 0.18), vec2(0.94, 0.6),
        vec2(0.3, 0.1), vec2(0.76, 0.85), vec2(0.08, 0.88), vec2(0.74, 0.32));
    var colour = dst;
    let phase = clock() / 96.0 * TAU;
    for (var i = 0; i < 8; i++) {
        let f = f32(i);
        let offset = f * 2.39996;
        let side = min(screen.y * (0.04 + f32(i % 3) * 0.017), 100.0);
        let corner = screen * places[i]
            + vec2(sin(phase + offset) * (8.0 + f * 2.0),
                   cos(phase * f32(1 + i % 2) + offset) * (12.0 + f * 2.0));
        let q = sprite(p, corner + vec2(side * 0.5), side,
                       f * 37.0 - 80.0 + sin(phase + offset) * 12.0);
        if inside(q) {
            let at = vec2(1024.0 + f32(i % 4) * 256.0, f32(i / 4) * 256.0);
            colour = over(colour, texel(image3, (at + q * 256.0) / vec2(2048.0, 1024.0)),
                          (0.45 + f32(i % 3) * 0.15) * 0.85);
        }
    }
    return colour;
}

fn meteor(dst: vec3<f32>, p: vec2<f32>, screen: vec2<f32>) -> vec3<f32> {
    // The streak starts when the reveal is 45% through.
    let t = clock() - 0.09;
    if t < 0.0 || t > 1.04 {
        return dst;
    }
    let start = screen * vec2(0.12, 0.10);
    let finish = screen * vec2(0.62, 0.28);
    let s = clamp((t - 0.14) / 0.9, 0.0, 1.0);
    let head = mix(start, finish, s * s);
    let back = -normalize(finish - start);
    let span = screen.x * 0.42;
    let rel = p - head;
    let along = dot(rel, back);
    let across = abs(rel.x * back.y - rel.y * back.x);
    if along < 0.0 || along > span {
        return dst;
    }
    let fade = min(t / 0.14, 1.0) * clamp(1.0 - (t - 0.66) / 0.38, 0.0, 1.0);
    let alpha = 0.85 * (1.0 - along / span) * fade * clamp(1.3 - across, 0.0, 1.0);
    return paint(dst, vec3(0.953, 0.906, 0.788), alpha);
}

@fragment
fn fragment(in: VertexOut) -> @location(0) vec4<f32> {
    let screen = u.size / u.scale;
    let p = in.uv * screen;

    let top = vec3(0.027, 0.047, 0.114);
    let middle = vec3(0.090, 0.141, 0.208);
    let bottom = vec3(0.149, 0.110, 0.188);
    var colour = select(mix(middle, bottom, (in.uv.y - 0.5) * 2.0),
                        mix(top, middle, in.uv.y * 2.0), in.uv.y < 0.5);

    for (var i = 0; i < 65; i++) {
        let star = vec2(f32((i * 197 + 37) % 997) / 997.0, f32((i * 137 + 81) % 991) / 991.0)
            * screen;
        let side = select(1.0, 2.0, i % 4 == 0);
        if all(p >= star) && all(p < star + vec2(side)) {
            colour = paint(colour, vec3(0.902, 0.867, 0.812), 0.2 + f32(i % 5) * 0.1);
        }
    }

    colour = fragment_sprite(colour, p, screen, 2, vec2(0.03, 0.03), 0.17, -24.0, 0, 0.06, 0.8);
    colour = fragment_sprite(colour, p, screen, 3, vec2(0.48, 0.16), 0.07, 28.0, 1, 0.06, 0.8);
    colour = spectral(colour, image0, in.uv, 36.0, 1.25, 0.4);
    colour = cloud_bank(colour, p, screen, 0, vec2(-0.28, 0.57), 0.75, 0.09, 0.45);
    colour = cloud_bank(colour, p, screen, 1, vec2(0.65, 0.64), 0.58, 0.12, 0.4);
    colour = spectral(colour, image1, (in.uv - vec2(-0.08, 0.18)) / vec2(1.16, 1.0), 28.0, 1.35,
                      0.35);
    colour = cloud_bank(colour, p, screen, 2, vec2(-0.22, 0.81), 0.68, 0.23, 0.9);
    colour = cloud_bank(colour, p, screen, 3, vec2(0.64, 0.85), 0.63, 0.26, 0.9);
    colour = fragment_sprite(colour, p, screen, 0, vec2(0.07, 0.83), 0.13, -8.0, 0, 0.3, 1.0);
    colour = fragment_sprite(colour, p, screen, 1, vec2(0.86, 0.88), 0.11, 12.0, 1, 0.3, 1.0);
    colour = glass(colour, p, screen);
    colour = meteor(colour, p, screen);

    let ground = (p.y - screen.y * (1.12 * u.progress + 0.8)) / (screen.y * 0.55);
    if ground > 0.0 && ground < 1.0 {
        let shaded = vec3(0.290, 0.204, 0.145);
        let edge = vec3(0.184, 0.129, 0.090);
        if ground < 0.42 {
            colour = paint(colour, shaded, ground / 0.42 * 0.42);
        } else {
            let k = (ground - 0.42) / 0.58;
            colour = paint(colour, mix(shaded, edge, k), mix(0.42, 0.85, k));
        }
    }

    let alpha = clamp(u.progress, 0.0, 1.0);
    return vec4(to_linear(colour) * alpha, alpha);
}
