use std::{
    collections::{HashMap, HashSet},
    path::Path,
    sync::{Arc, LazyLock},
    time::Duration,
};

use axum::{
    Json,
    extract::{Query, State, rejection::QueryRejection},
    http::{StatusCode, header},
    response::{IntoResponse, Response},
};
use base64::{Engine, engine::general_purpose::STANDARD};
use moka::future::Cache;
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::sync::Semaphore;

use crate::{
    ApiError, App, Shared,
    imagery::{self, Provider},
    in_range, mission,
    projection::{Field, Vector, dot, unit},
};

#[derive(Clone, Serialize)]
pub struct Landmark {
    pub id: String,
    name: String,
    kind: &'static str,
    #[serde(rename = "type")]
    object_type: String,
    type_label: String,
    pub ra: f64,
    pub dec: f64,
    magnitude: Option<f64>,
    size_arcmin: Option<f64>,
    messier: Option<u32>,
    constellation: String,
    aliases: Vec<String>,
    distance_ly: Option<f64>,
    #[serde(skip)]
    common: bool,
    #[serde(skip)]
    xyz: Vector,
}

pub struct Catalog {
    data: Vec<Landmark>,
    by_id: HashMap<String, usize>,
}

impl Catalog {
    fn load(path: &Path) -> anyhow::Result<Self> {
        let mut catalog = Self {
            data: Vec::new(),
            by_id: HashMap::new(),
        };
        for name in ["NGC.csv", "addendum.csv"] {
            let mut csv = csv::ReaderBuilder::new()
                .delimiter(b';')
                .flexible(true)
                .from_path(path.join(name))?;
            let headers = csv.headers()?.clone();
            for row in csv.records() {
                let row = row?;
                let get = |key: &str| {
                    headers
                        .iter()
                        .position(|h| h == key)
                        .and_then(|i| row.get(i))
                        .unwrap_or_default()
                        .trim()
                };
                if let Some(object) = openngc(get) {
                    catalog.insert(object);
                }
            }
        }
        let list = std::fs::read_to_string(path.join("IAU-CSN.txt"))?;
        let primary: Vec<_> = list.lines().filter_map(legacy_star).collect();
        let ids: HashSet<_> = primary.iter().map(|s| s.id.clone()).collect();
        let names: HashSet<_> = primary.iter().map(|s| s.name.to_lowercase()).collect();
        for star in primary {
            catalog.insert(star);
        }
        let wgsn = path.join("IAU-WGSN.csv");
        if wgsn.is_file() {
            let mut csv = csv::Reader::from_path(wgsn)?;
            for record in csv.deserialize::<Wgsn>() {
                let star = record?.into_star();
                if let Some(star) = star
                    && !ids.contains(&star.id)
                    && !names.contains(&star.name.to_lowercase())
                {
                    catalog.insert(star);
                }
            }
        }
        Ok(catalog)
    }

    fn insert(&mut self, lm: Landmark) {
        if let Some(&i) = self.by_id.get(&lm.id) {
            self.data[i] = lm;
        } else {
            self.by_id.insert(lm.id.clone(), self.data.len());
            self.data.push(lm);
        }
    }

    fn query(&self, field: Field, aspect: f64, limit: usize) -> (Vec<Hit<'_>>, usize) {
        let proj = field.projection();
        let center = unit(field.ra.to_radians(), field.dec.to_radians());
        let cutoff = (field.fov * 0.6 * 1.0_f64.hypot(aspect))
            .min(89.)
            .to_radians()
            .cos();
        let mut choices: Vec<_> = self
            .data
            .iter()
            .filter_map(|lm| {
                let priority = lm.priority(field.fov)?;
                if dot(lm.xyz, center) < cutoff {
                    return None;
                }
                let (x, y) = proj.pixel(lm.xyz)?;
                let (x, y) = (
                    (x + 0.5) / f64::from(field.width),
                    (y + 0.5) / f64::from(field.height),
                );
                (in_range(x, 0., 1.) && in_range(y, 0., 1.)).then_some((priority, Hit { lm, x, y }))
            })
            .collect();
        choices.sort_by(|a, b| a.0.0.cmp(&b.0.0).then(a.0.1.total_cmp(&b.0.1)));
        let total = choices.len();
        let mut selected: Vec<Hit<'_>> = Vec::new();
        for (_, hit) in choices {
            if selected.len() == limit {
                break;
            }
            if selected
                .iter()
                .all(|other| (hit.x - other.x).hypot((hit.y - other.y) * aspect) >= 0.035)
            {
                selected.push(hit);
            }
        }
        (selected, total)
    }
}

