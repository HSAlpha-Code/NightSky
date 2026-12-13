"""Run reproducible local parity checks and serial HTTP benchmarks against Python."""

import argparse
from contextlib import contextmanager
from datetime import datetime
import http.client
from io import BytesIO
import json
import math
import os
from pathlib import Path
import platform
import secrets
import socket
import statistics
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlencode
from uuid import uuid4

import numpy as np
from PIL import Image

RUST = Path(__file__).resolve().parents[1]
REPO = RUST.parent


def port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def request(where, path, body=None, headers=None):
    start = time.perf_counter()
    connection = http.client.HTTPConnection("127.0.0.1", where, timeout=90)
    try:
        connection.request("GET" if body is None else "POST", path, body, headers or {})
        response = connection.getresponse()
        result = response.status, dict((k.lower(), v) for k, v in response.getheaders()), response.read()
    finally:
        connection.close()
    return 1000 * (time.perf_counter() - start), result


@contextmanager
def server(executable, database, python=False, live=False):
    where = port()
    with tempfile.TemporaryDirectory(prefix="nightsky-comparison-") as temporary:
        tmp = Path(temporary)
        pidfile = tmp / "pid"
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", PYTHONUNBUFFERED="1", DJANGO_DEBUG="0",
                   DJANGO_ALLOWED_HOSTS="127.0.0.1", THROTTLE_RATE_ANON="10000/min",
                   THROTTLE_RATE_HEAVY="10000/min", TETRA3_DATABASE=str(database),
                   NIGHTSKY_BIND=f"127.0.0.1:{where}", NIGHTSKY_ASSETS=str(REPO / "backend"),
                   NIGHTSKY_SOLVER_DB=str(database), NIGHTSKY_HEAVY_PER_MINUTE="10000",
                   NIGHTSKY_GENERAL_PER_MINUTE="10000", NIGHTSKY_HTTP_TIMEOUT_SECS="25",
                   HTTP_TIMEOUT_SECONDS="25")
        if not live:
            env.update(MAST_URL="http://127.0.0.1:1/", NIGHTSKY_MAST_URL="http://127.0.0.1:1/")
        if python:
            # The comparison server runs without debug mode. Keep its key local to this run.
            env["DJANGO_SECRET_KEY"] = secrets.token_urlsafe(50)
            # The Windows venv launcher adds another process before Django starts.
            code = ("from pathlib import Path; import os, runpy, sys; "
                    "Path(sys.argv.pop(1)).write_text(str(os.getpid())); "
                    "sys.argv[0]='manage.py'; runpy.run_path('manage.py',run_name='__main__')")
            args = [executable, "-c", code, str(pidfile), "runserver", f"127.0.0.1:{where}", "--noreload"]
        else:
            args = [executable]
        log_path = tmp / "server.log"
        with log_path.open("wb") as log:
            start = time.perf_counter()
            proc = subprocess.Popen(args, cwd=REPO / "backend" if python else RUST, env=env,
                                    stdout=log, stderr=subprocess.STDOUT)
            try:
                while time.perf_counter() - start < 60 and proc.poll() is None:
                    try:
                        if request(where, "/")[1][0] == 200:
                            break
                    except OSError:
                        time.sleep(0.015)
                else:
                    raise RuntimeError(log_path.read_text(errors="replace"))
                startup = (time.perf_counter() - start) * 1000
                pid = int(pidfile.read_text()) if python else proc.pid
                yield where, startup, pid
            finally:
                if proc.poll() is None:
                    if os.name == "nt" and python:
                        subprocess.run(["taskkill", "/PID", str(proc.pid), "/T", "/F"],
                                       capture_output=True, check=False)
                    else:
                        proc.terminate()
                    proc.wait(timeout=10)


def rss_mib(pid):
    if platform.system() == "Linux":
        status = Path(f"/proc/{pid}/status").read_text()
        return int(next(line.split()[1] for line in status.splitlines() if line.startswith("VmRSS:"))) / 1024
    if os.name != "nt":
        return None
    import ctypes as c
    from ctypes import wintypes as w

    class Counters(c.Structure):
        _fields_ = [("cb", w.DWORD), ("faults", w.DWORD)] + [
            (name, c.c_size_t) for name in ("peak", "rss", "quota_peak_paged", "quota_paged",
                                           "quota_peak_nonpaged", "quota_nonpaged", "pagefile", "peak_pagefile")]

    kernel = c.WinDLL("kernel32")
    kernel.OpenProcess.argtypes = [w.DWORD, w.BOOL, w.DWORD]
    kernel.OpenProcess.restype = w.HANDLE
    kernel.CloseHandle.argtypes = [w.HANDLE]
    info = c.WinDLL("psapi").GetProcessMemoryInfo
    info.argtypes = [w.HANDLE, c.POINTER(Counters), w.DWORD]
    counters = Counters()
    counters.cb = c.sizeof(counters)
    handle = kernel.OpenProcess(0x1000, False, pid)
    try:
        if handle and info(handle, c.byref(counters), counters.cb):
            return counters.rss / 1024**2
    finally:
        if handle:
            kernel.CloseHandle(handle)
    return None


