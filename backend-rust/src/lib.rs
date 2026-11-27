mod assets;
mod catalog;
mod imagery;
mod mission;
mod projection;
mod solve;

use axum::{
    Json, Router,
    extract::{ConnectInfo, Request, State},
    http::{Method, StatusCode, header},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::{get, post},
};
use moka::sync::Cache;
use serde_json::json;
use std::{net::SocketAddr, path::PathBuf, sync::Arc, time::Duration};
use tokio::sync::{OnceCell, Semaphore};
use tower_http::cors::{Any, CorsLayer};

pub struct Config {
    pub assets: PathBuf,
    pub public_url: Option<String>,
    pub bind_cors: bool,
    pub default_provider: String,
    pub cds_url: String,
    pub mirror_url: String,
    pub esasky_url: String,
    pub mast_url: String,
    pub solver_db: Option<PathBuf>,
    pub http_timeout: Duration,
    pub max_work: usize,
    pub solve_ms: u32,
    pub general_rate: u32,
    pub heavy_rate: u32,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            assets: PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../backend"),
            public_url: None,
            bind_cors: true,
            default_provider: "dss2_color".into(),
            cds_url: "https://alasky.cds.unistra.fr/hips-image-services/hips2fits".into(),
            mirror_url: "https://skies.esac.esa.int".into(),
            esasky_url: "https://cdn.skies.esac.esa.int".into(),
            mast_url: "https://mast.stsci.edu/api/v0/invoke".into(),
            solver_db: None,
            http_timeout: Duration::from_secs(25),
            max_work: 2,
            solve_ms: 10_000,
            general_rate: 120,
            heavy_rate: 20,
        }
    }
}

impl Config {
    pub fn from_env() -> anyhow::Result<Self> {
        let mut config = Self::default();
        for (key, target) in [
            ("NIGHTSKY_CDS_URL", &mut config.cds_url),
            ("NIGHTSKY_MIRROR_URL", &mut config.mirror_url),
            ("NIGHTSKY_ESASKY_URL", &mut config.esasky_url),
            ("NIGHTSKY_MAST_URL", &mut config.mast_url),
            ("NIGHTSKY_DEFAULT_PROVIDER", &mut config.default_provider),
        ] {
            if let Ok(value) = std::env::var(key) {
                *target = value;
            }
        }
        if let Some(path) = std::env::var_os("NIGHTSKY_ASSETS") {
            config.assets = path.into();
        }
        config.public_url = std::env::var("NIGHTSKY_PUBLIC_URL").ok();
        config.solver_db = std::env::var_os("NIGHTSKY_SOLVER_DB").map(PathBuf::from);
        if config.solver_db.is_none() {
            let local =
                PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("local/default_database.npz");
            config.solver_db = local.is_file().then_some(local);
        }
        if let Ok(value) = std::env::var("NIGHTSKY_HTTP_TIMEOUT_SECS") {
            config.http_timeout = Duration::from_secs(value.parse()?);
        }
        if let Ok(value) = std::env::var("NIGHTSKY_MAX_WORK") {
            config.max_work = value.parse()?;
        }
        if let Ok(value) = std::env::var("NIGHTSKY_HEAVY_PER_MINUTE") {
            config.heavy_rate = value.parse()?;
        }
        if let Ok(value) = std::env::var("NIGHTSKY_GENERAL_PER_MINUTE") {
            config.general_rate = value.parse()?;
        }
        config.bind_cors = std::env::var("NIGHTSKY_CORS").as_deref() != Ok("0");
        Ok(config)
    }
}

struct App {
    config: Config,
    client: reqwest::Client,
    network: Arc<Semaphore>,
    work: Arc<Semaphore>,
    heavy: Semaphore,
    catalog: OnceCell<catalog::Catalog>,
    panorama: OnceCell<Arc<imagery::Panorama>>,
    imagery: imagery::Caches,
    landmarks: catalog::LandmarkCache,
    solver: Option<solve::PlateSolver>,
    rates: Cache<(std::net::IpAddr, bool), Arc<std::sync::Mutex<Rate>>>,
}

struct Rate {
    started: std::time::Instant,
    count: u32,
}

type Shared = Arc<App>;

