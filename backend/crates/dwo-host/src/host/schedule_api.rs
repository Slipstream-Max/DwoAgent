use super::Host;
use crate::schedule::*;
use anyhow::{Context, Result, ensure};
use chrono::Utc;
use serde::Deserialize;
use serde_json::{Value, json};
use std::sync::Arc;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ScheduleRequest {
    project_id: Option<String>,
    #[serde(default)]
    global: bool,
    caller_session_id: Option<String>,
    name: Option<String>,
    entry: Option<ScheduleEntry>,
    status: Option<ScheduleStatus>,
    #[serde(default)]
    all: bool,
    #[serde(default)]
    all_scopes: bool,
    from_ms: Option<i64>,
    to_ms: Option<i64>,
    #[serde(default = "default_limit")]
    limit: usize,
}
fn default_limit() -> usize {
    50
}

impl ScheduleRequest {
    async fn project(&self, host: &Host) -> Result<Option<String>> {
        let custom_cwd = self.entry.as_ref().is_some_and(|e| e.cwd.is_some());
        ensure!(
            !(self.global || custom_cwd) || self.project_id.is_none(),
            "global/cwd cannot be combined with projectId"
        );
        if let Some(id) = &self.project_id {
            host.projects.get(id)?;
            return Ok(Some(id.clone()));
        }
        if self.global || custom_cwd {
            return Ok(None);
        }
        if let Some(caller) = &self.caller_session_id {
            let id =
                dwo_agent_service::SessionId::parse(caller.clone()).map_err(anyhow::Error::msg)?;
            host.service.status(&id).await?;
            return Ok(host.projects.locate_session(caller).map(|(p, _)| p.id));
        }
        Ok(None)
    }
    fn name(&self) -> Result<&str> {
        self.name.as_deref().context("schedule name is required")
    }
}

fn authorize(entry: &ScheduleEntry, caller: Option<&str>) -> Result<()> {
    if let Some(caller) = caller {
        ensure!(
            entry.creator == ScheduleCreator::Agent,
            "schedule 「{}」是由用户创建的，agent 不能修改",
            entry.name
        );
        ensure!(
            entry.source_session_id.as_deref() == Some(caller),
            "schedule 「{}」由另一个 agent 会话创建，当前 agent 不能修改",
            entry.name
        );
    }
    Ok(())
}

fn select_authorized(
    config: &ScheduleConfig,
    name: Option<&str>,
    all: bool,
    caller: Option<&str>,
) -> Result<std::collections::BTreeSet<String>> {
    let selected: Vec<_> = config
        .entries
        .iter()
        .filter(|e| all || Some(e.name.as_str()) == name)
        .collect();
    ensure!(
        all || !selected.is_empty(),
        "schedule not found: {}",
        name.unwrap_or_default()
    );
    for e in &selected {
        authorize(e, caller)?;
    }
    Ok(selected.into_iter().map(|e| e.name.clone()).collect())
}

