//! ABI of the pinned raylib revision. Only window-thread code touches GPU handles.
#![allow(non_snake_case)]
use std::ffi::{c_char, c_void};
#[repr(C)]
#[derive(Clone, Copy, Default, Debug)]
pub struct V(pub f32, pub f32);
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct V3(pub f32, pub f32, pub f32);
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Rect(pub f32, pub f32, pub f32, pub f32);
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Color(pub u8, pub u8, pub u8, pub u8);
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Camera(pub V3, pub V3, pub V3, pub f32, pub i32);
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Texture {
    pub id: u32,
    pub w: i32,
    pub h: i32,
    mips: i32,
    format: i32,
}
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Target {
    pub id: u32,
    pub tex: Texture,
    depth: Texture,
}
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Shader {
    pub id: u32,
    locations: *mut i32,
}
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Font(i32, i32, i32, pub Texture, *mut Rect, *mut c_void);
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Image(pub *mut c_void, pub i32, pub i32, i32, i32);
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Files(pub u32, pub *mut *mut c_char);
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Stream(*mut c_void, *mut c_void, u32, u32, u32);
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Music {
    stream: Stream,
    count: u32,
    pub looping: bool,
    kind: i32,
    data: *mut c_void,
}
impl Music {
    pub fn last_position(self, duration: f32) -> f32 {
        let rate = self.stream.2;
        (duration - if rate > 0 { 1. / rate as f32 } else { 0. }).max(0.)
    }
}
type AudioCallback = extern "C" fn(*mut c_void, u32);
pub const WHITE: Color = Color(255, 255, 255, 255);
pub const BLANK: Color = Color(0, 0, 0, 0);
impl Rect {
    pub fn has(self, p: V) -> bool {
        p.0 >= self.0 && p.0 < self.0 + self.2 && p.1 >= self.1 && p.1 < self.1 + self.3
    }
    pub fn center(self) -> V {
        V(self.0 + self.2 * 0.5, self.1 + self.3 * 0.5)
    }
}
unsafe extern "C" {
    pub fn SetConfigFlags(flags: u32);
    pub fn InitWindow(width: i32, height: i32, title: *const c_char);
    pub fn CloseWindow();
    pub fn WindowShouldClose() -> bool;
    pub fn IsWindowReady() -> bool;
    pub fn GetScreenWidth() -> i32;
    pub fn GetScreenHeight() -> i32;
    pub fn GetMonitorWidth(monitor: i32) -> i32;
    pub fn GetMonitorHeight(monitor: i32) -> i32;
    pub fn GetMonitorPosition(monitor: i32) -> V;
    pub fn IsWindowState(flag: u32) -> bool;
    pub fn IsWindowMaximized() -> bool;
    pub fn IsWindowFocused() -> bool;
    pub fn IsCursorOnScreen() -> bool;
    pub fn RestoreWindow();
    pub fn SetWindowTitle(title: *const c_char);
    pub fn GetCurrentMonitor() -> i32;
    pub fn GetWindowPosition() -> V;
    pub fn SetWindowMinSize(width: i32, height: i32);
    pub fn SetWindowState(flags: u32);
    pub fn ClearWindowState(flags: u32);
    pub fn SetWindowSize(width: i32, height: i32);
    pub fn SetWindowPosition(x: i32, y: i32);
    pub fn SetWindowOpacity(opacity: f32);
    pub fn SetExitKey(key: i32);
    pub fn ToggleBorderlessWindowed();
    pub fn HideCursor();
    pub fn ShowCursor();
    pub fn SetTargetFPS(fps: i32);
    pub fn GetFrameTime() -> f32;
    pub fn GetFPS() -> i32;
    pub fn GetTime() -> f64;
    pub fn BeginDrawing();
    pub fn EndDrawing();
    pub fn ClearBackground(color: Color);
    pub fn SetMousePosition(x: i32, y: i32);
    pub fn GetMousePosition() -> V;
    pub fn GetMouseDelta() -> V;
    pub fn GetMouseWheelMove() -> f32;
    pub fn IsKeyDown(key: i32) -> bool;
    pub fn IsKeyPressed(key: i32) -> bool;
    pub fn IsMouseButtonDown(button: i32) -> bool;
    pub fn IsMouseButtonPressed(button: i32) -> bool;
    pub fn IsMouseButtonReleased(button: i32) -> bool;
    pub fn GetClipboardText() -> *const c_char;
    pub fn GetCharPressed() -> i32;
    pub fn GetKeyPressed() -> i32;
    pub fn IsFileDropped() -> bool;
    pub fn LoadDroppedFiles() -> Files;
    pub fn UnloadDroppedFiles(files: Files);
    pub fn LoadFontFromMemory(
        fileType: *const c_char,
        fileData: *const u8,
        dataSize: i32,
        fontSize: i32,
        codepoints: *const i32,
        codepointCount: i32,
    ) -> Font;
    pub fn UnloadFont(font: Font);
    pub fn MeasureTextEx(font: Font, text: *const c_char, fontSize: f32, spacing: f32) -> V;
    pub fn DrawTextEx(
        font: Font,
        text: *const c_char,
        position: V,
        fontSize: f32,
        spacing: f32,
        tint: Color,
    );
    pub fn DrawText(text: *const c_char, posX: i32, posY: i32, fontSize: i32, color: Color);
    pub fn SetTextureFilter(texture: Texture, filter: i32);
    pub fn DrawLineEx(startPos: V, endPos: V, thick: f32, color: Color);
    pub fn DrawCircleV(center: V, radius: f32, color: Color);
    pub fn DrawRing(
        center: V,
        innerRadius: f32,
        outerRadius: f32,
        startAngle: f32,
        endAngle: f32,
        segments: i32,
        color: Color,
    );
    pub fn DrawRectangleRec(rec: Rect, color: Color);
    pub fn DrawRectangleRounded(rec: Rect, roundness: f32, segments: i32, color: Color);
    pub fn DrawRectangleLinesEx(rec: Rect, thick: f32, color: Color);
    pub fn DrawRectangleGradientEx(rec: Rect, col1: Color, col2: Color, col3: Color, col4: Color);
    pub fn DrawTriangle(v1: V, v2: V, v3: V, color: Color);
    pub fn BeginMode3D(camera: Camera);
    pub fn EndMode3D();
    pub fn DrawSphereWires(centerPos: V3, radius: f32, rings: i32, slices: i32, color: Color);
    pub fn DrawSphereEx(centerPos: V3, radius: f32, rings: i32, slices: i32, color: Color);
    pub fn DrawCube(position: V3, width: f32, height: f32, length: f32, color: Color);
    pub fn DrawCubeWires(position: V3, width: f32, height: f32, length: f32, color: Color);
    pub fn DrawLine3D(startPos: V3, endPos: V3, color: Color);
    pub fn BeginBlendMode(mode: i32);
    pub fn EndBlendMode();
    pub fn BeginScissorMode(x: i32, y: i32, width: i32, height: i32);
    pub fn EndScissorMode();
    pub fn GetWindowScaleDPI() -> V;
    pub fn IsRenderTextureValid(target: Target) -> bool;
    pub fn LoadRenderTexture(width: i32, height: i32) -> Target;
    pub fn UnloadRenderTexture(target: Target);
    pub fn BeginTextureMode(target: Target);
    pub fn EndTextureMode();
    pub fn DrawTexturePro(
        texture: Texture,
        srcrec: Rect,
        dstrec: Rect,
        origin: V,
        rotation: f32,
        tint: Color,
    );
    pub fn LoadShaderFromMemory(vsCode: *const c_char, fsCode: *const c_char) -> Shader;
    pub fn UnloadShader(shader: Shader);
    pub fn GetShaderLocation(shader: Shader, uniformName: *const c_char) -> i32;
    pub fn SetShaderValue(shader: Shader, locIndex: i32, value: *const c_void, uniformType: i32);
    pub fn SetShaderValueTexture(shader: Shader, locIndex: i32, texture: Texture);
    pub fn BeginShaderMode(shader: Shader);
    pub fn EndShaderMode();
    pub fn LoadImageFromTexture(texture: Texture) -> Image;
    pub fn UnloadImage(image: Image);
    pub fn InitAudioDevice();
    pub fn CloseAudioDevice();
    pub fn IsAudioDeviceReady() -> bool;
    pub fn SetMasterVolume(volume: f32);
    pub fn LoadMusicStream(fileName: *const c_char) -> Music;
    pub fn IsMusicValid(music: Music) -> bool;
    pub fn UnloadMusicStream(music: Music);
    pub fn PlayMusicStream(music: Music);
    pub fn PauseMusicStream(music: Music);
    pub fn ResumeMusicStream(music: Music);
    pub fn IsMusicStreamPlaying(music: Music) -> bool;
    pub fn UpdateMusicStream(music: Music);
    pub fn SeekMusicStream(music: Music, position: f32);
    pub fn GetMusicTimeLength(music: Music) -> f32;
    pub fn GetMusicTimePlayed(music: Music) -> f32;
    pub fn AttachAudioMixedProcessor(processor: AudioCallback);
    pub fn DetachAudioMixedProcessor(processor: AudioCallback);
    pub fn rlSetBlendFactorsSeparate(
        glSrcRGB: i32,
        glDstRGB: i32,
        glSrcAlpha: i32,
        glDstAlpha: i32,
        glEqRGB: i32,
        glEqAlpha: i32,
    );
    pub fn rlDisableColorBlend();
    pub fn rlEnableColorBlend();
    pub fn rlGetTextureIdDefault() -> u32;
    pub fn rlGetShaderIdDefault() -> u32;
    pub fn rlDrawRenderBatchActive();
    pub fn rlPushMatrix();
    pub fn rlPopMatrix();
    pub fn rlTranslatef(x: f32, y: f32, z: f32);
    pub fn rlScalef(x: f32, y: f32, z: f32);
    pub fn rlRotatef(angle: f32, x: f32, y: f32, z: f32);
    pub fn rlMatrixMode(mode: i32);
    pub fn rlLoadIdentity();
    pub fn rlGetCullDistanceNear() -> f64;
    pub fn rlGetCullDistanceFar() -> f64;
    pub fn rlFrustum(left: f64, right: f64, bottom: f64, top: f64, znear: f64, zfar: f64);
    pub fn rlOrtho(left: f64, right: f64, bottom: f64, top: f64, znear: f64, zfar: f64);
    pub fn rlViewport(x: i32, y: i32, width: i32, height: i32);
}
impl Texture {
    pub fn white() -> Self {
        Self {
            id: unsafe { rlGetTextureIdDefault() },
            w: 1,
            h: 1,
            ..Default::default()
        }
    }
}