impl Landmark {
    pub fn dso(&self) -> bool {
        self.kind == "dso"
    }

    fn priority(&self, fov: f64) -> Option<(u8, f64)> {
        let mag = self.magnitude.unwrap_or(99.);
        if !self.dso() {
            let limit = if fov > 30. {
                3.5
            } else if fov > 8. {
                5.
            } else {
                6.5
            };
            return (mag <= limit).then_some((u8::from(mag >= 1.5), mag));
        }
        if self.messier.is_some() {
            return Some((0, mag));
        }
        if self.common {
            return (fov <= 20. || mag <= 11.).then_some((1, mag));
        }
        let limit = if fov > 20. {
            9.
        } else if fov > 3. {
            11.
        } else {
            13.5
        };
        (mag <= limit).then_some((2, mag))
    }

    pub fn detail_fov(&self) -> f64 {
        if self.dso() {
            return (self.size_arcmin.filter(|&s| s != 0.).unwrap_or(3.) / 60. * 1.6)
                .clamp(0.08, 5.);
        }
        let mag = self.magnitude.unwrap_or(99.);
        [(0., 2.), (1., 1.5), (2., 1.), (4., 0.75)]
            .into_iter()
            .find_map(|(limit, fov)| (mag <= limit).then_some(fov))
            .unwrap_or(0.5)
    }
}

struct Hit<'a> {
    lm: &'a Landmark,
    x: f64,
    y: f64,
}

fn float(x: &str) -> Option<f64> {
    x.trim().parse::<f64>().ok().filter(|x| x.is_finite())
}

fn sexagesimal(s: &str) -> Option<f64> {
    let mut parts = s.trim_start_matches(['+', '-']).split(':');
    let deg = float(parts.next()?)? + float(parts.next()?)? / 60. + float(parts.next()?)? / 3600.;
    Some(if s.starts_with('-') { -deg } else { deg })
}

fn pretty_code(code: &str) -> String {
    static CODE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"^([A-Za-z]+)0*([0-9]+)(.*)$").unwrap());
    CODE.captures(code).map_or_else(
        || code.to_owned(),
        |m| format!("{} {}{}", &m[1], &m[2], &m[3]),
    )
}

fn type_label(kind: &str) -> &str {
    match kind {
        "G" => "Galaxy",
        "GPair" => "Galaxy pair",
        "GTrpl" => "Galaxy triplet",
        "GGroup" => "Galaxy group",
        "OCl" => "Open cluster",
        "GCl" => "Globular cluster",
        "Cl+N" => "Star cluster with nebula",
        "PN" => "Planetary nebula",
        "HII" => "Emission nebula (HII region)",
        "EmN" => "Emission nebula",
        "Neb" => "Nebula",
        "RfN" => "Reflection nebula",
        "SNR" => "Supernova remnant",
        "DrkN" => "Dark nebula",
        "*Ass" => "Stellar association",
        "star" | "*" => "Star",
        "**" => "Double star",
        "Other" => "Asterism",
        _ => kind,
    }
}

