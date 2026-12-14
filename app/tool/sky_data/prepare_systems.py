"""Rebuild the offline system index with Python 3.10+. No runtime network queries."""
import argparse
import csv
import datetime
import json
import math
from pathlib import Path
import re
import struct
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import defaultdict

ROOT = Path(__file__).resolve().parents[3]
SKY = ROOT / "app/assets/sky"
IAU = ROOT / "backend/data/catalogs"
QUERIES = {
    "nasa": "select hip_name,hostname,pl_name,ra,dec,sy_vmag,sy_dist,sy_snum,cb_flag,"
            "pl_controv_flag,hd_name,pl_orbper,pl_orbsmax,pl_rade,pl_orbeccen,st_teff,"
            "st_lum,st_mass,tic_id,gaia_dr3_id,pl_radelim,pl_orbperlim,pl_orbsmaxlim,"
            "pl_orbeccenlim,st_rad,st_radlim,st_masslim,st_lumlim,discoverymethod,"
            "pl_rade_reflink from pscomppars",
    "toi": "select toi,tid,ra,dec,pl_orbper,pl_rade,st_teff,tfopwg_disp,st_rad,st_radlim,"
           "pl_radelim,pl_orbperlim from toi where tfopwg_disp='PC' and pl_orbper>0",
}


def planet_types(directory):
    """NASA Science supplies broad classes separately from archive parameters."""
    if directory:
        return json.loads((directory / "types.json").read_bytes())
    types = {}
    page, pages = 1, 1
    while page <= pages:
        url = ("https://science.nasa.gov/wp-json/wp/v2/exoplanet?per_page=100"
               f"&_fields=acf.exo_id,acf.planet_type&orderby=id&order=asc&page={page}")
        for attempt in range(4):
            try:
                with urllib.request.urlopen(url, timeout=60) as response:
                    pages = int(response.headers["X-WP-TotalPages"])
                    rows = json.load(response)
                break
            except (urllib.error.URLError, TimeoutError):
                if attempt == 3:
                    raise
                time.sleep(2 ** attempt)
        for row in rows:
            name = row["acf"]["exo_id"].replace("_", " ")
            types[name] = row["acf"]["planet_type"]
        page += 1
    return types


def value(row, field):
    # Upper and lower bounds are not point estimates.
    return None if row[field + "lim"] else row[field]

# Reviewed visual matches with missing HIP identifiers. Never associate a
# companion with a bright primary solely because the two are close on the sky.
HIP = {
    "GJ 2030": 15776, "HD 174205": 91811, "HD 156098": 84551, "HD 99283": 55797,
    "HD 29399": 21253, "HD 184010": 96016, "gam Psc": 114971, "HD 150010": 80920,
    "HD 10975": 8423, "HD 161178": 86219, "mu2 Sco": 82545, "HD 219139": 114641,
    "b Cen A": 71865, "HD 79181": 45158, "HD 167768": 89587, "HD 360": 671,
    "HD 203387": 105515, "ups Leo": 56647, "HD 12235": 9353,
}
ALIASES = {"KOI-351": "Kepler-90", "Proxima Cen": "Proxima Centauri",
           "b Cen A": "b Centauri", "55 Cnc": "55 Cancri", "HD 160691": "Mu Arae",
           "tau Cet": "Tau Ceti", "eps Eri": "Epsilon Eridani", "gam1 Leo": "Gamma Leonis"}


def get_rows(table, directory):
    if directory:
        return json.loads((directory / f"{table}.json").read_bytes())
    params = urllib.parse.urlencode(dict(query=QUERIES[table], format="json"))
    with urllib.request.urlopen("https://exoplanetarchive.ipac.caltech.edu/TAP/sync?" + params,
                                timeout=120) as response:
        return json.load(response)


def key(s):
    return re.sub(r"[\s-]", "", s).casefold()


def names():
    # Use exactly the same identifiers as the camera's landmark API.
    by_designation = {}
    by_id = {}
    with (IAU / "IAU-WGSN.csv").open(encoding="utf-8-sig") as f:
        for r in csv.DictReader(f):
            name = r["name"].strip()
            hip = r["hip"].strip()
            ident = "HIP" + hip if hip.isdigit() else "STAR-" + re.sub(r"\W+", "-", name)
            by_id[ident] = name
            if r["designation"] not in ("", "-", "_"):
                designation = r["designation"].removesuffix(" Parent Star")
                by_designation[key(designation)] = (ident, float(r["ra"]), float(r["dec"]))
    return by_id, by_designation