def multipart(data, metadata, filename):
    boundary = uuid4().hex
    body = (f"--{boundary}\r\nContent-Disposition: form-data; name=\"image\"; filename=\"{filename}\""
            f"\r\nContent-Type: application/octet-stream\r\n\r\n").encode() + data
    body += (f"\r\n--{boundary}\r\nContent-Disposition: form-data; name=\"metadata\"\r\n\r\n"
             f"{json.dumps(metadata)}\r\n--{boundary}--\r\n").encode()
    return body, {"Content-Type": f"multipart/form-data; boundary={boundary}"}


def field_query(**values):
    return "/api/landmarks?" + urlencode(values)


def image_request(**fields):
    return json.dumps(fields).encode(), {"Content-Type": "application/json"}


def circle_difference(a, b):
    return abs((a - b + 180) % 360 - 180)


def sky_separation(a, b):
    ra1, dec1, ra2, dec2 = map(math.radians, (a["ra"], a["dec"], b["ra"], b["dec"]))
    chord = math.sin((dec1 - dec2) / 2)**2 + math.cos(dec1)*math.cos(dec2)*math.sin((ra1-ra2) / 2)**2
    return math.degrees(2 * math.asin(math.sqrt(min(1, chord))))


def decoded(result, expected=200):
    status, _, body = result
    assert status == expected, (status, body[:500])
    return json.loads(body)


def image_delta(a, b):
    assert a[0] == b[0] == 200, (a[0], b[0])
    assert a[1]["x-provider"] == b[1]["x-provider"]
    x, y = (np.asarray(Image.open(BytesIO(r[2])).convert("RGB"), dtype=np.int16) for r in (a, b))
    assert x.shape == y.shape
    return float(np.abs(x - y).mean())


def solve_delta(rust, python, expected, tolerances):
    a, b = decoded(rust), decoded(python)
    assert a["source"] == b["source"] == expected, (a,b)
    assert set(a) == set(b)
    delta = [sky_separation(a, b), circle_difference(a["rotation"], b["rotation"]), abs(a["fov"] - b["fov"])]
    assert all(d <= t for d, t in zip(delta, tolerances)), (a,b,delta)
    return {"separation_deg": delta[0], "rotation_deg": delta[1], "fov_deg": delta[2],
            "rust_pointing": {k: a[k] for k in ("ra", "dec", "rotation", "fov")}, "python_pointing": {k: b[k] for k in ("ra", "dec", "rotation", "fov")}}


def parity(rust, python, examples):
    sources = lambda path, *args: [request(p, path, *args)[1] for p in (rust, python)]
    for path in ("/", "/api/providers", "/api/curated/index/"):
        a,b = sources(path)
        assert decoded(a) == decoded(b), (path, decoded(a), decoded(b))
    for path in ("/privacy/", "/terms/", "/credits/", "/legal/sky_catalog.json",
                 "/api/panorama/nasa2020-v1/16k/manifest.json"):
        a,b = sources(path)
        assert a[0] == b[0] == 200 and a[2] == b[2], path
    a,b = sources(field_query(ra=83.822,dec=-5.391,fov=12,rotation=36,aspect=1.5))
    def markers(result):
        body = decoded(result)
        return body["total_in_field"], [{k: v for k,v in row.items() if k != "has_hires"} for row in body["landmarks"]]
    ta, ma = markers(a)
    tb, mb = markers(b)
    assert ta == tb and [m["id"] for m in ma] == [m["id"] for m in mb], (ma,mb)
    for x,y in zip(ma,mb):
        assert abs(x["x"]-y["x"]) <= 1e-4 and abs(x["y"]-y["y"]) <= 1e-4, (x,y)
        assert x["type"] == y["type"] and x["name"] == y["name"], (x,y)

    buff = BytesIO()
    Image.new("L", (400,300)).save(buff,format="PNG")
    blank = buff.getvalue()
    meta = {"latitude":51.4769,"longitude":0,"altitude":10,"timestamp":"1987-04-10T00:00:00Z","fov_deg":65,
            "orientation":{"rotation_matrix":[-1,0,0,0,1,0,0,0,-1],"reference":"true_north"}}
    result = {"orion_candidates":ta,"orion_markers":len(ma)}
    result["greenwich_sensor"] = solve_delta(*sources("/api/solve",*multipart(blank,meta,"blank.png")),
                                             "sensors", (0.01,0.01,0.))
    magnetic = dict(meta, latitude=47.61,longitude=-122.33,timestamp="2026-10-29T04:00:00Z",
                    image_rotation_deg=90,
                    orientation={"quaternion":{"x":math.sqrt(0.75),"y":0,"z":0,"w":0.5},"reference":"magnetic_north"})
    result["seattle_sensor"] = solve_delta(*sources("/api/solve",*multipart(blank,magnetic,"blank.png")),
                                           "sensors",(0.02,0.02,0.))
    for example in examples:
        contents=example.read_bytes()
        result[example.name] = solve_delta(*sources("/api/solve",*multipart(contents,{"fov_deg":11},example.name)),
                                           "plate_solve",(0.1,0.2,0.2))
        if example.stem == "alt40":
            assert sky_separation(result[example.name]["rust_pointing"], {"ra":230.668,"dec":11.035}) < 0.5
    if examples:
        buf=BytesIO()
        with Image.open(examples[0]) as img:
            img.transpose(Image.Transpose.ROTATE_90).save(buf,format="TIFF")
        key=examples[0].name
        result["rotated_plate"] = solve_delta(*sources("/api/solve",*multipart(buf.getvalue(),{"fov_deg":8.5},"rotated.tiff")),
                                               "plate_solve",(0.1,0.2,0.2))
        assert circle_difference(result["rotated_plate"]["rust_pointing"]["rotation"],
                                 result[key]["rust_pointing"]["rotation"]-90) < 1
    a,b = sources("/api/sky-image",*image_request(ra=120,dec=-25,fov=55,rotation=37,
                                                  provider="nasa_starmap_2020",width=320,height=240))
    pixel_delta = image_delta(a,b)
    assert pixel_delta <= 0.15, pixel_delta
    result["nasa_mean_abs_channel_delta"] = pixel_delta
    return result


