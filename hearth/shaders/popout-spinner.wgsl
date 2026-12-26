// The popouts' CircularIndicator: an arc that turns and breathes around its square.
// params[0] colour (linear).

const TAU: f32 = 6.28318530718;

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let side = min(u.size.x, u.size.y);
    let p = (input.uv - 0.5) * u.size;
    let width = max(2.0, side / 12.0);
    let radius = side * 0.5 - width;
    let turn = fract(atan2(p.y, p.x) / TAU - u.age * 0.8);
    let sweep = 0.45 + 0.25 * sin(u.age * TAU / 1.6);
    let ends = smoothstep(0.0, 0.02, turn) * (1.0 - smoothstep(sweep - 0.02, sweep, turn));
    let ring = clamp((width * 0.5 - abs(length(p) - radius)) * u.scale + 0.5, 0.0, 1.0);
    let alpha = u.params[0].a * ring * ends;
    return vec4(u.params[0].rgb * alpha, alpha);
}
