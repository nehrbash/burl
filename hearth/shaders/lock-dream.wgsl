// The lock backdrop: Dreamscape.qml's shading over AstralScene.qml's "dream"
// scene. Everything composites in sRGB, as Qt Quick blends it, and is
// converted to linear once at the end.
// image0 dream clouds, image1 veil clouds (8x4 frames), image2 fragments
// (3x3), image3 cloud island and glass shards.
// u.progress is the arrival, 0..1. params[0].x is how much of the wallpaper
// beneath shows through the night sky, 0..1.

const TAU: f32 = 6.28318530718;

fn to_srgb(c: vec3<f32>) -> vec3<f32> {
    return select(1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, c * 12.92, c <= vec3(0.0031308));
}

fn to_linear(c: vec3<f32>) -> vec3<f32> {
    return select(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, c <= vec3(0.04045));
}

// Premultiplied sRGB from a premultiplied linear texture.
fn texel(image: texture_2d<f32>, uv: vec2<f32>, level: f32) -> vec4<f32> {
    let s = textureSampleLevel(image, samp, uv, level);
    if s.a <= 0.0001 {
        return vec4(0.0);
    }
    return vec4(to_srgb(clamp(s.rgb / s.a, vec3(0.0), vec3(1.0))) * s.a, s.a);
}

// Both premultiplied.
fn over(dst: vec4<f32>, src: vec4<f32>, opacity: f32) -> vec4<f32> {
    return src * opacity + dst * (1.0 - src.a * opacity);
}

fn paint(dst: vec4<f32>, colour: vec3<f32>, alpha: f32) -> vec4<f32> {
    return over(dst, vec4(colour, 1.0), clamp(alpha, 0.0, 1.0));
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

// The mip level that shows `texels` across `side` logical pixels.
fn level_for(texels: f32, side: f32) -> f32 {
    return clamp(log2(texels / max(side * u.scale, 1.0)), 0.0, 3.0);
}

fn fragment_cell(dst: vec4<f32>, q: vec2<f32>, cell: i32, side: f32, opacity: f32) -> vec4<f32> {
    if !inside(q) {
        return dst;
    }
    let at = vec2(f32(cell % 3), f32(cell / 3));
    return over(dst, texel(image2, (at + q) / 3.0, level_for(768.0, side)), opacity);
}

fn fragment_sprite(dst: vec4<f32>, p: vec2<f32>, screen: vec2<f32>, cell: i32, at: vec2<f32>,
                   size: f32, angle: f32, index: i32, depth: f32, opacity: f32) -> vec4<f32> {
    let t = u.age;
    let side = screen.x * size;
    let origin = screen * at - vec2(0.0, (1.0 - u.progress) * screen.y * depth);
    let period = 90.0 + f32(index) * 17.0 + depth * 50.0;
    let direction = select(1.0, -1.0, index % 2 == 1);
    let drift = vec2(-direction * depth * 80.0 * cos(TAU * t / period),
                     depth * 65.0 * cos(TAU * t / (period * 0.74)));
    let rotation = angle - depth * 9.0 * cos(TAU * t / (period * 0.86));
    let centre = origin + vec2(side * 0.5) + turn(drift, angle);
    return fragment_cell(dst, sprite(p, centre, side, rotation), cell, side, opacity);
}

fn cloud_bank(dst: vec4<f32>, p: vec2<f32>, screen: vec2<f32>, cell: i32, base: vec2<f32>,
              span: f32, depth: f32, opacity: f32) -> vec4<f32> {
    let t = u.age;
    let side = screen.x * span;
    let odd = cell % 2 == 1;
    let period = 28.0 + f32(cell) * 2.7;
    let direction = select(1.0, -1.0, odd);
    let drift = vec2(-direction * screen.x * 0.022 * cos(TAU * t / period),
                     screen.y * 0.025 * cos(TAU * t / (period * 0.8)));
    let scale = 1.0 - 0.035 * cos(TAU * t * 2.0 / period);
    let origin = screen * base - vec2(0.0, (1.0 - u.progress) * screen.y * depth);
    let rotation = select(-9.0, 12.0, odd);
    var q = sprite(p, origin + vec2(side * 0.5) + drift, side * scale, rotation);
    if !inside(q) {
        return dst;
    }
    if odd {
        q.x = 1.0 - q.x;
    }
    return over(dst, texel(image3, q * vec2(0.5, 1.0), level_for(1024.0, side)), opacity);
}

fn cloud_frame(image: texture_2d<f32>, index: i32, uv: vec2<f32>) -> vec4<f32> {
    let tile = vec2(f32(index % 8), f32(index / 8));
    return texel(image, (tile + clamp(uv, vec2(0.002), vec2(0.998))) / vec2(8.0, 4.0), 0.0);
}

fn spectral(dst: vec4<f32>, image: texture_2d<f32>, uv: vec2<f32>, period: f32, density: f32,
            opacity: f32) -> vec4<f32> {
    if any(uv < vec2(0.0)) || any(uv > vec2(1.0)) {
        return dst;
    }
    let position = fract(u.age / period) * 32.0;
    let index = i32(floor(position)) % 32;
    var cloud = mix(cloud_frame(image, index, uv), cloud_frame(image, (index + 1) % 32, uv),
                    fract(position));
    cloud *= min(density, 1.0 / max(cloud.a, 0.0001));
    return over(dst, cloud, opacity);
}

fn glass(dst: vec4<f32>, p: vec2<f32>, screen: vec2<f32>) -> vec4<f32> {
    var places = array<vec2<f32>, 8>(
        vec2(0.06, 0.2), vec2(0.17, 0.73), vec2(0.87, 0.18), vec2(0.94, 0.6),
        vec2(0.3, 0.1), vec2(0.76, 0.85), vec2(0.08, 0.88), vec2(0.74, 0.32));
    var colour = dst;
    let phase = u.age / 96.0 * TAU;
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
            colour = over(colour, texel(image3, (at + q * 256.0) / vec2(2048.0, 1024.0),
                                        level_for(256.0, side)),
                          (0.45 + f32(i % 3) * 0.15) * 0.85);
        }
    }
    return colour;
}

