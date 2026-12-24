#![allow(clippy::expect_used)]
#![allow(clippy::upper_case_acronyms)]

// Adapted from wezterm's ConPTY wrapper (MIT license) and modernized onto
// std `OwnedHandle` + `windows-sys` without `portable-pty`, `filedescriptor`,
// or `shared_library`.

use std::collections::HashMap;
use std::env;
use std::ffi::{OsStr, OsString};
use std::io::Error as IoError;
use std::mem;
use std::os::windows::ffi::{OsStrExt, OsStringExt};
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use std::path::Path;
use std::ptr;
use std::sync::LazyLock;

use anyhow::{Error, bail, ensure};
use windows_sys::Win32::Foundation::{FreeLibrary, HANDLE, HMODULE, INVALID_HANDLE_VALUE, S_OK};
use windows_sys::Win32::System::Console::COORD;
use windows_sys::Win32::System::LibraryLoader::{GetProcAddress, LoadLibraryW};
use windows_sys::Win32::System::Threading::{
    CREATE_UNICODE_ENVIRONMENT, CreateProcessW, EXTENDED_STARTUPINFO_PRESENT, PROCESS_INFORMATION,
    STARTF_USESTDHANDLES, STARTUPINFOEXW,
};
use windows_sys::core::HRESULT;

use super::WinChild;
use crate::win::procthreadattr::ProcThreadAttributeList;

pub type HPCON = HANDLE;

pub const PSEUDOCONSOLE_RESIZE_QUIRK: u32 = 0x2;

type CreatePseudoConsoleFn = unsafe extern "system" fn(
    size: COORD,
    h_input: HANDLE,
    h_output: HANDLE,
    flags: u32,
    hpc: *mut HPCON,
) -> HRESULT;
type ResizePseudoConsoleFn = unsafe extern "system" fn(hpc: HPCON, size: COORD) -> HRESULT;
type ClosePseudoConsoleFn = unsafe extern "system" fn(hpc: HPCON);

struct ConPtyFuncs {
    _module: HMODULE,
    create_pseudo_console: CreatePseudoConsoleFn,
    resize_pseudo_console: ResizePseudoConsoleFn,
    close_pseudo_console: ClosePseudoConsoleFn,
}

unsafe impl Send for ConPtyFuncs {}
unsafe impl Sync for ConPtyFuncs {}

impl ConPtyFuncs {
    fn open(dll_name: &str) -> Option<Self> {
        let wide: Vec<u16> = OsStr::new(dll_name)
            .encode_wide()
            .chain(std::iter::once(0))
            .collect();
        let module = unsafe { LoadLibraryW(wide.as_ptr()) };
        if module.is_null() {
            return None;
        }
        let create = unsafe { GetProcAddress(module, c"CreatePseudoConsole".as_ptr().cast()) };
        let resize = unsafe { GetProcAddress(module, c"ResizePseudoConsole".as_ptr().cast()) };
        let close = unsafe { GetProcAddress(module, c"ClosePseudoConsole".as_ptr().cast()) };
        match (create, resize, close) {
            (Some(create), Some(resize), Some(close)) => Some(Self {
                _module: module,
                create_pseudo_console: unsafe {
                    mem::transmute::<unsafe extern "system" fn() -> isize, CreatePseudoConsoleFn>(
                        create,
                    )
                },
                resize_pseudo_console: unsafe {
                    mem::transmute::<unsafe extern "system" fn() -> isize, ResizePseudoConsoleFn>(
                        resize,
                    )
                },
                close_pseudo_console: unsafe {
                    mem::transmute::<unsafe extern "system" fn() -> isize, ClosePseudoConsoleFn>(
                        close,
                    )
                },
            }),
            _ => {
                unsafe { FreeLibrary(module) };
                None
            }
        }
    }
}

fn load_conpty() -> ConPtyFuncs {
    // Prefer a sideloaded conpty.dll when present, otherwise use kernel32.dll.
    ConPtyFuncs::open("conpty.dll")
        .or_else(|| ConPtyFuncs::open("kernel32.dll"))
        .expect("this system does not support conpty. Windows 10 October 2018 or newer is required")
}

static CONPTY: LazyLock<ConPtyFuncs> = LazyLock::new(load_conpty);

pub(crate) struct WinCommand<'a> {
    pub program: &'a str,
    pub args: &'a [String],
    pub cwd: &'a Path,
    pub env: &'a HashMap<String, String>,
}

impl WinCommand<'_> {
    fn get_env(&self, key: &str) -> Option<&str> {
        self.env
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(key))
            .map(|(_, v)| v.as_str())
    }
}

