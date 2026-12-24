use std::collections::HashMap;

#[cfg(windows)]
use std::collections::HashSet;

#[cfg(windows)]
use winreg::{
    RegKey,
    enums::{HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE},
};

pub(super) fn current() -> HashMap<String, String> {
    #[cfg_attr(not(any(windows, unix)), allow(unused_mut))]
    let mut environment = std::env::vars().collect();
    #[cfg(windows)]
    merge_windows_path(&mut environment);
    #[cfg(unix)]
    apply_unix_terminal_defaults(&mut environment, default_unix_utf8_locale());
    environment
}

#[cfg(unix)]
fn default_unix_utf8_locale() -> &'static str {
    #[cfg(target_os = "macos")]
    {
        "en_US.UTF-8"
    }
    #[cfg(not(target_os = "macos"))]
    {
        "C.UTF-8"
    }
}

/// Daemons launched by `launchd` (macOS) or `systemd --user` / desktop entries
/// (Linux) typically inherit no `TERM`, pager, or locale variables. Because the
/// terminal tool allocates a real PTY, tools like `git` and `man` spawn `less`
/// and emit `WARNING: terminal is not fully functional` (or block waiting for
/// pager input) unless sensible defaults are present.
#[cfg(any(unix, test))]
fn apply_unix_terminal_defaults(environment: &mut HashMap<String, String>, default_lang: &str) {
    let needs_term = environment
        .get("TERM")
        .map(String::as_str)
        .map(str::trim)
        .is_none_or(|value| value.is_empty() || value.eq_ignore_ascii_case("dumb"));
    if needs_term {
        environment.insert("TERM".to_string(), "xterm-256color".to_string());
    }

    for key in ["PAGER", "GIT_PAGER", "MANPAGER", "SYSTEMD_PAGER"] {
        let missing = environment
            .get(key)
            .map(String::as_str)
            .map(str::trim)
            .is_none_or(str::is_empty);
        if missing {
            environment.insert(key.to_string(), "cat".to_string());
        }
    }

    let has_locale = ["LC_ALL", "LC_CTYPE", "LANG"].iter().any(|key| {
        environment
            .get(*key)
            .map(String::as_str)
            .map(str::trim)
            .is_some_and(|value| !value.is_empty())
    });
    if !has_locale {
        environment.insert("LANG".to_string(), default_lang.to_string());
    }
}

#[cfg(windows)]
fn merge_windows_path(environment: &mut HashMap<String, String>) {
    let current = environment_value(environment, "PATH").map(str::to_owned);
    let user = registry_path(RegKey::predef(HKEY_CURRENT_USER))
        .map(|path| expand_windows_percent_variables(&path, environment));
    let machine = registry_path(RegKey::predef(HKEY_LOCAL_MACHINE))
        .map(|path| expand_windows_percent_variables(&path, environment));
    // PowerShell ships beside the backend; it is the only directory this
    // process adds to PATH.
    let bundled_pwsh = dwo_context::shell::bundled_pwsh_dir()
        .and_then(|directory| std::env::join_paths([directory]).ok())
        .map(|value| value.to_string_lossy().into_owned());
    if let Some(path) = merge_path_values([current, user, machine, bundled_pwsh]) {
        set_environment_value(environment, "PATH", path);
    }
}

#[cfg(windows)]
fn environment_value<'a>(environment: &'a HashMap<String, String>, key: &str) -> Option<&'a str> {
    environment
        .iter()
        .find(|(candidate, _)| candidate.eq_ignore_ascii_case(key))
        .map(|(_, value)| value.as_str())
}

#[cfg(windows)]
fn set_environment_value(environment: &mut HashMap<String, String>, key: &str, value: String) {
    let matching_keys = environment
        .keys()
        .filter(|candidate| candidate.eq_ignore_ascii_case(key))
        .cloned()
        .collect::<Vec<_>>();
    for matching_key in matching_keys {
        environment.remove(&matching_key);
    }
    environment.insert(key.to_string(), value);
}

#[cfg(windows)]
fn registry_path(hive: RegKey) -> Option<String> {
    hive.open_subkey("Environment")
        .or_else(|_| {
            hive.open_subkey("SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment")
        })
        .ok()?
        .get_value("Path")
        .ok()
}