fn openngc<'a>(get: impl Fn(&str) -> &'a str) -> Option<Landmark> {
    let (kind, id) = (get("Type"), get("Name"));
    let messier = get("M").parse().ok().or((id == "NGC5866").then_some(102));
    if matches!(kind, "" | "Dup" | "NonEx")
        || (messier.is_none() && matches!(kind, "*" | "**" | "Other" | "Nova"))
    {
        return None;
    }
    let (ra, dec) = (sexagesimal(get("RA"))? * 15., sexagesimal(get("Dec"))?);
    let code = pretty_code(id);
    let messier_name = messier.map(|m| format!("M{m}"));
    let mut common_names = get("Common names")
        .split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|s| {
            let mut chars = s.chars();
            chars
                .next()
                .unwrap()
                .to_uppercase()
                .chain(chars)
                .collect::<String>()
        });
    let common_name = common_names.next();
    let common = common_name.is_some();
    let name = common_name
        .or_else(|| messier_name.clone())
        .unwrap_or_else(|| code.clone());
    let aliases = unique(
        messier_name
            .into_iter()
            .chain(std::iter::once(code))
            .chain(common_names)
            .filter(|a| a.replace(' ', "") != name.replace(' ', "")),
    );
    let distance_ly = float(get("Pax"))
        .filter(|&p| p > 0.05)
        .map(|p| (1000. / p * 3.26156 / 10.).round_ties_even() * 10.)
        .or_else(|| {
            float(get("Redshift"))
                .filter(|&z| z > 0.002)
                .map(|z| (z * 299_792.458 / 70. * 3.26156e6 / 1e5).round_ties_even() * 1e5)
        });
    Some(Landmark {
        id: id.into(),
        name,
        kind: "dso",
        object_type: kind.into(),
        type_label: type_label(kind).into(),
        ra,
        dec,
        magnitude: float(get("V-Mag")).or_else(|| float(get("B-Mag"))),
        size_arcmin: float(get("MajAx")),
        messier,
        constellation: get("Const").into(),
        aliases,
        distance_ly,
        common,
        xyz: unit(ra.to_radians(), dec.to_radians()),
    })
}

fn unique(iter: impl IntoIterator<Item = String>) -> Vec<String> {
    let mut seen = HashSet::new();
    iter.into_iter()
        .filter(|s| seen.insert(s.clone()))
        .collect()
}

fn star_id(hip: Option<&str>, name: &str) -> String {
    static NON_WORD: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[^\p{L}\p{N}_]+").unwrap());
    hip.map_or_else(
        || format!("STAR-{}", NON_WORD.replace_all(name, "-")),
        |id| format!("HIP{id}"),
    )
}

fn star(
    name: &str,
    hip: Option<&str>,
    ra: f64,
    dec: f64,
    mag: Option<f64>,
    con: &str,
    aliases: Vec<String>,
) -> Landmark {
    Landmark {
        id: star_id(hip, name),
        name: name.into(),
        kind: "star",
        object_type: "star".into(),
        type_label: "Star".into(),
        ra,
        dec,
        magnitude: mag,
        size_arcmin: None,
        messier: None,
        constellation: con.into(),
        aliases,
        distance_ly: None,
        common: true,
        xyz: unit(ra.to_radians(), dec.to_radians()),
    }
}

fn legacy_star(line: &str) -> Option<Landmark> {
    static TAIL: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(
        r"(-?[0-9]+\.[0-9]+|_)\s+\S+\s+([0-9]+|_)\s+(?:[0-9]+|_)\s+([0-9]+\.[0-9]+)\s+([-+]?[0-9]+\.[0-9]+)\s+[0-9]{4}-[0-9]{2}-[0-9]{2}").unwrap()
    });
    static CONSTELLATION: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"\s([A-Z][a-z]{2})\s").unwrap());
    if !line.starts_with(char::is_alphabetic) {
        return None;
    }
    let m = TAIL.captures(line)?;
    let prefix = line[..m.get(0)?.start()].chars().collect::<Vec<_>>();
    let name = prefix.get(..18)?.iter().collect::<String>();
    let designation = prefix.get(36..49)?.iter().collect::<String>();
    let con = prefix.get(36..)?.iter().collect::<String>();
    let con = CONSTELLATION
        .captures(&con)
        .and_then(|x| x.get(1))
        .map_or("", |x| x.as_str());
    let hip = (&m[2] != "_").then_some(&m[2]);
    let mut aliases = Vec::new();
    if !designation.trim().is_empty() {
        aliases.push(designation.trim().into());
    }
    if let Some(id) = hip {
        aliases.push(format!("HIP {id}"));
    }
    Some(star(
        name.trim(),
        hip,
        float(&m[3])?,
        float(&m[4])?,
        float(&m[1]),
        con,
        aliases,
    ))
}

