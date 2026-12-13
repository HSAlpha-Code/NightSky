use std::{
    collections::{BTreeSet, HashMap},
    sync::Arc,
    time::Duration,
};

use axum::{
    Json,
    body::Bytes,
    extract::{State, rejection::JsonRejection},
    http::{HeaderMap, HeaderName, HeaderValue, StatusCode, header},
    response::{IntoResponse, Response},
};
use futures_util::{StreamExt, stream};
use image::{ImageEncoder, Rgb, RgbImage, RgbaImage};
use moka::future::Cache;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    ApiError, App, Shared, blocking, in_range,
    projection::{Field, Vector, dot, spherical},
    solve::decode,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Provider {
    Dss,
    Nasa,
}

impl Provider {
    pub fn parse(key: &str) -> Option<Self> {
        match key {
            "dss2_color" => Some(Self::Dss),
            "nasa_starmap_2020" | "skyview_mellinger" => Some(Self::Nasa),
            _ => None,
        }
    }

    fn key(self) -> &'static str {
        match self {
            Self::Dss => "dss2_color",
            Self::Nasa => "nasa_starmap_2020",
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Dss => "DSS2 Color",
            Self::Nasa => "NASA Deep Star Maps 2020",
        }
    }

    pub fn credit(self) -> &'static str {
        match self {
            Self::Dss => "DSS2 Color via CDS hips2fits (Strasbourg)",
            Self::Nasa => {
                "NASA/Goddard Space Flight Center Scientific Visualization Studio. Gaia DR2: ESA/Gaia/DPAC."
            }
        }
    }

    fn covers(self, fov: f64) -> bool {
        self == Self::Dss || fov >= 5.0
    }

    fn coverage(self) -> &'static str {
        match self {
            Self::Dss => "all-sky",
            Self::Nasa => "all-sky (wide fields >= 5 degrees)",
        }
    }

    fn metadata(self) -> Value {
        let (description, service) = match self {
            Self::Dss => (
                "Digitized Sky Survey 2 colour composite. Sharp for both wide fields and star close-ups.",
                "hips2fits",
            ),
            Self::Nasa => (
                "NASA's catalog-rendered optical star map. Best for wide sky fields.",
                "nasa_starmap_local",
            ),
        };
        json!({"key":self.key(), "name":self.name(), "description":description, "wavelength":"optical",
            "coverage":self.coverage(), "all_sky":true, "supports_detail":self == Self::Dss, "service":service, "credit":self.credit()})
    }
}

#[derive(Clone)]
pub struct Picture {
    pub bytes: Bytes,
    pub mime: &'static str,
}

#[derive(Clone)]
struct Cutout {
    picture: Picture,
    credit: &'static str,
}

type Tile = Option<Arc<RgbaImage>>;

pub struct Caches {
    cutouts: Cache<String, Cutout>,
    tiles: Cache<String, Tile>,
    down: Cache<&'static str, ()>,
}

impl Caches {
    pub fn new() -> Self {
        Self {
            cutouts: Cache::builder()
                .max_capacity(48 * 1024 * 1024)
                .weigher(|_: &String, v: &Cutout| v.picture.bytes.len() as u32)
                .time_to_live(Duration::from_secs(86400))
                .build(),
            tiles: Cache::builder()
                .max_capacity(64 * 1024 * 1024)
                .weigher(|_: &String, v: &Tile| {
                    v.as_ref().map_or(1024, |i| i.as_raw().len() as u32)
                })
                .time_to_live(Duration::from_secs(86400))
                .build(),
            down: Cache::builder()
                .max_capacity(4)
                .time_to_live(Duration::from_secs(120))
                .build(),
        }
    }
}

pub async fn providers(State(state): State<Shared>) -> Json<Value> {
    Json(json!({"default":state.config.default_provider,
        "providers":[Provider::Dss.metadata(),Provider::Nasa.metadata()]}))
}

#[derive(Deserialize)]
pub struct ImageRequest {
    ra: f64,
    dec: f64,
    fov: f64,
    #[serde(default)]
    rotation: f64,
    #[serde(default)]
    provider: String,
    #[serde(default = "width")]
    width: u32,
    #[serde(default = "height")]
    height: u32,
}

fn width() -> u32 {
    1200
}
fn height() -> u32 {
    1600
}

