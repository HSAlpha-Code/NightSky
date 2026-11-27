#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")"

shared=../backend
if [[ ! -d "$shared/data/catalogs" ]]; then
    echo "Enable Include source files outside of the Root Directory for the Rust Vercel project." >&2
    exit 1
fi

stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
mkdir -p "$stage/data" "$stage/panorama_packs"
cp -R "$shared/data/catalogs" "$stage/data/"
cp -R "$shared/panorama_packs/8k" "$stage/panorama_packs/"
cp -R "$shared/legal" "$shared/curated_bundle" "$stage/"

database=default_database.npz
checksum=4fad84d8d7d922e240abbb557dd6329ed94468c76657eebd4a3d9d042ab0f412
url=https://raw.githubusercontent.com/esa/tetra3/f9fa2eb9a32a5efc529e2d86f0b59f35b1e9028d/tetra3/data/default_database.npz
if [[ -f "local/$database" ]]; then
    cp "local/$database" "$stage/$database"
else
    curl --fail --silent --show-error --location --retry 3 --max-time 180 "$url" -o "$stage/$database"
fi
(cd "$stage"; printf '%s  %s\n' "$checksum" "$database" | sha256sum --check)
tar -cf vercel-assets.tar -C "$stage" .
