use crate::prompt::{SkillSnapshot, xml_escape};

use super::EnvChange;

pub(super) fn render(change: &EnvChange) -> String {
    let body = match change {
        EnvChange::AgentPrompt { content } => format!(
            "The agent system prompt changed. Use this replacement content from now on:\n\n{}",
            xml_escape(content)
        ),
        EnvChange::Rules { rules } => {
            let current = if rules.is_empty() {
                "(no AGENTS.md rules are currently present)".to_string()
            } else {
                rules
                    .iter()
                    .map(|rule| {
                        format!(
                            "source: {}\npwd: {}\n{}",
                            xml_escape(&rule.path.display().to_string()),
                            xml_escape(&rule.pwd.display().to_string()),
                            xml_escape(&rule.content)
                        )
                    })
                    .collect::<Vec<_>>()
                    .join("\n\n")
            };
            format!(
                "The AGENTS.md rules changed. Replace the previous rules from the configured sources with:\n\n{current}"
            )
        }
        EnvChange::Skills { skills } => format!(
            "The available skills changed. The current catalog is:\n{}",
            render_skills(skills)
        ),
        EnvChange::Environment { environment } => format!(
            "The runtime environment changed:\ncwd: {}\nshell: {}\nplatform: {}\ncurrent_date: {}\ntimezone: {}",
            xml_escape(&environment.cwd),
            xml_escape(&environment.shell),
            xml_escape(&environment.platform),
            xml_escape(&environment.current_date),
            xml_escape(&environment.timezone)
        ),
        EnvChange::ActiveSiblings { siblings } => {
            if siblings.is_empty() {
                "Concurrent active sessions in this workspace finished; none are currently running."
                    .to_string()
            } else {
                let list = siblings
                    .iter()
                    .map(|sibling| {
                        format!(
                            "- {}: {}",
                            xml_escape(&sibling.session_id),
                            xml_escape(&sibling.title)
                        )
                    })
                    .collect::<Vec<_>>()
                    .join("\n");
                format!("Concurrent active session(s) in this workspace:\n{list}")
            }
        }
    };
    format!("<env_watcher>\n{body}\n</env_watcher>")
}

fn render_skills(skills: &[SkillSnapshot]) -> String {
    if skills.is_empty() {
        return "(none)".to_string();
    }
    skills
        .iter()
        .map(|skill| {
            format!(
                "- {}: {} ({})",
                xml_escape(&skill.name),
                xml_escape(&skill.description),
                xml_escape(&skill.path.display().to_string())
            )
        })
        .collect::<Vec<_>>()
        .join("\n")
}
