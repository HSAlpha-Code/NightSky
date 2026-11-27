use std::{io::Cursor, path::Path, sync::Arc};

use axum::{
    Json,
    extract::{DefaultBodyLimit, FromRequest, Multipart, Request, State},
    http::StatusCode,
};
use chrono::{DateTime, Datelike, NaiveDateTime, Timelike, Utc};
use image::{DynamicImage, ImageDecoder, ImageReader, Limits, imageops::FilterType};
use ndarray::Array2;
use serde::{Deserialize, Serialize};
use tetra3::{ExtractOptions, Extractor, SolveOptions, SolveStatus, Solver};
use uom::si::{
    angle::degree,
    f32::{Angle, Length},
    length::meter,
};
use world_magnetic_model::GeomagneticField;

use crate::{
    ApiError, Shared, blocking, in_range,
    projection::{Vector, dot, position_angle, unit},
};

const MAX_UPLOAD: usize = 4 * 1024 * 1024;
const MAX_METADATA: usize = 64 * 1024;

#[derive(Default, Deserialize)]
struct Metadata {
    latitude: Option<f64>,
    longitude: Option<f64>,
    #[serde(default)]
    altitude: f64,
    timestamp: Option<String>,
    orientation: Option<Orientation>,
    #[serde(default)]
    image_rotation_deg: u16,
    fov_deg: Option<f64>,
}

#[derive(Deserialize)]
struct Orientation {
    quaternion: Option<Quaternion>,
    rotation_matrix: Option<[f64; 9]>,
    #[serde(default)]
    reference: North,
}

#[derive(Deserialize)]
struct Quaternion {
    x: f64,
    y: f64,
    z: f64,
    w: f64,
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "snake_case")]
enum North {
    TrueNorth,
    #[default]
    MagneticNorth,
}

#[derive(Serialize)]
pub struct Solution {
    ra: f64,
    dec: f64,
    rotation: f64,
    fov: f64,
    confidence: f64,
    approximate: bool,
    source: &'static str,
    message: &'static str,
    alt: Option<f64>,
    az: Option<f64>,
}

#[derive(Clone, Copy)]
struct Pointing {
    ra: f64,
    dec: f64,
    rotation: f64,
    alt: f64,
    az: f64,
}

impl Metadata {
    fn timestamp(&self) -> Result<DateTime<Utc>, ApiError> {
        let Some(s) = &self.timestamp else {
            return Ok(Utc::now());
        };
        DateTime::parse_from_rfc3339(s)
            .map(|dt| dt.with_timezone(&Utc))
            .or_else(|_| {
                NaiveDateTime::parse_from_str(s, "%Y-%m-%dT%H:%M:%S%.f").map(|dt| dt.and_utc())
            })
            .map_err(|_| ApiError::invalid("Invalid observation timestamp."))
    }

    fn validate(&self) -> Result<(), ApiError> {
        if self.latitude.is_some_and(|x| !in_range(x, -90., 90.))
            || self.longitude.is_some_and(|x| !in_range(x, -180., 180.))
            || self.fov_deg.is_some_and(|x| !in_range(x, 1., 120.))
            || !matches!(self.image_rotation_deg, 0 | 90 | 180 | 270)
            || self
                .orientation
                .as_ref()
                .is_some_and(|o| o.quaternion.is_none() && o.rotation_matrix.is_none())
        {
            return Err(ApiError::invalid("Invalid solve metadata."));
        }
        Ok(())
    }
}

