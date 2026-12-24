//! Compare tracing-appender's default queue with a bounded daemon queue.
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
    #[allow(dead_code)]
    enum Msg {
        Line(Vec<u8>),
        Shutdown,
    }
    let capacity = std::env::args()
        .nth(1)
        .and_then(|value| value.parse::<usize>().ok())
        .unwrap_or(128_000);
    println!(
        "capacity={capacity} msg_bytes={}",
        std::mem::size_of::<Msg>()
    );
    report("baseline");
    let (_writer, guard) = tracing_appender::non_blocking::NonBlockingBuilder::default()
        .buffered_lines_limit(capacity)
        .lossy(false)
        .finish(std::io::sink());
    report("queue_ready");
    drop(guard);
    report("queue_dropped");
}

#[cfg(not(windows))]
fn main() {
    eprintln!("logging_memory_probe reports Windows process counters");
}
