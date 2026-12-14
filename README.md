# NightSky

Point your phone at the night sky, take a photo, and NightSky replaces it with a professional
survey image of the same patch of sky — or switch to **Sky View** to explore a live 3D virtual
night sky driven by the phone's orientation sensors, with no camera or internet connection needed.
Notable objects show up as tappable markers; tapping one opens rich facts, Curated Cosmic
Highlights, or a close-up from Hubble, JWST or any survey.

- `backend-rust/`: production astronomy API (plate solving, survey images, landmarks, Hubble/JWST mosaics)
- `backend/`: Django fallback and catalog management
- `app/`: Flutter Android app (Camera plate-solving mode + offline 3D Sky View mode)
- `inbox/`: [owner dashboard and report API](inbox/README.md) on a separate Vercel project
- `local_tools/curator/`: local-only tool for managing curated highlights (never deployed)

## Modes

### Camera mode (photo -> survey replacement)
1. The app sends the photo plus GPS, time, phone orientation and camera field of view.
2. `POST /api/solve` converts the orientation to a sky position (astropy, pygeomag), then refines
   it by plate-solving the stars (tetra3). With too few stars it returns the sensor position,
   marked *approximate*.
3. `POST /api/sky-image` returns a survey cutout of that field. If the chosen source is down or
   lacks coverage, another is used and the app says so.
4. `GET /api/landmarks` lists Messier/NGC objects and named stars in view (OpenNGC, IAU names).
   Gold markers have Hubble/JWST data (checked via MAST).
5. `GET /api/landmark-detail` gives the close-up: JWST, then Hubble, then a survey. Hubble/JWST
   mosaics are stitched from ESA ESASky tiles.

### Sky View mode (offline 3D sensor sky map)
- **No camera & fully offline**: Renders NASA's Deep Star Maps 2020 panorama on a 3D GPU
  sky sphere (`app/shaders/sky_sphere.frag`, with automatic `Canvas.drawVertices` fallback),
  aligned to true astronomical north via offline NOAA WMM-2025 geomagnetic declination. Phones
  without a working camera can choose **Use Sky View** from the camera recovery screen.
- **Bundled sky layers**:
  - `assets/sky/nasa_2020_east.webp` + `nasa_2020_west.webp`: NASA SVS #4851's corrected
    Galactic star map at **8192 x 4096 (8K)**, split into two 4096 x 4096 hemispheres.
    Balanced (default) and Max detail render the full 8K map; Power saver decodes at 3200 x 1600.
    The renderer uses sub-texel bilinear filtering. These are catalog-rendered stars, rather
    than Mellinger's photographic panorama; dust and nebulae are not depicted.
  - `assets/sky/stars.bin` (104 KB): 8,874 naked-eye stars down to magnitude 6.5 (sorted
    brightest-first, with Hipparcos IDs and B−V spectral colours).
  - `assets/sky/sky_catalog.json` (66 KB): 574 proper star names, all 88 IAU constellations
    (highlighting whichever constellation is centred in view), and 145 Messier / curated / bright
    deep-sky objects.
  - Real-time offline ephemeris (`app/lib/sky_view/ephemeris.dart`) for the **Sun**, **Moon**
    (topocentric parallax + illuminated phase disc), and **Mercury–Neptune**.
- **Interactive tools**: Time Machine scrubber (±12 h slider, ±1 h / ±1 d steps, 300× timelapse,
  date/time picker), manual coordinate/preset location picker when GPS is unavailable, object
  search with a 3D perimeter directional guide arrow, compass calibration diagnostics, red
  night-vision mode, and direct links to **Curated Cosmic Highlights** and Webb/Hubble close-ups.
