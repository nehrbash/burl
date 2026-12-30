// A medallion of the tree on a square 2.6 times as wide as itself: its glow, its
// disc, two turning rings and the ripple of arriving light. Matches the still ones
// that assets/woodland/tree/build.sh renders.
// params[0] accent rgb, energy at rest; params[1] phase, 1 when it may breathe and
// turn, how far it is lit, opacity; params[2].x flare.
// As `progress` goes from 0 to 1 it kindles in place: a spark, then the disc opening behind
// it and the rings drawn round.

const TAU = 6.28318530718;
const IVORY = vec3(0.814847, 0.768151, 0.672443);
const DISC = vec3(0.013702, 0.010330, 0.010960);
const LIT_ENERGY = 1.45;

fn over(under: vec4<f32>, color: vec3<f32>, alpha: f32) -> vec4<f32> {
    let a = clamp(alpha, 0.0, 1.0);
    return vec4(color * a, a) + under * (1.0 - a);
}

// Eases 0 to 1 and back, after a pause that sets the medallions apart.
fn breath(phase: f32) -> f32 {
    let wait = phase * 0.13;
    let rise = 1.8 + phase * 0.17;
    let fall = 2.4 + phase * 0.17;
    let t = u.age % (wait + rise + fall) - wait;
    if t < 0.0 {
        return 0.0;
    }
    let p = select(1.0 - (t - rise) / fall, t / rise, t < rise);
    return 0.5 - 0.5 * cos(p * TAU * 0.5);
}

fn stops(at: f32, energy: f32) -> f32 {
    let a = min(vec3(0.36, 0.15, 0.03) * energy, vec3(1.0));
    if at < 0.3 {
        return mix(a.x, a.y, at / 0.3);
    }
    if at < 0.65 {
        return mix(a.y, a.z, (at - 0.3) / 0.35);
    }
    return mix(a.z, 0.0, min(1.0, (at - 0.65) / 0.35));
}

// Coverage of a round-ended arc, clockwise from three o'clock in turns.
fn arc(p: vec2<f32>, radius: f32, start: f32, sweep: f32, width: f32) -> f32 {
    let along = fract(atan2(p.y, p.x) / TAU - start);
    var distance = abs(length(p) - radius);
    if along > sweep {
        let a = start * TAU;
        let b = (start + sweep) * TAU;
        distance = min(length(p - radius * vec2(cos(a), sin(a))),
                       length(p - radius * vec2(cos(b), sin(b))));
    }
    return clamp(width * 0.5 - distance + 0.5, 0.0, 1.0);
}

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let accent = u.params[0].rgb;
    let phase = u.params[1].x;
    let moving = u.params[1].y;
    let lit = u.params[1].z;
    let flare = u.params[2].x;
    let energy = mix(u.params[0].a, LIT_ENERGY, lit) + flare * 0.5;
    let p = (input.uv - 0.5) * u.size;
    let r = length(p);
    let w = u.size.x / 2.6;
    let kindled = u.progress;
    let open = smoothstep(0.12, 0.70, kindled);
    let drawn = smoothstep(0.25, 1.0, kindled);
    let burst = smoothstep(0.0, 0.25, kindled) * (1.0 - smoothstep(0.35, 1.0, kindled));

    let glow = 0.9 + 0.1 * breath(phase) * moving;
    var c = over(vec4(0.0), accent, glow * smoothstep(0.0, 0.5, kindled)
        * stops(r / (w * 1.3), energy + burst * 0.8));

    let disc = w * 0.38 * (1.0 + flare * 0.045) * open;
    c = over(c, DISC, open * clamp(disc - r + 0.5, 0.0, 1.0));
    c = over(c, IVORY, open * min(1.0, 0.35 + energy * 0.3)
        * clamp(w * 0.01 - abs(r - disc) + 0.5, 0.0, 1.0));

    let turn = fract(phase * 37.0 / 360.0 + moving * u.age / (22.0 + phase * 1.7));
    let inked = smoothstep(0.0, 0.1, drawn);
    c = over(c, IVORY, inked * min(1.0, 0.52 + energy * 0.4)
        * arc(p, w * 0.44, turn + 12.0 / 360.0, drawn * 252.0 / 360.0,
              w * mix(0.0125, 0.022, lit)));
    c = over(c, accent, inked * min(1.0, 0.45 + energy * 0.4)
        * arc(p, w * 0.49, turn + 110.0 / 360.0, drawn * 128.0 / 360.0, w * 0.015));
    let spark = r / (w * 0.07);
    c = over(c, mix(accent, vec3(1.0), 0.6), burst * exp(-spark * spark));

    let ripple = w * 0.5 * (1.0 + flare * 0.5);
    c = over(c, accent, flare * 0.5 * clamp(1.0 - abs(r - ripple), 0.0, 1.0));
    return c * u.params[1].w;
}
