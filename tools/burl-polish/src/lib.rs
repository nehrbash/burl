//! Rounded corners and a soft drop shadow for a screenshot.
//!
//! The shadow is the rounded rectangle blurred by a Gaussian, computed without
//! a blur pass: a blurred plain rectangle is the product of two 1-D erf
//! profiles, and the rounded corners are four small cut-outs whose blur is
//! summed directly near each corner.  That is exact for any radius and sigma,
//! and costs one multiply per output pixel plus a few hundred thousand
//! operations per corner.

use std::error::Error;
use std::io::{BufRead, Seek, Write};

#[derive(Clone, Copy, Debug)]
pub struct Params {
    pub radius: f32,
    pub sigma: f32,
    pub opacity: f32,
    pub offset_x: f32,
    pub offset_y: f32,
}

impl Default for Params {
    fn default() -> Self {
        Params {
            radius: 14.0,
            sigma: 18.0,
            opacity: 0.55,
            offset_x: 0.0,
            offset_y: 12.0,
        }
    }
}

/// Straight-alpha RGBA, 8 bits per channel, rows packed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Image {
    pub width: usize,
    pub height: usize,
    pub pixels: Vec<u8>,
}

/// Abramowitz and Stegun 7.1.26; absolute error below 1.5e-7.
fn erf(x: f64) -> f64 {
    let t = 1.0 / (1.0 + 0.327_591_1 * x.abs());
    let poly = t
        * (0.254_829_592
            + t * (-0.284_496_736
                + t * (1.421_413_741 + t * (-1.453_152_027 + t * 1.061_405_429))));
    let y = 1.0 - poly * (-x * x).exp();
    y.copysign(x)
}

/// Fraction of each pixel in an `n`×`n` corner square that lies outside the
/// rounding, indexed `[inward_y * n + inward_x]` from the corner.  A one-pixel
/// signed-distance ramp gives the anti-aliased edge.
fn corner_cutout(radius: f32, n: usize) -> Vec<f32> {
    let mut cut = vec![0.0; n * n];
    for j in 0..n {
        for i in 0..n {
            let (qx, qy) = (i as f32 + 0.5, j as f32 + 0.5);
            if qx < radius && qy < radius {
                let distance = (radius - qx).hypot(radius - qy);
                let coverage = (radius - distance + 0.5).clamp(0.0, 1.0);
                cut[j * n + i] = 1.0 - coverage;
            }
        }
    }
    cut
}

/// The blurred cut-out of one shadow corner, over the output pixels it
/// reaches.
struct CornerTile {
    x0: usize,
    y0: usize,
    width: usize,
    height: usize,
    values: Vec<f32>,
}

impl CornerTile {
    /// `cx`, `cy`: the corner's position; `sx`, `sy`: +1 when the corner's
    /// inward direction is +x / +y.
    #[allow(clippy::too_many_arguments)]
    fn new(
        cut: &[f32],
        n: usize,
        cx: f32,
        cy: f32,
        sx: f32,
        sy: f32,
        sigma: f32,
        out_w: usize,
        out_h: usize,
    ) -> Option<CornerTile> {
        let reach = 4.0 * sigma + n as f32;
        let span = |c: f32, limit: usize| {
            let lo = (c - reach).floor().max(0.0) as usize;
            let hi = ((c + reach).ceil().max(0.0) as usize).min(limit);
            (lo, hi)
        };
        let (x0, x1) = span(cx, out_w);
        let (y0, y1) = span(cy, out_h);
        if x0 >= x1 || y0 >= y1 {
            return None;
        }
        let (width, height) = (x1 - x0, y1 - y0);
        let norm = 1.0 / (sigma * (2.0 * std::f32::consts::PI).sqrt());
        let gauss = |d: f32| norm * (-d * d / (2.0 * sigma * sigma)).exp();
        // Cut-out cell k sits at the corner plus (k + 0.5) inward.
        let weights = |origin: usize, len: usize, c: f32, s: f32| {
            let mut w = vec![0.0f32; len * n];
            for p in 0..len {
                let centre = (origin + p) as f32 + 0.5;
                for k in 0..n {
                    w[p * n + k] = gauss(centre - (c + s * (k as f32 + 0.5)));
                }
            }
            w
        };
        let gx = weights(x0, width, cx, sx);
        let gy = weights(y0, height, cy, sy);
        // Separable in the sum: first collapse each cut-out row against x.
        let mut by_column = vec![0.0f32; width * n];
        for x in 0..width {
            for j in 0..n {
                let row = &cut[j * n..(j + 1) * n];
                let g = &gx[x * n..(x + 1) * n];
                by_column[x * n + j] = row.iter().zip(g).map(|(c, g)| c * g).sum();
            }
        }
        let mut values = vec![0.0f32; width * height];
        for y in 0..height {
            let g = &gy[y * n..(y + 1) * n];
            for x in 0..width {
                let column = &by_column[x * n..(x + 1) * n];
                values[y * width + x] = column.iter().zip(g).map(|(a, g)| a * g).sum();
            }
        }
        Some(CornerTile {
            x0,
            y0,
            width,
            height,
            values,
        })
    }

