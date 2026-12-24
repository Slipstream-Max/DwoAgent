mod change;
mod render;

use serde::{Deserialize, Serialize};

pub use change::EnvChange;

use crate::prompt::{EnvironmentSnapshot, RuleSnapshot, SkillSnapshot};

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub struct ActiveSibling {
    pub session_id: String,
    pub title: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct DynamicEnvironmentSnapshot {
    pub agent_prompt: String,
    pub rules: Vec<RuleSnapshot>,
    pub skills: Vec<SkillSnapshot>,
    pub environment: EnvironmentSnapshot,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub active_siblings: Vec<ActiveSibling>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct EnvWatcherState {
    pub baseline: Option<DynamicEnvironmentSnapshot>,
}

impl EnvWatcherState {
    pub fn new(baseline: DynamicEnvironmentSnapshot) -> Self {
        Self {
            baseline: Some(baseline),
        }
    }

    pub fn update(&mut self, current: DynamicEnvironmentSnapshot) -> Vec<EnvChange> {
        let Some(previous) = self.baseline.replace(current.clone()) else {
            return Vec::new();
        };
        let mut changes = Vec::new();
        if previous.agent_prompt != current.agent_prompt {
            changes.push(EnvChange::AgentPrompt {
                content: current.agent_prompt.clone(),
            });
        }
        if previous.rules != current.rules {
            changes.push(EnvChange::Rules {
                rules: current.rules.clone(),
            });
        }
        if previous.skills != current.skills {
            changes.push(EnvChange::Skills {
                skills: current.skills.clone(),
            });
        }
        if previous.environment != current.environment {
            changes.push(EnvChange::Environment {
                environment: current.environment,
            });
        }
        if previous.active_siblings != current.active_siblings {
            changes.push(EnvChange::ActiveSiblings {
                siblings: current.active_siblings,
            });
        }
        changes
    }
}