impl Host {
    pub(crate) async fn dispatch_schedule(
        self: &Arc<Self>,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        let request: ScheduleRequest = serde_json::from_value(params)?;
        let project = request.project(self).await?;
        let caller = request.caller_session_id.as_deref();
        match method {
            "schedule.list" => {
                let mut items = if request.all_scopes {
                    self.schedule.list_all().await
                } else {
                    self.schedule.list(&project).await
                };
                if let (Some(from_ms), Some(to_ms)) = (request.from_ms, request.to_ms) {
                    for item in &mut items {
                        item.occurrences =
                            crate::schedule::expand_occurrences(&item.entry, from_ms, to_ms, 500);
                    }
                }
                Ok(serde_json::to_value(items)?)
            }
            "schedule.get" => Ok(serde_json::to_value(
                self.schedule.status(&project, request.name()?).await?,
            )?),
            "schedule.run.list" => {
                let runs = if request.all_scopes {
                    self.schedule
                        .history_all(request.name.as_deref(), request.limit)
                        .await
                } else {
                    self.schedule
                        .history(&project, request.name.as_deref(), request.limit)
                        .await
                };
                Ok(json!({ "runs": runs }))
            }
            "schedule.add" => {
                let mut entry = request.entry.clone().context("entry is required")?;
                ensure!(
                    matches!(
                        entry.status,
                        ScheduleStatus::Active | ScheduleStatus::Paused
                    ),
                    "new schedule must be active or paused"
                );
                if let ScheduleWhen::Once { at } = entry.when {
                    ensure!(at > Utc::now(), "schedule time is in the past");
                }
                if matches!(entry.target, ScheduleTarget::Session { .. }) {
                    ensure!(
                        request.project_id.is_none()
                            && entry.cwd.is_none()
                            && entry.section_id.is_none(),
                        "session target does not allow project/section/cwd/session-title"
                    );
                }
                entry.creator = if caller.is_some() {
                    ScheduleCreator::Agent
                } else {
                    ScheduleCreator::User
                };
                entry.source_session_id = caller.map(str::to_owned);
                entry.origin_account_id = if let Some(session_id) = caller {
                    if let Ok(id) = dwo_agent_service::SessionId::parse(session_id.to_owned()) {
                        self.service
                            .status(&id)
                            .await
                            .ok()
                            .and_then(|s| s.record.info.origin_account_id)
                    } else {
                        None
                    }
                } else {
                    None
                };
                entry.ended_reason = None;
                entry.bound_session_id = None;
                entry.run_count = 0;
                entry.last_fired_at = None;
                entry.target_session_id = match &entry.target {
                    ScheduleTarget::Session { session_id } => Some(session_id.clone()),
                    _ => None,
                };
                let name = entry.name.clone();
                self.schedule
                    .mutate(&project, |config, _| {
                        ensure!(
                            !config.entries.iter().any(|e| e.name == name),
                            "schedule already exists: {name}"
                        );
                        config.enabled = true;
                        config.entries.push(entry);
                        Ok(())
                    })
                    .await?;
                self.events
                    .publish(
                        "schedule.changed",
                        json!({"projectId": project, "name": name, "action": "add"}),
                    )
                    .await;
                Ok(serde_json::to_value(
                    self.schedule.status(&project, &name).await?,
                )?)
            }
            "schedule.set" => {
                ensure!(
                    request.entry.is_some() ^ request.status.is_some(),
                    "schedule.set requires either entry or status"
                );
                if let Some(mut replacement) = request.entry.clone() {
                    ensure!(
                        caller.is_none(),
                        "agent can only pause/resume/delete its own schedules; entry edit is user-only"
                    );
                    ensure!(!request.all, "all is not allowed when updating entry");
                    let old = request.name()?.to_owned();
                    let name = replacement.name.clone();
                    self.schedule
                        .mutate(&project, |config, runs| {
                            let current = config
                                .entries
                                .iter_mut()
                                .find(|e| e.name == old)
                                .with_context(|| format!("schedule not found: {old}"))?;
                            replacement.creator = current.creator;
                            replacement.source_session_id = current.source_session_id.clone();
                            replacement.origin_account_id = current.origin_account_id.clone();
                            replacement.run_count = current.run_count;
                            replacement.last_fired_at = current.last_fired_at.clone();
                            replacement.bound_session_id = if replacement.target == current.target {
                                current.bound_session_id.clone()
                            } else {
                                None
                            };
                            replacement.status = current.status;
                            replacement.ended_reason = current.ended_reason;
                            replacement.target_session_id = match &replacement.target {
                                ScheduleTarget::Session { session_id } => Some(session_id.clone()),
                                _ => None,
                            };
                            if current.status == ScheduleStatus::Blocked
                                && replacement.target != current.target
                            {
                                replacement.status =
                                    if matches!(replacement.when, ScheduleWhen::Once { .. })
                                        && replacement.last_fired_at.is_some()
                                    {
                                        ScheduleStatus::Ended
                                    } else {
                                        ScheduleStatus::Active
                                    };
                                if replacement.status == ScheduleStatus::Ended {
                                    replacement.ended_reason = Some(ScheduleEndedReason::Fired);
                                }
                            }
                            *current = replacement;
                            for r in runs {
                                if r.name == old {
                                    r.name = name.clone();
                                }
                            }
                            Ok(())
                        })
                        .await?;
                    self.events
                        .publish(
                            "schedule.changed",
                            json!({"projectId": project, "name": name, "action": "set"}),
                        )
                        .await;
                    return Ok(serde_json::to_value(
                        self.schedule.status(&project, &name).await?,
                    )?);
                }

                let target_status = request.status.expect("checked above");
                ensure!(
                    matches!(
                        target_status,
                        ScheduleStatus::Active | ScheduleStatus::Paused
                    ),
                    "schedule.set status must be active or paused"
                );
                ensure!(
                    request.all ^ request.name.is_some(),
                    "specify a name or all: true"
                );
                let action = if target_status == ScheduleStatus::Paused {
                    "pause"
                } else {
                    "resume"
                };
                let name = request.name.as_deref();
                self.schedule
                    .mutate(&project, |config, runs| {
                        let selected = select_authorized(config, name, request.all, caller)?;
                        let now = Utc::now();
                        for e in config
                            .entries
                            .iter_mut()
                            .filter(|e| selected.contains(&e.name))
                        {
                            if target_status == ScheduleStatus::Paused
                                && e.status == ScheduleStatus::Active
                            {
                                e.status = ScheduleStatus::Paused;
                            }
                            if target_status == ScheduleStatus::Active
                                && e.status == ScheduleStatus::Paused
                            {
                                if matches!(e.when, ScheduleWhen::Once { at } if at <= now) {
                                    e.status = ScheduleStatus::Ended;
                                    e.ended_reason = Some(ScheduleEndedReason::Expired);
                                    runs.push(ScheduleRun {
                                        run_id: format!("run-{}", uuid::Uuid::new_v4().simple()),
                                        project_id: project.clone(),
                                        name: e.name.clone(),
                                        session_id: None,
                                        turn_id: None,
                                        status: ScheduleRunStatus::Skipped,
                                        scheduled: true,
                                        due_at: match e.when {
                                            ScheduleWhen::Once { at } => Some(at.to_rfc3339()),
                                            _ => None,
                                        },
                                        fired_at: None,
                                        late: false,
                                        started_at: now.to_rfc3339(),
                                        finished_at: Some(now.to_rfc3339()),
                                        response: String::new(),
                                        error: None,
                                        finish_reason: Some("expired".into()),
                                    });
                                } else {
                                    e.status = ScheduleStatus::Active;
                                }
                            }
                        }
                        if target_status == ScheduleStatus::Active {
                            config.enabled = true;
                        }
                        Ok(())
                    })
                    .await?;
                self.events
                    .publish(
                        "schedule.changed",
                        json!({"projectId": project, "name": request.name, "all": request.all, "action": action, "status": target_status}),
                    )
                    .await;
                Ok(
                    json!({"action": action, "status": target_status, "name": request.name, "all": request.all}),
                )
            }
            "schedule.del" => {
                ensure!(
                    request.all ^ request.name.is_some(),
                    "specify a name or all: true"
                );
                let name = request.name.as_deref();
                self.schedule
                    .mutate(&project, |config, runs| {
                        let selected = select_authorized(config, name, request.all, caller)?;
                        config.entries.retain(|e| !selected.contains(&e.name));
                        runs.retain(|r| !selected.contains(&r.name));
                        Ok(())
                    })
                    .await?;
                self.events
                    .publish(
                        "schedule.changed",
                        json!({"projectId": project, "name": request.name, "all": request.all, "action": "del"}),
                    )
                    .await;
                Ok(json!({"action": "del", "name": request.name, "all": request.all}))
            }
            "schedule.run" => {
                // 手动运行不受 creator 限制：agent 也可以立刻跑用户创建的条目。
                // 它只产生一次 run，不改条目状态，也不消耗一次性计划。
                let caller =
                    super::session_api::parse_optional_session(request.caller_session_id.clone())?;
                if let Some(id) = &caller {
                    self.service.status(id).await?;
                }
                Ok(serde_json::to_value(
                    self.schedule
                        .run_now(&project, request.name()?, caller)
                        .await?,
                )?)
            }
            _ => anyhow::bail!("unknown schedule method: {method}"),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn entry(name: &str) -> Value {
        json!({"name":name,"prompt":"test","when":{"type":"repeat","cron":"0 9 * * *","timezone":"UTC"},"target":{"type":"new","reuse":true}})
    }
    #[tokio::test]
    async fn transport_identity_is_authoritative_and_old_interfaces_are_absent() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join("automations")).unwrap();
        let old_yaml = root.path().join("automations/work.yaml");
        std::fs::write(&old_yaml, "intentionally invalid: [ YAML").unwrap();
        let host = Host::build(
            super::super::tests::write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let caller = host.create_session(Default::default()).await.unwrap();
        let rejected = host
            .handle_request_from(
                None,
                "test-client",
                "schedule-identity-test",
                "schedule.add",
                json!({
                    "callerSessionId": caller, "entry": entry("external")
                }),
            )
            .await;
        assert!(
            rejected.is_err(),
            "an unverifiable agent claim cannot downgrade to user authority"
        );
        let response = host
            .handle_request_from(
                None,
                "test-client",
                "schedule-human-test",
                "schedule.add",
                json!({"entry": entry("external")}),
            )
            .await
            .unwrap();
        assert_eq!(response["entry"]["creator"], "user");
        assert!(response["entry"]["sourceSessionId"].is_null());
        let params = super::super::with_caller_session(
            "schedule.set",
            json!({"callerSessionId": "spoofed", "status": "paused"}),
            caller.as_str(),
        );
        assert_eq!(params["callerSessionId"], caller.as_str());
        assert!(
            host.handle_method("automation.list", json!({}))
                .await
                .is_err()
        );
        assert!(
            host.handle_method("schedule.enable", json!({"name": "external"}))
                .await
                .is_err()
        );
        assert!(
            host.handle_method("schedule.add", json!({"job": entry("old-shape")}))
                .await
                .is_err()
        );
        assert_eq!(
            std::fs::read_to_string(old_yaml).unwrap(),
            "intentionally invalid: [ YAML"
        );
        assert_eq!(host.schedule.entry_count().await, 1);
        host.shutdown().await;
    }

    #[tokio::test]
    async fn rebinding_consumed_once_keeps_it_ended() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            super::super::tests::write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let mut consumed: ScheduleEntry = serde_json::from_value(entry("consumed")).unwrap();
        consumed.when = ScheduleWhen::Once {
            at: Utc::now() - chrono::Duration::hours(1),
        };
        consumed.status = ScheduleStatus::Blocked;
        consumed.last_fired_at = Some(Utc::now().to_rfc3339());
        consumed.target = ScheduleTarget::Session {
            session_id: "session-missing".into(),
        };
        host.schedule
            .mutate(&None, |config, _| {
                config.enabled = true;
                config.entries.push(consumed);
                Ok(())
            })
            .await
            .unwrap();
        let mut replacement = entry("consumed");
        replacement["when"] =
            json!({"type":"once", "at":(Utc::now() + chrono::Duration::hours(1)).to_rfc3339()});
        let response = host
            .handle_method(
                "schedule.set",
                json!({"name": "consumed", "entry": replacement}),
            )
            .await
            .unwrap();
        assert_eq!(response["entry"]["status"], "ended");
        assert_eq!(response["entry"]["endedReason"], "fired");
        assert!(response["nextRunAt"].is_null());
        host.shutdown().await;
    }

