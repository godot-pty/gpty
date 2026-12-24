//! Link the GDExtension with a loader path relative to its own file.
//!
//! Release bundles ship the pinned FFmpeg libraries beside the extension
//! (`scripts/media-deps` builds them), so the library must find its own
//! directory before the system's FFmpeg — whose soname changes with every
//! distro release. The system libraries remain the fallback for a dev build
//! that has no bundle beside it.

fn main() {
    // Build scripts compile for the *host*, so `#[cfg(target_os)]` here would
    // pick the build machine, not the cargo target: cross-compiling would
    // stamp the wrong rpath into the target's binary. Cargo hands the target's
    // configuration to build scripts as `CARGO_CFG_*` variables instead.
    match std::env::var("CARGO_CFG_TARGET_OS")
        .unwrap_or_default()
        .as_str()
    {
        "linux" => println!("cargo:rustc-link-arg=-Wl,-rpath,$ORIGIN"),
        "macos" => println!("cargo:rustc-link-arg=-Wl,-rpath,@loader_path"),
        _ => {}
    }
}
