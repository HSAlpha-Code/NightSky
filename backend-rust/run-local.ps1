param([string]$Bind = '127.0.0.1:8080')

$ErrorActionPreference = 'Stop'
$cargo = (Get-Command cargo.exe -ErrorAction SilentlyContinue).Source
if (-not $cargo) {
    $cargo = Join-Path $env:USERPROFILE '.cargo/bin/cargo.exe'
}
if (-not (Test-Path -LiteralPath $cargo -PathType Leaf)) {
    throw 'Cargo was not found. Install Rust from https://rustup.rs/ and reopen the terminal.'
}

$previousBind = $env:NIGHTSKY_BIND
try {
    $env:NIGHTSKY_BIND = $Bind
    & $cargo run --release --locked --manifest-path (Join-Path $PSScriptRoot 'Cargo.toml')
    if ($LASTEXITCODE -ne 0) {
        throw "Rust backend exited with code $LASTEXITCODE."
    }
} finally {
    $env:NIGHTSKY_BIND = $previousBind
}
