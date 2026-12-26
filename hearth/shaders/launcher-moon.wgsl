// The launcher's moon: glow, two seals and the phase-shaded art, composited in
// sRGB.
// image0 is the painted moon; params[0] = (phase, diameter, centre x, centre y)
// and params[1].x holds the clock still.

const TAU: f32 = 6.28318530718;

fn to_srgb(c: vec3<f32>) -> vec3<f32> {
    return select(1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, c * 12.92, c <= vec3(0.0031308));
}

fn to_linear(c: vec3<f32>) -> vec3<f32> {
    return select(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, c <= vec3(0.04045));
}

fn turn(v: vec2<f32>, a: f32) -> vec2<f32> {
    return vec2(v.x * cos(a) - v.y * sin(a), v.x * sin(a) + v.y * cos(a));
}

fn blend(below: vec4<f32>, above: vec4<f32>) -> vec4<f32> {
    return above + below * (1.0 - above.a);
}

fn stroke(distance: f32, px: f32) -> f32 {
    return clamp(1.0 - abs(distance) / px, 0.0, 1.0);
}

// A celestial seal in units of the moon's diameter; `px` is one pixel.
fn seal(p: vec2<f32>, diameter: f32, rotation: f32, px: f32) -> f32 {
    let q = turn(p, -rotation);
    let r = length(q);
    var cover = 0.0;
    var rings = array<f32, 3>(0.98, 0.88, 0.65);
    for (var i = 0; i < 3; i++) {
        cover = max(cover, 0.55 * stroke(r - diameter * rings[i] * 0.5, px));
    }
    for (var i = 0; i < 12; i++) {
        let angle = f32(i) * TAU / 12.0;
        let rel = turn(q - vec2(cos(angle), sin(angle)) * diameter * 0.465, -angle);
        let extent = vec2(select(1.5, 3.5, i % 3 == 0) * px, 0.5 * px);
        if all(abs(rel) <= extent + vec2(0.5 * px)) {
            cover = 1.0;
        }
    }
    let diamond = (abs(q.x) + abs(q.y) - diameter * 0.48 * 0.70711) * 0.70711;
    return max(cover, 0.5 * stroke(diamond, px));
}

fn moon_art(uv: vec2<f32>, phase: f32, ritual: f32) -> vec4<f32> {
    let s = textureSampleLevel(image0, samp, uv, 0.0);
    var art = vec4(0.0);
    if s.a > 0.0001 {
        art = vec4(to_srgb(s.rgb / s.a) * s.a, s.a);
    }
    // The painted disc occupies 80% of the sprite; the corona stays emissive.
    let p = (uv - vec2(0.5, 0.485)) / 0.4;
    let radius = length(p);
    let normal = vec3(p.x, -p.y, sqrt(max(0.0, 1.0 - dot(p, p))));
    let angle = phase * TAU;
    let day = smoothstep(-0.025, 0.055, dot(normal, vec3(sin(angle), 0.0, -cos(angle))));
    let disc = 1.0 - smoothstep(0.96, 1.015, radius);
    let shade = mix(vec3(0.16, 0.12, 0.24), vec3(1.0), day);
    let gold = smoothstep(0.04, 0.2, art.g - art.b) * smoothstep(0.15, 0.55, art.g);
    let sweep = pow(0.5 + 0.5 * cos(atan2(p.y, p.x) - ritual), 10.0);
    let breath = 0.5 + 0.5 * sin(ritual * 8.0);
    var rgb = art.rgb * mix(vec3(1.12 + breath * 0.22), shade, disc);
    rgb += vec3(1.0, 0.62, 0.2) * gold * (0.3 + sweep * 0.85) * disc;
    return vec4(min(rgb, vec3(art.a)), art.a);
}

@fragment
fn fragment(in: VertexOut) -> @location(0) vec4<f32> {
    let screen = u.size / u.scale;
    let phase = u.params[0].x;
    let zoom = select(u.camera.z, 1.0, u.camera.z <= 0.0);
    let diameter = u.params[0].y * pow(zoom, 0.16);
    let centre = u.params[0].zw + u.camera.xy * 0.09
        - vec2(0.0, 0.896 * screen.y * (1.0 - u.progress));
    let p = (in.uv * screen - centre) / diameter;
    if length(p) > 1.3 {
        return vec4(0.0);
    }
    let px = 1.0 / diameter;
    let ritual = fract(select(u.age, 0.0, u.params[1].x > 0.5) / 48.0) * TAU;
    let glow = 0.5 + 0.5 * sin(ritual * 8.0);
    let lit = (1.0 - cos(phase * TAU)) / 2.0;

    let r = length(p) / 1.3;
    var halo = select(mix(0.3, 0.0, (r - 0.3) / 0.7), mix(1.0, 0.3, r / 0.3), r < 0.3);
    halo = clamp(halo, 0.0, 1.0) * (0.28 + lit * 0.18 + glow * 0.12);
    var sum = vec4(vec3(0.678, 0.271, 0.400) * halo, halo);

    let outer = seal(p, 1.08, radians(15.0) + ritual, px) * (0.55 + glow * 0.2);
    sum = blend(sum, vec4(vec3(0.929, 0.667, 0.475) * outer, outer));

    let uv = p + vec2(0.5);
    if all(uv >= vec2(0.0)) && all(uv <= vec2(1.0)) {
        sum = blend(sum, moon_art(uv, phase, ritual));
    }

    let inner = seal(p, 0.76, -ritual * 2.0, px) * (0.18 + glow * 0.16);
    sum = blend(sum, vec4(vec3(1.0, 0.824, 0.557) * inner, inner));

    if sum.a <= 0.0001 {
        return vec4(0.0);
    }
    let alpha = sum.a * clamp(u.progress, 0.0, 1.0);
    return vec4(to_linear(sum.rgb / sum.a) * alpha, alpha);
}