pub async fn handle(
    State(state): State<Shared>,
    request: Request,
) -> Result<Json<Solution>, ApiError> {
    // The image byte limit is separate from its multipart framing and metadata.
    let mut multipart = Multipart::from_request(request, &state)
        .await
        .map_err(ApiError::internal_multipart)?;
    let (mut image, mut metadata) = (None, Metadata::default());
    while let Some(mut part) = multipart
        .next_field()
        .await
        .map_err(ApiError::internal_multipart)?
    {
        let is_image = match part.name() {
            Some("image") if part.file_name().is_some() => true,
            Some("metadata") => false,
            _ => continue,
        };
        let limit = if is_image { MAX_UPLOAD } else { MAX_METADATA };
        let mut data = Vec::new();
        while let Some(chunk) = part.chunk().await.map_err(ApiError::internal_multipart)? {
            if data.len() + chunk.len() > limit {
                return Err(ApiError::invalid(if is_image {
                    "Image is too large."
                } else {
                    "Metadata is too large."
                }));
            }
            data.extend_from_slice(&chunk);
        }
        if is_image {
            image = Some(data);
        } else {
            metadata = serde_json::from_slice(&data)
                .map_err(|_| ApiError::invalid("Invalid solve metadata."))?;
        }
    }
    let image = image.ok_or_else(|| ApiError::invalid("Image is required."))?;
    metadata.validate()?;
    let when = metadata.timestamp()?;
    let work = Arc::clone(&state);
    Ok(Json(
        blocking(&state, move || solve(&work, &image, metadata, when)).await??,
    ))
}

impl ApiError {
    fn internal_multipart(error: impl std::fmt::Display) -> Self {
        Self::invalid(format!("Invalid multipart upload. {error}"))
    }
}

pub fn body_limit() -> DefaultBodyLimit {
    DefaultBodyLimit::max(MAX_UPLOAD + MAX_METADATA + 16 * 1024)
}

pub fn decode(
    data: &[u8],
    max_pixels: u64,
    apply_orientation: bool,
) -> image::ImageResult<DynamicImage> {
    let mut reader = ImageReader::new(Cursor::new(data)).with_guessed_format()?;
    let mut limits = Limits::default();
    limits.max_image_width = Some(32_768);
    limits.max_image_height = Some(32_768);
    limits.max_alloc = Some(max_pixels * 8);
    reader.limits(limits);
    let mut decoder = reader.into_decoder()?;
    let (width, height) = decoder.dimensions();
    if u64::from(width) * u64::from(height) > max_pixels {
        return Err(image::ImageError::Limits(
            image::error::LimitError::from_kind(image::error::LimitErrorKind::DimensionError),
        ));
    }
    let orientation = if apply_orientation {
        Some(decoder.orientation()?)
    } else {
        None
    };
    let mut img = DynamicImage::from_decoder(decoder)?;
    if let Some(orientation) = orientation {
        img.apply_orientation(orientation);
    }
    Ok(img)
}

pub struct PlateSolver(std::sync::Mutex<Solver>);

impl PlateSolver {
    pub fn load(path: &Path) -> anyhow::Result<Self> {
        Solver::load_database(path)
            .map(|solver| Self(std::sync::Mutex::new(solver)))
            .map_err(|error| {
                anyhow::anyhow!("could not load plate database {}: {error}", path.display())
            })
    }

    fn solve(&self, img: DynamicImage, fov: Option<f64>, timeout: u32) -> Option<tetra3::Solution> {
        if img.width().min(img.height()) < 5 {
            return None;
        }
        let img = if img.width().max(img.height()) > 1600 {
            img.resize(1600, 1600, FilterType::Triangle)
        } else {
            img
        };
        let img = img.to_luma32f();
        let (width, height) = (img.width() as usize, img.height() as usize);
        let array = Array2::from_shape_vec((height, width), img.into_raw()).ok()?;
        let centroids = Extractor::new()
            .extract(&array, ExtractOptions::default())
            .centroids;
        if centroids.len() < 4 {
            return None;
        }
        let centroids = Array2::from_shape_fn((centroids.len(), 2), |(i, axis)| {
            if axis == 0 {
                centroids[i].y
            } else {
                centroids[i].x
            }
        });
        let (h, w) = (height as f64, width as f64);
        let options = SolveOptions {
            fov_estimate: fov,
            fov_max_error: fov.map(|f| (f * 0.25).max(2.0)),
            solve_timeout_ms: Some(f64::from(timeout)),
            target_pixel: Array2::from_shape_vec((1, 2), vec![h * 0.4, w / 2.0]).ok(),
            ..Default::default()
        };
        let solution = self.0.lock().ok()?.solve(&centroids, (h, w), options);
        matches!(solution.status, SolveStatus::MatchFound).then_some(solution)
    }
}

