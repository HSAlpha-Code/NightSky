# NightSky Rust backend

An Axum service for the existing Flutter API. It runs locally or as a standalone binary in a Linux container. It uses the checked-in NightSky assets as read-only input and runs without a Python interpreter, Django, or a database service.

## Run locally

Install Rust through [rustup](https://rustup.rs/). The Windows build uses the MSVC toolchain and Visual Studio C++ Build Tools with the Windows SDK. On Linux, install the system C compiler and linker for the Rustls cryptography dependency. The lockfile was tested with Rust 1.100.1 on Windows.

From the repository root, stage the 47.1 MiB ESA plate database and start the server.

```text
python backend-rust/tools/fetch_solver_data.py
cargo run --release --locked --manifest-path backend-rust/Cargo.toml
curl http://127.0.0.1:8080/api/providers
```

The download helper uses the Python standard library and checks the SHA-256 of the pinned asset. You can also download the [ESA database](https://raw.githubusercontent.com/esa/tetra3/f9fa2eb9a32a5efc529e2d86f0b59f35b1e9028d/tetra3/data/default_database.npz) with any HTTP client and save it as `backend-rust/local/default_database.npz`. Its SHA-256 is `4fad84d8d7d922e240abbb557dd6329ed94468c76657eebd4a3d9d042ab0f412`.

On Windows, use the PowerShell launcher if `cargo` is missing from the current terminal's `PATH`. It finds the standard Rustup installation directly. Keep this terminal open while the server is running.

```powershell
.\backend-rust\run-local.ps1
```

If port 8080 is occupied, run `.\backend-rust\run-local.ps1 -Bind '127.0.0.1:8081'` and use that port in the app. Verify from a second terminal with `curl.exe http://127.0.0.1:8080/api/providers`.

Configure the Flutter app's existing server setting with the Rust server's base address, including `/api`. Use the host's LAN address for a physical phone and set `NIGHTSKY_BIND=0.0.0.0:8080` to listen on the LAN. Use HTTPS when a platform policy requires it. The development defaults leave port 8000 available for Django.

| Variable | Default | Purpose |
| --- | --- | --- |
| `NIGHTSKY_BIND` | `127.0.0.1:8080` | Local listen address. Vercel supplies `PORT` and binds to that port automatically. |
| `NIGHTSKY_ASSETS` | Sibling `backend/` from the build checkout | Root containing `data/catalogs`, `legal`, `curated_bundle`, and `panorama_packs`. Set an absolute path when moving the binary. |
| `NIGHTSKY_SOLVER_DB` | `backend-rust/local/default_database.npz` if present | Database path. An explicit invalid path fails startup. Without a database the solve endpoint uses sensor fallback and logs the missing capability. |
| `NIGHTSKY_PUBLIC_URL` | HTTP origin derived from `Host` | Public origin for curated image URLs, without `/api`. Set the HTTPS origin behind a reverse proxy. |
| `NIGHTSKY_CORS` | `1` | Set to `0` to disable the built-in cross-origin policy. |
| `NIGHTSKY_DEFAULT_PROVIDER` | `dss2_color` | Default sky-image provider |
| `NIGHTSKY_CDS_URL` | CDS hips2fits | DSS2 and 2MASS cutout service |
| `NIGHTSKY_MIRROR_URL` | ESA ESASky | DSS2/2MASS HiPS mirrors. An empty value disables these mirrors. |
| `NIGHTSKY_ESASKY_URL` | ESA HiPS CDN | Telescope mosaic tiles |
| `NIGHTSKY_MAST_URL` | STScI MAST | Background landmark coverage lookup |
| `NIGHTSKY_HTTP_TIMEOUT_SECS` | `25` | Upstream per-request timeout. MAST searches use 40 seconds and may retry a timeout with a smaller cone. |
| `NIGHTSKY_MAX_WORK` | `2` | Concurrent blocking jobs. Heavy requests have a separate admission limit of twice this number. |
| `NIGHTSKY_GENERAL_PER_MINUTE`, `NIGHTSKY_HEAVY_PER_MINUTE` | `120`, `20` | Per-peer process-local request limits. The network peer is taken from the socket. |

In PowerShell set variables with `$env:NIGHTSKY_BIND = '0.0.0.0:8080'`. In Bash use `export NIGHTSKY_BIND=0.0.0.0:8080`.

Use a trusted solver database for `NIGHTSKY_SOLVER_DB`. The Vercel build and the
local fetch tool verify the SHA-256 of the bundled ESA database. Verify the
source and checksum of any replacement before mounting it.

## API and architecture

- **Solve** accepts multipart photos with the existing metadata schema. It checks encoded bytes and decoded dimensions, handles EXIF orientation, and retains high-bit-depth grayscale data for centroid extraction. Olive-solve can load the same ESA tetra3 NPZ database used in Python. It uses the sky position of a pixel above the center to derive position angle and the same 25° sensor consistency gate. One in-memory solver holds its mutable scratch buffers behind a mutex. The lost-in-space search has a 10-second timeout. [olive-solve](https://github.com/oakamil/olive-solve/tree/06ae16e4927966494fa060edc288b4d976568f85) · [ESA tetra3](https://github.com/esa/tetra3)
- **Sensor fallback** uses device-to-ENU rotations, SOFA observed-place to ICRS, and NOAA WMM2025 declination. WMM uses the UTC day and clips dates to 2025–2029. The transformation disables refraction, uses UTC as UT1, and sets polar motion to zero. Clock and Earth orientation approximations apply only to the sensor result and plate-solve hint. [SOFA atoc13](https://docs.rs/sofars/0.6.3/sofars/astro/fn.atoc13.html) · [NOAA WMM](https://www.ncei.noaa.gov/products/world-magnetic-model)
- **Sky images** preserve provider selection, the legacy NASA alias, fallback behavior, image formats, and Flutter attribution headers. The Rust mirror path credits ESA when it supplies DSS2 imagery. A pooled Reqwest client fetches CDS cutouts and ESA tiles. The native TAN projection supplies both the HiPS renderer and the NASA map cutout renderer. The latter samples the original 8K Galactic panorama with bilinear interpolation and encodes a lossless PNG. Byte-weighted caches limit process memory and coalesce identical in-flight cutouts and tile downloads. [CDS hips2fits](https://alasky.cds.unistra.fr/hips-image-services/hips2fits) · [CDS HEALPix](https://github.com/cds-astro/cds-healpix-rust) · [NASA map provenance](../backend/panorama_packs/SOURCES.md)
- **Landmarks** parse the shipped OpenNGC and IAU name lists, project markers into the image, and perform asynchronous, bounded MAST coverage lookups. Detail endpoints render DSS2 and Hubble/JWST mosaics from ESA HiPS. Telescope detail comes from footprint-checked layers with a survey backdrop and saturation-aware 2MASS fallback. The Rust morphology, Gaussian edge handling, and JPEG encoder can produce different pixels from SciPy and Pillow.
- **Curated and static content** serve the shared bundle and versioned assets with conditional or immutable cache headers. The local Python curator remains the authoring tool. Export its bundle into the configured asset root for Rust. The Rust service also serves panorama packs if the files exist locally. The Flutter download flow uses GitHub release assets.

Compared with a new catalog or custom solver, olive-solve gives a controlled comparison on the same star database and retains the native centroid pipeline. The separate tetra3rs project offers a Gaia/Hipparcos workflow and a richer camera model, but its database differs and its upstream describes the API as alpha. Astrometry.net would add a separate executable and index set. The partial pure-Rust ERFA port provides fewer observed-coordinate routines, while C ERFA bindings would add platform build requirements. Sofars has the needed SOFA routine in Rust. Axum and Tokio keep network work asynchronous and allow CPU work and file streaming to use different execution paths. [tetra3rs](https://github.com/ssmichael1/tetra3rs) · [ERFA for Rust](https://docs.rs/erfa) · [Axum](https://github.com/tokio-rs/axum)

Olive-solve is Apache-2.0. Axum, Tokio, and Sofars declare MIT. Reqwest, CDS HEALPix, and the WMM crate offer MIT or Apache-2.0. The locked transitive crates have their own licenses. Review the third-party notices from the exact lockfile when redistributing a built package. [olive-solve license](https://github.com/oakamil/olive-solve/blob/06ae16e4927966494fa060edc288b4d976568f85/LICENSE.md)

## Validation

```text
cargo test --release --locked --manifest-path backend-rust/Cargo.toml
cargo clippy --locked --manifest-path backend-rust/Cargo.toml --all-targets -- -D warnings
python backend-rust/tools/fetch_solver_data.py --examples
python -m venv backend-rust/.venv
```

Activate the validation environment with `backend-rust/.venv/Scripts/Activate.ps1` on Windows or `source backend-rust/.venv/bin/activate` on Linux. From the repository root, run the comparison with the Python reference dependencies installed in that environment.

```text
python -m pip install -r backend/requirements.txt
cargo build --release --locked --manifest-path backend-rust/Cargo.toml
python backend-rust/tools/compare.py --samples 15
```

The comparison starts both servers locally on temporary ports, tests the Flutter response shapes and representative outputs, and reports latency and process working set. It uses the same database and photos for both engines. Add `--live` to measure the DSS2 path and enable live MAST calls. The release benchmark and open validation gaps are documented in [VALIDATION.md](VALIDATION.md).

## Deployment

For GitHub-triggered deployments on the existing NightSky domain, follow [VERCEL.md](VERCEL.md). The existing Vercel project uses the standalone Rust builder when its root directory is set to `backend-rust`.

For a staging instance, run the release binary as a long-lived process behind HTTPS. That gives the loaded plate catalog and the image caches a chance to be reused. Use edge per-client rate limits behind a reverse proxy. Otherwise, all clients forwarded over the same proxy address share a Rust per-peer bucket. Tune concurrency and timeouts against the intended instance memory and the Flutter client timeouts before public rollout.

The container build copies the shared runtime assets and mounts the solver database. Optional 16K and 32K packs can be mounted individually into the corresponding subdirectories under `/app/assets/panorama_packs`.

```sh
docker build -f backend-rust/Dockerfile -t nightsky-rust .
docker run --rm -p 127.0.0.1:8080:8080 \
  --mount "type=bind,source=$PWD/backend-rust/local,target=/data,readonly" nightsky-rust
```

In PowerShell put the `docker run` arguments on one line. The Linux container uses a non-root UID and needs read access to the mounted database.


## Data and attribution

Repository code is MIT. Asset rights stay with their sources. Preserve the shared legal files and the individual credits in the curated manifest when packaging. OpenNGC is CC BY-SA 4.0. IAU star names come from the Catalog of Star Names and the Working Group on Star Names. NASA map attribution includes NASA Goddard SVS and ESA/Gaia/DPAC. The plate database and two test photographs are separately fetched from ESA tetra3 under its upstream terms. The telescope images are attributed to their mission and ESA ESASky, and DSS2 and 2MASS retain their provider credits. [NightSky credits](../backend/legal/credits.html) · [NASA map sources](../backend/panorama_packs/SOURCES.md) · [ESA tetra3 license](https://github.com/esa/tetra3/blob/f9fa2eb9a32a5efc529e2d86f0b59f35b1e9028d/LICENSE.txt)