#[cfg(windows)]
fn merge_path_values(values: impl IntoIterator<Item = Option<String>>) -> Option<String> {
    let mut entries = Vec::new();
    let mut seen = HashSet::new();
    for value in values.into_iter().flatten() {
        for entry in std::env::split_paths(&value) {
            if entry.as_os_str().is_empty() {
                continue;
            }
            let key = entry.to_string_lossy().to_ascii_lowercase();
            if seen.insert(key) {
                entries.push(entry);
            }
        }
    }
    std::env::join_paths(entries)
        .ok()
        .map(|value| value.to_string_lossy().into_owned())
}

#[cfg(windows)]
fn expand_windows_percent_variables(input: &str, environment: &HashMap<String, String>) -> String {
    let mut output = String::new();
    let mut rest = input;
    while let Some(start) = rest.find('%') {
        output.push_str(&rest[..start]);
        let after = &rest[start + 1..];
        let Some(end) = after.find('%') else {
            output.push('%');
            output.push_str(after);
            return output;
        };
        let name = &after[..end];
        if name.is_empty() {
            output.push_str("%%");
        } else if let Some(value) = environment_value(environment, name) {
            output.push_str(value);
        } else {
            output.push('%');
            output.push_str(name);
            output.push('%');
        }
        rest = &after[end + 1..];
    }
    output.push_str(rest);
    output
}

#[cfg(all(test, windows))]
mod tests {
    use std::path::PathBuf;

    use super::*;

    #[test]
    fn merged_windows_path_deduplicates_entries_in_source_order() {
        let path = merge_path_values([
            Some(r"C:\base;C:\shared".to_string()),
            Some(r"C:\user;C:\shared".to_string()),
            Some(r"C:\system;C:\base".to_string()),
        ])
        .unwrap();
        let entries = std::env::split_paths(&path).collect::<Vec<_>>();
        assert_eq!(
            entries,
            vec![
                PathBuf::from(r"C:\base"),
                PathBuf::from(r"C:\shared"),
                PathBuf::from(r"C:\user"),
                PathBuf::from(r"C:\system"),
            ]
        );
    }

    #[test]
    fn path_is_written_once_with_a_canonical_key() {
        let mut environment = HashMap::from([
            ("Path".to_string(), r"C:\base".to_string()),
            ("USERPROFILE".to_string(), r"C:\Users\dwo".to_string()),
        ]);
        set_environment_value(&mut environment, "PATH", r"C:\merged".to_string());
        assert_eq!(
            environment.get("PATH").map(String::as_str),
            Some(r"C:\merged")
        );
        assert!(!environment.contains_key("Path"));
    }

    #[test]
    fn registry_path_variables_use_the_daemon_environment() {
        let environment = HashMap::from([("USERPROFILE".to_string(), r"C:\Users\dwo".to_string())]);
        assert_eq!(
            expand_windows_percent_variables(r"%USERPROFILE%\bin", &environment),
            r"C:\Users\dwo\bin"
        );
    }
}

#[cfg(test)]
mod unix_defaults_tests {
    use super::*;

    #[test]
    fn fills_term_pagers_and_locale_when_daemon_inherits_empty_environment() {
        let mut environment = HashMap::new();
        apply_unix_terminal_defaults(&mut environment, "en_US.UTF-8");

        assert_eq!(
            environment.get("TERM").map(String::as_str),
            Some("xterm-256color")
        );
        assert_eq!(environment.get("PAGER").map(String::as_str), Some("cat"));
        assert_eq!(
            environment.get("GIT_PAGER").map(String::as_str),
            Some("cat")
        );
        assert_eq!(environment.get("MANPAGER").map(String::as_str), Some("cat"));
        assert_eq!(
            environment.get("SYSTEMD_PAGER").map(String::as_str),
            Some("cat")
        );
        assert_eq!(
            environment.get("LANG").map(String::as_str),
            Some("en_US.UTF-8")
        );
    }

    #[test]
    fn upgrades_dumb_term_and_preserves_explicit_user_values() {
        let mut environment = HashMap::from([
            ("TERM".to_string(), "dumb".to_string()),
            ("PAGER".to_string(), "less -FRX".to_string()),
            ("LC_CTYPE".to_string(), "zh_CN.UTF-8".to_string()),
        ]);
        apply_unix_terminal_defaults(&mut environment, "C.UTF-8");

        assert_eq!(
            environment.get("TERM").map(String::as_str),
            Some("xterm-256color")
        );
        assert_eq!(
            environment.get("PAGER").map(String::as_str),
            Some("less -FRX")
        );
        assert_eq!(
            environment.get("GIT_PAGER").map(String::as_str),
            Some("cat")
        );
        assert!(!environment.contains_key("LANG"));
    }
}
