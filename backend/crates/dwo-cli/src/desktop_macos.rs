use std::path::{Path, PathBuf};

#[cfg(target_os = "macos")]
use anyhow::{Context, Result, bail, ensure};
#[cfg(target_os = "macos")]
use serde_json::{Value, json};

#[cfg(all(unix, not(target_os = "macos"), test))]
use crate::same_path;
#[cfg(target_os = "macos")]
use crate::{init, ipc, same_path, wait_for_daemon_exit};
#[cfg(all(unix, not(target_os = "macos"), test))]
use anyhow::Result;
#[cfg(target_os = "macos")]
use dwo_platform::autostart;

#[cfg(target_os = "macos")]
const RELEASE_STATE: &str = ".macos-desktop-release";
#[cfg(target_os = "macos")]
const RELEASE_STATE_SCHEMA: &str = "cli=1";

const SHELL_BLOCK_START: &str = "# >>> DwoAgent CLI >>>";
const SHELL_BLOCK_END: &str = "# <<< DwoAgent CLI <<<";

const POSIX_PATH_BLOCK: &str = "\
# >>> DwoAgent CLI >>>
case \":$PATH:\" in
  *\":$HOME/.local/bin:\"*) ;;
  *) export PATH=\"$HOME/.local/bin:$PATH\" ;;
esac
# <<< DwoAgent CLI <<<";

const FISH_PATH_BLOCK: &str = "\
# >>> DwoAgent CLI >>>
if not contains \"$HOME/.local/bin\" $PATH
    set -gx PATH \"$HOME/.local/bin\" $PATH
end
# <<< DwoAgent CLI <<<";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ShellSyntax {
    Posix,
    Fish,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct ShellProfileTarget {
    path: PathBuf,
    syntax: ShellSyntax,
    create_if_missing: bool,
}

#[cfg(target_os = "macos")]
pub(super) fn service_path() -> Result<Option<std::ffi::OsString>> {
    let exe = dwo_platform::current_exe_resolved()?;
    let Some(helpers) = exe.parent().filter(|p| p.ends_with("Contents/Helpers")) else {
        return Ok(None);
    };
    // Finder and launchd do not source interactive shell profiles. Include
    // the bundled CLI and common binary locations without executing dotfiles.
    let mut dirs = vec![helpers.to_owned()];
    let inherited = std::env::var_os("PATH").unwrap_or_default();
    dirs.extend(std::env::split_paths(&inherited).filter(|p| p.is_absolute()));
    if let Some(home) = std::env::var_os("HOME")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
    {
        dirs.extend([home.join(".local/bin"), home.join("bin")]);
    }
    dirs.extend(
        [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]
        .map(PathBuf::from),
    );
    let mut seen = std::collections::HashSet::new();
    dirs.retain(|dir| seen.insert(dir.clone()));
    Ok(Some(std::env::join_paths(dirs)?))
}

#[cfg(target_os = "macos")]
pub(super) async fn run(profile: &Path, uninstall: bool) -> Result<()> {
    let exe = std::env::current_exe()?.canonicalize()?;
    let contents = exe
        .parent()
        .filter(|p| p.ends_with("Helpers"))
        .and_then(Path::parent)
        .filter(|p| p.ends_with("Contents"))
        .context("run this command with the bundled dwo executable")?;
    let release = std::fs::read_to_string(contents.join("Resources/dwo-release"))?;
    let release = release.trim();
    ensure!(!release.is_empty(), "missing desktop build identifier");

    let bundle = contents.parent().context("missing application bundle")?;
    let home = std::env::var_os("HOME")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute());
    let installed = [
        Some(PathBuf::from("/Applications")),
        home.as_ref().map(|p| p.join("Applications")),
    ]
    .into_iter()
    .flatten()
    .any(|dir| same_path(&dir.join("DwoAgent.app"), bundle));
    ensure!(
        installed,
        "move DwoAgent.app to Applications and open it from Finder"
    );

    let profile = std::path::absolute(profile)?;
    let is_default_profile = same_path(&profile, &dwo_paths::default_profile_root()?);
    let state = profile.join(RELEASE_STATE);
    if uninstall {
        stop_matching_daemon(&profile).await?;
        autostart::remove_desktop_agent(&exe, &profile)?;
        if is_default_profile && let Some(home) = home.as_deref() {
            remove_cli_for_home(home, &exe);
        }
        match std::fs::remove_file(state) {
            Ok(()) => (),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => (),
            Err(e) => return Err(e.into()),
        }
        return Ok(());
    }

    let previous = match std::fs::read_to_string(&state) {
        Ok(text) => Some(text),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(e) => return Err(e.into()),
    };
    let build = format!("{release}\n{}\n{RELEASE_STATE_SCHEMA}\n", bundle.display());
    if previous.as_deref() == Some(build.as_str()) && profile.join("profile.yaml").is_file() {
        return Ok(());
    }

    init::initialize(&profile, false)?;
    // The singleton socket is per user, not per profile. Never stop a daemon
    // for another profile to take it over, even on first launch or uninstall.
    stop_matching_daemon(&profile).await?;
    if is_default_profile {
        autostart::setup_desktop_agent(&profile, &exe, previous.is_none())?;
        if let Some(home) = home.as_deref() {
            install_cli_for_home(home, &exe);
        }
    }
    dwo_platform::atomic_file::write_sync(&state, build.as_bytes())?;
    Ok(())
}

