// Generate the periodic Hann window and FFT rotations once, outside the audio loop.
use std::{env, f64::consts::TAU, fs::File, io::Write, path::PathBuf};

fn main() {
    #[cfg(feature = "standalone")]
    build_native();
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
    link_platform();
}

fn link_platform() {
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

#[cfg(feature = "standalone")]
fn build_native() {
    let ray = PathBuf::from("target/native-deps/raylib-30fa673/src");
    let lua = PathBuf::from("target/native-deps/lua-5.4.9/src");
    assert!(
        ray.join("raylib.h").exists() && lua.join("lua.h").exists(),
        "Run dev/native-deps.sh before building zigscene-rs"
    );
    // Zig tests, editor code and example scenes do not affect the C libraries.
    // Watch the sources we compile plus their headers and vendored dependencies.
    const AUDIO: [&str; 2] = ["src/audio/capture.c", "src/audio/preview_decoder.c"];
    const SCENE: &str = "src/scripting/lua_scene.c";
    for path in [ray.as_path(), lua.as_path()] {
        println!("cargo:rerun-if-changed={}", path.display());
    }
    for path in
        AUDIO
            .into_iter()
            .chain([SCENE, "src/scripting/lua_scene.h", "deps/tinyfiledialogs"])
    {
        println!("cargo:rerun-if-changed={path}");
    }
    let mut c = cc::Build::new();
    c.warnings(false)
        .opt_level(2)
        .include(&ray)
        .include(ray.join("external/glfw/include"))
        .include(&lua)
        .define("PLATFORM_DESKTOP_GLFW", None)
        .define("GRAPHICS_API_OPENGL_33", None)
        .define("AUDIO_DEVICE_SAMPLE_RATE", "44100")
        .define("RL_DEFAULT_BATCH_BUFFERS", "12")
        .define("SUPPORT_FILEFORMAT_FLAC", "1");
    let target = env::var("CARGO_CFG_TARGET_OS").unwrap();
    if target == "linux" {
        c.define("_GLFW_X11", None).define("_GNU_SOURCE", None);
    }
    for f in [
        "rcore",
        "raudio",
        "rshapes",
        "rtext",
        "rtextures",
        "rmodels",
    ] {
        c.file(ray.join(format!("{f}.c")));
    }
    if target == "macos" {
        cc::Build::new()
            .include(&ray)
            .include(ray.join("external/glfw/include"))
            .flag("-xobjective-c")
            .file(ray.join("rglfw.c"))
            .compile("glfw");
    } else {
        c.file(ray.join("rglfw.c"));
    }
    for f in "lapi lcode lctype ldebug ldo ldump lfunc lgc llex lmem lobject lopcodes lparser lstate lstring ltable ltm lundump lvm lzio lauxlib lbaselib lmathlib lstrlib ltablib lutf8lib".split_whitespace(){
        c.file(lua.join(format!("{f}.c")));
    }
    cc::Build::new()
        .warnings(false)
        .opt_level(2)
        .include(ray.join("external"))
        .files(AUDIO)
        .compile("audio_io");
    c.files([SCENE, "deps/tinyfiledialogs/tinyfiledialogs.c"])
        .compile("zigscene_platform");
    link_platform();
}