#[derive(Deserialize)]
struct Wgsn {
    name: String,
    hip: String,
    designation: String,
    bayer: String,
    constellation: String,
    ra: String,
    dec: String,
    mag: String,
}

impl Wgsn {
    fn into_star(self) -> Option<Landmark> {
        let (ra, dec) = (float(&self.ra)?.rem_euclid(360.), float(&self.dec)?);
        let name = self.name.trim();
        if name.is_empty() || !in_range(dec, -90., 90.) {
            return None;
        }
        let id = self.hip.trim();
        let hip = (!id.is_empty() && id.bytes().all(|b| b.is_ascii_digit())).then_some(id);
        let hip_alias = hip.map(|id| format!("HIP {id}"));
        let aliases = unique(
            [
                self.bayer.trim(),
                self.designation.trim(),
                hip_alias.as_deref().unwrap_or(""),
            ]
            .into_iter()
            .filter(|&a| !matches!(a, "" | "-" | "_") && a != name)
            .map(str::to_owned),
        );
        Some(star(
            name,
            hip,
            ra,
            dec,
            float(&self.mag),
            self.constellation.trim(),
            aliases,
        ))
    }
}

async fn catalog(state: &App) -> Result<&Catalog, ApiError> {
    state
        .catalog
        .get_or_try_init(|| async {
            let source = state.config.assets.join("data/catalogs");
            tokio::task::spawn_blocking(move || Catalog::load(&source))
                .await
                .map_err(ApiError::internal)?
                .map_err(|error| {
                    tracing::error!(%error, "catalog unavailable");
                    ApiError(
                        StatusCode::SERVICE_UNAVAILABLE,
                        "CATALOG_UNAVAILABLE",
                        "The landmark catalogue is unavailable.".into(),
                    )
                })
        })
        .await
}

#[derive(Deserialize)]
pub struct LandmarksQuery {
    ra: f64,
    dec: f64,
    fov: f64,
    #[serde(default)]
    rotation: f64,
    #[serde(default = "aspect")]
    aspect: f64,
    #[serde(default = "limit")]
    limit: usize,
}
fn aspect() -> f64 {
    4. / 3.
}
fn limit() -> usize {
    20
}

pub async fn landmarks(
    State(state): State<Shared>,
    query: Result<Query<LandmarksQuery>, QueryRejection>,
) -> Result<Json<Value>, ApiError> {
    let Query(q) = query.map_err(|e| ApiError::invalid(e.body_text()))?;
    if !in_range(q.ra, -360., 720.)
        || !in_range(q.dec, -90., 90.)
        || !in_range(q.fov, 0.001, 120.)
        || !q.rotation.is_finite()
        || !in_range(q.aspect, 0.2, 5.)
        || !(1..=100).contains(&q.limit)
    {
        return Err(ApiError::invalid("Invalid landmark query."));
    }
    let field = Field {
        ra: q.ra.rem_euclid(360.),
        dec: q.dec,
        fov: q.fov,
        rotation: q.rotation.rem_euclid(360.),
        width: 1000,
        height: (q.aspect * 1000.).round_ties_even() as u32,
    };
    let (hits, total) = catalog(&state).await?.query(field, q.aspect, q.limit);
    let mut pending = false;
    let mut markers = Vec::with_capacity(hits.len());
    for hit in hits {
        let mut marker = serde_json::to_value(hit.lm).map_err(ApiError::internal)?;
        let (x, y) = (hit.x, hit.y);
        marker["x"] = json!((x * 1e4).round_ties_even() / 1e4);
        marker["y"] = json!((y * 1e4).round_ties_even() / 1e4);
        let available = marker_status(&state, hit.lm).await;
        pending |= available.is_none();
        marker["has_hires"] = json!(available);
        markers.push(marker);
    }
    Ok(Json(
        json!({"landmarks":markers,"total_in_field": total, "pending":pending,
        "source":"OpenNGC (CC-BY-SA 4.0), IAU Catalog of Star Names"}),
    ))
}

