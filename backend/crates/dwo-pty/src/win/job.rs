use std::io;
use std::ptr;

use windows_sys::Win32::Foundation::{CloseHandle, FALSE, HANDLE};
use windows_sys::Win32::System::JobObjects::{
    AssignProcessToJobObject, CreateJobObjectW, IsProcessInJob,
    JOBOBJECT_BASIC_ACCOUNTING_INFORMATION, JobObjectBasicAccountingInformation,
    QueryInformationJobObject, TerminateJobObject,
};
use windows_sys::Win32::System::Threading::{
    OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION, PROCESS_SET_QUOTA, PROCESS_TERMINATE,
};

/// A Windows job object that owns a terminal's whole process tree.
///
/// `TerminateProcess` only stops the direct PTY child (usually the shell).
/// Grandchildren such as `dart.exe` or `cargo.exe` keep running, keep the
/// ConPTY output pipe open, and keep writing output after the shell is gone.
/// Assigning the root process to a job makes every descendant killable as one
/// unit. Deliberately detached children (such as the restart helper) still
/// survive a daemon shutdown: the job is only terminated by an explicit
/// terminal kill, never merely by closing its handle.
#[derive(Debug)]
pub struct ProcessJob {
    handle: HANDLE,
}

// A job HANDLE is a kernel handle; it is safe to use from any thread.
unsafe impl Send for ProcessJob {}
unsafe impl Sync for ProcessJob {}

impl ProcessJob {
    /// Keep attribution alive until the last descendant has exited, even after
    /// the PTY shell and its terminal handle have been released.
    pub fn active_processes(&self) -> Option<u32> {
        unsafe {
            let mut info: JOBOBJECT_BASIC_ACCOUNTING_INFORMATION = std::mem::zeroed();
            let ok = QueryInformationJobObject(
                self.handle,
                JobObjectBasicAccountingInformation,
                (&mut info as *mut JOBOBJECT_BASIC_ACCOUNTING_INFORMATION).cast(),
                std::mem::size_of_val(&info) as u32,
                ptr::null_mut(),
            );
            (ok != 0).then_some(info.ActiveProcesses)
        }
    }

    /// Create a job and assign `pid` (the PTY child) to it.
    ///
    /// Descendants created after the assignment inherit the job membership,
    /// so terminating the job also terminates the command tree.
    pub fn assign(pid: u32) -> io::Result<Self> {
        unsafe {
            let handle = CreateJobObjectW(ptr::null(), ptr::null());
            if handle.is_null() {
                return Err(io::Error::last_os_error());
            }
            let job = Self { handle };

            let process = OpenProcess(PROCESS_SET_QUOTA | PROCESS_TERMINATE, FALSE, pid);
            if process.is_null() {
                return Err(io::Error::last_os_error());
            }
            let assigned = AssignProcessToJobObject(job.handle, process);
            let error = io::Error::last_os_error();
            CloseHandle(process);
            if assigned == 0 {
                return Err(error);
            }

            Ok(job)
        }
    }

    pub fn terminate(&self) {
        unsafe {
            TerminateJobObject(self.handle, 1);
        }
    }

    /// Report whether `pid` currently belongs to this job.
    ///
    /// Descendants of the PTY child inherit membership, so this answers "was
    /// this process started by that session's terminal" without trusting
    /// anything the caller claims about itself.
    pub fn pid_in_job(&self, pid: u32) -> bool {
        unsafe {
            let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
            if process.is_null() {
                return false;
            }
            let mut inside: i32 = 0;
            let queried = IsProcessInJob(process, self.handle, &mut inside);
            CloseHandle(process);
            queried != 0 && inside != 0
        }
    }
}

impl Drop for ProcessJob {
    fn drop(&mut self) {
        unsafe {
            CloseHandle(self.handle);
        }
    }
}
