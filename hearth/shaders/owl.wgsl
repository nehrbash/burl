// The bar's owl off its twig: the painting's own body, with wings opened out of the folded
// one's feathers. image0 is companions.png, whose first cell it is.
// params[0] its middle in the node, its height and its lean clockwise in radians;
// params[1] how high its wings are, how much their tips lag behind, how far they are open and
// how far it has settled on its twig; params[2] opacity, 1 to blink, how far it has settled on
// a limb of the tree, and 1 when `progress` is the world's camera, with which it then moves as
// tree.wgsl moves the tree; params[3] the tree's painting.
// Works in the cell's own pixels, 313 by 480.

const CELL = vec2(313.0, 480.0);
const TOP = 140.0;
const SHEET = 1254.0;
const MIDDLE = vec2(156.5, 240.0);
const PIVOT = vec2(180.0, 215.0);
const SHOULDER = vec2(168.0, 398.0); // the folded wing's top and its tip, down the cell
// Both also in tree.wgsl.
const FORK = vec2(0.487, 0.235);
const FLIGHT = 11.0;

fn climb() -> f32 {
    return clamp(u.progress, 0.0, 1.0) * u.params[2].w;
}

fn sheet(at: vec2<f32>) -> vec4<f32> {
    if any(at <= vec2(1.0)) || any(at >= CELL - 1.0) {
        return vec4(0.0);
    }
    let texels = CELL.y / (u.params[0].z * u.scale);
    let rush = 6.0 * climb() * (1.0 - climb());
    return textureSampleLevel(image0, samp, (at + vec2(0.0, TOP)) / SHEET,
                              max(0.0, log2(texels) + rush));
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

fn toe(q: vec2<f32>, a: vec2<f32>, b: vec2<f32>) -> f32 {
    let h = clamp(dot(q - a, b - a) / dot(b - a, b - a), 0.0, 1.0);
    return 1.0 - smoothstep(5.0, 8.0, length(q - a - (b - a) * h));
}

// Down to where the feathers meet the twig, which is left out for the limb to take its place.
fn hem(x: f32) -> f32 {
    if x < 68.0 { return mix(392.0, 400.0, smoothstep(50.0, 68.0, x)); }
    if x < 115.0 { return mix(400.0, 381.0, (x - 68.0) / 47.0); }
    if x < 205.0 { return mix(381.0, 370.0, (x - 115.0) / 90.0); }
    return 370.0 - 0.88 * (x - 205.0);
}

fn perched(q: vec2<f32>) -> vec4<f32> {
    var feet = max(toe(q, vec2(125.0, 374.0), vec2(138.0, 407.0)),
                   toe(q, vec2(143.0, 370.0), vec2(157.0, 401.0)));
    feet = max(feet, max(toe(q, vec2(184.0, 368.0), vec2(194.0, 397.0)),
                         toe(q, vec2(200.0, 367.0), vec2(211.0, 393.0))));
    let edge = hem(q.x) + 1.5 * sin(q.x * 0.9);
    let bird = sheet(q) * max(feet, 1.0 - smoothstep(edge - 4.0, edge + 2.0, q.y));
    let under = (q - vec2(150.0, 384.0)) / vec2(92.0, 24.0);
    return over(vec4(0.0, 0.0, 0.0, 0.6 * exp(-2.0 * dot(under, under))), bird)
        * vec4(0.88, 0.85, 0.92, 1.0);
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
    let output = u.size / u.scale;
    let art = u.params[3];
    let fork = art.xy + FORK * art.zw;
    let near = pow(FLIGHT, climb());
    let middle = mix(fork, output * vec2(0.5, 0.56), climb()) + (u.params[0].xy - fork) * near;
    let at = select(u.params[0].xy, middle, u.params[2].w > 0.5);
    let per_pixel = CELL.y / (u.params[0].z * near);
    var q = (input.uv * output - at) * per_pixel + MIDDLE - PIVOT;
    let lean = u.params[0].w;
    q = vec2(cos(lean) * q.x + sin(lean) * q.y, cos(lean) * q.y - sin(lean) * q.x) + PIVOT;
    let settled = u.params[1].w;
    let seated = u.params[2].z;
    var bird = vec4(0.0);
    if max(settled, seated) < 1.0 {
        bird = tail(q);
        bird = over(bird, wing(vec2(128.0 - q.x, q.y - 188.0)));
        bird = over(bird, wing(vec2(q.x - 252.0, q.y - 200.0)));
        bird = over(bird, body(q));
    }
    if settled > 0.0 {
        bird = mix(bird, sheet(q), settled);
    }
    if seated > 0.0 {
        bird = mix(bird, perched(q), seated);
    }
    // Close to the lens it stands dark and goes, as the bark does.
    let dark = mix(1.0, 0.35, smoothstep(0.35, 0.80, climb()));
    return lids(q, bird) * vec4(vec3(dark), 1.0) * u.params[2].x
        * (1.0 - smoothstep(0.76, 0.93, climb()));
}
