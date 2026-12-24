//! Read handles for authorized local files. Callers must check the scope first.
//! Reject link traversal, reparse points, hard links and special files.

use std::{fs::File, path::Path};

use anyhow::{Result, ensure};

/// Open an absolute path without following links and return its filesystem identity.
#[cfg(unix)]
pub fn open_regular(path: &Path) -> Result<(File, u128)> {
    use std::ffi::CString;
    use std::os::fd::{AsRawFd, FromRawFd};
    use std::os::unix::{ffi::OsStrExt, fs::MetadataExt};
    use std::path::Component;

    let mut components = path.components().peekable();
    ensure!(
        components.next() == Some(Component::RootDir),
        "expected absolute path"
    );
    let mut file = File::open("/")?;
    while let Some(component) = components.next() {
        let Component::Normal(name) = component else {
            anyhow::bail!("invalid path component");
        };
        let name = CString::new(name.as_bytes())?;
        let mut flags =
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK | libc::O_NOCTTY;
        if components.peek().is_some() {
            flags |= libc::O_DIRECTORY;
        }
        // SAFETY: file and the nul-terminated component stay alive for the call.
        // Each lookup is relative to a pinned parent, never through a symlink.
        let fd = unsafe { libc::openat(file.as_raw_fd(), name.as_ptr(), flags) };
        if fd < 0 {
            return Err(std::io::Error::last_os_error().into());
        }
        // SAFETY: successful openat returned a new, owned descriptor.
        file = unsafe { File::from_raw_fd(fd) };
    }
    let meta = file.metadata()?;
    ensure!(
        meta.is_file() && meta.nlink() == 1,
        "expected a regular file without hard links"
    );
    let identity = ((meta.dev() as u128) << 64) | meta.ino() as u128;
    Ok((file, identity))
}

#[cfg(windows)]
pub fn open_regular(path: &Path) -> Result<(File, u128)> {
    use std::os::windows::{
        ffi::OsStringExt,
        fs::{MetadataExt, OpenOptionsExt},
        io::AsRawHandle,
    };
    use std::path::{Component, Prefix};
    use windows_sys::Win32::Storage::FileSystem::{
        BY_HANDLE_FILE_INFORMATION, FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_OPEN_REPARSE_POINT,
        FILE_SHARE_READ, GetFileInformationByHandle, GetFinalPathNameByHandleW,
    };

    let mut parts = path.components();
    ensure!(
        matches!(parts.next(), Some(Component::Prefix(p)) if matches!(p.kind(), Prefix::Disk(_)))
            && parts.next() == Some(Component::RootDir),
        "expected absolute local path"
    );
    let mut current = path
        .ancestors()
        .last()
        .expect("absolute path has a root")
        .to_owned();
    for part in parts {
        let Component::Normal(name) = part else {
            anyhow::bail!("invalid path component")
        };
        let text = name
            .to_str()
            .ok_or_else(|| anyhow::anyhow!("invalid path encoding"))?;
        ensure!(
            !text.contains(':') && !text.ends_with(['.', ' ']),
            "invalid path component"
        );
        let stem = text
            .split('.')
            .next()
            .unwrap_or_default()
            .trim_end()
            .to_ascii_uppercase();
        ensure!(
            !matches!(
                stem.as_str(),
                "CON" | "CONIN$" | "CONOUT$" | "AUX" | "PRN" | "NUL"
            ) && !["COM", "LPT"].iter().any(|prefix| {
                stem.strip_prefix(*prefix).is_some_and(|suffix| {
                    suffix.chars().count() == 1 && "0123456789¹²³".contains(suffix)
                })
            }),
            "device names are not files"
        );
        current.push(name);
        let attrs = current.symlink_metadata()?.file_attributes();
        ensure!(
            attrs & FILE_ATTRIBUTE_REPARSE_POINT == 0,
            "link traversal denied"
        );
    }
    let file = File::options()
        .read(true)
        .share_mode(FILE_SHARE_READ)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(&current)?;
    let handle = file.as_raw_handle() as _;
    let mut info = BY_HANDLE_FILE_INFORMATION::default();
    // SAFETY: info is a plain output struct and handle is live throughout.
    if unsafe { GetFileInformationByHandle(handle, &mut info) } == 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    ensure!(
        file.metadata()?.is_file()
            && info.nNumberOfLinks == 1
            && info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT == 0,
        "expected a regular file without hard links"
    );
    // Recheck the actual handle to catch a parent directory swap between lookups.
    let mut buf = vec![0u16; 32768];
    // SAFETY: buf is writable for the specified length and the file is live.
    let n = unsafe { GetFinalPathNameByHandleW(handle, buf.as_mut_ptr(), buf.len() as u32, 0) }
        as usize;
    ensure!(n > 0 && n < buf.len(), "cannot verify final path");
    let actual = std::ffi::OsString::from_wide(&buf[..n]);
    ensure!(
        Path::new(&crate::strip_windows_verbatim(Path::new(&actual))) == current,
        "file path changed"
    );
    let identity = ((info.dwVolumeSerialNumber as u128) << 64)
        | ((info.nFileIndexHigh as u128) << 32)
        | info.nFileIndexLow as u128;
    Ok((file, identity))
}
