use super::{graph::Mod, *};
#[derive(Default)]
pub struct Network {
    pub open: bool,
    pub split: bool,
    pub ratio: f32,
    pub selection: Option<u16>,
    pub inspector: bool,
    pub fit: bool,
    pub resizing: bool,
    viewport: Option<(f32, f32, f32)>,
    zoom: f32,
    offset: V,
    pan: bool,
    drag: Option<u16>,
    cable: Option<u16>,
    last_click: f64,
    mod_param: usize,
    inspected: Option<u16>,
    inspector_scroll: f32,
    inspector_limit: f32,
}
impl Network {
    pub fn new(open: bool) -> Self {
        Self {
            open,
            split: true,
            ratio: 0.36,
            fit: true,
            zoom: 1.,
            ..Default::default()
        }
    }
    pub fn cancel(&mut self) {
        self.pan = false;
        self.cable = None;
        self.drag = None;
        self.resizing = false
    }
    pub fn duplicate(&mut self, g: &mut Graph) {
        if let Some(n) = self.selection.and_then(|i| g.get(i)).cloned()
            && let Some(id) = g.add(n.kind, n.x + 32., n.y + 125.)
        {
            let copy = g.edit(id).unwrap();
            copy.params = n.params;
            copy.sync_host = n.sync_host;
            copy.bypass = n.bypass;
            self.selection = Some(id);
            self.fit = true;
        }
    }
    pub fn remove(&mut self, g: &mut Graph) {
        if let Some(id) = self.selection.take() {
            g.remove(id)
        }
    }
    pub fn zoom_by(&mut self, factor: f32, p: V) {
        let z = (self.zoom * factor).clamp(0.12, 2.5);
        self.offset = V(
            p.0 - (p.0 - self.offset.0) * z / self.zoom,
            p.1 - (p.1 - self.offset.1) * z / self.zoom,
        );
        self.zoom = z;
    }
    fn bounds(&self, n: &graph::Node) -> Rect {
        Rect(
            self.offset.0 + n.x * self.zoom,
            self.offset.1 + n.y * self.zoom,
            168. * self.zoom,
            100. * self.zoom,
        )
    }
    fn input(&self, n: &graph::Node, i: usize) -> V {
        let r = self.bounds(n);
        V(r.0, r.1 + (42. + 26. * i as f32) * self.zoom)
    }
    fn output(&self, n: &graph::Node) -> V {
        let r = self.bounds(n);
        V(r.0 + r.2, r.1 + 42. * self.zoom)
    }
    fn fit_graph(&mut self, g: &Graph, r: Rect) {
        if g.nodes.is_empty() {
            return;
        }
        let (mut left, mut top, mut right, mut bottom) = (f32::MAX, f32::MAX, f32::MIN, f32::MIN);
        for n in &g.nodes {
            left = left.min(n.x);
            top = top.min(n.y);
            right = right.max(n.x + 168.);
            bottom = bottom.max(n.y + 100.);
        }
        self.zoom = ((r.2 - 44.) / (right - left))
            .min((r.3 - 48.) / (bottom - top))
            .clamp(0.12, 1.5);
        let c = r.center();
        self.offset = V(
            c.0 - (left + right) * 0.5 * self.zoom,
            c.1 - (top + bottom) * 0.5 * self.zoom,
        );
        self.fit = false;
    }
    fn inspector(&mut self, ui: &mut Ui, g: &mut Graph, r: Rect) {
        if self.inspected != self.selection {
            self.inspector_scroll = 0.;
            self.inspected = self.selection
        }
        if ui.hover(r) {
            self.inspector_scroll =
                (self.inspector_scroll - ui.wheel * 36.).clamp(0., self.inspector_limit)
        }
        fill(r, gray(45));
        let mut y = r.1 + 8. - self.inspector_scroll;
        let x = r.0 + 9.;
        let w = r.2 - 18.;
        let Some(id) = self.selection else {
            ui.text(Rect(x, y, w, 24.), "Select a node to inspect it", MUTED);
            return;
        };
        let Some(n) = g.edit(id) else { return };
        ui.text(Rect(x, y, w, 24.), n.kind.name(), TEXT);
        y += 30.;
        if n.kind == Kind::Output {
            return;
        }
        if ui.button(Rect(x, y, 70., 24.), "Bypass", n.bypass) {
            n.bypass = !n.bypass
        }
        if ui.button(Rect(x + 75., y, w - 75., 24.), "Remove", false) {
            self.remove(g);
            return;
        }
        y += 32.;
        if n.sync_host && ui.button(Rect(x, y, w, 24.), "Linked to Layers - unlink", true) {
            n.sync_host = false
        }
        if n.sync_host {
            y += 30.
        }
        for (i, (label, lo, hi, default)) in n.kind.controls().iter().enumerate() {
            let slot = Rect(x, y, 20., 25.);
            if ui.button(slot, "+", self.mod_param == i) {
                self.mod_param = i
            }
            let names = n.kind.choices();
            if i == 0 && !names.is_empty() {
                let value = n.params[i].round() as usize;
                let middle = Rect(x + 48., y, w - 73., 25.);
                let back = ui.button(Rect(x + 23., y, 23., 25.), "<", false);
                let label_pressed = ui.button(middle, names[value], false);
                let forward =
                    ui.button(Rect(x + w - 23., y, 23., 25.), ">", false) || label_pressed;
                if ui.hover(middle) && ui.right {
                    n.params[i] = *default
                } else if back || forward {
                    n.params[i] =
                        ((value + if back { names.len() - 1 } else { 1 }) % names.len()) as f32;
                }
            } else if ui.slider(
                Rect(x + 23., y, w - 23., 25.),
                label,
                &mut n.params[i],
                *lo,
                *hi,
                *default,
            ) {
                n.sync_host = false
            }
            y += 30.;
        }
        if !n.kind.signal() {
            if ui.button(
                Rect(x, y, w, 25.),
                "Display this output",
                g.display_node == Some(id),
            ) {
                g.display_node = if g.display_node == Some(id) {
                    None
                } else {
                    Some(id)
                }
            }
            y += 31.;
        }
        if ui.button(Rect(x, y, w, 24.), "Duplicate   Ctrl+D", false) {
            self.duplicate(g);
            return;
        }
        y += 31.;
        if !g.get(id).unwrap().params.is_empty() {
            ui.text(Rect(x, y, w, 22.), "Route signal to selected +", MUTED);
            y += 24.;
            for i in 0..g.nodes.len() {
                let src = &g.nodes[i];
                if !src.kind.signal() || src.id == id {
                    continue;
                }
                let p = self.mod_param.min(g.get(id).unwrap().params.len() - 1);
                let src_id = src.id;
                let old = g
                    .param_mods
                    .iter()
                    .position(|m| m.src == src_id && m.dst == id && m.param == p);
                if ui.button(
                    Rect(x, y, w, 23.),
                    &format!("{} #{}", src.kind.name(), src_id),
                    old.is_some(),
                ) {
                    if let Some(i) = old {
                        g.param_mods.remove(i);
                    } else {
                        g.param_mods.push(Mod {
                            src: src_id,
                            dst: id,
                            param: p,
                            amount: 0.25,
                            invert: false,
                            enabled: true,
                        });
                        if !g.valid() {
                            g.param_mods.pop();
                        } else {
                            g.edit(id).unwrap().sync_host = false;
                        }
                    }
                }
                y += 26.;
                if let Some(m) = g
                    .param_mods
                    .iter_mut()
                    .find(|m| m.src == src_id && m.dst == id && m.param == p)
                {
                    ui.slider(
                        Rect(x, y, w - 50., 24.),
                        "Depth",
                        &mut m.amount,
                        -1.,
                        1.,
                        0.25,
                    );
                    if ui.button(Rect(x + w - 46., y, 46., 24.), "Invert", m.invert) {
                        m.invert = !m.invert
                    }
                    y += 29.;
                }
            }
        }
        self.inspector_limit = (y + 8. + self.inspector_scroll - r.1 - r.3).max(0.);
        self.inspector_scroll = self.inspector_scroll.min(self.inspector_limit);
        if self.inspector_limit > 0. {
            let h = r.3 * r.3 / (r.3 + self.inspector_limit);
            fill(
                Rect(
                    r.0 + r.2 - 4.,
                    r.1 + (r.3 - h) * self.inspector_scroll / self.inspector_limit,
                    3.,
                    h,
                ),
                gray(120),
            );
        }
    }
    pub fn draw(
        &mut self,
        ui: &mut Ui,
        g: &mut Graph,
        renderer: &Renderer,
        r: Rect,
    ) -> Option<Menu> {
        if !self.open {
            return None;
        }
        let p = ui.mouse;
        let handle = Rect(r.0 - 4., r.1, 8., r.3);
        if self.split && ui.click && ui.hover(handle) {
            self.resizing = true
        }
        if !ui.held {
            self.resizing = false
        }
        if self.resizing {
            self.ratio = ((p.0 - (r.0 - r.2 * self.ratio / (1. - self.ratio))) * (1. - self.ratio)
                / r.2)
                .clamp(0.2, 0.8);
            self.fit = true;
        }
        fill(
            r,
            if self.split {
                Color(22, 25, 29, 255)
            } else {
                Color(22, 25, 29, 224)
            },
        );
        fill(Rect(r.0, r.1, r.2, 34.), gray(40));
        let mut x = r.0 + 6.;
        let mut menu = None;
        for (name, w, m) in [
            ("+ Add", 56., Menu::Add),
            ("+ FX", 50., Menu::Effects),
            ("Patches", 68., Menu::Patches),
        ] {
            if x + w > r.0 + r.2 - 86. {
                break;
            }
            if ui.button(Rect(x, r.1 + 4., w, 26.), name, false) {
                menu = Some(m)
            }
            x += w + 5.;
        }
        if r.2 > 405. && ui.button(Rect(x, r.1 + 4., 43., 26.), "Fit", false) {
            self.fit = true
        }
        if r.2 > 510. {
            if ui.button(Rect(x + 48., r.1 + 4., 24., 26.), "-", false) {
                self.zoom_by(0.85, r.center())
            }
            ui.label(
                Rect(x + 73., r.1, 48., 34.),
                &format!("{:.0}%", self.zoom * 100.),
                12.,
                MUTED,
                true,
            );
            if ui.button(Rect(x + 121., r.1 + 4., 24., 26.), "+", false) {
                self.zoom_by(1.18, r.center())
            }
        }
        if r.2 > 354.
            && ui.button(
                Rect(r.0 + r.2 - 151., r.1 + 4., 63., 26.),
                "Split",
                self.split,
            )
        {
            self.split = !self.split;
            self.fit = true;
        }
        if ui.button(
            Rect(r.0 + r.2 - 82., r.1 + 4., 76., 26.),
            "Inspector",
            self.inspector,
        ) {
            self.inspector = !self.inspector;
            self.fit = true;
        }
        let iw = if self.inspector {
            (r.2 * 0.58).clamp(155., 234.).min(r.2)
        } else {
            0.
        };
        let area = Rect(r.0, r.1 + 34., r.2 - iw, r.3 - 34.);
        if iw > 0. {
            let bounds = Rect(r.0 + r.2 - iw, r.1 + 34., iw, area.3);
            ui.clip(bounds);
            self.inspector(ui, g, bounds);
            ui.end_clip();
        }
        let viewport = (area.0, area.2, area.3);
        if self.fit || self.viewport != Some(viewport) {
            self.viewport = Some(viewport);
            self.fit_graph(g, area)
        }
        ui.clip(area);
        let hover = ui.hover(area) && !self.resizing;
        if hover && ui.wheel != 0. {
            self.zoom_by(1.12f32.powf(ui.wheel), p);
        }
        let delta = unsafe { GetMouseDelta() };
        if ui.held {
            if self.pan {
                self.offset.0 += delta.0 / ui.scale;
                self.offset.1 += delta.1 / ui.scale;
            }
            if let Some(id) = self.drag
                && let Some(n) = g.edit(id)
            {
                n.x += delta.0 / ui.scale / self.zoom;
                n.y += delta.1 / ui.scale / self.zoom;
            }
        }
        let mut over = false;
        let mut connect = None;
        let mut disconnect = None;
        let mut toggle = None;
        for n in g.nodes.iter().rev() {
            let close = |a: V| (a.0 - p.0).hypot(a.1 - p.1) < 9.;
            if hover && n.kind != Kind::Output && close(self.output(n)) && ui.click {
                self.cable = Some(n.id);
                over = true;
                break;
            }
            for i in 0..n.kind.inputs() {
                if hover && close(self.input(n, i)) {
                    if ui.right {
                        disconnect = Some((n.id, i))
                    }
                    if ui.released
                        && let Some(src) = self.cable
                    {
                        connect = Some((src, n.id, i))
                    }
                    if ui.click
                        && let Some(src) = g.source(n.id, i)
                    {
                        self.cable = Some(src)
                    }
                    over = true;
                }
            }
            if over {
                break;
            }
            if hover && self.bounds(n).has(p) {
                over = true;
                if ui.click {
                    self.selection = Some(n.id);
                    self.mod_param = 0;
                    self.drag = Some(n.id);
                    let now = unsafe { GetTime() };
                    if now - self.last_click < 0.32 {
                        self.inspector = true;
                    }
                    self.last_click = now;
                }
                if ui.right && n.kind != Kind::Output {
                    toggle = Some(n.id)
                }
                break;
            }
        }
        if let Some((s, d, i)) = connect {
            g.connect(s, d, i);
        }
        if let Some((d, i)) = disconnect {
            g.wires.retain(|w| w.dst != d || w.slot != i)
        }
        if let Some(id) = toggle {
            let n = g.edit(id).unwrap();
            n.bypass = !n.bypass;
        }
        if hover && !over && ui.click {
            let now = unsafe { GetTime() };
            if now - self.last_click < 0.32 {
                menu = Some(Menu::Add)
            }
            self.last_click = now;
            self.pan = true;
            self.selection = None;
        }
        if !ui.held {
            self.pan = false;
            self.drag = None;
            self.cable = None;
        }
        let grid = (36. * self.zoom).clamp(14., 40.);
        let mut y = area.1 + (self.offset.1 - area.1).rem_euclid(grid);
        while y < area.1 + area.3 {
            let mut x = area.0 + (self.offset.0 - area.0).rem_euclid(grid);
            while x < area.0 + area.2 {
                fill(Rect(x, y, 1., 1.), gray(57));
                x += grid
            }
            y += grid;
        }
        for w in &g.wires {
            let a = g.get(w.src).unwrap();
            let b = g.get(w.dst).unwrap();
            bezier(self.output(a), self.input(b, w.slot), color(a.kind))
        }
        for m in &g.param_mods {
            let r = self.bounds(g.get(m.dst).unwrap());
            bezier(
                self.output(g.get(m.src).unwrap()),
                V(r.0 + r.2 * 0.5, r.1),
                GREEN,
            );
        }
        if let Some(src) = self.cable.and_then(|i| g.get(i)) {
            bezier(self.output(src), p, color(src.kind))
        }
        for n in &g.nodes {
            let z = self.zoom;
            let r = self.bounds(n);
            let c = color(n.kind);
            fill(r, gray(30));
            fill(Rect(r.0, r.1, r.2, 23. * z), Color(c.0, c.1, c.2, 58));
            outline(
                r,
                if self.selection == Some(n.id) {
                    WHITE
                } else if n.bypass {
                    MUTED
                } else {
                    c
                },
            );
            let txt = if n.bypass {
                "Bypassed"
            } else if n.kind.signal() {
                // Use the effective channel, including modulation.
                let value = renderer.signals.params(g, n)[0].round() as usize;
                n.kind.choices()[value]
            } else {
                n.kind.name()
            };
            ui.label(
                Rect(r.0 + 5. * z, r.1, r.2 - 10. * z, 23. * z),
                txt,
                (12. * z).clamp(7., 15.),
                TEXT,
                false,
            );
            let preview = Rect(r.0 + 10. * z, r.1 + 28. * z, r.2 - 20. * z, 63. * z);
            if let Some(t) = renderer.textures.get(&n.id) {
                unsafe { BeginBlendMode(5) }
                super::render::quad(*t, preview);
                unsafe { EndBlendMode() }
            }
            if let Some(h) = renderer.signals.history.get(&n.id) {
                let pt = |i: usize| {
                    V(
                        preview.0 + preview.2 * i as f32 / 63.,
                        preview.1 + preview.3 * (1. - h[i]),
                    )
                };
                for j in 1..64 {
                    line(pt(j - 1), pt(j), 1.4, GREEN)
                }
                ui.label(
                    preview,
                    &format!("{:.2}", renderer.signals.value(n.id)),
                    10.,
                    GREEN,
                    false,
                )
            }
            for i in 0..n.kind.inputs() {
                dot(self.input(n, i), 4.5, c)
            }
            if n.kind != Kind::Output {
                dot(self.output(n), 5., c)
            }
            if g.display_node == Some(n.id) {
                dot(V(r.0 + r.2 - 9., r.1 + 7.), 3., BLUE)
            }
        }
        ui.end_clip();
        if self.split {
            fill(
                Rect(r.0 - 2., r.center().1 - 18., 4., 36.),
                if ui.hover(handle) { GREEN } else { gray(102) },
            )
        }
        menu
    }
}
fn color(k: Kind) -> Color {
    if k.signal() {
        GREEN
    } else if k == Kind::Output {
        TEXT
    } else if k.inputs() == 0 {
        BLUE
    } else {
        AMBER
    }
}
