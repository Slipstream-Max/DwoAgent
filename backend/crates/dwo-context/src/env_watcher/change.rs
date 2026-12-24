use serde::{Deserialize, Serialize};

use super::ActiveSibling;
use crate::prompt::{EnvironmentSnapshot, RuleSnapshot, SkillSnapshot};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum EnvChange {
    AgentPrompt { content: String },
    Rules { rules: Vec<RuleSnapshot> },
    Skills { skills: Vec<SkillSnapshot> },
    Environment { environment: EnvironmentSnapshot },
    ActiveSiblings { siblings: Vec<ActiveSibling> },
}

impl EnvChange {
    pub fn render(&self) -> String {
        super::render::render(self)
    }
}