pub fn on_vercel() -> bool {
    std::env::var("VERCEL").as_deref() == Ok("1")
        && std::env::var("VERCEL_DEV").as_deref() != Ok("1")
}

pub fn app(config: Config) -> anyhow::Result<Router> {
    anyhow::ensure!(
        (1..=64).contains(&config.max_work),
        "invalid maximum work count"
    );
    anyhow::ensure!(
        imagery::Provider::parse(&config.default_provider).is_some(),
        "unknown default provider"
    );
    let client = reqwest::Client::builder()
        .connect_timeout(Duration::from_secs(5))
        .timeout(config.http_timeout)
        .user_agent("NightSky/0.1 (Rust backend)")
        .build()?;
    let cors_enabled = config.bind_cors;
    let solver = config
        .solver_db
        .as_deref()
        .map(solve::PlateSolver::load)
        .transpose()?;
    if solver.is_none() {
        tracing::warn!("Plate database unavailable. Sensor fallback is enabled.");
    }
    let state = Arc::new(App {
        work: Arc::new(Semaphore::new(config.max_work)),
        heavy: Semaphore::new(config.max_work * 2),
        network: Arc::new(Semaphore::new(16)),
        config,
        client,
        solver,
        catalog: OnceCell::new(),
        panorama: OnceCell::new(),
        imagery: imagery::Caches::new(),
        landmarks: catalog::LandmarkCache::new(),
        rates: Cache::builder()
            .max_capacity(20_000)
            .time_to_idle(Duration::from_secs(120))
            .build(),
    });
    let mut router = Router::new()
        .route("/", get(index))
        .route("/api", get(index))
        .route("/api/", get(index))
        .route("/privacy/", get(assets::privacy))
        .route("/terms/", get(assets::terms))
        .route("/credits/", get(assets::credits))
        .route("/legal/sky_catalog.json", get(assets::sky_catalog))
        .route(
            "/api/panorama/nasa2020-v1/{resolution}/{name}",
            get(assets::panorama),
        )
        .route("/api/curated/image/{name}", get(assets::curated_image));
    for suffix in ["", "/"] {
        router = router
            .route(
                &format!("/api/solve{suffix}"),
                post(solve::handle).layer(solve::body_limit()),
            )
            .route(&format!("/api/providers{suffix}"), get(imagery::providers))
            .route(&format!("/api/sky-image{suffix}"), post(imagery::sky_image))
            .route(&format!("/api/landmarks{suffix}"), get(catalog::landmarks))
            .route(
                &format!("/api/landmark-detail{suffix}"),
                get(catalog::landmark_detail),
            )
            .route(
                &format!("/api/curated/index{suffix}"),
                get(assets::curated_index),
            )
            .route(
                &format!("/api/curated/{{body}}{suffix}"),
                get(assets::curated_body),
            );
    }
    let mut router = router
        .fallback(async || ApiError::missing("Endpoint not found."))
        .method_not_allowed_fallback(async || {
            ApiError(
                StatusCode::METHOD_NOT_ALLOWED,
                "INVALID_REQUEST",
                "Method not allowed.".into(),
            )
        })
        .layer(middleware::from_fn_with_state(state.clone(), guard))
        .with_state(state);
    if cors_enabled {
        router = router.layer(
            CorsLayer::new()
                .allow_origin(Any)
                .allow_headers([header::CONTENT_TYPE, header::IF_NONE_MATCH])
                .allow_methods([Method::GET, Method::POST, Method::HEAD])
                .expose_headers(
                    [
                        "x-provider",
                        "x-provider-name",
                        "x-credit",
                        "x-fallback-used",
                        "x-fallback-reason",
                        "x-fallback-message",
                        "etag",
                    ]
                    .map(header::HeaderName::from_static),
                ),
        );
    }
    Ok(router)
}

