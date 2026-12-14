//! The desktop and Emscripten entry points share a single frame scheduler.
//! Host calls are synchronous and confined to the window thread.
use crate::exp;
use core::ffi::c_void;

type Context = *mut c_void;
#[repr(C)]
#[derive(Default)]
pub struct View {
    width: f32,
    height: f32,
    left: f32,
    top: f32,
    right: f32,
    bottom: f32,
    canvas_width: f32,
    canvas_height: f32,
}
#[repr(C)]
#[derive(Default)]
pub struct Window {
    width: f32,
    height: f32,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    scale: f32,
    previous_left: f32,
    scene_only: bool,
}

impl Window {
    fn layout(&self, dt: f32) -> View {
        let width = self.width.max(1.);
        let height = self.height.max(1.);
        if self.scene_only {
            return View {
                width,
                height,
                canvas_width: width,
                canvas_height: height,
                ..View::default()
            };
        }
        let target = self.x * self.scale;
        let next = self.previous_left
            + (target - self.previous_left) * (1. - exp(-dt.clamp(0., 0.1) / 0.12));
        let left = if (target - next).abs() < 0.25 {
            target
        } else {
            next
        };
        View {
            width,
            height,
            left,
            top: self.y * self.scale,
            right: (width - (self.x + self.w) * self.scale).max(0.),
            bottom: height - (self.y + self.h) * self.scale,
            canvas_width: ((self.w * self.scale + 0.5) as i32).max(1) as f32,
            canvas_height: ((self.h * self.scale + 0.5) as i32).max(1) as f32,
        }
    }
}

#[repr(C)]
pub struct Host {
    closing: unsafe extern "C" fn(Context) -> bool,
    begin: unsafe extern "C" fn(Context) -> f32,
    inputs: unsafe extern "C" fn(Context),
    analyze: unsafe extern "C" fn(Context, f32),
    window: unsafe extern "C" fn(Context, &mut Window),
    draw: unsafe extern "C" fn(Context, f32, &View),
    finish: unsafe extern "C" fn(Context, f32),
}

/// # Safety
/// The caller must own the live application and its display context for this
/// call. None of the callbacks may keep references to frame-local data.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zs_frame(app: Context, host: &Host) {
    unsafe {
        let dt = (host.begin)(app);
        (host.inputs)(app);
        (host.analyze)(app, dt);
        let mut window = Window::default();
        (host.window)(app, &mut window);
        let view = window.layout(dt);
        (host.draw)(app, dt, &view);
        (host.finish)(app, dt);
    }
}

/// # Safety
/// Same ownership requirements as [zs_frame] for the whole window lifetime.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zs_run(app: Context, host: &Host) {
    unsafe {
        while !(host.closing)(app) {
            zs_frame(app, host);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn split_and_fullscreen() {
        let mut screen = Window {
            width: 1280.,
            height: 800.,
            x: 320.,
            y: 40.,
            w: 345.6,
            h: 610.,
            scale: 1.,
            ..Default::default()
        };
        let view = screen.layout(0.016);
        assert_eq!((view.canvas_width, view.canvas_height), (346., 610.));
        assert!(view.left > 0. && view.left < 320.);
        screen.scene_only = true;
        let view = screen.layout(0.016);
        assert_eq!(
            (view.left, view.canvas_width, view.canvas_height),
            (0., 1280., 800.)
        );
    }
}
