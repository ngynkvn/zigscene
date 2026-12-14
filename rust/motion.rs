use crate::{audio::onset, exp, sqrt};
#[repr(C)]
#[derive(Default)]
pub struct Motion {
    pub(crate) energy: f32,
    pub(crate) pulse: f32,
    pub(crate) previous: f32,
}
#[repr(C)]
pub struct Response {
    pub(crate) gain: f32,
    pub(crate) compression: f32,
    pub(crate) attack: f32,
    pub(crate) release: f32,
    pub(crate) decay: f32,
}

#[unsafe(no_mangle)]
pub extern "C" fn zs_motion(state: &mut Motion, cfg: &Response, dt: f32, rms: f32, beat: bool) {
    let dt = dt.clamp(0., 0.1);
    let level = rms.max(0.) * cfg.gain;
    let target = (level / (1. + cfg.compression * level)).clamp(0., 1.5);
    let tau = if target > state.energy {
        cfg.attack
    } else {
        cfg.release
    };
    state.energy += (target - state.energy) * (1. - exp(-dt / tau.max(0.001)));
    if beat || onset(rms, state.previous) {
        state.energy = state.energy.max(target);
    }
    state.previous = rms;
    state.pulse = if beat {
        1.
    } else {
        state.pulse * exp(-dt / cfg.decay.max(0.001))
    };
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn zs_halo(
    levels: &mut [f32; 96],
    phase: &mut f32,
    dt: f32,
    bins: *const f32,
    len: usize,
    spin: f32,
) {
    // SAFETY: the host lends a valid spectrum slice, possibly empty.
    let bins = if len == 0 {
        &[]
    } else {
        unsafe { core::slice::from_raw_parts(bins, len) }
    };
    let dt = dt.clamp(0., 0.1);
    let turn = core::f32::consts::TAU;
    *phase = (*phase + dt * spin) % turn;
    if *phase < 0. {
        *phase += turn;
    }
    let attack = 1. - exp(-dt / 0.012);
    let release = 1. - exp(-dt / 0.09);
    for (i, level) in levels.iter_mut().enumerate() {
        let start = 1 + 3 * i;
        let peak = bins[start.min(len)..(start + 3).min(len)]
            .iter()
            .copied()
            .fold(0., f32::max);
        let root = sqrt(peak);
        let target = (root / (1. + root)).clamp(0., 1.);
        *level += (target - *level) * if target > *level { attack } else { release };
    }
}
