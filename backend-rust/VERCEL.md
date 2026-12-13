# Deploy Rust on NightSky’s existing Vercel domain

The Flutter app uses `https://nightsky-backend.vercel.app`. Rust serves this domain on the existing Vercel project named `backend`. Django remains available for rollback and local authoring.

| Vercel setting | Value |
| --- | --- |
| Project | `backend` |
| Production domain | `nightsky-backend.vercel.app` |
| Git repository and production branch | `HSAlpha-Code/NightSky`, `main` |
| Root Directory | `backend-rust` |
| Framework Preset | Rust |
| Include source files outside of the Root Directory | Enabled |
| Skip deployment for unaffected projects | Disabled |
| Ignored Build Step | Automatic |
| Auto-assign Custom Production Domains | Disabled so builds can be verified before promotion |

## Stage and promote Rust

1. In GitHub, make the **Django**, **Rust**, and **Flutter** checks from the [CI workflow](../.github/workflows/ci.yml) required for merging into `main`.
2. In Vercel, turn off **Auto-assign Custom Production Domains** under **Settings → Environments → Production → Branch Tracking**. Confirm the build settings above and record the current deployment for rollback.
3. Check that CI passed for the commit on the staged deployment. Run the smoke tests below against that deployment URL. Vercel protection may require signing in or using `vercel curl`. For changes affecting the solver, imagery, or request capacity, record the applicable phone-photo, mosaic, device, and load results from [Migration validation](VALIDATION.md#differences-and-production-gates).
4. Promote the tested deployment in the **Deployments** tab and repeat the smoke checks on the production domain. [Vercel production promotions](https://vercel.com/docs/deployments/promoting-a-deployment) · [Vercel Git deployments](https://vercel.com/docs/git)

No new Flutter build or server setting is needed for installations using the default endpoint. Vercel supplies `PORT` automatically. The Rust deployment uses the request host for HTTPS curated media URLs.

## Verify

From the repository root in PowerShell, set `$origin` to the staged deployment URL for the first check and to the production domain after promotion.

```powershell
$origin = 'https://nightsky-backend.vercel.app'
curl.exe -f "$origin/"
curl.exe -f "$origin/api/providers"
curl.exe -f "$origin/api/curated/index/"
curl.exe -f "$origin/credits/"
curl.exe -f -F 'image=@backend-rust/local/alt40.tiff' "$origin/api/solve"
```

Run `python backend-rust/tools/fetch_solver_data.py --examples` first for the last command. Expect `source: "plate_solve"` and coordinates near RA 230.67°, Dec +11.04°. Open `/api/curated/NGC1976/` and follow an image URL to verify HTTPS media delivery.

## Roll back

Use **Instant Rollback** to restore the previous verified deployment. If continuing to deploy Django after the rollback, set the Root Directory to `backend` and the Framework Preset to Django. Configure `DJANGO_SECRET_KEY` and set `DJANGO_ALLOWED_HOSTS` to the backend domain plus any preview hosts. Set `CACHE_BACKEND=redis` and `CACHE_LOCATION` if using shared Redis. [Vercel Instant Rollback](https://vercel.com/docs/instant-rollback)

## How the Rust build works

The standalone Rust builder runs `build.sh` before compilation. The script copies the required shared files and fetches the pinned ESA database with SHA-256 verification. The binary embeds the archive and extracts it once on startup. Flutter downloads optional 16K and 32K packs from GitHub Releases. Vercel instances have independent caches and may suspend background MAST lookups after a response, so landmark availability badges can take longer to populate. Direct detail requests resolve their imagery during the request. [Standalone Axum builder fixture](https://github.com/vercel/vercel/tree/main/packages/rust/test/fixtures/02-standalone-axum) · [Vercel Function limits](https://vercel.com/docs/functions/limitations)
