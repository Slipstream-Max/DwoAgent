//! Measure construction and destruction of per-turn HookEngine HTTP clients.
#[cfg(windows)]
#[repr(C)]
#[derive(Default)]
struct Memory {
    cb: u32,
    faults: u32,
    peak_ws: usize,
    ws: usize,
    peak_pool_paged: usize,
    pool_paged: usize,
    peak_pool_nonpaged: usize,
    pool_nonpaged: usize,
    pagefile: usize,
    peak_pagefile: usize,
    private: usize,
}

#[cfg(windows)]
#[link(name = "psapi")]
unsafe extern "system" {
    fn GetProcessMemoryInfo(process: isize, counters: *mut Memory, size: u32) -> i32;
}

#[cfg(windows)]
#[link(name = "kernel32")]
unsafe extern "system" {
    fn GetCurrentProcess() -> isize;
}

#[cfg(windows)]
fn report(stage: &str) {
    let mut memory = Memory {
        cb: std::mem::size_of::<Memory>() as u32,
        ..Default::default()
    };
    unsafe {
        assert_ne!(
            GetProcessMemoryInfo(GetCurrentProcess(), &mut memory, memory.cb),
            0
        );
    }
    println!(
        "{{\"stage\":\"{stage}\",\"working_set\":{},\"private\":{}}}",
        memory.ws, memory.private
    );
}

#[cfg(windows)]
fn main() {
    let count = std::env::args()
        .nth(1)
        .and_then(|value| value.parse::<usize>().ok())
        .unwrap_or(32);
    let profile = tempfile::tempdir().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .unwrap();
    runtime.block_on(async {
        report("baseline");
        let engine = dwo_hooks::HookEngine::new(profile.path());
        report("one_engine_alive");
        drop(engine);
        report("one_engine_dropped");
        for _ in 0..count {
            drop(dwo_hooks::HookEngine::new(profile.path()));
        }
        report("many_engines_dropped");
        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
        report("settled");
    });
}

#[cfg(not(windows))]
fn main() {
    eprintln!("hook_memory_probe reports Windows process counters");
}