pub async fn sky_image(
    State(state): State<Shared>,
    request: Result<Json<ImageRequest>, JsonRejection>,
) -> Result<Response, ApiError> {
    let Json(d) = request.map_err(|e| ApiError::invalid(e.body_text()))?;
    if !in_range(d.ra, -360., 720.)
        || !in_range(d.dec, -90., 90.)
        || !in_range(d.fov, 0.001, 120.)
        || !d.rotation.is_finite()
        || d.provider.len() > 64
        || !(64..=3000).contains(&d.width)
        || !(64..=3000).contains(&d.height)
        || d.width * d.height > 3_000_000
    {
        return Err(ApiError::invalid("Invalid sky field or image dimensions."));
    }
    let field = Field {
        ra: d.ra.rem_euclid(360.),
        dec: d.dec,
        fov: d.fov,
        rotation: d.rotation.rem_euclid(360.),
        width: d.width,
        height: d.height,
    };
    let provider = provider(&state, &d.provider)?;
    let (actual, cutout, fallback) = fetch_sky(&state, field, provider).await?;
    let mut headers = HeaderMap::new();
    for (k, v) in [
        ("content-type", cutout.picture.mime),
        ("cache-control", "no-store"),
        ("x-provider", actual.key()),
        ("x-provider-name", actual.name()),
        ("x-credit", cutout.credit),
        (
            "x-fallback-used",
            if fallback.is_some() { "true" } else { "false" },
        ),
    ] {
        headers.insert(HeaderName::from_static(k), HeaderValue::from_static(v));
    }
    if let Some((reason, message)) = fallback {
        headers.insert("x-fallback-reason", HeaderValue::from_static(reason));
        headers.insert(
            "x-fallback-message",
            HeaderValue::from_str(&message).map_err(ApiError::internal)?,
        );
    }
    Ok((headers, cutout.picture.bytes).into_response())
}

pub fn provider(state: &App, key: &str) -> Result<Provider, ApiError> {
    Provider::parse(if key.trim().is_empty() {
        &state.config.default_provider
    } else {
        key.trim()
    })
    .ok_or_else(|| ApiError::invalid(format!("Unknown provider {key:?}.")))
}