pub struct PsuedoCon {
    con: HPCON,
    // CreatePseudoConsole borrows these pipe handles for the lifetime of the
    // pseudoconsole, so we must keep owning them until ClosePseudoConsole.
    _input: OwnedHandle,
    _output: OwnedHandle,
}

unsafe impl Send for PsuedoCon {}
unsafe impl Sync for PsuedoCon {}

impl Drop for PsuedoCon {
    fn drop(&mut self) {
        unsafe { (CONPTY.close_pseudo_console)(self.con) };
    }
}

impl PsuedoCon {
    pub fn raw_handle(&self) -> HPCON {
        self.con
    }

    pub fn new(size: COORD, input: OwnedHandle, output: OwnedHandle) -> Result<Self, Error> {
        let mut con: HPCON = INVALID_HANDLE_VALUE;
        let result = unsafe {
            (CONPTY.create_pseudo_console)(
                size,
                input.as_raw_handle() as _,
                output.as_raw_handle() as _,
                PSEUDOCONSOLE_RESIZE_QUIRK,
                &mut con,
            )
        };
        ensure!(
            result == S_OK,
            "failed to create psuedo console: HRESULT {result}"
        );
        Ok(Self {
            con,
            _input: input,
            _output: output,
        })
    }

    pub fn resize(&self, size: COORD) -> Result<(), Error> {
        let result = unsafe { (CONPTY.resize_pseudo_console)(self.con, size) };
        ensure!(
            result == S_OK,
            "failed to resize console to {}x{}: HRESULT: {}",
            size.X,
            size.Y,
            result
        );
        Ok(())
    }

    pub(crate) fn spawn_command(&self, cmd: &WinCommand<'_>) -> anyhow::Result<WinChild> {
        let mut si: STARTUPINFOEXW = unsafe { mem::zeroed() };
        si.StartupInfo.cb = mem::size_of::<STARTUPINFOEXW>() as u32;
        si.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
        si.StartupInfo.hStdInput = INVALID_HANDLE_VALUE;
        si.StartupInfo.hStdOutput = INVALID_HANDLE_VALUE;
        si.StartupInfo.hStdError = INVALID_HANDLE_VALUE;

        let mut attrs = ProcThreadAttributeList::with_capacity(/*num_attributes*/ 1)?;
        attrs.set_pty(self.con)?;
        si.lpAttributeList = attrs.as_mut_ptr();

        let mut pi: PROCESS_INFORMATION = unsafe { mem::zeroed() };

        let (exe, mut cmdline) = build_cmdline(cmd)?;
        let cmd_os = OsString::from_wide(&cmdline);

        let cwd = resolve_current_directory(cmd);
        let env_block = build_environment_block(cmd);

        let res = unsafe {
            CreateProcessW(
                exe.as_ptr(),
                cmdline.as_mut_ptr(),
                ptr::null(),
                ptr::null(),
                0,
                EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT,
                env_block.as_ptr().cast(),
                cwd.as_ref().map_or(ptr::null(), Vec::as_ptr),
                &si.StartupInfo,
                &mut pi,
            )
        };
        if res == 0 {
            let err = IoError::last_os_error();
            let msg = format!(
                "CreateProcessW `{:?}` in cwd `{:?}` failed: {}",
                cmd_os,
                cwd.as_ref().map(|c| OsString::from_wide(c)),
                err
            );
            tracing::error!("{msg}");
            bail!("{msg}");
        }

        let _main_thread = unsafe { OwnedHandle::from_raw_handle(pi.hThread as _) };
        let proc = unsafe { OwnedHandle::from_raw_handle(pi.hProcess as _) };

        Ok(WinChild::new(proc))
    }
}

fn resolve_current_directory(cmd: &WinCommand<'_>) -> Option<Vec<u16>> {
    let cwd = cmd.cwd.is_dir().then(|| cmd.cwd.as_os_str().to_os_string());
    let home = cmd
        .get_env("USERPROFILE")
        .and_then(|path| Path::new(path).is_dir().then(|| OsString::from(path)));
    let dir = cwd.or(home)?;

    let mut wide = Vec::new();
    if Path::new(&dir).is_relative() {
        if let Ok(current_dir) = env::current_dir() {
            wide.extend(current_dir.join(&dir).as_os_str().encode_wide());
        } else {
            wide.extend(dir.encode_wide());
        }
    } else {
        wide.extend(dir.encode_wide());
    }
    wide.push(0);
    Some(wide)
}