    fn subtract_row(&self, y: usize, row: &mut [f32]) {
        if y < self.y0 || y >= self.y0 + self.height {
            return;
        }
        let values = &self.values[(y - self.y0) * self.width..][..self.width];
        for (s, v) in row[self.x0..self.x0 + self.width].iter_mut().zip(values) {
            *s -= v;
        }
    }
}

/// Integral of a unit Gaussian over [a, b) for each pixel centre: the blur of
/// one axis of the shadow rectangle.
fn blurred_span(len: usize, a: f32, b: f32, sigma: f32) -> Vec<f32> {
    let scale = 1.0 / (f64::from(sigma) * std::f64::consts::SQRT_2);
    (0..len)
        .map(|p| {
            let c = p as f64 + 0.5;
            (0.5 * (erf((c - f64::from(a)) * scale) - erf((c - f64::from(b)) * scale))) as f32
        })
        .collect()
}

pub fn polish(src: &Image, params: &Params) -> Image {
    let (w, h) = (src.width, src.height);
    let sigma = params.sigma.max(0.01);
    let radius = params.radius.clamp(0.0, w.min(h) as f32 / 2.0);
    let n = radius.ceil() as usize;
    let cut = corner_cutout(radius, n);

    // Beyond 3 sigma the shadow rounds to zero alpha.
    let reach = 3.0 * sigma;
    let pad = |toward: f32| (reach + toward).ceil().max(0.0) as usize;
    let (left, right) = (pad(-params.offset_x), pad(params.offset_x));
    let (top, bottom) = (pad(-params.offset_y), pad(params.offset_y));
    let (out_w, out_h) = (w + left + right, h + top + bottom);

    let sx0 = left as f32 + params.offset_x;
    let sy0 = top as f32 + params.offset_y;
    let (sx1, sy1) = (sx0 + w as f32, sy0 + h as f32);
    let columns = blurred_span(out_w, sx0, sx1, sigma);
    let rows = blurred_span(out_h, sy0, sy1, sigma);
    let tiles: Vec<CornerTile> = if n == 0 {
        Vec::new()
    } else {
        [
            (sx0, sy0, 1.0, 1.0),
            (sx1, sy0, -1.0, 1.0),
            (sx0, sy1, 1.0, -1.0),
            (sx1, sy1, -1.0, -1.0),
        ]
        .into_iter()
        .filter_map(|(cx, cy, dx, dy)| {
            CornerTile::new(&cut, n, cx, cy, dx, dy, sigma, out_w, out_h)
        })
        .collect()
    };

    // Image-corner coverage, by inward offset; 1 outside the corner squares.
    let coverage = |x: usize, y: usize| -> f32 {
        let ix = x.min(w - 1 - x);
        let iy = y.min(h - 1 - y);
        if ix < n && iy < n {
            1.0 - cut[iy * n + ix]
        } else {
            1.0
        }
    };

    let mut out = vec![0u8; out_w * out_h * 4];
    let mut shadow = vec![0.0f32; out_w];
    for y in 0..out_h {
        let ry = rows[y] * params.opacity;
        for (s, cx) in shadow.iter_mut().zip(&columns) {
            *s = ry * cx;
        }
        for tile in &tiles {
            tile.subtract_row(y, &mut shadow);
        }
        let row = &mut out[y * out_w * 4..(y + 1) * out_w * 4];
        let inside_y = y >= top && y < top + h;
        for (x, px) in row.chunks_exact_mut(4).enumerate() {
            let shadow_alpha = shadow[x].clamp(0.0, 1.0);
            if !inside_y || x < left || x >= left + w {
                px[3] = (shadow_alpha * 255.0 + 0.5) as u8;
                continue;
            }
            let (ix, iy) = (x - left, y - top);
            let s = &src.pixels[(iy * w + ix) * 4..][..4];
            let cov = coverage(ix, iy);
            if s[3] == 255 && cov >= 1.0 {
                px.copy_from_slice(s);
                continue;
            }
            // Source over a black shadow, straight alpha.
            let a_src = f32::from(s[3]) / 255.0 * cov;
            let a_out = a_src + shadow_alpha * (1.0 - a_src);
            if a_out <= 0.0 {
                continue;
            }
            let k = a_src / a_out;
            for c in 0..3 {
                px[c] = (f32::from(s[c]) * k + 0.5) as u8;
            }
            px[3] = (a_out * 255.0 + 0.5) as u8;
        }
    }
    Image {
        width: out_w,
        height: out_h,
        pixels: out,
    }
}

