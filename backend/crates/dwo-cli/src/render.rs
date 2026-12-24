use anyhow::{Context, Result};
use serde_json::Value;

use dwo_protocol::schedule::{ScheduleEntryStatus, ScheduleRunStatus, ScheduleStatus};

use super::output;

pub fn write_value(value: &Value) -> Result<()> {
    output::write(format_args!("{}", render_value(value)))?;
    Ok(())
}

pub fn render_value(value: &Value) -> String {
    serde_saphyr::to_string(value).unwrap_or_else(|_| "value: <unrenderable>\n".to_string())
}

pub fn write_daemon_status(value: &Value) -> Result<()> {
    let version = value.get("version").and_then(Value::as_str).unwrap_or("-");
    let build = value.get("build").and_then(Value::as_str).unwrap_or("-");
    let protocol = match value.get("protocol") {
        Some(Value::String(text)) => text.clone(),
        Some(other) => other.to_string(),
        None => "-".to_string(),
    };
    let sessions = value.get("sessions").and_then(Value::as_u64).unwrap_or(0);
    let channels = value.get("channels").and_then(Value::as_u64).unwrap_or(0);
    let jobs = value
        .get("scheduleEntries")
        .and_then(Value::as_u64)
        .unwrap_or(0);
    let profile = value
        .get("profileRoot")
        .and_then(Value::as_str)
        .unwrap_or("-");
    output::line(format_args!(
        "running  version={version} build={build} protocol={protocol}"
    ))?;
    output::line(format_args!(
        "sessions={sessions} channels={channels} schedule={jobs}"
    ))?;
    output::line(format_args!("profile={profile}"))?;
    Ok(())
}

pub fn write_websocket_status(value: &Value) -> Result<()> {
    let enabled = value
        .get("enabled")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let running = value
        .get("running")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let port = value.get("port").and_then(Value::as_u64).unwrap_or(0);
    let mode = value.get("mode").and_then(Value::as_str).unwrap_or("-");
    output::line(format_args!("enabled: {enabled}"))?;
    output::line(format_args!("running: {running}"))?;
    output::line(format_args!("port: {port}"))?;
    output::line(format_args!("mode: {mode}"))?;
    Ok(())
}

/// `session.list` 的返回：分页对象 `{ sessions, nextCursor }`；老 daemon 直接返回
/// 数组，两种都认。条目是 `SessionListItem`（**不是** snapshot，没有 `record`），
/// 所以一律走 `Value` 手取字段 —— dwo-cli 没依赖 `serde` 的 derive，别为这个添依赖。
fn text_of(value: &Value, keys: &[&str]) -> Option<String> {
    keys.iter()
        .find_map(|key| value.get(*key).and_then(Value::as_str).map(str::to_string))
}

fn session_items(value: &Value) -> Result<(Vec<Value>, Option<usize>)> {
    if value.is_array() {
        return Ok((value.as_array().cloned().unwrap_or_default(), None));
    }
    let items = value
        .get("sessions")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    let next_cursor = value
        .get("nextCursor")
        .and_then(Value::as_u64)
        .map(|cursor| cursor as usize);
    Ok((items, next_cursor))
}

fn session_id(item: &Value) -> String {
    text_of(item, &["sessionId", "session_id", "id"]).unwrap_or_else(|| "-".to_string())
}

fn session_title(item: &Value) -> String {
    text_of(item, &["title"]).unwrap_or_else(|| "(untitled)".to_string())
}

fn session_status(item: &Value) -> String {
    text_of(item, &["status"]).unwrap_or_else(|| "-".to_string())
}

fn session_parent(item: &Value) -> Option<String> {
    text_of(item, &["parentSessionId", "parent_session_id"])
}

/// 属性列：`fork from xxx` / `xxx 的 sub` / `root`。
fn session_attr(item: &Value) -> String {
    if let Some(source) = text_of(item, &["forkedFrom", "forked_from"]) {
        return format!("fork from {source}");
    }
    match session_parent(item) {
        Some(parent) => format!("{parent} 的 sub"),
        None => "root".to_string(),
    }
}