    #[tokio::test]
    async fn ownership_and_crud_are_enforced_atomically() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            super::super::tests::write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let caller = host
            .create_session(Default::default())
            .await
            .unwrap()
            .to_string();
        let other = host
            .create_session(Default::default())
            .await
            .unwrap()
            .to_string();
        let user = host
            .handle_method("schedule.add", json!({"entry": entry("user")}))
            .await
            .unwrap();
        assert_eq!(user["entry"]["creator"], "user");
        host.handle_method(
            "schedule.add",
            json!({"callerSessionId": caller, "entry": entry("own")}),
        )
        .await
        .unwrap();
        assert!(
            host.handle_method(
                "schedule.set",
                json!({"callerSessionId": caller, "name": "user", "status": "paused"})
            )
            .await
            .unwrap_err()
            .to_string()
            .contains("用户")
        );
        assert!(
            host.handle_method(
                "schedule.del",
                json!({"callerSessionId": other, "name": "own"})
            )
            .await
            .is_err()
        );
        assert!(
            host.handle_method(
                "schedule.set",
                json!({"callerSessionId": caller, "all": true, "status": "paused"})
            )
            .await
            .is_err()
        );
        assert_eq!(
            host.schedule
                .status(&None, "own")
                .await
                .unwrap()
                .entry
                .status,
            ScheduleStatus::Active
        );
        host.handle_method(
            "schedule.set",
            json!({"callerSessionId": caller, "name": "own", "status": "paused"}),
        )
        .await
        .unwrap();
        assert_eq!(
            host.schedule
                .status(&None, "own")
                .await
                .unwrap()
                .entry
                .status,
            ScheduleStatus::Paused
        );
        host.handle_method(
            "schedule.set",
            json!({"callerSessionId": caller, "name": "own", "status": "active"}),
        )
        .await
        .unwrap();
        host.handle_method(
            "schedule.del",
            json!({"callerSessionId": caller, "name": "own"}),
        )
        .await
        .unwrap();
        assert!(host.schedule.status(&None, "own").await.is_err());
        host.shutdown().await;
    }

    #[tokio::test]
    async fn expired_paused_once_ends_without_delivery_and_delete_keeps_session() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            super::super::tests::write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let id = host.create_session(Default::default()).await.unwrap();
        let mut e: ScheduleEntry = serde_json::from_value(entry("expired")).unwrap();
        e.when = ScheduleWhen::Once {
            at: Utc::now() - chrono::Duration::hours(1),
        };
        e.status = ScheduleStatus::Paused;
        e.target = ScheduleTarget::Session {
            session_id: id.to_string(),
        };
        host.schedule
            .mutate(&None, |config, _| {
                config.enabled = true;
                config.entries.push(e);
                Ok(())
            })
            .await
            .unwrap();
        host.handle_method(
            "schedule.set",
            json!({"name": "expired", "status": "active"}),
        )
        .await
        .unwrap();
        let status = host.schedule.status(&None, "expired").await.unwrap();
        assert_eq!(
            status.entry.ended_reason,
            Some(ScheduleEndedReason::Expired)
        );
        assert_eq!(status.recent_runs[0].status, ScheduleRunStatus::Skipped);
        assert!(status.recent_runs[0].session_id.is_none());
        host.handle_method("schedule.del", json!({"name": "expired"}))
            .await
            .unwrap();
        assert!(host.schedule.history(&None, None, 100).await.is_empty());
        assert!(host.service.status(&id).await.is_ok());
        host.shutdown().await;
    }
}
