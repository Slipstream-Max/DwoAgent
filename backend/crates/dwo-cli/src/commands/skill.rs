use crate::*;

pub(crate) async fn run_skill(command: SkillCommand) -> Result<()> {
    match command {
        SkillCommand::List => {
            let value = ipc::request("skill.list", json!({})).await?;
            render::write_value(&value)?;
        }
        SkillCommand::Add {
            source,
            name,
            reference,
        } => {
            if reference {
                let path = source.to_string_lossy().into_owned();
                ipc::request("skill.ref.add", json!({ "path": path })).await?;
                output::line(format_args!("Referenced skill path {}", source.display()))?;
                return Ok(());
            }
            let import = read_skill_import(&source, name)?;
            let files = import
                .files
                .into_iter()
                .map(|file| {
                    json!({
                        "path": file.path,
                        "contentBase64": STANDARD.encode(file.content),
                    })
                })
                .collect::<Vec<_>>();
            let name = import.name;
            ipc::request("skill.add", json!({"name": name, "files": files})).await?;
            output::line(format_args!("Added skill {name}"))?;
        }
        SkillCommand::Enable { id } => {
            ipc::request("skill.set", json!({ "id": id, "enabled": true })).await?;
            output::line(format_args!("Enabled skill {id}"))?;
        }
        SkillCommand::Disable { id } => {
            ipc::request("skill.set", json!({ "id": id, "enabled": false })).await?;
            output::line(format_args!("Disabled skill {id}"))?;
        }
        SkillCommand::Remove { name } => {
            let value = ipc::request("skill.del", json!({"name": name})).await?;
            anyhow::ensure!(value["removed"] == true, "skill not found: {name}");
            output::line(format_args!("Removed skill {name}"))?;
        }
        SkillCommand::RefRemove { path } => {
            let value = ipc::request("skill.ref.del", json!({ "path": path })).await?;
            anyhow::ensure!(
                value["removed"] == true,
                "skill reference not found: {path}"
            );
            output::line(format_args!("Removed skill reference {path}"))?;
        }
    }
    Ok(())
}

pub(crate) struct SkillImport {
    pub(crate) name: String,
    pub(crate) files: Vec<SkillImportFile>,
}

pub(crate) struct SkillImportFile {
    pub(crate) path: String,
    pub(crate) content: Vec<u8>,
}

pub(crate) fn read_skill_import(source: &Path, name: Option<String>) -> Result<SkillImport> {
    let metadata = std::fs::symlink_metadata(source)
        .with_context(|| format!("read skill source {}", source.display()))?;
    anyhow::ensure!(
        !metadata.file_type().is_symlink(),
        "skill source must not be a symbolic link: {}",
        source.display()
    );
    if metadata.is_file() {
        let extension = source.extension().and_then(|extension| extension.to_str());
        anyhow::ensure!(
            extension.is_some_and(|extension| extension.eq_ignore_ascii_case("md")),
            "skill file must have a .md extension: {}",
            source.display()
        );
        let inferred = skill_name_for_file(source)?;
        return Ok(SkillImport {
            name: name.unwrap_or(inferred),
            files: vec![SkillImportFile {
                path: "SKILL.md".to_string(),
                content: std::fs::read(source)
                    .with_context(|| format!("read skill file {}", source.display()))?,
            }],
        });
    }
    anyhow::ensure!(
        metadata.is_dir(),
        "skill source must be a Markdown file or directory: {}",
        source.display()
    );
    let inferred = source
        .file_name()
        .and_then(|name| name.to_str())
        .filter(|name| !name.is_empty())
        .context("skill directory has no usable name; pass --name")?
        .to_string();
    let mut files = Vec::new();
    collect_skill_import_files(source, source, &mut files)?;
    files.sort_by(|left, right| left.path.cmp(&right.path));
    anyhow::ensure!(
        files.iter().any(|file| file.path == "SKILL.md"),
        "skill directory must contain SKILL.md at its root"
    );
    Ok(SkillImport {
        name: name.unwrap_or(inferred),
        files,
    })
}

