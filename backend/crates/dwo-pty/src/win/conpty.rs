use std::fs::File;
use std::io::Error as IoError;
use std::os::windows::io::{FromRawHandle, OwnedHandle};
use std::ptr;
use std::sync::{Arc, Mutex};

use anyhow::{Context, Result, anyhow};
use windows_sys::Win32::Foundation::{HANDLE, INVALID_HANDLE_VALUE};
use windows_sys::Win32::Security::SECURITY_ATTRIBUTES;
use windows_sys::Win32::System::Console::COORD;
use windows_sys::Win32::System::Pipes::CreatePipe;

use crate::process::TerminalSize;
use crate::win::WinChild;
use crate::win::psuedocon::{PsuedoCon, WinCommand};

fn create_anonymous_pipe() -> Result<(OwnedHandle, OwnedHandle)> {
    let mut read_handle: HANDLE = INVALID_HANDLE_VALUE;
    let mut write_handle: HANDLE = INVALID_HANDLE_VALUE;
    let sa = SECURITY_ATTRIBUTES {
        nLength: std::mem::size_of::<SECURITY_ATTRIBUTES>() as u32,
        lpSecurityDescriptor: ptr::null_mut(),
        bInheritHandle: 0,
    };
    let ok = unsafe { CreatePipe(&mut read_handle, &mut write_handle, &sa, 0) };
    if ok == 0 {
        return Err(IoError::last_os_error()).context("CreatePipe failed");
    }
    let read = unsafe { OwnedHandle::from_raw_handle(read_handle as _) };
    let write = unsafe { OwnedHandle::from_raw_handle(write_handle as _) };
    Ok((read, write))
}

struct ConPtyInner {
    con: PsuedoCon,
    readable: File,
    writable: Option<File>,
}

#[derive(Clone)]
pub(crate) struct ConPtyMaster {
    inner: Arc<Mutex<ConPtyInner>>,
}

impl ConPtyMaster {
    pub(crate) fn open(size: TerminalSize) -> Result<Self> {
        let (stdin_read, stdin_write) = create_anonymous_pipe()?;
        let (stdout_read, stdout_write) = create_anonymous_pipe()?;

        let con = PsuedoCon::new(
            COORD {
                X: size.cols as i16,
                Y: size.rows as i16,
            },
            stdin_read,
            stdout_write,
        )?;

        Ok(Self {
            inner: Arc::new(Mutex::new(ConPtyInner {
                con,
                readable: File::from(stdout_read),
                writable: Some(File::from(stdin_write)),
            })),
        })
    }

    pub(crate) fn spawn(&self, cmd: &WinCommand<'_>) -> Result<WinChild> {
        let inner = self
            .inner
            .lock()
            .map_err(|_| anyhow!("ConPTY mutex poisoned"))?;
        inner.con.spawn_command(cmd)
    }

    pub(crate) fn resize(&self, size: TerminalSize) -> Result<()> {
        let inner = self
            .inner
            .lock()
            .map_err(|_| anyhow!("ConPTY mutex poisoned"))?;
        inner.con.resize(COORD {
            X: size.cols as i16,
            Y: size.rows as i16,
        })
    }

    pub(crate) fn try_clone_reader(&self) -> Result<File> {
        let inner = self
            .inner
            .lock()
            .map_err(|_| anyhow!("ConPTY mutex poisoned"))?;
        Ok(inner.readable.try_clone()?)
    }

    pub(crate) fn take_writer(&self) -> Result<File> {
        let mut inner = self
            .inner
            .lock()
            .map_err(|_| anyhow!("ConPTY mutex poisoned"))?;
        inner
            .writable
            .take()
            .ok_or_else(|| anyhow!("writer already taken"))
    }
}