#[cfg(target_os = "macos")]
async fn stop_matching_daemon(profile: &Path) -> Result<()> {
    if !ipc::InstanceLock::held() {
        return Ok(());
    }
    let status = ipc::request("daemon.get", json!({})).await;
    if !ipc::InstanceLock::held() {
        return Ok(());
    }
    if !status
        .as_ref()
        .ok()
        .and_then(|v| v.get("profileRoot"))
        .and_then(Value::as_str)
        .is_some_and(|path| same_path(Path::new(path), profile))
    {
        bail!(
            "cannot verify that the running daemon uses {}; stop it manually before continuing",
            profile.display()
        );
    }
    let _ = ipc::request("daemon.stop", json!({})).await;
    wait_for_daemon_exit().await
}

#[cfg(target_os = "macos")]
fn install_cli_for_home(home: &Path, exe: &Path) {
    let zdotdir = std::env::var_os("ZDOTDIR")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute());
    let shell = std::env::var("SHELL").ok();
    install_cli_for_home_with_env(home, exe, zdotdir.as_deref(), shell.as_deref());
}

#[cfg(target_os = "macos")]
fn remove_cli_for_home(home: &Path, exe: &Path) {
    let zdotdir = std::env::var_os("ZDOTDIR")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute());
    let shell = std::env::var("SHELL").ok();
    remove_cli_for_home_with_env(home, exe, zdotdir.as_deref(), shell.as_deref());
}

#[cfg(any(target_os = "macos", all(unix, test)))]
fn cli_symlink_path(home: &Path) -> PathBuf {
    home.join(".local/bin/dwo")
}

#[cfg(any(target_os = "macos", all(unix, test)))]
fn install_cli_for_home_with_env(
    home: &Path,
    exe: &Path,
    zdotdir: Option<&Path>,
    shell_env: Option<&str>,
) {
    let link_path = cli_symlink_path(home);
    match ensure_cli_symlink(&link_path, exe) {
        Ok(true) => install_shell_path_blocks(home, zdotdir, shell_env),
        Ok(false) => (),
        Err(err) => {
            eprintln!(
                "warning: failed to install CLI symlink at {}: {err:#}",
                link_path.display()
            );
        }
    }
}

#[cfg(any(target_os = "macos", all(unix, test)))]
fn remove_cli_for_home_with_env(
    home: &Path,
    exe: &Path,
    zdotdir: Option<&Path>,
    shell_env: Option<&str>,
) {
    let link_path = cli_symlink_path(home);
    if symlink_points_to_other_dwo_app(&link_path, exe) {
        return;
    }
    remove_cli_symlink_if_matching(&link_path, exe);
    remove_shell_path_blocks(home, zdotdir, shell_env);
}

#[cfg(any(target_os = "macos", all(unix, test)))]
fn resolve_symlink_target(link_path: &Path, target: PathBuf) -> PathBuf {
    if target.is_absolute() {
        target
    } else {
        link_path
            .parent()
            .map(|parent| parent.join(&target))
            .unwrap_or(target)
    }
}

