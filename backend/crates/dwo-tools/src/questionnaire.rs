//! Legacy wire type for reading and answering questionnaires saved by older hosts.
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct QuestionnaireQuestion {
    pub question: String,
    #[serde(default)]
    pub options: Vec<String>,
    /// 多选：用户可勾选多个选项（默认单选）。
    #[serde(default)]
    pub multiple: bool,
}
