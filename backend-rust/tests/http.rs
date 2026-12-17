use std::io::Cursor;

use axum::{
    Router,
    body::{Body, to_bytes},
    http::{Request, StatusCode},
};
use image::{DynamicImage, ImageFormat};
use nightsky_backend::{Config, app};
use serde_json::Value;
use tower::ServiceExt;

async fn get(app: &Router, path: &str) -> axum::response::Response {
    app.clone()
        .oneshot(Request::get(path).body(Body::empty()).unwrap())
        .await
        .unwrap()
}

async fn data(result: axum::response::Response) -> Value {
    serde_json::from_slice(&to_bytes(result.into_body(), 16_000_000).await.unwrap()).unwrap()
}

#[tokio::test]
async fn bundled_assets_and_conditional_requests() {
    let app = app(Config::default()).unwrap();
    let result = get(&app, "/api/curated/index/").await;
    assert_eq!(result.status(), StatusCode::OK);
    let etag = result.headers()["etag"].clone();
    assert!(!data(result).await["bodies"].as_array().unwrap().is_empty());
    let request = Request::get("/api/curated/index")
        .header("if-none-match", format!("W/{}", etag.to_str().unwrap()))
        .body(Body::empty())
        .unwrap();
    let response = app.clone().oneshot(request).await.unwrap();
    assert_eq!(response.status(), StatusCode::NOT_MODIFIED);
    assert_eq!(response.headers()["etag"], etag);
    let image = get(&app, "/api/curated/body-missing").await;
    assert_eq!(image.status(), StatusCode::NOT_FOUND);
    assert_eq!(data(image).await["error"]["code"], "NOT_FOUND");
    assert_eq!(
        get(&app, "/api/curated/image/%2e%2e%2fprivacy.html")
            .await
            .status(),
        StatusCode::NOT_FOUND
    );
    let panorama = get(&app, "/api/panorama/nasa2020-v1/16k/manifest.json").await;
    assert_eq!(panorama.status(), StatusCode::OK);
    assert_eq!(
        panorama.headers()["cache-control"],
        "public, max-age=31536000, immutable"
    );
    assert_eq!(get(&app, "/privacy/").await.status(), StatusCode::OK);
}

