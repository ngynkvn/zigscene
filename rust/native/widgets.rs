use super::ffi::*;
use std::ffi::CString;
pub const fn gray(x: u8) -> Color {
    Color(x, x, x, 255)
}
pub const TEXT: Color = gray(232);
pub const MUTED: Color = gray(166);
pub const GREEN: Color = Color(119, 225, 203, 255);
pub const AMBER: Color = Color(250, 177, 105, 255);
pub const BLUE: Color = Color(128, 173, 252, 255);
pub fn key(k: i32) -> bool {
    unsafe { IsKeyPressed(k) }
}
pub fn hit(c: char) -> bool {
    key(c as i32)
}
pub fn down(k: i32) -> bool {
    unsafe { IsKeyDown(k) }
}
pub fn cmd() -> bool {
    [341, 345, 343, 347].into_iter().any(|k| down(k) || key(k))
}
pub fn shift() -> bool {
    down(340) || down(344) || key(340) || key(344)
}
pub fn line(a: V, b: V, w: f32, c: Color) {
    unsafe { DrawLineEx(a, b, w, c) }
}
pub fn fill(r: Rect, c: Color) {
    unsafe { DrawRectangleRec(r, c) }
}
pub fn outline(r: Rect, c: Color) {
    unsafe { DrawRectangleLinesEx(r, 1., c) }
}
pub fn round(r: Rect, radius: f32, c: Color) {
    unsafe { DrawRectangleRounded(r, 2. * radius / r.2.min(r.3).max(1.), 8, c) }
}
pub fn dot(p: V, r: f32, c: Color) {
    unsafe { DrawCircleV(p, r, c) }
}
pub fn bezier(a: V, b: V, c: Color) {
    let dx = ((b.0 - a.0).abs() * 0.5).max(24.);
    let mut prev = a;
    for i in 1..=26 {
        let t = i as f32 / 26.;
        let u = 1. - t;
        let p = V(
            a.0 * u * u * u
                + 3. * (a.0 + dx) * t * u * u
                + 3. * (b.0 - dx) * t * t * u
                + b.0 * t * t * t,
            a.1 + (b.1 - a.1) * t * t * (3. - 2. * t),
        );
        line(prev, p, 1.8, c);
        prev = p;
    }
}
pub struct Ui {
    font: Font,
    pub mouse: V,
    pub click: bool,
    pub right: bool,
    pub held: bool,
    pub released: bool,
    pub wheel: f32,
    pub scale: f32,
    pub blocked: bool,
    clip: Option<Rect>,
    focus: usize,
    count: usize,
    drag: usize,
}
impl Ui {
    pub fn new() -> Self {
        let data = include_bytes!("../../src/gui/assets/Lato-Regular.ttf");
        let font = unsafe {
            LoadFontFromMemory(
                c".ttf".as_ptr(),
                data.as_ptr(),
                data.len() as i32,
                28,
                std::ptr::null(),
                0,
            )
        };
        unsafe { SetTextureFilter(font.3, 1) }
        Self {
            font,
            mouse: V::default(),
            click: false,
            right: false,
            held: false,
            released: false,
            wheel: 0.,
            scale: 1.,
            blocked: false,
            clip: None,
            focus: 0,
            count: 0,
            drag: 0,
        }
    }
    pub fn begin(&mut self, scale: f32, tab: bool) {
        self.scale = scale;
        unsafe {
            let p = GetMousePosition();
            self.mouse = V(p.0 / scale, p.1 / scale);
            self.click = IsMouseButtonPressed(0);
            self.right = IsMouseButtonPressed(1);
            self.held = IsMouseButtonDown(0);
            self.released = IsMouseButtonReleased(0);
            self.wheel = GetMouseWheelMove();
        }
        if !self.held {
            self.drag = 0;
        }
        if self.click || key(256) {
            self.focus = 0
        }
        if tab && key(258) && self.count > 0 {
            self.focus = if shift() {
                if self.focus <= 1 {
                    self.count
                } else {
                    self.focus - 1
                }
            } else {
                self.focus % self.count + 1
            }
        }
        self.count = 0;
    }
    pub fn clear_focus(&mut self) {
        self.focus = 0;
        self.drag = 0;
    }
    pub fn focused(&self) -> bool {
        self.focus != 0
    }
    pub fn hover(&self, r: Rect) -> bool {
        !self.blocked && r.has(self.mouse) && self.clip.is_none_or(|clip| clip.has(self.mouse))
    }
    pub fn clip(&mut self, r: Rect) {
        self.clip = Some(r);
        let s = self.scale;
        unsafe {
            BeginScissorMode(
                (r.0 * s) as i32,
                (r.1 * s) as i32,
                (r.2 * s) as i32,
                (r.3 * s) as i32,
            )
        }
    }
    pub fn end_clip(&mut self) {
        self.clip = None;
        unsafe { EndScissorMode() }
    }
    pub fn label(&self, r: Rect, text: &str, size: f32, color: Color, center: bool) {
        if r.2 <= 2.
            || self
                .clip
                .is_some_and(|c| r.1 + r.3 < c.1 || r.1 > c.1 + c.3)
        {
            return;
        }

        let mut value = CString::new(text).unwrap_or_default();
        let measure = |v: &CString| unsafe { MeasureTextEx(self.font, v.as_ptr(), size, 0.).0 };
        let mut width = measure(&value);
        if width > r.2 - 2. {
            // Find the longest prefix on a UTF-8 boundary without a linear scan
            // of progressively shorter file names, log messages or Lua errors.
            let mut lo = 0;
            let mut hi = text.len();
            while lo < hi {
                let mid = text.ceil_char_boundary(lo + (hi - lo).div_ceil(2));
                let prefix = CString::new(&text[..mid]).unwrap_or_default();
                if measure(&prefix) <= r.2 - 2. {
                    lo = mid
                } else {
                    hi = text.floor_char_boundary(mid - 1)
                }
            }
            value = CString::new(&text[..lo]).unwrap_or_default();
            width = measure(&value);
        }
        let pos = V(
            (r.0 + if center { (r.2 - width) / 2. } else { 0. }).round(),
            (r.1 + (r.3 - size) / 2.).round(),
        );
        unsafe { DrawTextEx(self.font, value.as_ptr(), pos, size, 0., color) }
    }
    pub fn text(&self, r: Rect, s: &str, c: Color) {
        self.label(r, s, 12., c, false)
    }
    pub fn button(&mut self, r: Rect, s: &str, active: bool) -> bool {
        self.count += 1;
        let focused = self.count == self.focus && !self.blocked;
        let hover = self.hover(r);
        round(
            r,
            3.,
            if active || focused {
                GREEN
            } else if hover {
                gray(125)
            } else {
                gray(86)
            },
        );
        round(
            Rect(r.0 + 1., r.1 + 1., r.2 - 2., r.3 - 2.),
            3.,
            if active {
                gray(78)
            } else if hover {
                gray(70)
            } else {
                gray(58)
            },
        );
        self.label(Rect(r.0 + 3., r.1, r.2 - 6., r.3), s, 12., TEXT, true);
        hover && self.click || focused && (key(257) || key(32))
    }
    pub fn slider(
        &mut self,
        r: Rect,
        label: &str,
        v: &mut f32,
        lo: f32,
        hi: f32,
        reset: f32,
    ) -> bool {
        self.count += 1;
        let hover = self.hover(r);
        let focus = self.focus == self.count && !self.blocked;
        let start = *v;
        if hover && self.click {
            self.drag = self.count
        }
        if hover && self.right {
            *v = reset
        }
        if self.held && self.drag == self.count && !self.blocked {
            *v = lo + (hi - lo) * ((self.mouse.0 - r.0) / r.2).clamp(0., 1.)
        }
        if focus {
            *v = (*v + (key(262) as i32 - key(263) as i32) as f32 * (hi - lo) * 0.01).clamp(lo, hi);
        }
        let t = ((*v - lo) / (hi - lo)).clamp(0., 1.);
        fill(r, gray(38));
        fill(Rect(r.0, r.1, r.2 * t, r.3), Color(48, 85, 81, 255));
        fill(Rect(r.0, r.1 + r.3 - 2., r.2 * t, 2.), GREEN);
        if hover || focus {
            outline(r, GREEN)
        }
        self.text(Rect(r.0 + 6., r.1, r.2 - 66., r.3), label, TEXT);
        self.label(
            Rect(r.0 + r.2 - 62., r.1, 62., r.3),
            &format!("{:.3}", *v),
            11.,
            TEXT,
            true,
        );
        start != *v
    }
}
impl Drop for Ui {
    fn drop(&mut self) {
        unsafe { UnloadFont(self.font) }
    }
}
