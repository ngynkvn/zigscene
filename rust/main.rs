use std::{env, ffi::c_void, path::PathBuf, process::ExitCode};
use zigscene::{cli, driver};

unsafe extern "C" {
    fn zs_open(opts: &cli::Launch, config: *const u8, len: usize) -> *mut c_void;
    fn zs_host() -> *const driver::Host;
    fn zs_close(app: *mut c_void);
}

fn config_path() -> Option<PathBuf> {
    let nonempty = |name| {
        env::var_os(name)
            .filter(|s| !s.is_empty())
            .map(PathBuf::from)
    };
    let base = if cfg!(windows) {
        nonempty("APPDATA")?
    } else if cfg!(target_os = "macos") {
        nonempty("HOME")?.join("Library/Application Support")
    } else {
        nonempty("XDG_CONFIG_HOME")
            .filter(|p| p.is_absolute())
            .or_else(|| Some(nonempty("HOME")?.join(".config")))?
    };
    Some(base.join("zigscene").join("settings.conf"))
}

fn main() -> ExitCode {
    let args: Vec<_> = env::args_os().skip(1).collect();
    let opts = match cli::parse(args.iter().map(|s| s.as_encoded_bytes())) {
        Ok(opts) => cli::Launch::from(opts),
        Err(err) => {
            eprintln!("Invalid command line: {err:?}");
            return ExitCode::FAILURE;
        }
    };
    let config = config_path().unwrap_or_default();
    let path = config.as_os_str().as_encoded_bytes();
    // SAFETY: args and path stay alive until the host releases all state.
    // Application construction, rendering and teardown share the main thread.
    unsafe {
        let app = zs_open(&opts, path.as_ptr(), path.len());
        if app.is_null() {
            return ExitCode::FAILURE;
        }
        driver::zs_run(app, &*zs_host());
        zs_close(app);
    }
    ExitCode::SUCCESS
}

/// Exercise the same host interface as the Cargo executable under Xvfb.
/// Keep settings and preset writes isolated from the developer's own profile.
#[cfg(all(test, target_os = "linux"))]
#[test]
#[ignore = "requires an X11 display and OpenGL"]
fn desktop_lifecycle() {
    use std::{fs, process};
    let dir = env::temp_dir().join(format!("zigscene-smoke-{}", process::id()));
    fs::create_dir(&dir).unwrap();
    let settings = dir.join("settings.conf");
    let path = settings.as_os_str().as_encoded_bytes();
    fs::write(&settings, b"audio.volume=0.25\n").unwrap();
    let args = [b"--scene=src/scripting/examples/orbit.lua".as_slice()];
    let opts = cli::Launch::from(cli::parse(args).unwrap());
    // SAFETY: args, opts and path remain valid throughout the session.
    unsafe {
        let app = zs_open(&opts, path.as_ptr(), path.len());
        assert!(!app.is_null());
        for _ in 0..6 {
            driver::zs_frame(app, &*zs_host());
        }
        zs_close(app);
    }
    let saved = fs::read_to_string(&settings).unwrap();
    fs::remove_dir_all(dir).unwrap();
    assert!(saved.lines().any(|s| s == "audio.volume=0.25"));
    assert!(saved.contains("interface.panel_width="));
}
