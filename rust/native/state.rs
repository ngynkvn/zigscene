use super::{graph::Graph, schema::SETTINGS};
use crate::{
    audio::{Analysis, Settings},
    motion::{Motion, Response, zs_motion},
    signals::{Envelope, Lfo, zs_signals},
};
use serde::{Deserialize, Serialize};
use std::{
    fs, io,
    ops::{Index, IndexMut},
    path::Path,
};
pub const CHANNELS: [&str; 11] = [
    "audio.rms",
    "audio.bass",
    "audio.mid",
    "audio.high",
    "audio.peak",
    "motion.energy",
    "motion.pulse",
    "lfo.1",
    "lfo.2",
    "env.1",
    "env.2",
];
pub const SHAPES: [&str; 4] = ["sine", "triangle", "saw", "square"];
pub const SOURCES: [&str; 5] = ["rms", "bass", "mid", "high", "peak"];
pub fn boolean(k: &str) -> bool {
    k.starts_with("scene.")
        || k.starts_with("interface.show_")
        || k == "marbling.enabled"
        || k == "window.always_on_top"
}
pub fn visual(k: &str) -> bool {
    !k.starts_with("window.") && !k.starts_with("interface.") && k != "audio.volume"
}
#[derive(Clone, PartialEq)]
pub struct Values(pub [f32; SETTINGS.len()]);
impl Default for Values {
    fn default() -> Self {
        Self(std::array::from_fn(|i| SETTINGS[i].3))
    }
}
fn index(k: &str) -> usize {
    SETTINGS
        .iter()
        .position(|d| d.0 == k)
        .expect("unknown setting")
}
impl Index<&str> for Values {
    type Output = f32;
    fn index(&self, k: &str) -> &f32 {
        &self.0[index(k)]
    }
}
impl IndexMut<&str> for Values {
    fn index_mut(&mut self, k: &str) -> &mut f32 {
        &mut self.0[index(k)]
    }
}
pub fn atomic(path: &Path, bytes: &[u8]) -> io::Result<()> {
    if let Some(dir) = path.parent() {
        fs::create_dir_all(dir)?;
    }
    let tmp = path.with_extension(format!("{}.tmp", std::process::id()));
    fs::write(&tmp, bytes)?;
    fs::rename(tmp, path)
}
impl Values {
    pub fn set(&mut self, k: &str, v: f32) {
        if let Some((i, d)) = SETTINGS.iter().enumerate().find(|(_, d)| d.0 == k)
            && v.is_finite()
        {
            self.0[i] = if boolean(k) {
                (v != 0.) as u8 as f32
            } else {
                v.clamp(d.1, d.2)
            };
        }
    }
    pub fn load(&mut self, path: &Path) {
        if let Ok(data) = fs::read_to_string(path) {
            for line in data.lines() {
                if let Some((key, v)) = line.split_once('=')
                    && let Ok(value) = v.trim().parse()
                {
                    self.set(key.trim(), value)
                }
            }
        }
        self["shader.alpha_factor"] = 1.;
    }
    pub fn save(&self, path: &Path) -> io::Result<()> {
        let data: String = SETTINGS
            .iter()
            .zip(self.0)
            .map(|(d, v)| format!("{}={}\n", d.0, v as f64))
            .collect();
        atomic(path, data.as_bytes())
    }
    pub fn color(&self, k: &str) -> [f32; 3] {
        let i = index(k);
        [self.0[i], self.0[i + 1], self.0[i + 2]]
    }
    pub fn look(&mut self, look: usize) {
        for (name, _, _, v) in SETTINGS {
            if visual(name) {
                self[name] = if boolean(name) { 0. } else { *v }
            }
        }
        match look {
            0 => {
                self["scene.halo"] = 1.;
                self["scene.spectrum"] = 1.;
            }
            1 => {
                self["scene.wave_lines"] = 1.;
                self["scene.wave_bars"] = 1.;
                self["wave_lines.amplitude"] = 45.;
                self["wave_bars.base_h"] = 3.;
                self["wave_bars.amplitude"] = 65.;
                let start = index("wave_lines.color1.h");
                self.0[start..start + 15].copy_from_slice(&[
                    270., 0.3, 0.9, 310., 0.5, 0.85, 270., 0.6, 0.7, 290., 0.45, 0.85, 260., 0.45,
                    0.3,
                ]);
            }
            _ => {
                self["scene.bubble"] = 1.;
                self["bubble.ring_radius"] = 3.1;
                self["bubble.sphere_radius"] = 2.3;
                self["bubble.effect"] = 0.25;
                self["bubble.color_scale"] = 4.;
                self["bubble.bubble_color_scale"] = 4.;
                let start = index("bubble.color1.h");
                self.0[start..start + 6].copy_from_slice(&[35., 0.35, 0.9, 185., 0.35, 0.7]);
            }
        }
    }
}
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Route {
    pub channel: String,
    pub target: String,
    pub amount: f32,
    #[serde(default)]
    pub invert: bool,
    #[serde(default = "yes")]
    pub enabled: bool,
}
fn yes() -> bool {
    true
}
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Osc {
    pub shape: String,
    pub rate_hz: f32,
}
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Env {
    pub source: String,
    pub gain: f32,
    pub attack: f32,
    pub release: f32,
}
#[derive(Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Pair {
    pub name: String,
    pub value: f32,
}
#[derive(Clone, PartialEq, Serialize, Deserialize, Default)]
#[serde(default)]
pub struct Preset {
    pub name: String,
    pub scene: String,
    pub example: Option<String>,
    pub values: Vec<Pair>,
    pub params: Vec<Pair>,
    pub graph: Option<Graph>,
    pub modulations: Vec<Route>,
    pub lfos: Option<[Osc; 2]>,
    pub envelopes: Option<[Env; 2]>,
}
#[derive(Serialize, Deserialize, Clone)]
#[serde(default)]
pub struct Library {
    pub version: u32,
    pub presets: Vec<Preset>,
    pub cues: [Option<String>; 4],
    pub swatches: [[f32; 3]; 8],
}
impl Default for Library {
    fn default() -> Self {
        Self {
            version: 2,
            presets: vec![],
            cues: Default::default(),
            swatches: [
                [190., 0.8, 1.],
                [280., 0.7, 1.],
                [20., 0.85, 1.],
                [140., 0.7, 0.9],
                [330., 0.6, 1.],
                [55., 0.8, 1.],
                [220., 0.7, 0.8],
                [0., 0., 1.],
            ],
        }
    }
}
impl Library {
    pub fn load(path: &Path) -> io::Result<Self> {
        let data = match fs::read(path) {
            Ok(d) => d,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Self::default()),
            Err(e) => return Err(e),
        };
        let mut lib: Self = serde_json::from_slice(&data)?;
        for preset in &mut lib.presets {
            if let Some(graph) = &mut preset.graph {
                // Older presets may omit trailing controls added by later versions.
                for node in &mut graph.nodes {
                    let controls = node.kind.controls();
                    node.params.truncate(controls.len());
                    node.params
                        .extend(controls[node.params.len()..].iter().map(|d| d.3));
                    for (value, control) in node.params.iter_mut().zip(controls) {
                        *value = value.clamp(control.1, control.2);
                    }
                }
            }
        }
        lib.validate()?;
        Ok(lib)
    }
    fn validate(&self) -> io::Result<()> {
        if !(1..=2).contains(&self.version)
            || self.presets.len() > 24
            || self.swatches.iter().any(|[h, s, v]| {
                !(0.0..=359.).contains(h) || !(0.0..=1.).contains(s) || !(0.0..=1.).contains(v)
            })
        {
            return Err(io::ErrorKind::InvalidData.into());
        }
        for (i, p) in self.presets.iter().enumerate() {
            if p.name.is_empty()
                || p.name.len() >= 64
                || p.name.contains('\0')
                || p.scene.len() >= 4096
                || p.scene.contains('\0')
                || self.presets[..i].iter().any(|other| other.name == p.name)
                || p.params.len() > 16
                || p.modulations.len() > 32
                || p.params.iter().any(|item| {
                    item.name.is_empty()
                        || item.name.len() >= 48
                        || item.name.contains('\0')
                        || item.value.abs() > 1_000_000.
                })
                || p.graph
                    .as_ref()
                    .is_some_and(|g| g.output().is_none() || !g.valid())
            {
                return Err(io::ErrorKind::InvalidData.into());
            }
        }
        Ok(())
    }
    pub fn save(&self, path: &Path) -> io::Result<()> {
        self.validate()?;
        atomic(path, &serde_json::to_vec_pretty(self)?)
    }
}
#[derive(Clone, PartialEq)]
pub struct Studio {
    pub v: Values,
    pub graph: Graph,
    pub routes: Vec<Route>,
    pub osc: [Osc; 2],
    pub env: [Env; 2],
    pub scene: String,
    pub example: Option<String>,
    pub params: Vec<Pair>,
}
impl Default for Studio {
    fn default() -> Self {
        Self {
            v: Values::default(),
            graph: Graph::patch(0),
            routes: vec![],
            osc: [
                Osc {
                    shape: "sine".into(),
                    rate_hz: 0.5,
                },
                Osc {
                    shape: "triangle".into(),
                    rate_hz: 1.25,
                },
            ],
            env: [
                Env {
                    source: "bass".into(),
                    gain: 1.8,
                    attack: 0.015,
                    release: 0.18,
                },
                Env {
                    source: "high".into(),
                    gain: 2.,
                    attack: 0.03,
                    release: 0.35,
                },
            ],
            scene: String::new(),
            example: None,
            params: vec![],
        }
    }
}
impl Studio {
    pub fn preset(&self, name: String) -> Preset {
        let values = SETTINGS
            .iter()
            .zip(self.v.0)
            .filter(|(d, _)| visual(d.0))
            .map(|(d, value)| Pair {
                name: d.0.into(),
                value,
            })
            .collect();
        Preset {
            name,
            values,
            graph: Some(self.graph.clone()),
            lfos: Some(self.osc.clone()),
            envelopes: Some(self.env.clone()),
            scene: self.scene.clone(),
            example: self.example.clone(),
            params: self.params.clone(),
            modulations: self.routes.clone(),
        }
    }
    pub fn apply(&self, p: &Preset) -> Self {
        let mut s = Self {
            v: self.v.clone(),
            scene: p.scene.clone(),
            example: p.example.clone(),
            params: p.params.clone(),
            routes: p.modulations.clone(),
            ..Default::default()
        };
        // Missing visual keys use factory values, independent of the previous look.
        for &(key, _, _, default) in SETTINGS {
            if visual(key) {
                s.v[key] = default;
            }
        }
        for pair in &p.values {
            if visual(&pair.name) {
                s.v.set(&pair.name, pair.value)
            }
        }
        if let Some(g) = &p.graph {
            s.graph = g.clone();
        }
        if let Some(o) = &p.lfos {
            s.osc = o.clone();
        }
        if let Some(e) = &p.envelopes {
            s.env = e.clone();
        }
        s
    }
    pub fn effective(&self, bus: &[f32; 11]) -> Values {
        let mut v = self.v.clone();
        let mut deltas = [0f64; SETTINGS.len()];
        for r in self.routes.iter().filter(|r| r.enabled) {
            if let Some(idx) = CHANNELS.iter().position(|c| *c == r.channel)
                && let Some((i, d)) = SETTINGS
                    .iter()
                    .enumerate()
                    .find(|(_, d)| d.0 == r.target && visual(d.0) && !boolean(d.0))
            {
                let value = f64::from(bus[idx]);
                deltas[i] += (if r.invert { 1. - value } else { value })
                    * f64::from(r.amount.clamp(-1., 1.))
                    * (f64::from(d.2) - f64::from(d.1));
            }
        }
        for (i, delta) in deltas.iter().enumerate() {
            let d = SETTINGS[i];
            v.0[i] = ((f64::from(v.0[i]) + delta) as f32).clamp(d.1, d.2);
        }
        v
    }
}
pub struct Engine {
    pub a: Analysis,
    pub motion: Motion,
    pub wave: [f32; 1024],
    pub bins: [f32; 512],
    pub channels: [f32; 11],
    phases: [f32; 2],
    env: [f32; 2],
    pub time: f32,
}
impl Default for Engine {
    fn default() -> Self {
        Self {
            a: Analysis::default(),
            motion: Motion::default(),
            wave: [0.; 1024],
            bins: [0.; 512],
            channels: [0.; 11],
            phases: [0.; 2],
            env: [0.; 2],
            time: 0.,
        }
    }
}
impl Engine {
    pub fn reset(&mut self) {
        self.a = Analysis::default();
        self.wave.fill(0.);
        self.bins.fill(0.);
    }
    pub fn step(&mut self, s: &Studio, dt: f32, blocks: &[[f32; 2048]], held: bool) {
        let v = &s.v;
        self.a.update(
            blocks,
            &mut self.wave,
            &mut self.bins,
            &Settings {
                dt,
                gain: v["audio.wave_gain"],
                blend: v["audio.wave_blend"],
                held,
            },
        );
        zs_motion(
            &mut self.motion,
            &Response {
                gain: v["motion.energy_gain"],
                compression: v["motion.compression"],
                attack: v["motion.attack_seconds"],
                release: v["motion.release_seconds"],
                decay: v["motion.beat_decay_seconds"],
            },
            dt,
            self.a.rms,
            self.a.beat,
        );
        let mut oscs = std::array::from_fn(|i| Lfo {
            shape: SHAPES
                .iter()
                .position(|x| *x == s.osc[i].shape)
                .unwrap_or(0) as u8,
            rate: s.osc[i].rate_hz.clamp(0.05, 8.),
            phase: self.phases[i],
        });
        let mut envs = std::array::from_fn(|i| {
            let e = &s.env[i];
            Envelope {
                source: SOURCES.iter().position(|x| *x == e.source).unwrap_or(1) as u8,
                gain: e.gain.clamp(0.2, 6.),
                attack: e.attack.clamp(0.005, 0.5),
                release: e.release.clamp(0.02, 1.5),
                value: self.env[i],
            }
        });
        let [b, m, h] = self.a.bands;
        zs_signals(
            dt.clamp(0., 0.1),
            &[
                self.a.rms,
                b,
                m,
                h,
                self.a.peak,
                self.motion.energy,
                self.motion.pulse,
            ],
            &mut oscs,
            &mut envs,
            &mut self.channels,
        );
        self.env = envs.map(|e| e.value);
        self.phases = oscs.map(|o| o.phase);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn saved_look_preserves_graph_modulation_and_cues_across_restarts() {
        let dir = std::env::temp_dir().join(format!("zigscene-test-{}", std::process::id()));
        let path = dir.join("presets.json");
        let mut studio = Studio {
            graph: Graph::patch(1),
            ..Default::default()
        };
        studio.routes.push(Route {
            channel: "audio.bass".into(),
            target: "halo.depth".into(),
            amount: 0.1,
            invert: false,
            enabled: true,
        });
        let base = studio.v["halo.depth"];
        assert!(studio.effective(&[1.; 11])["halo.depth"] > base);
        assert_eq!(studio.v["halo.depth"], base);
        let mut lib = Library::default();
        lib.presets.push(studio.preset("Pulse".into()));
        lib.cues[1] = Some("Pulse".into());
        lib.save(&path).unwrap();
        let mut loaded = Library::load(&path).unwrap();
        assert_eq!(loaded.cues[1].as_deref(), Some("Pulse"));
        let mut next = Studio::default();
        next.v["audio.volume"] = 0.7;
        next = next.apply(&loaded.presets[0]);
        assert_eq!(next.v["audio.volume"], 0.7);
        assert_eq!(next.graph, studio.graph);
        assert!(next.routes == studio.routes);
        loaded.presets[0].graph = Some(Graph::default());
        assert!(loaded.save(&path).is_err());
        assert!(Library::load(&path).is_ok());
        fs::remove_file(path).unwrap();
        fs::remove_dir(dir).unwrap();
    }
}
