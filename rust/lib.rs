//! Real-time engine. All state is supplied by the host and borrowed for one call.
//! No Rust allocator, worker threads, or unwinding across the C boundary.
#![cfg_attr(not(any(test, feature = "desktop", feature = "standalone")), no_std)]

mod audio;
mod motion;
mod signals;

unsafe extern "C" {
    fn expf(x: f32) -> f32;
    fn sqrtf(x: f32) -> f32;
}

fn exp(x: f32) -> f32 {
    // SAFETY: C scalar math functions have no pointer preconditions.
    unsafe { expf(x) }
}

fn sqrt(x: f32) -> f32 {
    unsafe { sqrtf(x) }
}

#[cfg(not(any(test, feature = "desktop", feature = "standalone")))]
#[panic_handler]
fn panic(_: &core::panic::PanicInfo) -> ! {
    unsafe extern "C" {
        fn abort() -> !;
    }
    unsafe { abort() }
}

// libcore contains unwind metadata even in abort-only builds. No Rust frame
// can unwind across the host ABI. Treat an attempted unwind as fatal.
#[cfg(not(any(test, feature = "desktop", feature = "standalone")))]
#[unsafe(no_mangle)]
extern "C" fn rust_eh_personality() -> ! {
    unsafe extern "C" {
        fn abort() -> !;
    }
    unsafe { abort() }
}

pub mod cli;
pub mod driver;

#[cfg(feature = "standalone")]
pub mod native;
