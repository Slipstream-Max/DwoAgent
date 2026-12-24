use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, RwLock};

use serde::{Deserialize, Serialize};

use crate::env_watcher::{ActiveSibling, DynamicEnvironmentSnapshot};
use std::fmt;

type ActiveSiblingsFn = dyn Fn(&Path) -> Vec<ActiveSibling> + Send + Sync;

#[derive(Clone)]
struct ActiveSiblingsProvider(Arc<ActiveSiblingsFn>);

impl fmt::Debug for ActiveSiblingsProvider {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("ActiveSiblingsProvider(..)")
    }
}

use super::environment::EnvironmentSnapshot;
use super::skills::{self, SkillSnapshot, normalize_skill_id};
use super::xml_block;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AgentProfilePaths {
    pub root: PathBuf,
    pub agents_dir: PathBuf,
    pub system_prompt: PathBuf,
    pub agents_rules: PathBuf,
    pub skills: PathBuf,
    pub hooks: PathBuf,
}

impl AgentProfilePaths {
    pub fn new(root: impl Into<PathBuf>) -> Self {
        let root = root.into();
        let agents_dir = root.join(dwo_paths::AGENTS_DIR);
        Self {
            system_prompt: root.join(dwo_paths::SYSTEM_PROMPT_FILE),
            agents_rules: root.join(dwo_paths::AGENTS_RULES_FILE),
            skills: root.join(dwo_paths::SKILLS_DIR),
            hooks: root.join(dwo_paths::HOOKS_FILE),
            root,
            agents_dir,
        }
    }
}

