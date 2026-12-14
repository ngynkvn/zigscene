//! Session-only desktop pet window. Keep its position separate from the editor.
use super::*;

const RESIZABLE: u32 = 4;
const UNDECORATED: u32 = 8;
const BORDERLESS: u32 = 0x8000;
const TITLE: &CStr = c"zigscene pet - Right-click for controls / Esc to quit";

pub struct Pet {
    home: V,
    controls: V,
    pending: bool,
    drag: Option<(V, V)>,
}
impl Default for Pet {
    fn default() -> Self {
        Self {
            home: V::default(),
            controls: V(1024., 768.),
            pending: false,
            drag: None,
        }
    }
}

fn monitor() -> (V, V) {
    unsafe {
        let m = GetCurrentMonitor();
        (
            GetMonitorPosition(m),
            V(GetMonitorWidth(m) as f32, GetMonitorHeight(m) as f32),
        )
    }
}
fn move_to(p: V) {
    unsafe { SetWindowPosition(p.0.round() as i32, p.1.round() as i32) }
}
fn fit(pos: V, size: V, origin: V, screen: V) -> V {
    V(
        pos.0
            .clamp(origin.0, origin.0 + (screen.0 - size.0).max(0.)),
        pos.1.clamp(
            origin.1 + 32.,
            origin.1 + (screen.1 - size.1 - 48.).max(32.),
        ),
    )
}

#[cfg(windows)]
fn cursor(_win: V) -> Option<V> {
    // Window movement can leave the most recent relative mouse event stale.
    #[repr(C)]
    #[derive(Default)]
    struct Point(i32, i32);
    unsafe extern "system" {
        fn GetCursorPos(p: *mut Point) -> i32;
    }
    let mut p = Point::default();
    (unsafe { GetCursorPos(&mut p) } != 0).then_some(V(p.0 as f32, p.1 as f32))
}
#[cfg(not(windows))]
fn cursor(win: V) -> Option<V> {
    use std::ffi::c_void;
    unsafe extern "C" {
        fn glfwGetCurrentContext() -> *mut c_void;
        fn glfwGetCursorPos(window: *mut c_void, x: *mut f64, y: *mut f64);
    }
    let window = unsafe { glfwGetCurrentContext() };
    if window.is_null() {
        return None;
    }
    let (mut x, mut y) = (0., 0.);
    unsafe { glfwGetCursorPos(window, &mut x, &mut y) }
    Some(V(win.0 + x as f32, win.1 + y as f32))
}

pub fn place() {
    let (origin, screen) = monitor();
    move_to(V(origin.0 + screen.0 - 432., origin.1 + screen.1 - 472.));
    unsafe { SetWindowTitle(TITLE.as_ptr()) }
}
impl App {
    pub(super) fn pet_controls(&mut self) {
        self.pet_window.drag = None;
        self.net.cancel();
        self.ui.clear_focus();
        self.resize = false;
        self.compact = !self.compact;
        let state = &mut self.pet_window;
        unsafe {
            if self.compact {
                if IsWindowState(BORDERLESS) {
                    ToggleBorderlessWindowed()
                }
                if IsWindowMaximized() {
                    RestoreWindow()
                }
                state.controls = V(GetScreenWidth() as f32, GetScreenHeight() as f32);
                SetWindowMinSize(400, 400);
                ClearWindowState(RESIZABLE);
                SetWindowState(UNDECORATED);
                SetWindowSize(400, 400);
                move_to(state.home);
                SetWindowTitle(TITLE.as_ptr());
            } else {
                state.home = GetWindowPosition();
                let (origin, screen) = monitor();
                ClearWindowState(UNDECORATED);
                SetWindowState(RESIZABLE);
                SetWindowMinSize(640, 480);
                let size = V(
                    state.controls.0.min(screen.0),
                    state.controls.1.min((screen.1 - 80.).max(480.)),
                );
                SetWindowSize(size.0 as i32, size.1 as i32);
                move_to(fit(state.home, size, origin, screen));
                SetWindowTitle(
                    c"zigscene controls - Right-click the scene to return to pet".as_ptr(),
                );
                if self.tab == 0 {
                    self.tab = 1;
                }
            }
        }
    }
    pub(super) fn pet_input(&mut self, layout: Layout) {
        if self.ui.right {
            self.pet_window.pending = self.compact
                || (self.menu.is_none()
                    && layout.canvas.has(self.ui.mouse)
                    && (!self.net.open || self.net.split));
        }
        // A press used to open the editor must never reset the slider under it.
        if unsafe { IsMouseButtonReleased(1) } && std::mem::take(&mut self.pet_window.pending) {
            self.pet_controls();
            self.ui.right = false;
            return;
        }
        if !self.compact {
            return;
        }
        if !self.ui.held || !unsafe { IsWindowFocused() } {
            self.pet_window.drag = None;
            return;
        }
        let win = unsafe { GetWindowPosition() };
        let Some(global) = cursor(win) else {
            self.pet_window.drag = None;
            return;
        };
        if self.ui.click {
            self.pet_window.drag = Some((global, win))
        }
        if let Some((start, home)) = self.pet_window.drag {
            move_to(V(home.0 + global.0 - start.0, home.1 + global.1 - start.1))
        }
    }
    pub(super) fn pet_hint(&self) {
        if self.pet_window.drag.is_some() || !unsafe { IsCursorOnScreen() } {
            return;
        }
        let r = Rect(16., 358., 368., 26.);
        round(r, 7., gray(48));
        self.ui.label(
            r,
            "Drag to move  /  Right-click for controls",
            13.,
            MUTED,
            true,
        );
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn controls_fit_near_edges_and_on_secondary_monitors() {
        let V(x, y) = fit(
            V(-100., 1000.),
            V(1024., 768.),
            V(-1920., 0.),
            V(1920., 1080.),
        );
        assert_eq!((x, y), (-1024., 264.));
        let V(x, y) = fit(V(1008., 428.), V(1024., 768.), V(0., 0.), V(1440., 900.));
        assert_eq!((x, y), (416., 84.));
    }
}
