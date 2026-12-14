//! Only the refill worker and UI thread touch the decoder, under the same
//! mutex. The real-time callbacks try-lock a distinct, fixed-size PCM queue.
use super::{ffi::*, preview::Preview, state::Engine};
use std::{
    ffi::{CStr, CString, c_char, c_void},
    path::PathBuf,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    thread::{self, JoinHandle},
    time::Duration,
};
unsafe extern "C" {
    fn zigscene_capture_list(mode: i32, names: *mut c_char, capacity: u32, stride: u32) -> u32;
    fn zigscene_capture_select(mode: i32, index: i32) -> i32;
    fn zigscene_capture_selected_index(mode: i32) -> i32;
    fn zigscene_capture_start(
        mode: i32,
        index: i32,
        channels: u32,
        rate: u32,
        callback: extern "C" fn(*const f32, u32),
    ) -> i32;
    fn zigscene_capture_stop();
    fn tinyfd_openFileDialog(
        title: *const c_char,
        default: *const c_char,
        count: i32,
        filters: *const *const c_char,
        description: *const c_char,
        multi: i32,
    ) -> *const c_char;
}
pub fn pick(lua: bool) -> Result<Option<String>, String> {
    let filters = if lua {
        vec![c"*.lua".as_ptr()]
    } else {
        vec![
            c"*.wav".as_ptr(),
            c"*.ogg".as_ptr(),
            c"*.mp3".as_ptr(),
            c"*.flac".as_ptr(),
        ]
    };
    let open = |title: &CStr| unsafe {
        tinyfd_openFileDialog(
            title.as_ptr(),
            c"".as_ptr(),
            filters.len() as i32,
            filters.as_ptr(),
            if lua { c"Lua scene" } else { c"Audio files" }.as_ptr(),
            0,
        )
    };
    if open(c"tinyfd_query").is_null() {
        return Err("Enter a full file path".into());
    }
    let p = open(if lua {
        c"Open Lua scene"
    } else {
        c"Open audio"
    });
    Ok((!p.is_null()).then(|| unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()))
}
const CAP: usize = 8 * 2048;
struct Queue {
    src: u8,
    write: usize,
    len: usize,
    buf: [f32; CAP],
}
static PCM: Mutex<Queue> = Mutex::new(Queue {
    src: 0,
    write: 0,
    len: 0,
    buf: [0.; CAP],
});
impl Queue {
    fn push(&mut self, s: &[f32]) {
        let n = s.len().min(CAP);
        let s = &s[s.len() - n..];
        let a = n.min(CAP - self.write);
        self.buf[self.write..self.write + a].copy_from_slice(&s[..a]);
        self.buf[..n - a].copy_from_slice(&s[a..]);
        self.write = (self.write + n) % CAP;
        self.len = (self.len + n).min(CAP);
    }
    fn drain(&mut self, blocks: &mut [[f32; 2048]; 4]) -> usize {
        let count = (self.len / 2048).min(4);
        self.len %= 2048;
        let mut start = (self.write + CAP - self.len - count * 2048) % CAP;
        for block in &mut blocks[..count] {
            let n = 2048.min(CAP - start);
            block[..n].copy_from_slice(&self.buf[start..start + n]);
            block[n..].copy_from_slice(&self.buf[..2048 - n]);
            start = (start + 2048) % CAP;
        }
        count
    }
}
fn submit(src: u8, p: *const f32, n: u32) {
    if !p.is_null()
        && let Ok(mut q) = PCM.try_lock()
        && q.src == src
    {
        // Both miniaudio callbacks provide stereo f32 pairs at 44.1 kHz.
        q.push(unsafe { std::slice::from_raw_parts(p, n as usize * 2) });
    }
}
extern "C" fn file(p: *mut c_void, n: u32) {
    submit(1, p.cast(), n)
}
extern "C" fn capture(p: *const f32, n: u32) {
    submit(2, p, n)
}

