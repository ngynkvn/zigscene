//! Audio and motion channels, oscillators, envelope followers and patch ordering.
use crate::exp;

unsafe extern "C" {
    fn sinf(x: f32) -> f32;
}

#[repr(C)]
pub struct Lfo {
    pub(crate) shape: u8,
    pub(crate) rate: f32,
    pub(crate) phase: f32,
}
#[repr(C)]
pub struct Envelope {
    pub(crate) source: u8,
    pub(crate) gain: f32,
    pub(crate) attack: f32,
    pub(crate) release: f32,
    pub(crate) value: f32,
}

#[unsafe(no_mangle)]
pub extern "C" fn zs_lfo(lfo: &mut Lfo, dt: f32, offset: f32) -> f32 {
    lfo.phase = (lfo.phase + dt * lfo.rate) % 1.;
    let p = (lfo.phase + offset) % 1.;
    let p = if p < 0. { p + 1. } else { p };
    match lfo.shape {
        // SAFETY: sinf is a scalar math function.
        0 => 0.5 + 0.5 * unsafe { sinf(p * core::f32::consts::TAU) },
        1 => 1. - (p * 2. - 1.).abs(),
        2 => p,
        _ => {
            if p < 0.5 {
                1.
            } else {
                0.
            }
        }
    }
}

// Inputs are RMS, bass, mid, high, peak, motion energy and pulse, in Channel order.
// The host clamps all configuration and dt before stepping the bus.
#[unsafe(no_mangle)]
pub extern "C" fn zs_signals(
    dt: f32,
    input: &[f32; 7],
    lfos: &mut [Lfo; 2],
    envs: &mut [Envelope; 2],
    values: &mut [f32; 11],
) {
    let clean = |v: f32| if v.is_finite() { v.max(0.) } else { 0. };
    for (i, scale) in [6., 5., 6., 8.].iter().enumerate() {
        values[i] = (1. - exp(-clean(input[i]) * scale)).clamp(0., 1.);
    }
    values[4] = clean(input[4]).min(1.);
    values[5] = (clean(input[5]) / 1.5).min(1.);
    values[6] = clean(input[6]).min(1.);
    for (i, lfo) in lfos.iter_mut().enumerate() {
        values[7 + i] = zs_lfo(lfo, dt, 0.);
    }
    for (i, env) in envs.iter_mut().enumerate() {
        let target = (values[env.source as usize] * env.gain).clamp(0., 1.);
        let tau = if target > env.value {
            env.attack
        } else {
            env.release
        };
        let blend = 1. - exp(-dt / tau.max(0.001));
        env.value = (env.value + (target - env.value) * blend).clamp(0., 1.);
        values[9 + i] = env.value;
    }
}

// One outgoing bit per destination deduplicates wires and parameter connections.
// Ascending bit scans preserve the editor's FIFO tie-breaking for independent nodes.
#[unsafe(no_mangle)]
pub extern "C" fn zs_order(edges: &[u32; 32], count: usize, order: &mut [usize; 32]) -> usize {
    let mut remaining = [0u8; 32];
    let destinations = |mut mask: u32| {
        core::iter::from_fn(move || {
            if mask == 0 {
                return None;
            }
            let bit = mask.trailing_zeros() as usize;
            mask &= mask - 1;
            Some(bit)
        })
    };
    for &mask in &edges[..count] {
        for dst in destinations(mask) {
            remaining[dst] += 1;
        }
    }
    let mut tail = 0;
    for (idx, &degree) in remaining[..count].iter().enumerate() {
        if degree == 0 {
            order[tail] = idx;
            tail += 1;
        }
    }
    let mut head = 0;
    while head < tail {
        for dst in destinations(edges[order[head]]) {
            remaining[dst] -= 1;
            if remaining[dst] == 0 {
                order[tail] = dst;
                tail += 1;
            }
        }
        head += 1;
    }
    tail
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn fifo_and_cycle() {
        let mut edges = [0; 32];
        edges[0] = 1 << 2;
        edges[1] = 1 << 3;
        let mut out = [0; 32];
        assert_eq!(zs_order(&edges, 5, &mut out), 5);
        assert_eq!(&out[..5], &[0, 1, 4, 2, 3]);
        edges[3] = 1 << 1;
        assert_eq!(zs_order(&edges, 5, &mut out), 3);
        assert_eq!(&out[..3], &[0, 4, 2]);
    }
}
