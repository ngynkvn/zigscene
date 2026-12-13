const std = @import("std");

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const web = target.result.os.tag == .emscripten;
    const macos = target.result.os.tag == .macos;
    const emscripten_include = b.option([]const u8, "emscripten-include", "Path to Emscripten's sysroot headers");
    const macos_sdk = b.option([]const u8, "macos-sdk", "Path to macOS SDK for cross-compiling macOS targets");
    const linux_display_backend = b.option(enum { X11, Wayland, Both }, "linux_display_backend", "Linux display backend to use") orelse .X11;

    // Upstream raylib's web target installs its own emsdk and its macOS target
    // fetches xcode_frameworks from pkg.machengine.org. Resolve the source
    // through a neutral target so web uses our active SDK and macOS links
    // directly against the native Xcode SDK frameworks.
    const raylib = b.dependency("raylib", .{
        .target = if (web or macos) b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows }) else target,
        .optimize = if (web or macos) .safe else optimize,
        .linux_display_backend = linux_display_backend,
    });
    const libraylib = if (web)
        buildWebLibrary(b, raylib, target, optimize, emscripten_include orelse return error.MissingEmscriptenHeaders)
    else if (macos)
        buildMacLibrary(b, raylib, target, optimize, macos_sdk)
    else
        raylib.artifact("raylib");
    libraylib.step.name = "Compile Raylib";
    b.addNamedLazyPath("miniaudio-include", raylib.path("src/external"));

    // The scene, shader and UI scissors flush several times per frame. Rotating
    // upload buffers avoids rewriting a VBO that the GPU is still consuming.
    if (!web) libraylib.root_module.addCMacro("RL_DEFAULT_BATCH_BUFFERS", "12");

    // Mixed processors receive device-rate PCM. Keep FFT bin frequencies and
    // beat history identical for playback and capture on 48 kHz devices too.
    if (b.option(u32, "sample-rate", "Mixer sample rate in Hz")) |rate| {
        libraylib.root_module.addCMacro("AUDIO_DEVICE_SAMPLE_RATE", b.fmt("{d}", .{rate}));
    }
    b.installArtifact(libraylib);
    libraylib.root_module.addCMacro("SUPPORT_FILEFORMAT_FLAC", "1");
    // SOURCE: https://github.com/Not-Nik/raylib-zig/blob/c191e12e7c50e5dc2b1addd1e5dbd16bd405d2b5/build.zig#L119
    // (Thank you!)
    const raygui = b.dependency("raygui", .{
        .target = target,
        .optimize = optimize,
    });
    // Lest some other poor soul stumble upon here...
    // You CANNOT link and reference static functions apparently.
    // Create a wrapper function instead calling the static function
    // I wasted so much time on this (｡•́︿•̀｡)
    var raygui_c = b.addWriteFile("raygui.c",
        \\#define RAYGUI_IMPLEMENTATION
        \\#include "raygui.h"
        \\#include "style_dark.h"
        \\void RayguiDark(void){ GuiLoadStyleDark(); };
    );
    raygui_c.step.name = "Generate raygui implementation";

    libraylib.installHeader(raygui.path("src/raygui.h"), "raygui.h");
    libraylib.root_module.addCSourceFile(.{
        .file = raygui_c.getDirectory().path(b, "raygui.c"),
    });
    libraylib.root_module.addIncludePath(raylib.path("src"));
    libraylib.root_module.addIncludePath(raygui.path("src"));
    libraylib.root_module.addIncludePath(raygui.path("styles/dark"));

    const file = b.addWriteFile("raylib.gen.c",
        \\#include "raylib.h"
        \\#include "raymath.h"
        \\#include "rlgl.h"
        \\#include "raygui.h"
        \\void RayguiDark(void);
    );
    file.step.name = "Generate c file for zig translation";
    const translate_c = b.addTranslateC(.{
        .root_source_file = file.getDirectory().path(b, "raylib.gen.c"),
        .target = target,
        .optimize = optimize,
    });
    translate_c.step.name = "Perform translate-c";
    translate_c.addIncludePath(raylib.path("src"));
    translate_c.addIncludePath(raygui.path("src"));
    translate_c.addIncludePath(raygui.path("styles/dark"));
    if (emscripten_include) |include| translate_c.addIncludePath(b.graph.cwdRelativePath(include));
    if (macos_sdk) |sdk| translate_c.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr", "include" }) });

    const module = translate_c.addModule("raylib");
    module.linkLibrary(libraylib);

    const check_step = b.step("check", "check build");
    check_step.dependOn(&libraylib.step);
    check_step.dependOn(&translate_c.step);
}

fn buildMacLibrary(
    b: *std.Build,
    raylib: *std.Build.Dependency,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    macos_sdk: ?[]const u8,
) *std.Build.Step.Compile {
    const module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    if (macos_sdk) |sdk| {
        module.addSystemFrameworkPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "System", "Library", "Frameworks" }) });
        module.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr", "include" }) });
        module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr", "lib" }) });
    }
    module.addCMacro("_GNU_SOURCE", "");
    module.addCMacro("GL_SILENCE_DEPRECATION", "199309L");
    module.addCMacro("SUPPORT_MODULE_RSHAPES", "1");
    module.addCMacro("SUPPORT_MODULE_RTEXTURES", "1");
    module.addCMacro("SUPPORT_MODULE_RTEXT", "1");
    module.addCMacro("SUPPORT_MODULE_RMODELS", "1");
    module.addCMacro("SUPPORT_MODULE_RAUDIO", "1");
    module.addCMacro("PLATFORM_DESKTOP_GLFW", "");
    module.addCMacro("GRAPHICS_API_OPENGL_33", "");
    module.addIncludePath(raylib.path("src"));
    module.addIncludePath(raylib.path("src/platforms"));
    module.addIncludePath(raylib.path("src/external/glfw/include"));
    module.addCSourceFile(.{ .file = b.path("src/rcore_macos.c"), .flags = &.{"-std=c99"} });
    module.addCSourceFiles(.{
        .root = raylib.path("src"),
        .files = &.{ "rshapes.c", "rtextures.c", "rtext.c", "rmodels.c", "raudio.c" },
        .flags = &.{"-std=c99"},
    });
    module.addCSourceFile(.{ .file = raylib.path("src/rglfw.c"), .flags = &.{ "-std=c99", "-ObjC" } });
    module.linkFramework("Foundation", .{});
    module.linkFramework("CoreServices", .{});
    module.linkFramework("CoreGraphics", .{});
    module.linkFramework("AppKit", .{});
    module.linkFramework("IOKit", .{});
    module.linkFramework("QuartzCore", .{});
    return b.addLibrary(.{ .name = "raylib", .linkage = .static, .root_module = module });
}

fn buildWebLibrary(
    b: *std.Build,
    raylib: *std.Build.Dependency,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    emscripten_include: []const u8,
) *std.Build.Step.Compile {
    const module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    module.addCMacro("PLATFORM_WEB", "");
    module.addCMacro("GRAPHICS_API_OPENGL_ES2", "");
    module.addIncludePath(b.graph.cwdRelativePath(emscripten_include));
    module.addCSourceFiles(.{
        .root = raylib.path("src"),
        .files = &.{ "rcore.c", "rshapes.c", "rtextures.c", "rtext.c", "rmodels.c", "raudio.c" },
        .flags = &.{"-std=gnu99"},
    });
    return b.addLibrary(.{ .name = "raylib", .linkage = .static, .root_module = module });
}