pub struct LandmarkCache {
    mast: Cache<String, bool>,
    failed: Cache<String, ()>,
    jobs: Arc<Semaphore>,
    pending: std::sync::Mutex<HashSet<String>>,
    details: Cache<String, Arc<Value>>,
}

impl LandmarkCache {
    pub fn new() -> Self {
        Self {
            mast: Cache::builder()
                .max_capacity(4096)
                .time_to_live(Duration::from_secs(30 * 86400))
                .build(),
            failed: Cache::builder()
                .max_capacity(4096)
                .time_to_live(Duration::from_secs(600))
                .build(),
            jobs: Arc::new(Semaphore::new(4)),
            pending: std::sync::Mutex::new(HashSet::new()),
            details: Cache::builder()
                .max_capacity(32 * 1024 * 1024)
                .time_to_live(Duration::from_secs(86400))
                .weigher(|_: &String, val: &Arc<Value>| {
                    val["image_jpeg_base64"]
                        .as_str()
                        .map_or(1024, |s| s.len() as u32 + 1024)
                })
                .build(),
        }
    }
}

async fn marker_status(state: &Shared, lm: &Landmark) -> Option<bool> {
    if !lm.dso() {
        return Some(false);
    }
    if let Some(status) = state.landmarks.mast.get(&lm.id).await {
        return Some(status);
    }
    if state.landmarks.failed.get(&lm.id).await.is_some() {
        return Some(false);
    }
    let slot = state.landmarks.jobs.clone().try_acquire_owned().ok()?;
    if !state.landmarks.pending.lock().ok()?.insert(lm.id.clone()) {
        return None;
    }
    let state = state.clone();
    let lm = lm.clone();
    tokio::spawn(async move {
        let _slot = slot;
        let radius = (lm.size_arcmin.unwrap_or_default() / 120.).clamp(0.01, 0.03);
        let mut result = mast(&state, &lm, radius).await;
        if result
            .as_ref()
            .err()
            .and_then(|e| e.downcast_ref::<reqwest::Error>())
            .is_some_and(reqwest::Error::is_timeout)
        {
            result = mast(&state, &lm, 0.0025).await;
        }
        match result {
            Ok(covered) => state.landmarks.mast.insert(lm.id.clone(), covered).await,
            Err(e) => {
                tracing::debug!(%e, "MAST lookup failed");
                state.landmarks.failed.insert(lm.id.clone(), ()).await;
            }
        }
        state
            .landmarks
            .pending
            .lock()
            .expect("MAST pending mutex")
            .remove(&lm.id);
    });
    None
}

async fn mast(state: &App, lm: &Landmark, radius: f64) -> anyhow::Result<bool> {
    let query = json!({"service":"Mast.Caom.Filtered.Position","format":"json","pagesize":50,"page":1,
        "params":{"columns":"obs_collection,target_name,jpegURL",
            "filters":[{"paramName":"obs_collection","values":["JWST","HST"]},{"paramName":"dataproduct_type","values":["image"]}],
            "position":format!("{:.6}, {:.6}, {:.4}",lm.ra,lm.dec,radius)
        }}).to_string();
    let _permit = state.network.acquire().await?;
    let response = state
        .client
        .post(&state.config.mast_url)
        .timeout(Duration::from_secs(40))
        .form(&[("request", query)])
        .send()
        .await?
        .error_for_status()?;
    let body: Value =
        serde_json::from_slice(&imagery::limited_response(response, 2 * 1024 * 1024).await?)?;
    anyhow::ensure!(
        body["status"] == "COMPLETE",
        "MAST did not complete the position search"
    );
    Ok(body["data"].as_array().is_some_and(|rows| {
        rows.iter().any(|r| {
            matches!(r["obs_collection"].as_str(), Some("JWST" | "HST"))
                && r["jpegURL"].as_str().is_some_and(|s| !s.is_empty())
                && !["DARK", "BIAS", "FLAT", "EARTH-CALIB", "INTFLAT", "KSPOTS"]
                    .iter()
                    .any(|k| {
                        r["target_name"]
                            .as_str()
                            .unwrap_or("")
                            .to_ascii_uppercase()
                            .contains(k)
                    })
        })
    }))
}

