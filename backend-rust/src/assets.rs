use axum::{
    Json,
    body::Body,
    extract::{Path as RoutePath, State},
    http::{HeaderMap, StatusCode, header},
    response::{IntoResponse, Response},
};
use regex::Regex;
use serde_json::{Value, json};
use sha1::{Digest, Sha1};
use std::{
    collections::BTreeMap,
    path::{Path, PathBuf},
    sync::LazyLock,
    time::UNIX_EPOCH,
};
use tokio_util::io::ReaderStream;

use crate::{ApiError, Shared};

const REVALIDATE: &str = "public, max-age=300, must-revalidate";
const DAY: &str = "public, max-age=86400";

fn matches(headers: &HeaderMap, etag: &str) -> bool {
    headers
        .get(header::IF_NONE_MATCH)
        .and_then(|h| h.to_str().ok())
        .is_some_and(|s| {
            s.split(',')
                .map(str::trim)
                .any(|s| s == "*" || s.strip_prefix("W/").unwrap_or(s) == etag)
        })
}

async fn serve(
    path: PathBuf,
    content_type: &'static str,
    policy: &'static str,
    conditional: Option<&HeaderMap>,
) -> Result<Response, ApiError> {
    let file = tokio::fs::File::open(path)
        .await
        .map_err(|_| ApiError::missing("File not found."))?;
    let meta = file.metadata().await.map_err(ApiError::internal)?;
    if !meta.is_file() {
        return Err(ApiError::missing("File not found."));
    }
    let mut response = if let Some(headers) = conditional {
        let nanos = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map_or(0, |t| t.as_nanos());
        let etag = format!("\"{nanos:x}-{:x}\"", meta.len());
        let mut response = if matches(headers, &etag) {
            StatusCode::NOT_MODIFIED.into_response()
        } else {
            stream(file, meta.len(), content_type)
        };
        response
            .headers_mut()
            .insert(header::ETAG, etag.parse().unwrap());
        response
    } else {
        stream(file, meta.len(), content_type)
    };
    response
        .headers_mut()
        .insert(header::CACHE_CONTROL, policy.parse().unwrap());
    Ok(response)
}

fn stream(file: tokio::fs::File, len: u64, content_type: &'static str) -> Response {
    (
        [
            (header::CONTENT_TYPE, content_type.to_owned()),
            (header::CONTENT_LENGTH, len.to_string()),
        ],
        Body::from_stream(ReaderStream::new(file)),
    )
        .into_response()
}

pub async fn panorama(
    State(state): State<Shared>,
    RoutePath((resolution, name)): RoutePath<(String, String)>,
) -> Result<Response, ApiError> {
    static NAME: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"^[0-9]{1,2}_[0-9]{1,2}\.webp$").unwrap());
    if !matches!(resolution.as_str(), "16k" | "32k")
        || (name != "manifest.json" && !NAME.is_match(&name))
    {
        return Err(ApiError::missing("Unknown panorama asset."));
    }
    let content_type = if name == "manifest.json" {
        "application/json"
    } else {
        "image/webp"
    };
    serve(
        state
            .config
            .assets
            .join("panorama_packs")
            .join(resolution)
            .join(name),
        content_type,
        "public, max-age=31536000, immutable",
        None,
    )
    .await
}

async fn legal(
    state: Shared,
    name: &str,
    content_type: &'static str,
) -> Result<Response, ApiError> {
    let mut response = serve(
        state.config.assets.join("legal").join(name),
        content_type,
        REVALIDATE,
        None,
    )
    .await?;
    response.headers_mut().insert(
        header::CONTENT_SECURITY_POLICY,
        "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'"
            .parse()
            .unwrap(),
    );
    Ok(response)
}

pub async fn privacy(State(state): State<Shared>) -> Result<Response, ApiError> {
    legal(state, "privacy.html", "text/html; charset=utf-8").await
}

pub async fn terms(State(state): State<Shared>) -> Result<Response, ApiError> {
    legal(state, "terms.html", "text/html; charset=utf-8").await
}

pub async fn credits(State(state): State<Shared>) -> Result<Response, ApiError> {
    legal(state, "credits.html", "text/html; charset=utf-8").await
}

pub async fn sky_catalog(State(state): State<Shared>) -> Result<Response, ApiError> {
    legal(state, "sky_catalog.json", "application/json").await
}

async fn records(state: &Shared) -> Result<Vec<Value>, ApiError> {
    let data = tokio::fs::read(state.config.assets.join("curated_bundle/manifest.json"))
        .await
        .map_err(ApiError::internal)?;
    let manifest: Value = serde_json::from_slice(&data).map_err(ApiError::internal)?;
    let mut rows = manifest["highlights"]
        .as_array()
        .ok_or_else(|| ApiError::internal("invalid manifest"))?
        .clone();
    rows.retain(|row| row["enabled"].as_bool().unwrap_or(true));
    rows.sort_by(|a, b| row_key(a).cmp(&row_key(b)));
    Ok(rows)
}

fn row_key(row: &Value) -> (&str, i64, i64) {
    (
        row["body_id"].as_str().unwrap_or_default(),
        row["sort_order"].as_i64().unwrap_or_default(),
        row["id"].as_i64().unwrap_or_default(),
    )
}