#[derive(Default)]
struct StreamState {
    track: Option<Music>,
    ended: bool,
    stopped: bool,
}
// The Music handles are never dereferenced by Rust. They are owned here and
// accessed only while holding the stream lock, including during teardown.
unsafe impl Send for StreamState {}
#[derive(Default, Clone, Copy)]
pub struct Loop {
    pub a: Option<f32>,
    pub b: Option<f32>,
}
impl Loop {
    pub fn step(&mut self, t: f32, duration: f32) {
        if duration <= 0.25 || !t.is_finite() || !duration.is_finite() {
            return;
        }
        let t = t.clamp(0., duration);
        if self.b.is_some() {
            *self = Self::default()
        } else if let Some(a) = self.a {
            if t >= a + 0.25 {
                self.b = Some(t)
            } else if a - t >= 0.25 {
                self.a = Some(t);
                self.b = Some(a)
            } else {
                let b = (a + 0.25).min(duration);
                self.a = Some(b - 0.25);
                self.b = Some(b)
            }
        } else {
            self.a = Some(t.min(duration - 0.25))
        }
    }
}
pub struct Player {
    stream: Arc<Mutex<StreamState>>,
    stop: Arc<AtomicBool>,
    job: Option<JoinHandle<()>>,
    pub queue: Vec<PathBuf>,
    pub index: usize,
    pub repeat: usize,
    pub range: Loop,
    pub played: f32,
    pub length: f32,
    pub playing: bool,
    pub capturing: bool,
    resume: bool,
    scrub: Option<(bool, f32)>,
    pub mode: i32,
    pub devices: Vec<String>,
    pub device: i32,
    pub notice: String,
    pub preview: Preview,
    reset: bool,
    ready: bool,
}
impl Player {
    pub fn new() -> Self {
        unsafe {
            InitAudioDevice();
        }
        let ready = unsafe { IsAudioDeviceReady() };
        if ready {
            unsafe { AttachAudioMixedProcessor(file) }
        }
        let stream = Arc::new(Mutex::new(StreamState::default()));
        let stop = Arc::new(AtomicBool::new(false));
        let worker = stream.clone();
        let flag = stop.clone();
        let job = thread::spawn(move || {
            while !flag.load(Ordering::Acquire) {
                {
                    let mut data = worker.lock().unwrap();
                    if let Some(t) = data.track {
                        unsafe {
                            if IsMusicStreamPlaying(t) {
                                UpdateMusicStream(t);
                                if !IsMusicStreamPlaying(t) {
                                    data.ended = true;
                                    data.stopped = true;
                                }
                            }
                        }
                    }
                }
                thread::sleep(Duration::from_millis(5));
            }
        });
        Self {
            stream,
            stop,
            job: Some(job),
            queue: vec![],
            index: 0,
            repeat: 0,
            range: Loop::default(),
            played: 0.,
            length: 0.,
            playing: false,
            capturing: false,
            resume: false,
            scrub: None,
            mode: 1,
            devices: vec![],
            device: -1,
            notice: String::new(),
            preview: Preview::default(),
            reset: true,
            ready,
        }
    }
    fn source(&mut self, src: u8) {
        let mut q = PCM.lock().unwrap();
        q.src = src;
        q.write = 0;
        q.len = 0;
        self.reset = true;
    }
    pub fn drain(&mut self, e: &mut Engine, blocks: &mut [[f32; 2048]; 4]) -> usize {
        if self.reset {
            e.reset();
            self.reset = false
        }
        PCM.try_lock().map_or(0, |mut q| q.drain(blocks))
    }
    pub fn refresh(&mut self, mode: i32) {
        if self.capturing {
            return;
        }
        if mode != self.mode {
            unsafe {
                zigscene_capture_select(mode, -1);
            }
        }
        self.mode = mode;
        let mut names = [[0; 256]; 32];
        let n = unsafe { zigscene_capture_list(mode, names.as_mut_ptr().cast(), 32, 256) };
        self.devices = names[..n as usize]
            .iter()
            .map(|p| {
                unsafe { CStr::from_ptr(p.as_ptr()) }
                    .to_string_lossy()
                    .into_owned()
            })
            .collect();
        self.device = unsafe { zigscene_capture_selected_index(mode) };
    }
    pub fn select(&mut self, i: i32) {
        if !self.capturing && unsafe { zigscene_capture_select(self.mode, i) } != 0 {
            self.device = i
        }
    }
    pub fn toggle_capture(&mut self) {
        if self.capturing {
            self.stop_capture();
            return;
        }
        if self.device == -2
            || unsafe {
                zigscene_capture_start(
                    self.mode,
                    if self.device >= 0 { -2 } else { -1 },
                    2,
                    44100,
                    capture,
                )
            } != 0
        {
            self.notice = "Capture unavailable. Check Devices.".into();
            return;
        }
        self.end_scrub();
        self.resume = self.playing;
        if self.playing {
            self.toggle()
        }
        self.capturing = true;
        self.source(2);
        self.notice.clear()
    }
    fn stop_capture(&mut self) {
        if self.capturing {
            unsafe { zigscene_capture_stop() };
            self.capturing = false;
            self.source(0);
            if self.resume {
                self.toggle()
            }
        }
    }
    pub fn load(&mut self, paths: Vec<PathBuf>) {
        let paths: Vec<_> = paths.into_iter().take(64).collect();
        for (i, path) in paths.iter().enumerate() {
            if self.start(path) {
                self.queue = paths;
                self.index = i;
                self.looping();
                return;
            }
        }
        self.notice = "Could not open audio. Current source kept.".into()
    }
    fn start(&mut self, path: &std::path::Path) -> bool {
        let Ok(name) = CString::new(path.as_os_str().as_encoded_bytes()) else {
            return false;
        };
        if !self.ready {
            return false;
        }
        let mut t = unsafe { LoadMusicStream(name.as_ptr()) };
        if !unsafe { IsMusicValid(t) } {
            return false;
        }
        self.resume = false;
        self.stop_capture();
        self.source(1);
        t.looping = self.repeat == 1;
        let mut data = self.stream.lock().unwrap();
        unsafe {
            if let Some(old) = data.track.take() {
                UnloadMusicStream(old)
            }
            PlayMusicStream(t);
            UpdateMusicStream(t);
            self.length = GetMusicTimeLength(t);
        }
        *data = StreamState {
            track: Some(t),
            ..Default::default()
        };
        drop(data);
        self.played = 0.;
        self.range = Loop::default();
        self.playing = true;
        self.scrub = None;
        self.notice.clear();
        let ext = path
            .extension()
            .unwrap_or_default()
            .to_string_lossy()
            .to_lowercase();
        if let Some(k) = ["mp3", "wav", "ogg", "flac"].iter().position(|&s| s == ext) {
            self.preview.request(name, k as i32)
        } else {
            self.preview = Preview::default()
        }
        true
    }
    pub fn jump(&mut self, i: usize) {
        if self.start(&self.queue[i].clone()) {
            self.index = i;
            self.looping();
        } else {
            self.notice = "Could not open track. Current source kept.".into()
        }
    }
    pub fn swap(&mut self, i: usize, j: usize) {
        self.queue.swap(i, j);
        if self.index == i {
            self.index = j
        } else if self.index == j {
            self.index = i
        }
    }
    pub fn remove(&mut self, i: usize) {
        if i == self.index {
            if self.queue.len() > 1 {
                let next = (i + 1) % self.queue.len();
                let paused = !self.playing;
                if self.capturing {
                    self.notice = "Stop capture before replacing the current track.".into();
                    return;
                }
                self.jump(next);
                if self.index != next {
                    return;
                }
                if paused {
                    self.toggle()
                }
            } else {
                let mut data = self.stream.lock().unwrap();
                if let Some(t) = data.track.take() {
                    unsafe { UnloadMusicStream(t) }
                }
                *data = StreamState::default();
                drop(data);
                self.playing = false;
                self.resume = false;
                self.length = 0.;
                self.played = 0.;
                self.range = Loop::default();
                self.scrub = None;
                self.preview = Preview::default();
                if !self.capturing {
                    self.source(0)
                }
            }
        }
        self.queue.remove(i);
        if i < self.index {
            self.index -= 1
        }
        self.looping();
    }
    pub fn skip(&mut self, next: bool, auto: bool) {
        let count = self.queue.len();
        if count == 0 || !auto && count == 1 {
            return;
        }
        let mut i = self.index;
        for _ in 0..count {
            if !auto || self.repeat != 1 {
                if self.repeat != 0 && ((next && i + 1 == count) || (!next && i == 0)) {
                    return;
                }
                i = if next {
                    (i + 1) % count
                } else {
                    (i + count - 1) % count
                };
            }
            if i == self.index && !auto {
                return;
            }
            if self.start(&self.queue[i].clone()) {
                self.index = i;
                self.looping();
                return;
            }
            self.notice = "Skipped unreadable track".into()
        }
    }
    pub fn looping(&mut self) {
        if let Some(t) = &mut self.stream.lock().unwrap().track {
            t.looping = self.range.b.is_none()
                && (self.repeat == 1 || self.repeat == 0 && self.queue.len() <= 1)
        }
    }
    pub fn toggle(&mut self) {
        if self.capturing {
            self.stop_capture();
            return;
        }
        let mut data = self.stream.lock().unwrap();
        if let Some(t) = data.track {
            unsafe {
                if self.playing {
                    PauseMusicStream(t)
                } else {
                    if data.stopped {
                        PlayMusicStream(t);
                        data.stopped = false
                    } else {
                        ResumeMusicStream(t)
                    }
                    UpdateMusicStream(t)
                }
            }
            data.ended = false;
            self.playing = !self.playing;
            drop(data);
            self.source(if self.playing { 1 } else { 0 })
        }
    }
    pub fn scrubbing(&self) -> bool {
        self.scrub.is_some()
    }
    pub fn scrub_to(&mut self, t: f32) {
        if self.capturing || self.length <= 0. {
            return;
        }
        let was_playing = if let Some((resume, previous)) = self.scrub {
            if previous == t {
                return;
            }
            resume
        } else {
            let playing = self.playing;
            if playing {
                self.toggle()
            }
            playing
        };
        self.scrub = Some((was_playing, t));
        self.seek(t)
    }
    pub fn end_scrub(&mut self) {
        if let Some((true, _)) = self.scrub.take()
            && !self.playing
            && !self.capturing
        {
            self.toggle()
        }
    }
    fn seek(&mut self, t: f32) {
        if self.capturing || self.queue.is_empty() || !t.is_finite() {
            return;
        }
        self.source(0);
        let mut data = self.stream.lock().unwrap();
        if let Some(track) = data.track {
            self.played = t.clamp(0., track.last_position(self.length));
            data.ended = false;
            data.stopped = false;
            // SeekMusicStream alone retains raylib's previous buffer cursor.
            unsafe {
                PlayMusicStream(track);
                PauseMusicStream(track);
                SeekMusicStream(track, self.played);
                UpdateMusicStream(track);
                if self.playing {
                    ResumeMusicStream(track)
                }
            }
            drop(data);
            if self.playing {
                self.source(1)
            }
        }
    }
    pub fn update(&mut self) {
        self.preview.poll();
        if self.capturing {
            return;
        }
        let mut data = self.stream.lock().unwrap();
        if let Some(t) = data.track {
            self.played = unsafe { GetMusicTimePlayed(t) };
        }
        let ended = std::mem::take(&mut data.ended);
        drop(data);
        if !self.playing {
            return;
        }
        if let (Some(a), Some(b)) = (self.range.a, self.range.b)
            && (self.played >= b || ended)
        {
            self.seek(a);
            return;
        }
        if ended {
            self.playing = false;
            self.source(0);
            self.skip(true, true);
        }
    }
}
impl Drop for Player {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(job) = self.job.take() {
            let _ = job.join();
        }
        self.resume = false;
        self.stop_capture();
        self.source(0);
        if self.ready {
            unsafe {
                DetachAudioMixedProcessor(file);
                if let Some(t) = self.stream.lock().unwrap().track.take() {
                    UnloadMusicStream(t)
                }
                CloseAudioDevice();
            }
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    #[ignore = "requires a playback device or virtual sink"]
    fn playback_survives_scrubbing_reordering_and_bad_files() {
        // Two seconds of silence in a mono PCM WAV.
        let path =
            std::env::temp_dir().join(format!("zigscene-playback-{}.wav", std::process::id()));
        let mut wav = b"RIFF".to_vec();
        wav.extend(32036u32.to_le_bytes());
        wav.extend(b"WAVEfmt ");
        wav.extend(16u32.to_le_bytes());
        wav.extend([1, 0, 1, 0]);
        wav.extend(8000u32.to_le_bytes());
        wav.extend(16000u32.to_le_bytes());
        wav.extend([2, 0, 16, 0]);
        wav.extend(b"data");
        wav.extend(32000u32.to_le_bytes());
        wav.resize(32044, 0);
        std::fs::write(&path, wav).unwrap();
        let mut player = Player::new();
        assert!(player.ready);
        player.load(vec![path.clone(), path.clone()]);
        assert!(player.playing);
        player.swap(0, 1);
        assert_eq!(player.index, 1);
        player.remove(0);
        assert_eq!(player.index, 0);
        player.scrub_to(1.);
        assert!(!player.playing);
        player.end_scrub();
        assert!(player.playing);
        player.toggle();
        player.scrub_to(0.5);
        player.end_scrub();
        player.update();
        assert!(!player.playing);
        assert!((player.played - 0.5).abs() < 0.03, "{}", player.played);
        player.load(vec![path.with_extension("missing.wav")]);
        assert_eq!(player.queue, std::slice::from_ref(&path));
        assert!(!player.notice.is_empty());
        player.remove(0);
        assert!(player.queue.is_empty());
        assert_eq!(player.length, 0.);
        drop(player);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn range_swaps_and_clamps() {
        let mut r = Loop::default();
        r.step(10., 10.);
        r.step(2., 10.);
        assert_eq!((r.a, r.b), (Some(2.), Some(9.75)));
        r.step(3., 10.);
        assert!(r.a.is_none());
    }
    #[test]
    fn queue_keeps_partial_frames_and_newest_four_blocks() {
        let mut q = Queue {
            src: 0,
            buf: [0.; CAP],
            len: 0,
            write: 0,
        };
        for i in 0..7 {
            q.push(&[i as f32; 2048])
        }
        q.push(&[99.; 42]);
        let mut blocks = [[0.; 2048]; 4];
        assert_eq!(q.drain(&mut blocks), 4);
        assert_eq!(blocks[0][0], 3.);
        assert_eq!(q.len, 42);
        q.push(&[10.; 2006]);
        assert_eq!(q.drain(&mut blocks), 1);
        assert_eq!(blocks[0][41], 99.);
        assert_eq!(blocks[0][42], 10.);
    }
}