async fn guard(State(state): State<Shared>, request: Request, next: Next) -> Response {
    let path = request.uri().path().trim_end_matches('/');
    let heavy = matches!(
        path,
        "/api/solve" | "/api/sky-image" | "/api/landmark-detail"
    );
    if path.starts_with("/api/")
        && !path.starts_with("/api/panorama/")
        && let Some(ConnectInfo(peer)) = request.extensions().get::<ConnectInfo<SocketAddr>>()
    {
        let ip = if on_vercel() && peer.ip().is_loopback() {
            request
                .headers()
                .get("x-vercel-forwarded-for")
                .and_then(|header| header.to_str().ok())
                .and_then(|value| value.parse().ok())
                .unwrap_or_else(|| peer.ip())
        } else {
            peer.ip()
        };
        for bucket in [false, true].into_iter().take(if heavy { 2 } else { 1 }) {
            let limit = if bucket {
                state.config.heavy_rate
            } else {
                state.config.general_rate
            };
            let rate = state.rates.get_with((ip, bucket), || {
                Arc::new(std::sync::Mutex::new(Rate {
                    started: std::time::Instant::now(),
                    count: 0,
                }))
            });
            let mut rate = rate.lock().expect("rate mutex");
            let elapsed = rate.started.elapsed().as_secs();
            if elapsed >= 60 {
                rate.started = std::time::Instant::now();
                rate.count = 0;
            }
            if rate.count >= limit {
                return (
                    [(header::RETRY_AFTER, (60 - elapsed.min(59)).to_string())],
                    ApiError(
                        StatusCode::TOO_MANY_REQUESTS,
                        "INVALID_REQUEST",
                        "Request was throttled.".into(),
                    ),
                )
                    .into_response();
            }
            rate.count += 1;
        }
    }
    let _heavy = if heavy {
        match state.heavy.try_acquire() {
            Ok(permit) => Some(permit),
            Err(_) => {
                return ApiError::unavailable("Server is busy. Please try again.").into_response();
            }
        }
    } else {
        None
    };
    let mut response = next.run(request).await;
    let headers = response.headers_mut();
    headers.insert(header::X_CONTENT_TYPE_OPTIONS, "nosniff".parse().unwrap());
    headers.insert(header::X_FRAME_OPTIONS, "DENY".parse().unwrap());
    headers.insert(header::REFERRER_POLICY, "no-referrer".parse().unwrap());
    response
}

async fn index() -> Json<serde_json::Value> {
    Json(json!({"status": "ok", "endpoints": [
        "POST /api/solve", "GET /api/providers", "POST /api/sky-image", "GET /api/landmarks",
        "GET /api/landmark-detail", "GET /api/curated/index/", "GET /api/curated/<body_id>/"
    ]}))
}

#[derive(Debug)]
struct ApiError(StatusCode, &'static str, String);

impl ApiError {
    fn invalid(message: impl Into<String>) -> Self {
        Self(StatusCode::BAD_REQUEST, "INVALID_REQUEST", message.into())
    }
    fn missing(message: impl Into<String>) -> Self {
        Self(StatusCode::NOT_FOUND, "NOT_FOUND", message.into())
    }
    fn no_coverage(message: impl Into<String>) -> Self {
        Self(StatusCode::NOT_FOUND, "NO_COVERAGE", message.into())
    }
    fn unavailable(message: impl Into<String>) -> Self {
        Self(
            StatusCode::SERVICE_UNAVAILABLE,
            "PROVIDER_UNAVAILABLE",
            message.into(),
        )
    }
    fn internal(error: impl std::fmt::Display) -> Self {
        tracing::error!(%error, "request failed");
        Self(
            StatusCode::INTERNAL_SERVER_ERROR,
            "INTERNAL_ERROR",
            "Something went wrong. Please try again.".into(),
        )
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        (
            self.0,
            Json(json!({"error": {"code": self.1, "message": self.2}})),
        )
            .into_response()
    }
}

async fn blocking<T: Send + 'static>(
    state: &App,
    task: impl FnOnce() -> T + Send + 'static,
) -> Result<T, ApiError> {
    let permit = state
        .work
        .clone()
        .acquire_owned()
        .await
        .map_err(|_| ApiError::unavailable("Server is busy. Please try again."))?;
    tokio::task::spawn_blocking(move || {
        let _permit = permit;
        task()
    })
    .await
    .map_err(ApiError::internal)
}

fn in_range(value: f64, min: f64, max: f64) -> bool {
    (min..=max).contains(&value)
}