pub fn scan_skill_source(
    source: &Path,
    managed: bool,
) -> Result<Vec<SkillSnapshot>, PromptBuildError> {
    skills::scan_source(source, managed)
        .map_err(|error| PromptBuildError::Skills(error.to_string()))
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RuleSnapshot {
    pub path: PathBuf,
    #[serde(default)]
    pub pwd: PathBuf,
    pub content: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PromptSnapshot {
    /// Mode frozen into this window's system prefix. Later changes are appended.
    #[serde(default)]
    pub persistent: bool,
    pub agent_prompt: String,
    pub rules: Vec<RuleSnapshot>,
    pub skills: Vec<SkillSnapshot>,
    pub environment: EnvironmentSnapshot,
}

impl PromptSnapshot {
    pub fn dynamic(&self) -> DynamicEnvironmentSnapshot {
        DynamicEnvironmentSnapshot {
            agent_prompt: self.agent_prompt.clone(),
            rules: self.rules.clone(),
            skills: self.skills.clone(),
            environment: self.environment.clone(),
            active_siblings: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct SystemPromptBlock {
    pub content: Arc<String>,
    pub snapshot: Option<PromptSnapshot>,
}

impl SystemPromptBlock {
    pub fn is_initialized(&self) -> bool {
        self.snapshot.is_some() && !self.content.trim().is_empty()
    }
}

#[derive(Debug, Clone)]
pub struct SystemPromptBuilder {
    profile: AgentProfilePaths,
    cwd: PathBuf,
    external_skill_dirs: Arc<RwLock<Vec<PathBuf>>>,
    disabled_skills: Arc<RwLock<HashSet<String>>>,
    persistent_prompt: Option<&'static str>,
    tool_prompt: Option<String>,
    subsession_prompt: Option<String>,
    schedule_prompt: Option<String>,
    channel_prompt: Option<String>,
    active_siblings_provider: Option<ActiveSiblingsProvider>,
}

pub type ActiveSiblingsProviderFn = Arc<dyn Fn(&Path) -> Vec<ActiveSibling> + Send + Sync>;

impl SystemPromptBuilder {
    pub fn new(profile_root: impl Into<PathBuf>, cwd: impl Into<PathBuf>) -> Self {
        Self {
            profile: AgentProfilePaths::new(profile_root),
            cwd: cwd.into(),
            external_skill_dirs: Arc::new(RwLock::new(Vec::new())),
            disabled_skills: Arc::new(RwLock::new(HashSet::new())),
            persistent_prompt: None,
            tool_prompt: None,
            subsession_prompt: None,
            schedule_prompt: None,
            channel_prompt: None,
            active_siblings_provider: None,
        }
    }

    pub fn with_persistent_prompt(mut self, prompt: Option<&'static str>) -> Self {
        self.persistent_prompt = prompt;
        self
    }

    pub fn has_persistent_prompt(&self) -> bool {
        self.persistent_prompt.is_some()
    }

    pub fn with_tool_prompt(mut self, tool_prompt: impl Into<String>) -> Self {
        self.tool_prompt = Some(tool_prompt.into());
        self
    }

    pub fn with_external_skill_dirs(mut self, dirs: Arc<RwLock<Vec<PathBuf>>>) -> Self {
        self.external_skill_dirs = dirs;
        self
    }

    pub fn with_disabled_skills(mut self, disabled: Arc<RwLock<HashSet<String>>>) -> Self {
        self.disabled_skills = disabled;
        self
    }

    pub fn with_subsession_prompt(mut self, prompt: impl Into<String>) -> Self {
        self.subsession_prompt = Some(prompt.into());
        self
    }

    pub fn with_schedule_prompt(mut self, prompt: impl Into<String>) -> Self {
        self.schedule_prompt = Some(prompt.into());
        self
    }

    pub fn with_channel_prompt(mut self, prompt: impl Into<String>) -> Self {
        self.channel_prompt = Some(prompt.into());
        self
    }

    pub fn with_active_siblings_provider(mut self, provider: ActiveSiblingsProviderFn) -> Self {
        self.active_siblings_provider = Some(ActiveSiblingsProvider(provider));
        self
    }

    pub fn profile_root(&self) -> &Path {
        &self.profile.root
    }

    pub fn cwd(&self) -> &Path {
        &self.cwd
    }

    pub fn build_initial(&self) -> Result<SystemPromptBlock, PromptBuildError> {
        self.build_current()
    }

    pub fn rebuild(&self) -> Result<SystemPromptBlock, PromptBuildError> {
        self.build_current()
    }

    pub fn scan_dynamic(&self) -> Result<DynamicEnvironmentSnapshot, PromptBuildError> {
        let mut active_siblings = self
            .active_siblings_provider
            .as_ref()
            .map(|provider| (provider.0)(&self.cwd))
            .unwrap_or_default();
        active_siblings.sort();
        active_siblings.dedup();
        Ok(DynamicEnvironmentSnapshot {
            agent_prompt: self.read_agent_prompt()?,
            rules: self.read_agents_rules()?,
            skills: self.read_skills()?,
            environment: EnvironmentSnapshot::capture(&self.cwd),
            active_siblings,
        })
    }

    pub fn scan_skills(&self) -> Result<Vec<SkillSnapshot>, PromptBuildError> {
        self.read_skills()
    }

    fn build_current(&self) -> Result<SystemPromptBlock, PromptBuildError> {
        let dynamic = self.scan_dynamic()?;
        let snapshot = PromptSnapshot {
            persistent: self.persistent_prompt.is_some(),
            agent_prompt: dynamic.agent_prompt,
            rules: dynamic.rules,
            skills: dynamic.skills,
            environment: dynamic.environment,
        };
        let mut content = render_prompt(
            &snapshot,
            self.tool_prompt.as_deref(),
            self.subsession_prompt.as_deref(),
            self.schedule_prompt.as_deref(),
            self.channel_prompt.as_deref(),
        );
        if let Some(prompt) = self.persistent_prompt {
            content.push_str("\n\n");
            content.push_str(prompt.trim());
        }
        Ok(SystemPromptBlock {
            content: content.into(),
            snapshot: Some(snapshot),
        })
    }

    fn read_agent_prompt(&self) -> Result<String, PromptBuildError> {
        read_required_nonempty(&self.profile.system_prompt)
    }

    fn read_agents_rules(&self) -> Result<Vec<RuleSnapshot>, PromptBuildError> {
        let mut rules = Vec::new();
        if let Some(content) = read_optional_nonempty(&self.profile.agents_rules)? {
            rules.push(RuleSnapshot {
                path: resolve_or_original(&self.profile.agents_rules),
                pwd: resolve_or_original(&self.profile.root),
                content,
            });
        }
        let cwd_rules = self.cwd.join("AGENTS.md");
        if let Some(content) = read_optional_nonempty(&cwd_rules)? {
            let path = resolve_or_original(&cwd_rules);
            if !rules.iter().any(|existing| existing.path == path) {
                rules.push(RuleSnapshot {
                    path,
                    pwd: resolve_or_original(&self.cwd),
                    content,
                });
            }
        }
        let project_rules = self.cwd.join(dwo_paths::AGENTS_RULES_FILE);
        if let Some(content) = read_optional_nonempty(&project_rules)? {
            let path = resolve_or_original(&project_rules);
            if !rules.iter().any(|existing| existing.path == path) {
                rules.push(RuleSnapshot {
                    path,
                    pwd: resolve_or_original(&self.cwd),
                    content,
                });
            }
        }
        Ok(rules)
    }

    fn read_skills(&self) -> Result<Vec<SkillSnapshot>, PromptBuildError> {
        let disabled: HashSet<String> = self
            .disabled_skills
            .read()
            .expect("disabled skills lock poisoned")
            .iter()
            .map(|id| normalize_skill_id(id))
            .collect();
        let is_enabled = |skill: &SkillSnapshot| !disabled.contains(&normalize_skill_id(&skill.id));

        let mut skills = Vec::new();
        for skill in skills::scan_source(&self.profile.skills, true)
            .map_err(|error| PromptBuildError::Skills(error.to_string()))?
        {
            if is_enabled(&skill) {
                skills.push(skill);
            }
        }
        let external = self
            .external_skill_dirs
            .read()
            .expect("external skill dirs lock poisoned")
            .clone();
        for dir in external {
            for skill in skills::scan_source(&dir, false)
                .map_err(|error| PromptBuildError::Skills(error.to_string()))?
            {
                if !is_enabled(&skill) {
                    continue;
                }
                skills.retain(|existing| existing.name != skill.name);
                skills.push(skill);
            }
        }
        let project_skills = self.cwd.join(dwo_paths::SKILLS_DIR);
        let project_skills_canon = resolve_or_original(&project_skills);
        let profile_skills_canon = resolve_or_original(&self.profile.skills);
        if project_skills_canon != profile_skills_canon {
            for project in skills::scan_source(&project_skills, false)
                .map_err(|error| PromptBuildError::Skills(error.to_string()))?
            {
                if !is_enabled(&project) {
                    continue;
                }
                skills.retain(|existing| existing.name != project.name);
                skills.push(project);
            }
        }
        skills.sort_by(|left, right| left.name.cmp(&right.name).then(left.path.cmp(&right.path)));
        Ok(skills)
    }
}

fn render_prompt(
    snapshot: &PromptSnapshot,
    tool_prompt: Option<&str>,
    subsession_prompt: Option<&str>,
    schedule_prompt: Option<&str>,
    channel_prompt: Option<&str>,
) -> String {
    let mut blocks = vec![xml_block("agent_prompt", &snapshot.agent_prompt)];
    if !snapshot.rules.is_empty() {
        let rules = snapshot
            .rules
            .iter()
            .map(|rule| {
                format!(
                    "source: {}\npwd: {}\n{}",
                    rule.path.display(),
                    rule.pwd.display(),
                    rule.content
                )
            })
            .collect::<Vec<_>>()
            .join("\n\n");
        blocks.push(xml_block("rules", &rules));
    }
    if let Some(tool_prompt) = tool_prompt.filter(|prompt| !prompt.trim().is_empty()) {
        blocks.push(xml_block("tools", tool_prompt));
    }
    if let Some(prompt) = subsession_prompt.filter(|prompt| !prompt.trim().is_empty()) {
        blocks.push(xml_block("subsession", prompt));
    }
    if let Some(prompt) = schedule_prompt.filter(|prompt| !prompt.trim().is_empty()) {
        blocks.push(xml_block("schedule", prompt));
    }
    if let Some(prompt) = channel_prompt.filter(|prompt| !prompt.trim().is_empty()) {
        blocks.push(xml_block("channels", prompt));
    }
    let skills = skills::render_catalog(&snapshot.skills);
    if !skills.is_empty() {
        blocks.push(skills);
    }
    blocks.push(snapshot.environment.render());
    format!("<agent_context>\n{}\n</agent_context>", blocks.join("\n\n"))
}

fn read_required_nonempty(path: &Path) -> Result<String, PromptBuildError> {
    if !path.is_file() {
        return Err(PromptBuildError::Missing(path.to_path_buf()));
    }
    let content = read_utf8(path)?;
    let content = content.trim();
    if content.is_empty() {
        return Err(PromptBuildError::Empty(path.to_path_buf()));
    }
    Ok(content.to_string())
}

fn read_optional_nonempty(path: &Path) -> Result<Option<String>, PromptBuildError> {
    if !path.is_file() {
        return Ok(None);
    }
    let content = read_utf8(path)?;
    let content = content.trim();
    Ok((!content.is_empty()).then(|| content.to_string()))
}

fn read_utf8(path: &Path) -> Result<String, PromptBuildError> {
    let bytes = std::fs::read(path).map_err(|source| PromptBuildError::Read {
        path: path.to_path_buf(),
        source,
    })?;
    String::from_utf8(bytes).map_err(|source| PromptBuildError::Utf8 {
        path: path.to_path_buf(),
        source,
    })
}

fn resolve_or_original(path: &Path) -> PathBuf {
    std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

#[derive(Debug, thiserror::Error)]
pub enum PromptBuildError {
    #[error("missing agent prompt: {0}")]
    Missing(PathBuf),
    #[error("agent prompt is empty: {0}")]
    Empty(PathBuf),
    #[error("read prompt resource {path}")]
    Read {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error("prompt resource is not UTF-8: {path}")]
    Utf8 {
        path: PathBuf,
        #[source]
        source: std::string::FromUtf8Error,
    },
    #[error("scan skills: {0}")]
    Skills(String),
}
