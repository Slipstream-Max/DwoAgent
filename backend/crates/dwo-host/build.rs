fn main() {
    println!("cargo:rerun-if-env-changed=DWO_BUILD_ID");
    println!(
        "cargo:rustc-env=DWO_BUILD_ID={}",
        std::env::var("DWO_BUILD_ID").unwrap_or_else(|_| "dev".to_owned())
    );
}
