//! User data defaults and profile directory layout constants shared by the
//! CLI, launcher, daemon, and agent service.
use std::path::PathBuf;

/// Agent 定制目录：`SYSTEM.md`、`AGENTS.md`、`skills/`、`hooks.json`。
pub const AGENTS_DIR: &str = ".agents";

/// 系统提示词文件。
pub const SYSTEM_PROMPT_FILE: &str = ".agents/SYSTEM.md";

/// 全局常驻规则文件。
pub const AGENTS_RULES_FILE: &str = ".agents/AGENTS.md";

/// 已安装（托管）技能目录。
pub const SKILLS_DIR: &str = ".agents/skills";

/// 全局 Hooks 配置文件（兼容 Claude Code / Codex JSON）。
pub const HOOKS_FILE: &str = ".agents/hooks.json";

/// 配置文件总目录：`providers/`、`models/`、`client-prefs.json`、`hooks-state.json`。
pub const CONFIG_DIR: &str = "config";

/// 供应商配置目录：包含 `provider-catalog.yaml` 与 `provider-extra.yaml`。
pub const PROVIDERS_DIR: &str = "config/providers";

/// 出厂供应商预设库文件。
pub const PROVIDER_CATALOG_FILE: &str = "config/providers/provider-catalog.yaml";

/// 用户配置、修改或新建的供应商文件。
pub const PROVIDER_EXTRA_FILE: &str = "config/providers/provider-extra.yaml";

/// 模型目录：包含 `model-catalog.yaml` 与 `model-extra.yaml`。
pub const MODELS_DIR: &str = "config/models";

/// 出厂/可更新模型预设库文件。
pub const MODEL_CATALOG_FILE: &str = "config/models/model-catalog.yaml";

/// 用户修改或新建的模型家族文件。
pub const MODEL_EXTRA_FILE: &str = "config/models/model-extra.yaml";


/// 前端偏好与新手引导状态文件（原 `config/onboarding.json` 已并入此文件）。
pub const CLIENT_PREFS_FILE: &str = "config/client-prefs.json";

/// Hooks 开关与项目级 `hooks.json` 信任状态文件。
pub const HOOKS_STATE_FILE: &str = "config/hooks-state.json";

/// 历史独立引导完成状态文件（仅用于旧版本迁移与回退读取）。
pub const LEGACY_ONBOARDING_FILE: &str = "config/onboarding.json";

/// SQLite 数据库目录。
pub const DATABASE_DIR: &str = "database";

/// 主状态数据库文件（会话、项目、定时任务等）。
pub const STATE_DB_FILE: &str = "database/dwo.sqlite3";

pub fn default_profile_root() -> std::io::Result<PathBuf> {
    resolve_profile(std::env::consts::OS, |key| {
        std::env::var_os(key).map(PathBuf::from)
    })
}

fn resolve_profile(os: &str, env: impl Fn(&str) -> Option<PathBuf>) -> std::io::Result<PathBuf> {
    let absolute = |key| env(key).filter(|path| path.is_absolute());
    let home = absolute(if os == "windows" {
        "USERPROFILE"
    } else {
        "HOME"
    });
    // Existing installations retain their data. Never move a live database or
    // silently start a second, empty profile after an upgrade.
    if let Some(home) = &home {
        let existing = home.join(".dwoagent/profile");
        if existing.join("profile.yaml").is_file() {
            return Ok(existing);
        }
    }
    let missing_home = || {
        std::io::Error::new(
            std::io::ErrorKind::NotFound,
            "cannot determine the user data directory",
        )
    };
    let base = match os {
        "windows" => absolute("LOCALAPPDATA")
            .or_else(|| home.as_ref().map(|p| p.join("AppData/Local")))
            .ok_or_else(missing_home)?
            .join("DwoAgent"),
        "macos" => home.ok_or_else(missing_home)?.join(".dwoagent"),
        _ => absolute("XDG_DATA_HOME")
            .or_else(|| home.as_ref().map(|p| p.join(".local/share")))
            .ok_or_else(missing_home)?
            .join("dwoagent"),
    };
    Ok(base.join("profile"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn platform_defaults_and_legacy_data_are_consistent() {
        let root = tempfile::tempdir().unwrap();
        let home = root.path().join("home");
        let data = root.path().join("data");
        let env = |key: &str| match key {
            "HOME" | "USERPROFILE" => Some(home.clone()),
            "XDG_DATA_HOME" | "LOCALAPPDATA" => Some(data.clone()),
            _ => None,
        };
        assert_eq!(
            resolve_profile("linux", env).unwrap(),
            data.join("dwoagent/profile")
        );
        assert_eq!(
            resolve_profile("windows", env).unwrap(),
            data.join("DwoAgent/profile")
        );
        assert_eq!(
            resolve_profile("macos", env).unwrap(),
            home.join(".dwoagent/profile")
        );
        // The retired macOS Application Support location is no longer honored.
        let retired = home.join("Library/Application Support/DwoAgent/profile");
        std::fs::create_dir_all(&retired).unwrap();
        std::fs::write(retired.join("profile.yaml"), "").unwrap();
        assert_eq!(
            resolve_profile("macos", env).unwrap(),
            home.join(".dwoagent/profile")
        );
        let legacy = home.join(".dwoagent/profile");
        std::fs::create_dir_all(&legacy).unwrap();
        std::fs::write(legacy.join("profile.yaml"), "").unwrap();
        for os in ["windows", "linux", "macos"] {
            assert_eq!(resolve_profile(os, env).unwrap(), legacy);
        }
    }

    #[test]
    fn relative_xdg_paths_are_ignored() {
        let root = tempfile::tempdir().unwrap();
        let actual = resolve_profile("linux", |key| match key {
            "HOME" => Some(root.path().to_owned()),
            "XDG_DATA_HOME" => Some("relative".into()),
            _ => None,
        })
        .unwrap();
        assert_eq!(actual, root.path().join(".local/share/dwoagent/profile"));
    }
}