@fragment
fn fragment(in: VertexOut) -> @location(0) vec4<f32> {
    let screen = u.size / u.scale;
    // The view pulls back from the sky's middle as it arrives.
    let zoom = 1.0 + (1.0 - u.progress) * 1.8;
    let uv = (in.uv - 0.5) / zoom + 0.5;
    let p = uv * screen;

    let top = vec3(0.027, 0.047, 0.114);
    let middle = vec3(0.090, 0.141, 0.208);
    let bottom = vec3(0.149, 0.110, 0.188);
    let sky = select(mix(middle, bottom, (uv.y - 0.5) * 2.0), mix(top, middle, uv.y * 2.0),
                     uv.y < 0.5);
    let night = 1.0 - clamp(u.params[0].x, 0.0, 1.0);
    var colour = vec4(sky * night, night);

    for (var i = 0; i < 65; i++) {
        let star = vec2(f32((i * 197 + 37) % 997) / 997.0, f32((i * 137 + 81) % 991) / 991.0)
            * screen;
        let side = select(1.0, 2.0, i % 4 == 0);
        if all(p >= star) && all(p < star + vec2(side)) {
            colour = paint(colour, vec3(0.902, 0.867, 0.812), 0.2 + f32(i % 5) * 0.1);
        }
    }

    colour = fragment_sprite(colour, p, screen, 6, vec2(0.02, 0.02), 0.31, -12.0, 0, 0.06, 0.8);
    colour = fragment_sprite(colour, p, screen, 7, vec2(0.79, 0.06), 0.13, 18.0, 1, 0.06, 0.8);
    colour = fragment_sprite(colour, p, screen, 4, vec2(0.43, -0.06), 0.2, 13.0, 2, 0.06, 0.8);
    colour = fragment_sprite(colour, p, screen, 1, vec2(0.65, 0.32), 0.16, -17.0, 3, 0.06, 0.8);
    colour = spectral(colour, image0, uv, 28.0, 1.25, 0.85);
    colour = cloud_bank(colour, p, screen, 0, vec2(-0.28, -0.25), 0.75, 0.09, 0.85);
    colour = cloud_bank(colour, p, screen, 1, vec2(0.65, -0.17), 0.58, 0.12, 0.82);
    colour = fragment_sprite(colour, p, screen, 0, vec2(-0.11, 0.13), 0.46, -12.0, 0, 0.17, 1.0);
    colour = fragment_sprite(colour, p, screen, 2, vec2(0.75, 0.1), 0.36, 17.0, 1, 0.17, 1.0);
    colour = fragment_sprite(colour, p, screen, 5, vec2(0.61, 0.56), 0.31, -8.0, 2, 0.17, 1.0);
    colour = spectral(colour, image1, (uv - vec2(-0.08, 0.18)) / vec2(1.16, 1.0), 28.0, 1.35,
                      0.95);
    colour = cloud_bank(colour, p, screen, 2, vec2(-0.22, 0.42), 0.68, 0.23, 0.9);
    colour = cloud_bank(colour, p, screen, 3, vec2(0.64, 0.4), 0.63, 0.26, 0.9);
    colour = fragment_sprite(colour, p, screen, 3, vec2(-0.12, 0.62), 0.42, 8.0, 0, 0.3, 1.0);
    colour = fragment_sprite(colour, p, screen, 1, vec2(0.82, 0.59), 0.31, -24.0, 1, 0.3, 1.0);

    let hero = min(screen.x * 0.42, screen.y * 0.72);
    let bob = vec2(0.0, 4.0 * cos(TAU * u.age / (110.0 * 0.74)));
    let centre = vec2(screen.x * 0.5, screen.y * 0.21 + hero * 0.5) + bob;
    colour = fragment_cell(colour, sprite(p, centre, hero, 0.0), 8, hero, 1.0);
    colour = glass(colour, p, screen);

    // The arrival fades the scene in; the shading over it stays with the screen.
    let arrival = (0.25 + 0.75 * u.progress) * smoothstep(0.0, 0.4, u.age + u.progress * 0.4);
    colour *= clamp(arrival, 0.0, 1.0);
    let y = in.uv.y;
    var shade = mix(0.69, 0.188, clamp(y / 0.22, 0.0, 1.0));
    if y > 0.4 {
        shade = 0.565 * (y - 0.4) / 0.6;
    } else if y > 0.22 {
        shade = 0.188 * (0.4 - y) / 0.18;
    }
    colour = paint(colour, vec3(0.067, 0.075, 0.098), shade);

    let alpha = clamp(colour.a, 0.0, 1.0);
    return vec4(to_linear(clamp(colour.rgb / max(alpha, 0.0001), vec3(0.0), vec3(1.0))) * alpha,
                alpha);
}