pub fn write_session_list(value: &Value, page: usize, num: usize, sub: bool) -> Result<()> {
    let (sessions, next_cursor) = session_items(value)?;
    if sessions.is_empty() {
        output::line(format_args!("No sessions"))?;
        return Ok(());
    }

    // `--sub`：root 在前，它的子会话紧跟在后面（缩进一眼看出层级）。
    let mut ordered: Vec<&Value> = Vec::new();
    if sub {
        for root in sessions
            .iter()
            .filter(|item| session_parent(item).is_none())
        {
            ordered.push(root);
            let root_id = session_id(root);
            ordered.extend(
                sessions
                    .iter()
                    .filter(|item| session_parent(item).as_deref() == Some(root_id.as_str())),
            );
        }
        // 父会话不在这一页的（分页边界）也要列出来，不然会凭空消失。
        for item in &sessions {
            if !ordered
                .iter()
                .any(|kept| session_id(kept) == session_id(item))
            {
                ordered.push(item);
            }
        }
    } else {
        ordered.extend(sessions.iter());
    }

    let running = ordered
        .iter()
        .filter(|item| {
            let status = session_status(item);
            status != "idle" && status != "-"
        })
        .count();
    output::line(format_args!(
        "Sessions: {}  running={}  idle={}",
        ordered.len(),
        running,
        ordered.len() - running
    ))?;
    output::line(format_args!(""))?;
    output::line(format_args!("TITLE  ID  ATTR  UPDATED  STATUS"))?;
    for item in ordered {
        let indent = if sub && session_parent(item).is_some() {
            "  "
        } else {
            ""
        };
        let updated = item
            .get("updatedAt")
            .or_else(|| item.get("updated_at"))
            .and_then(Value::as_u64)
            .unwrap_or(0);
        output::line(format_args!(
            "{}{}  {}  {}  {}  {}",
            indent,
            session_title(item),
            session_id(item),
            session_attr(item),
            timestamp(updated),
            session_status(item)
        ))?;
    }
    if next_cursor.is_some() {
        output::line(format_args!(""))?;
        output::line(format_args!(
            "Page {page} · {num} 条/页 · 下一页: dwo session list --num {num} --page {}",
            page + 1
        ))?;
    }
    Ok(())
}

pub fn write_session_status(value: &Value) -> Result<()> {
    let record = value
        .get("record")
        .context("session status missing record")?;
    let info = record
        .get("info")
        .context("session status missing record.info")?;
    let llm = record
        .get("llm")
        .context("session status missing record.llm")?;
    let id = info.get("id").and_then(Value::as_str).unwrap_or("-");
    let phase = value.get("phase").and_then(Value::as_str).unwrap_or("idle");
    let title = info.get("title").and_then(Value::as_str).unwrap_or("");
    let cwd = info.get("cwd").and_then(Value::as_str).unwrap_or("");
    let mode = info.get("mode").and_then(Value::as_str).unwrap_or("-");
    let model = llm.get("model").and_then(Value::as_str).unwrap_or("");
    let updated_at_ms = info
        .get("updated_at_ms")
        .and_then(Value::as_u64)
        .unwrap_or(0);
    output::line(format_args!("id: {id}"))?;
    output::line(format_args!("status: {phase}"))?;
    output::line(format_args!("title: {}", yaml_scalar(title)))?;
    if let Some(parent) = info.get("parent_session_id").and_then(Value::as_str) {
        output::line(format_args!("parentSessionId: {parent}"))?;
    }
    output::line(format_args!("cwd: {cwd}"))?;
    output::line(format_args!("policy: {mode}"))?;
    output::line(format_args!("model: {model}"))?;
    if let Some(reasoning) = llm.get("reasoning").and_then(Value::as_str) {
        output::line(format_args!("reasoning: {reasoning}"))?;
    }
    output::line(format_args!("updatedAt: {}", timestamp(updated_at_ms)))?;
    let used = value
        .pointer("/usage/used")
        .and_then(Value::as_u64)
        .unwrap_or(0);
    let size = value
        .pointer("/usage/size")
        .and_then(Value::as_u64)
        .unwrap_or(0);
    output::line(format_args!("usage: {used}/{size}"))?;
    if let Some(last) = value.pointer("/usage/last_request")
        && last.is_object()
    {
        let input_tokens = last
            .get("input_tokens")
            .and_then(Value::as_u64)
            .unwrap_or(0);
        let cached_tokens = last
            .get("cached_tokens")
            .and_then(Value::as_u64)
            .unwrap_or(0);
        let output_tokens = last
            .get("output_tokens")
            .and_then(Value::as_u64)
            .unwrap_or(0);
        let duration_ms = last.get("duration_ms").and_then(Value::as_u64).unwrap_or(0);
        let mut metrics = Vec::new();
        if input_tokens > 0 {
            let pct = ((cached_tokens as f64 / input_tokens as f64) * 100.0)
                .clamp(0.0, 100.0)
                .round() as u64;
            metrics.push(format!("cacheHit={pct}%"));
        }
        if output_tokens > 0 && duration_ms > 0 {
            let speed = (output_tokens as f64) * 1000.0 / (duration_ms as f64);
            metrics.push(format!("speed={speed:.1} tok/s"));
        }
        if !metrics.is_empty() {
            output::line(format_args!("metrics: {}", metrics.join(" ")))?;
        }
    }
    if let Some(turn) = value.get("active_turn_id").and_then(Value::as_str) {
        output::line(format_args!("activeTurnId: {turn}"))?;
    }
    if let Some(answer) = value.get("last_answer").and_then(Value::as_str) {
        output::line(format_args!("lastAnswer: {}", yaml_scalar(answer)))?;
    }
    Ok(())
}

