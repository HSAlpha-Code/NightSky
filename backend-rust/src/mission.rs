use std::collections::VecDeque;

use crate::{
    Shared, blocking,
    catalog::Landmark,
    imagery::{self, Picture, Raster},
    projection::{Field, spherical},
    solve::decode,
};
use image::{ImageBuffer, Luma, Rgb, RgbImage, imageops};

const PROBE: u32 = 192;
const SIZE: u32 = 1000;
const MIN_COVERAGE: f64 = 0.12;

#[derive(Clone, Copy, Debug)]
pub enum Mission {
    Jwst,
    Hst,
}

struct Layer {
    name: &'static str,
    path: &'static str,
    extension: &'static str,
    order: u8,
}

impl Mission {
    pub fn from_view(view: &str) -> Option<Self> {
        match view {
            "jwst" => Some(Self::Jwst),
            "hst" => Some(Self::Hst),
            _ => None,
        }
    }
    pub fn key(self) -> &'static str {
        match self {
            Self::Jwst => "jwst",
            Self::Hst => "hst",
        }
    }
    pub fn name(self) -> &'static str {
        match self {
            Self::Jwst => "James Webb Space Telescope",
            Self::Hst => "Hubble Space Telescope",
        }
    }
    fn tint(self) -> [f32; 3] {
        match self {
            Self::Jwst => [1.25, 0.95, 0.7],
            Self::Hst => [0.9, 1.0, 1.2],
        }
    }
    fn layers(self) -> &'static [Layer] {
        match self {
            Self::Jwst => &[
                Layer {
                    name: "JWST NIRCam",
                    path: "JWST/NIRCam_Imaging",
                    extension: "png",
                    order: 15,
                },
                Layer {
                    name: "JWST MIRI",
                    path: "JWST/MIRI_Imaging",
                    extension: "png",
                    order: 13,
                },
            ],
            Self::Hst => &[
                Layer {
                    name: "Hubble ACS",
                    path: "HST/ACS",
                    extension: "jpg",
                    order: 14,
                },
                Layer {
                    name: "Hubble WFC3",
                    path: "HST/WFC3",
                    extension: "jpg",
                    order: 14,
                },
                Layer {
                    name: "Hubble WFPC2",
                    path: "HST/WFPC2",
                    extension: "jpg",
                    order: 13,
                },
            ],
        }
    }
}

async fn layers(state: &Shared, field: Field, mission: Mission) -> Vec<(&'static str, Raster)> {
    let mut images = Vec::new();
    for layer in mission.layers() {
        let url = format!(
            "{}/{}",
            state.config.esasky_url.trim_end_matches('/'),
            layer.path
        );
        match imagery::sample(state, field, &url, layer.order, layer.extension, true).await {
            Ok(Some(raster)) if raster.mask.iter().any(|&bit| bit) => {
                images.push((layer.name, raster))
            }
            Err(error) => tracing::debug!(%error, layer = layer.name, "mission layer unavailable"),
            _ => {}
        }
    }
    images
}

pub async fn locate(state: &Shared, landmark: &Landmark, mission: Mission) -> Option<Field> {
    let base_fov = landmark.detail_fov();
    let field = Field {
        ra: landmark.ra,
        dec: landmark.dec,
        fov: (base_fov * 2.).clamp(0.15, 1.),
        rotation: 0.,
        width: PROBE,
        height: PROBE,
    };
    let images = layers(state, field, mission).await;
    if images.is_empty() {
        return None;
    }
    let mut mask = vec![false; (PROBE * PROBE) as usize];
    for (_, raster) in images {
        for (covered, here) in mask.iter_mut().zip(raster.mask) {
            *covered |= here;
        }
    }
    frame(field, base_fov, &mask)
}

