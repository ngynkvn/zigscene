//! Render the patch DAG directly to reusable RGBA targets. Feedback owns a
//! second target so the sampled texture is never also the draw destination.
use super::{
    ffi::*,
    graph::{Graph, Signals},
    lua::Script,
    schema::Kind::{self, *},
    visual::{Frame, Layers},
};
use std::{
    collections::HashMap,
    ffi::{CStr, CString},
};
const VERT: &str = concat!(
    "#version 330\nin vec3 vertexPosition; in vec2 vertexTexCoord; in vec4 vertexColor; out vec2 fragTexCoord; out vec4 fragColor;\n",
    include_str!("../../src/shader/chromatic.vs.glsl")
);
const FRAG: &str = "#version 330\nin vec2 fragTexCoord; in vec4 fragColor; out vec4 finalColor;\n";
struct Program {
    shader: Shader,
    loc: [i32; 4],
}
impl Program {
    fn load(code: &str, keys: &[&CStr]) -> Self {
        let vert = CString::new(VERT).unwrap();
        let frag = CString::new(format!("{FRAG}{code}")).unwrap();
        let shader = unsafe { LoadShaderFromMemory(vert.as_ptr(), frag.as_ptr()) };
        let mut loc = [-1; 4];
        for (l, k) in loc.iter_mut().zip(keys) {
            *l = unsafe { GetShaderLocation(shader, k.as_ptr()) };
        }
        Self { shader, loc }
    }
    fn set(&self, i: usize, v: &[f32]) {
        unsafe {
            SetShaderValue(
                self.shader,
                self.loc[i],
                v.as_ptr().cast(),
                v.len() as i32 - 1,
            )
        }
    }
    fn sampler(&self, t: Texture) {
        unsafe { SetShaderValueTexture(self.shader, self.loc[0], t) }
    }
}
impl Drop for Program {
    fn drop(&mut self) {
        unsafe {
            if self.shader.id != rlGetShaderIdDefault() {
                UnloadShader(self.shader)
            }
        }
    }
}
pub(super) struct Buffer(pub(super) Target);
impl Buffer {
    pub(super) fn new(V(w, h): V) -> Self {
        unsafe {
            let rt = LoadRenderTexture(w as i32, h as i32);
            BeginTextureMode(rt);
            ClearBackground(BLANK);
            EndTextureMode();
            Self(rt)
        }
    }
}
impl Drop for Buffer {
    fn drop(&mut self) {
        unsafe { UnloadRenderTexture(self.0) }
    }
}
struct Pass {
    kind: Kind,
    layers: Layers,
    phase: f32,
    out: Option<Buffer>,
    history: Option<Buffer>,
}
pub struct Renderer {
    programs: HashMap<Kind, Program>,
    passes: HashMap<u16, Pass>,
    builtins: Layers,
    pub signals: Signals,
    pub textures: HashMap<u16, Texture>,
    size: V,
}
pub fn quad(t: Texture, r: Rect) {
    unsafe {
        DrawTexturePro(
            t,
            Rect(0., 0., t.w as f32, -(t.h as f32)),
            r,
            V::default(),
            0.,
            WHITE,
        )
    }
}
pub fn alpha() {
    unsafe {
        rlSetBlendFactorsSeparate(0x302, 0x303, 1, 0x303, 0x8006, 0x8006);
        BeginBlendMode(7)
    }
}
impl Renderer {
    pub fn new() -> Self {
        macro_rules! shader{($name:literal,$($key:expr),*)=>{Program::load(include_str!(concat!("../../src/shader/",$name,".fs.glsl")),&[$($key),*])}}
        let programs = HashMap::from([
            (VisMarbling, shader!("marbling", c"flow", c"surfaceFinish")),
            (
                FxChromatic,
                shader!(
                    "chromatic",
                    c"chromaFactor",
                    c"noiseFactor",
                    c"backgroundAlpha",
                    c"time"
                ),
            ),
            (FxComposite, shader!("composite", c"texB", c"compParams")),
            (
                FxFeedback,
                shader!("feedback", c"prevTex", c"fbParams", c"fbAspect"),
            ),
            (FxGlow, shader!("glow", c"texelSize", c"glowParams")),
            (FxKaleidoscope, shader!("kaleidoscope", c"kaleidoParams")),
            (FxColorGrade, shader!("color_grade", c"gradeParams")),
        ]);
        Self {
            programs,
            passes: HashMap::new(),
            builtins: Layers::default(),
            signals: Signals::default(),
            textures: HashMap::new(),
            size: V::default(),
        }
    }
    pub fn render(
        &mut self,
        g: &Graph,
        f: &Frame,
        script: &Script,
        previews: bool,
        pet: bool,
    ) -> Option<Texture> {
        let V(w, h) = f.size;
        let rect = Rect(0., 0., w, h);
        if self.size.0 != w || self.size.1 != h {
            for p in self.passes.values_mut() {
                p.out = None;
                p.history = None;
            }
            self.size = f.size;
        }
        self.passes
            .retain(|id, p| g.get(*id).is_some_and(|n| n.kind == p.kind));
        self.textures.clear();
        let order = g.order()?;
        let order = &order[..g.nodes.len()];
        self.signals.update(g, order, &f.e.channels, f.dt);
        if script.builtin() {
            self.builtins.advance(f)
        }
        let mut needed = [previews; 32];
        for &i in order.iter().rev() {
            let n = &g.nodes[i];
            if n.kind == Output || g.display_node == Some(n.id) {
                needed[i] = true
            }
            if !needed[i] {
                continue;
            }
            for wire in g
                .wires
                .iter()
                .filter(|w| w.dst == n.id && (!n.bypass || w.slot == 0))
            {
                if let Some(j) = g.nodes.iter().position(|src| src.id == wire.src) {
                    needed[j] = true;
                }
            }
        }
        for &i in order {
            let n = &g.nodes[i];
            let k = n.kind;
            let id = n.id;
            if !needed[i] || k.signal() {
                continue;
            }
            let input = |slot| {
                g.source(id, slot)
                    .and_then(|key| self.textures.get(&key).copied())
            };
            let (a, b) = (input(0), input(1));
            let mut p = self.signals.params(g, n);
            let v = f.v;
            if k == VisMarbling
                && n.sync_host
                && (pet || !script.builtin() || v["marbling.enabled"] == 0.)
            {
                continue;
            }
            if k == FxChromatic {
                if n.sync_host {
                    p[0] = v["shader.chroma_factor"];
                    p[1] = v["shader.noise_factor"]
                }
                if pet {
                    p[1] = 0.
                }
            }
            if k == Output
                || n.bypass
                || (k == FxChromatic && p[0] == 0. && p[1] == 0.)
                || (k == FxComposite && (b.is_none() || p[1] == 0.))
            {
                if let Some(t) = a {
                    self.textures.insert(id, t);
                }
                continue;
            }
            if k == FxComposite && a.is_none() && p[1] == 1. {
                if let Some(t) = b {
                    self.textures.insert(id, t);
                }
                continue;
            }
            if k.inputs() > 0 && a.is_none() && b.is_none() {
                continue;
            }
            let pass = self.passes.entry(id).or_insert_with(|| Pass {
                kind: k,
                layers: Layers::default(),
                phase: 0.,
                out: None,
                history: None,
            });
            let rt = pass.out.get_or_insert_with(|| Buffer::new(f.size)).0;
            if k == FxFeedback && pass.history.is_none() {
                pass.history = Some(Buffer::new(f.size));
            }
            // A single window-thread pass owns the active framebuffer and shader.
            unsafe {
                if k.inputs() == 0 {
                    alpha();
                }
                BeginTextureMode(rt);
                ClearBackground(BLANK);
                match k {
                    VisScene => {
                        if script.builtin() {
                            self.builtins.draw(k, &p, true, f)
                        }
                        script.render(f.view.camera, f.size);
                    }
                    VisHalo | VisSpectrum | VisBubble | VisWaveBars | VisWaveLines => {
                        pass.layers.draw(k, &p, n.sync_host, f)
                    }
                    _ => {
                        let prog = &self.programs[&k];
                        if prog.shader.id == rlGetShaderIdDefault() {
                            if let Some(t) = a.or(b) {
                                quad(t, rect)
                            }
                        } else {
                            BeginShaderMode(prog.shader);
                            match k {
                                VisMarbling => {
                                    if n.sync_host {
                                        for (x, key) in p.iter_mut().zip([
                                            "marbling.scale",
                                            "marbling.speed",
                                            "marbling.distortion",
                                            "marbling.contours",
                                            "marbling.dots",
                                            "marbling.grain",
                                            "marbling.response",
                                        ]) {
                                            *x = v[key];
                                        }
                                    }
                                    let speed =
                                        p[6] * (f.e.motion.energy + 0.35 * f.e.motion.pulse);
                                    pass.phase = (pass.phase
                                        + f.dt.clamp(0., 0.1) * p[1] * (1. + speed))
                                        % std::f32::consts::TAU;
                                    prog.set(
                                        0,
                                        &[
                                            w / h,
                                            p[0],
                                            p[2] * (1. + 0.25 * p[6] * f.e.motion.pulse),
                                            pass.phase,
                                        ],
                                    );
                                    prog.set(1, &p[3..6]);
                                }
                                FxFeedback => {
                                    let d = f.dt.clamp(0., 0.1) * 60.;
                                    prog.sampler(pass.history.as_ref().unwrap().0.tex);
                                    prog.set(
                                        1,
                                        &[p[0].powf(d), p[1].powf(d), p[2] * d, p[3].powf(d)],
                                    );
                                    prog.set(2, &[w / h]);
                                }
                                FxGlow => {
                                    prog.set(0, &[1. / w, 1. / h]);
                                    prog.set(1, &p[..4]);
                                }
                                FxKaleidoscope => prog.set(0, &[p[0], p[1], p[2], w / h]),
                                FxColorGrade => prog.set(0, &[p[0] / 360., p[1], p[2], p[3]]),
                                FxComposite => {
                                    prog.sampler(b.unwrap());
                                    prog.set(1, &[p[0], p[1], a.is_none() as u8 as f32, 0.]);
                                }
                                FxChromatic => {
                                    prog.set(0, &p[..1]);
                                    prog.set(1, &p[1..2]);
                                    prog.set(2, &[v["shader.alpha_factor"]]);
                                    prog.set(3, &[f.e.time % 1000.]);
                                }
                                _ => unreachable!(),
                            }
                            rlDisableColorBlend();
                            if k == VisMarbling {
                                let t = Texture::white();
                                let mut tint = WHITE;
                                if n.sync_host {
                                    tint.3 = (v["shader.alpha_factor"] * 255.).round() as u8;
                                }
                                DrawTexturePro(
                                    t,
                                    Rect(0., 0., 1., 1.),
                                    rect,
                                    V::default(),
                                    0.,
                                    tint,
                                );
                            } else if let Some(t) = a.or(b) {
                                quad(t, rect);
                            }
                            EndShaderMode();
                            rlEnableColorBlend();
                        }
                    }
                }
                EndTextureMode();
                if k.inputs() == 0 {
                    EndBlendMode()
                }
            }
            self.textures.insert(id, rt.tex);
            if k == FxFeedback {
                std::mem::swap(&mut pass.out, &mut pass.history);
            }
        }
        g.display_node
            .and_then(|id| self.textures.get(&id))
            .or_else(|| g.output().and_then(|id| self.textures.get(&id)))
            .copied()
    }
}