async fn fetch_sky(
    state: &Shared,
    field: Field,
    requested: Provider,
) -> Result<(Provider, Cutout, Option<(&'static str, String)>), ApiError> {
    let (reason, message) = if requested.covers(field.fov) {
        match cutout(state, field, requested).await {
            Ok(picture) => return Ok((requested, picture, None)),
            Err(error) => tracing::warn!(provider = requested.key(), %error, "cutout unavailable"),
        }
        (
            "PROVIDER_UNAVAILABLE",
            format!("{} is unavailable right now", requested.name()),
        )
    } else {
        (
            "NO_COVERAGE",
            format!(
                "{} does not cover this field ({})",
                requested.name(),
                requested.coverage()
            ),
        )
    };
    let other = if requested == Provider::Dss {
        Provider::Nasa
    } else {
        Provider::Dss
    };
    if other.covers(field.fov)
        && let Ok(picture) = cutout(state, field, other).await
    {
        return Ok((
            other,
            picture,
            Some((
                reason,
                format!("{message}; showing {} instead.", other.name()),
            )),
        ));
    }
    if reason == "NO_COVERAGE" {
        Err(ApiError::no_coverage(format!(
            "{message}, and no fallback provider is available."
        )))
    } else {
        Err(ApiError::unavailable(
            "Sky image services are unavailable right now. Please try again later.",
        ))
    }
}

pub async fn survey(state: &Shared, field: Field) -> Result<(Picture, &'static str), ApiError> {
    cutout(state, field, Provider::Dss)
        .await
        .map(|c| (c.picture, c.credit))
        .map_err(|_| {
            ApiError::unavailable("DSS2 Color is unavailable right now. Please try again later.")
        })
}

fn cutout_key(field: Field, provider: Provider) -> String {
    // Reuse nearby wide fields, but never round a close-up by a whole pixel.
    // At the minimum FOV, 0.001 degrees is the entire image width.
    let precision = if field.fov >= 0.002 * f64::from(field.width.max(field.height)) {
        3
    } else {
        9
    };
    format!(
        "{}|{:.precision$}|{:.precision$}|{:.precision$}|{:.3}|{}x{}",
        provider.key(),
        field.ra,
        field.dec,
        field.fov,
        field.rotation,
        field.width,
        field.height
    )
}

async fn cutout(
    state: &Shared,
    field: Field,
    provider: Provider,
) -> Result<Cutout, Arc<anyhow::Error>> {
    let key = cutout_key(field, provider);
    state
        .imagery
        .cutouts
        .try_get_with(key, async {
            match provider {
                Provider::Dss => {
                    if state.imagery.down.get("cds").await.is_none() {
                        match cds(state, field, "CDS/P/DSS2/color").await {
                            Ok(picture) => {
                                return Ok(Cutout {
                                    picture,
                                    credit: provider.credit(),
                                });
                            }
                            Err(error) => {
                                let client_error = error
                                    .downcast_ref::<reqwest::Error>()
                                    .and_then(reqwest::Error::status)
                                    .is_some_and(|s| s.is_client_error());
                                if !client_error {
                                    state.imagery.down.insert("cds", ()).await;
                                }
                                tracing::debug!(%error, "CDS request failed");
                            }
                        }
                    }
                    anyhow::ensure!(!state.config.mirror_url.is_empty(), "HiPS mirror disabled");
                    let base =
                        format!("{}/DSSColor", state.config.mirror_url.trim_end_matches('/'));
                    let raster = sample(state, field, &base, 9, "jpg", false)
                        .await?
                        .ok_or_else(|| anyhow::anyhow!("no DSS2 tiles"))?;
                    let picture = blocking(state, move || jpeg(&raster.rgb))
                        .await
                        .map_err(work_error)??;
                    Ok(Cutout {
                        picture,
                        credit: "DSS2 Color via ESA ESASky HiPS",
                    })
                }
                Provider::Nasa => {
                    let panorama = state
                        .panorama
                        .get_or_try_init(|| async {
                            let dir = state.config.assets.join("panorama_packs/8k");
                            blocking(state, move || Panorama::load(&dir).map(Arc::new))
                                .await
                                .map_err(work_error)?
                        })
                        .await?
                        .clone();
                    let picture = blocking(state, move || panorama.render(field))
                        .await
                        .map_err(work_error)??;
                    Ok(Cutout {
                        picture,
                        credit: provider.credit(),
                    })
                }
            }
        })
        .await
}

fn work_error(e: ApiError) -> anyhow::Error {
    anyhow::anyhow!("{}", e.2)
}

pub async fn limited_response(response: reqwest::Response, cap: usize) -> anyhow::Result<Bytes> {
    anyhow::ensure!(
        response.content_length().is_none_or(|n| n <= cap as u64),
        "upstream response too large"
    );
    let mut stream = response.bytes_stream();
    let mut bytes = Vec::new();
    while let Some(chunk) = stream.next().await {
        let chunk = chunk?;
        anyhow::ensure!(
            bytes.len() + chunk.len() <= cap,
            "upstream response too large"
        );
        bytes.extend_from_slice(&chunk);
    }
    Ok(bytes.into())
}

pub async fn cds(state: &Shared, f: Field, survey: &str) -> anyhow::Result<Picture> {
    let params = [
        ("hips", survey.to_string()),
        ("ra", format!("{:.6}", f.ra)),
        ("dec", format!("{:.6}", f.dec)),
        ("fov", format!("{:.6}", f.fov)),
        ("width", f.width.to_string()),
        ("height", f.height.to_string()),
        ("projection", "TAN".into()),
        ("coordsys", "icrs".into()),
        // CDS rotates the projection clockwise as seen in the image, matching FITS PC.
        ("rotation_angle", format!("{:.3}", f.rotation)),
        ("format", "jpg".into()),
    ];
    let permit = state.network.acquire().await?;
    let response = state
        .client
        .get(&state.config.cds_url)
        .query(&params)
        .send()
        .await?
        .error_for_status()?;
    anyhow::ensure!(
        response
            .headers()
            .get(header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .is_some_and(|s| s.starts_with("image/")),
        "CDS returned a non-image"
    );
    let data = limited_response(response, 16 * 1024 * 1024).await?;
    drop(permit);
    let mime = if data.starts_with(b"\x89PNG\r\n\x1a\n") {
        "image/png"
    } else if data.starts_with(b"\xff\xd8\xff") {
        "image/jpeg"
    } else {
        anyhow::bail!("CDS returned an unsupported image");
    };
    let checked = data.clone();
    blocking(state, move || decode(&checked, 16_000_000, false).map(drop))
        .await
        .map_err(work_error)??;
    Ok(Picture { bytes: data, mime })
}

pub fn jpeg(rgb: &RgbImage) -> anyhow::Result<Picture> {
    let mut bytes = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut bytes, 90).write_image(
        rgb.as_raw(),
        rgb.width(),
        rgb.height(),
        image::ExtendedColorType::Rgb8,
    )?;
    Ok(Picture {
        bytes: bytes.into(),
        mime: "image/jpeg",
    })
}

pub struct Panorama {
    east: RgbImage,
    west: RgbImage,
}

impl Panorama {
    fn load(root: &std::path::Path) -> anyhow::Result<Self> {
        let get = |name| -> anyhow::Result<RgbImage> {
            let data = std::fs::read(root.join(name))?;
            Ok(decode(&data, 32_000_000, false)?.into_rgb8())
        };
        let east = get("nasa_2020_east.webp")?;
        let west = get("nasa_2020_west.webp")?;
        anyhow::ensure!(
            east.dimensions() == west.dimensions(),
            "mismatched panorama hemispheres"
        );
        Ok(Self { east, west })
    }

    fn render(&self, field: Field) -> anyhow::Result<Picture> {
        const GALACTIC: [Vector; 3] = [
            [-0.0548755604, -0.8734370902, -0.4838350155],
            [0.4941094279, -0.4448296300, 0.7469822445],
            [-0.8676661490, -0.1980763734, 0.4559837762],
        ];
        let projection = field.projection();
        let (half, h) = self.east.dimensions();
        let w = half * 2;
        let rgb = RgbImage::from_fn(field.width, field.height, |x, y| {
            let ray = projection.ray(f64::from(x), f64::from(y));
            let (lon, lat) = spherical(GALACTIC.map(|v| dot(v, ray)));
            let px = (0.5 - lon / std::f64::consts::TAU).rem_euclid(1.) * f64::from(w) - 0.5;
            let py = ((0.5 - lat / std::f64::consts::PI) * f64::from(h) - 0.5)
                .clamp(0., f64::from(h - 1));
            let ix = px.floor() as i64;
            let iy = py.floor() as u32;
            let tx = px - px.floor();
            let ty = py.fract();
            let read = |x: i64, y: u32| {
                let x = x.rem_euclid(i64::from(w)) as u32;
                if x < half {
                    self.east.get_pixel(x, y)
                } else {
                    self.west.get_pixel(x - half, y)
                }
            };
            let (a, b, c, d) = (
                read(ix, iy),
                read(ix + 1, iy),
                read(ix, (iy + 1).min(h - 1)),
                read(ix + 1, (iy + 1).min(h - 1)),
            );
            Rgb(std::array::from_fn(|i| {
                ((f64::from(a[i]) * (1. - tx) + f64::from(b[i]) * tx) * (1. - ty)
                    + (f64::from(c[i]) * (1. - tx) + f64::from(d[i]) * tx) * ty)
                    .round_ties_even() as u8
            }))
        });
        let mut data = Vec::new();
        image::codecs::png::PngEncoder::new(&mut data).write_image(
            rgb.as_raw(),
            field.width,
            field.height,
            image::ExtendedColorType::Rgb8,
        )?;
        Ok(Picture {
            bytes: data.into(),
            mime: "image/png",
        })
    }
}

const TILE_SIDE: u32 = 512;
const TILE_BITS: u32 = 18;
const TILE_MASK: u64 = (1 << TILE_BITS) - 1;
const MAX_TILES: usize = 96;

fn order(field: Field, max_order: u8) -> u8 {
    let angular_scale = 58.632_301_428_350_4 / f64::from(TILE_SIDE);
    let output_scale = field.fov / f64::from(field.width);
    (angular_scale / output_scale)
        .log2()
        .ceil()
        .clamp(0., f64::from(max_order)) as u8
}

fn tile_indices(field: Field, mut order: u8) -> (u8, BTreeSet<u64>, Vec<u64>) {
    let projection = field.projection();
    loop {
        let layer = cdshealpix::nested::get(order + 9);
        let mut needed = BTreeSet::new();
        let mut pixels = Vec::with_capacity((field.width * field.height) as usize);
        'rows: for y in 0..field.height {
            for x in 0..field.width {
                let (lon, lat) = spherical(projection.ray(f64::from(x), f64::from(y)));
                let index = layer.hash(lon.rem_euclid(std::f64::consts::TAU), lat);
                needed.insert(index >> TILE_BITS);
                pixels.push(index);
                if needed.len() > MAX_TILES && order > 0 {
                    break 'rows;
                }
            }
        }
        if needed.len() <= MAX_TILES || order == 0 {
            return (order, needed, pixels);
        }
        order -= 1;
    }
}