fn frame(field: Field, target: f64, mask: &[bool]) -> Option<Field> {
    let n = field.width as i32;
    let half = n / 2;
    let radius = ((target / field.fov) * f64::from(n) * 0.3)
        .round_ties_even()
        .clamp(8., f64::from(n / 3)) as i32;
    let (mut count, mut hits) = (0, 0);
    let (mut x0, mut x1, mut y0, mut y1) = (half, half, half, half);
    for (index, &covered) in mask.iter().enumerate() {
        let (x, y) = (index as i32 % n, index as i32 / n);
        if (x - half).pow(2) + (y - half).pow(2) <= radius.pow(2) {
            count += 1;
            hits += i32::from(covered);
        }
        if covered {
            x0 = x0.min(x);
            x1 = x1.max(x);
            y0 = y0.min(y);
            y1 = y1.max(y);
        }
    }
    if hits < 8 || f64::from(hits) < f64::from(count) * 0.05 {
        return None;
    }
    let fov = (f64::from((x1 - x0).max(y1 - y0) + 1) * 1.1 * field.fov / f64::from(n))
        .clamp(0.03, field.fov);
    let (x, y) = (f64::from(x0 + x1) / 2., f64::from(y0 + y1) / 2.);
    let px = (fov / field.fov * f64::from(n) / 2.).max(2.);
    let (x0, x1, y0, y1) = (
        (x - px).round_ties_even().max(0.) as i32,
        (x + px).round_ties_even().min(f64::from(n)) as i32,
        (y - px).round_ties_even().max(0.) as i32,
        (y + px).round_ties_even().min(f64::from(n)) as i32,
    );
    let (mut hits, mut count) = (0, 0);
    for y in y0..y1 {
        for x in x0..x1 {
            hits += i32::from(mask[(y * n + x) as usize]);
            count += 1;
        }
    }
    if count == 0 || f64::from(hits) / f64::from(count) < MIN_COVERAGE {
        return None;
    }
    let (ra, dec) = spherical(field.projection().ray(x, y));
    Some(Field {
        ra: ra.to_degrees().rem_euclid(360.),
        dec: dec.to_degrees(),
        fov,
        width: SIZE,
        height: SIZE,
        ..field
    })
}

pub struct Detail {
    pub image: Picture,
    pub credit: String,
    pub caption: String,
}

pub async fn render(state: &Shared, field: Field, mission: Mission) -> Option<Detail> {
    let (images, background) =
        tokio::join!(layers(state, field, mission), background(state, field));
    if images.is_empty() {
        return None;
    }
    blocking(state, move || compose(field, mission, images, background))
        .await
        .ok()?
        .ok()?
}

async fn background(state: &Shared, field: Field) -> (Option<RgbImage>, &'static str, bool) {
    let optical = match imagery::survey(state, field).await {
        Ok((picture, _)) => background_rgb(state, picture).await,
        Err(_) => None,
    };
    if let Some((rgb, burnt, tamed)) = optical.as_ref()
        && *burnt <= 0.15
    {
        return (Some(rgb.clone()), "DSS2 Color", *tamed);
    }
    let infrared = match imagery::cds(state, field, "CDS/P/2MASS/color").await {
        Ok(picture) => background_rgb(state, picture).await,
        Err(_) if !state.config.mirror_url.is_empty() => {
            let base = format!(
                "{}/2MASSColor",
                state.config.mirror_url.trim_end_matches('/')
            );
            if let Ok(Some(raster)) = imagery::sample(state, field, &base, 9, "jpg", false).await {
                blocking(state, move || assess(raster.rgb)).await.ok()
            } else {
                None
            }
        }
        Err(_) => None,
    };
    if let Some((rgb, burnt, tamed)) = infrared
        && optical.as_ref().is_none_or(|(_, other, _)| burnt < *other)
    {
        return (Some(rgb), "2MASS Color", tamed);
    }
    optical.map_or((None, "", false), |(rgb, _, tamed)| {
        (Some(rgb), "DSS2 Color", tamed)
    })
}

async fn background_rgb(state: &Shared, picture: Picture) -> Option<(RgbImage, f32, bool)> {
    blocking(state, move || {
        decode(&picture.bytes, 16_000_000, false)
            .ok()
            .map(|image| assess(image.into_rgb8()))
    })
    .await
    .ok()
    .flatten()
}

type Grey = ImageBuffer<Luma<f32>, Vec<f32>>;

fn luminance(rgb: &RgbImage) -> Grey {
    Grey::from_fn(rgb.width(), rgb.height(), |x, y| {
        Luma([rgb
            .get_pixel(x, y)
            .0
            .iter()
            .map(|&c| f32::from(c))
            .sum::<f32>()
            / 765.])
    })
}

fn assess(mut rgb: RgbImage) -> (RgbImage, f32, bool) {
    let lum = luminance(&rgb);
    let blur = imageops::blur(&lum, 4.);
    let mut detail = lum.clone();
    for (v, b) in detail.as_mut().iter_mut().zip(blur.into_raw()) {
        *v = (*v - b).abs();
    }
    let smoothed = imageops::blur(&detail, 3.);
    let burnt = lum
        .as_raw()
        .iter()
        .zip(smoothed.as_raw())
        .filter(|&(&l, &d)| l >= 200. / 255. && d < 3. / 255.)
        .count() as f32
        / lum.as_raw().len() as f32;
    let tamed = tone_curve(&mut rgb, &lum);
    (rgb, burnt, tamed)
}

