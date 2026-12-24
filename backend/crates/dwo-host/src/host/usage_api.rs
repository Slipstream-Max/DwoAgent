use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::Arc;

use anyhow::Result;
use chrono::{Duration, Local, NaiveDate};
use dwo_agent_service::ModelUsageDailyRow;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::Host;

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct UsagePeriodParam {
    days: u32,
    end_date: NaiveDate,
    date: Option<NaiveDate>,
}

const HISTORY_DAYS: i64 = 365;

#[derive(PartialEq, Eq)]
enum UsageView {
    Overview,
    Period,
}

struct UsageWindow {
    range: &'static str,
    start: NaiveDate,
    end: NaiveDate,
    selected_date: Option<String>,
    view: UsageView,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct UsageSummaryResponse {
    range: String,
    from_date: String,
    to_date: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    selected_date: Option<String>,
    totals: UsageTotals,
    daily: Vec<DailyUsagePoint>,
    #[serde(skip_serializing_if = "Option::is_none")]
    daily_models: Option<Vec<DailyModelUsage>>,
    models: Vec<ModelUsageItem>,
    sessions: Vec<SessionUsageItem>,
}

#[derive(Debug, Clone, Default, Serialize)]
#[serde(rename_all = "camelCase")]
struct UsageTotals {
    input_tokens: u64,
    cached_tokens: u64,
    output_tokens: u64,
    total_tokens: u64,
    request_count: u64,
    active_days: usize,
    streak_days: usize,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct DailyUsagePoint {
    date: String,
    input_tokens: u64,
    cached_tokens: u64,
    output_tokens: u64,
    total_tokens: u64,
    request_count: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct DailyModelUsage {
    date: String,
    model: String,
    total_tokens: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct ModelUsageItem {
    model: String,
    provider: String,
    input_tokens: u64,
    cached_tokens: u64,
    output_tokens: u64,
    total_tokens: u64,
    request_count: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct SessionUsageItem {
    session_id: String,
    title: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    project_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    project_name: Option<String>,
    archived: bool,
    deleted: bool,
    input_tokens: u64,
    cached_tokens: u64,
    output_tokens: u64,
    total_tokens: u64,
    request_count: u64,
    active_days: usize,
    first_at_ms: u64,
    last_at_ms: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    last_usage_date: Option<String>,
    recent_daily_tokens: Vec<u64>,
    models: Vec<ModelUsageItem>,
}

impl Host {
    pub(crate) async fn dispatch_usage(
        self: &Arc<Self>,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        let action = method.strip_prefix("usage.").unwrap_or_default();
        match action {
            "get" => self.usage_get().await,
            "period.get" => {
                let params = serde_json::from_value(params)?;
                self.query_usage(resolve_period(params, Local::now().date_naive())?)
                    .await
            }
            _ => anyhow::bail!("unknown usage action: {action}"),
        }
    }

    async fn usage_get(&self) -> Result<Value> {
        let today = Local::now().date_naive();
        self.query_usage(UsageWindow {
            range: "1y",
            start: history_start(today),
            end: today,
            selected_date: None,
            view: UsageView::Overview,
        })
        .await
    }

    async fn query_usage(&self, window: UsageWindow) -> Result<Value> {
        let rows = self
            .service
            .query_model_usage_daily(&window.start.to_string(), &window.end.to_string())
            .await?;

        let session_ids: HashSet<&str> = if window.view == UsageView::Overview {
            HashSet::new()
        } else {
            rows.iter()
                .filter(|r| {
                    window
                        .selected_date
                        .as_ref()
                        .is_none_or(|date| r.date == *date)
                })
                .map(|r| r.session_id.as_str())
                .collect()
        };
        let live_map = if session_ids.is_empty() {
            HashMap::new()
        } else {
            self.service.session_titles_map().await.unwrap_or_default()
        };

        let project_by_session = self.projects.session_project_labels(&session_ids);

        let response = build_usage_summary(window, &rows, &live_map, &project_by_session);
        Ok(serde_json::to_value(response)?)
    }
}

fn history_start(today: NaiveDate) -> NaiveDate {
    today - Duration::days(HISTORY_DAYS - 1)
}

fn resolve_period(param: UsagePeriodParam, today: NaiveDate) -> Result<UsageWindow> {
    let range = match param.days {
        7 => "7d",
        30 => "30d",
        _ => anyhow::bail!("usage period must be 7 or 30 days"),
    };
    let end = param.end_date;
    let earliest = history_start(today);
    anyhow::ensure!(
        (earliest..=today).contains(&end),
        "usage period end is outside the last year"
    );
    let start = earliest.max(end - Duration::days(i64::from(param.days) - 1));
    anyhow::ensure!(
        param.date.is_none_or(|date| (start..=end).contains(&date)),
        "selected usage date is outside the period"
    );
    Ok(UsageWindow {
        range,
        start,
        end,
        selected_date: param.date.map(|date| date.to_string()),
        view: UsageView::Period,
    })
}

fn build_usage_summary(
    window: UsageWindow,
    rows: &[ModelUsageDailyRow],
    live_sessions: &HashMap<String, (String, bool)>,
    project_by_session: &HashMap<String, (String, String)>,
) -> UsageSummaryResponse {
    let UsageWindow {
        range,
        start,
        end,
        selected_date,
        view,
    } = window;
    // 1. Daily totals across the entire selected range (used by heatmap + top summary cards).
    let mut daily_map: BTreeMap<String, DailyUsagePoint> = BTreeMap::new();
    let mut cursor = start;
    while cursor <= end {
        let key = cursor.format("%Y-%m-%d").to_string();
        daily_map.insert(
            key.clone(),
            DailyUsagePoint {
                date: key,
                input_tokens: 0,
                cached_tokens: 0,
                output_tokens: 0,
                total_tokens: 0,
                request_count: 0,
            },
        );
        cursor += Duration::days(1);
    }

    for row in rows {
        if let Some(day) = daily_map.get_mut(&row.date) {
            day.input_tokens = day.input_tokens.saturating_add(row.input_tokens);
            day.cached_tokens = day.cached_tokens.saturating_add(row.cached_tokens);
            day.output_tokens = day.output_tokens.saturating_add(row.output_tokens);
            day.total_tokens = day.total_tokens.saturating_add(row.total_tokens);
            day.request_count = day.request_count.saturating_add(row.request_count);
        }
    }

    let daily: Vec<DailyUsagePoint> = daily_map.into_values().collect();
    let mut totals = UsageTotals::default();
    for day in &daily {
        totals.input_tokens = totals.input_tokens.saturating_add(day.input_tokens);
        totals.cached_tokens = totals.cached_tokens.saturating_add(day.cached_tokens);
        totals.output_tokens = totals.output_tokens.saturating_add(day.output_tokens);
        totals.total_tokens = totals.total_tokens.saturating_add(day.total_tokens);
        totals.request_count = totals.request_count.saturating_add(day.request_count);
        if day.total_tokens > 0 || day.request_count > 0 {
            totals.active_days += 1;
        }
    }
    // Streak: consecutive active days ending today (or yesterday if today has no usage yet).
    let mut streak = 0usize;
    let mut started = false;
    for (idx, day) in daily.iter().rev().enumerate() {
        let active = day.total_tokens > 0 || day.request_count > 0;
        if active {
            started = true;
            streak += 1;
        } else if idx == 0 && !started {
            continue;
        } else {
            break;
        }
    }
    totals.streak_days = streak;

    let mut response = UsageSummaryResponse {
        range: range.to_string(),
        from_date: start.to_string(),
        to_date: end.to_string(),
        selected_date,
        totals,
        daily,
        daily_models: None,
        models: Vec::new(),
        sessions: Vec::new(),
    };
    if view == UsageView::Overview {
        return response;
    }

    // Keep the chart on the full period even if the session list is drilled into a day.
    if view == UsageView::Period {
        let mut daily_models = BTreeMap::<(&str, &str), u64>::new();
        for row in rows.iter().filter(|row| row.total_tokens > 0) {
            let total = daily_models.entry((&row.date, &row.model)).or_default();
            *total = total.saturating_add(row.total_tokens);
        }
        response.daily_models = Some(
            daily_models
                .into_iter()
                .map(|((date, model), total_tokens)| DailyModelUsage {
                    date: date.to_owned(),
                    model: model.to_owned(),
                    total_tokens,
                })
                .collect(),
        );
    }

    // 2. Breakdown slice: either the selected single day or the whole range.
    let recent_dates: Vec<String> = (0..7)
        .rev()
        .map(|offset| (end - Duration::days(offset)).to_string())
        .collect();

    let mut model_acc: HashMap<String, ModelUsageItem> = HashMap::new();
    struct SessionAcc {
        session_id: String,
        title: String,
        input_tokens: u64,
        cached_tokens: u64,
        output_tokens: u64,
        total_tokens: u64,
        request_count: u64,
        dates: HashSet<String>,
        first_at_ms: u64,
        last_at_ms: u64,
        by_date_tokens: HashMap<String, u64>,
        by_model: HashMap<String, ModelUsageItem>,
    }
    let mut session_acc: HashMap<String, SessionAcc> = HashMap::new();

    for row in rows {
        if let Some(target_date) = &response.selected_date
            && row.date != *target_date
        {
            continue;
        }
        let model_entry = model_acc
            .entry(row.model.clone())
            .or_insert_with(|| ModelUsageItem {
                model: row.model.clone(),
                provider: row.provider.clone(),
                input_tokens: 0,
                cached_tokens: 0,
                output_tokens: 0,
                total_tokens: 0,
                request_count: 0,
            });
        if model_entry.provider.is_empty() && !row.provider.is_empty() {
            model_entry.provider = row.provider.clone();
        }
        model_entry.input_tokens = model_entry.input_tokens.saturating_add(row.input_tokens);
        model_entry.cached_tokens = model_entry.cached_tokens.saturating_add(row.cached_tokens);
        model_entry.output_tokens = model_entry.output_tokens.saturating_add(row.output_tokens);
        model_entry.total_tokens = model_entry.total_tokens.saturating_add(row.total_tokens);
        model_entry.request_count = model_entry.request_count.saturating_add(row.request_count);

        let s_entry = session_acc
            .entry(row.session_id.clone())
            .or_insert_with(|| SessionAcc {
                session_id: row.session_id.clone(),
                title: row.session_title.clone(),
                input_tokens: 0,
                cached_tokens: 0,
                output_tokens: 0,
                total_tokens: 0,
                request_count: 0,
                dates: HashSet::new(),
                first_at_ms: row.first_at_ms,
                last_at_ms: row.last_at_ms,
                by_date_tokens: HashMap::new(),
                by_model: HashMap::new(),
            });
        if !row.session_title.is_empty() {
            s_entry.title = row.session_title.clone();
        }
        s_entry.input_tokens = s_entry.input_tokens.saturating_add(row.input_tokens);
        s_entry.cached_tokens = s_entry.cached_tokens.saturating_add(row.cached_tokens);
        s_entry.output_tokens = s_entry.output_tokens.saturating_add(row.output_tokens);
        s_entry.total_tokens = s_entry.total_tokens.saturating_add(row.total_tokens);
        s_entry.request_count = s_entry.request_count.saturating_add(row.request_count);
        if row.total_tokens > 0 || row.request_count > 0 {
            s_entry.dates.insert(row.date.clone());
        }
        if row.first_at_ms > 0
            && (s_entry.first_at_ms == 0 || row.first_at_ms < s_entry.first_at_ms)
        {
            s_entry.first_at_ms = row.first_at_ms;
        }
        if row.last_at_ms > s_entry.last_at_ms {
            s_entry.last_at_ms = row.last_at_ms;
        }
        *s_entry.by_date_tokens.entry(row.date.clone()).or_insert(0) += row.total_tokens;

        let sm = s_entry
            .by_model
            .entry(row.model.clone())
            .or_insert_with(|| ModelUsageItem {
                model: row.model.clone(),
                provider: row.provider.clone(),
                input_tokens: 0,
                cached_tokens: 0,
                output_tokens: 0,
                total_tokens: 0,
                request_count: 0,
            });
        if sm.provider.is_empty() && !row.provider.is_empty() {
            sm.provider = row.provider.clone();
        }
        sm.input_tokens = sm.input_tokens.saturating_add(row.input_tokens);
        sm.cached_tokens = sm.cached_tokens.saturating_add(row.cached_tokens);
        sm.output_tokens = sm.output_tokens.saturating_add(row.output_tokens);
        sm.total_tokens = sm.total_tokens.saturating_add(row.total_tokens);
        sm.request_count = sm.request_count.saturating_add(row.request_count);
    }

    let mut models: Vec<ModelUsageItem> = model_acc.into_values().collect();
    models.sort_by(|a, b| {
        b.total_tokens
            .cmp(&a.total_tokens)
            .then_with(|| b.request_count.cmp(&a.request_count))
            .then_with(|| a.model.cmp(&b.model))
    });

    let mut sessions: Vec<SessionUsageItem> = session_acc
        .into_values()
        .map(|s| {
            let (title, archived, deleted) = match live_sessions.get(&s.session_id) {
                Some((live_title, archived)) => {
                    let t = if !live_title.is_empty() {
                        live_title.clone()
                    } else {
                        s.title
                    };
                    (t, *archived, false)
                }
                None => (s.title, false, true),
            };
            let (project_id, project_name) = project_by_session
                .get(&s.session_id)
                .map(|(pid, pname)| (Some(pid.clone()), Some(pname.clone())))
                .unwrap_or((None, None));
            let mut sub_models: Vec<ModelUsageItem> = s.by_model.into_values().collect();
            sub_models.sort_by(|a, b| {
                b.total_tokens
                    .cmp(&a.total_tokens)
                    .then_with(|| b.request_count.cmp(&a.request_count))
            });
            let recent_daily_tokens = recent_dates
                .iter()
                .map(|d| s.by_date_tokens.get(d).copied().unwrap_or(0))
                .collect();
            SessionUsageItem {
                session_id: s.session_id,
                title,
                project_id,
                project_name,
                archived,
                deleted,
                input_tokens: s.input_tokens,
                cached_tokens: s.cached_tokens,
                output_tokens: s.output_tokens,
                total_tokens: s.total_tokens,
                request_count: s.request_count,
                active_days: s.dates.len(),
                first_at_ms: s.first_at_ms,
                last_at_ms: s.last_at_ms,
                last_usage_date: s.dates.iter().max().cloned(),
                recent_daily_tokens,
                models: sub_models,
            }
        })
        .collect();
    sessions.sort_by(|a, b| {
        b.total_tokens
            .cmp(&a.total_tokens)
            .then_with(|| b.request_count.cmp(&a.request_count))
            .then_with(|| b.last_at_ms.cmp(&a.last_at_ms))
    });

    response.models = models;
    response.sessions = sessions;
    response
}

#[cfg(test)]
mod tests {
    use chrono::{Duration, Local};
    use dwo_agent_service::ModelUsageDelta;
    use serde_json::json;

    use crate::Host;
    use crate::host::HostSessionOptions;
    use crate::host::tests::write_test_profile;

    #[tokio::test]
    async fn usage_summary_aggregates_multi_model_sessions_and_single_day_drilldown() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();

        let session_id = host
            .create_session(HostSessionOptions {
                title: Some("Multi-model Session".to_string()),
                ..Default::default()
            })
            .await
            .unwrap();

        let today = Local::now().date_naive();
        let today_str = today.format("%Y-%m-%d").to_string();
        let yesterday_str = (today - Duration::days(1)).format("%Y-%m-%d").to_string();

        // Same session uses two models on today, and one model yesterday.
        host.service
            .record_model_usage_delta(ModelUsageDelta {
                date: today_str.clone(),
                session_id: session_id.clone(),
                session_title: "Multi-model Session".into(),
                provider: "anthropic".into(),
                model: "anthropic/claude-opus".into(),
                input_tokens: 1_000,
                cached_tokens: 3_000,
                output_tokens: 500,
                total_tokens: 4_500,
                request_count: 2,
                timestamp_ms: 1_700_000_002_000,
            })
            .await
            .unwrap();
        host.service
            .record_model_usage_delta(ModelUsageDelta {
                date: today_str.clone(),
                session_id: session_id.clone(),
                session_title: "Multi-model Session".into(),
                provider: "gemini".into(),
                model: "gemini/gemini-4-neon".into(),
                input_tokens: 400,
                cached_tokens: 600,
                output_tokens: 200,
                total_tokens: 1_200,
                request_count: 1,
                timestamp_ms: 1_700_000_005_000,
            })
            .await
            .unwrap();
        host.service
            .record_model_usage_delta(ModelUsageDelta {
                date: yesterday_str.clone(),
                session_id: session_id.clone(),
                session_title: "Multi-model Session".into(),
                provider: "anthropic".into(),
                model: "anthropic/claude-opus".into(),
                input_tokens: 500,
                cached_tokens: 500,
                output_tokens: 100,
                total_tokens: 1_100,
                request_count: 1,
                timestamp_ms: 1_700_000_000_000,
            })
            .await
            .unwrap();

        // Period query (30d ending today)
        let range_res = host
            .dispatch_usage(
                "usage.period.get",
                json!({ "days": 30, "endDate": today_str }),
            )
            .await
            .unwrap();
        assert_eq!(range_res["range"], "30d");
        assert_eq!(range_res["totals"]["totalTokens"], 6_800);
        assert_eq!(range_res["totals"]["requestCount"], 4);
        assert_eq!(range_res["totals"]["activeDays"], 2);
        assert_eq!(range_res["totals"]["streakDays"], 2);
        assert_eq!(range_res["models"].as_array().unwrap().len(), 2);
        assert_eq!(range_res["sessions"].as_array().unwrap().len(), 1);
        let session_item = &range_res["sessions"][0];
        assert_eq!(session_item["activeDays"], 2);
        assert_eq!(session_item["models"].as_array().unwrap().len(), 2);
        assert_eq!(
            session_item["recentDailyTokens"].as_array().unwrap().len(),
            7
        );

        // Single-day drilldown on yesterday only returns 1 model and 1,100 tokens.
        let day_res = host
            .dispatch_usage(
                "usage.period.get",
                json!({ "days": 30, "endDate": today_str, "date": yesterday_str }),
            )
            .await
            .unwrap();
        assert_eq!(day_res["selectedDate"], yesterday_str);
        assert_eq!(day_res["models"].as_array().unwrap().len(), 1);
        assert_eq!(day_res["models"][0]["totalTokens"], 1_100);
        assert_eq!(day_res["sessions"][0]["totalTokens"], 1_100);
        assert_eq!(
            day_res["sessions"][0]["models"].as_array().unwrap().len(),
            1
        );

        // A historical week ends yesterday. Calls today must stay out of both
        // the model trend and the totals for sessions that span the boundary.
        let historical = host
            .dispatch_usage(
                "usage.period.get",
                json!({ "days": 7, "endDate": yesterday_str }),
            )
            .await
            .unwrap();
        assert_eq!(
            historical["fromDate"],
            (today - Duration::days(7)).to_string()
        );
        assert_eq!(historical["daily"].as_array().unwrap().len(), 7);
        assert_eq!(
            historical["dailyModels"],
            json!([
                { "date": yesterday_str, "model": "anthropic/claude-opus", "totalTokens": 1_100 }
            ])
        );
        assert_eq!(historical["sessions"][0]["totalTokens"], 1_100);
        assert_eq!(historical["sessions"][0]["lastUsageDate"], yesterday_str);

        let drilled_period = host
            .dispatch_usage(
                "usage.period.get",
                json!({ "days": 7, "endDate": today_str, "date": yesterday_str }),
            )
            .await
            .unwrap();
        assert_eq!(drilled_period["dailyModels"].as_array().unwrap().len(), 3);
        assert_eq!(drilled_period["sessions"][0]["totalTokens"], 1_100);
        assert_eq!(drilled_period["totals"]["totalTokens"], 6_800);

        let overview = host.dispatch_usage("usage.get", json!({})).await.unwrap();
        assert_eq!(overview["daily"].as_array().unwrap().len(), 365);
        assert_eq!(overview["totals"]["totalTokens"], 6_800);
        assert_eq!(overview["sessions"], json!([]));
        assert_eq!(overview["models"], json!([]));

        let earliest = super::history_start(today).to_string();
        let oldest_period = host
            .dispatch_usage(
                "usage.period.get",
                json!({ "days": 30, "endDate": earliest }),
            )
            .await
            .unwrap();
        assert_eq!(oldest_period["fromDate"], earliest);
        assert_eq!(oldest_period["daily"].as_array().unwrap().len(), 1);
        assert!(
            host.dispatch_usage(
                "usage.period.get",
                json!({ "days": 7, "endDate": yesterday_str, "date": today_str })
            )
            .await
            .is_err()
        );

        // Deleting the session keeps historical usage intact and flags deleted=true.
        host.service.delete(&session_id).await.unwrap();
        let after_del = host
            .dispatch_usage(
                "usage.period.get",
                json!({ "days": 30, "endDate": today_str }),
            )
            .await
            .unwrap();
        assert_eq!(after_del["totals"]["totalTokens"], 6_800);
        assert_eq!(after_del["sessions"][0]["deleted"], true);
        assert_eq!(after_del["sessions"][0]["title"], "Multi-model Session");

        host.shutdown().await;
    }
}
