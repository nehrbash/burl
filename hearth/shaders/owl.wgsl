// The bar's owl off its twig: the painting's own body, with wings opened out of the folded
// one's feathers. image0 is companions.png, whose first cell it is.
// params[0] its middle in the node, its height and its lean clockwise in radians;
// params[1] how high its wings are, how much their tips lag behind, how far they are open and
// how far it has settled on its twig; params[2] opacity and 1 to blink.
// Works in the cell's own pixels, 313 by 480.

const CELL = vec2(313.0, 480.0);
const TOP = 140.0;
const SHEET = 1254.0;
const MIDDLE = vec2(156.5, 240.0);
const PIVOT = vec2(180.0, 215.0);
const SHOULDER = vec2(168.0, 398.0); // the folded wing's top and its tip, down the cell

fn sheet(at: vec2<f32>) -> vec4<f32> {
    if any(at <= vec2(1.0)) || any(at >= CELL - 1.0) {
        return vec4(0.0);
    }
    let texels = CELL.y / (u.params[0].z * u.scale);
    return textureSampleLevel(image0, samp, (at + vec2(0.0, TOP)) / SHEET, max(0.0, log2(texels)));
}

// Where the folded wing ends and the breast begins at the height Y.
fn seam(y: f32) -> f32 {
    if y < 205.0 { return mix(108.0, 127.0, clamp((y - 168.0) / 37.0, 0.0, 1.0)); }
    if y < 250.0 { return mix(127.0, 122.0, (y - 205.0) / 45.0); }
    if y < 300.0 { return mix(122.0, 100.0, (y - 250.0) / 50.0); }
    if y < 345.0 { return mix(100.0, 78.0, (y - 300.0) / 45.0); }
    return mix(78.0, 64.0, clamp((y - 345.0) / 53.0, 0.0, 1.0));
}

fn over(under: vec4<f32>, paint: vec4<f32>) -> vec4<f32> {
    return paint + under * (1.0 - paint.a);
}

// A wing seen from its shoulder, V reaching out from the body and down.
fn wing(v: vec2<f32>) -> vec4<f32> {
    let open = u.params[1].z;
    let up = mix(-1.25, u.params[1].x, open);
    let larger = mix(1.0, 1.5, open);
    let long = (SHOULDER.y - SHOULDER.x) * larger;
    let out = v.x * cos(up) - v.y * sin(up);
    let far = out / long;
    if far <= 0.0 || far >= 1.0 {
        return vec4(0.0);
    }
    let back = v.x * sin(up) + v.y * cos(up) + 14.0 - u.params[1].y * far * far * long;
    if back <= 0.0 {
        return vec4(0.0);
    }
    let y = mix(SHOULDER.x, SHOULDER.y, far);
    let paint = sheet(vec2(seam(y) - 3.0 - back / mix(1.0, 1.3, open), y));
    return paint * smoothstep(0.0, 3.0, back) * smoothstep(0.0, 0.03, far);
}

fn tail(q: vec2<f32>) -> vec4<f32> {
    let down = q.y - 330.0;
    let spread = 0.75 - 0.2 * clamp(down / 90.0, 0.0, 1.0);
    let at = vec2(62.0 + (q.x - 172.0) * spread, 305.0 + down);
    if down < 0.0 || at.x > seam(at.y) - 2.0 {
        return vec4(0.0);
    }
    // The painted twig has a leaf just below the feathers.
    return sheet(at) * (1.0 - smoothstep(82.0, 88.0, down));
}

fn body(q: vec2<f32>) -> vec4<f32> {
    let hem = 358.0 - 0.8 * max(0.0, q.x - 195.0) + 2.5 * sin(q.x * 0.31) + 1.5 * sin(q.x * 0.83);
    let side = select(q.x - seam(q.y), 10.0, q.y < 166.0);
    return sheet(q) * smoothstep(-1.0, 2.5, side) * (1.0 - smoothstep(hem - 7.0, hem + 3.0, q.y));
}

fn lids(q: vec2<f32>, paint: vec4<f32>) -> vec4<f32> {
    let t = u.age + 1.7;
    let since = t % 4.3;
    let shut = u.params[2].y * smoothstep(0.0, 0.07, since) * (1.0 - smoothstep(0.13, 0.22, since));
    let left = length((q - vec2(163.0, 117.0)) / vec2(18.0, 19.0));
    let right = length((q - vec2(237.0, 137.0)) / vec2(17.0, 18.0));
    let eye = 1.0 - smoothstep(0.9, 1.05, min(left, right));
    let lash = select(q.y - 117.0, q.y - 137.0, right < left);
    let lid = mix(vec3(0.60, 0.47, 0.36), vec3(0.05, 0.03, 0.02), exp(-pow((lash - 6.0) / 3.5, 2.0)));
    return vec4(mix(paint.rgb, lid * paint.a, eye * shut), paint.a);
}

@fragment
fn fragment(input: VertexOut) -> @location(0) vec4<f32> {
    let per_pixel = CELL.y / u.params[0].z;
    var q = (input.uv * u.size / u.scale - u.params[0].xy) * per_pixel + MIDDLE - PIVOT;
    let lean = u.params[0].w;
    q = vec2(cos(lean) * q.x + sin(lean) * q.y, cos(lean) * q.y - sin(lean) * q.x) + PIVOT;
    let settled = u.params[1].w;
    var bird = vec4(0.0);
    if settled < 1.0 {
        bird = tail(q);
        bird = over(bird, wing(vec2(128.0 - q.x, q.y - 188.0)));
        bird = over(bird, wing(vec2(q.x - 252.0, q.y - 200.0)));
        bird = over(bird, body(q));
    }
    if settled > 0.0 {
        bird = mix(bird, sheet(q), settled);
    }
    return lids(q, bird) * u.params[2].x;
}