fn pct(sorted: &[f32], fraction: f32) -> f32 {
    let rank = (sorted.len() - 1) as f32 * fraction;
    let left = sorted[rank.floor() as usize];
    let right = sorted[rank.ceil() as usize];
    left + (right - left) * rank.fract()
}

fn tone_curve(rgb: &mut RgbImage, lum: &Grey) -> bool {
    let mut levels = lum.as_raw().clone();
    let bright = levels.iter().filter(|&&x| x >= 200. / 255.).count() as f64 / levels.len() as f64;
    let mid = levels.len() / 2;
    let (_, median, _) = levels.select_nth_unstable_by(mid, f32::total_cmp);
    if bright <= 0.12 && *median <= 150. / 255. {
        return false;
    }
    let smooth = imageops::blur(lum, 2.);
    for ((level, &l), &s) in levels.iter_mut().zip(lum.as_raw()).zip(smooth.as_raw()) {
        let weight = ((s * 255. - 200.) / 40.).clamp(0., 1.);
        *level = l * (1. - weight) + s * weight;
    }
    let mut ordered = levels.clone();
    ordered.sort_unstable_by(f32::total_cmp);
    let black = pct(&ordered, 0.01);
    let white = pct(&ordered, 0.999).max(black + 1. / 255.);
    let scale = |l: f32| ((l - black) / (white - black)).clamp(0., 1.);
    let med = scale(pct(&ordered, 0.5)).min(0.999);
    let gamma = if med > 0.35 {
        (0.35_f32.ln() / med.ln()).clamp(1., 2.5)
    } else {
        1.
    };
    for ((pixel, l), &old) in rgb.pixels_mut().zip(levels).zip(lum.as_raw()) {
        let value = scale(l).powf(gamma);
        let value = if value > 0.65 {
            0.65 + 0.29 * ((value - 0.65) / 0.29 * 1.2).tanh()
        } else {
            value
        };
        let ratio = value / old.max(1. / 255.);
        pixel.0 = pixel
            .0
            .map(|c| (f32::from(c) * ratio).clamp(0., 255.) as u8);
    }
    true
}

pub fn tame(picture: Picture) -> anyhow::Result<(Picture, bool)> {
    let mut rgb = decode(&picture.bytes, 16_000_000, false)?.into_rgb8();
    let lum = luminance(&rgb);
    let changed = tone_curve(&mut rgb, &lum);
    if changed || picture.mime != "image/jpeg" {
        Ok((imagery::jpeg(&rgb)?, changed))
    } else {
        Ok((picture, false))
    }
}

// Separable sliding extrema give square morphological erosion/dilation in O(pixels).
fn extrema(input: &[f32], n: usize, radius: usize, min: bool) -> Vec<f32> {
    let sweep = |input: &[f32], transpose: bool| {
        let mut out = vec![0.; input.len()];
        let index = |line: usize, x: usize| {
            if transpose {
                x * n + line
            } else {
                line * n + x
            }
        };
        let mut deque: VecDeque<usize> = VecDeque::with_capacity(radius * 2 + 1);
        for line in 0..n {
            deque.clear();
            let mut end = 0;
            for x in 0..n {
                let start = x.saturating_sub(radius);
                while deque.front().is_some_and(|&i| i < start) {
                    deque.pop_front();
                }
                while end <= (x + radius).min(n - 1) {
                    let value = input[index(line, end)];
                    while deque.back().is_some_and(|&i| {
                        if min {
                            input[index(line, i)] >= value
                        } else {
                            input[index(line, i)] <= value
                        }
                    }) {
                        deque.pop_back();
                    }
                    deque.push_back(end);
                    end += 1;
                }
                out[index(line, x)] = input[index(line, *deque.front().unwrap())];
            }
        }
        out
    };
    sweep(&sweep(input, false), true)
}

