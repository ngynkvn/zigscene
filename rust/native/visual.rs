//! Built-in visual generators. Each graph node owns its own trail and phase.
use super::{
    ffi::*,
    schema::Kind::{self, *},
    state::{Engine, Values},
};
use std::f32::consts::{PI, TAU};
pub fn hsv([h, s, v]: [f32; 3]) -> Color {
    let s = s.clamp(0., 1.);
    let v = v.clamp(0., 1.);
    let component = |n: f32| {
        let k = (n + h / 60.).rem_euclid(6.);
        ((v - v * s * k.min(4. - k).clamp(0., 1.)) * 255.) as u8
    };
    Color(component(5.), component(3.), component(1.), 255)
}
pub struct View {
    pub camera: Camera,
    pub rotation: f32,
    pub tilt: [f32; 4],
}
impl Default for View {
    fn default() -> Self {
        Self {
            camera: Camera(V3(0., 0., 13.), V3::default(), V3(0., 1., 0.), 45., 0),
            rotation: 0.,
            tilt: [0., 0., 0., 1.],
        }
    }
}
impl View {
    pub fn drag(&mut self, V(dx, dy): V) {
        let len = dx.hypot(dy);
        if len <= 0. {
            return;
        }
        let half = len * 0.005;
        let axis = half.sin() / len;
        let (a, b, c) = (dy * axis, -dx * axis, half.cos());
        let [x, y, z, w] = self.tilt;
        let q = [
            c * x + a * w + b * z,
            c * y - a * z + b * w,
            c * z + a * y - b * x,
            c * w - a * x - b * y,
        ];
        let n = q.iter().map(|v| v * v).sum::<f32>().sqrt();
        self.tilt = q.map(|v| v / n);
    }
}
pub fn begin_3d(mut camera: Camera, size: V) {
    let aspect = size.0 / size.1;
    unsafe {
        BeginMode3D(camera);
        rlViewport(0, 0, size.0 as i32, size.1 as i32);
        rlMatrixMode(0x1701);
        rlLoadIdentity();
        if aspect < 1. {
            camera.3 = if camera.4 == 1 {
                camera.3 / aspect
            } else {
                (2. * ((camera.3 * PI / 360.).tan() / aspect).atan() * 180. / PI).min(150.)
            };
        }
        let near = rlGetCullDistanceNear();
        let far = rlGetCullDistanceFar();
        let top = if camera.4 == 1 {
            camera.3 as f64 / 2.
        } else {
            near * (camera.3 as f64 * 0.5 * std::f64::consts::PI / 180.).tan()
        };
        let right = top * aspect as f64;
        if camera.4 == 1 {
            rlOrtho(-right, right, -top, top, near, far)
        } else {
            rlFrustum(-right, right, -top, top, near, far)
        }
        rlMatrixMode(0x1700);
    }
}
pub struct Frame<'a> {
    pub e: &'a Engine,
    pub v: &'a Values,
    pub size: V,
    pub view: &'a View,
    pub dt: f32,
}
pub struct Layers {
    levels: [f32; 96],
    phase: f32,
    peaks: [f32; 1024],
}
impl Default for Layers {
    fn default() -> Self {
        Self {
            levels: [0.; 96],
            phase: 0.,
            peaks: [0.; 1024],
        }
    }
}
impl Layers {
    fn halo_step(&mut self, f: &Frame, spin: f32) {
        unsafe {
            crate::motion::zs_halo(
                &mut self.levels,
                &mut self.phase,
                f.dt,
                f.e.bins.as_ptr(),
                512,
                spin,
            )
        }
    }
    fn bars_step(&mut self, dt: f32, base: f32, decay: f32) {
        let k = (-dt.min(0.1) / decay.max(0.01)).exp();
        for x in &mut self.peaks {
            *x = base.max(*x * k);
        }
    }
    pub fn advance(&mut self, f: &Frame) {
        self.halo_step(f, f.v["halo.spin"]);
        self.bars_step(f.dt, f.v["wave_bars.base_h"], f.v["wave_bars.trail_decay"]);
    }
    pub fn draw(&mut self, kind: Kind, p: &[f32; 8], sync: bool, f: &Frame) {
        let v = f.v;
        match kind {
            VisScene => {
                for (k, name) in [
                    (VisHalo, "scene.halo"),
                    (VisSpectrum, "scene.spectrum"),
                    (VisWaveLines, "scene.wave_lines"),
                    (VisWaveBars, "scene.wave_bars"),
                    (VisBubble, "scene.bubble"),
                ] {
                    if v[name] != 0. {
                        self.draw_layer(k, p, true, f)
                    }
                }
            }
            VisHalo | VisWaveBars => {
                if kind == VisHalo {
                    self.halo_step(f, if sync { v["halo.spin"] } else { p[2] })
                } else if sync {
                    self.bars_step(f.dt, v["wave_bars.base_h"], v["wave_bars.trail_decay"])
                } else {
                    self.bars_step(f.dt, p[1], p[2])
                }
                self.draw_layer(kind, p, sync, f)
            }
            _ => self.draw_layer(kind, p, sync, f),
        }
    }
    fn draw_layer(&mut self, k: Kind, p: &[f32; 8], sync: bool, f: &Frame) {
        let v = f.v;
        let value = |i: usize, key: &str| if sync { v[key] } else { p[i] };
        let color = |key: &str, alt: [f32; 3]| if sync { v.color(key) } else { alt };
        match k {
            VisHalo => self.halo(
                f,
                value(0, "halo.radius"),
                value(1, "halo.depth"),
                [
                    value(3, "halo.hue"),
                    value(4, "halo.saturation"),
                    value(5, "halo.brightness"),
                ],
            ),
            VisSpectrum => spectrum(
                f,
                value(0, "spectrum.gain"),
                value(1, "spectrum.height"),
                hsv(color("spectrum.color1.h", [p[2], 0.55, 0.9])),
                hsv(color("spectrum.color2.h", [p[3], 0.6, 0.48])),
            ),
            VisWaveLines => lines(
                f,
                value(0, "wave_lines.amplitude"),
                hsv(color("wave_lines.color1.h", [p[1], 0.2, 0.96])),
                hsv(color("wave_lines.color2.h", [p[2], 0.85, 0.92])),
            ),
            VisWaveBars => self.bars(
                f,
                value(0, "wave_bars.amplitude"),
                value(1, "wave_bars.base_h"),
                [
                    hsv(color("wave_bars.color1.h", [p[3], 0.85, 0.94])),
                    hsv(color(
                        "wave_bars.color2.h",
                        [(p[3] + 25.) % 360., 0.85, 0.9],
                    )),
                    hsv(color(
                        "wave_bars.trail_color.h",
                        [(p[3] + 320.) % 360., 0.8, 0.45],
                    )),
                ],
            ),
            VisBubble => bubble(
                f,
                value(0, "bubble.ring_radius"),
                value(1, "bubble.sphere_radius"),
                value(2, "bubble.effect"),
                [
                    color("bubble.color1.h", [p[3], 0.6, 1.]),
                    color("bubble.color2.h", [p[4], 0.9, 1.]),
                ],
                if sync {
                    [
                        v["bubble.height_ring"],
                        v["bubble.color_scale"],
                        v["bubble.bubble_color_scale"],
                    ]
                } else {
                    [0.1, 45., 40.]
                },
            ),
            _ => {}
        }
    }
    fn halo(&self, f: &Frame, r: f32, depth: f32, [h, s, v]: [f32; 3]) {
        let V(w, height) = f.size;
        let (cx, cy) = (w / 2., height / 2.);
        let extent = r + depth + 65.;
        let fit = (w.min(height) / (extent * 2. + 24.)).min(1.);
        let e = f.e.motion.energy;
        let pulse = f.e.motion.pulse;
        let radius = r + e * 20. + pulse * 14.;
        let mut first = V::default();
        let mut prev = first;
        unsafe {
            rlPushMatrix();
            rlTranslatef(cx, cy, 0.);
            rlScalef(fit, fit, 1.);
            rlTranslatef(-cx, -cy, 0.);
            for (i, level) in self.levels.iter().enumerate() {
                let angle = self.phase + TAU * i as f32 / 96.;
                let (sin, cos) = angle.sin_cos();
                let project = |d: f32| {
                    let (a, b) = (cos * d, sin * d);
                    let [x, y, z, w] = f.view.tilt;
                    let (tx, ty, tz) = (-z * b * 2., z * a * 2., (x * b - y * a) * 2.);
                    let scale = 4. * extent / (4. * extent + tz * w + (x * ty - y * tx));
                    V(
                        cx + (a + tx * w + (y * tz - z * ty)) * scale,
                        cy + (b + ty * w + (z * tx - x * tz)) * scale,
                    )
                };
                let tip = project(radius + 8. + level * depth + pulse * 28.);
                let c = hsv([
                    h + sin * 12. + e * 12.,
                    s,
                    v * (0.35 + level * 0.55 + pulse * 0.15).clamp(0., 1.),
                ]);
                DrawLineEx(project(radius), tip, 1.5 + e * 2., c);
                if i == 0 {
                    first = tip
                } else {
                    DrawLineEx(prev, tip, 1., c)
                }
                prev = tip;
            }
            DrawLineEx(prev, first, 1., hsv([h, s, v * 0.55]));
            rlPopMatrix();
        }
    }
    fn bars(&mut self, f: &Frame, amp: f32, base: f32, [a, b, trail]: [Color; 3]) {
        let step = f.size.0 / 1024.;
        let floor = f.size.1 - 6.;
        for (i, (sample, peak)) in f.e.wave.iter().zip(&mut self.peaks).enumerate() {
            let x = i as f32 * step;
            let y = (sample.abs() * amp).clamp(0., 350.);
            *peak = peak.max(y + base);
            unsafe {
                DrawRectangleRec(Rect(x, floor - *peak, step, *peak), trail);
                DrawRectangleGradientEx(Rect(x, floor - y - base, step, y + base), a, b, b, a)
            }
        }
    }
}
fn spectrum(f: &Frame, gain: f32, height: f32, tips: Color, body: Color) {
    let bins = &f.e.bins;
    let V(w, h) = f.size;
    let cols = ((w / 4.) as usize).max(1);
    let width = (w / cols as f32 - 1.).max(1.);
    let bin = |i: usize| 511f32.powf(i as f32 / cols as f32);
    for i in 0..cols {
        let start = bin(i);
        let end = bin(i + 1);
        let mag = if end - start < 1. {
            let t = ((start + end) * 0.5).min(511.);
            let idx = t as usize;
            bins[idx] * (1. - t.fract()) + bins[(idx + 1).min(511)] * t.fract()
        } else {
            bins[start.ceil() as usize..(end as usize + 1).min(512)]
                .iter()
                .copied()
                .fold(0., f32::max)
        };
        let x = i as f32 * w / cols as f32;
        let raw = mag.sqrt() * gain;
        let y = height * (raw / (1. + raw));
        let py = h - 6. - y - 5.;
        unsafe {
            DrawRectangleRec(Rect(x, py, width, 2.), tips);
            DrawRectangleRec(Rect(x, py + 12., width, (y - 7.).max(0.)), body);
        }
    }
}
fn lines(f: &Frame, amp: f32, a: Color, b: Color) {
    let V(w, h) = f.size;
    let step = w / 1024.;
    for layer in 0..2 {
        for i in 0..1024 {
            let (base, sample) = if layer == 0 {
                (h / 2. - 80., f.e.wave[i])
            } else {
                (h, f.e.bins[i.min(1024 - i).min(511)] * 1.2)
            };
            let x = i as f32 * step;
            let y = base - (sample * amp).clamp(-250., 250.);
            unsafe {
                DrawRectangleRec(Rect(x, y, step, 1.), a);
                DrawRectangleRec(Rect(x, y + 8., step, 2.), b)
            }
        }
    }
}
fn bubble(
    f: &Frame,
    ring: f32,
    sphere: f32,
    effect: f32,
    [mut a, b]: [[f32; 3]; 2],
    [height, scale, variation]: [f32; 3],
) {
    let energy = f.e.motion.energy;
    let pulse = f.e.motion.pulse;
    begin_3d(f.view.camera, f.size);
    unsafe {
        rlRotatef(f.view.rotation, 0., 1., 0.);
        rlPushMatrix();
        rlRotatef(f.e.time * 32., 1., 1., 1.);
        a[0] += energy * variation + pulse * 20.;
        DrawSphereWires(
            V3::default(),
            sphere + energy * effect + pulse * 0.3,
            10,
            10,
            hsv(a),
        );
        rlPopMatrix();
        rlPushMatrix();
        rlRotatef(f.e.time * 32., 0.1, 0.1, 1.);
        for i in 0..128 {
            let v = f.e.wave[i * 8].abs().min(1.5);
            let radius = ring + effect * energy + v * effect + pulse * 0.25;
            let angle = i as f32 * (TAU / 128.);
            rlPushMatrix();
            rlTranslatef(angle.cos() * radius, angle.sin() * radius, 0.);
            rlRotatef(90. + angle * 180. / PI, 0., 0., 1.);
            let mut c = b;
            c[0] += energy * scale + v * 30. + pulse * 20.;
            DrawCubeWires(
                V3::default(),
                0.05,
                height + v * effect + energy * 0.2 + pulse * 0.15,
                0.05,
                hsv(c),
            );
            rlPopMatrix();
        }
        rlPopMatrix();
        EndMode3D();
    }
}