pub fn write_schedule_list(statuses: &[ScheduleEntryStatus]) -> Result<()> {
    if statuses.is_empty() {
        output::line(format_args!("No schedules configured"))?;
        return Ok(());
    }
    let enabled = statuses
        .iter()
        .filter(|status| status.scheduler_enabled && status.entry.status == ScheduleStatus::Active)
        .count();
    let running = statuses
        .iter()
        .map(|status| status.active_runs.len())
        .sum::<usize>();
    output::line(format_args!(
        "Schedules: {}  active={}  inactive={}  running={}",
        statuses.len(),
        enabled,
        statuses.len() - enabled,
        running
    ))?;
    output::line(format_args!(""))?;
    output::line(format_args!("STATUS   NAME  NEXT RUN  ACTIVE RUNS"))?;
    for status in statuses {
        output::line(format_args!(
            "{:<7}  {}  {}  {}",
            format!("{:?}", status.entry.status).to_lowercase(),
            status.entry.name,
            status.next_run_at.as_deref().unwrap_or("-"),
            status.active_runs.len()
        ))?;
    }
    Ok(())
}

/// `list --all`：跨 scope 的一张表（多一列 SCOPE）。
pub fn write_schedule_list_all(entries: &[(String, ScheduleEntryStatus)]) -> Result<()> {
    if entries.is_empty() {
        return write_schedule_list(&[]);
    }
    let enabled = entries
        .iter()
        .filter(|(_, status)| {
            status.scheduler_enabled && status.entry.status == ScheduleStatus::Active
        })
        .count();
    let running = entries
        .iter()
        .map(|(_, status)| status.active_runs.len())
        .sum::<usize>();
    output::line(format_args!(
        "Schedules: {}  active={}  inactive={}  running={}",
        entries.len(),
        enabled,
        entries.len() - enabled,
        running
    ))?;
    output::line(format_args!(""))?;
    let scope_width = entries
        .iter()
        .map(|(scope, _)| scope.chars().count())
        .max()
        .unwrap_or(5)
        .max(5);
    output::line(format_args!(
        "{:<scope_width$}  STATUS   NAME  NEXT RUN  ACTIVE RUNS",
        "SCOPE"
    ))?;
    for (scope, status) in entries {
        output::line(format_args!(
            "{:<scope_width$}  {:<7}  {}  {}  {}",
            scope,
            format!("{:?}", status.entry.status).to_lowercase(),
            status.entry.name,
            status.next_run_at.as_deref().unwrap_or("-"),
            status.active_runs.len()
        ))?;
    }
    Ok(())
}