fn compact(mut bits: u64) -> u32 {
    bits &= 0x55555;
    bits = (bits | (bits >> 1)) & 0x33333;
    bits = (bits | (bits >> 2)) & 0x0f0f0f;
    bits = (bits | (bits >> 4)) & 0x00ff00ff;
    ((bits | (bits >> 8)) & 0xffff) as u32
}

async fn tile(
    state: &Shared,
    base: &str,
    order: u8,
    number: u64,
    ext: &str,
) -> Result<Tile, Arc<anyhow::Error>> {
    let url = format!(
        "{base}/Norder{order}/Dir{}/Npix{number}.{ext}",
        number / 10_000 * 10_000
    );
    state
        .imagery
        .tiles
        .try_get_with(url.clone(), async {
            let permit = state.network.acquire().await?;
            let response = state.client.get(&url).send().await?;
            if response.status() == StatusCode::NOT_FOUND {
                return Ok(None);
            }
            let data = limited_response(response.error_for_status()?, 2 * 1024 * 1024).await?;
            drop(permit);
            let image = tokio::task::spawn_blocking(move || -> anyhow::Result<RgbaImage> {
                let image = decode(&data, u64::from(TILE_SIDE * TILE_SIDE), false)?.into_rgba8();
                anyhow::ensure!(
                    image.dimensions() == (TILE_SIDE, TILE_SIDE),
                    "unexpected HiPS tile dimensions"
                );
                Ok(image)
            })
            .await??;
            Ok(Some(Arc::new(image)))
        })
        .await
}