def bench(where, startup, pid, count, example, live):
    result = {"startup_ms": startup, "ready_rss_mib": rss_mib(pid)}
    scenarios = {
        "providers": lambda i: ("/api/providers",),
        "landmarks": lambda i: (field_query(ra=83.822,dec=-5.391,fov=12,rotation=36,aspect=1.5),),
        "nasa_uncached_640x480": lambda i: ("/api/sky-image", *image_request(
            ra=120+i*0.01,dec=-25,fov=55,rotation=37,provider="nasa_starmap_2020",width=640,height=480)),
        "nasa_cached_640x480": lambda i: ("/api/sky-image", *image_request(
            ra=180,dec=-25,fov=55,rotation=37,provider="nasa_starmap_2020",width=640,height=480)),
    }
    if example:
        upload = multipart(example.read_bytes(), {"fov_deg":11}, example.name)
        scenarios["plate_solve"] = lambda i: ("/api/solve",*upload)
    if live:
        scenarios["dss_live_uncached"] = lambda i: ("/api/sky-image",*image_request(
            ra=220+i*0.01,dec=-25,fov=3,provider="dss2_color",width=320,height=240))
    for name, make in scenarios.items():
        samples = []
        errors = []
        for i in range(count + 1):
            elapsed, (status, headers, body) = request(where,*make(i))
            if status == 200 and (name != "plate_solve" or json.loads(body)["source"] == "plate_solve"):
                if i:
                    samples.append(elapsed)
            else:
                errors.append({"status":status,"elapsed_ms":elapsed,"body":body[:200].decode(errors="replace")})
                if live and name == "dss_live_uncached":
                    break
        result[name] = {
            "n":len(samples), "median_ms":statistics.median(samples) if samples else None,
            "p95_ms":sorted(samples)[math.ceil(0.95*len(samples))-1] if samples else None, "errors":errors
        }
    result["warm_rss_mib"]=rss_mib(pid)
    return result


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rust", type=Path, default=RUST / "target/release" / ("nightsky-backend.exe" if os.name=="nt" else "nightsky-backend"))
    parser.add_argument("--database", type=Path, default=RUST / "local/default_database.npz")
    parser.add_argument("--samples", type=int, default=15)
    parser.add_argument("--without-photos", action="store_true")
    parser.add_argument("--live", action="store_true", help="Include public DSS2 latency and MAST background calls")
    args=parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    examples=[] if args.without_photos else [RUST / f"local/alt{a}.tiff" for a in (40,60)]
    assert all(f.is_file() for f in [args.rust, args.database, *examples]), "Build Rust and fetch its pinned solver data first"
    with server(args.rust.resolve(),args.database.resolve(),live=args.live) as r:
        rust=bench(*r,args.samples,examples[0] if examples else None,args.live)
    with server(sys.executable,args.database.resolve(),python=True,live=args.live) as p:
        python=bench(*p,args.samples,examples[0] if examples else None,args.live)
        with server(args.rust.resolve(),args.database.resolve(),live=args.live) as r:
            checks=parity(r[0],p[0],examples)
    print(json.dumps({"measured_at":datetime.now().astimezone().isoformat(), "platform":platform.platform(),
                      "cpu_threads":os.cpu_count(),"python":sys.version.split()[0],
                      "rust_exe_bytes":args.rust.stat().st_size,
                      "rust":rust,"django":python,"parity":checks}, indent=2))


if __name__=="__main__":
    main()