#[tokio::test]
async fn dss_cutout_request_attribution_and_fallback() {
    let upstream = Router::new().route(
        "/",
        axum::routing::get(
            |axum::extract::Query(p): axum::extract::Query<
                std::collections::HashMap<String, String>,
            >| async move {
                assert_eq!(p["hips"], "CDS/P/DSS2/color");
                assert_eq!(p["format"], "jpg");
                assert!(!p.contains_key("rotation_angle"));
                let w: Value = serde_json::from_str(&p["wcs"]).unwrap();
                assert_eq!(w["CTYPE1"], "RA---TAN");
                assert_eq!(w["CTYPE2"], "DEC--TAN");
                assert_eq!(w["RADESYS"], "ICRS");
                assert_eq!(w["CRVAL1"], 359.0);
                assert_eq!(w["CRPIX1"], 32.5);
                assert_eq!(w["CRPIX2"], 48.5);
                assert_eq!(w["NAXIS1"], 64);
                assert_eq!(w["NAXIS2"], 96);
                let (sin, cos) = 75_f64.to_radians().sin_cos();
                for (key, value) in [
                    ("CD1_1", -cos),
                    ("CD1_2", sin),
                    ("CD2_1", sin),
                    ("CD2_2", cos),
                ] {
                    assert!((w[key].as_f64().unwrap() * 64.0 - value).abs() < 1e-12);
                }
                let mut bytes = Cursor::new(Vec::new());
                DynamicImage::new_rgb8(64, 96)
                    .write_to(&mut bytes, ImageFormat::Jpeg)
                    .unwrap();
                ([("content-type", "image/jpeg")], bytes.into_inner())
            },
        ),
    );
    let socket = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", socket.local_addr().unwrap());
    let server = tokio::spawn(async move {
        axum::serve(socket, upstream).await.unwrap();
    });
    let app = app(Config {
        cds_url: url,
        ..Default::default()
    })
    .unwrap();
    let response = app.oneshot(Request::post("/api/sky-image")
        .header("content-type","application/json")
        .body(Body::from(r#"{"ra":-1,"dec":0,"fov":1,"rotation":75,"provider":"nasa_starmap_2020","width":64,"height":96}"#))
        .unwrap()).await.unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(response.headers()["x-provider"], "dss2_color");
    assert_eq!(response.headers()["x-fallback-reason"], "NO_COVERAGE");
    assert_eq!(response.headers()["x-fallback-used"], "true");
    assert_eq!(response.headers()["cache-control"], "no-store");
    server.abort();
}

fn multipart(bytes: &[u8], meta: &str) -> Request<Body> {
    const B: &str = "nightsky-test";
    let mut body = format!("--{B}\r\nContent-Disposition: form-data; name=\"metadata\"\r\n\r\n{meta}\r\n--{B}\r\nContent-Disposition: form-data; name=\"image\"; filename=\"sky.png\"\r\nContent-Type: image/png\r\n\r\n").into_bytes();
    body.extend_from_slice(bytes);
    body.extend_from_slice(format!("\r\n--{B}--\r\n").as_bytes());
    Request::post("/api/solve")
        .header("content-type", format!("multipart/form-data; boundary={B}"))
        .body(Body::from(body))
        .unwrap()
}

#[tokio::test]
async fn solve_errors_and_greenwich_sensor_fallback() {
    let app = app(Config::default()).unwrap();
    let invalid = app
        .clone()
        .oneshot(multipart(b"not an image", "{}"))
        .await
        .unwrap();
    assert_eq!(invalid.status(), StatusCode::BAD_REQUEST);
    assert_eq!(data(invalid).await["error"]["code"], "INVALID_REQUEST");
    let oversized = app
        .clone()
        .oneshot(multipart(&vec![0; 4 * 1024 * 1024 + 1], "{}"))
        .await
        .unwrap();
    assert_eq!(oversized.status(), StatusCode::BAD_REQUEST);
    let mut buf = Cursor::new(Vec::new());
    DynamicImage::new_luma8(64, 64)
        .write_to(&mut buf, ImageFormat::Png)
        .unwrap();
    let result = app
        .clone()
        .oneshot(multipart(buf.get_ref(), "{}"))
        .await
        .unwrap();
    assert_eq!(result.status(), StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(data(result).await["error"]["code"], "SOLVE_FAILED");
    let meta = r#"{"latitude":51.4769,"longitude":0,"altitude":10,"timestamp":"1987-04-10T00:00:00Z","fov_deg":65,"orientation":{"rotation_matrix":[-1,0,0,0,1,0,0,0,-1],"reference":"true_north"}}"#;
    let solution = data(app.oneshot(multipart(buf.get_ref(), meta)).await.unwrap()).await;
    assert_eq!(solution["source"], "sensors");
    assert_eq!(solution["fov"], 65.0);
    assert!((solution["alt"].as_f64().unwrap() - 90.0).abs() < 1e-9);
    assert!((solution["ra"].as_f64().unwrap() - 197.5).abs() < 0.5);
    assert!((solution["dec"].as_f64().unwrap() - 51.4).abs() < 0.5);
}

#[tokio::test]
async fn m31_across_zero_ra_matches_dss_pixels() {
    let app = app(Config {
        mast_url: "http://127.0.0.1:1".into(),
        ..Default::default()
    })
    .unwrap();
    // Top-left, zero-based pixel centers from the explicit CDS FITS WCS.
    let result = get(
        &app,
        "/api/landmarks?ra=350.133333&dec=59.017222&fov=50.9&rotation=90&aspect=1.333333",
    )
    .await;
    let markers = data(result).await;
    let m31 = markers["landmarks"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"] == "NGC0224")
        .unwrap();
    assert!((m31["x"].as_f64().unwrap() * 300.0 - 0.5 - 53.47).abs() < 0.1);
    assert!((m31["y"].as_f64().unwrap() * 400.0 - 0.5 - 103.46).abs() < 0.1);
}

#[tokio::test]
async fn landmark_projection_and_no_coverage_shape() {
    let app = app(Config {
        mast_url: "http://127.0.0.1:1".into(),
        ..Default::default()
    })
    .unwrap();
    let result = get(
        &app,
        "/api/landmarks?ra=83.822&dec=-5.391&fov=12&rotation=36&aspect=1.5",
    )
    .await;
    assert_eq!(result.status(), StatusCode::OK);
    let markers = data(result).await;
    let m42 = markers["landmarks"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"] == "NGC1976")
        .unwrap();
    assert!((m42["x"].as_f64().unwrap() - 0.5).abs() < 0.002);
    assert!((m42["y"].as_f64().unwrap() - 0.5).abs() < 0.002);
    let result = get(&app, "/api/landmark-detail?id=HIP32349&view=jwst").await;
    assert_eq!(result.status(), StatusCode::NOT_FOUND);
    assert_eq!(data(result).await["error"]["code"], "NO_COVERAGE");
}
