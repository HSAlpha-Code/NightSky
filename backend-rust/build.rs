fn main() {
    println!("cargo:rustc-check-cfg=cfg(nightsky_bundled_assets)");
    println!("cargo:rerun-if-changed=vercel-assets.tar");
    let archive = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("vercel-assets.tar");
    if archive.is_file() {
        println!("cargo:rustc-cfg=nightsky_bundled_assets");
        println!(
            "cargo:rustc-env=NIGHTSKY_ASSET_ARCHIVE={}",
            archive.display()
        );
    }
}