def build(nasa, toi, types):
    bright = {h: (ra * 360 / 65535, dec * 90 / 32767, mag / 1000)
              for h, ra, dec, mag in struct.iter_unpack("<IHhh2x", (SKY / "stars.bin").read_bytes()[8:])}
    by_id, by_designation = names()
    systems = {}
    tics = set()
    groups = defaultdict(list)
    for r in nasa:
        groups[r["hostname"]].append(r)
    for host, planets in sorted(groups.items()):
        planets.sort(key=lambda p: (p["pl_orbper"] or math.inf, p["pl_name"]))
        star = planets[0]
        ra, dec = star["ra"], star["dec"]
        hip = star["hip_name"]
        if host in HIP:
            hip = f"HIP {HIP[host]}"
            x, y, _ = bright[HIP[host]]
            if math.hypot((x-ra)*math.cos(math.radians(dec)), y-dec) * 3600 > 20:
                raise ValueError(f"Recheck {host}")
        ident = "EXO-" + host
        if hip and (re.fullmatch(r"HIP \d+", hip) or host in ("gam1 Leo", "HD 115404 A", "HIP 79098 AB")):
            ident = "HIP" + hip.split()[1]
        elif not hip and key(host) in by_designation:
            alias, x, y = by_designation[key(host)]
            if math.hypot((x-ra)*math.cos(math.radians(dec)), y-dec) * 3600 < 10:
                ident = alias
        if ident in systems:
            raise ValueError(f"Ambiguous host {ident}")
        aliases = [hip, star["hd_name"], star["tic_id"], star["gaia_dr3_id"],
                   by_id.get(ident), ALIASES.get(host)]
        tics.update(r["tic_id"] for r in planets if r["tic_id"])
        data = []
        for p in planets:
            # Exact planet name matches only. Never transfer a sibling's type.
            kind = types.get(p["pl_name"])
            radius_model = "CALCULATED_VALUE" in (p["pl_rade_reflink"] or "")
            # Archive pl_orbsmax can hold sky-projected separations.
            projected = p["discoverymethod"] in ("Imaging", "Microlensing")
            data.append([p["pl_name"], value(p, "pl_orbper"), value(p, "pl_orbsmax"),
                         value(p, "pl_rade"), value(p, "pl_orbeccen"), p["cb_flag"],
                         "disputed" if p["pl_controv_flag"] else "catalogue",
                         kind if kind != "Unknown" else None, radius_model, projected])
        systems[ident] = [host, ra, dec, star["sy_vmag"], star["sy_dist"], star["st_teff"],
                          value(star, "st_lum"), value(star, "st_mass"), star["sy_snum"],
                          sorted(set(filter(None, aliases)) - {host}), data, value(star, "st_rad")]

    # Two reviewed additions. Keep these separate from NASA confirmations.
    # https://exoplanet.eu/catalog/hip_560_b--10784/
    # https://exoplanet.eu/catalog/hip_71639_b--12972/
    for hip, hd, days, axis, ecc in [(560, 203, None, 16.57, None), (71639, 128582, 2044, 3.15, 0.34)]:
        ident = f"HIP{hip}"
        if ident not in systems and f"HD {hd}" not in groups:
            host = f"HIP {hip}"
            systems[ident] = [host, *bright[hip], None, None, None, None, 1, [f"HD {hd}"],
                              [[host+" b", days, axis, None, ecc, 0, "reported"]]]

    # Standalone TESS planet candidates, never duplicate a known host by TIC.
    for r in sorted(toi, key=lambda r: r["toi"]):
        tic = f"TIC {r['tid']}"
        if tic in tics or r["tfopwg_disp"] != "PC" or not r["tid"]:
            continue
        host = "TOI-" + r["toi"].split(".")[0]
        if host in groups:
            continue
        entry = systems.setdefault(tic, [host, r["ra"], r["dec"], None, None, r["st_teff"],
                                         None, None, 1, [tic], [], value(r, "st_rad")])
        entry[10].append(["TOI-"+r["toi"], value(r, "pl_orbper"), None,
                          value(r, "pl_rade"), None, 0, "candidate"])
    for ident, star in systems.items():
        if not (0 <= star[1] <= 360 and -90 <= star[2] <= 90 and star[10]):
            raise ValueError(ident)
    return systems


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--from-dir", type=Path, help="Reuse nasa.json, toi.json and types.json")
    parser.add_argument("--date", default=datetime.date.today().isoformat())
    args = parser.parse_args()
    data = build(*(get_rows(k, args.from_dir) for k in QUERIES), planet_types(args.from_dir))
    classified = sum(1 for h in data.values() for p in h[10] if len(p) > 7 and p[7])
    if len(data) < 4000 or classified < 4000:
        raise ValueError("Incomplete catalogue")
    payload = dict(date=args.date, hosts=data)
    (SKY / "systems.json").write_text(json.dumps(payload, allow_nan=False, separators=(",", ":")),
                                      encoding="utf-8")
    print(len(data), "hosts,", sum(len(h[10]) for h in data.values()), "records,", classified, "classified")
