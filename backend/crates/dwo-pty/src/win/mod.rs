// Native Windows ConPTY child process handle.
// Preserves the Codex bug #13945 fix: Win32 `TerminateProcess` returns nonzero
// on success and `0` on error.

use std::io::{Error as IoError, Result as IoResult};
use std::os::windows::io::{AsRawHandle, OwnedHandle};
use std::sync::Mutex;

use windows_sys::Win32::Foundation::STILL_ACTIVE;
use windows_sys::Win32::System::Threading::{
    GetExitCodeProcess, GetProcessId, INFINITE, TerminateProcess, WaitForSingleObject,
};

pub(crate) mod conpty;
pub mod job;
mod procthreadattr;
mod psuedocon;

pub(crate) use conpty::ConPtyMaster;
pub use psuedocon::PsuedoCon;
pub(crate) use psuedocon::WinCommand;

#[derive(Debug)]
pub(crate) struct WinChild {
    proc: Mutex<OwnedHandle>,
}

impl WinChild {
    pub(crate) fn new(proc: OwnedHandle) -> Self {
        Self {
            proc: Mutex::new(proc),
        }
    }

    fn try_wait(&self) -> IoResult<Option<u32>> {
        let mut status: u32 = 0;
        let proc = self
            .proc
            .lock()
            .map_err(|_| IoError::other("windows child mutex poisoned"))?
            .try_clone()?;
        let res = unsafe { GetExitCodeProcess(proc.as_raw_handle() as _, &mut status) };
        if res != 0 {
            if status == STILL_ACTIVE as u32 {
                Ok(None)
            } else {
                Ok(Some(status))
            }
        } else {
            Ok(None)
        }
    }

    pub(crate) fn wait(&mut self) -> IoResult<u32> {
        if let Ok(Some(status)) = self.try_wait() {
            return Ok(status);
        }
        let proc = self
            .proc
            .lock()
            .map_err(|_| IoError::other("windows child mutex poisoned"))?
            .try_clone()?;
        unsafe {
            WaitForSingleObject(proc.as_raw_handle() as _, INFINITE);
        }
        let mut status: u32 = 0;
        let res = unsafe { GetExitCodeProcess(proc.as_raw_handle() as _, &mut status) };
        if res != 0 {
            Ok(status)
        } else {
            Err(IoError::last_os_error())
        }
    }

    pub(crate) fn process_id(&self) -> Option<u32> {
        let guard = self.proc.lock().ok()?;
        let res = unsafe { GetProcessId(guard.as_raw_handle() as _) };
        if res == 0 { None } else { Some(res) }
    }

    pub(crate) fn clone_killer(&self) -> IoResult<WinChildKiller> {
        let proc = self
            .proc
            .lock()
            .map_err(|_| IoError::other("windows child mutex poisoned"))?
            .try_clone()?;
        Ok(WinChildKiller { proc })
    }
}

#[derive(Debug)]
pub(crate) struct WinChildKiller {
    proc: OwnedHandle,
}

impl WinChildKiller {
    pub(crate) fn kill(&mut self) -> IoResult<()> {
        let res = unsafe { TerminateProcess(self.proc.as_raw_handle() as _, 1) };
        // Codex bug #13945: Win32 returns nonzero on success, so only `0` is an error.
        if res == 0 {
            Err(IoError::last_os_error())
        } else {
            Ok(())
        }
    }
}