fn solve(
    state: &crate::App,
    data: &[u8],
    meta: Metadata,
    when: DateTime<Utc>,
) -> Result<Solution, ApiError> {
    let img = decode(data, 64_000_000, true).map_err(|_| {
        ApiError::invalid("The uploaded file is not a readable image, or is too large.")
    })?;
    let pointing = sensor_pointing(&meta, when);
    let (alt, az) = (
        pointing.as_ref().ok().map(|p| p.alt),
        pointing.as_ref().ok().map(|p| p.az),
    );
    if let Some(s) = state
        .solver
        .as_ref()
        .and_then(|solver| solver.solve(img, meta.fov_deg, state.config.solve_ms))
        && let (Some(ra), Some(dec), Some(up_ra), Some(up_dec), Some(fov)) = (
            s.ra,
            s.dec,
            s.target_ra.as_ref().and_then(|v| v.first()).copied(),
            s.target_dec.as_ref().and_then(|v| v.first()).copied(),
            s.fov,
        )
        && [ra, dec, up_ra, up_dec, fov]
            .into_iter()
            .all(f64::is_finite)
        && pointing.as_ref().ok().is_none_or(|p| {
            dot(
                unit(ra.to_radians(), dec.to_radians()),
                unit(p.ra.to_radians(), p.dec.to_radians()),
            ) >= 25.0_f64.to_radians().cos()
        })
    {
        return Ok(Solution {
            ra: ra.rem_euclid(360.),
            dec,
            rotation: position_angle(
                ra.to_radians(),
                dec.to_radians(),
                up_ra.to_radians(),
                up_dec.to_radians(),
            ),
            fov,
            confidence: ((1.0 - s.prob.unwrap_or(0.0)).clamp(0.0, 1.0) * 10_000.0).round()
                / 10_000.0,
            approximate: false,
            source: "plate_solve",
            message: "",
            alt,
            az,
        });
    }

    let p = pointing.map_err(|problem| failed(format!(
        "We couldn't find enough stars in this photo, and the phone's sensors gave no usable position ({problem}). Try again with a clearer, darker sky and allow location access.")))?;
    if p.alt < -5.0 {
        return Err(failed(
            "The camera seems to be pointing below the horizon. Point it at the sky and try again.",
        ));
    }
    Ok(Solution {
        ra: p.ra,
        dec: p.dec,
        rotation: p.rotation,
        fov: meta.fov_deg.unwrap_or(60.0),
        confidence: 0.0,
        approximate: true,
        source: "sensors",
        alt,
        az,
        message: "Not enough stars were recognised, so this position comes from the phone's sensors and may be off by several degrees.",
    })
}

fn failed(message: impl Into<String>) -> ApiError {
    ApiError(
        StatusCode::UNPROCESSABLE_ENTITY,
        "SOLVE_FAILED",
        message.into(),
    )
}

fn rotation(orientation: &Orientation) -> Result<[Vector; 3], &'static str> {
    if let Some(Quaternion { x, y, z, w }) = orientation.quaternion {
        let n = x.hypot(y).hypot(z.hypot(w));
        if !n.is_finite() || n < 1e-6 {
            return Err("Orientation quaternion is zero or invalid.");
        }
        let (x, y, z, w) = (x / n, y / n, z / n, w / n);
        return Ok([
            [
                1. - 2. * (y * y + z * z),
                2. * (x * y - z * w),
                2. * (x * z + y * w),
            ],
            [
                2. * (x * y + z * w),
                1. - 2. * (x * x + z * z),
                2. * (y * z - x * w),
            ],
            [
                2. * (x * z - y * w),
                2. * (y * z + x * w),
                1. - 2. * (x * x + y * y),
            ],
        ]);
    }
    let [a, b, c, d, e, f, g, h, i] = orientation.rotation_matrix.ok_or("No orientation data.")?;
    let rows = [[a, b, c], [d, e, f], [g, h, i]];
    let det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g);
    let orthogonal = rows
        .iter()
        .enumerate()
        .all(|(i, &row)| (0..3).all(|j| (dot(row, rows[j]) - f64::from(i == j)).abs() <= 0.1));
    if !orthogonal || (det - 1.).abs() > 0.1 {
        return Err("Rotation matrix is not a valid rotation.");
    }
    Ok(rows)
}

