//! Mirror src/ui_bench.zig. Keep the last previews and exclude scene updates.
use super::*;

pub(super) fn run() {
    let mut app = App::new(cli::Options::default(), None);
    app.studio.v["window.fps_limit"] = 0.;
    unsafe { SetMousePosition(12, 15) };
    for (tab, name) in [(0, "studio"), (1, "layers")] {
        if app.tab != tab {
            app.switch_tab(tab);
        }
        for _ in 0..3 {
            app.frame();
        }
        const WARMUP: usize = 60;
        let mut frames = [0.; 240];
        let mut submit = 0.;
        for i in 0..WARMUP + frames.len() {
            unsafe {
                if WindowShouldClose() {
                    return;
                }
                let start = GetTime();
                BeginDrawing();
                ClearBackground(Color(0, 0, 0, 255));
                app.ui.begin(1., true);
                rlPushMatrix();
                rlScalef(1., 1., 1.);
                app.draw_editor(app.layout());
                rlPopMatrix();
                rlDrawRenderBatchActive();
                let submitted = GetTime();
                EndDrawing();
                let end = GetTime();
                if i >= WARMUP {
                    frames[i - WARMUP] = (end - start) * 1000.;
                    submit += (submitted - start) * 1000.;
                }
            }
        }
        frames.sort_by(f64::total_cmp);
        let n = frames.len();
        eprintln!(
            "ui case={name} size={}x{} frames={n} submit_ms={:.3} mean_ms={:.3} p95_ms={:.3}",
            unsafe { GetScreenWidth() },
            unsafe { GetScreenHeight() },
            submit / n as f64,
            frames.iter().sum::<f64>() / n as f64,
            frames[n * 95 / 100 - 1],
        );
    }
}
