//! Same synthetic clock, PCM, patch transitions and output as src/parity_smoke.zig.
use super::{
    ffi::*,
    graph::Graph,
    lua::{EXAMPLES, Input, Script},
    render::Renderer,
    schema::Kind,
    state::{Engine, Studio},
    visual::{Frame, View},
};
pub fn run() {
    let mut s = Studio::default();
    let mut e = Engine::default();
    let mut r = Renderer::new();
    let mut script = Script::default();
    let view = View::default();
    let dt = 1. / 60.;
    let size = V(461., 636.);
    let mut replay = |s: &mut Studio, script: &mut Script, name: &str| {
        for (idx, bin) in [0, 4, 32, 200, 9, 0].into_iter().enumerate() {
            let mut pcm = [0.; 2048];
            for (i, pair) in pcm.as_chunks_mut::<2>().0.iter_mut().enumerate() {
                let v = (std::f64::consts::TAU * (bin * i) as f64 / 1024.).sin() as f32;
                pair[0] = v;
                pair[1] = v * 0.75;
            }
            e.step(s, dt, &[pcm], false);
            script.step(
                s,
                &e,
                dt,
                Input {
                    size,
                    mouse: V::default(),
                    wheel: 0.,
                    down: false,
                    playing: false,
                    capture: true,
                    progress: 0.,
                },
                false,
            );
            assert!(script.error.is_empty(), "{}", script.error);
            let f = Frame {
                size,
                dt,
                view: &view,
                v: &s.v,
                e: &e,
            };
            let t = r
                .render(&s.graph, &f, script, true, false)
                .expect("missing output");
            unsafe {
                BeginDrawing();
                ClearBackground(BLANK);
                EndDrawing();
                let image = LoadImageFromTexture(t);
                assert!(!image.0.is_null() && image.1 == t.w && image.2 == t.h);
                let bytes =
                    std::slice::from_raw_parts(image.0.cast::<u8>(), (t.w * t.h * 4) as usize);
                let hash = bytes.iter().fold(0xcbf29ce484222325u64, |a, &b| {
                    (a ^ b as u64).wrapping_mul(0x100000001b3)
                });
                eprintln!("PARITY {name} {idx} {}x{} {hash:x}", t.w, t.h);
                UnloadImage(image);
            }
            e.time += dt;
        }
    };
    for (i, name) in ["default", "feedback_trails", "kaleido_ink", "neon_club"]
        .iter()
        .enumerate()
    {
        s.graph = Graph::patch(i);
        replay(&mut s, &mut script, name);
    }
    for &k in &Kind::ALL[3..10] {
        s.graph = Graph::default();
        let src = s.graph.add(k, 0., 0.).unwrap();
        let out = s.graph.add(Kind::Output, 250., 0.).unwrap();
        assert!(s.graph.connect(src, out, 0));
        replay(
            &mut s,
            &mut script,
            serde_json::to_value(k).unwrap().as_str().unwrap(),
        );
    }
    s.graph = Graph::patch(0);
    for name in EXAMPLES {
        s.example = Some(name.into());
        s.params.clear();
        script.load(&mut s, false).unwrap();
        replay(&mut s, &mut script, name);
    }
}
