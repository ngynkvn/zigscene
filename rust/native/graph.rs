use super::schema::{Kind, Kind::*};
use crate::signals::{Lfo, zs_lfo, zs_order};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Node {
    pub id: u16,
    pub kind: Kind,
    #[serde(default)]
    pub x: f32,
    #[serde(default)]
    pub y: f32,
    #[serde(default)]
    pub params: Vec<f32>,
    #[serde(default)]
    pub sync_host: bool,
    #[serde(default)]
    pub bypass: bool,
}
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Wire {
    pub src: u16,
    pub dst: u16,
    #[serde(default)]
    pub slot: usize,
}
fn enabled() -> bool {
    true
}
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Mod {
    pub src: u16,
    pub dst: u16,
    pub param: usize,
    pub amount: f32,
    #[serde(default)]
    pub invert: bool,
    #[serde(default = "enabled")]
    pub enabled: bool,
}
#[derive(Clone, Default, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Graph {
    pub nodes: Vec<Node>,
    pub wires: Vec<Wire>,
    pub param_mods: Vec<Mod>,
    pub display_node: Option<u16>,
}
pub const PATCHES: [&str; 4] = [
    "Default Studio",
    "Feedback Trails",
    "Kaleido Ink",
    "Neon Club Stack",
];

impl Kind {
    pub fn signal(self) -> bool {
        matches!(self, SigAudio | SigMath | SigLfo)
    }
    pub fn inputs(self) -> usize {
        match self {
            SigMath | FxComposite => 2,
            FxFeedback | FxGlow | FxKaleidoscope | FxChromatic | FxColorGrade | Output => 1,
            _ => 0,
        }
    }
}
impl Graph {
    pub fn patch(i: usize) -> Self {
        static DATA: std::sync::LazyLock<[Graph; 4]> = std::sync::LazyLock::new(|| {
            serde_json::from_str(include_str!("patches.json")).unwrap()
        });
        DATA[i].clone()
    }
    pub fn get(&self, id: u16) -> Option<&Node> {
        self.nodes.iter().find(|n| n.id == id)
    }
    pub fn edit(&mut self, id: u16) -> Option<&mut Node> {
        self.nodes.iter_mut().find(|n| n.id == id)
    }
    pub fn source(&self, dst: u16, slot: usize) -> Option<u16> {
        self.wires
            .iter()
            .find(|w| w.dst == dst && w.slot == slot)
            .map(|w| w.src)
    }
    pub fn output(&self) -> Option<u16> {
        self.nodes.iter().find(|n| n.kind == Output).map(|n| n.id)
    }
    pub fn add(&mut self, kind: Kind, x: f32, y: f32) -> Option<u16> {
        if self.nodes.len() >= 32 || kind == Output && self.output().is_some() {
            return None;
        }
        let id = self
            .nodes
            .iter()
            .map(|n| n.id)
            .max()
            .unwrap_or(0)
            .checked_add(1)?;
        self.nodes.push(Node {
            id,
            x,
            y,
            kind,
            params: kind.controls().iter().map(|d| d.3).collect(),
            bypass: false,
            sync_host: false,
        });
        Some(id)
    }
    pub fn remove(&mut self, id: u16) {
        if self.output() == Some(id) {
            return;
        }
        self.nodes.retain(|n| n.id != id);
        self.wires.retain(|w| w.src != id && w.dst != id);
        self.param_mods.retain(|w| w.src != id && w.dst != id);
        if self.display_node == Some(id) {
            self.display_node = None;
        }
    }
    pub fn order(&self) -> Option<[usize; 32]> {
        if self.nodes.len() > 32 || self.wires.len() > 64 || self.param_mods.len() > 32 {
            return None;
        }
        let mut edges = [0u32; 32];
        let mut order = [0; 32];
        let idx = |id| self.nodes.iter().position(|n| n.id == id);
        for (s, d) in self
            .wires
            .iter()
            .map(|w| (w.src, w.dst))
            .chain(self.param_mods.iter().map(|m| (m.src, m.dst)))
        {
            edges[idx(s)?] |= 1 << idx(d)?;
        }
        (zs_order(&edges, self.nodes.len(), &mut order) == self.nodes.len()).then_some(order)
    }
    pub fn valid(&self) -> bool {
        self.order().is_some()
            && self.nodes.iter().enumerate().all(|(i, n)| {
                n.id > 0
                    && n.x.is_finite()
                    && n.y.is_finite()
                    && n.params.len() == n.kind.controls().len()
                    && n.params
                        .iter()
                        .zip(n.kind.controls())
                        .all(|(v, d)| v.is_finite() && *v >= d.1 && *v <= d.2)
                    && !self.nodes[..i]
                        .iter()
                        .any(|p| p.id == n.id || p.kind == Output && n.kind == Output)
            })
            && self.wires.iter().enumerate().all(|(i, w)| {
                let a = self.get(w.src).unwrap().kind;
                let b = self.get(w.dst).unwrap().kind;
                a != Output
                    && a.signal() == b.signal()
                    && w.slot < b.inputs()
                    && !self.wires[..i]
                        .iter()
                        .any(|p| p.dst == w.dst && p.slot == w.slot)
            })
            && self.param_mods.iter().all(|m| {
                self.get(m.src).unwrap().kind.signal()
                    && m.param < self.get(m.dst).unwrap().params.len()
                    && m.amount.abs() <= 1.
            })
            && self
                .display_node
                .is_none_or(|id| self.get(id).is_some_and(|n| !n.kind.signal()))
    }
    pub fn connect(&mut self, src: u16, dst: u16, slot: usize) -> bool {
        let mut g = self.clone();
        g.wires.retain(|w| w.dst != dst || w.slot != slot);
        g.wires.push(Wire { src, dst, slot });
        if !g.valid() {
            return false;
        }
        *self = g;
        true
    }
    pub fn insert(&mut self, kind: Kind) -> Option<u16> {
        let out = self.output()?;
        let src = self.source(out, 0)?;
        let n = self.get(out)?;
        let mut g = self.clone();
        let id = g.add(kind, n.x, n.y)?;
        g.edit(out)?.x += 240.;
        if !g.connect(src, id, 0) || !g.connect(id, out, 0) {
            return None;
        }
        *self = g;
        Some(id)
    }
}
#[derive(Default)]
pub struct Signals {
    values: HashMap<u16, f32>,
    phases: HashMap<u16, f32>,
    pub history: HashMap<u16, [f32; 64]>,
    clock: f64,
}
impl Signals {
    pub fn value(&self, id: u16) -> f32 {
        self.values.get(&id).copied().unwrap_or_default()
    }
    pub fn params(&self, g: &Graph, n: &Node) -> [f32; 8] {
        let mut p = [0.; 8];
        for m in g.param_mods.iter().filter(|m| m.enabled && m.dst == n.id) {
            let v = self.value(m.src);
            let (_, lo, hi, _) = n.kind.controls()[m.param];
            p[m.param] += if m.invert { 1. - v } else { v } * m.amount * (hi - lo);
        }
        for (i, (_, lo, hi, _)) in n.kind.controls().iter().enumerate() {
            p[i] = (p[i] + n.params[i]).clamp(*lo, *hi);
        }
        p
    }
    pub fn update(&mut self, g: &Graph, order: &[usize], channels: &[f32; 11], dt: f32) {
        let dt = dt.clamp(0., 0.1);
        self.clock += f64::from(dt) * 30.;
        let steps = self.clock as usize;
        self.clock -= steps as f64;
        self.values.clear();
        self.phases
            .retain(|id, _| g.get(*id).is_some_and(|n| n.kind == SigLfo));
        self.history
            .retain(|id, _| g.get(*id).is_some_and(|n| n.kind.signal()));
        for &i in order {
            let n = &g.nodes[i];
            if !n.kind.signal() {
                continue;
            }
            let p = self.params(g, n);
            let op = p[0].round() as usize;
            let v = if n.bypass {
                0.
            } else {
                match n.kind {
                    SigAudio => channels[op] * p[1] + p[2],
                    SigLfo => {
                        let phase = self.phases.entry(n.id).or_default();
                        let mut l = Lfo {
                            shape: op as u8,
                            rate: p[1],
                            phase: *phase,
                        };
                        let v = zs_lfo(&mut l, dt, p[3]);
                        *phase = l.phase;
                        v * p[2]
                    }
                    _ => {
                        let a = self.value(g.source(n.id, 0).unwrap_or(0));
                        let b = self.value(g.source(n.id, 1).unwrap_or(0));
                        let raw = match op {
                            0 => a + b,
                            1 => a * b,
                            2 => a.max(b),
                            3 => (a + b) * 0.5,
                            _ => 1. - a,
                        };
                        raw * p[1] + p[2]
                    }
                }
            }
            .clamp(0., 1.);
            self.values.insert(n.id, v);
            let h = self.history.entry(n.id).or_insert([0.; 64]);
            h.rotate_left(steps);
            h[64 - steps..].fill(v);
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn patches() {
        for i in 0..4 {
            let g = Graph::patch(i);
            assert!(g.valid());
            assert_eq!(
                g,
                serde_json::from_str(&serde_json::to_string(&g).unwrap()).unwrap()
            );
        }
    }
    #[test]
    fn atomic_connections() {
        let mut g = Graph::patch(0);
        let id = g.insert(FxGlow).unwrap();
        let before = g.clone();
        assert!(!g.connect(id, id, 0));
        assert!(!g.connect(1, id, 0));
        assert_eq!(before, g);
    }
}
