#[cfg(windows)]
#[repr(C)]
#[derive(Default)]
struct Counters {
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
    fn GetProcessMemoryInfo(process: isize, counters: *mut Counters, size: u32) -> i32;
}
#[cfg(windows)]
#[link(name = "kernel32")]
unsafe extern "system" {
    fn GetCurrentProcess() -> isize;
}
#[cfg(windows)]
fn main() {
    use std::{
        hash::{Hash, Hasher},
        path::PathBuf,
        time::Instant,
    };

    let mut args = std::env::args().skip(1);
    let mode = args.next().unwrap();
    let root = PathBuf::from(args.next().unwrap());
    let start = Instant::now();
    let result = if mode == "patch" {
        let mut patch = "*** Begin Patch\n".to_owned();
        for i in 0..5 {
            patch.push_str(&format!("*** Update File: {i}.txt\n@@\n-line 050000 unchanged payload xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n+line 050000 replacement payload xxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n"));
        }
        patch.push_str("*** End Patch\n");
        dwo_tools::file_edit::apply_patch(&patch, &root)
            .unwrap()
            .git_patch
    } else {
        let input = std::fs::read(root.join("terminal.bin")).unwrap();
        let mut output = dwo_tools::terminal::OutputBuffer::default();
        output.push(&input);
        let mut result = String::new();
        for _ in 0..200 {
            result = output.render_all();
        }
        result.push_str(&output.take_complete_unread());
        result
    };
    let elapsed = start.elapsed().as_secs_f64() * 1000.;
    let mut hash = std::hash::DefaultHasher::new();
    result.hash(&mut hash);
    let mut memory = Counters {
        cb: std::mem::size_of::<Counters>() as u32,
        ..Default::default()
    };
    unsafe {
        GetProcessMemoryInfo(GetCurrentProcess(), &mut memory, memory.cb);
    }
    println!(
        "{{\"mode\":\"{mode}\",\"ms\":{elapsed},\"peak_ws\":{},\"private\":{},\"bytes\":{},\"hash\":{}}}",
        memory.peak_ws,
        memory.private,
        result.len(),
        hash.finish()
    );
}

/// This probe reports Windows process counters. Elsewhere it is a no-op so a
/// workspace-wide `cargo build --examples` / `cargo test` still links.
#[cfg(not(windows))]
fn main() {
    eprintln!("memory_probe: Windows-only diagnostic; nothing to measure here");
}