pub fn decode<R: BufRead + Seek>(input: R) -> Result<Image, Box<dyn Error>> {
    let mut decoder = png::Decoder::new(input);
    decoder.set_transformations(png::Transformations::normalize_to_color8());
    let mut reader = decoder.read_info()?;
    let mut buf = vec![0; reader.output_buffer_size().ok_or("image too large")?];
    let info = reader.next_frame(&mut buf)?;
    let (width, height) = (info.width as usize, info.height as usize);
    buf.truncate(info.buffer_size());
    let pixels = match info.color_type {
        png::ColorType::Rgba => buf,
        png::ColorType::Rgb => buf
            .chunks_exact(3)
            .flat_map(|p| [p[0], p[1], p[2], 255])
            .collect(),
        png::ColorType::GrayscaleAlpha => buf
            .chunks_exact(2)
            .flat_map(|p| [p[0], p[0], p[0], p[1]])
            .collect(),
        png::ColorType::Grayscale => buf.iter().flat_map(|&g| [g, g, g, 255]).collect(),
        png::ColorType::Indexed => return Err("palette was not expanded".into()),
    };
    if width == 0 || height == 0 {
        return Err("empty image".into());
    }
    Ok(Image {
        width,
        height,
        pixels,
    })
}

pub fn encode<W: Write>(image: &Image, output: W) -> Result<(), Box<dyn Error>> {
    let mut encoder = png::Encoder::new(output, image.width as u32, image.height as u32);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    encoder.set_compression(png::Compression::Fast);
    let mut writer = encoder.write_header()?;
    writer.write_image_data(&image.pixels)?;
    writer.finish()?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn solid(width: usize, height: usize) -> Image {
        let pixels = (0..width * height)
            .flat_map(|i| [i as u8, 90, 200, 255])
            .collect();
        Image {
            width,
            height,
            pixels,
        }
    }

    fn alpha(img: &Image, x: usize, y: usize) -> u8 {
        img.pixels[(y * img.width + x) * 4 + 3]
    }

    #[test]
    fn erf_matches_reference_values() {
        for (x, want) in [
            (0.0, 0.0),
            (0.5, 0.520_499_877_8),
            (1.0, 0.842_700_792_9),
            (-2.0, -0.995_322_265_0),
        ] {
            assert!((erf(x) - want).abs() < 2e-7, "erf({x})");
        }
    }

    #[test]
    fn interior_is_untouched_and_corners_are_cut() {
        let src = solid(80, 60);
        let p = Params::default();
        let out = polish(&src, &p);
        let left = (3.0 * p.sigma).ceil() as usize;
        let top = (3.0 * p.sigma - p.offset_y).ceil() as usize;
        assert_eq!(out.width, 80 + 2 * left);
        assert_eq!(
            out.height,
            60 + top + (3.0 * p.sigma + p.offset_y).ceil() as usize
        );
        for (x, y) in [(20, 20), (40, 1), (1, 30), (79, 30)] {
            let o = ((y + top) * out.width + x + left) * 4;
            assert_eq!(&out.pixels[o..o + 4], &src.pixels[(y * 80 + x) * 4..][..4]);
        }
        // The extreme corner pixel shows only shadow, well below opaque.
        assert!(alpha(&out, left, top) < 128);
    }

    #[test]
    fn shadow_matches_brute_force_blur_of_the_rounded_mask() {
        let (w, h) = (40, 30);
        let p = Params {
            radius: 6.0,
            sigma: 3.0,
            opacity: 1.0,
            offset_x: 2.0,
            offset_y: 4.0,
        };
        let src = Image {
            width: w,
            height: h,
            pixels: vec![0; w * h * 4],
        };
        let out = polish(&src, &p);
        let n = 6;
        let cut = corner_cutout(p.radius, n);
        let left = (3.0 * p.sigma - p.offset_x).ceil() as i64;
        let top = (3.0 * p.sigma - p.offset_y).ceil() as i64;
        let norm = 1.0 / (2.0 * std::f64::consts::PI * f64::from(p.sigma).powi(2));
        let mut worst = 0i32;
        for y in 0..out.height as i64 {
            for x in 0..out.width as i64 {
                let mut sum = 0.0f64;
                for my in 0..h as i64 {
                    for mx in 0..w as i64 {
                        let ix = mx.min(w as i64 - 1 - mx) as usize;
                        let iy = my.min(h as i64 - 1 - my) as usize;
                        let m = if ix < n && iy < n {
                            1.0 - f64::from(cut[iy * n + ix])
                        } else {
                            1.0
                        };
                        let dx = (x - left - mx) as f64 - f64::from(p.offset_x);
                        let dy = (y - top - my) as f64 - f64::from(p.offset_y);
                        sum += m
                            * norm
                            * (-(dx * dx + dy * dy) / (2.0 * f64::from(p.sigma).powi(2))).exp();
                    }
                }
                let want = (sum.min(1.0) * 255.0 + 0.5) as i32;
                worst = worst.max((want - i32::from(alpha(&out, x as usize, y as usize))).abs());
            }
        }
        assert!(worst <= 2, "worst alpha error {worst}");
    }

    #[test]
    fn png_round_trip_keeps_pixels() {
        let src = solid(17, 9);
        let mut bytes = Vec::new();
        encode(&src, &mut bytes).unwrap();
        assert_eq!(decode(std::io::Cursor::new(bytes)).unwrap(), src);
    }

    #[test]
    fn tiny_images_clamp_the_radius() {
        let out = polish(&solid(3, 2), &Params::default());
        assert!(out.width > 3 && out.height > 2);
    }
}