pub(crate) fn skill_name_for_file(source: &Path) -> Result<String> {
    let filename = source.file_name().and_then(|name| name.to_str());
    let name = if filename.is_some_and(|name| name.eq_ignore_ascii_case("SKILL.md")) {
        source
            .parent()
            .and_then(Path::file_name)
            .and_then(|name| name.to_str())
    } else {
        source.file_stem().and_then(|name| name.to_str())
    };
    name.filter(|name| !name.is_empty())
        .map(str::to_string)
        .context("skill file has no usable name; pass --name")
}

pub(crate) fn collect_skill_import_files(
    root: &Path,
    directory: &Path,
    files: &mut Vec<SkillImportFile>,
) -> Result<()> {
    let mut entries = std::fs::read_dir(directory)
        .with_context(|| format!("read skill directory {}", directory.display()))?
        .collect::<std::io::Result<Vec<_>>>()?;
    entries.sort_by_key(std::fs::DirEntry::file_name);
    for entry in entries {
        let path = entry.path();
        let file_type = entry.file_type()?;
        anyhow::ensure!(
            !file_type.is_symlink(),
            "skill directory must not contain symbolic links: {}",
            path.display()
        );
        if file_type.is_dir() {
            collect_skill_import_files(root, &path, files)?;
        } else if file_type.is_file() {
            let relative = path
                .strip_prefix(root)
                .expect("skill import path must remain below its root");
            let path = relative
                .components()
                .map(|component| {
                    component
                        .as_os_str()
                        .to_str()
                        .context("skill source path is not valid UTF-8")
                })
                .collect::<Result<Vec<_>>>()?
                .join("/");
            files.push(SkillImportFile {
                path,
                content: std::fs::read(entry.path())
                    .with_context(|| format!("read skill file {}", entry.path().display()))?,
            });
        }
    }
    Ok(())
}

/// Largest prompt accepted from `--prompt-file`.
pub(crate) const PROMPT_FILE_LIMIT: u64 = 1024 * 1024;

/// Prompt text may arrive on the command line or in a file.
///
/// Multi-line text must not travel through argv on Windows: when `dwo` resolves
/// to a `.cmd` shim, `cmd.exe` ends the command line at the first line break, so
/// the remainder of the message *and* every flag after it are silently dropped.
/// `dwo session prompt "<multi-line>" --to <id>` then quietly creates a new
/// session instead of messaging `--to`'s target.
pub(crate) fn read_prompt_text(
    message: Option<String>,
    prompt_file: Option<&Path>,
) -> Result<String> {
    let text = match (message, prompt_file) {
        (Some(text), None) => text,
        (None, Some(path)) => read_prompt_file(path)?,
        (Some(_), Some(_)) => bail!("pass either MESSAGE or --prompt-file, not both"),
        (None, None) => bail!("prompt text is required: pass MESSAGE or --prompt-file <PATH>"),
    };
    if text.trim().is_empty() {
        bail!("prompt text is empty");
    }
    Ok(text)
}

pub(crate) fn read_prompt_file(path: &Path) -> Result<String> {
    let extension = path
        .extension()
        .and_then(|value| value.to_str())
        .map(|value| value.to_ascii_lowercase());
    if !matches!(extension.as_deref(), Some("txt" | "md" | "markdown")) {
        bail!(
            "--prompt-file only accepts .txt and .md files, got {}",
            path.display()
        );
    }
    let metadata =
        std::fs::metadata(path).with_context(|| format!("stat prompt file {}", path.display()))?;
    if !metadata.is_file() {
        bail!(
            "--prompt-file must point at a regular file: {}",
            path.display()
        );
    }
    if metadata.len() > PROMPT_FILE_LIMIT {
        bail!(
            "--prompt-file is limited to {} bytes, {} is {} bytes",
            PROMPT_FILE_LIMIT,
            path.display(),
            metadata.len()
        );
    }
    let bytes =
        std::fs::read(path).with_context(|| format!("read prompt file {}", path.display()))?;
    let text = String::from_utf8(bytes)
        .with_context(|| format!("prompt file is not valid UTF-8: {}", path.display()))?;
    Ok(text.trim_end_matches(['\r', '\n']).to_string())
}
