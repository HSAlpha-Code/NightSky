use std::net::SocketAddr;

use anyhow::Context;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt().with_target(false).init();
    let addr = bind_address()?;
    #[cfg(unix)]
    let mut terminate = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        .context("Could not register the SIGTERM handler")?;
    let mut config = nightsky_backend::Config::from_env()?;
    let staged = packaged_assets()?;
    if let Some(staged) = &staged {
        config.assets = staged.path().to_owned();
        config.solver_db = Some(staged.path().join("default_database.npz"));
    }
    let app = nightsky_backend::app(config)?;
    let listener = tokio::net::TcpListener::bind(addr).await.with_context(|| {
        format!("Could not listen on {addr}. Choose another port if it is in use.")
    })?;
    tracing::info!(address = %listener.local_addr()?, "NightSky listening");
    axum::serve(
        listener,
        app.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .with_graceful_shutdown(async move {
        #[cfg(unix)]
        tokio::select! {
            _ = terminate.recv() => {},
            _ = tokio::signal::ctrl_c() => {},
        }
        #[cfg(not(unix))]
        let _ = tokio::signal::ctrl_c().await;
    })
    .await?;
    Ok(())
}

fn bind_address() -> anyhow::Result<SocketAddr> {
    if let Ok(port) = std::env::var("PORT") {
        let port: u16 = port.parse().context("Invalid PORT")?;
        return Ok(SocketAddr::from(([0, 0, 0, 0], port)));
    }
    std::env::var("NIGHTSKY_BIND")
        .unwrap_or_else(|_| "127.0.0.1:8080".into())
        .parse()
        .context("Invalid NIGHTSKY_BIND")
}

fn packaged_assets() -> anyhow::Result<Option<tempfile::TempDir>> {
    #[cfg(nightsky_bundled_assets)]
    let archive: Option<&[u8]> = Some(include_bytes!(env!("NIGHTSKY_ASSET_ARCHIVE")));
    #[cfg(not(nightsky_bundled_assets))]
    let archive: Option<&[u8]> = None;

    let Some(archive) = archive else {
        anyhow::ensure!(
            !nightsky_backend::on_vercel(),
            "Missing Vercel assets. Check that build.sh ran before compiling Rust."
        );
        return Ok(None);
    };
    let directory = tempfile::Builder::new().prefix("nightsky-").tempdir()?;
    tar::Archive::new(archive)
        .unpack(directory.path())
        .context("Could not unpack NightSky deployment assets")?;
    Ok(Some(directory))
}
