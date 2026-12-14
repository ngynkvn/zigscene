//! Argument parsing works on borrowed native bytes so a file name is never
//! converted through a lossy UTF-8 string.
#[derive(Debug, Default, PartialEq)]
pub struct Options<'a> {
    pub desktop_pet: bool,
    pub capture: Option<Capture>,
    pub device: Option<i32>,
    pub list: bool,
    pub file: Option<&'a [u8]>,
    pub scene: Option<&'a [u8]>,
}

#[derive(Debug, PartialEq, Copy, Clone)]
#[repr(i32)]
pub enum Capture {
    Input,
    System,
}

#[repr(u8)]
#[derive(Debug, PartialEq, Copy, Clone)]
pub enum Error {
    InvalidAudioDevice = 1,
    TooManyFiles,
    UnknownOption,
    InvalidScenePath,
}

fn device(raw: &[u8]) -> Option<i32> {
    let digits = match raw {
        [b'+' | b'-', tail @ ..] => tail,
        _ => raw,
    };
    if digits.is_empty() || digits.starts_with(b"_") || digits.ends_with(b"_") {
        return None;
    }
    let mut v = 0i32;
    for &ch in digits {
        if ch == b'_' {
            continue;
        }
        if !ch.is_ascii_digit() {
            return None;
        }
        v = v.checked_mul(10)?.checked_add((ch - b'0') as i32)?;
    }
    if raw.starts_with(b"-") && v != 0 {
        None
    } else {
        Some(v)
    }
}

pub fn parse<'a>(args: impl IntoIterator<Item = &'a [u8]>) -> Result<Options<'a>, Error> {
    let mut opts = Options::default();
    for arg in args {
        match arg {
            b"--desktop-pet" => opts.desktop_pet = true,
            b"--system-audio" => opts.capture = Some(Capture::System),
            b"--input-audio" => opts.capture = Some(Capture::Input),
            b"--list-audio-devices" => opts.list = true,
            _ if arg.starts_with(b"--audio-device=") => {
                opts.device = Some(
                    device(&arg[b"--audio-device=".len()..]).ok_or(Error::InvalidAudioDevice)?,
                )
            }
            b"--scene=" => return Err(Error::InvalidScenePath),
            _ if arg.starts_with(b"--scene=") => opts.scene = Some(&arg[b"--scene=".len()..]),
            _ if arg.starts_with(b"--") => return Err(Error::UnknownOption),
            _ if opts.file.is_some() => return Err(Error::TooManyFiles),
            _ => opts.file = Some(arg),
        }
    }
    if opts.desktop_pet && opts.file.is_none() {
        opts.capture.get_or_insert(Capture::System);
    }
    Ok(opts)
}

#[repr(C)]
pub struct Launch {
    desktop_pet: bool,
    list: bool,
    capture: i32,
    device: i32,
    file: *const u8,
    file_len: usize,
    scene: *const u8,
    scene_len: usize,
}

impl From<Options<'_>> for Launch {
    fn from(opts: Options<'_>) -> Self {
        Self {
            desktop_pet: opts.desktop_pet,
            list: opts.list,
            capture: opts.capture.map_or(-1, |c| c as i32),
            device: opts.device.unwrap_or(-1),
            file: opts.file.map_or(core::ptr::null(), |p| p.as_ptr()),
            file_len: opts.file.map_or(0, <[u8]>::len),
            scene: opts.scene.map_or(core::ptr::null(), |p| p.as_ptr()),
            scene_len: opts.scene.map_or(0, <[u8]>::len),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn arguments() {
        let args = [
            "--scene=x.lua",
            "--input-audio",
            "--desktop-pet",
            "--audio-device=+1_2",
            "demo.ogg",
        ];
        let opts = parse(args.map(str::as_bytes)).unwrap();
        assert_eq!(opts.device, Some(12));
        assert_eq!(opts.scene, Some(b"x.lua".as_slice()));
        assert_eq!(opts.file, Some(b"demo.ogg".as_slice()));
        assert_eq!(opts.capture, Some(Capture::Input));
        assert_eq!(
            parse([b"--desktop-pet".as_slice()]).unwrap().capture,
            Some(Capture::System)
        );
        for invalid in ["", "_1", "1_", "-2", "2147483648", "+", "1a"] {
            assert_eq!(device(invalid.as_bytes()), None);
        }
    }
}