pub fn write_schedule_status(status: &ScheduleEntryStatus) -> Result<()> {
    output::line(format_args!(
        "projectId: {}",
        status.project_id.as_deref().unwrap_or("global")
    ))?;
    output::line(format_args!("name: {}", status.entry.name))?;
    output::line(format_args!("status: {:?}", status.entry.status))?;
    output::line(format_args!(
        "when: {}",
        serde_json::to_string(&status.entry.when)?
    ))?;
    output::line(format_args!(
        "target: {}",
        serde_json::to_string(&status.entry.target)?
    ))?;
    output::line(format_args!("model: {}", status.effective_model))?;
    output::line(format_args!(
        "modelSource: {}",
        if status.entry.model.is_some() {
            "entry"
        } else if status.bound_session_id.is_some() {
            "session"
        } else {
            "profile_default"
        }
    ))?;
    output::line(format_args!(
        "nextRunAt: {}",
        status.next_run_at.as_deref().unwrap_or("-")
    ))?;
    output::line(format_args!("creator: {:?}", status.entry.creator))?;
    output::line(format_args!("endedReason: {:?}", status.entry.ended_reason))?;
    output::line(format_args!(
        "sectionId: {}",
        status.entry.section_id.as_deref().unwrap_or("-")
    ))?;
    if let Some(session) = &status.bound_session_id {
        output::line(format_args!("sessionId: {session}"))?;
    }
    output::line(format_args!("activeRuns: {}", status.active_runs.len()))?;
    output::line(format_args!("recentRuns: {}", status.recent_runs.len()))?;
    for run in status.active_runs.iter().chain(status.recent_runs.iter()) {
        output::line(format_args!("  - runId: {}", run.run_id))?;
        output::line(format_args!("    status: {}", run_status_name(run.status)))?;
        output::line(format_args!(
            "    dueAt: {}  firedAt: {}  late: {}",
            run.due_at.as_deref().unwrap_or("-"),
            run.fired_at.as_deref().unwrap_or("-"),
            run.late
        ))?;
        if let Some(session) = &run.session_id {
            output::line(format_args!("    sessionId: {session}"))?;
        }
        if let Some(turn) = &run.turn_id {
            output::line(format_args!("    turnId: {turn}"))?;
        }
        if !run.response.is_empty() {
            output::line(format_args!("    answer: {}", yaml_scalar(&run.response)))?;
        }
        if let Some(error) = &run.error {
            output::line(format_args!("    error: {}", yaml_scalar(error)))?;
        }
    }
    Ok(())
}

fn run_status_name(status: ScheduleRunStatus) -> &'static str {
    match status {
        ScheduleRunStatus::Queued => "queued",
        ScheduleRunStatus::Running => "running",
        ScheduleRunStatus::Completed => "completed",
        ScheduleRunStatus::Failed => "failed",
        ScheduleRunStatus::Cancelled => "cancelled",
        ScheduleRunStatus::Skipped => "skipped",
        ScheduleRunStatus::Missed => "missed",
    }
}

pub(crate) fn timestamp(milliseconds: u64) -> String {
    chrono::DateTime::from_timestamp_millis(milliseconds as i64)
        .map(|value| value.to_rfc3339())
        .unwrap_or_else(|| milliseconds.to_string())
}

fn yaml_scalar(value: &str) -> String {
    let rendered = serde_saphyr::to_string(&value).unwrap_or_else(|_| "''\n".to_string());
    rendered
        .strip_prefix("---\n")
        .unwrap_or(&rendered)
        .trim_end()
        .to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn yaml_scalar_quotes_ambiguous_values() {
        let rendered = yaml_scalar("true");
        assert!(
            rendered == "\"true\"" || rendered == "'true'",
            "got {rendered}"
        );
        assert_eq!(serde_saphyr::from_str::<String>(&rendered).unwrap(), "true");
        assert_eq!(yaml_scalar("plain title"), "plain title");
    }

    #[test]
    fn session_list_payload_accepts_page_legacy_array_and_cursor() {
        // 老 daemon：裸数组。
        let (items, next_cursor) = session_items(&serde_json::json!([])).unwrap();
        assert!(items.is_empty());
        assert_eq!(next_cursor, None);

        // 新 daemon：分页对象。
        let (items, next_cursor) = session_items(&serde_json::json!({"sessions": []})).unwrap();
        assert!(items.is_empty());
        assert_eq!(next_cursor, None);

        // 还有下一页。
        let (items, next_cursor) =
            session_items(&serde_json::json!({"sessions": [], "nextCursor": 40})).unwrap();
        assert!(items.is_empty());
        assert_eq!(next_cursor, Some(40));

        // 条目是 SessionListItem（没有 record）：属性列按 parent / fork 区分。
        let plain = serde_json::json!({"sessionId": "session-1", "title": "t"});
        assert_eq!(session_attr(&plain), "root");
        let child = serde_json::json!({"sessionId": "session-2", "parentSessionId": "session-1"});
        assert_eq!(session_attr(&child), "session-1 的 sub");
        let forked = serde_json::json!({"sessionId": "session-3", "forkedFrom": "session-1"});
        assert_eq!(session_attr(&forked), "fork from session-1");
    }
}