pub struct Raster {
    pub rgb: RgbImage,
    pub mask: Vec<bool>,
}

pub async fn sample(
    state: &Shared,
    field: Field,
    base: &str,
    max_order: u8,
    ext: &str,
    partial: bool,
) -> anyhow::Result<Option<Raster>> {
    let (order, needed, pixels) =
        blocking(state, move || tile_indices(field, order(field, max_order)))
            .await
            .map_err(work_error)?;
    let tiles = stream::iter(
        needed
            .into_iter()
            .map(|n| async move { (n, tile(state, base, order, n, ext).await) }),
    )
    .buffer_unordered(8);
    tokio::pin!(tiles);
    let mut available = HashMap::new();
    let mut had_missing = false;
    let mut last_error = None;
    while let Some((number, result)) = tiles.next().await {
        match result {
            Ok(Some(image)) => {
                available.insert(number, image);
            }
            Ok(None) => had_missing = true,
            Err(error) if !partial => return Err(anyhow::anyhow!("{error}")),
            Err(error) => last_error = Some(error),
        }
    }
    if available.is_empty() {
        if !had_missing && let Some(error) = last_error {
            return Err(anyhow::anyhow!("{error}"));
        }
        return Ok(None);
    }
    blocking(state, move || {
        let mut rgb = Vec::with_capacity(pixels.len() * 3);
        let mut mask = Vec::with_capacity(pixels.len());
        for hash in pixels {
            let subpixel = hash & TILE_MASK;
            let rgba = available.get(&(hash >> TILE_BITS)).map_or([0; 4], |tile| {
                tile.get_pixel(compact(subpixel >> 1), compact(subpixel)).0
            });
            rgb.extend_from_slice(&rgba[..3]);
            mask.push(rgba[3] > 0 && rgba[..3].iter().any(|&c| c > 2));
        }
        RgbImage::from_raw(field.width, field.height, rgb).map(|rgb| Raster { rgb, mask })
    })
    .await
    .map_err(work_error)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn closeup_cache_distinguishes_centres_and_scales_but_wide_fields_share() {
        let field = Field {
            ra: 83.82,
            dec: -5.39,
            fov: 0.001,
            rotation: 10.,
            width: 300,
            height: 400,
        };
        let key = |f| cutout_key(f, Provider::Dss);
        assert_ne!(
            key(field),
            key(Field {
                ra: 83.8204,
                ..field
            })
        );
        assert_ne!(
            key(field),
            key(Field {
                dec: -5.3904,
                ..field
            })
        );
        assert_ne!(
            key(field),
            key(Field {
                fov: 0.0014,
                ..field
            })
        );
        let wide = Field { fov: 20., ..field };
        assert_eq!(
            key(wide),
            key(Field {
                ra: 83.8201,
                ..wide
            })
        );
    }

    #[test]
    fn nested_healpix_matches_astropy_reference() {
        let inputs: [(f64, f64, u64); 3] = [
            (83.822, -5.391, 21_954_213),
            (359.0, 89.99, 16_777_215),
            (45.0, -89.9, 33_554_444),
        ];
        for (ra, dec, expected) in inputs {
            let layer = cdshealpix::nested::get(11);
            assert_eq!(layer.hash(ra.to_radians(), dec.to_radians()), expected);
        }
        // The HiPS tile's top-left convention puts even Morton bits in the row.
        let (row, col) = (391_u64, 213_u64);
        let hash = (0..9).fold(0, |index, bit| {
            index | (((row >> bit) & 1) << (bit * 2)) | (((col >> bit) & 1) << (bit * 2 + 1))
        });
        assert_eq!(u64::from(compact(hash)), row);
        assert_eq!(u64::from(compact(hash >> 1)), col);
    }
}