#[cfg(any(target_os = "macos", all(unix, test)))]
fn ensure_cli_symlink(link_path: &Path, exe: &Path) -> Result<bool> {
    let bin_dir = link_path
        .parent()
        .ok_or_else(|| anyhow::anyhow!("CLI symlink path has no parent"))?;
    std::fs::create_dir_all(bin_dir)?;

    match std::fs::symlink_metadata(link_path) {
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
            std::os::unix::fs::symlink(exe, link_path)?;
            Ok(true)
        }
        Err(err) => Err(err.into()),
        Ok(meta) if meta.file_type().is_symlink() => {
            let existing = resolve_symlink_target(link_path, std::fs::read_link(link_path)?);
            if same_path(&existing, exe) {
                return Ok(true);
            }
            if !is_managed_cli_target(&existing) {
                eprintln!(
                    "warning: keeping existing CLI symlink {} -> {}",
                    link_path.display(),
                    existing.display()
                );
                return Ok(false);
            }
            let tmp = bin_dir.join(format!(".dwo.tmp.{}", std::process::id()));
            let _ = std::fs::remove_file(&tmp);
            std::os::unix::fs::symlink(exe, &tmp)?;
            if let Err(err) = std::fs::rename(&tmp, link_path) {
                let _ = std::fs::remove_file(&tmp);
                return Err(err.into());
            }
            Ok(true)
        }
        Ok(_) => {
            eprintln!(
                "warning: keeping existing file at {} (not a DwoAgent symlink)",
                link_path.display()
            );
            Ok(false)
        }
    }
}

#[cfg(any(target_os = "macos", all(unix, test)))]
fn symlink_points_to_other_dwo_app(link_path: &Path, exe: &Path) -> bool {
    let Ok(meta) = std::fs::symlink_metadata(link_path) else {
        return false;
    };
    if !meta.file_type().is_symlink() {
        return false;
    }
    let Ok(target) = std::fs::read_link(link_path) else {
        return false;
    };
    let resolved = resolve_symlink_target(link_path, target);
    is_managed_cli_target(&resolved) && !same_path(&resolved, exe) && resolved.exists()
}

#[cfg(any(target_os = "macos", all(unix, test)))]
fn remove_cli_symlink_if_matching(link_path: &Path, exe: &Path) {
    let Ok(meta) = std::fs::symlink_metadata(link_path) else {
        return;
    };
    if !meta.file_type().is_symlink() {
        return;
    }
    let Ok(target) = std::fs::read_link(link_path) else {
        return;
    };
    let resolved = resolve_symlink_target(link_path, target);
    let matches_this_app = same_path(&resolved, exe);
    let dangling_dwo_app = is_managed_cli_target(&resolved) && !resolved.exists();
    if (matches_this_app || dangling_dwo_app)
        && let Err(err) = std::fs::remove_file(link_path)
    {
        eprintln!(
            "warning: failed to remove CLI symlink {}: {err}",
            link_path.display()
        );
    }
}

fn is_managed_cli_target(target: &Path) -> bool {
    let mut parts = target.components().rev();
    for expected in ["dwo", "Helpers", "Contents", "DwoAgent.app"] {
        let Some(std::path::Component::Normal(component)) = parts.next() else {
            return false;
        };
        if !component.to_string_lossy().eq_ignore_ascii_case(expected) {
            return false;
        }
    }
    true
}

fn shell_profile_targets(
    home: &Path,
    zdotdir: Option<&Path>,
    shell_env: Option<&str>,
) -> Vec<ShellProfileTarget> {
    let shell_name = shell_env
        .and_then(|value| Path::new(value).file_name())
        .and_then(|name| name.to_str());
    let zsh_dir = zdotdir.filter(|path| path.is_absolute()).unwrap_or(home);
    vec![
        ShellProfileTarget {
            path: zsh_dir.join(".zprofile"),
            syntax: ShellSyntax::Posix,
            create_if_missing: true,
        },
        ShellProfileTarget {
            path: zsh_dir.join(".zshrc"),
            syntax: ShellSyntax::Posix,
            create_if_missing: true,
        },
        ShellProfileTarget {
            path: home.join(".bash_profile"),
            syntax: ShellSyntax::Posix,
            create_if_missing: shell_name == Some("bash"),
        },
        ShellProfileTarget {
            path: home.join(".bashrc"),
            syntax: ShellSyntax::Posix,
            create_if_missing: false,
        },
        ShellProfileTarget {
            path: home.join(".config/fish/config.fish"),
            syntax: ShellSyntax::Fish,
            create_if_missing: shell_name == Some("fish"),
        },
    ]
}