- **Optional 16K and 32K maps**: Install under Settings or Sky Layers & Display > Panorama
  resolution. Downloads are verified with SHA-256, resume completed tiles after interruption,
  persist offline, and can be removed independently. Selecting 8K always uses the bundled map.
  Downloads use four simultaneous tile transfers with aggregate progress. Android uses
  WorkManager foreground work with a progress/cancel notification, network/storage constraints
  and bounded automatic retries. Switching apps or recreating the activity keeps the job running;
  reopening reconnects to its progress. Verified completed tiles survive interrupted attempts.
  Explicit Android Force stop stops background work until the app is reopened; other platforms
  currently use the parallel foreground downloader.
  All three resolutions use lossless WebP, verified pixel-for-pixel after converting NASA's
  linear HDR EXRs to display sRGB8. Native dimensions are preserved; the display conversion
  clips HDR highlights and is distinct from lossless compression.
  A bounded LRU cache prefetches neighboring tiles. Complete visible regions fade in together
  instead of appearing as rectangular chunks. Wide views use smaller decoded GPU textures
  within a roughly 256 MiB tile budget; zoomed views restore the native 2048-pixel tile cores.
  Lossless downloaded files remain unchanged. Pinch zoom now reaches a 2-degree field of view
  (previously 20 degrees), with matching camera projection and picking.
  The fragment shader applies the same orientation, horizon shading and night vision at every
  resolution. Backends without custom shader support retain the bundled 8K mesh fallback.
- To prepare optional server packs: `python app/tool/sky_data/prepare_nasa.py --packs`
  (requires OpenEXR, numpy and Pillow; 8K preparation also requires OpenCV).
  Prepare and validate release assets with `python app/tool/sky_data/publish_panorama.py`.
  Publish with `python app/tool/sky_data/publish_panorama.py --publish`, using GitHub credentials
  from `GH_TOKEN`, `GITHUB_TOKEN`, or Git's credential helper. The publisher verifies all tiles,
  uploads a draft release, checks uploaded assets, and publishes once complete. Existing public
  assets are immutable. Use a new tag and update the app URLs for new pack versions.
  Builds include only 8K; optional downloads use public GitHub release URLs without an API token.
- To regenerate the bundled Sky View assets from upstream sources:
  `python app/tool/sky_data/prepare_nasa.py` and `python app/tool/sky_data/prepare_catalogs.py`.

### Image sources
| Key | Source | Coverage |
|---|---|---|
| `dss2_color` (default) | DSS2 colour, CDS hips2fits + ESA mirror | All-sky (field & close-ups) |
| `nasa_starmap_2020` | NASA Deep Star Maps 2020, locally rendered | All-sky (wide fields >= 5 degrees) |

To add a source, subclass `ImageProvider` in `backend/providers/` (see `base.py`), then add one
line to `PROVIDERS` in `providers/registry.py`. The app builds its pickers from `GET /api/providers`.

### Curated Cosmic Highlights
Hand-picked NASA/ESA images with captions, credits and source links, shown in a landmark's detail
view for objects that have them. They are managed with the local curator tool
(`local_tools/curator/README.md`, needs `ENABLE_CURATOR=1`) and shipped as a read-only bundle in
`backend/curated_bundle/`. Publish new ones by exporting, committing and pushing.

## Feedback and bug reports

**Settings → Help & feedback** offers **Send feedback** and **Report a bug** at any time.
After 72 hours from first use of a build with this feature, the next launch or resume
can show a one-time invitation in Settings or on an idle camera preview. Users can
defer it for a week or dismiss it. Sending feedback also stops the invitation.
The reminder stays on the device. Only tapping Send makes a report request.

