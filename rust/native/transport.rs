use super::*;
use preview::Bin;
impl App {
    pub fn repeat(&mut self) {
        self.player.repeat = (self.player.repeat + 1) % 3;
        self.player.looping()
    }
    pub fn loop_step(&mut self, clear: bool) {
        if clear {
            self.player.range = Default::default()
        } else {
            self.player
                .range
                .step(self.player.played, self.player.length)
        }
        self.player.looping()
    }
    pub fn capture(&mut self) {
        self.player.toggle_capture();
        if self.player.capturing {
            self.welcome = false
        } else if !self.player.notice.is_empty() {
            self.welcome = false;
            if self.tab != 3 {
                self.switch_tab(3)
            }
        }
    }
    pub fn welcome(&mut self, l: Layout) {
        let c = l.canvas.center();
        let w = (l.canvas.2 - 24.).clamp(170., 362.);
        let x = c.0 - w / 2.;
        let y = c.1 - 107.;
        round(Rect(x, y + 6., w, 216.), 8., Color(0, 0, 0, 100));
        round(Rect(x, y, w, 216.), 8., gray(52));
        self.ui.label(
            Rect(x, y + 24., w, 32.),
            "Bring your scene to life",
            18.,
            TEXT,
            true,
        );
        self.ui.label(
            Rect(x, y + 55., w, 24.),
            "Open a track or capture live audio.",
            12.,
            MUTED,
            true,
        );
        let a = Rect(x + 26., y + 90., w - 52., 34.);
        let b = Rect(a.0, y + 132., a.2, 34.);
        round(
            a,
            17.,
            if self.ui.hover(a) {
                Color(155, 240, 218, 255)
            } else {
                GREEN
            },
        );
        self.ui.label(a, "Open audio", 13., gray(30), true);
        round(b, 17., MUTED);
        round(
            Rect(b.0 + 1., b.1 + 1., b.2 - 2., 32.),
            16.,
            if self.ui.hover(b) { gray(72) } else { gray(52) },
        );
        self.ui.label(b, "Capture system audio", 12., TEXT, true);
        self.ui.label(
            Rect(x, y + 179., w, 24.),
            "Drop an MP3, WAV, OGG or FLAC file here",
            11.,
            MUTED,
            true,
        );
        let close = Rect(x + w - 32., y + 4., 28., 28.);
        self.ui.label(close, "x", 16., TEXT, true);
        if self.ui.click {
            if self.ui.hover(close) {
                self.welcome = false
            }
            if self.ui.hover(a) {
                self.browse(false)
            }
            if self.ui.hover(b) {
                self.player.refresh(1);
                self.player.select(-1);
                self.capture()
            }
        }
    }
    pub fn player_bar(&mut self, l: Layout) {
        let y = l.h - l.player;
        let w = l.w;
        let full = w >= 980.;
        fill(Rect(0., y, w, l.player), gray(50));
        let status = l.h - 24.;
        if self
            .ui
            .button(Rect(8., status + 1., 50., 22.), "Undo", false)
        {
            self.history(false)
        }
        if self
            .ui
            .button(Rect(62., status + 1., 48., 22.), "Redo", false)
        {
            self.history(true)
        }
        let mut note: &str = if !self.message.is_empty() {
            &self.message
        } else if !self.player.notice.is_empty() {
            &self.player.notice
        } else {
            &self.script.error
        };
        if note.is_empty() {
            note = "Ctrl+K  Commands      N  Network      Shift + drop to add tracks"
        }
        let alert = !self.message.is_empty()
            || !self.player.notice.is_empty()
            || !self.script.error.is_empty();
        self.ui.text(
            Rect(122., status, w - 392., 24.),
            note,
            if alert { AMBER } else { MUTED },
        );
        if alert
            && self
                .ui
                .button(Rect(w - 264., status + 1., 64., 22.), "Dismiss", false)
        {
            self.message.clear();
            self.player.notice.clear();
            self.script.error.clear()
        }
        if self
            .ui
            .button(Rect(w - 81., status + 1., 74., 22.), "Present", false)
        {
            self.performance()
        }
        if l.player < 30. {
            if self.ui.button(
                Rect(w - 195., status + 1., 108., 22.),
                "Expand player",
                false,
            ) {
                self.studio.v["interface.show_player"] = 1.;
            }
            return;
        }
        if self
            .ui
            .button(Rect(w - 101., y + 11., 90., 28.), "Hide player", false)
        {
            self.studio.v["interface.show_player"] = 0.;
        }
        let volume = Rect(w - 247., y + 13., 135., 24.);
        self.ui.slider(
            volume,
            "Volume",
            &mut self.studio.v["audio.volume"],
            0.,
            1.,
            0.4,
        );
        let right = w - 258.;
        if self
            .ui
            .button(Rect(right - 92., y + 11., 92., 28.), "Open audio", false)
        {
            self.browse(false)
        }
        if self.ui.button(
            Rect(right - 169., y + 11., 69., 28.),
            "Devices",
            self.tab == 3,
        ) {
            self.switch_tab(3)
        }
        if self.ui.button(
            Rect(right - 270., y + 11., 93., 28.),
            if self.player.capturing {
                "Stop capture"
            } else {
                "Capture    M"
            },
            self.player.capturing,
        ) {
            self.capture()
        }
        let center = V(55., y + 25.);
        dot(
            center,
            17.,
            if self.player.playing || self.ui.hover(Rect(38., y + 8., 34., 34.)) {
                GREEN
            } else {
                gray(78)
            },
        );
        if self.player.playing {
            for x in [50., 57.] {
                fill(Rect(x, y + 18., 3., 14.), gray(30))
            }
        } else {
            unsafe { DrawTriangle(V(51., y + 18.), V(51., y + 32.), V(62., y + 25.), TEXT) }
        }
        if self.ui.click && self.ui.hover(Rect(38., y + 8., 34., 34.)) {
            self.player.toggle()
        }
        for (x, next) in [(22., false), (88., true)] {
            let d = if next { 1. } else { -1. };
            let c = if self.player.queue.len() > 1 {
                TEXT
            } else {
                gray(110)
            };
            line(V(x + 5. * d, y + 20.), V(x + 5. * d, y + 30.), 2., c);
            line(V(x - 4. * d, y + 20.), V(x + 2. * d, y + 25.), 2., c);
            line(V(x + 2. * d, y + 25.), V(x - 4. * d, y + 30.), 2., c);
            if self.ui.click && self.ui.hover(Rect(x - 13., y + 10., 26., 30.)) {
                self.player.skip(next, false)
            }
        }
        let track = self
            .player
            .queue
            .get(self.player.index)
            .and_then(|p| p.file_name())
            .unwrap_or_default()
            .to_string_lossy();
        let label = if self.player.capturing {
            "Live input"
        } else if track.is_empty() {
            "No audio loaded"
        } else {
            &track
        };
        let title_w = right - 390.;
        self.ui.text(Rect(111., y + 6., title_w, 19.), label, TEXT);
        let msg = if self.player.capturing {
            if self.player.mode == 1 {
                "System audio".into()
            } else {
                "Input".into()
            }
        } else if track.is_empty() {
            "Open a file or capture live audio".into()
        } else {
            format!(
                "{}   {} / {}      {}  /  {}",
                if self.player.playing {
                    "Playing"
                } else {
                    "Paused"
                },
                self.player.index + 1,
                self.player.queue.len(),
                timer(self.player.played),
                timer(self.player.length)
            )
        };
        self.ui
            .label(Rect(111., y + 25., title_w, 19.), &msg, 11., MUTED, false);
        let r = Rect(
            16.,
            y + 51.,
            w - 32. - if self.player.capturing { 0. } else { 166. },
            38.,
        );
        round(r, 4., gray(31));
        if self.player.capturing {
            let peak = self.engine.a.peak;
            let clip = self.engine.a.clip > 0.;
            let text = if clip {
                "Input clipping".into()
            } else if peak < 0.001 {
                "No input signal".into()
            } else {
                format!("Peak {:.0} dBFS", 20. * peak.log10())
            };
            self.ui.text(
                Rect(26., r.1, 115., 38.),
                &text,
                if clip { AMBER } else { TEXT },
            );
            fill(Rect(145., r.1 + 16., w - 177., 6.), gray(60));
            fill(
                Rect(
                    145.,
                    r.1 + 16.,
                    (w - 177.) * (1. + peak.log10() / 3.).clamp(0., 1.),
                    6.,
                ),
                if clip { AMBER } else { GREEN },
            );
            return;
        }
        if self.ui.button(
            Rect(w - 170., r.1 + 5., 98., 28.),
            ["Repeat all", "Repeat 1", "No repeat"][self.player.repeat],
            self.player.repeat != 2,
        ) {
            self.repeat()
        }
        let ab = Rect(w - 65., r.1 + 5., 50., 28.);
        if self.ui.button(
            ab,
            if self.player.range.b.is_some() {
                "Loop"
            } else if self.player.range.a.is_some() {
                "Set B"
            } else {
                "A/B"
            },
            self.player.range.a.is_some(),
        ) {
            self.loop_step(false)
        }
        if self.ui.right && self.ui.hover(ab) {
            self.loop_step(true)
        }
        if self.player.queue.is_empty() {
            self.ui.text(
                Rect(28., r.1, r.2 - 20., r.3),
                "Drop audio files here to start listening",
                MUTED,
            );
            return;
        }
        let bins = &self.player.preview.bins;
        let cols = r.2 as usize;
        if !bins.is_empty() {
            for x in 0..cols {
                let b = Bin::column(bins, x, cols);
                let bands = b.bands.map(f64::sqrt);
                let total = bands.iter().sum::<f64>().max(1e-8);
                let amp = 17. * b.peak.min(1.);
                let center = r.1 + 19.;
                let pos = r.0 + x as f32;
                fill(Rect(pos, center - amp, 1., 2. * amp), gray(94));
                let height = 17. * ((b.square / b.count.max(1) as f64).sqrt() as f32).min(1.);
                let mut top = center - height;
                for (band, c) in bands
                    .into_iter()
                    .zip([Color(238, 111, 119, 255), GREEN, BLUE])
                {
                    let h = height * 2. * (band / total) as f32;
                    fill(Rect(pos, top, 1., h), c);
                    top += h;
                }
            }
        }
        let px = |t: f32| r.0 + r.2 * (t / self.player.length.max(0.001)).clamp(0., 1.);
        if let Some(a) = self.player.range.a {
            fill(Rect(px(a), r.1, 2., r.3), GREEN);
            if let Some(b) = self.player.range.b {
                fill(
                    Rect(px(a), r.1, px(b) - px(a), r.3),
                    Color(119, 225, 203, 45),
                );
                fill(Rect(px(b), r.1, 2., r.3), GREEN)
            }
        }
        fill(Rect(px(self.player.played), r.1, 1.5, r.3), WHITE);
        if self.ui.hover(r) {
            let t = self.player.length * (self.ui.mouse.0 - r.0) / r.2;
            let tag = Rect(px(t).min(w - 70.), r.1 - 22., 60., 20.);
            fill(tag, gray(22));
            self.ui.label(tag, &timer(t), 11., TEXT, true);
            if self.ui.held {
                self.player.seek(t)
            }
        } else if !full {
            self.ui.text(
                Rect(r.0 + 4., r.1, 90., r.3),
                &timer(self.player.played),
                TEXT,
            )
        }
    }
}
fn timer(t: f32) -> String {
    let sec = t as u32;
    format!("{}:{:02}", sec / 60, sec % 60)
}
