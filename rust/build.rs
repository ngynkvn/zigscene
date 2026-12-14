// Generate the periodic Hann window and FFT rotations once, outside the audio loop.
use std::{env, f64::consts::TAU, fs::File, io::Write, path::PathBuf};

fn main() {
    if env::var_os("CARGO_FEATURE_DESKTOP").is_some() {
        build_host();
    }
    println!("cargo:rerun-if-changed=rust/build.rs");
    let mut file =
        File::create(PathBuf::from(env::var_os("OUT_DIR").unwrap()).join("fft.rs")).unwrap();
    const N: usize = 1024;
    let angle = |i: usize| TAU * i as f64 / N as f64;
    let window = std::array::from_fn::<_, N, _>(|i| (1.0 - angle(i).cos()) as f32);
    let rotations = std::array::from_fn::<_, { N / 2 }, _>(|i| {
        let (sin, cos) = (-angle(i)).sin_cos();
        [cos as f32, sin as f32]
    });
    writeln!(file, "static HANN: [f32; N] = {window:?};").unwrap();
    writeln!(file, "static ROTATIONS: [[f32;2]; N/2] = {rotations:?};").unwrap();
}

fn build_host() {
    use std::process::Command;
    for path in ["build.zig", "build.zig.zon", "src", "deps"] {
        println!("cargo:rerun-if-changed={path}");
    }
    println!("cargo:rerun-if-env-changed=ZIGSCENE_PREFIX");
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    let mut zig = Command::new("zig");
    zig.args(["build", "rust-host", "--prefix"]).arg(&out);
    if env::var("PROFILE").unwrap() == "release" {
        zig.arg("-Doptimize=safe");
    }
    if let Some(prefix) = env::var_os("ZIGSCENE_PREFIX") {
        zig.arg("--search-prefix").arg(prefix);
    }
    let status = zig
        .status()
        .expect("Install Zig 0.17.1 and put zig on PATH");
    assert!(status.success(), "building the Zigscene host failed");
    println!(
        "cargo:rustc-link-search=native={}",
        out.join("lib").display()
    );
    for library in ["zigscene_host", "scene-lua", "raylib", "audio-dialogs"] {
        println!("cargo:rustc-link-lib=static={library}");
    }
    let libs: &[&str] = match env::var("CARGO_CFG_TARGET_OS").unwrap().as_str() {
        "linux" => &[
            "GL", "X11", "Xrandr", "Xi", "Xinerama", "Xcursor", "Xext", "asound", "dl", "pthread",
            "m",
        ],
        "macos" => &[
            "framework=Cocoa",
            "framework=IOKit",
            "framework=CoreVideo",
            "framework=CoreFoundation",
            "framework=OpenGL",
            "framework=CoreAudio",
            "framework=AudioToolbox",
            "framework=CoreGraphics",
        ],
        "windows" => &[
            "winmm", "user32", "gdi32", "opengl32", "comdlg32", "ole32", "shell32", "uuid",
            "advapi32",
        ],
        _ => panic!("Use zig build web to build the browser app"),
    };
    for library in libs {
        println!("cargo:rustc-link-lib={library}");
    }
}