Messages go to the private [NightSky inbox](https://nightsky-inbox.vercel.app).
The astronomy server setting does not affect reports. For a test build, pass
`--dart-define=REPORTS_URL=https://your-test-host.example/api/reports` to Flutter.

## Local development

Choose the [Rust API](backend-rust/README.md) for production parity. Use Django
for the curator, catalog management commands, or comparison with Rust.

**Django backend** (Python 3.12, matching Vercel)
```powershell
cd backend
py -3.12 -m venv .venv
.venv\Scripts\python -m pip install -r requirements-dev.txt
copy .env.example .env
.venv\Scripts\python manage.py runserver 127.0.0.1:8000
```
All settings are environment variables, documented in `backend/.env.example`. Handy commands:
`manage.py test`, `manage.py fetch_catalogs`, `manage.py cutout 83.82 -5.39 2.0 -o orion.jpg`.
For self-hosting Django on Linux, set `DJANGO_DEBUG=0`, `DJANGO_SECRET_KEY`, and
`DJANGO_ALLOWED_HOSTS`, then run `gunicorn config.wsgi:application -w 2 --threads 4 --timeout 300`.
Set `CACHE_BACKEND=redis` and `CACHE_LOCATION` to use a shared Redis instance.
With trusted reverse proxies, set `THROTTLE_NUM_PROXIES` to the forwarding hop count.
The default is zero on a direct server and one on Vercel.
To update Python dependencies, edit `backend/requirements.in` and regenerate
`requirements.txt` from `backend/` with the command at the top of that file.

**App** (phone over USB, backend on port 8000)
```powershell
adb reverse tcp:8000 tcp:8000
cd app
flutter run --dart-define=SERVER_URL=http://127.0.0.1:8000
```
Use port `8080` in both commands when running Rust with its default bind address.
Tests: `flutter test`. The app defaults to `https://nightsky-backend.vercel.app`; change it in
Settings or at build time with `--dart-define=SERVER_URL=...`.

## Deployment

### Backend on Vercel
The Flutter app defaults to `https://nightsky-backend.vercel.app`. The existing
Vercel project serves the Rust backend from `backend-rust`. Follow the
[backend deployment runbook](backend-rust/VERCEL.md) for checks, production
promotion, and the Django rollback procedure.

### Android APK
Build a signed release (bump `version` in `app/pubspec.yaml` first; the `+N` must increase):
```powershell
cd app
flutter build apk --release --dart-define=SERVER_URL=https://nightsky-backend.vercel.app
```
Output: `app/build/app/outputs/flutter-apk/app-release.apk`. Install with
`adb install -r <apk>`, or copy it to a phone and allow *Install unknown apps*. If a dev build is
installed, uninstall it first (different signing key).

**Release key:** `app/android/nightsky-release.jks` and `app/android/key.properties` are
git-ignored. Never commit them, and back them up: every update must be signed with the same key.
Without them, release builds fail. They never fall back to the debug key.

To change the icon, replace `app/tool/icon/nightsky_icon_source.png` and run
`python app/tool/icon/make_icons.py`.

## API
| Endpoint | Description |
|---|---|
| `POST /api/solve` | multipart `image` + `metadata` JSON → `{ra, dec, rotation, fov, confidence, approximate, source, message}` |
| `GET /api/providers` | Image sources and metadata |
| `POST /api/sky-image` | `{ra, dec, fov, rotation?, provider?, width?, height?}` → JPEG |
| `GET /api/landmarks?ra&dec&fov&rotation&aspect` | Landmarks in the field |
| `GET /api/landmark-detail?id&provider&view` | Close-up; `view` = `auto`/`jwst`/`hst`/`survey` |
| `GET /api/curated/index/`, `/api/curated/<body_id>/`, `/api/curated/image/<file>` | Curated highlights (public, read-only, ETag-cached) |

Errors: `{"error": {"code", "message"}}` with `SOLVE_FAILED` (422), `PROVIDER_UNAVAILABLE` (503),
`NO_COVERAGE` (404), `INVALID_REQUEST` (400), `NOT_FOUND` (404), `CATALOG_UNAVAILABLE` (503).

`/solve` metadata is optional: `latitude`, `longitude`, `altitude`, `timestamp`,
`orientation` (`quaternion` + `reference`), `image_rotation_deg`, `fov_deg`. Orientation uses the
Android rotation-vector convention (device → world ENU; the rear camera looks along −Z).

## Limitations
- tetra3's bundled database covers 10–30° fields, so wide phone photos (~50–70°) often fall back
  to the sensor position. A custom database (`TETRA3_DATABASE`) would fix that.
- Every external call has timeouts and a retry; failing sources are skipped for 2 minutes, and
  results are cached.


## Offline observing tools

### Planetary systems

In Sky View search, choose **Planetary systems**, try a planet such as **TRAPPIST-1 e**, or open **Candidates & reports**. The optional planetary systems layer marks catalogue hosts. Close zoom (6° or less) also reveals them with the stars layer enabled. Selecting a system opens the star detail page. The simulation works offline even when the DSS2 field cannot load.

Hold and drag to rotate, pinch to zoom, and tap a body to inspect it. Double-tap a body to follow it or empty space to reset. Tap empty space for playback and view options. Orbits default to faint gray dots. The view menu also offers fading trails, solid paths, hidden paths, labels and an approximate habitable zone for single stars with luminosity estimates. Tap the status tag for the source and assumptions. Stars without a matching record offer an opt-in **Hypothetical** view. Moons, rings and debris in these views are generated.

Run `python app/tool/sky_data/prepare_systems.py` from the repository root to refresh the bundled snapshot. Review the catalogue changes and run `flutter test test/systems_test.dart` under `app`. The generator uses the NASA Exoplanet Archive [composite table](https://exoplanetarchive.ipac.caltech.edu/docs/API_PS_columns.html) and [TESS planet candidates](https://exoplanetarchive.ipac.caltech.edu/docs/API_TOI_columns.html), the bundled IAU names, and two reviewed Exoplanet.eu reports. Candidates with a known host TIC or matching host name are skipped to avoid double counting. The archive's disputed flag is retained. A host entry describes the planet-bearing component or pair. Multiple hosts can belong to one stellar system.

Both views place catalogue orbits on a linear semi-major axis scale. The fastest planet completes one orbit in 90 seconds at 1×. Every planet uses the same accelerated clock. The Kepler solver uses catalogue eccentricities where available. A common plane, shared periapsis direction, starting phases, surface rotation and circular paths for missing eccentricities are artistic choices. The viewer does not predict current positions or model gravitational interactions.

- **Illustrative** enlarges planets by a shared factor to preserve radius ratios. Stars and stellar companions are schematic. For systems with only periods, relative spacing follows period to the power of two thirds, assuming a shared host.
- **Scientific scale** in View options opens face-on with an AU ruler. Known star and planet radii share the distance scale. Hollow rings locate small bodies and crosses mark unknown radii or a binary centre of mass. Double-tap to follow a planet at high magnification. Companion star motion and potentially projected imaging or microlensing separations are omitted.
- **Provenance** is available from the status tag and individual body details. The generator matches [NASA Science planet types](https://science.nasa.gov/exoplanets/exoplanet-catalog/) by exoplanet ID. These guide procedural artwork. Unknown types use neutral shading. [Archive-modelled radii](https://exoplanetarchive.ipac.caltech.edu/docs/pscp_calc.html) are flagged. Missing periods or axes can be estimated from the other value and host mass using Kepler’s third law, excluding circumbinary estimates and projected separations. Unplaced planets remain in **Choose a body**. No solar mass or one-year period is silently supplied.

The green band uses [0.95–1.67 AU scaled by the square root of stellar luminosity](https://exoplanets.nasa.gov/internal_resources/3193/ExEP_Science_Gap_List_2025.pdf#page=54). It gives no information about the atmosphere or habitability of an individual planet.

### Events and our Solar System

Open the NightSky menu on the camera screen, or the calendar button in Sky View, for **Observing events** and **Solar system**. An event opens the chart at its UTC instant. Lunar events also select the Moon. Event details show the device's local time and approximate Sun and Moon altitudes for the selected or last saved coordinates. The shower times are predicted global maxima and can shift by hours. The app has no observing-site directory.

The bundled calendar covers all four primary lunar phases for 2025–2030 and four major meteor showers for 2026–2027. Updating coverage requires an app update. The lunar times are USNO public-domain astronomical data. The independently assembled meteor records contain factual names and peak estimates from the International Meteor Organization. [Calendar provenance and update procedure](app/assets/observing/README.md)

**Android reminders** are opt-in per event. Open its details to schedule or cancel the one-hour reminder. Android 13 and later asks for notification permission on opt-in. If notifications are disabled, use Android's notification settings to re-enable them. Inexact alarms can arrive late in battery-saving modes. The app skips expired events and restores outstanding requests on launch, device reboot, app update and clock changes. Android can suspend alarms and widget updates after a force-stop until you reopen NightSky.

**Android widgets** are available from the launcher's widget picker. Moon phase and Next observing event use the same bundled calendar as the app. Astronomical darkness uses the coordinates saved by Sky View. Widgets request updates every 30 minutes through Android's widget service, including when NightSky is closed. Android controls actual refresh times. Settings and system time changes also trigger updates. Taps open the associated app screen. The calendar and explorer work offline on other supported Flutter platforms. Reminders and launcher widgets require Android. No additional package or service is required.

The darkness widget estimates when the geometric center of the Sun is below −18° over the next 24 hours, within 2000–2050. Times use the device timezone. It handles continuous darkness, continuous twilight/daylight and uncertain grazing crossings. Moonlight, weather and terrain are outside this estimate. London reference nights agreed within two minutes, including a daylight-saving transition. Uncertainty increases near polar twilight limits. [USNO solar model](https://aa.usno.navy.mil/faq/sun_approx) · [Twilight definition](https://aa.usno.navy.mil/faq/RST_defs)

The solar-system explorer projects heliocentric positions onto the J2000 ecliptic plane for chart dates 1950–2050. The scale rings measure distance in AU, body symbols are enlarged, and Earth's marker represents the Earth–Moon barycenter. Mercury through Neptune use the existing JPL approximate orbital elements. Select a planet and date to locate it in Sky View. [JPL orbital model](https://ssd.jpl.nasa.gov/planets/approx_pos.html)



## Credits & data provenance
- **Sky panorama**: [NASA Deep Star Maps 2020](https://svs.gsfc.nasa.gov/4851/), by Ernie Wright.
  Credit: NASA/Goddard Space Flight Center Scientific Visualization Studio. Gaia DR2:
  ESA/Gaia/DPAC. Public domain under the [SVS usage policy](https://svs.gsfc.nasa.gov/help/),
  subject to [NASA media usage guidelines](https://www.nasa.gov/nasa-brand-center/images-and-media/).
  See `app/assets/sky/SOURCES.md` for processing details. NASA does not endorse NightSky.
- **Stars & 88 IAU constellations** (`app/assets/sky/stars.bin`, `sky_catalog.json`):
  [`ofrohn/d3-celestial`](https://github.com/ofrohn/d3-celestial) (`stars.8.json`,
  `starnames.json`, `constellations.lines.json`, `constellations.json`), Copyright © 2015 Olaf
  Frohn, **BSD-3-Clause License** (astrometry derived from ESA Hipparcos `I/239` & XHIP), merged
  with official proper star names from the **IAU Working Group on Star Names** (`IAU-WGSN.csv` /
  `IAU-CSN.txt`).
- **Deep-sky objects** (`sky_catalog.json` & `/api/landmarks`): **OpenNGC** (`NGC.csv` +
  `addendum.csv`, Mattia Verga), **CC BY-SA 4.0**.
- **Solar System & geomagnetism**: Planetary Keplerian elements from NASA JPL (Standish 1992);
  lunar periodic theory from Meeus (*Astronomical Algorithms*, Ch. 47); offline geomagnetic
  declination from **NOAA/NCEI WMM-2025** (public domain).
- **Online survey cutouts & space-telescope mosaics**: DSS2, 2MASS, AllWISE and Pan-STARRS via CDS
  hips2fits, NASA SkyView and STScI; Hubble and JWST data (NASA/ESA/CSA) via ESA ESASky and MAST.
  Full per-asset details are recorded in `app/assets/sky/SOURCES.md`.

Optional packs are delivered directly from the public GitHub release:
https://github.com/HSAlpha-Code/NightSky/releases/tag/panorama-nasa2020-v1
Both packs are excluded from Vercel source uploads and function bundles. The API server
setting does not affect panorama downloads. Self-hosted Django retains its local file routes
for development, but the app uses GitHub Releases.
