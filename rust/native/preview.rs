//! Bounded-memory streaming seek overview with per-channel Linkwitz-Riley filters.
use super::{
    ffi::*,
    render::Buffer,
    widgets::{fill, gray},
};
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
    bins: Vec<Bin>,
    cache: Option<Buffer>,
}
impl Preview {
    pub fn request(&mut self, path: CString, kind: i32) {
        self.bins.clear();
        self.cache = None;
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

const COLORS: [Color; 3] = [
    Color(244, 107, 112, 255),
    Color(105, 220, 150, 255),
    Color(100, 174, 255, 255),
];
impl Bin {
    fn weights(self) -> [f32; 3] {
        let bands = self.bands.map(|energy| energy.sqrt() as f32);
        let sum = bands.iter().sum::<f32>();
        if sum > 0. {
            bands.map(|v| v / sum)
        } else {
            bands
        }
    }
}
impl Preview {
    // Rasterize only when the track or physical dock size changes. This runs
    // before BeginDrawing so the offscreen projection never inherits UI scaling.
    pub fn prepare(&mut self, window_width: f32, scale: f32) {
        if self.bins.is_empty() {
            return;
        }
        let dpi = unsafe { GetWindowScaleDPI() };
        let w = ((window_width - 198.) * scale * dpi.0.max(1.))
            .round()
            .max(1.);
        let h = (38. * scale * dpi.1.max(1.)).round().max(1.);
        if self
            .cache
            .as_ref()
            .is_some_and(|cache| cache.0.tex.w == w as i32 && cache.0.tex.h == h as i32)
        {
            return;
        }
        let cache = Buffer::new(V(w, h));
        if !unsafe { IsRenderTextureValid(cache.0) } {
            return;
        }
        unsafe {
            BeginTextureMode(cache.0);
            ClearBackground(gray(30));
        }
        let center = h / 2.;
        for x in 0..w as usize {
            let b = Bin::column(&self.bins, x, w as usize);
            let peak = b.peak.min(1.) * h * 0.44;
            let rms = ((b.square / b.count.max(1) as f64).sqrt() as f32).min(1.) * h * 0.44;
            let mut offset = 0.;
            for (weight, color) in b.weights().into_iter().zip(COLORS) {
                let band = peak * weight;
                let dim = |c: u8| ((c as u16 + 30) / 2) as u8;
                let muted = Color(dim(color.0), dim(color.1), dim(color.2), 255);
                for (height, tint) in [(band, muted), ((rms - offset).min(band), color)] {
                    if height > 0. {
                        fill(Rect(x as f32, center - offset - height, 1., height), tint);
                        fill(Rect(x as f32, center + offset, 1., height), tint);
                    }
                }
                offset += band;
            }
        }
        unsafe { EndTextureMode() }
        self.cache = Some(cache)
    }
    pub fn draw(&self, r: Rect, progress: f32) -> Option<&'static str> {
        let Some(buffer) = &self.cache else {
            return Some(if self.job.is_some() {
                "Building waveform..."
            } else {
                "Waveform unavailable. Seeking still works."
            });
        };
        let t = buffer.0.tex;
        let split = progress.clamp(0., 1.);
        for (offset, width, tint) in [(0., split, WHITE), (split, 1. - split, gray(166))] {
            if width <= 0. {
                continue;
            }
            let src = Rect(offset * t.w as f32, 0., width * t.w as f32, -(t.h as f32));
            let dst = Rect(r.0 + offset * r.2, r.1, width * r.2, r.3);
            unsafe { DrawTexturePro(t, src, dst, V::default(), 0., tint) }
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn waveform_preserves_peaks_and_uses_relative_band_rms() {
        let low = Bin {
            peak: 0.9,
            bands: [9., 0., 0.],
            ..Default::default()
        };
        let mid = Bin {
            peak: 0.5,
            bands: [0., 1., 0.],
            ..Default::default()
        };
        let pixel = Bin::column(&[low, mid], 0, 1);
        assert_eq!(pixel.peak, 0.9);
        assert_eq!(pixel.weights(), [0.75, 0.25, 0.]);
        assert_eq!(Bin::default().weights(), [0.; 3]);
    }
}
