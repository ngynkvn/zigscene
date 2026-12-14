use super::*;
use schema::{Kind::*, SETTINGS};
use state::{CHANNELS, Route, SHAPES, SOURCES, boolean};
use visual::hsv;

const TABS: [&str; 4] = ["Layers   1", "Looks   2", "Audio   3", "Settings   4"];
const LAYERS: [(&str, &str); 6] = [
    ("scene.wave_lines", "Waveform lines"),
    ("scene.wave_bars", "Waveform bars"),
    ("scene.spectrum", "Spectrum"),
    ("scene.bubble", "3D bubble"),
    ("scene.halo", "Frequency halo"),
    ("marbling.enabled", "Marbling"),
];
const GROUPS: [(&str, &str); 10] = [
    ("wave_lines.", "Waveform lines"),
    ("wave_bars.", "Waveform bars"),
    ("spectrum.", "Spectrum"),
    ("bubble.", "3D bubble"),
    ("halo.", "Frequency halo"),
    ("marbling.", "Marbling"),
    ("shader.", "Post FX"),
    ("audio.", "Wave smoothing"),
    ("motion.", "Motion response"),
    ("signals.", "Signals & modulation"),
];
const COMMANDS: [&str; 10] = [
    "Open audio  /  Ctrl+O",
    "Open Lua scene",
    "Capture audio  /  M",
    "Save look  /  Ctrl+S",
    "Find layer parameter",
    "Switch patch",
    "Add operator",
    "Insert effect",
    "Reset camera",
    "Present  /  F11",
];
impl App {
    pub fn editor(&mut self, l: Layout) {
        self.ui.blocked = self.menu.is_some();
        fill(Rect(0., 0., l.w, 40.), gray(49));
        for (i, h) in [8., 16., 23., 12., 6.].into_iter().enumerate() {
            fill(Rect(17. + i as f32 * 4., 20. - h / 2., 2., h), GREEN);
        }
        self.ui
            .label(Rect(46., 0., 76., 40.), "zigscene", 13., TEXT, false);
        let tw = ((l.w - 225.) / 5.).clamp(74., 94.);
        if self
            .ui
            .button(Rect(130., 6., tw, 28.), "Network   N", self.net.open)
        {
            self.net.open = !self.net.open;
            self.net.fit = true;
        }
        for (i, t) in TABS.into_iter().enumerate() {
            let rect = Rect(130. + (i + 1) as f32 * tw, 6., tw, 28.);
            if i + 1 != self.tab && !self.ui.hover(rect) {
                self.ui.label(rect, t, 12., MUTED, true)
            } else if self.ui.button(rect, t, i + 1 == self.tab) {
                self.switch_tab(i + 1)
            }
        }
        if l.w > 800.
            && self
                .ui
                .button(Rect(l.w - 228., 7., 133., 26.), "Commands    Ctrl+K", false)
        {
            self.open_menu(Menu::Commands)
        }
        if self
            .ui
            .button(Rect(l.w - 87., 7., 78., 26.), "Panel    H", l.panel > 0.)
        {
            self.switch_tab(if self.tab == 0 {
                self.previous_tab
            } else {
                self.tab
            })
        }
        if self.welcome {
            self.welcome(l)
        }
        if let Some(m) = self.net.draw(
            &mut self.ui,
            &mut self.studio.graph,
            &self.renderer,
            l.graph,
        ) {
            self.open_menu(m)
        }
        if l.panel > 0. {
            self.panel(l)
        }
        self.player_bar(l);
        if self.diagnostics || self.studio.v["interface.show_fps"] != 0. {
            let r = Rect(
                l.canvas.0 + 8.,
                l.canvas.1 + 8.,
                l.canvas.2.min(208.) - 16.,
                if self.diagnostics { 92. } else { 22. },
            );
            round(r, 5., Color(12, 15, 18, 214));
            let fps = unsafe { GetFPS() };
            self.ui.text(
                Rect(r.0 + 6., r.1, r.2 - 10., 22.),
                &format!("{fps} FPS    {:.2} ms", unsafe { GetFrameTime() } * 1000.),
                GREEN,
            );
            if self.diagnostics {
                for (i, txt) in [
                    format!(
                        "RMS {:.4}    peak {:.3}",
                        self.engine.a.rms, self.engine.a.peak
                    ),
                    format!(
                        "Bands  {:.2}   {:.2}   {:.2}",
                        self.engine.a.bands[0], self.engine.a.bands[1], self.engine.a.bands[2]
                    ),
                    format!(
                        "{} operators    {} textures",
                        self.studio.graph.nodes.len(),
                        self.renderer.textures.len()
                    ),
                ]
                .iter()
                .enumerate()
                {
                    self.ui.text(
                        Rect(r.0 + 6., r.1 + 22. * (i + 1) as f32, r.2 - 8., 20.),
                        txt,
                        TEXT,
                    )
                }
            }
            if self.ui.click && self.ui.hover(r) {
                self.diagnostics = !self.diagnostics
            }
        }
        if let Some(m) = self.menu {
            self.ui.blocked = false;
            self.modal(l, m)
        }
    }
    fn panel(&mut self, l: Layout) {
        let width = l.panel;
        let max_height = self.studio.v["interface.panel_height"];
        let height = if max_height > 0. {
            l.canvas.3.min(max_height.max(120.))
        } else {
            l.canvas.3
        };
        let area = Rect(0., 40., width, height);
        fill(area, gray(48));
        let handle = Rect(width - 5., 40., 9., area.3);
        if self.ui.click && self.ui.hover(handle) {
            self.resize = true
        }
        if !self.ui.held {
            self.resize = false
        }
        if self.resize {
            self.studio.v["interface.panel_width"] = self.ui.mouse.0.clamp(240., l.w * 0.62);
            self.net.fit = true;
        }
        let w = width - 24.;
        let view = Rect(0., 75., width, area.3 - 35.);
        fill(Rect(0., 40., width, 34.), gray(40));
        self.ui.text(
            Rect(12., 40., w, 34.),
            [
                "",
                "Layers & inspector",
                "Looks & live cues",
                "Audio devices & queue",
                "Settings",
            ][self.tab],
            TEXT,
        );
        if self.ui.hover(area) {
            self.scroll = (self.scroll - self.ui.wheel * 42.).clamp(0., self.scroll_limit);
        }
        if key(266) {
            self.scroll = (self.scroll - view.3 * 0.8).max(0.)
        }
        if key(267) {
            self.scroll = (self.scroll + view.3 * 0.8).min(self.scroll_limit)
        }
        self.ui.clip(view);
        let mut y = 83. - self.scroll;
        match self.tab {
            1 => self.layers(w, &mut y),
            2 => self.looks(w, &mut y),
            3 => self.devices(w, &mut y),
            4 => self.settings(w, &mut y),
            _ => {}
        }
        self.ui.end_clip();
        self.scroll_limit = (y + 12. + self.scroll - view.1 - view.3).max(0.);
        self.scroll = self.scroll.min(self.scroll_limit);
        if self.scroll_limit > 0. {
            let h = view.3 * view.3 / (view.3 + self.scroll_limit);
            fill(
                Rect(
                    width - 5.,
                    view.1 + (view.3 - h) * self.scroll / self.scroll_limit,
                    3.,
                    h,
                ),
                gray(112),
            );
        }
        if self.resize || self.ui.hover(handle) {
            fill(Rect(width - 2., 40., 2., area.3), GREEN)
        }
    }
    fn title(&self, w: f32, y: &mut f32, label: &str) {
        self.ui.text(Rect(12., *y, w, 27.), label, GREEN);
        *y += 30.;
    }
    fn layers(&mut self, w: f32, y: &mut f32) {
        if !self.script.name.is_empty() || !self.script.error.is_empty() {
            self.title(w, y, &format!("Lua   {}", self.script.name));
            if self
                .ui
                .button(Rect(12., *y, w * 0.34, 23.), "Reload   F5", false)
                && let Err(e) = self.script.load(&mut self.studio, true)
            {
                self.script.error = e
            }
            if self.ui.button(
                Rect(16. + w * 0.34, *y, w * 0.32, 23.),
                "Auto",
                !self.script.paused,
            ) {
                self.script.paused = !self.script.paused;
            }
            if self.ui.button(
                Rect(20. + w * 0.66, *y, w * 0.34 - 8., 23.),
                "Unload",
                false,
            ) {
                self.load_script(String::new(), None)
            }
            *y += 30.;
            for ((label, lo, hi, d), v) in self.script.controls.iter().zip(&mut self.studio.params)
            {
                self.ui
                    .slider(Rect(12., *y, w, 24.), label, &mut v.value, *lo, *hi, *d);
                *y += 29.;
            }
            if !self.script.log.is_empty() {
                self.ui.text(Rect(12., *y, w, 24.), &self.script.log, MUTED);
                *y += 27.;
            }
        }
        self.title(w, y, "Scene stack");
        for (i, (k, name)) in LAYERS.iter().enumerate() {
            let on = self.studio.v[k] != 0.;
            if self
                .ui
                .button(Rect(12., *y, 44., 24.), if on { "On" } else { "Off" }, on)
            {
                self.studio.v[k] = (!on) as u8 as f32;
            }
            if self
                .ui
                .button(Rect(61., *y, w - 93., 24.), name, self.expanded == i)
            {
                self.expanded = i;
                self.filter.clear();
            }
            if self.ui.button(Rect(w - 27., *y, 39., 24.), "Solo", false) {
                for (j, (key, _)) in LAYERS.iter().enumerate() {
                    self.studio.v[key] = (i == j) as u8 as f32;
                }
            }
            *y += 29.;
        }
        for (i, (_, name)) in GROUPS.iter().enumerate().skip(6) {
            if self
                .ui
                .button(Rect(12., *y, w, 24.), name, self.expanded == i)
            {
                self.expanded = i;
                self.filter.clear();
            }
            *y += 28.;
        }
        let label = if self.filter.is_empty() {
            "Search parameters..."
        } else {
            &self.filter
        };
        if self.ui.button(Rect(12., *y, w - 34., 24.), label, false) {
            self.open_menu(Menu::Search)
        }
        if self.ui.button(Rect(w - 18., *y, 30., 24.), "x", false) {
            self.filter.clear();
        }
        *y += 31.;
        if self.expanded == 9 && self.filter.is_empty() {
            self.signal_controls(w, y);
            return;
        }
        self.title(
            w,
            y,
            if self.filter.is_empty() {
                GROUPS[self.expanded].1
            } else {
                "Results"
            },
        );
        for (i, &(name, lo, hi, d)) in SETTINGS.iter().enumerate() {
            if !state::visual(name) || boolean(name) {
                continue;
            }
            if self.filter.is_empty() {
                if !name.starts_with(GROUPS[self.expanded].0) {
                    continue;
                }
            } else if !name.replace('_', " ").contains(&self.filter) && !name.contains(&self.filter)
            {
                continue;
            }
            let setting = name.split_once('.').unwrap().1.replace('_', " ");
            let label = if self.filter.is_empty() {
                setting.as_str()
            } else {
                name
            };
            let width = if name.ends_with(".h") { w - 32. } else { w };
            self.ui.slider(
                Rect(12., *y, width, 24.),
                label,
                &mut self.studio.v.0[i],
                lo,
                hi,
                d,
            );
            if name.ends_with(".h") {
                let sw = Rect(16. + width, *y, 26., 24.);
                fill(sw, hsv(self.studio.v.color(name)));
                if self.ui.hover(sw) && self.ui.click {
                    self.selected_color = Some(i)
                }
            }
            *y += 29.;
        }
        if let Some(idx) = self.selected_color {
            self.title(w, y, "Swatches   /   right-click to save");
            for i in 0..8 {
                let sw = Rect(12. + i as f32 * w / 8., *y, w / 8. - 3., 23.);
                fill(sw, hsv(self.library.swatches[i]));
                if self.ui.hover(sw) && self.ui.click {
                    self.studio.v.0[idx..idx + 3].copy_from_slice(&self.library.swatches[i]);
                }
                if self.ui.hover(sw) && self.ui.right {
                    self.library.swatches[i].copy_from_slice(&self.studio.v.0[idx..idx + 3]);
                    self.save_library();
                }
            }
            *y += 30.;
        }
    }
    fn signal_controls(&mut self, w: f32, y: &mut f32) {
        self.title(w, y, "Live signals");
        for (ch, v) in CHANNELS.iter().zip(self.engine.channels) {
            fill(Rect(12., *y, w * v, 17.), Color(37, 81, 75, 255));
            self.ui.text(Rect(16., *y, w, 17.), ch, TEXT);
            *y += 20.;
        }
        for (i, o) in self.studio.osc.iter_mut().enumerate() {
            if self.ui.button(
                Rect(12., *y, 92., 24.),
                &format!("LFO {}  {}", i + 1, o.shape),
                false,
            ) {
                cycle(&mut o.shape, &SHAPES)
            }
            self.ui.slider(
                Rect(109., *y, w - 97., 24.),
                "Rate",
                &mut o.rate_hz,
                0.05,
                8.,
                0.5,
            );
            *y += 29.;
        }
        for (i, e) in self.studio.env.iter_mut().enumerate() {
            if self.ui.button(
                Rect(12., *y, w, 24.),
                &format!("Envelope {}   {}", i + 1, e.source),
                false,
            ) {
                cycle(&mut e.source, &SOURCES)
            }
            *y += 29.;
            for (label, v, min, max, reset) in [
                ("Gain", &mut e.gain, 0.2, 6., 1.6),
                ("Attack", &mut e.attack, 0.005, 0.5, 0.02),
                ("Release", &mut e.release, 0.02, 1.5, 0.22),
            ] {
                self.ui
                    .slider(Rect(12., *y, w, 24.), label, v, min, max, reset);
                *y += 29.;
            }
        }
        self.title(w, y, "Modulation routes");
        if self.ui.button(Rect(12., *y, w, 24.), "+ Add route", false)
            && self.studio.routes.len() < 32
        {
            self.studio.routes.push(Route {
                channel: "audio.bass".into(),
                target: "halo.radius".into(),
                amount: 0.25,
                invert: false,
                enabled: true,
            })
        }
        *y += 30.;
        let targets: Vec<_> = SETTINGS
            .iter()
            .map(|d| d.0)
            .filter(|k| state::visual(k) && !boolean(k))
            .collect();
        let mut remove = None;
        for (i, r) in self.studio.routes.iter_mut().enumerate() {
            if self
                .ui
                .button(Rect(12., *y, w * 0.32, 24.), &r.channel, false)
            {
                cycle(&mut r.channel, &CHANNELS)
            }
            if self.ui.button(
                Rect(16. + w * 0.32, *y, w * 0.68 - 4., 24.),
                &r.target,
                false,
            ) {
                cycle(&mut r.target, &targets)
            }
            *y += 28.;
            self.ui.slider(
                Rect(12., *y, w, 24.),
                "Amount",
                &mut r.amount,
                -1.,
                1.,
                0.25,
            );
            *y += 28.;
            if self.ui.button(Rect(12., *y, 62., 23.), "Active", r.enabled) {
                r.enabled = !r.enabled
            }
            if self.ui.button(Rect(79., *y, 64., 23.), "Invert", r.invert) {
                r.invert = !r.invert
            }
            if self
                .ui
                .button(Rect(148., *y, w - 136., 23.), "Remove", false)
            {
                remove = Some(i)
            }
            *y += 31.;
        }
        if let Some(i) = remove {
            self.studio.routes.remove(i);
        }
    }
    fn looks(&mut self, w: f32, y: &mut f32) {
        self.title(w, y, "Starter looks");
        for (i, label) in ["Calm", "Pulse", "Bubble Sculpture"].iter().enumerate() {
            if self.ui.button(Rect(12., *y, w, 25.), label, false) {
                self.script = Script::default();
                let mut s = Studio {
                    v: self.studio.v.clone(),
                    ..Default::default()
                };
                s.v.look(i);
                self.studio = s;
                self.welcome = false;
                self.net.fit = true;
            }
            *y += 29.;
        }
        self.title(w, y, "Modular TOP patches");
        for (i, name) in PATCHES.iter().enumerate() {
            if self.ui.button(Rect(12., *y, w, 25.), name, false) {
                self.patch(i)
            }
            *y += 29.;
        }
        self.title(w, y, "Lua scenes");
        for (i, name) in ["Electric palette", "Spectral orbit", "Orbital sculpture"]
            .iter()
            .enumerate()
        {
            if self.ui.button(Rect(12., *y, w, 25.), name, false) {
                self.load_script(String::new(), Some(lua::EXAMPLES[i].into()));
            }
            *y += 29.;
        }
        if self
            .ui
            .button(Rect(12., *y, w, 25.), "Open Lua file", false)
        {
            self.browse(true)
        }
        *y += 30.;
        self.title(w, y, "Saved looks");
        if self
            .ui
            .button(Rect(12., *y, w, 25.), "Save as...    Ctrl+S", false)
        {
            self.open_menu(Menu::Save)
        }
        *y += 30.;
        for i in 0..self.library.presets.len() {
            if self.ui.button(
                Rect(12., *y, w, 24.),
                &self.library.presets[i].name,
                self.selected_preset == Some(i),
            ) {
                self.preset(i)
            }
            *y += 28.;
        }
        if let Some(i) = self.selected_preset {
            if self
                .ui
                .button(Rect(12., *y, w / 3. - 3., 24.), "Update", false)
            {
                let name = self.library.presets[i].name.clone();
                self.library.presets[i] = self.studio.preset(name);
                self.save_library()
            }
            if self
                .ui
                .button(Rect(12. + w / 3., *y, w / 3. - 3., 24.), "Duplicate", false)
            {
                self.open_menu(Menu::Duplicate(i));
                self.query = format!("{} copy", self.library.presets[i].name);
            }
            if self
                .ui
                .button(Rect(12. + 2. * w / 3., *y, w / 3., 24.), "Delete", false)
            {
                self.open_menu(Menu::Delete(i))
            }
            *y += 30.;
        }
        self.title(w, y, "Live cues   /   F1 - F4");
        for i in 0..4 {
            let name = self.library.cues[i].as_deref().unwrap_or("Unassigned");
            if self.ui.button(
                Rect(12., *y, w - 74., 24.),
                &format!("F{}   {name}", i + 1),
                false,
            ) {
                self.cue(i)
            }
            if self.ui.button(Rect(w - 58., *y, 70., 24.), "Assign", false) {
                self.library.cues[i] = self
                    .selected_preset
                    .map(|x| self.library.presets[x].name.clone());
                self.save_library();
            }
            *y += 29.;
        }
    }
    fn devices(&mut self, w: f32, y: &mut f32) {
        self.ui.slider(
            Rect(12., *y, w, 25.),
            "Master volume",
            &mut self.studio.v["audio.volume"],
            0.,
            1.,
            0.4,
        );
        *y += 32.;
        self.title(w, y, "Live capture");
        for (i, label) in ["Input", "System audio"].iter().enumerate() {
            if self.ui.button(
                Rect(12. + i as f32 * w / 2., *y, w / 2. - 3., 25.),
                label,
                self.player.mode == i as i32,
            ) {
                self.player.refresh(i as i32)
            }
        }
        *y += 30.;
        for i in -1..self.player.devices.len() as i32 {
            let label = if i < 0 {
                "Automatic"
            } else {
                &self.player.devices[i as usize]
            };
            if self
                .ui
                .button(Rect(12., *y, w, 23.), label, self.player.device == i)
            {
                self.player.select(i)
            }
            *y += 27.;
        }
        if self
            .ui
            .button(Rect(12., *y, w / 2. - 2., 25.), "Refresh", false)
        {
            self.player.refresh(self.player.mode)
        }
        if self.ui.button(
            Rect(14. + w / 2., *y, w / 2. - 2., 25.),
            if self.player.capturing {
                "Stop capture"
            } else {
                "Capture"
            },
            self.player.capturing,
        ) {
            self.capture()
        }
        *y += 32.;
        self.title(w, y, "Track queue   /   Shift + drop to add");
        for i in 0..self.player.queue.len() {
            let path = self.player.queue[i]
                .file_name()
                .unwrap_or_default()
                .to_string_lossy();
            if self
                .ui
                .button(Rect(12., *y, w - 85., 24.), &path, self.player.index == i)
            {
                self.player.jump(i)
            }
            if i > 0 && self.ui.button(Rect(w - 69., *y, 25., 24.), "Up", false) {
                self.player.swap(i, i - 1)
            }
            if i + 1 < self.player.queue.len()
                && self.ui.button(Rect(w - 41., *y, 25., 24.), "Dn", false)
            {
                self.player.swap(i, i + 1)
            }
            if self.ui.button(Rect(w - 13., *y, 25., 24.), "x", false) {
                self.player.remove(i);
                break;
            }
            *y += 29.;
        }
    }
    fn settings(&mut self, w: f32, y: &mut f32) {
        self.title(w, y, "Window and interface");
        for &(name, lo, hi, d) in SETTINGS
            .iter()
            .filter(|d| d.0.starts_with("interface.") || d.0.starts_with("window."))
        {
            let label = name.split_once('.').unwrap().1.replace('_', " ");
            let v = &mut self.studio.v[name];
            if boolean(name) {
                if self.ui.button(Rect(12., *y, w, 26.), &label, *v != 0.) {
                    *v = 1. - *v
                }
            } else {
                self.ui.slider(Rect(12., *y, w, 26.), &label, v, lo, hi, d);
            }
            *y += 32.;
        }
        if self.ui.button(Rect(12., *y, w, 25.), "Reset camera", false) {
            self.view = View::default()
        }
        *y += 32.;
        if self
            .ui
            .button(Rect(12., *y, w, 25.), "Reset settings", false)
        {
            self.studio = Studio::default();
            self.script = Script::default();
            self.net = Network::new(true);
            self.view = View::default()
        }
        *y += 32.;
        self.ui.text(
            Rect(12., *y, w, 22.),
            "Right-click any slider to restore its default.",
            MUTED,
        );
        *y += 28.;
    }
}
fn cycle(value: &mut String, choices: &[&str]) {
    let i = choices.iter().position(|v| v == value).unwrap_or(0);
    *value = choices[(i + 1) % choices.len()].into()
}
impl App {
    fn modal(&mut self, l: Layout, m: Menu) {
        if key(256) {
            self.menu = None;
            return;
        }
        if let Menu::Delete(i) = m {
            let x = (l.w - 390.) / 2.;
            let y = (l.h - 130.) / 2.;
            fill(Rect(0., 0., l.w, l.h), Color(0, 0, 0, 130));
            round(Rect(x, y, 390., 130.), 7., gray(52));
            self.ui.text(
                Rect(x + 15., y + 10., 360., 27.),
                "Delete this saved look and its cue assignments?",
                TEXT,
            );
            self.ui.text(
                Rect(x + 15., y + 39., 360., 25.),
                &self.library.presets[i].name,
                AMBER,
            );
            if self
                .ui
                .button(Rect(x + 15., y + 82., 175., 30.), "Cancel   Esc", true)
            {
                self.menu = None
            }
            if self
                .ui
                .button(Rect(x + 200., y + 82., 175., 30.), "Delete look", false)
            {
                let name = self.library.presets.remove(i).name;
                for cue in &mut self.library.cues {
                    if cue.as_deref() == Some(&name) {
                        *cue = None
                    }
                }
                self.selected_preset = None;
                self.menu = None;
                self.save_library();
            }
            return;
        }
        let before = self.query.len();
        if key(259) {
            self.query.pop();
        }
        if cmd() && hit('V') {
            let p = unsafe { GetClipboardText() };
            if !p.is_null() {
                for c in unsafe { CStr::from_ptr(p) }
                    .to_string_lossy()
                    .chars()
                    .filter(|c| !c.is_control())
                {
                    if self.query.len() + c.len_utf8() > 1024 {
                        break;
                    }
                    self.query.push(c);
                }
            }
        }
        loop {
            let ch = unsafe { GetCharPressed() };
            if ch == 0 {
                break;
            }
            if !cmd()
                && let Some(c) = char::from_u32(ch as u32)
                && !c.is_control()
                && self.query.len() < 1024
            {
                self.query.push(c)
            }
        }
        let add = matches!(m, Menu::Add | Menu::Effects);
        let list: Vec<_> = match m {
            Menu::Commands => COMMANDS.to_vec(),
            Menu::Patches => PATCHES.to_vec(),
            Menu::Add | Menu::Effects => Kind::ALL
                .iter()
                .filter(|&&k| k != Output && (m == Menu::Add || k.inputs() > 0 && !k.signal()))
                .map(|k| k.name())
                .collect(),
            _ => vec![],
        };
        let query = self.query.to_lowercase();
        let matches: Vec<_> = list
            .iter()
            .enumerate()
            .filter(|(_, s)| s.to_lowercase().contains(&query))
            .collect();
        if self.query.len() != before {
            self.choice = 0
        }
        if !matches.is_empty() {
            let delta = if key(264) || self.ui.wheel < 0. {
                1
            } else if key(265) || self.ui.wheel > 0. {
                matches.len() - 1
            } else {
                0
            };
            self.choice = (self.choice + delta) % matches.len();
        }
        let w = 430f32.min(l.w - 32.);
        let h = if list.is_empty() {
            154.
        } else {
            (128. + matches.len() as f32 * 28.).min(l.h - 40.)
        };
        let x = (l.w - w) * 0.5;
        let y = (l.h - h) * 0.5;
        let r = Rect(x, y, w, h);
        fill(Rect(0., 0., l.w, l.h), Color(0, 0, 0, 130));
        round(r, 7., gray(52));
        outline(r, gray(92));
        let title = match m {
            Menu::Add => "Add operator",
            Menu::Effects => "Insert effect before Output",
            Menu::Save => "Save look as",
            Menu::Duplicate(_) => "Duplicate look as",
            Menu::Delete(_) => unreachable!(),
            Menu::Commands => "Commands",
            Menu::Search => "Find parameter",
            Menu::Patches => "Switch patch",
            Menu::AudioPath => "Enter audio file path",
            Menu::ScenePath => "Enter Lua file path",
        };
        self.ui
            .label(Rect(x + 18., y + 8., w - 40., 32.), title, 16., TEXT, false);
        if self
            .ui
            .button(Rect(x + w - 40., y + 9., 28., 24.), "x", false)
        {
            self.menu = None;
            return;
        }
        fill(Rect(x + 16., y + 45., w - 32., 32.), gray(31));
        self.ui.text(
            Rect(x + 25., y + 45., w - 46., 32.),
            &format!("{}|", self.query),
            GREEN,
        );
        let mut choice = None;
        if !list.is_empty() && matches.is_empty() {
            self.ui
                .text(Rect(x + 18., y + 85., w - 32., 28.), "No matches", MUTED);
        }
        let rows = ((h - 100.) / 28.) as usize;
        let first = self.choice.saturating_sub(rows.saturating_sub(1));
        for (j, (idx, name)) in matches.iter().skip(first).enumerate() {
            if y + 86. + j as f32 * 28. + 26. > r.1 + r.3 {
                break;
            }
            if self.ui.button(
                Rect(x + 16., y + 86. + j as f32 * 28., w - 32., 24.),
                name,
                j + first == self.choice,
            ) || j + first == self.choice && key(257)
            {
                choice = Some(*idx);
            }
        }
        if list.is_empty()
            && (self.ui.button(
                Rect(x + 16., y + 95., w - 32., 32.),
                "Confirm    Enter",
                true,
            ) || key(257))
        {
            let text = self.query.trim().to_string();
            self.menu = None;
            match m {
                Menu::Save | Menu::Duplicate(_) if !text.is_empty() => {
                    if self.library.presets.iter().any(|p| p.name == text) {
                        self.message = "Name in use. Select the look and choose Update.".into()
                    } else if text.len() > 63 || self.library.presets.len() >= 24 {
                        self.message = "Use up to 63 bytes for the name and 24 looks.".into()
                    } else {
                        let item = if let Menu::Duplicate(i) = m {
                            let mut copy = self.library.presets[i].clone();
                            copy.name = text;
                            copy
                        } else {
                            self.studio.preset(text)
                        };
                        self.library.presets.push(item);
                        self.selected_preset = Some(self.library.presets.len() - 1);
                        self.save_library()
                    }
                }
                Menu::AudioPath | Menu::ScenePath => self.open_path(text, m == Menu::ScenePath),
                Menu::Search => {
                    self.tab = 1;
                    self.filter = text.to_lowercase();
                    self.scroll = 330.;
                }
                _ => {}
            }
        }
        if let Some(i) = choice {
            self.menu = None;
            if add {
                let k = *Kind::ALL.iter().find(|k| k.name() == list[i]).unwrap();
                let g = &mut self.studio.graph;
                let id = if m == Menu::Effects {
                    g.insert(k)
                } else {
                    let y = g.nodes.iter().map(|n| n.y).fold(0., f32::max) + 138.;
                    g.add(k, 60., y)
                };
                if id.is_none() {
                    self.message = "No room or no output connection.".into()
                }
                self.net.selection = id;
                self.net.inspector = true;
                self.net.open = true;
                self.net.fit = true;
            } else if m == Menu::Patches {
                self.patch(i)
            } else {
                match i {
                    0 => self.browse(false),
                    1 => self.browse(true),
                    2 => self.capture(),
                    3 => self.open_menu(Menu::Save),
                    4 => self.open_menu(Menu::Search),
                    5 => self.open_menu(Menu::Patches),
                    6 => self.open_menu(Menu::Add),
                    7 => self.open_menu(Menu::Effects),
                    8 => self.view = View::default(),
                    9 => self.performance(),
                    _ => {}
                }
            }
        }
    }
}
