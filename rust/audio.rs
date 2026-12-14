//! One fixed-size analysis window per update, with peak and beat detection
//! across all blocks in the batch. Stereo PCM is never modified.
use crate::{exp, sqrt};

pub const N: usize = 1024;
const RATE: usize = 44100;
const HISTORY: usize = RATE / N;
const BASS_END: usize = 250 * N / RATE + 1;
const MID_END: usize = 4000 * N / RATE + 1;
type Block = [f32; N * 2];
include!(concat!(env!("OUT_DIR"), "/fft.rs"));

#[repr(C)]
#[derive(Default)]
pub struct Analysis {
    beats: Beats,
    pub(crate) previous: f32,
    pub(crate) idle: f32,
    pub(crate) rms: f32,
    pub(crate) peak: f32,
    pub(crate) clip: f32,
    pub(crate) bands: [f32; 3],
    pub(crate) beat: bool,
}

#[repr(C)]
struct Beats {
    history: [f32; HISTORY],
    cursor: usize,
    len: usize,
    cooldown: usize,
    above: bool,
}

impl Default for Beats {
    fn default() -> Self {
        Self {
            history: [0.; HISTORY],
            cursor: 0,
            len: 0,
            cooldown: 0,
            above: false,
        }
    }
}

impl Beats {
    fn step(&mut self, energy: f32) -> bool {
        let energy = if energy.is_finite() {
            energy.max(0.)
        } else {
            0.
        };
        let history = &self.history[..self.len];
        let above = self.len >= 8 && energy >= 1e-8 && {
            let mean = history.iter().sum::<f32>() / self.len as f32;
            let variance = history.iter().map(|e| (e - mean) * (e - mean)).sum::<f32>()
                / (self.len - 1) as f32;
            energy > (1.5142857 - 0.0025714 * variance).max(1.) * mean
        };
        self.history[self.cursor] = energy;
        self.cursor = (self.cursor + 1) % HISTORY;
        self.len = (self.len + 1).min(HISTORY);
        self.cooldown = self.cooldown.saturating_sub(1);
        let hit = above && !self.above && self.cooldown == 0;
        self.above = above;
        if hit {
            self.cooldown = 8;
        }
        hit
    }
}

pub fn onset(rms: f32, previous: f32) -> bool {
    rms > (previous * 1.35).max(0.0001)
}

fn finite(v: f32) -> f32 {
    if v.is_finite() { v } else { 0. }
}

fn transform(data: &mut [[f32; 2]; N], bins: &mut [f32; N / 2]) -> [f32; 3] {
    for (sample, w) in data.iter_mut().zip(HANN.iter()) {
        sample[0] *= w;
    }
    for i in 0..N {
        let j = i.reverse_bits() >> (usize::BITS - N.ilog2());
        if i < j {
            data.swap(i, j);
        }
    }
    // Fixed stage sizes let the compiler unroll small butterflies and
    // vectorize the later stages without changing the summation order.
    #[inline(always)]
    fn stage<const SIZE: usize>(data: &mut [[f32; 2]; N]) {
        for group in data.as_chunks_mut::<SIZE>().0 {
            let (a, b) = group.split_at_mut(SIZE / 2);
            for (k, (u, v)) in a.iter_mut().zip(b).enumerate() {
                let [c, s] = ROTATIONS[k * (N / SIZE)];
                let re = c * v[0] - s * v[1];
                let im = c * v[1] + s * v[0];
                *v = [u[0] - re, u[1] - im];
                *u = [u[0] + re, u[1] + im];
            }
        }
    }
    stage::<2>(data);
    stage::<4>(data);
    stage::<8>(data);
    stage::<16>(data);
    stage::<32>(data);
    stage::<64>(data);
    stage::<128>(data);
    stage::<256>(data);
    stage::<512>(data);
    stage::<1024>(data);
    for (bin, [re, im]) in bins.iter_mut().zip(data.iter()) {
        *bin = sqrt(re * re + im * im) / N as f32;
    }
    let amplitude = |band: &[f32]| sqrt(band.iter().map(|x| x * x).sum());
    [
        amplitude(&bins[1..BASS_END]),
        amplitude(&bins[BASS_END..MID_END]),
        amplitude(&bins[MID_END..]),
    ]
}

#[repr(C)]
pub struct Settings {
    pub(crate) dt: f32,
    pub(crate) gain: f32,
    pub(crate) blend: f32,
    pub(crate) held: bool,
}