fn install_shell_path_blocks(home: &Path, zdotdir: Option<&Path>, shell_env: Option<&str>) {
    for target in shell_profile_targets(home, zdotdir, shell_env) {
        let existing = match std::fs::read_to_string(&target.path) {
            Ok(content) => Some(content),
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => None,
            Err(err) => {
                eprintln!(
                    "warning: failed to read shell profile {}: {err}",
                    target.path.display()
                );
                continue;
            }
        };
        if existing.is_none() && !target.create_if_missing {
            continue;
        }
        let block = match target.syntax {
            ShellSyntax::Posix => POSIX_PATH_BLOCK,
            ShellSyntax::Fish => FISH_PATH_BLOCK,
        };
        let current = existing.as_deref().unwrap_or("");
        let updated = upsert_shell_block(current, block);
        if existing.as_deref() == Some(updated.as_str()) {
            continue;
        }
        if let Some(parent) = target.path.parent()
            && let Err(err) = std::fs::create_dir_all(parent)
        {
            eprintln!(
                "warning: failed to create directory for {}: {err}",
                target.path.display()
            );
            continue;
        }
        // Write directly rather than temp+rename so symlinked dotfiles stay symlinks.
        if let Err(err) = std::fs::write(&target.path, updated) {
            eprintln!(
                "warning: failed to update shell profile {}: {err}",
                target.path.display()
            );
        }
    }
}

fn remove_shell_path_blocks(home: &Path, zdotdir: Option<&Path>, shell_env: Option<&str>) {
    for target in shell_profile_targets(home, zdotdir, shell_env) {
        let existing = match std::fs::read_to_string(&target.path) {
            Ok(content) => content,
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => continue,
            Err(err) => {
                eprintln!(
                    "warning: failed to read shell profile {}: {err}",
                    target.path.display()
                );
                continue;
            }
        };
        let Some(updated) = remove_shell_block(&existing) else {
            continue;
        };
        if let Err(err) = std::fs::write(&target.path, updated) {
            eprintln!(
                "warning: failed to clean shell profile {}: {err}",
                target.path.display()
            );
        }
    }
}

fn find_marked_block(content: &str) -> Option<(usize, usize)> {
    let mut offset = 0;
    let mut start = None;
    for chunk in content.split_inclusive('\n') {
        let line = chunk.strip_suffix('\n').unwrap_or(chunk);
        let line = line.strip_suffix('\r').unwrap_or(line);
        if start.is_none() {
            if line == SHELL_BLOCK_START {
                start = Some(offset);
            }
        } else if line == SHELL_BLOCK_END {
            return Some((start.unwrap(), offset + chunk.len()));
        }
        offset += chunk.len();
    }
    None
}

fn upsert_shell_block(content: &str, block: &str) -> String {
    let replacement = format!("{block}\n");
    if let Some((start, end)) = find_marked_block(content) {
        let mut out = String::with_capacity(content.len() + replacement.len());
        out.push_str(&content[..start]);
        out.push_str(&replacement);
        out.push_str(&content[end..]);
        return out;
    }
    if content.is_empty() {
        return replacement;
    }
    let mut out = String::with_capacity(content.len() + replacement.len() + 2);
    out.push_str(content);
    if !out.ends_with('\n') {
        out.push('\n');
    }
    if !out.ends_with("\n\n") {
        out.push('\n');
    }
    out.push_str(&replacement);
    out
}

fn remove_shell_block_once(content: &str) -> Option<String> {
    let (start, end) = find_marked_block(content)?;
    let mut before = &content[..start];
    let mut after = &content[end..];
    if before.ends_with("\r\n\r\n") {
        before = &before[..before.len() - 2];
    } else if before.ends_with("\n\n") {
        before = &before[..before.len() - 1];
    } else if before.is_empty() {
        after = after
            .strip_prefix("\r\n")
            .or_else(|| after.strip_prefix('\n'))
            .unwrap_or(after);
    }
    let mut out = String::with_capacity(before.len() + after.len());
    out.push_str(before);
    out.push_str(after);
    Some(out)
}