fn version(rows: &[Value]) -> String {
    // Match the compact, sorted, ASCII JSON used by Django for the shared manifest.
    let utf8 = serde_json::to_string(rows).expect("manifest contains valid JSON");
    let mut ascii = String::with_capacity(utf8.len());
    for c in utf8.chars() {
        if c.is_ascii() && c != '\u{7f}' {
            ascii.push(c);
        } else {
            use std::fmt::Write;
            for unit in c.encode_utf16(&mut [0; 2]) {
                let _ = write!(ascii, "\\u{unit:04x}");
            }
        }
    }
    format!("{:x}", Sha1::digest(ascii.as_bytes()))[..16].to_owned()
}

fn curated_response(headers: &HeaderMap, version: String, payload: Value) -> Response {
    let etag = format!("\"{version}\"");
    let mut r = if matches(headers, &etag) {
        StatusCode::NOT_MODIFIED.into_response()
    } else {
        Json(payload).into_response()
    };
    r.headers_mut().insert(header::ETAG, etag.parse().unwrap());
    r.headers_mut()
        .insert(header::CACHE_CONTROL, REVALIDATE.parse().unwrap());
    r
}

pub async fn curated_index(
    State(state): State<Shared>,
    headers: HeaderMap,
) -> Result<Response, ApiError> {
    let rows = records(&state).await?;
    let mut bodies = BTreeMap::new();
    for row in &rows {
        let id = row_key(row).0;
        let entry = bodies.entry(id).or_insert((&row["body_name"], 0));
        entry.1 += 1;
    }
    let entries: Vec<_> = bodies.into_iter().map(|(body_id, (body_name, count))|
        json!({"body_id":body_id, "body_name":body_name, "count":count})).collect();
    let version = version(&rows);
    let updated = rows.iter().filter_map(|r| r["updated_at"].as_str()).max();
    Ok(curated_response(
        &headers,
        version.clone(),
        json!({"version":version,"updated_at":updated,"bodies":entries}),
    ))
}

pub async fn curated_body(
    State(state): State<Shared>,
    RoutePath(body): RoutePath<String>,
    headers: HeaderMap,
) -> Result<Response, ApiError> {
    let rows: Vec<_> = records(&state)
        .await?
        .into_iter()
        .filter(|r| row_key(r).0 == body)
        .collect();
    if rows.is_empty() {
        return Err(ApiError::missing("No curated highlights for this object."));
    }
    let base = state.config.public_url.clone().unwrap_or_else(|| {
        let host = headers
            .get(header::HOST)
            .and_then(|v| v.to_str().ok())
            .filter(|v| v.parse::<axum::http::uri::Authority>().is_ok())
            .unwrap_or("localhost:8080");
        let scheme = if crate::on_vercel() { "https" } else { "http" };
        format!("{scheme}://{host}")
    });
    let base = base.trim_end_matches('/');
    let highlights: Vec<_> = rows
        .iter()
        .map(|r| {
            let name = r["image_file"].as_str().unwrap_or_default();
            let stem = Path::new(name)
                .file_stem()
                .and_then(|p| p.to_str())
                .unwrap_or_default();
            let mut out = json!({
                "image_url": format!("{base}/api/curated/image/{name}"),
                "thumbnail_url": format!("{base}/api/curated/image/{stem}_t.jpg"),
            });
            for key in [
                "id",
                "title",
                "source_outlet",
                "source_url",
                "credit",
                "caption",
                "ra",
                "dec",
            ] {
                out[key] = r[key].clone();
            }
            for key in [
                "source_link_text",
                "license_name",
                "license_url",
                "modifications",
            ] {
                out[key] = json!(r[key].as_str().unwrap_or_default());
            }
            out
        })
        .collect();
    let version = version(&rows);
    Ok(curated_response(
        &headers,
        version.clone(),
        json!({
            "body_id":body, "body_name": rows[0]["body_name"],"version":version,"highlights":highlights
        }),
    ))
}

pub async fn curated_image(
    State(state): State<Shared>,
    RoutePath(name): RoutePath<String>,
    headers: HeaderMap,
) -> Result<Response, ApiError> {
    static NAME: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"^[A-Za-z0-9_-][A-Za-z0-9_.-]*\.(jpg|jpeg|png|webp)$").unwrap()
    });
    let ext = NAME
        .captures(&name)
        .ok_or_else(|| ApiError::missing("Unknown image."))?;
    let content_type = match &ext[1] {
        "jpg" | "jpeg" => "image/jpeg",
        "png" => "image/png",
        _ => "image/webp",
    };
    let root = tokio::fs::canonicalize(state.config.assets.join("curated_bundle/images"))
        .await
        .map_err(|_| ApiError::missing("Unknown image."))?;
    let path = tokio::fs::canonicalize(root.join(name))
        .await
        .map_err(|_| ApiError::missing("Unknown image."))?;
    if path.parent() != Some(root.as_path()) {
        return Err(ApiError::missing("Unknown image."));
    }
    serve(path, content_type, DAY, Some(&headers)).await
}
