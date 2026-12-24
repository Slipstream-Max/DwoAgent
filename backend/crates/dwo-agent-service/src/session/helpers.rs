use std::collections::HashSet;
use std::sync::Arc;

use dwo_context::{ContentBlock, ContextManager, ContextMessage, MessageContent};
use dwo_model_client::{ModelClient, ModelSelection};
use dwo_tools::{QuestionnaireQuestion, TodoResponse, ToolManager};
use tokio::sync::mpsc;
use tokio_util::sync::CancellationToken;

use crate::error::SessionServiceError;
use crate::events::{ClientTranscriptEvent, SessionEventPayload};
use crate::session_record::SessionRecord;

use super::ActorEvent;

pub(super) fn spawn_title_generation(
    model: Arc<dyn ModelClient>,
    selection: ModelSelection,
    actor: mpsc::UnboundedSender<ActorEvent>,
    source: String,
    original_title: String,
) -> CancellationToken {
    let cancellation = CancellationToken::new();
    let task_cancellation = cancellation.clone();
    tokio::spawn(async move {
        let source = title_source_excerpt(&source);
        let messages = dwo_context::ContextMessages::from(vec![
            ContextMessage::system(
                "Generate a concise conversation title. Return only the title, without quotes or explanation. Use the same language as the user. Keep it under 12 Chinese characters or 6 English words.",
            ),
            ContextMessage::user(format!("User message:\n{source}\n\nTitle:")),
        ]);
        let result = dwo_model_client::request_with_retry(&task_cancellation, || {
            model.request(
                selection.clone(),
                &messages,
                None,
                None,
                task_cancellation.clone(),
            )
        })
        .await;
        let _ = actor.send(ActorEvent::TitleGenerated {
            original_title,
            model: selection.model,
            result,
        });
    });
    cancellation
}

pub(crate) fn normalize_context_for_model(
    model: &dyn ModelClient,
    tools: &ToolManager,
    record: &mut SessionRecord,
    previous_model: &str,
) -> Result<bool, SessionServiceError> {
    let provider = model
        .context_owner_id(&record.llm.model)
        .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))?;
    let previous_provider = match record.context.provider.clone() {
        Some(provider) => provider,
        None => model
            .context_owner_id(previous_model)
            .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))?,
    };
    let allow_image_input = model
        .supports_image_input(&record.llm.model)
        .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))?;
    let previous_usage = record.context.usage.clone();
    let mut context = ContextManager::new(std::mem::take(&mut record.context));
    let changed = context
        .normalize_for_selection(&provider, Some(&previous_provider), allow_image_input)
        .map_err(anyhow::Error::from)?;
    context.refresh_usage(tools.schemas());
    record.context = context.into_context();
    Ok(changed || previous_usage != record.context.usage)
}

pub(super) fn terminal_tool_status(status: &str) -> bool {
    matches!(status, "completed" | "failed" | "cancelled" | "canceled")
}

pub(super) fn todo_response(
    updated: bool,
    cleared: bool,
    entries: Vec<dwo_tools::TodoEntry>,
) -> TodoResponse {
    TodoResponse {
        updated,
        cleared,
        entries,
    }
}

pub(super) fn questionnaire_free_text(
    questions: &[QuestionnaireQuestion],
    text: &str,
) -> Result<String, String> {
    if text.trim().is_empty() {
        return Err("questionnaire answer must not be empty".to_string());
    }
    let mut parts =
        vec!["用户回复了问卷。请结合以下问题和选项理解用户原话，不要求逐题作答。".to_string()];
    for (index, question) in questions.iter().enumerate() {
        let multiple = if question.multiple {
            "（可多选）"
        } else {
            ""
        };
        let mut lines = vec![format!(
            "问题{}：{}{multiple}",
            index + 1,
            question.question
        )];
        for (index, option) in question.options.iter().enumerate() {
            lines.push(format!("{}. {option}", char::from(b'A' + index as u8)));
        }
        parts.push(lines.join("\n"));
    }
    parts.push(format!("用户回答（原文）：\n{text}"));
    Ok(parts.join("\n\n"))
}

pub(super) fn questionnaire_reply_text(
    questions: &[QuestionnaireQuestion],
    answers: &[String],
) -> Result<String, String> {
    if answers.len() != questions.len() {
        let expected = questions.len();
        let actual = answers.len();
        return Err(format!(
            "questionnaire expects {expected} {}, got {actual}",
            if expected == 1 { "answer" } else { "answers" }
        ));
    }
    let parts = questions
        .iter()
        .zip(answers)
        .enumerate()
        .map(|(index, (question, answer))| {
            let answer = answer.trim();
            let answer = if answer.is_empty() {
                "（未作答）"
            } else {
                answer
            };
            format!("问题{}：{}\n回答：{}", index + 1, question.question, answer)
        })
        .collect::<Vec<_>>();
    Ok(parts.join("\n\n"))
}

pub(super) fn title_source(content: &MessageContent) -> Option<String> {
    content.as_blocks().iter().find_map(|block| {
        let ContentBlock::Text { text, .. } = block else {
            return None;
        };
        let normalized = text.split_whitespace().collect::<Vec<_>>().join(" ");
        (!normalized.is_empty()).then_some(normalized)
    })
}

