"""Smoke-test the packaged Rust backend and verify it drains on Linux SIGTERM."""

import json
import socket
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.error import URLError
from urllib.request import Request, urlopen

BACKEND = Path(__file__).resolve().parents[1]


def docker(*args):
    return subprocess.check_output(["docker", *args], text=True, timeout=20).strip()


def smoke(image):
    ready, release = threading.Event(), threading.Event()
    bundle = BACKEND.parent / "backend/curated_bundle/images"
    jpeg = next(bundle.glob("*_t.jpg")).read_bytes()

    class Upstream(BaseHTTPRequestHandler):
        def do_GET(self):
            ready.set()
            if not release.wait(15):
                self.send_error(504)
                return
            self.send_response(200)
            self.send_header("Content-Type", "image/jpeg")
            self.end_headers()
            self.wfile.write(jpeg)

    with ThreadingHTTPServer(("127.0.0.1", 0), Upstream) as upstream, socket.socket() as reserve:
        reserve.bind(("127.0.0.1", 0))
        host, port = reserve.getsockname()
        origin = f"http://{host}:{port}"
        upstream_url = f"http://127.0.0.1:{upstream.server_port}/"
        database = BACKEND / "local/default_database.npz"
        reserve.close()
        container = docker(
            "run", "-d", "--network=host",
            "-e", f"NIGHTSKY_BIND={host}:{port}",
            "-e", f"NIGHTSKY_CDS_URL={upstream_url}",
            "-v", f"{database}:/data/default_database.npz:ro", image,
        )
        thread = threading.Thread(target=upstream.serve_forever, daemon=True)
        thread.start()

        def fetch(path, data=None, content_type="application/json"):
            request = Request(origin + path, data=data, headers={"Content-Type": content_type})
            with urlopen(request, timeout=10) as response:
                return response.read()

        try:
            for _ in range(100):
                try:
                    assert json.loads(fetch("/"))["status"] == "ok"
                    break
                except URLError:
                    time.sleep(0.1)
            else:
                raise AssertionError("Container never became ready")

            assert json.loads(fetch("/api/providers"))["providers"]
            assert json.loads(fetch("/api/curated/index/"))["bodies"]
            photo = (BACKEND / "local/alt40.tiff").read_bytes()
            upload = (
                b'--night-sky\r\nContent-Disposition: form-data; name="image"; filename="alt40.tiff"\r\n'
                b'Content-Type: image/tiff\r\n\r\n' + photo + b'\r\n--night-sky--\r\n'
            )
            solution = json.loads(fetch("/api/solve", upload, "multipart/form-data; boundary=night-sky"))
            assert solution["source"] == "plate_solve", solution
            assert abs(solution["ra"] - 230.67) < 0.02 and abs(solution["dec"] - 11.04) < 0.02

            with ThreadPoolExecutor(max_workers=1) as executor:
                params = b'{"ra":83.82,"dec":-5.39,"fov":1,"width":64,"height":64}'
                pending = executor.submit(fetch, "/api/sky-image", params)
                try:
                    assert ready.wait(5), "Container never reached the controlled upstream"
                    docker("kill", "--signal=TERM", container)
                    for _ in range(100):
                        try:
                            with socket.create_connection((host, port), timeout=0.5):
                                pass
                        except ConnectionRefusedError:
                            break
                        time.sleep(0.05)
                    else:
                        raise AssertionError("Container still accepts connections after SIGTERM")
                finally:
                    release.set()
                assert pending.result().startswith(b"\xff\xd8"), "In-flight cutout did not finish"
            assert docker("wait", container) == "0", "Container did not exit cleanly"
        except Exception:
            print(docker("logs", container), file=sys.stderr)
            raise
        finally:
            docker("rm", "-f", container)
            upstream.shutdown()
            thread.join()


if __name__ == "__main__":
    smoke(sys.argv[1])
