# Deploy both NightSky backends with Vercel

Use two Vercel projects connected to the same GitHub repository, `HSAlpha-Code/NightSky`. Each project gets its own domain and deployment history. The Python project keeps its existing domain, environment variables, and `backend/vercel.json`.

| Vercel setting | Existing Python project | New Rust project |
| --- | --- | --- |
| Git repository | `HSAlpha-Code/NightSky` | `HSAlpha-Code/NightSky` |
| Production branch | `main` | `main` |
| Root Directory | `backend` | `backend-rust` |
| Framework | Keep the existing setting | Rust, selected by `backend-rust/vercel.json` |
| Include source files outside of the Root Directory | Keep the existing setting | Enabled |
| Skip deployment for unaffected projects | Disabled | Disabled |
| Ignored Build Step | Automatic | Automatic |

## One-time dashboard setup

1. In the existing Python project, confirm the linked Git repository and production branch. Open **Settings → Build and Deployment → Root Directory**, disable **Skip deployment**, and save. In **Ignored Build Step**, remove any custom rule that skips commits and select **Automatic**.
2. Commit the new `backend-rust/` directory and push `main` so GitHub contains the Rust project files. Then use **Add New → Project → Import** and select the same GitHub repository. Create a second Vercel project, for example `nightsky-rust`, with `backend-rust` as its Root Directory. Leave the Install, Build, and Output Directory overrides off. The Rust builder itself runs `build.sh` before compiling.
3. In the Rust project's **Settings → Build and Deployment → Root Directory**, enable **Include source files outside of the Root Directory** and disable **Skip deployment**. Confirm `main` is the production branch and **Ignored Build Step** is **Automatic**. If the import started a build before the sibling-source setting was enabled, redeploy that commit after saving.
4. Keep the Vercel system environment variables enabled for Rust. The Vercel proxy sets `PORT` automatically. No application secret is required for the Rust project. You may set `NIGHTSKY_PUBLIC_URL` to its HTTPS origin, without `/api`, if you want curated links to use one fixed domain. Leave it unset to use each deployment's request host.
5. Check the **Deployments** tab on both projects after the next push to `main`. Both should show a production deployment tied to the same Git commit. Other branches create preview deployments according to the projects' Git settings. [Vercel monorepos](https://vercel.com/docs/monorepos) · [Vercel Git deployments](https://vercel.com/docs/git)

Each project uses Vercel's normal GitHub integration. A GitHub Actions workflow or deploy hook is unnecessary for this setup. If one project skips the push, check **Skip deployment**, **Ignored Build Step**, the production branch, and GitHub App access for that project.

From the repository root, the initial push can be made with the following commands.

```text
git add backend-rust
git commit -m "Add Rust backend and Vercel deployment"
git push origin main
```

## Verify the Rust deployment

Run these from the repository root in PowerShell, with your actual Rust domain.

```powershell
$rustOrigin = 'https://nightsky-rust.vercel.app'
curl.exe -f "$rustOrigin/"
curl.exe -f "$rustOrigin/api/providers"
curl.exe -f "$rustOrigin/api/curated/index/"
curl.exe -f "$rustOrigin/credits/"
curl.exe -f -F 'image=@backend-rust/local/alt40.tiff' "$rustOrigin/api/solve"
```

Run `python backend-rust/tools/fetch_solver_data.py --examples` first for the last command. Expect `source: "plate_solve"` and coordinates near RA 230.67°, Dec +11.04°. Visit `/api/curated/NGC1976/` and follow an image URL to verify HTTPS media delivery. Use the Rust domain in the Flutter app’s server setting after these checks pass.

Vercel's Rust builder routes requests to the standalone Axum binary and exposes its assigned port. At build time `build.sh` copies only the required shared assets and fetches the pinned ESA database with SHA-256 verification. The Rust binary embeds that archive and extracts it once into a temporary directory. This avoids runtime asset downloads and keeps the full 16K/32K panorama packs out of the function. Flutter continues to fetch optional packs from GitHub Releases. Vercel instances have independent caches and may suspend background MAST lookups after a response, so landmark availability badges can take longer to populate. Direct detail requests resolve their imagery during the request. [Standalone Axum builder fixture](https://github.com/vercel/vercel/tree/main/packages/rust/test/fixtures/02-standalone-axum) · [Vercel Function limits](https://vercel.com/docs/functions/limitations)

Local validation exercised Vercel CLI routing for health, providers, curated data, credits, and an ESA plate solve. The packaged binary also passed with deliberately invalid external asset and database paths, and generated HTTPS curated image URLs in Vercel mode. Check the hosted build and Git project settings in your Vercel dashboard after linking.