fn remove_shell_block(content: &str) -> Option<String> {
    let mut current = remove_shell_block_once(content)?;
    while let Some(next) = remove_shell_block_once(&current) {
        current = next;
    }
    Some(current)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recognizes_only_dwo_app_bundle_cli_targets() {
        assert!(is_managed_cli_target(Path::new(
            "/Applications/DwoAgent.app/Contents/Helpers/dwo"
        )));
        assert!(is_managed_cli_target(Path::new(
            "/Users/alice/Applications/DwoAgent.app/Contents/Helpers/dwo"
        )));
        assert!(is_managed_cli_target(Path::new(
            "/Applications/dwoagent.app/contents/helpers/dwo"
        )));
        assert!(!is_managed_cli_target(Path::new(
            "/Applications/Other.app/Contents/Helpers/dwo"
        )));
        assert!(!is_managed_cli_target(Path::new(
            "/Users/alice/src/dwo/backend/target/release/dwo"
        )));
        assert!(!is_managed_cli_target(Path::new("dwo")));
    }

    #[test]
    fn shell_block_upsert_and_remove_round_trip_cleanly() {
        let installed = upsert_shell_block("", POSIX_PATH_BLOCK);
        assert_eq!(installed, format!("{POSIX_PATH_BLOCK}\n"));
        assert_eq!(upsert_shell_block(&installed, POSIX_PATH_BLOCK), installed);
        assert_eq!(remove_shell_block(&installed).as_deref(), Some(""));

        let existing = "export EDITOR=vim\n";
        let with_block = upsert_shell_block(existing, POSIX_PATH_BLOCK);
        assert_eq!(
            with_block,
            format!("export EDITOR=vim\n\n{POSIX_PATH_BLOCK}\n")
        );
        assert_eq!(
            upsert_shell_block(&with_block, POSIX_PATH_BLOCK),
            with_block
        );
        assert_eq!(remove_shell_block(&with_block).as_deref(), Some(existing));

        let no_trailing_nl = "export EDITOR=vim";
        let with_block = upsert_shell_block(no_trailing_nl, POSIX_PATH_BLOCK);
        assert_eq!(
            with_block,
            format!("export EDITOR=vim\n\n{POSIX_PATH_BLOCK}\n")
        );
        assert_eq!(
            remove_shell_block(&with_block).as_deref(),
            Some("export EDITOR=vim\n")
        );
    }

    #[test]
    fn shell_block_updates_in_place_and_preserves_surrounding_content() {
        let content = "\
export A=1

# >>> DwoAgent CLI >>>
export PATH=\"$HOME/.local/bin:$PATH\"
# <<< DwoAgent CLI <<<

export B=2
";
        let updated = upsert_shell_block(content, POSIX_PATH_BLOCK);
        assert_eq!(
            updated,
            format!("export A=1\n\n{POSIX_PATH_BLOCK}\n\nexport B=2\n")
        );
        let removed = remove_shell_block(&updated).unwrap();
        assert_eq!(removed, "export A=1\n\nexport B=2\n");
    }

    #[test]
    fn shell_block_ignores_unclosed_marker_without_data_loss() {
        let broken = "export A=1\n# >>> DwoAgent CLI >>>\nexport IMPORTANT=1\n";
        assert_eq!(remove_shell_block(broken), None);
    }

    #[test]
    fn install_and_remove_shell_path_blocks_handles_zsh_bash_and_fish() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path();
        std::fs::write(home.join(".bashrc"), "export BASH_USER=1\n").unwrap();
        std::fs::create_dir_all(home.join(".config/fish")).unwrap();
        std::fs::write(home.join(".config/fish/config.fish"), "set -gx FOO bar\n").unwrap();

        install_shell_path_blocks(home, None, Some("/bin/zsh"));

        for file in [".zprofile", ".zshrc", ".bashrc"] {
            let content = std::fs::read_to_string(home.join(file)).unwrap();
            assert!(
                content.contains(POSIX_PATH_BLOCK),
                "{file} missing POSIX PATH block: {content}"
            );
        }
        assert!(
            !home.join(".bash_profile").exists(),
            "missing .bash_profile should not be created when SHELL is zsh"
        );
        let fish = std::fs::read_to_string(home.join(".config/fish/config.fish")).unwrap();
        assert!(fish.contains(FISH_PATH_BLOCK), "fish missing block: {fish}");

        remove_shell_path_blocks(home, None, Some("/bin/zsh"));

        assert_eq!(std::fs::read_to_string(home.join(".zprofile")).unwrap(), "");
        assert_eq!(std::fs::read_to_string(home.join(".zshrc")).unwrap(), "");
        assert_eq!(
            std::fs::read_to_string(home.join(".bashrc")).unwrap(),
            "export BASH_USER=1\n"
        );
        assert_eq!(
            std::fs::read_to_string(home.join(".config/fish/config.fish")).unwrap(),
            "set -gx FOO bar\n"
        );
    }

    #[test]
    fn shell_profile_targets_respects_zdotdir_and_login_shell() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path();
        let zdotdir = home.join("zsh-cfg");
        let bash_targets = shell_profile_targets(home, Some(&zdotdir), Some("/bin/bash"));
        assert_eq!(bash_targets[0].path, zdotdir.join(".zprofile"));
        assert_eq!(bash_targets[1].path, zdotdir.join(".zshrc"));
        assert!(
            bash_targets
                .iter()
                .find(|t| t.path == home.join(".bash_profile"))
                .unwrap()
                .create_if_missing
        );
        assert!(
            !bash_targets
                .iter()
                .find(|t| t.path == home.join(".config/fish/config.fish"))
                .unwrap()
                .create_if_missing
        );

        let fish_targets = shell_profile_targets(home, None, Some("/opt/homebrew/bin/fish"));
        assert!(
            fish_targets
                .iter()
                .find(|t| t.path == home.join(".config/fish/config.fish"))
                .unwrap()
                .create_if_missing
        );
    }

    #[cfg(unix)]
    #[test]
    fn cli_symlink_install_upgrade_protect_and_uninstall() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        std::fs::create_dir_all(&home).unwrap();

        let app1_exe = dir
            .path()
            .join("Applications/DwoAgent.app/Contents/Helpers/dwo");
        let app2_exe = dir
            .path()
            .join("UserApps/DwoAgent.app/Contents/Helpers/dwo");
        for exe in [&app1_exe, &app2_exe] {
            std::fs::create_dir_all(exe.parent().unwrap()).unwrap();
            std::fs::write(exe, "#!/bin/sh\n").unwrap();
        }

        // Fresh install creates symlink + zsh profiles.
        install_cli_for_home_with_env(&home, &app1_exe, None, Some("/bin/zsh"));
        let link = cli_symlink_path(&home);
        assert_eq!(std::fs::read_link(&link).unwrap(), app1_exe);
        assert!(
            std::fs::read_to_string(home.join(".zprofile"))
                .unwrap()
                .contains(POSIX_PATH_BLOCK)
        );

        // Moving to another DwoAgent.app updates the managed symlink.
        install_cli_for_home_with_env(&home, &app2_exe, None, Some("/bin/zsh"));
        assert_eq!(std::fs::read_link(&link).unwrap(), app2_exe);

        // Uninstalling the old copy keeps the active copy's symlink and PATH block.
        remove_cli_for_home_with_env(&home, &app1_exe, None, Some("/bin/zsh"));
        assert_eq!(std::fs::read_link(&link).unwrap(), app2_exe);
        assert!(
            std::fs::read_to_string(home.join(".zprofile"))
                .unwrap()
                .contains(POSIX_PATH_BLOCK)
        );

        // Uninstalling the active copy removes both symlink and PATH block.
        remove_cli_for_home_with_env(&home, &app2_exe, None, Some("/bin/zsh"));
        assert!(std::fs::symlink_metadata(&link).is_err());
        assert_eq!(std::fs::read_to_string(home.join(".zprofile")).unwrap(), "");

        // Existing non-DwoAgent file is never overwritten or removed.
        std::fs::write(&link, "user binary").unwrap();
        install_cli_for_home_with_env(&home, &app1_exe, None, Some("/bin/zsh"));
        assert_eq!(std::fs::read_to_string(&link).unwrap(), "user binary");
        assert!(
            !std::fs::read_to_string(home.join(".zprofile"))
                .unwrap()
                .contains(POSIX_PATH_BLOCK)
        );
        remove_cli_for_home_with_env(&home, &app1_exe, None, Some("/bin/zsh"));
        assert_eq!(std::fs::read_to_string(&link).unwrap(), "user binary");
    }
}
