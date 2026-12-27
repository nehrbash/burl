// One frame of a page-turn sheet, tilted about its centre. image0 is the sheet.
// params[0] the frame's x, y, width and height in sheet pixels; params[1] the book's
// width and height as fractions of the node's, its clockwise turn in radians, opacity.

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let frame = u.params[0];
    let book = u.params[1].xy * u.size;
    let p = (input.uv - 0.5) * u.size;
    let c = cos(u.params[1].z);
    let s = sin(u.params[1].z);
    let at = vec2(p.x * c + p.y * s, p.y * c - p.x * s) / book + 0.5;
    if any(at < vec2(0.0)) || any(at > vec2(1.0)) {
        return vec4(0.0);
    }
    let shrink = frame.z / book.x;
    let level = max(0.0, log2(shrink));
    // Half a texel of the level in use keeps the neighbouring frames out.
    let margin = vec2(0.5 * exp2(ceil(level)));
    let texel = clamp(frame.xy + at * frame.zw, frame.xy + margin, frame.xy + frame.zw - margin);
    return textureSampleLevel(image0, samp, texel / vec2<f32>(textureDimensions(image0)), level)
        * u.params[1].w;
}