impl Analysis {
    pub(crate) fn update(
        &mut self,
        blocks: &[Block],
        wave: &mut [f32; N],
        bins: &mut [f32; N / 2],
        settings: &Settings,
    ) {
        let elapsed = settings.dt.max(0.);
        self.beat = false;
        self.clip = (self.clip - elapsed).max(0.);
        self.peak *= exp(-4. * elapsed);
        if blocks.is_empty() {
            let held = self.idle < 0.12;
            self.idle += elapsed;
            if held && self.idle >= 0.12 {
                *self = Self {
                    idle: self.idle,
                    clip: self.clip,
                    ..Self::default()
                };
                wave.fill(0.);
                bins.fill(0.);
            }
            return;
        }
        self.idle = 0.;
        self.rms = 0.;
        let blend = if settings.held { 0.98 } else { settings.blend };
        let mut data = [[0.; 2]; N];
        for pcm in blocks {
            let mut sums = [0.0f32; 4];
            let mut peaks = [0.0f32; 4];
            // Match the reference four-lane reduction, including its rounding.
            for (stereo, bins) in pcm
                .as_chunks::<8>()
                .0
                .iter()
                .zip(data.as_chunks_mut::<4>().0)
            {
                for lane in 0..4 {
                    let l = finite(stereo[2 * lane]);
                    let r = finite(stereo[2 * lane + 1]);
                    peaks[lane] = peaks[lane].max(l.abs().max(r.abs()));
                    sums[lane] += l * l + r * r;
                    bins[lane][0] = l + r;
                }
            }
            let peak = peaks.into_iter().fold(0.0, f32::max);
            let energy = (sums[0] + sums[1] + sums[2] + sums[3]) / (N * 2) as f32;
            let rms = sqrt(energy);
            let snap = !settings.held && onset(rms, self.previous);
            for (value, bin) in wave.iter_mut().zip(&data) {
                let mono = bin[0] * 0.5;
                *value = if snap {
                    mono * settings.gain
                } else {
                    blend * *value + (1. - blend) * mono * settings.gain
                }
                .clamp(-2., 2.);
            }
            self.previous = rms;
            self.rms = self.rms.max(rms);
            self.beat |= self.beats.step(energy);
            self.peak = self.peak.max(peak).min(1.);
            if peak >= 1. {
                self.clip = 1.;
            }
        }
        self.bands = transform(&mut data, bins);
    }
}

// SAFETY: the host supplies count initialized, aligned stereo blocks (0..=4)
// and disjoint output buffers, valid for the duration of the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zs_analyze(
    state: &mut Analysis,
    blocks: *const Block,
    count: usize,
    wave: &mut [f32; N],
    bins: &mut [f32; N / 2],
    settings: &Settings,
) {
    let pcm = unsafe { core::slice::from_raw_parts(blocks, count) };
    state.update(pcm, wave, bins, settings);
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn newest_tone_and_batch_peak_expire_together() {
        let mut state = Analysis::default();
        let mut wave = [0.; N];
        let mut bins = [0.; N / 2];
        let tone = core::array::from_fn(|i| {
            0.5 * (core::f32::consts::TAU * 64. * (i / 2) as f32 / N as f32).sin()
        });
        let mut cfg = Settings {
            dt: 0.01,
            gain: 1.,
            blend: 0.55,
            held: false,
        };
        state.update(&[[1.; 2 * N], tone], &mut wave, &mut bins, &cfg);
        assert!((bins[64] - 0.5).abs() < 1e-5);
        assert!(state.bands[1] > 0.6 && state.bands[0] < 0.001 && state.bands[2] < 0.001);
        assert_eq!(state.rms, 1.);
        cfg.dt = 0.125;
        state.update(&[], &mut wave, &mut bins, &cfg);
        assert_eq!(bins, [0.; N / 2]);
        assert_eq!(wave, [0.; N]);
        assert_eq!(state.clip, 0.875);
    }
    #[test]
    fn beat_has_warmup_cooldown_and_edge_trigger() {
        let mut beats = Beats::default();
        for _ in 0..8 {
            assert!(!beats.step(0.));
        }
        assert!(beats.step(1.));
        assert!(!beats.step(1.));
        assert!(!beats.step(0.));
        assert!(!beats.step(1.));
        for _ in 0..10 {
            assert!(!beats.step(0.));
        }
        assert!(beats.step(1.));
    }
}
