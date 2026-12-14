//! Own one sandbox VM. Compile replacements before committing any changes.
use super::{
    ffi::*,
    schema::SETTINGS,
    state::{Engine, Pair, Studio, Values, boolean},
};
use std::{
    ffi::{CStr, CString, c_char, c_void},
    fs,
    io::Read,
    ptr,
    sync::LazyLock,
    time::SystemTime,
};
pub const EXAMPLES: [&str; 3] = ["palette", "orbit", "sculpture"];
const CODE: [&str; 3] = [
    include_str!("../../src/scripting/examples/palette.lua"),
    include_str!("../../src/scripting/examples/orbit.lua"),
    include_str!("../../src/scripting/examples/sculpture.lua"),
];
type Vm = *mut c_void;
#[repr(C)]
struct Setting {
    key: *const c_char,
    value: f64,
    min: f64,
    max: f64,
    boolean: i32,
}
#[repr(C)]
struct Param {
    id: [c_char; 48],
    label: [c_char; 64],
    value: f32,
    min: f32,
    max: f32,
    default: f32,
}
#[repr(C)]
#[derive(Default)]
struct Frame {
    w: f32,
    h: f32,
    time: f32,
    dt: f32,
    rms: f32,
    energy: f32,
    pulse: f32,
    progress: f32,
    bands: [f32; 3],
    beat: i32,
    playing: i32,
    capture: i32,
    mouse: V,
    wheel: f32,
    down: i32,
    samples: *const f32,
    bins: *const f32,
    n: usize,
    m: usize,
}
#[repr(C)]
struct Command {
    kind: i32,
    v: [f32; 12],
    color: Color,
    text: [c_char; 256],
}
unsafe extern "C" {
    fn zs_create(
        source: *const u8,
        len: usize,
        name: *const c_char,
        settings: *const Setting,
        count: usize,
        frame: &Frame,
        prev: Vm,
        err: *mut c_char,
        size: usize,
    ) -> Vm;
    fn zs_destroy(scene: Vm);
    fn zs_name(scene: Vm) -> *const c_char;
    fn zs_log(scene: Vm) -> *const c_char;
    fn zs_overlay(scene: Vm) -> i32;
    fn zs_change(scene: Vm, i: usize, val: &mut f64) -> i32;
    fn zs_params(scene: Vm, params: &mut *mut Param) -> usize;
    fn zs_commands(scene: Vm, commands: &mut *const Command) -> usize;
    fn zs_step(
        scene: Vm,
        settings: *const Setting,
        frame: &Frame,
        err: *mut c_char,
        size: usize,
    ) -> i32;
}
fn settings(v: &Values) -> [Setting; SETTINGS.len()] {
    static KEYS: LazyLock<Vec<CString>> = LazyLock::new(|| {
        SETTINGS
            .iter()
            .map(|d| CString::new(d.0).unwrap())
            .collect()
    });
    std::array::from_fn(|i| {
        let (k, min, max, _) = SETTINGS[i];
        Setting {
            key: KEYS[i].as_ptr(),
            value: v.0[i].into(),
            min: min.into(),
            max: max.into(),
            boolean: boolean(k) as i32,
        }
    })
}
pub struct Input {
    pub size: V,
    pub mouse: V,
    pub wheel: f32,
    pub down: bool,
    pub playing: bool,
    pub capture: bool,
    pub progress: f32,
}
#[derive(Default)]
pub struct Script {
    vm: Vm,
    pub name: String,
    pub error: String,
    pub log: String,
    pub controls: Vec<(String, f32, f32, f32)>,
    stamp: Option<SystemTime>,
    elapsed: f32,
    pub paused: bool,
}
impl Drop for Script {
    fn drop(&mut self) {
        if !self.vm.is_null() {
            unsafe { zs_destroy(self.vm) }
        }
    }
}
fn string(s: *const c_char) -> String {
    unsafe { CStr::from_ptr(s) }.to_string_lossy().into_owned()
}
impl Script {
    pub fn builtin(&self) -> bool {
        self.vm.is_null() || unsafe { zs_overlay(self.vm) != 0 }
    }
    fn changes(&self, v: &mut Values) {
        for (i, x) in v.0.iter_mut().enumerate() {
            let mut val = 0.;
            if unsafe { zs_change(self.vm, i, &mut val) } != 0 {
                *x = val as f32
            }
        }
    }
    fn params(&mut self) -> &mut [Param] {
        let mut p = ptr::null_mut();
        let n = unsafe { zs_params(self.vm, &mut p) };
        if n == 0 {
            return &mut [];
        }
        // The VM owns a fixed parameter array, exclusively borrowed until the next call.
        unsafe { std::slice::from_raw_parts_mut(p, n) }
    }
    pub fn load(&mut self, s: &mut Studio, preserve: bool) -> Result<(), String> {
        if s.scene.is_empty() && s.example.is_none() {
            *self = Self::default();
            return Ok(());
        }
        let mut data = vec![];
        let (name, source) = if let Some(example) = &s.example {
            let idx = EXAMPLES
                .iter()
                .position(|e| e == example)
                .ok_or("Unknown example")?;
            (example, CODE[idx].as_bytes())
        } else {
            fs::File::open(&s.scene)
                .and_then(|f| f.take(1048577).read_to_end(&mut data))
                .map_err(|e| e.to_string())?;
            (&s.scene, data.as_slice())
        };
        let name = CString::new(name.as_str()).map_err(|e| e.to_string())?;
        let snap = settings(&s.v);
        let mut err = [0; 2048];
        let frame = Frame {
            w: 1024.,
            h: 768.,
            ..Default::default()
        };
        let prev = if preserve { self.vm } else { ptr::null_mut() };
        let vm = unsafe {
            zs_create(
                source.as_ptr(),
                source.len(),
                name.as_ptr(),
                snap.as_ptr(),
                snap.len(),
                &frame,
                prev,
                err.as_mut_ptr(),
                err.len(),
            )
        };
        if vm.is_null() {
            return Err(string(err.as_ptr()));
        }
        let mut new = Self::default();
        new.vm = vm;
        new.name = string(unsafe { zs_name(vm) });
        new.stamp = fs::metadata(&s.scene).and_then(|m| m.modified()).ok();
        new.paused = self.paused;
        new.changes(&mut s.v);
        let mut controls = vec![];
        let mut values = vec![];
        for p in new.params() {
            let name = string(p.id.as_ptr());
            if let Some(v) = s.params.iter().find(|v| v.name == name) {
                p.value = v.value.clamp(p.min, p.max);
            }
            values.push(Pair {
                name,
                value: p.value,
            });
            controls.push((string(p.label.as_ptr()), p.min, p.max, p.default));
        }
        s.params = values;
        new.controls = controls;
        *self = new;
        Ok(())
    }
    pub fn step(&mut self, s: &mut Studio, e: &Engine, dt: f32, input: Input, watch: bool) {
        self.elapsed += dt;
        if watch && !self.paused && !s.scene.is_empty() && self.elapsed >= 0.75 {
            self.elapsed = 0.;
            let stamp = fs::metadata(&s.scene).and_then(|m| m.modified()).ok();
            if stamp != self.stamp {
                self.stamp = stamp;
                if let Err(msg) = self.load(s, true) {
                    self.error = msg
                }
            }
        }
        if self.vm.is_null() {
            return;
        }
        let frame = Frame {
            w: input.size.0,
            h: input.size.1,
            time: e.time,
            dt,
            rms: e.a.rms,
            energy: e.motion.energy,
            pulse: e.motion.pulse,
            progress: input.progress,
            bands: e.a.bands,
            beat: e.a.beat as i32,
            playing: input.playing as i32,
            capture: input.capture as i32,
            mouse: input.mouse,
            wheel: input.wheel,
            down: input.down as i32,
            samples: e.wave.as_ptr(),
            bins: e.bins.as_ptr(),
            n: 1024,
            m: 512,
        };
        for (p, v) in self.params().iter_mut().zip(&s.params) {
            p.value = v.value.clamp(p.min, p.max)
        }
        let snap = settings(&s.v);
        let mut err = [0; 2048];
        if unsafe { zs_step(self.vm, snap.as_ptr(), &frame, err.as_mut_ptr(), err.len()) } == 0 {
            self.error = string(err.as_ptr());
        } else {
            self.changes(&mut s.v);
        }
        self.log = string(unsafe { zs_log(self.vm) });
    }
    pub fn render(&self, mut camera: Camera, size: V) {
        if self.vm.is_null() {
            return;
        }
        let mut commands = ptr::null();
        let n = unsafe { zs_commands(self.vm, &mut commands) };
        if n == 0 {
            return;
        }
        let mut in3 = false;
        // Commands are validated and owned by the live VM until the next step.
        unsafe {
            for cmd in std::slice::from_raw_parts(commands, n) {
                let v = &cmd.v;
                let c = cmd.color;
                let a = V(v[0], v[1]);
                let b = V(v[2], v[3]);
                let pos = V3(v[0], v[1], v[2]);
                let dst = V3(v[3], v[4], v[5]);
                let r = Rect(v[0], v[1], v[2], v[3]);
                let need = (9..=11).contains(&cmd.kind);
                if in3 && !need {
                    EndMode3D()
                } else if !in3 && need {
                    super::visual::begin_3d(camera, size)
                }
                in3 = need;
                match cmd.kind {
                    0 => {
                        let mul = |x: u8| ((x as u16 * c.3 as u16 + 127) / 255) as u8;
                        rlDrawRenderBatchActive();
                        ClearBackground(Color(mul(c.0), mul(c.1), mul(c.2), c.3));
                    }
                    1 => DrawLineEx(a, b, v[4], c),
                    2 => DrawCircleV(a, v[2], c),
                    3 => DrawRing(a, v[2], v[3], 0., 360., 64, c),
                    4 => DrawRing(a, v[2], v[3], v[4], v[5], 64, c),
                    5 => DrawRectangleRec(r, c),
                    6 => DrawRectangleLinesEx(r, v[4], c),
                    7 => DrawTriangle(a, b, V(v[4], v[5]), c),
                    8 => DrawText(cmd.text.as_ptr(), v[0] as i32, v[1] as i32, v[2] as i32, c),
                    9 => DrawLine3D(pos, dst, c),
                    10 => {
                        if v[10] != 0. {
                            DrawSphereWires(pos, v[3], 12, 16, c)
                        } else {
                            DrawSphereEx(pos, v[3], 12, 16, c)
                        }
                    }
                    11 => {
                        if v[10] != 0. {
                            DrawCubeWires(pos, v[3], v[4], v[5], c)
                        } else {
                            DrawCube(pos, v[3], v[4], v[5], c)
                        }
                    }
                    12 => camera = Camera(pos, dst, V3(v[6], v[7], v[8]), v[9], 0),
                    _ => {}
                }
            }
            if in3 {
                EndMode3D()
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn invalid_reload_keeps_the_live_scene_and_its_controls() {
        let mut s = Studio {
            example: Some("orbit".into()),
            ..Default::default()
        };
        let mut script = Script::default();
        script.load(&mut s, false).unwrap();
        let active = script.vm;
        let controls = script.controls.clone();
        assert!(!controls.is_empty());
        let path = std::env::temp_dir().join(format!("zigscene-bad-{}.lua", std::process::id()));
        fs::write(&path, "return { name = 'broken' ").unwrap();
        s.scene = path.to_string_lossy().into_owned();
        s.example = None;
        assert!(script.load(&mut s, true).is_err());
        assert_eq!(active, script.vm);
        assert_eq!(controls, script.controls);
        fs::remove_file(path).unwrap();
    }
}
