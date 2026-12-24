#[cfg(windows)]
use std::path::Path;
use std::path::PathBuf;

/// The command shell the terminal and the environment prompt agree on.
///
/// Detected once per call site from the same sources, so the `shell` field
/// reported to the model always matches the wrapper the terminal spawns.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Shell {
    /// PowerShell 7 (`pwsh.exe`) on Windows.
    Pwsh(PathBuf),
    /// POSIX shell on Unix platforms.
    Sh,
}

impl Shell {
    pub fn name(&self) -> &'static str {
        match self {
            Self::Pwsh(_) => "pwsh",
            Self::Sh => "sh",
        }
    }

    pub fn detect() -> Self {
        #[cfg(windows)]
        {
            windows_shell()
        }
        #[cfg(not(windows))]
        {
            Self::Sh
        }
    }
}

#[cfg(windows)]
fn windows_shell() -> Shell {
    Shell::Pwsh(find_pwsh().unwrap_or_else(|| PathBuf::from("pwsh.exe")))
}

/// PowerShell shipped with the installer, at
/// `<install>\runtime\pwsh\<version>`. The newest version directory wins, so an
/// upgrade can add a directory instead of replacing one that a running daemon
/// still has open.
#[cfg(windows)]
pub fn bundled_pwsh_dir() -> Option<PathBuf> {
    let executable = std::env::current_exe().ok()?;
    let install_root = executable.parent()?.parent()?;
    newest_runtime_in(&install_root.join("runtime").join("pwsh"))
}

#[cfg(not(windows))]
pub fn bundled_pwsh_dir() -> Option<PathBuf> {
    None
}

#[cfg(windows)]
fn newest_runtime_in(root: &Path) -> Option<PathBuf> {
    let mut versions = std::fs::read_dir(root)
        .ok()?
        .filter_map(Result::ok)
        .filter(|entry| entry.path().is_dir())
        .filter_map(|entry| {
            let version = parse_version(&entry.file_name().to_string_lossy())?;
            let directory = entry.path();
            directory
                .join("pwsh.exe")
                .is_file()
                .then_some((version, directory))
        })
        .collect::<Vec<_>>();
    versions.sort_by_key(|right| std::cmp::Reverse(right.0));
    versions.into_iter().next().map(|(_, directory)| directory)
}

#[cfg(windows)]
fn parse_version(name: &str) -> Option<(u32, u32, u32)> {
    let mut parts = name.split('.');
    let major = parts.next()?.parse().ok()?;
    let minor = parts.next()?.parse().ok()?;
    let patch = parts.next().unwrap_or("0").parse().ok()?;
    parts.next().is_none().then_some((major, minor, patch))
}

/// Locate PowerShell 7 (`pwsh.exe`): the copy bundled beside the backend
/// first, then `PATH`. Profiles no longer carry their own runtime.
#[cfg(windows)]
fn find_pwsh() -> Option<PathBuf> {
    if let Some(directory) = bundled_pwsh_dir() {
        return Some(directory.join("pwsh.exe"));
    }
    let path = std::env::var_os("PATH")?;
    std::env::split_paths(&path)
        .map(|directory| directory.join("pwsh.exe"))
        .find(|candidate| candidate.is_file())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detected_shell_name_matches_the_variant() {
        let shell = Shell::detect();
        if cfg!(windows) {
            let expected = match &shell {
                Shell::Pwsh(_) => "pwsh",
                Shell::Sh => unreachable!(),
            };
            assert_eq!(shell.name(), expected);
        } else {
            assert_eq!(shell, Shell::Sh);
            assert_eq!(shell.name(), "sh");
        }
    }

    #[cfg(windows)]
    #[test]
    fn pwsh_is_the_windows_shell_when_present() {
        if let Some(path) = find_pwsh() {
            assert!(path.is_file());
            assert_eq!(Shell::detect(), Shell::Pwsh(path));
        }
    }

    #[cfg(windows)]
    #[test]
    fn parse_version_accepts_three_part_versions() {
        assert_eq!(parse_version("7.6.6"), Some((7, 6, 6)));
        assert_eq!(parse_version("7.6"), Some((7, 6, 0)));
        assert_eq!(parse_version("junk"), None);
        assert_eq!(parse_version("7.6.6.1"), None);
    }

    #[cfg(windows)]
    #[test]
    fn newest_bundled_runtime_wins() {
        let directory = tempfile::tempdir().unwrap();
        for version in ["7.5.9", "7.6.6", "7.6.10", "junk"] {
            let runtime = directory.path().join(version);
            std::fs::create_dir_all(&runtime).unwrap();
            std::fs::write(runtime.join("pwsh.exe"), b"").unwrap();
        }
        let selected = newest_runtime_in(directory.path()).unwrap();
        assert_eq!(selected.file_name().unwrap(), "7.6.10");
    }

    #[cfg(windows)]
    #[test]
    fn runtime_without_pwsh_is_ignored() {
        let directory = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(directory.path().join("9.0.0")).unwrap();
        assert!(newest_runtime_in(directory.path()).is_none());
    }
}
