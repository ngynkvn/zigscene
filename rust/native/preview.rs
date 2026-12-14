//! Bounded-memory streaming seek overview with per-channel Linkwitz-Riley filters.
use std::{
    ffi::{CString, c_char, c_void},
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    thread::{self, JoinHandle},
};
unsafe extern "C" {
    fn zigscene_preview_open(
        path: *const c_char,
        kind: i32,
        frames: &mut u64,
        channels: &mut u32,
        rate: &mut u32,
    ) -> *mut c_void;
    fn zigscene_preview_close(handle: *mut c_void);
    fn zigscene_preview_read(handle: *mut c_void, out: *mut f32, capacity: u32) -> u32;
}
struct Decoder(*mut c_void);
impl Drop for Decoder {
    fn drop(&mut self) {
        unsafe { zigscene_preview_close(self.0) }
    }
}
#[derive(Clone, Copy, Default)]
pub struct Bin {
    pub peak: f32,
    pub square: f64,
    pub bands: [f64; 3],
    pub count: usize,
}
impl Bin {
    pub fn column(bins: &[Self], x: usize, w: usize) -> Self {
        let lo = x * bins.len() / w;
        let hi = ((x + 1) * bins.len() / w).max(lo + 1).min(bins.len());
        let mut b = Self::default();
        for s in &bins[lo..hi] {
            b.peak = b.peak.max(s.peak);
            b.square += s.square;
            b.count += s.count;
            for (dst, src) in b.bands.iter_mut().zip(s.bands) {
                *dst += src;
            }
        }
        b
    }
}
#[derive(Copy, Clone)]
struct Filter {
    b: f64,
    b1: f64,
    b2: f64,
    a1: f64,
    a2: f64,
    z1: f64,
    z2: f64,
}
impl Filter {
    fn new(low: bool, hz: f64, rate: f64) -> Self {
        let omega = std::f64::consts::TAU * hz / rate;
        let (sin, cos) = omega.sin_cos();
        let alpha = sin / 2f64.sqrt();
        let a = 1. + alpha;
        let b = (if low { 1. - cos } else { 1. + cos }) / (2. * a);
        if hz >= rate / 2. {
            return Self {
                b: if low { 1. } else { 0. },
                b1: 0.,
                b2: 0.,
                a1: 0.,
                a2: 0.,
                z1: 0.,
                z2: 0.,
            };
        }
        Self {
            b,
            b1: if low { 2. * b } else { -2. * b },
            b2: b,
            a1: -2. * cos / a,
            a2: (1. - alpha) / a,
            z1: 0.,
            z2: 0.,
        }
    }
    fn step(&mut self, x: f64) -> f64 {
        let y = self.b * x + self.z1;
        self.z1 = self.b1 * x - self.a1 * y + self.z2;
        self.z2 = self.b2 * x - self.a2 * y;
        y
    }
}
fn decode(path: CString, kind: i32, cancel: Arc<AtomicBool>) -> Vec<Bin> {
    let (mut frames, mut channels, mut rate) = (0, 0, 0);
    let d = Decoder(unsafe {
        zigscene_preview_open(path.as_ptr(), kind, &mut frames, &mut channels, &mut rate)
    });
    if d.0.is_null() || frames == 0 || channels == 0 || channels > 8192 || rate == 0 {
        return vec![];
    }
    let rate = rate as f64;
    let channels = channels as usize;
    let mut filters = vec![
        [
            [Filter::new(true, 250., rate); 2],
            [Filter::new(false, 250., rate); 2],
            [Filter::new(true, 4000., rate); 2],
            [Filter::new(false, 4000., rate); 2]
        ];
        channels
    ];
    let mut bins = vec![Bin::default(); frames.min(8192) as usize];
    let mut cursor = 0u64;
    let mut pcm = [0.; 8192];
    while cursor < frames && !cancel.load(Ordering::Relaxed) {
        let got = unsafe { zigscene_preview_read(d.0, pcm.as_mut_ptr(), 8192) } as usize;
        if got == 0 {
            break;
        }
        for row in pcm[..got * channels].chunks_exact(channels) {
            if cursor >= frames {
                break;
            }
            let i = (((cursor as u128 + 1) * bins.len() as u128 - 1) / frames as u128) as usize;
            let b = &mut bins[i];
            for (&sample, f) in row.iter().zip(&mut filters) {
                let x = if sample.is_finite() {
                    sample as f64
                } else {
                    0.
                };
                let pair = |f: &mut [Filter; 2], v| {
                    let y = f[0].step(v);
                    f[1].step(y)
                };
                let mid = pair(&mut f[1], x);
                let vals = [pair(&mut f[0], x), pair(&mut f[2], mid), pair(&mut f[3], x)];
                b.peak = b.peak.max(x.abs() as f32);
                b.square += x * x;
                b.count += 1;
                for (total, val) in b.bands.iter_mut().zip(vals) {
                    *total += val * val;
                }
            }
            cursor += 1;
        }
    }
    bins
}
#[derive(Default)]
pub struct Preview {
    job: Option<JoinHandle<Vec<Bin>>>,
    next: Option<(CString, i32)>,
    cancel: Arc<AtomicBool>,
    pub bins: Vec<Bin>,
}
impl Preview {
    pub fn request(&mut self, path: CString, kind: i32) {
        self.bins.clear();
        self.cancel.store(true, Ordering::Relaxed);
        self.next = Some((path, kind));
        self.poll()
    }
    pub fn poll(&mut self) {
        if self.job.as_ref().is_some_and(|job| job.is_finished()) {
            let b = self.job.take().unwrap().join().unwrap_or_default();
            if self.next.is_none() {
                self.bins = b;
            }
        }
        if self.job.is_none()
            && let Some((path, kind)) = self.next.take()
        {
            self.cancel = Arc::default();
            let c = self.cancel.clone();
            self.job = Some(thread::spawn(move || decode(path, kind, c)));
        }
    }
}
impl Drop for Preview {
    fn drop(&mut self) {
        self.cancel.store(true, Ordering::Relaxed);
        if let Some(job) = self.job.take() {
            let _ = job.join();
        }
    }
}