fn title_source_excerpt(source: &str) -> String {
    const TITLE_SOURCE_CHARS: usize = 2_000;
    source.chars().take(TITLE_SOURCE_CHARS).collect()
}

pub(super) fn content_preview(content: &MessageContent) -> String {
    let mut preview = content
        .as_blocks()
        .iter()
        .filter_map(|block| match block {
            ContentBlock::Text { text, .. } => Some(text.as_str()),
            _ => None,
        })
        .collect::<Vec<_>>()
        .join(" ");
    preview = preview.split_whitespace().collect::<Vec<_>>().join(" ");
    if preview.is_empty() && content.contains_images() {
        preview.push_str("[image]");
    }
    text_preview(&preview)
}

pub(super) fn nonempty_preview(preview: &str) -> Option<String> {
    (!preview.is_empty()).then(|| preview.to_string())
}

pub(super) fn text_preview(text: &str) -> String {
    let mut preview = text.chars().take(160).collect::<String>();
    if text.chars().count() > 160 {
        preview.push('…');
    }
    preview
}

pub(super) fn retain_recent_turns(transcript: &mut Vec<ClientTranscriptEvent>, turns: usize) {
    let mut starts = Vec::<(usize, String)>::new();
    let mut seen = HashSet::new();
    for (index, event) in transcript.iter().enumerate() {
        if let SessionEventPayload::UserPromptSubmitted { turn_id, .. }
        | SessionEventPayload::TurnStarted { turn_id } = &event.payload
            && seen.insert(turn_id.to_string())
        {
            starts.push((index, turn_id.to_string()));
        }
    }
    if starts.len() > turns {
        let start = starts[starts.len() - turns].0;
        transcript.drain(..start);
    }
}

pub(super) fn current_time_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis()
        .try_into()
        .unwrap_or(u64::MAX)
}

pub(super) fn clean_generated_session_title(raw: &str) -> Option<String> {
    const GENERATED_TITLE_CHARS: usize = 40;

    let first_line = raw.lines().find(|line| !line.trim().is_empty())?.trim();
    let title = first_line
        .strip_prefix("Title:")
        .or_else(|| first_line.strip_prefix("title:"))
        .or_else(|| first_line.strip_prefix("标题:"))
        .or_else(|| first_line.strip_prefix("标题："))
        .unwrap_or(first_line)
        .trim()
        .trim_matches(|character| matches!(character, '"' | '\'' | '`' | '“' | '”' | '‘' | '’'))
        .trim()
        .trim_end_matches(['.', '。'])
        .trim();
    if title.is_empty() {
        return None;
    }
    Some(title.chars().take(GENERATED_TITLE_CHARS).collect())
}

#[cfg(test)]
mod title_tests {
    use super::*;

    #[test]
    fn title_source_uses_first_non_empty_text_block() {
        let content = MessageContent::blocks(vec![
            ContentBlock::image("image/png", "aGVsbG8="),
            ContentBlock::text("  investigate\n flaky tests  "),
        ]);
        assert_eq!(
            title_source(&content).as_deref(),
            Some("investigate flaky tests")
        );
    }

    #[test]
    fn generated_title_is_unwrapped_and_bounded() {
        assert_eq!(
            clean_generated_session_title("Title: \"Investigate flaky tests.\"\nextra").as_deref(),
            Some("Investigate flaky tests")
        );
        assert_eq!(
            clean_generated_session_title(&"x".repeat(80))
                .unwrap()
                .chars()
                .count(),
            40
        );
    }
}

#[cfg(test)]
mod questionnaire_tests {
    use super::*;

    fn question(text: &str) -> QuestionnaireQuestion {
        QuestionnaireQuestion {
            question: text.to_string(),
            options: Vec::new(),
            multiple: false,
        }
    }

    #[test]
    fn formats_question_answers() {
        let questions = vec![question("Pick one"), question("Anything else?")];
        let text = questionnaire_reply_text(&questions, &["a".to_string(), String::new()]).unwrap();
        assert_eq!(
            text,
            "问题1：Pick one\n回答：a\n\n问题2：Anything else?\n回答：（未作答）"
        );
    }

    #[test]
    fn rejects_answer_count_mismatch() {
        let questions = vec![question("Pick one")];
        assert_eq!(
            questionnaire_reply_text(&questions, &[]).unwrap_err(),
            "questionnaire expects 1 answer, got 0"
        );
    }

    #[test]
    fn free_text_keeps_the_original_answer_and_option_context() {
        let questions = vec![
            QuestionnaireQuestion {
                question: "默认显示方式？".into(),
                options: vec!["收起".into(), "展开".into()],
                multiple: false,
            },
            QuestionnaireQuestion {
                question: "需要支持哪些格式？".into(),
                options: vec!["Markdown".into(), "图片".into(), "SVG".into()],
                multiple: true,
            },
        ];
        for answer in ["1a 2bc", "收起就好，图片和 SVG 都要\n不用逐项确认"] {
            let text = questionnaire_free_text(&questions, answer).unwrap();
            assert!(text.contains("问题1：默认显示方式？\nA. 收起\nB. 展开"));
            assert!(text.contains("问题2：需要支持哪些格式？（可多选）"));
            assert!(text.contains("C. SVG"));
            assert!(text.ends_with(&format!("用户回答（原文）：\n{answer}")));
        }
        assert!(questionnaire_free_text(&questions, " \n").is_err());
    }
}
