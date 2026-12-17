"""Fetch the pinned ESA tetra3 database and optionally its two example photos."""

import argparse
import hashlib
from pathlib import Path
from tempfile import NamedTemporaryFile
from urllib.request import urlopen

REVISION = "f9fa2eb9a32a5efc529e2d86f0b59f35b1e9028d"
BASE = f"https://raw.githubusercontent.com/esa/tetra3/{REVISION}"
DATABASE = ("tetra3/data/default_database.npz", "default_database.npz",
            "4fad84d8d7d922e240abbb557dd6329ed94468c76657eebd4a3d9d042ab0f412")
EXAMPLES = {
    40: "f5d6c27ac7e8e2114fbeb45196380703e138031819714db7e39f3e101b32b557",
    60: "f288f6e1fb3a1299626956e3d44740c0260348c65dd9296ac8e07bb27524a5e9",
}


def fetch(directory, source, name, digest=None):
    dest = directory / name
    if dest.exists() and digest:
        with dest.open("rb") as current:
            matches = hashlib.file_digest(current, "sha256").hexdigest() == digest
        if matches:
            print(f"Using {dest}")
            return
    partial = None
    try:
        with urlopen(f"{BASE}/{source}", timeout=60) as response:
            with NamedTemporaryFile(dir=directory, delete=False) as output:
                partial = Path(output.name)
                checksum = hashlib.sha256()
                while chunk := response.read(128 * 1024):
                    output.write(chunk)
                    checksum.update(chunk)
        if digest and checksum.hexdigest() != digest:
            raise RuntimeError(f"SHA-256 mismatch for {name}")
        partial.replace(dest)
    finally:
        if partial:
            partial.unlink(missing_ok=True)
    print(f"Saved {dest}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--examples", action="store_true")
    parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parents[1] / "local")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    fetch(args.output, *DATABASE)
    # NamedTemporaryFile uses 0600. The container reads this public file as UID 65532.
    (args.output / DATABASE[1]).chmod(0o644)
    if args.examples:
        for altitude, digest in EXAMPLES.items():
            fetch(args.output, f"examples/data/2019-07-29T204726_Alt{altitude}_Azi-135_Try1.tiff",
                  f"alt{altitude}.tiff", digest)


if __name__ == "__main__":
    main()
