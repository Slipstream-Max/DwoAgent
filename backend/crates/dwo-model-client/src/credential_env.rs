use std::io;

pub fn is_api_key_env_set(name: &str) -> bool {
    read(name).is_ok_and(|value| value.is_some_and(|key| !key.trim().is_empty()))
}

#[cfg(not(windows))]
pub(crate) fn read(name: &str) -> io::Result<Option<String>> {
    Ok(std::env::var(name).ok())
}

#[cfg(windows)]
pub(crate) fn read(name: &str) -> io::Result<Option<String>> {
    use std::collections::HashSet;
    use std::sync::{Mutex, OnceLock};
    use winreg::RegKey;
    use winreg::enums::{HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE, KEY_QUERY_VALUE};

    fn stored_value(hive: RegKey, path: &str, name: &str) -> io::Result<Option<String>> {
        match hive
            .open_subkey_with_flags(path, KEY_QUERY_VALUE)
            .and_then(|key| key.get_value(name))
        {
            Ok(value) => Ok(Some(value)),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(error),
        }
    }

    // A key deleted from persistent settings must not fall back to an old
    // copy inherited when the daemon started. Keep tracking across reloads.
    static PERSISTED: OnceLock<Mutex<HashSet<String>>> = OnceLock::new();
    let mut persisted = PERSISTED.get_or_init(Mutex::default).lock().unwrap();
    let value = match stored_value(RegKey::predef(HKEY_CURRENT_USER), "Environment", name)? {
        Some(value) => Some(value),
        None => stored_value(
            RegKey::predef(HKEY_LOCAL_MACHINE),
            r"SYSTEM\CurrentControlSet\Control\Session Manager\Environment",
            name,
        )?,
    };
    let normalized_name = name.to_uppercase();
    if value.is_some() {
        persisted.insert(normalized_name);
        Ok(value)
    } else if persisted.contains(&normalized_name) {
        Ok(None)
    } else {
        Ok(std::env::var(name).ok())
    }
}
