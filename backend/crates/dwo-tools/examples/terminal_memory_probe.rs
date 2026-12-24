//! Isolated terminal lifecycle probe: completed task history stays readable
//! while its process resources should be released. Does not use a user profile.

#[cfg(windows)]
fn counters(label: &str) {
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
    #[repr(C)]
    struct ThreadEntry {
        size: u32,
        usage: u32,
        id: u32,
        owner: u32,
        priority: i32,
        delta: i32,
        flags: u32,
    }
    #[link(name = "psapi")]
    unsafe extern "system" {
        fn GetProcessMemoryInfo(process: isize, counters: *mut Memory, size: u32) -> i32;
    }
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetCurrentProcess() -> isize;
        fn CreateToolhelp32Snapshot(flags: u32, pid: u32) -> isize;
        fn Thread32First(snapshot: isize, entry: *mut ThreadEntry) -> i32;
        fn Thread32Next(snapshot: isize, entry: *mut ThreadEntry) -> i32;
        fn CloseHandle(handle: isize) -> i32;
    }
    let mut memory = Memory {
        cb: std::mem::size_of::<Memory>() as u32,
        ..Default::default()
    };
    let mut threads = 0;
    unsafe {
        GetProcessMemoryInfo(GetCurrentProcess(), &mut memory, memory.cb);
        let snapshot = CreateToolhelp32Snapshot(4, 0);
        assert_ne!(snapshot, -1);
        let mut entry: ThreadEntry = std::mem::zeroed();
        entry.size = std::mem::size_of::<ThreadEntry>() as u32;
        let mut ok = Thread32First(snapshot, &mut entry);
        while ok != 0 {
            threads += usize::from(entry.owner == std::process::id());
            ok = Thread32Next(snapshot, &mut entry);
        }
        CloseHandle(snapshot);
    }
    println!(
        "{{\"stage\":\"{label}\",\"threads\":{threads},\"working_set\":{},\"private\":{}}}",
        memory.ws, memory.private,
    );
}

#[cfg(windows)]
fn main() -> anyhow::Result<()> {
    use dwo_tools::terminal::TerminalManager;
    use std::time::Duration;

    let count = std::env::args()
        .nth(1)
        .map(|value| value.parse::<usize>())
        .transpose()?
        .unwrap_or(32);
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .thread_keep_alive(Duration::from_millis(100))
        .enable_all()
        .build()?;
    runtime.block_on(async {
        counters("baseline");
        let root = tempfile::tempdir()?;
        let manager = TerminalManager::new(root.path())?;
        for index in 0..count {
            let result = manager
                .run("echo memory-probe".to_string(), 30_000, 60_000)
                .await?;
            anyhow::ensure!(result.status == "completed", "task did not finish");
            anyhow::ensure!(result.output.contains("memory-probe"), "output lost");
            if (index + 1) % 8 == 0 {
                counters(&format!("completed_{}", index + 1));
            }
        }
        // Let idle blocking workers expire while finished tasks remain retained.
        tokio::time::sleep(Duration::from_millis(300)).await;
        anyhow::ensure!(manager.list_tasks().await.len() == count.min(64));
        counters("history_retained");
        drop(manager);
        tokio::time::sleep(Duration::from_millis(300)).await;
        counters("history_dropped");
        Ok(())
    })
}

#[cfg(not(windows))]
fn main() {
    eprintln!("terminal_memory_probe reports Windows process counters");
}