fn build_environment_block(cmd: &WinCommand<'_>) -> Vec<u16> {
    // Win32 CREATE_UNICODE_ENVIRONMENT requires case-insensitive sorted keys.
    let mut entries: Vec<(&str, &str)> = cmd
        .env
        .iter()
        .map(|(k, v)| (k.as_str(), v.as_str()))
        .collect();
    entries.sort_by_key(|(a, _)| a.to_ascii_uppercase());

    let mut block = Vec::new();
    for (key, value) in entries {
        block.extend(OsStr::new(key).encode_wide());
        block.push(b'=' as u16);
        block.extend(OsStr::new(value).encode_wide());
        block.push(0);
    }
    if block.is_empty() {
        block.push(0);
    }
    block.push(0);
    block
}

fn build_cmdline(cmd: &WinCommand<'_>) -> anyhow::Result<(Vec<u16>, Vec<u16>)> {
    ensure!(!cmd.program.is_empty(), "missing program name");
    let exe_os = search_path(cmd, OsStr::new(cmd.program));

    let mut cmdline = Vec::new();
    append_quoted(&exe_os, &mut cmdline);
    for arg in cmd.args {
        cmdline.push(' ' as u16);
        ensure!(
            !OsStr::new(arg).encode_wide().any(|c| c == 0),
            "invalid encoding for command line argument {arg:?}"
        );
        append_quoted(OsStr::new(arg), &mut cmdline);
    }
    cmdline.push(0);

    let mut exe: Vec<u16> = exe_os.encode_wide().collect();
    exe.push(0);

    Ok((exe, cmdline))
}

fn search_path(cmd: &WinCommand<'_>, exe: &OsStr) -> OsString {
    let exe_path = Path::new(exe);
    if exe_path.is_absolute() && exe_path.is_file() {
        return exe.to_os_string();
    }

    if let Some(path) = cmd.get_env("PATH") {
        let extensions = cmd.get_env("PATHEXT").unwrap_or(".EXE");
        for dir in env::split_paths(path) {
            let candidate = dir.join(exe);
            if candidate.is_file() {
                return candidate.into_os_string();
            }

            for ext in env::split_paths(extensions) {
                let ext = ext.to_str().unwrap_or("").trim();
                if ext.is_empty() {
                    continue;
                }
                let mut with_ext = candidate.as_os_str().to_os_string();
                if !ext.starts_with('.') {
                    with_ext.push(".");
                }
                with_ext.push(ext);
                if Path::new(&with_ext).is_file() {
                    return with_ext;
                }
            }
        }
    }

    exe.to_os_string()
}

fn append_quoted(arg: &OsStr, cmdline: &mut Vec<u16>) {
    if !arg.is_empty()
        && !arg.encode_wide().any(|c| {
            c == ' ' as u16
                || c == '\t' as u16
                || c == '\n' as u16
                || c == '\x0b' as u16
                || c == '\"' as u16
        })
    {
        cmdline.extend(arg.encode_wide());
        return;
    }
    cmdline.push('"' as u16);

    let arg: Vec<_> = arg.encode_wide().collect();
    let mut i = 0;
    while i < arg.len() {
        let mut num_backslashes = 0;
        while i < arg.len() && arg[i] == '\\' as u16 {
            i += 1;
            num_backslashes += 1;
        }

        if i == arg.len() {
            for _ in 0..num_backslashes * 2 {
                cmdline.push('\\' as u16);
            }
            break;
        } else if arg[i] == b'"' as u16 {
            for _ in 0..num_backslashes * 2 + 1 {
                cmdline.push('\\' as u16);
            }
            cmdline.push(arg[i]);
        } else {
            for _ in 0..num_backslashes {
                cmdline.push('\\' as u16);
            }
            cmdline.push(arg[i]);
        }
        i += 1;
    }
    cmdline.push('"' as u16);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn search_path_appends_pathext_without_truncating_dotted_program_names() {
        let dir = env::temp_dir().join(format!("dwo-pty-search-path-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let python3 = dir.join("python3.exe");
        let python312 = dir.join("python3.12.exe");
        std::fs::write(&python3, b"").unwrap();
        std::fs::write(&python312, b"").unwrap();

        let env_map = HashMap::from([
            ("PATH".to_string(), dir.to_string_lossy().into_owned()),
            ("PATHEXT".to_string(), ".COM;.EXE".to_string()),
        ]);
        let cmd = WinCommand {
            program: "python3.12",
            args: &[],
            cwd: &dir,
            env: &env_map,
        };
        let resolved = search_path(&cmd, OsStr::new("python3.12"));
        let _ = std::fs::remove_dir_all(&dir);

        assert!(
            Path::new(&resolved)
                .file_name()
                .and_then(OsStr::to_str)
                .is_some_and(|name| name.eq_ignore_ascii_case("python3.12.exe")),
            "expected python3.12.exe, got {resolved:?}"
        );
    }
}