#[derive(Deserialize)]
pub struct DetailQuery {
    id: String,
    #[serde(default)]
    provider: String,
    #[serde(default = "auto")]
    view: String,
}
fn auto() -> String {
    "auto".into()
}

pub async fn landmark_detail(
    State(state): State<Shared>,
    query: Result<Query<DetailQuery>, QueryRejection>,
) -> Result<Response, ApiError> {
    let Query(q) = query.map_err(|e| ApiError::invalid(e.body_text()))?;
    if q.id.trim().is_empty()
        || q.id.len() > 64
        || q.provider.len() > 64
        || !matches!(q.view.as_str(), "auto" | "survey" | "jwst" | "hst")
    {
        return Err(ApiError::invalid("Invalid landmark detail query."));
    }
    let cat = catalog(&state).await?;
    let lm = cat
        .by_id
        .get(q.id.trim())
        .and_then(|&i| cat.data.get(i))
        .ok_or_else(|| ApiError::missing(format!("Unknown landmark {:?}.", q.id)))?;
    let provider = imagery::provider(&state, &q.provider)?;
    if provider == Provider::Nasa && q.view == "survey" && !q.provider.trim().is_empty() {
        return Err(ApiError::no_coverage(format!(
            "{} is only available for wide sky fields, not close-ups.",
            provider.name()
        )));
    }
    let key = format!("{}|{}", lm.id, q.view);
    let payload = state
        .landmarks
        .details
        .try_get_with(key, async {
            render_detail(&state, lm, &q.view).await.map(Arc::new)
        })
        .await
        .map_err(|e| ApiError(e.0, e.1, e.2.clone()))?;
    Ok((
        [(header::CACHE_CONTROL, "public, max-age=86400")],
        Json(&*payload),
    )
        .into_response())
}

async fn render_detail(state: &Shared, lm: &Landmark, view: &str) -> Result<Value, ApiError> {
    let fov = lm.detail_fov();
    let mut available = vec!["survey"];
    let mut found = None;
    if lm.dso() && view != "survey" {
        let (jwst, hst) = tokio::join!(
            mission::locate(state, lm, mission::Mission::Jwst),
            mission::locate(state, lm, mission::Mission::Hst)
        );
        available.clear();
        for (mission, field) in [(mission::Mission::Jwst, jwst), (mission::Mission::Hst, hst)] {
            if let Some(field) = field {
                if found.is_none() && (view == "auto" || view == mission.key()) {
                    let rendered = mission::render(state, field, mission).await;
                    if let Some(rendered) = rendered {
                        found = Some((mission, field, rendered));
                    } else {
                        continue;
                    }
                }
                available.push(mission.key());
            }
        }
        available.push("survey");
    }
    if let Some((mission, field, result)) = found {
        return Ok(
            json!({"landmark":lm,"view":view,"image_source":mission.key(),"available_views":available,
            "credit":result.credit,"caption":result.caption,"fov":field.fov,"image_jpeg_base64":STANDARD.encode(&result.image.bytes)}),
        );
    }
    if let Some(mission) = mission::Mission::from_view(view) {
        return Err(ApiError::no_coverage(format!(
            "No {} images cover {}. Try another view.",
            mission.name(),
            lm.name
        )));
    }
    let field = Field {
        ra: lm.ra.rem_euclid(360.),
        dec: lm.dec,
        fov,
        rotation: 0.,
        width: 1200,
        height: 1200,
    };
    let (picture, credit) = imagery::survey(state, field).await?;
    let (picture, tamed) = crate::blocking(state, move || mission::tame(picture))
        .await?
        .map_err(ApiError::internal)?;
    let available =
        if lm.dso() && view == "survey" && state.landmarks.mast.get(&lm.id).await != Some(false) {
            None
        } else {
            Some(available)
        };
    Ok(
        json!({"landmark":lm,"view":view,"image_source":"survey","available_views":available,
        "credit":credit,"caption":format!("DSS2 Color · {:.0}′ field{}",fov*60.,if tamed {" · highlights compressed"} else {""}),
        "fov":fov,"image_jpeg_base64":STANDARD.encode(&picture.bytes)}),
    )
}