fn sensor_pointing(meta: &Metadata, when: DateTime<Utc>) -> Result<Pointing, &'static str> {
    let o = meta.orientation.as_ref().ok_or("No orientation data.")?;
    let (lat, lon) = meta
        .latitude
        .zip(meta.longitude)
        .ok_or("No GPS location.")?;
    let m = rotation(o)?;
    let (sin, cos) = f64::from(meta.image_rotation_deg).to_radians().sin_cos();
    let mut view = m.map(|row| -row[2]);
    let mut up = m.map(|row| row[0] * sin + row[1] * cos);
    if matches!(o.reference, North::MagneticNorth) {
        let year = when.year().clamp(2025, 2029);
        let ordinal = if when.year() < 2025 {
            1
        } else if when.year() > 2029 {
            365
        } else {
            when.ordinal().min(365 + u32::from(year % 4 == 0))
        };
        let date = time::Date::from_ordinal_date(year, ordinal as u16)
            .map_err(|_| "Invalid observation date.")?;
        let field = GeomagneticField::new(
            Length::new::<meter>(meta.altitude as f32),
            Angle::new::<degree>(lat as f32),
            Angle::new::<degree>(lon as f32),
            date,
        )
        .map_err(|_| "Magnetic correction is unavailable for this location.")?;
        let (s, c) = f64::from(field.declination().get::<degree>())
            .to_radians()
            .sin_cos();
        let rotate = |[e, n, u]: Vector| [e * c + n * s, -e * s + n * c, u];
        view = rotate(view);
        up = rotate(up);
    }
    let alt_az = |[e, n, u]: Vector| (u.atan2(e.hypot(n)), e.atan2(n));
    let (alt, az) = alt_az(view);
    let (alt1, az1) = alt_az(std::array::from_fn(|i| view[i] + 0.01 * up[i]));
    let (utc1, utc2) = sofars::ts::dtf2d(
        "UTC",
        when.year(),
        when.month() as i32,
        when.day() as i32,
        when.hour() as i32,
        when.minute() as i32,
        f64::from(when.second()) + f64::from(when.nanosecond()) / 1e9,
    )
    .map_err(|_| "Invalid observation date.")?;
    // Pressure zero matches Astropy's refraction-free AltAz default. Earth orientation uses UTC
    // for UT1 and zero polar motion, adequate for the approximate sensor fallback.
    let to_icrs = |alt: f64, az: f64| {
        sofars::astro::atoc13(
            "A",
            az,
            std::f64::consts::FRAC_PI_2 - alt,
            utc1,
            utc2,
            0.0,
            lon.to_radians(),
            lat.to_radians(),
            meta.altitude,
            0.0,
            0.0,
            0.0,
            0.0,
            0.0,
            0.55,
        )
        .map_err(|_| "Could not convert the observation coordinates.")
    };
    let (r, d) = to_icrs(alt, az)?;
    let (r1, d1) = to_icrs(alt1, az1)?;
    Ok(Pointing {
        ra: r.to_degrees().rem_euclid(360.0),
        dec: d.to_degrees(),
        rotation: position_angle(r, d, r1, d1),
        alt: alt.to_degrees(),
        az: az.to_degrees().rem_euclid(360.0),
    })
}