fn layer_detail(raster: &Raster, n: usize) -> Vec<f32> {
    let sigma = n as f32 / 60.;
    let radius = (sigma / 3.).round_ties_even().max(2.) as usize;
    let mask = extrema(
        &raster
            .mask
            .iter()
            .map(|&b| f32::from(b))
            .collect::<Vec<_>>(),
        n,
        radius,
        true,
    );
    let mut grey = imageops::blur(&luminance(&raster.rgb), 0.8).into_raw();
    for (v, &mask) in grey.iter_mut().zip(&mask) {
        *v *= mask;
    }
    let radius = ((sigma as usize) | 1) / 2;
    let opened = extrema(&extrema(&grey, n, radius, true), n, radius, false);
    let mut structure: Vec<_> = grey
        .iter()
        .zip(opened)
        .map(|(&v, b)| (v - b).max(0.))
        .collect();
    let mut in_mask: Vec<_> = structure
        .iter()
        .zip(&mask)
        .filter_map(|(&v, &m)| (m > 0.).then_some(v))
        .collect();
    if in_mask.is_empty() {
        return vec![0.; n * n];
    }
    in_mask.sort_unstable_by(f32::total_cmp);
    let median = pct(&in_mask, 0.5);
    for v in &mut in_mask {
        *v = (*v - median).abs();
    }
    in_mask.sort_unstable_by(f32::total_cmp);
    let floor = median + 3. * (1.4826 * pct(&in_mask, 0.5)).max(0.5 / 255.);
    let mut positives = Vec::new();
    for v in &mut structure {
        *v = (*v - floor).max(0.);
        if *v > 0. {
            positives.push(*v);
        }
    }
    if positives.is_empty() {
        return structure;
    }
    positives.sort_unstable_by(f32::total_cmp);
    let peak = pct(&positives, 0.995).max(1. / 255.);
    let smooth = imageops::blur(&Grey::from_raw(n as u32, n as u32, mask).unwrap(), sigma);
    for (v, m) in structure.iter_mut().zip(smooth.into_raw()) {
        *v = (*v / peak * 1.5).tanh() * ((m - 0.6) * 3.).clamp(0., 1.).powi(2);
    }
    structure
}

fn compose(
    field: Field,
    mission: Mission,
    layers: Vec<(&'static str, Raster)>,
    (bg, survey, tamed): (Option<RgbImage>, &'static str, bool),
) -> anyhow::Result<Option<Detail>> {
    let n = field.width as usize;
    let mut detail = vec![0_f32; n * n];
    let mut mask = vec![false; n * n];
    let mut names = Vec::new();
    for (name, raster) in layers {
        names.push(name);
        for (bit, here) in mask.iter_mut().zip(&raster.mask) {
            *bit |= *here;
        }
        for (v, here) in detail.iter_mut().zip(layer_detail(&raster, n)) {
            *v = v.max(here);
        }
    }
    let coverage = mask.iter().filter(|&&b| b).count() as f64 / mask.len() as f64;
    if coverage < MIN_COVERAGE || !detail.iter().any(|&v| v > 0.) {
        return Ok(None);
    }
    let mut rgb = bg
        .map(|b| {
            imageops::resize(
                &b,
                field.width,
                field.height,
                imageops::FilterType::Triangle,
            )
        })
        .unwrap_or_else(|| RgbImage::from_pixel(field.width, field.height, Rgb([10; 3])));
    for (pixel, detail) in rgb.pixels_mut().zip(detail) {
        let color = pixel.0.map(f32::from);
        let lum = color.iter().sum::<f32>() / 3.;
        let tint = mission.tint();
        let mix: [f32; 3] =
            std::array::from_fn(|i| 0.5 * (color[i] / lum.max(6.)).clamp(0.4, 2.2) + 0.5 * tint[i]);
        let peak = mix.into_iter().fold(0., f32::max);
        pixel.0 = std::array::from_fn(|i| {
            let light = (detail * 230. * mix[i] / peak * (1. - 0.5 * lum / 255.)).clamp(0., 255.);
            (255. - (255. - color[i]) * (255. - light) / 255.).clamp(0., 255.) as u8
        });
    }
    let lum = luminance(&rgb);
    let final_tamed = tone_curve(&mut rgb, &lum);
    let summary = if survey.is_empty() {
        "no survey colour".into()
    } else {
        format!("colour from {survey}")
    };
    Ok(Some(Detail {
        image: imagery::jpeg(&rgb)?,
        credit: format!(
            "{} (NASA/ESA/CSA) via ESA ESASky HiPS; colour: {}",
            mission.name(),
            if survey.is_empty() { "none" } else { survey }
        ),
        caption: format!(
            "{} · {:.0}% of the field imaged · {:.0}′ field, {}{}",
            names.join(", "),
            coverage * 100.,
            field.fov * 60.,
            summary,
            if tamed || final_tamed {
                " · highlights compressed"
            } else {
                ""
            }
        ),
    }))
}
