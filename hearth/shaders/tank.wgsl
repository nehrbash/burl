// A level rising in a round-cornered tank to u.progress of its height.
// params[0] colour; params[1].x the corner radius in logical pixels.

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let radius = u.params[1].x * u.scale;
    let p = input.uv * u.size;
    let q = abs(p - u.size * 0.5) - u.size * 0.5 + radius;
    let edge = length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - radius;
    let surface = p.y - (1.0 - u.progress) * u.size.y;
    let alpha = u.params[0].a * clamp(0.5 - edge, 0.0, 1.0) * clamp(surface + 0.5, 0.0, 1.0);
    return vec4(u.params[0].rgb * alpha, alpha);
}
