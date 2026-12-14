//! Standalone studio. Raylib and the sandboxed Lua runtime are the only
//! platform interfaces. All session state is owned by the Rust application.
mod ffi;
mod graph;
mod lua;
mod network;
mod panels;
mod parity;
mod player;
mod preview;
mod render;
mod schema;
mod state;
mod transport;
mod visual;
mod widgets;
use crate::cli;
use ffi::*;
use graph::{Graph, PATCHES};
use lua::{Input, Script};
use network::Network;
use player::Player;
use render::Renderer;
use schema::Kind;
use state::{Engine, Library, Studio};
use std::{env, ffi::CStr, path::PathBuf};
use visual::{Frame, View};
use widgets::*;

fn config_dir() -> Option<PathBuf> {
    let var = |name| {
        env::var_os(name)
            .filter(|v| !v.is_empty())
            .map(PathBuf::from)
    };
    let base = if cfg!(windows) {
        var("APPDATA")?
    } else if cfg!(target_os = "macos") {
        var("HOME")?.join("Library/Application Support")
    } else {
        var("XDG_CONFIG_HOME")
            .filter(|p| p.is_absolute())
            .or_else(|| Some(var("HOME")?.join(".config")))?
    };
    Some(base.join("zigscene"))
}
#[derive(Clone, Copy, PartialEq, Eq)]
enum Menu {
    Add,
    Effects,
    Patches,
    Save,
    Duplicate(usize),
    Delete(usize),
    AudioPath,
    ScenePath,
    Search,
    Commands,
}
#[derive(Clone, Copy)]
struct Layout {
    w: f32,
    h: f32,
    panel: f32,
    canvas: Rect,
    graph: Rect,
    player: f32,
    scene_only: bool,
}
#[derive(Default)]
struct Applied {
    volume: Option<f32>,
    fps: Option<i32>,
    opacity: Option<f32>,
    top: Option<bool>,
}
impl Applied {
    fn update(&mut self, s: &Studio, present: bool, pet: bool) {
        let volume = s.v["audio.volume"];
        let fps = s.v["window.fps_limit"] as i32;
        let opacity = if present { 1. } else { s.v["window.opacity"] };
        let top = pet || s.v["window.always_on_top"] != 0.;
        unsafe {
            if self.volume != Some(volume) && IsAudioDeviceReady() {
                SetMasterVolume(volume);
                self.volume = Some(volume);
            }
            if self.fps != Some(fps) {
                SetTargetFPS(fps);
                self.fps = Some(fps);
            }
            if self.opacity != Some(opacity) {
                SetWindowOpacity(opacity);
                self.opacity = Some(opacity);
            }
            if self.top != Some(top) {
                if top {
                    SetWindowState(4096)
                } else {
                    ClearWindowState(4096)
                }
                self.top = Some(top);
            }
        }
    }
}
struct App {
    applied: Applied,
    choice: usize,
    ui: Ui,
    studio: Studio,
    library: Library,
    folder: Option<PathBuf>,
    library_ok: bool,
    script: Script,
    engine: Engine,
    renderer: Renderer,
    player: Player,
    view: View,
    net: Network,
    tab: usize,
    previous_tab: usize,
    scroll: f32,
    scroll_limit: f32,
    resize: bool,
    menu: Option<Menu>,
    query: String,
    filter: String,
    selected_preset: Option<usize>,
    welcome: bool,
    present: bool,
    black: bool,
    pet: bool,
    compact: bool,
    origin: Option<(V, V)>,
    undo: Vec<Studio>,
    redo: Vec<Studio>,
    before: Option<Studio>,
    message: String,
    expanded: usize,
    selected_color: Option<usize>,
    diagnostics: bool,
}
impl App {
    fn new(opts: cli::Options<'_>) -> Self {
        let folder = config_dir();
        let mut studio = Studio::default();
        let mut library = Library::default();
        let mut library_ok = true;
        let mut message = String::new();
        if let Some(dir) = &folder {
            studio.v.load(&dir.join("settings.conf"));
            match Library::load(&dir.join("presets.json")) {
                Ok(lib) => library = lib,
                Err(_) => {
                    library_ok = false;
                    message = "Unable to read presets. Original library protected.".into();
                }
            }
        }
        let mut player = Player::new();
        let pet = opts.desktop_pet;
        let mut applied = Applied::default();
        applied.update(&studio, false, pet);
        if opts.list {
            for mode in [0, 1] {
                player.refresh(mode);
                eprintln!(
                    "{}",
                    if mode == 0 {
                        "Audio inputs"
                    } else {
                        "System audio"
                    }
                );
                for (i, dev) in player.devices.iter().enumerate() {
                    eprintln!("  {i}: {dev}");
                }
            }
        }
        if let Some(path) = opts.file {
            player.load(vec![path_from_bytes(path)]);
        }
        if let Some(mode) = opts.capture {
            player.refresh(mode as i32);
            let device = opts.device.unwrap_or(-1);
            if device >= player.devices.len() as i32 {
                player.notice = "Capture device is unavailable".into()
            } else {
                player.select(device);
                player.toggle_capture()
            }
        }
        let mut script = Script::default();
        if let Some(path) = opts.scene {
            studio.scene = String::from_utf8_lossy(path).into_owned();
            if let Err(e) = script.load(&mut studio, false) {
                script.error = e;
            }
        }
        let tab = if !player.notice.is_empty() {
            3
        } else if opts.scene.is_some() {
            1
        } else {
            0
        };
        let welcome = opts.file.is_none() && opts.capture.is_none() && opts.scene.is_none() && !pet;
        let mut app = Self {
            applied,
            choice: 0,
            ui: Ui::new(),
            studio,
            library,
            folder,
            library_ok,
            script,
            engine: Engine::default(),
            renderer: Renderer::new(),
            player,
            view: View::default(),
            net: Network::new(!pet),
            tab,
            previous_tab: 1,
            scroll: 0.,
            scroll_limit: 0.,
            resize: false,
            menu: None,
            query: String::new(),
            filter: String::new(),
            selected_preset: None,
            welcome,
            present: false,
            black: false,
            pet,
            compact: pet,
            origin: None,
            undo: vec![],
            redo: vec![],
            before: None,
            message,
            expanded: 0,
            selected_color: None,
            diagnostics: false,
        };
        if pet && tab == 3 {
            app.pet_controls()
        }
        app
    }
    fn save_library(&mut self) {
        if !self.library_ok {
            self.message = "Existing library could not be read. Save disabled.".into();
            return;
        }
        self.library.version = 2;
        if let Some(dir) = &self.folder
            && let Err(e) = self.library.save(&dir.join("presets.json"))
        {
            self.message = format!("Could not save presets: {e}")
        } else if self.folder.is_none() {
            self.message = "No configuration folder. Changes are temporary.".into()
        } else {
            self.message = "Looks and cues saved".into()
        }
    }
    fn restore(&mut self, mut next: Studio) -> bool {
        let v = next.v.clone();
        match self.script.load(&mut next, false) {
            Ok(()) => {
                next.v = v;
                self.studio = next;
                self.net.selection = None;
                self.net.fit = true;
                self.welcome = false;
                true
            }
            Err(e) => {
                self.message = format!("Scene kept. {e}");
                false
            }
        }
    }
    fn history(&mut self, redo: bool) {
        let stack = if redo { &mut self.redo } else { &mut self.undo };
        if let Some(next) = stack.last().cloned() {
            let prev = self.studio.clone();
            if self.restore(next) {
                if redo {
                    self.redo.pop();
                    self.undo.push(prev);
                } else {
                    self.undo.pop();
                    self.redo.push(prev);
                }
            }
        }
        self.before = None
    }
    fn load_script(&mut self, file: String, example: Option<String>) {
        let mut candidate = self.studio.clone();
        candidate.scene = file;
        candidate.example = example;
        candidate.params.clear();
        match self.script.load(&mut candidate, false) {
            Ok(()) => {
                self.studio = candidate;
                self.welcome = false;
                self.tab = 1;
                self.scroll = 0.;
                self.filter.clear();
                self.message.clear()
            }
            Err(e) => self.message = e,
        }
    }
    fn preset(&mut self, i: usize) {
        if let Some(p) = self.library.presets.get(i) {
            let next = self.studio.apply(p);
            if self.restore(next) {
                self.selected_preset = Some(i);
            }
        }
    }
    fn cue(&mut self, i: usize) {
        if let Some(name) = &self.library.cues[i]
            && let Some(pos) = self.library.presets.iter().position(|p| &p.name == name)
        {
            self.preset(pos)
        }
    }
    fn patch(&mut self, i: usize) {
        self.studio.graph = Graph::patch(i);
        self.net.selection = None;
        self.net.fit = true;
        self.welcome = false;
        self.menu = None;
    }
    fn switch_tab(&mut self, tab: usize) {
        self.tab = if self.tab == tab { 0 } else { tab };
        self.previous_tab = tab;
        self.scroll = 0.;
        self.filter.clear();
        if self.tab == 3 && !self.player.capturing {
            self.player.refresh(self.player.mode)
        }
        self.net.fit = true;
    }
    fn open_menu(&mut self, m: Menu) {
        self.menu = Some(m);
        self.choice = 0;
        self.query.clear();
        self.net.cancel();
        self.ui.clear_focus();
        self.ui.click = false;
        // Discard the character that invoked the menu.
        unsafe { while GetCharPressed() != 0 {} }
    }
    fn browse(&mut self, lua: bool) {
        match player::pick(lua) {
            Ok(Some(path)) => self.open_path(path, lua),
            Ok(None) => {}
            Err(_) => self.open_menu(if lua {
                Menu::ScenePath
            } else {
                Menu::AudioPath
            }),
        }
    }
    fn open_path(&mut self, path: String, lua: bool) {
        if lua {
            self.load_script(path, None)
        } else {
            self.player.load(vec![path.into()]);
            if self.player.playing {
                self.welcome = false
            }
        }
    }
    fn drops(&mut self) {
        if !unsafe { IsFileDropped() } {
            return;
        }
        let files = unsafe { LoadDroppedFiles() };
        let mut tracks = vec![];
        for i in 0..files.0 as usize {
            let bytes = unsafe { CStr::from_ptr(*files.1.add(i)) }.to_bytes();
            let path = path_from_bytes(bytes);
            if path
                .extension()
                .is_some_and(|x| x.eq_ignore_ascii_case("lua"))
            {
                self.load_script(path.to_string_lossy().into_owned(), None)
            } else {
                tracks.push(path)
            }
        }
        unsafe { UnloadDroppedFiles(files) }
        if !tracks.is_empty() {
            if shift() && !self.player.queue.is_empty() {
                let count = tracks.len().min(64 - self.player.queue.len());
                self.player.queue.extend(tracks.into_iter().take(count));
                self.player.looping();
                self.message = format!(
                    "Added {count} to queue   /   {} of 64 tracks",
                    self.player.queue.len()
                );
                return;
            }
            self.player.load(tracks);
            if self.player.playing {
                self.welcome = false
            }
        }
    }
    fn performance(&mut self) {
        if self.pet {
            return;
        }
        self.present = !self.present;
        self.black = false;
        self.menu = None;
        self.net.cancel();
        unsafe {
            ToggleBorderlessWindowed();
            if self.present {
                HideCursor()
            } else {
                ShowCursor()
            }
        }
    }
    fn pet_controls(&mut self) {
        self.compact = !self.compact;
        unsafe {
            if self.compact {
                SetWindowMinSize(400, 400);
                SetWindowSize(400, 400)
            } else {
                SetWindowMinSize(640, 480);
                SetWindowSize(1024, 768);
                if self.tab == 0 {
                    self.tab = 1;
                }
            }
        }
    }
    fn layout(&self) -> Layout {
        let s = self.ui.scale;
        let (w, h) = unsafe { (GetScreenWidth() as f32 / s, GetScreenHeight() as f32 / s) };
        let scene_only = self.compact || self.present;
        let panel = if scene_only || self.tab == 0 {
            0.
        } else {
            self.studio.v["interface.panel_width"].min(w * 0.62)
        };
        let player = if scene_only {
            0.
        } else if self.studio.v["interface.show_player"] != 0. {
            124.
        } else {
            24.
        };
        let top = if scene_only { 0. } else { 40. };
        let space = (w - panel).max(1.);
        let width = if !scene_only && self.net.open && self.net.split {
            (space * self.net.ratio)
                .round()
                .min((space - 288.).max(space * 0.25))
        } else {
            space
        };
        let graph_x = if self.net.split { panel + width } else { panel };
        let height = (h - top - player).max(1.);
        Layout {
            w,
            h,
            panel,
            canvas: Rect(panel, top, width, height),
            graph: Rect(graph_x, top, (w - graph_x).max(0.), height),
            player,
            scene_only,
        }
    }
    fn keys(&mut self, l: Layout) {
        if self.menu.is_some() {
            return;
        }
        if key(300) || cmd() && shift() && hit('F') || self.present && key(256) {
            self.performance();
            return;
        }
        for i in 0..4 {
            if key(290 + i) || self.present && key(49 + i) {
                self.cue(i as usize);
                return;
            }
        }
        if self.present {
            if hit('B') {
                self.black = !self.black
            }
            return;
        }
        self.drops();
        if self.compact {
            return;
        }
        if key(256) {
            self.net.cancel();
            self.net.selection = None;
            self.message.clear();
            self.player.notice.clear();
            self.welcome = false;
            self.filter.clear();
            return;
        }
        if cmd() && hit('Z') {
            self.history(shift());
            return;
        }
        if cmd() && hit('Y') {
            self.history(true);
            return;
        }
        if cmd() && hit('O') {
            self.browse(false);
            return;
        }
        if cmd() && hit('S') {
            self.open_menu(Menu::Save);
            return;
        }
        if cmd() && hit('K') {
            self.open_menu(Menu::Commands);
            return;
        }
        if key(294) || cmd() && hit('R') {
            if let Err(e) = self.script.load(&mut self.studio, true) {
                self.script.error = e;
            }
            return;
        }
        if cmd() && hit('D') {
            self.net.duplicate(&mut self.studio.graph);
            return;
        }
        if cmd() && hit('0') {
            self.net.fit = true;
            return;
        }
        if cmd() {
            return;
        }
        if hit('N') {
            self.net.open = !self.net.open;
            self.net.fit = true
        }
        if hit('I') {
            self.net.inspector = !self.net.inspector;
        }
        if hit('H') {
            self.switch_tab(if self.tab == 0 {
                self.previous_tab
            } else {
                self.tab
            })
        }
        for t in 1..=4 {
            if key(48 + t) {
                self.switch_tab(t as usize)
            }
        }
        if hit('P') || key(32) && !self.ui.focused() {
            self.player.toggle()
        }
        if hit('R') {
            self.repeat()
        }
        if hit('L') {
            self.loop_step(shift())
        }
        if hit('M') {
            self.capture()
        }
        if hit('[') || hit(']') {
            self.player.skip(hit(']'), false)
        }
        if hit('D') {
            self.diagnostics = !self.diagnostics
        }
        if hit('C') {
            self.view.camera.4 = 1 - self.view.camera.4;
        }
        if !self.ui.focused() {
            self.view.rotation +=
                ((down(262) as i32 - down(263) as i32) as f32) * unsafe { GetFrameTime() } * 90.;
        }
        if self.net.open && l.graph.has(self.ui.mouse) {
            if key(258) || hit('/') {
                self.open_menu(Menu::Add)
            }
            if hit('E') {
                self.open_menu(Menu::Effects)
            }
            if hit('F') {
                self.net.fit = true
            }
            if hit('=') || hit('-') {
                self.net
                    .zoom_by(if hit('=') { 1.15 } else { 0.87 }, self.ui.mouse)
            }
            if key(261) || key(259) {
                self.net.remove(&mut self.studio.graph)
            }
        } else if !self.net.open && hit('F') {
            unsafe { ToggleBorderlessWindowed() }
        }
    }
    fn frame(&mut self) {
        let dt = unsafe { GetFrameTime() }.max(0.);
        let old = self.layout();
        let scale = if old.scene_only {
            1.
        } else {
            (self.studio.v["interface.scale_percent"] / 100.)
                .min(unsafe { GetScreenWidth() } as f32 / 640.)
                .min(unsafe { GetScreenHeight() } as f32 / 480.)
                .max(0.5)
        };
        self.ui.begin(
            scale,
            self.menu.is_none() && (!self.net.open || !old.graph.has(self.ui.mouse)),
        );
        let ui = &self.ui;
        if self.pet {
            if ui.right && (self.compact || old.canvas.has(ui.mouse)) {
                self.pet_controls()
            }
            if self.ui.click && (self.compact || old.canvas.has(self.ui.mouse)) {
                self.origin = Some(unsafe { (GetMousePosition(), GetWindowPosition()) })
            }
            if !self.ui.held {
                self.origin = None
            }
            if let Some((start, _)) = self.origin {
                unsafe {
                    let p = GetMousePosition();
                    let win = GetWindowPosition();
                    SetWindowPosition(
                        (win.0 + p.0 - start.0) as i32,
                        (win.1 + p.1 - start.1) as i32,
                    )
                }
            }
        }
        if self.before.is_none()
            && (self.ui.click || self.ui.right || unsafe { GetKeyPressed() } != 0)
        {
            self.before = Some(self.studio.clone())
        }
        if !self.ui.held || old.player < 30. || self.menu.is_some() {
            self.player.end_scrub()
        }
        self.keys(old);
        self.player.update();
        let l = self.layout();
        let ui = &self.ui;
        let accepts = !self.player.scrubbing()
            && !l.scene_only
            && self.menu.is_none()
            && !self.welcome
            && l.canvas.has(ui.mouse)
            && (!self.net.open || self.net.split)
            && !self.resize
            && !self.net.resizing;
        if accepts {
            self.view.camera.0.2 = (self.view.camera.0.2 + ui.wheel).clamp(2., 60.);
            if ui.held && !self.pet {
                self.view.drag(unsafe { GetMouseDelta() })
            }
        }
        let mut blocks = [[0.; 2048]; 4];
        let n = self.player.drain(&mut self.engine, &mut blocks);
        self.engine.step(
            &self.studio,
            dt,
            &blocks[..n],
            accepts && unsafe { IsMouseButtonDown(1) },
        );
        let size = V(
            (l.canvas.2 * scale).round().max(1.),
            (l.canvas.3 * scale).round().max(1.),
        );
        let mouse = if self.present {
            V(size.0 * 0.5, size.1 * 0.5)
        } else {
            V(
                (ui.mouse.0 - l.canvas.0) * scale,
                (ui.mouse.1 - l.canvas.1) * scale,
            )
        };
        let input = Input {
            size,
            mouse,
            wheel: if accepts { ui.wheel } else { 0. },
            down: accepts && ui.held,
            playing: self.player.playing,
            capture: self.player.capturing,
            progress: if self.player.capturing {
                0.
            } else {
                self.player.played / self.player.length.max(0.001)
            },
        };
        self.script
            .step(&mut self.studio, &self.engine, dt, input, !self.present);
        let mut v = self.studio.effective(&self.engine.channels);
        if l.scene_only {
            v["shader.alpha_factor"] = self.present as u8 as f32;
        }
        let frame = Frame {
            e: &self.engine,
            v: &v,
            size,
            view: &self.view,
            dt,
        };
        let tex = self.renderer.render(
            &self.studio.graph,
            &frame,
            &self.script,
            !l.scene_only && self.net.open,
            self.compact,
        );
        if l.player > 30. && !self.player.capturing {
            self.player.preview.prepare(l.w, scale)
        }
        unsafe {
            BeginDrawing();
            ClearBackground(if self.black {
                gray(0)
            } else {
                Color(30, 30, 30, (v["shader.alpha_factor"] * 255.).round() as u8)
            });
            rlPushMatrix();
            rlScalef(scale, scale, 1.);
            if !self.black
                && let Some(t) = tex
            {
                BeginBlendMode(5);
                render::quad(t, l.canvas);
                EndBlendMode();
            }
            if !l.scene_only {
                render::alpha();
                self.editor(l);
                EndBlendMode();
            }
            rlPopMatrix();
            EndDrawing();
        }
        if !self.ui.held
            && let Some(prev) = self.before.take()
            && self.studio != prev
        {
            if self.undo.len() == 64 {
                self.undo.remove(0);
            }
            self.undo.push(prev);
            self.redo.clear()
        }
        self.engine.time += dt;
        self.applied.update(&self.studio, self.present, self.pet);
    }
}
fn path_from_bytes(b: &[u8]) -> PathBuf {
    #[cfg(unix)]
    {
        use std::os::unix::ffi::OsStrExt;
        std::ffi::OsStr::from_bytes(b).into()
    }
    #[cfg(not(unix))]
    {
        String::from_utf8_lossy(b).into_owned().into()
    }
}
pub fn run() {
    let args: Vec<_> = env::args_os().skip(1).collect();
    let parity = args.len() == 1 && args[0] == "--parity-smoke";
    let opts = if parity {
        cli::Options::default()
    } else {
        cli::parse(args.iter().map(|s| s.as_encoded_bytes())).unwrap_or_else(|err| {
            eprintln!("Invalid command line: {err:?}");
            std::process::exit(1)
        })
    };
    let pet = opts.desktop_pet;
    unsafe {
        SetConfigFlags(16 | if pet { 8 | 4096 } else { 4 });
        InitWindow(
            if pet { 400 } else { 1280 },
            if pet { 400 } else { 800 },
            c"zigscene".as_ptr(),
        );
        if !IsWindowReady() {
            std::process::exit(1)
        }
        SetExitKey(0);
        if pet {
            let m = GetCurrentMonitor();
            SetWindowPosition(GetMonitorWidth(m) - 432, GetMonitorHeight(m) - 472);
        } else {
            SetWindowMinSize(640, 480)
        }
    }
    if parity {
        parity::run()
    } else {
        let mut app = App::new(opts);
        while !unsafe { WindowShouldClose() } && !(app.compact && key(256) || cmd() && hit('Q')) {
            app.frame()
        }
        if let Some(folder) = &app.folder
            && let Err(e) = app.studio.v.save(&folder.join("settings.conf"))
        {
            eprintln!("Settings save failed: {e}");
        }
    }
    unsafe { CloseWindow() }
}
