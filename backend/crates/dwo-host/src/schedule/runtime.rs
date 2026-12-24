use super::db;
use crate::host::{HostSessionOptions, events::HostEventHub, session_manager::SessionManager};
use anyhow::{Context, Result, bail, ensure};
use chrono::{DateTime, Datelike, Local, Utc};
use chrono_tz::Tz;
use cron::Schedule;
use dwo_agent_service::project::ProjectService;
use dwo_agent_service::{
    EndpointId, SessionEventPayload, SessionId, SessionService, SessionServiceError, SessionUpdate,
};
use dwo_protocol::schedule::*;
use dwo_tools::ConfirmationDecision;
use std::{collections::BTreeMap, path::PathBuf, str::FromStr, sync::Arc};
use tokio::sync::Mutex;
use tokio_util::sync::CancellationToken;

#[derive(Clone)]
struct Scope {
    config: ScheduleConfig,
    next: BTreeMap<String, DateTime<Utc>>,
    runs: Vec<ScheduleRun>,
}

pub struct ScheduleRuntime {
    service: Arc<SessionService>,
    projects: Arc<ProjectService>,
    sessions: Arc<SessionManager>,
    db: PathBuf,
    shutdown: CancellationToken,
    events: Arc<HostEventHub>,
    state: Mutex<BTreeMap<Option<String>, Scope>>,
    write_lock: Mutex<()>,
    starts: Mutex<()>,
    queues: Mutex<BTreeMap<String, Arc<Mutex<()>>>>,
}

pub fn expand_occurrences(entry: &ScheduleEntry, from_ms: i64, to_ms: i64, max: usize) -> Vec<i64> {
    if to_ms < from_ms || max == 0 || entry.status != ScheduleStatus::Active {
        return Vec::new();
    }
    let Some(from_dt) = DateTime::from_timestamp_millis(from_ms) else {
        return Vec::new();
    };
    let Some(to_dt) = DateTime::from_timestamp_millis(to_ms) else {
        return Vec::new();
    };
    match &entry.when {
        ScheduleWhen::Once { at } => {
            if entry.last_fired_at.is_none() && *at >= from_dt && *at <= to_dt {
                vec![at.timestamp_millis()]
            } else {
                Vec::new()
            }
        }
        ScheduleWhen::Repeat { cron, timezone } => {
            if cron.split_whitespace().count() != 5 {
                return Vec::new();
            }
            let Ok(schedule) = Schedule::from_str(&format!("0 {cron} *")) else {
                return Vec::new();
            };
            let start = from_dt - chrono::Duration::milliseconds(1);
            let iter: Box<dyn Iterator<Item = DateTime<Utc>>> = if timezone == "local" {
                Box::new(
                    schedule
                        .after(&start.with_timezone(&Local))
                        .map(|t| t.with_timezone(&Utc)),
                )
            } else {
                let Ok(tz) = Tz::from_str(timezone) else {
                    return Vec::new();
                };
                Box::new(
                    schedule
                        .after(&start.with_timezone(&tz))
                        .map(|t| t.with_timezone(&Utc)),
                )
            };
            iter.take_while(|dt| *dt <= to_dt)
                .take(max)
                .map(|dt| dt.timestamp_millis())
                .collect()
        }
    }
}

pub fn next_fire_at(entry: &ScheduleEntry, now: DateTime<Utc>) -> Result<Option<DateTime<Utc>>> {
    if entry.status != ScheduleStatus::Active {
        return Ok(None);
    }
    match &entry.when {
        ScheduleWhen::Once { at } => {
            Ok((*at > now && entry.last_fired_at.is_none()).then_some(*at))
        }
        ScheduleWhen::Repeat { cron, timezone } => Ok(Some(next_repeat(cron, timezone, now)?)),
    }
}

fn next_repeat(cron: &str, timezone: &str, now: DateTime<Utc>) -> Result<DateTime<Utc>> {
    ensure!(
        cron.split_whitespace().count() == 5,
        "schedule cron must use five fields: minute hour day month weekday"
    );
    let schedule = Schedule::from_str(&format!("0 {cron} *")).context("parse schedule cron")?;
    if timezone == "local" {
        schedule
            .after(&now.with_timezone(&Local))
            .next()
            .map(|t| t.with_timezone(&Utc))
            .context("schedule has no future occurrence")
    } else {
        let tz = Tz::from_str(timezone)
            .with_context(|| format!("unknown schedule timezone: {timezone}"))?;
        schedule
            .after(&now.with_timezone(&tz))
            .next()
            .map(|t| t.with_timezone(&Utc))
            .context("schedule has no future occurrence")
    }
}

fn build_next(
    config: &ScheduleConfig,
    now: DateTime<Utc>,
) -> Result<BTreeMap<String, DateTime<Utc>>> {
    if !config.enabled {
        return Ok(BTreeMap::new());
    }
    let mut next = BTreeMap::new();
    for entry in &config.entries {
        if let Some(at) = next_fire_at(entry, now)? {
            next.insert(entry.name.clone(), at);
        }
    }
    Ok(next)
}

fn validate(
    config: &ScheduleConfig,
    project: Option<&dwo_agent_service::project::Project>,
) -> Result<()> {
    ensure!(
        (1..=86400).contains(&config.timeout_seconds),
        "schedule.timeoutSeconds must be between 1 and 86400"
    );
    let mut names = std::collections::BTreeSet::new();
    for e in &config.entries {
        ensure!(!e.name.trim().is_empty(), "schedule name must not be empty");
        ensure!(
            !e.name.chars().any(char::is_control),
            "schedule name must not contain control characters"
        );
        ensure!(names.insert(&e.name), "duplicate schedule name: {}", e.name);
        ensure!(
            !e.prompt.trim().is_empty(),
            "schedule {} prompt must not be empty",
            e.name
        );
        if let ScheduleWhen::Repeat { cron, timezone } = &e.when {
            next_repeat(cron, timezone, Utc::now())?;
        }
        if let ScheduleTarget::Session { session_id } = &e.target {
            SessionId::parse(session_id.clone()).map_err(anyhow::Error::msg)?;
            ensure!(
                e.cwd.is_none() && e.section_id.is_none(),
                "session target inherits its workspace and section"
            );
        }
        if let Some(p) = project {
            ensure!(e.cwd.is_none(), "project schedule cannot specify cwd");
            if let Some(section) = &e.section_id {
                ensure!(
                    p.sections.iter().any(|s| &s.id == section),
                    "schedule {} refers to an unknown section: {section}",
                    e.name
                );
            }
        } else {
            ensure!(e.section_id.is_none(), "section requires a project");
        }
    }
    Ok(())
}

fn record(
    project: Option<String>,
    name: String,
    scheduled: bool,
    due: Option<DateTime<Utc>>,
    now: DateTime<Utc>,
    late: bool,
) -> ScheduleRun {
    ScheduleRun {
        run_id: format!("run-{}", uuid::Uuid::new_v4().simple()),
        project_id: project,
        name,
        session_id: None,
        turn_id: None,
        status: ScheduleRunStatus::Queued,
        scheduled,
        due_at: due.map(|d| d.to_rfc3339()),
        fired_at: Some(now.to_rfc3339()),
        late,
        started_at: now.to_rfc3339(),
        finished_at: None,
        response: String::new(),
        error: None,
        finish_reason: None,
    }
}

/// Claims due entries before dispatch. The caller persists the resulting
/// entry status and run records together before starting any turn.
fn claim_due(
    scope: &mut Scope,
    project: &Option<String>,
    now: DateTime<Utc>,
) -> Result<Vec<(ScheduleEntry, ScheduleRun)>> {
    if !scope.config.enabled {
        return Ok(Vec::new());
    }
    let mut due = Vec::new();
    for e in &mut scope.config.entries {
        if e.status != ScheduleStatus::Active {
            continue;
        }
        let (at, late, missed) = match &e.when {
            ScheduleWhen::Once { at } if *at <= now && e.last_fired_at.is_none() => {
                let late = !scope.next.contains_key(&e.name);
                (
                    *at,
                    late,
                    now.signed_duration_since(*at) > chrono::Duration::hours(24),
                )
            }
            ScheduleWhen::Repeat { .. } => {
                let Some(at) = scope.next.get(&e.name).copied().filter(|at| *at <= now) else {
                    continue;
                };
                (at, false, false)
            }
            _ => continue,
        };
        let mut run = record(
            project.clone(),
            e.name.clone(),
            true,
            Some(at),
            now,
            late && !missed,
        );
        match &e.when {
            ScheduleWhen::Once { .. } => {
                e.status = ScheduleStatus::Ended;
                e.ended_reason = Some(if missed {
                    ScheduleEndedReason::Missed
                } else {
                    ScheduleEndedReason::Fired
                });
                scope.next.remove(&e.name);
            }
            ScheduleWhen::Repeat { cron, timezone } => {
                scope
                    .next
                    .insert(e.name.clone(), next_repeat(cron, timezone, now)?);
            }
        }
        if missed {
            run.status = ScheduleRunStatus::Missed;
            run.fired_at = None;
            run.finished_at = Some(now.to_rfc3339());
            run.finish_reason = Some("missed".into());
        } else {
            e.run_count += 1;
            e.last_fired_at = Some(now.to_rfc3339());
            due.push((e.clone(), run.clone()));
        }
        scope.runs.push(run);
    }
    Ok(due)
}

impl ScheduleRuntime {
    pub(crate) fn new_with_db(
        service: Arc<SessionService>,
        projects: Arc<ProjectService>,
        sessions: Arc<SessionManager>,
        db: PathBuf,
        shutdown: CancellationToken,
        events: Arc<HostEventHub>,
    ) -> Result<Arc<Self>> {
        db::ensure_schema(&db)?;
        let mut state = BTreeMap::new();
        let project_list = projects.list();
        for project in std::iter::once(None).chain(project_list.iter().map(|p| Some(p.id.clone())))
        {
            let (config, mut runs) = db::load_scope(&db, &project)?;
            validate(
                &config,
                project
                    .as_deref()
                    .map(|id| projects.get(id))
                    .transpose()?
                    .as_ref(),
            )?;
            let mut recovered = Vec::new();
            for r in &mut runs {
                if matches!(
                    r.status,
                    ScheduleRunStatus::Queued | ScheduleRunStatus::Running
                ) {
                    r.status = ScheduleRunStatus::Failed;
                    r.finished_at = Some(Utc::now().to_rfc3339());
                    r.error = Some("daemon restarted before the schedule run completed".into());
                    r.finish_reason = Some("host_restarted".into());
                    recovered.push(r.clone());
                }
            }
            let pruned = db::prune_runs(&mut runs);
            if !recovered.is_empty() || !pruned.is_empty() {
                db::write_scope_delta(&db, &project, &config, &recovered, &pruned)?;
            }
            let next = build_next(&config, Utc::now())?;
            state.insert(project, Scope { config, next, runs });
        }
        Ok(Arc::new(Self {
            service,
            projects,
            sessions,
            db,
            shutdown,
            events,
            state: Mutex::new(state),
            write_lock: Mutex::new(()),
            starts: Mutex::new(()),
            queues: Mutex::new(BTreeMap::new()),
        }))
    }

    pub fn start(self: &Arc<Self>) {
        let runtime = self.clone();
        tokio::spawn(async move {
            let mut interval = tokio::time::interval(std::time::Duration::from_secs(1));
            loop {
                tokio::select! {
                    _=runtime.shutdown.cancelled()=>break,
                    _=interval.tick()=> if let Err(error)=runtime.tick(Utc::now()).await {
                        tracing::error!(event="schedule.tick_failed",error=%format!("{error:#}"));
                    }
                }
            }
        });
    }

    pub async fn entry_count(&self) -> usize {
        self.state
            .lock()
            .await
            .values()
            .map(|s| s.config.entries.len())
            .sum()
    }

    pub async fn list(&self, project: &Option<String>) -> Vec<ScheduleEntryStatus> {
        let Some(scope) = self.state.lock().await.get(project).cloned() else {
            return Vec::new();
        };
        let default_model = self.sessions.defaults().0.model;
        let mut out = Vec::new();
        for entry in scope.config.entries {
            let bound_session_id = match &entry.target {
                ScheduleTarget::Session { session_id } => Some(session_id.clone()),
                ScheduleTarget::New { reuse: true, .. } => entry.bound_session_id.clone(),
                _ => None,
            };
            let mut effective_model = entry.model.clone().unwrap_or_else(|| default_model.clone());
            if entry.model.is_none()
                && let Some(id) = &bound_session_id
            {
                if let Ok(id) = SessionId::parse(id.clone()) {
                    if let Ok(snapshot) = self.service.status(&id).await {
                        effective_model = snapshot.record.llm.model;
                    }
                }
            }
            out.push(ScheduleEntryStatus {
                project_id: project.clone(),
                scheduler_enabled: scope.config.enabled,
                next_run_at: scope.next.get(&entry.name).map(DateTime::to_rfc3339),
                active_runs: scope
                    .runs
                    .iter()
                    .filter(|r| {
                        r.name == entry.name
                            && matches!(
                                r.status,
                                ScheduleRunStatus::Queued | ScheduleRunStatus::Running
                            )
                    })
                    .cloned()
                    .collect(),
                recent_runs: scope
                    .runs
                    .iter()
                    .rev()
                    .filter(|r| {
                        r.name == entry.name
                            && !matches!(
                                r.status,
                                ScheduleRunStatus::Queued | ScheduleRunStatus::Running
                            )
                    })
                    .take(10)
                    .cloned()
                    .collect(),
                effective_model,
                bound_session_id,
                entry,
                occurrences: Vec::new(),
            });
        }
        out
    }

    pub async fn list_all(&self) -> Vec<ScheduleEntryStatus> {
        let scopes: Vec<Option<String>> = self.state.lock().await.keys().cloned().collect();
        let mut out = Vec::new();
        for scope in scopes {
            out.extend(self.list(&scope).await);
        }
        out
    }

    pub async fn history_all(&self, name: Option<&str>, limit: usize) -> Vec<ScheduleRun> {
        let mut runs: Vec<ScheduleRun> = self
            .state
            .lock()
            .await
            .values()
            .flat_map(|s| s.runs.iter())
            .filter(|r| name.is_none_or(|n| r.name == n))
            .cloned()
            .collect();
        runs.sort_by(|a, b| b.started_at.cmp(&a.started_at));
        runs.truncate(limit.clamp(1, 200));
        runs
    }

    pub async fn status(
        &self,
        project: &Option<String>,
        name: &str,
    ) -> Result<ScheduleEntryStatus> {
        self.list(project)
            .await
            .into_iter()
            .find(|s| s.entry.name == name)
            .with_context(|| format!("schedule not found: {name}"))
    }

    pub async fn history(
        &self,
        project: &Option<String>,
        name: Option<&str>,
        limit: usize,
    ) -> Vec<ScheduleRun> {
        self.state
            .lock()
            .await
            .get(project)
            .into_iter()
            .flat_map(|s| s.runs.iter())
            .rev()
            .filter(|r| name.is_none_or(|n| r.name == n))
            .take(limit.clamp(1, 100))
            .cloned()
            .collect()
    }

    pub(crate) async fn mutate<F>(&self, project: &Option<String>, update: F) -> Result<()>
    where
        F: FnOnce(&mut ScheduleConfig, &mut Vec<ScheduleRun>) -> Result<()>,
    {
        let p = project
            .as_deref()
            .map(|id| self.projects.get(id))
            .transpose()?;
        let _write = self.write_lock.lock().await;
        let old = self.state.lock().await.get(project).cloned();
        let mut scope = old.clone().unwrap_or(Scope {
            config: ScheduleConfig::default(),
            next: BTreeMap::new(),
            runs: Vec::new(),
        });
        update(&mut scope.config, &mut scope.runs)?;
        validate(&scope.config, p.as_ref())?;
        db::prune_runs(&mut scope.runs);
        // Keep an already calculated cron occurrence across unrelated edits.
        let mut next = build_next(&scope.config, Utc::now())?;
        if let Some(old) = &old {
            for e in &scope.config.entries {
                if e.status == ScheduleStatus::Active
                    && old.config.entries.iter().any(|o| {
                        o.name == e.name && o.when == e.when && o.status == ScheduleStatus::Active
                    })
                {
                    if let Some(at) = old.next.get(&e.name) {
                        next.insert(e.name.clone(), *at);
                    }
                }
            }
        }
        scope.next = next;
        let old_runs = old.map(|s| s.runs).unwrap_or_default();
        let (upserted, deleted) = diff_runs(&old_runs, &scope.runs);
        let db_path = self.db.clone();
        let project_key = project.clone();
        let config_for_db = scope.config.clone();
        tokio::task::spawn_blocking(move || {
            db::write_scope_delta(&db_path, &project_key, &config_for_db, &upserted, &deleted)
        })
        .await
        .context("schedule db task failed")??;
        self.state.lock().await.insert(project.clone(), scope);
        Ok(())
    }

    pub async fn remove_project_config(&self, project: &str) -> Result<()> {
        let _start = self.starts.lock().await;
        let _write = self.write_lock.lock().await;
        let project_key = Some(project.to_string());
        {
            let state = self.state.lock().await;
            ensure!(
                !state
                    .get(&project_key)
                    .is_some_and(|s| s.runs.iter().any(|r| matches!(
                        r.status,
                        ScheduleRunStatus::Queued | ScheduleRunStatus::Running
                    ))),
                "stop project schedule runs before deleting the project"
            );
        }
        let db_path = self.db.clone();
        let delete_key = project_key.clone();
        tokio::task::spawn_blocking(move || db::delete_scope(&db_path, &delete_key))
            .await
            .context("schedule db task failed")??;
        self.state.lock().await.remove(&project_key);
        self.prune_idle_queues().await;
        Ok(())
    }

    async fn take_due(&self, now: DateTime<Utc>) -> Result<Vec<(ScheduleEntry, ScheduleRun)>> {
        let _write = self.write_lock.lock().await;
        let snapshot = self.state.lock().await.clone();
        let mut all = Vec::new();
        let mut changed = Vec::new();
        let mut updated_scopes = Vec::new();
        for (project, scope) in snapshot {
            let mut updated = scope.clone();
            let due = claim_due(&mut updated, &project, now)?;
            if updated.runs.len() != scope.runs.len() {
                db::prune_runs(&mut updated.runs);
                let (upserted, deleted) = diff_runs(&scope.runs, &updated.runs);
                let db_path = self.db.clone();
                let project_key = project.clone();
                let config_for_db = updated.config.clone();
                tokio::task::spawn_blocking(move || {
                    db::write_scope_delta(
                        &db_path,
                        &project_key,
                        &config_for_db,
                        &upserted,
                        &deleted,
                    )
                })
                .await
                .context("schedule db task failed")??;
                all.extend(due);
                changed.push(project.clone());
                updated_scopes.push((project, updated));
            }
        }
        if !updated_scopes.is_empty() {
            let mut state = self.state.lock().await;
            for (project, updated) in updated_scopes {
                state.insert(project, updated);
            }
        }
        for project in changed {
            self.events
                .publish(
                    "schedule.changed",
                    serde_json::json!({"projectId":project,"action":"tick"}),
                )
                .await;
        }
        Ok(all)
    }

    async fn tick(self: &Arc<Self>, now: DateTime<Utc>) -> Result<()> {
        let _start = self.starts.lock().await;
        for (entry, run) in self.take_due(now).await? {
            if let Err(error) = self.dispatch(entry, run, None).await {
                tracing::error!(event="schedule.start_failed",error=%format!("{error:#}"));
            }
        }
        Ok(())
    }

    pub async fn run_now(
        self: &Arc<Self>,
        project: &Option<String>,
        name: &str,
        caller: Option<SessionId>,
    ) -> Result<ScheduleRun> {
        let _start = self.starts.lock().await;
        let mut claimed = None;
        self.mutate(project, |config, runs| {
            let e = config
                .entries
                .iter_mut()
                .find(|e| e.name == name)
                .with_context(|| format!("schedule not found: {name}"))?;
            e.run_count += 1;
            let run = record(project.clone(), name.into(), false, None, Utc::now(), false);
            runs.push(run.clone());
            claimed = Some((e.clone(), run));
            Ok(())
        })
        .await?;
        let (entry, run) = claimed.context("schedule was not claimed")?;
        self.dispatch(entry, run, caller).await
    }

    async fn set_run(&self, run: &ScheduleRun, when: &ScheduleWhen) -> Result<()> {
        let _write = self.write_lock.lock().await;
        let (updated_run, event) = {
            let state = self.state.lock().await;
            let Some(scope) = state.get(&run.project_id) else {
                return Ok(());
            };
            let Some(existing) = scope.runs.iter().find(|r| r.run_id == run.run_id) else {
                return Ok(());
            };
            let mut updated = run.clone();
            updated.name = existing.name.clone(); // an entry can be renamed while running
            let event = serde_json::json!({
                "projectId": updated.project_id,
                "name": updated.name,
                "runId": updated.run_id,
                "status": updated.status,
                "scheduled": updated.scheduled,
                "recurring": matches!(when, ScheduleWhen::Repeat { .. }),
                "sessionId": updated.session_id,
                "turnId": updated.turn_id,
            });
            (updated, event)
        };
        let db_path = self.db.clone();
        let project_key = updated_run.project_id.clone();
        let run_for_db = updated_run.clone();
        tokio::task::spawn_blocking(move || db::upsert_run(&db_path, &project_key, &run_for_db))
            .await
            .context("schedule db task failed")??;
        {
            let mut state = self.state.lock().await;
            if let Some(scope) = state.get_mut(&updated_run.project_id) {
                if let Some(slot) = scope
                    .runs
                    .iter_mut()
                    .find(|r| r.run_id == updated_run.run_id)
                {
                    *slot = updated_run;
                }
                db::prune_runs(&mut scope.runs);
            }
        }
        self.events.publish("schedule.run_recorded", event).await;
        Ok(())
    }

    async fn prune_idle_queues(&self) {
        self.queues
            .lock()
            .await
            .retain(|_, queue| Arc::strong_count(queue) > 1);
    }

    async fn resolve_session(
        &self,
        project: &Option<String>,
        entry: &ScheduleEntry,
    ) -> Result<SessionId> {
        if let ScheduleTarget::Session { session_id } = &entry.target {
            let id = SessionId::parse(session_id.clone()).map_err(anyhow::Error::msg)?;
            self.service.load(&id).await?;
            self.service.ensure_active(&id).await?;
            return Ok(id);
        }
        let ScheduleTarget::New { reuse, title } = &entry.target else {
            unreachable!()
        };
        if *reuse {
            if let Some(bound) = &entry.bound_session_id {
                if let Ok(id) = SessionId::parse(bound.clone()) {
                    match self.service.load(&id).await {
                        Ok(_) => match self.service.ensure_active(&id).await {
                            Ok(()) => return Ok(id),
                            Err(SessionServiceError::SessionArchived(_)) => {}
                            Err(e) => return Err(e.into()),
                        },
                        Err(SessionServiceError::SessionNotFound(_)) => {}
                        Err(e) => return Err(e.into()),
                    }
                }
            }
        }
        let base = title
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or(&entry.name);
        let title = if *reuse {
            base.into()
        } else {
            let now = Local::now();
            format!(
                "第 {} 次 · {} · {:02}-{:02}",
                entry.run_count,
                base,
                now.month(),
                now.day()
            )
        };
        let origin_account_id = if entry.origin_account_id.is_some() {
            entry.origin_account_id.clone()
        } else if let Some(source) = &entry.source_session_id {
            if let Ok(source_id) = SessionId::parse(source.clone()) {
                self.service
                    .status(&source_id)
                    .await
                    .ok()
                    .and_then(|s| s.record.info.origin_account_id)
            } else {
                None
            }
        } else {
            None
        };
        let id = self
            .sessions
            .create(HostSessionOptions {
                title: Some(title),
                cwd: entry.cwd.clone(),
                project_id: project.clone(),
                section_id: entry.section_id.clone(),
                mode: entry.policy,
                model: entry.model.clone(),
                reasoning: entry.reasoning.clone(),
                origin_account_id,
                ..Default::default()
            })
            .await?;
        if *reuse {
            self.mutate(project, |config, _| {
                if let Some(e) = config.entries.iter_mut().find(|e| e.name == entry.name) {
                    e.bound_session_id = Some(id.to_string());
                }
                Ok(())
            })
            .await?;
        }
        Ok(id)
    }

    async fn dispatch(
        self: &Arc<Self>,
        entry: ScheduleEntry,
        mut run: ScheduleRun,
        caller: Option<SessionId>,
    ) -> Result<ScheduleRun> {
        let session = self.resolve_session(&run.project_id, &entry).await;
        let session = match session {
            Ok(id) => id,
            Err(error) => {
                let invalid = error
                    .downcast_ref::<SessionServiceError>()
                    .is_some_and(|e| {
                        matches!(
                            e,
                            SessionServiceError::SessionNotFound(_)
                                | SessionServiceError::SessionArchived(_)
                        )
                    });
                if invalid && matches!(entry.target, ScheduleTarget::Session { .. }) {
                    run.status = ScheduleRunStatus::Skipped;
                    self.mutate(&run.project_id, |config, _| {
                        if let Some(e) = config.entries.iter_mut().find(|e| e.name == entry.name) {
                            e.status = ScheduleStatus::Blocked;
                            e.ended_reason = None;
                        }
                        Ok(())
                    })
                    .await?;
                } else {
                    run.status = ScheduleRunStatus::Failed;
                }
                run.error = Some(format!("{error:#}"));
                run.finish_reason = Some(
                    if invalid {
                        "target_unavailable"
                    } else {
                        "failed"
                    }
                    .into(),
                );
                run.finished_at = Some(Utc::now().to_rfc3339());
                self.set_run(&run, &entry.when).await?;
                return Ok(run);
            }
        };
        run.session_id = Some(session.to_string());
        self.set_run(&run, &entry.when).await?;
        let queue = self
            .queues
            .lock()
            .await
            .entry(session.to_string())
            .or_insert_with(|| Arc::new(Mutex::new(())))
            .clone();
        let returned = run.clone();
        let runtime = self.clone();
        tokio::spawn(async move {
            runtime.execute(entry, run, session, queue, caller).await;
        });
        Ok(returned)
    }

    async fn execute(
        self: Arc<Self>,
        entry: ScheduleEntry,
        mut run: ScheduleRun,
        id: SessionId,
        queue: Arc<Mutex<()>>,
        caller: Option<SessionId>,
    ) {
        let result=async {
            let _queue=tokio::select!{_=self.shutdown.cancelled()=>bail!("schedule runtime is shutting down"),g=queue.lock()=>g};
            // Deleting a queued entry also cancels its not-yet-started delivery.
            ensure!(self.state.lock().await.get(&run.project_id).is_some_and(|s|s.runs.iter().any(|r|r.run_id==run.run_id)),"schedule was deleted");
            self.service.ensure_active(&id).await?;
            let endpoint=EndpointId::new();
            let mut events=self.service.watch(&id).await?.events;
            let turn=loop {
                ensure!(self.state.lock().await.get(&run.project_id).is_some_and(|s|s.runs.iter().any(|r|r.run_id==run.run_id)),"schedule was deleted");
                match self.service.prompt_when_idle(&id,endpoint.clone(),dwo_context::MessageContent::text(entry.prompt.clone()), SessionUpdate {
                    model: entry.model.clone(), reasoning: entry.reasoning.clone().map(Some), mode: entry.policy,
                    title: None, persistent: None, regenerate_title: None,
                }).await {
                    Ok(accepted)=>break accepted.turn_id,
                    Err(SessionServiceError::SessionBusy(_))=>{},
                    Err(e)=>return Err(e.into()),
                }
                tokio::select! {
                    _=self.shutdown.cancelled()=>bail!("schedule runtime is shutting down"),
                    event=events.recv()=> {if event.is_none(){bail!("session event stream closed while schedule waited for idle");}}
                }
            };
            run.turn_id = Some(turn.to_string());
            run.status = ScheduleRunStatus::Running;
            self.set_run(&run, &entry.when).await?;
            let timeout=self.state.lock().await.get(&run.project_id).map(|s|s.config.timeout_seconds).unwrap_or(900);
            let timer=tokio::time::sleep(std::time::Duration::from_secs(timeout));tokio::pin!(timer);
            loop {
                tokio::select! {
                    _=self.shutdown.cancelled()=> {let _=self.service.cancel(&id,Some(turn.clone())).await;run.status=ScheduleRunStatus::Cancelled;return Ok(());}
                    _=&mut timer=> {let _=self.service.cancel(&id,Some(turn.clone())).await;run.finish_reason=Some("timeout".into());bail!("schedule exceeded its {timeout} second timeout");}
                    event=events.recv()=> {
                        let event=event.context("session event stream closed before schedule turn finished")?;
                        match Arc::unwrap_or_clone(event).payload {
                            SessionEventPayload::AssistantCompleted{turn_id,content,..} if turn_id==turn=>run.response=content,
                            SessionEventPayload::PermissionRequested{turn_id,permission} if turn_id==turn=>{self.service.respond_permission(&id,endpoint.clone(),permission.request_id,ConfirmationDecision{allowed:false,reason:Some("unattended schedule cannot confirm tools".into())}).await?;}
                            SessionEventPayload::TurnCompleted{turn_id} if turn_id==turn=>{run.status=ScheduleRunStatus::Completed;return Ok(());}
                            SessionEventPayload::TurnCancelled{turn_id} if turn_id==turn=>{run.status=ScheduleRunStatus::Cancelled;return Ok(());}
                            SessionEventPayload::TurnFailed{turn_id,error,..} if turn_id==turn=>bail!(error),
                            _=>{}
                        }
                    }
                }
            }
        }.await;
        if let Err(error) = result {
            let unavailable = error
                .downcast_ref::<SessionServiceError>()
                .is_some_and(|e| {
                    matches!(
                        e,
                        SessionServiceError::SessionNotFound(_)
                            | SessionServiceError::SessionArchived(_)
                    )
                });
            if unavailable && matches!(entry.target, ScheduleTarget::Session { .. }) {
                run.status = ScheduleRunStatus::Skipped;
                run.finish_reason = Some("target_unavailable".into());
                if let Err(error) = self
                    .mutate(&run.project_id, |config, _| {
                        if let Some(e) = config.entries.iter_mut().find(|e| e.name == run.name) {
                            e.status = ScheduleStatus::Blocked;
                            e.ended_reason = None;
                        }
                        Ok(())
                    })
                    .await
                {
                    tracing::error!(event="schedule.block_failed",error=%error);
                }
            } else {
                run.status = if self.shutdown.is_cancelled() {
                    ScheduleRunStatus::Cancelled
                } else {
                    ScheduleRunStatus::Failed
                };
            }
            run.error = Some(format!("{error:#}"));
        }
        run.finished_at = Some(Utc::now().to_rfc3339());
        if run.finish_reason.is_none() {
            run.finish_reason = serde_json::to_value(run.status)
                .ok()
                .and_then(|v| v.as_str().map(str::to_owned));
        }
        run.response = answer_preview(&run.response);
        if let Err(error) = self.set_run(&run, &entry.when).await {
            tracing::error!(event="schedule.history_write_failed",error=%error);
        }
        if let Some(caller) = caller {
            let notification = format!(
                "<schedule_result>\n{}\n</schedule_result>",
                serde_json::json!({"run_id":run.run_id,"project_id":run.project_id,"name":run.name,"session_id":run.session_id,"turn_id":run.turn_id,"status":run.status,"content":run.response,"error":run.error,"finish_reason":run.finish_reason})
            );
            if let Err(error) = self
                .service
                .prompt_internal(&caller, dwo_context::MessageContent::text(notification))
                .await
            {
                tracing::error!(event="schedule.result_delivery_failed",error=%error);
            }
        }
        let mut queues = self.queues.lock().await;
        if queues
            .get(id.as_str())
            .is_some_and(|entry| Arc::ptr_eq(entry, &queue) && Arc::strong_count(entry) == 2)
        {
            queues.remove(id.as_str());
        }
    }
}

fn diff_runs(old: &[ScheduleRun], new: &[ScheduleRun]) -> (Vec<ScheduleRun>, Vec<String>) {
    let old_map: BTreeMap<&str, &ScheduleRun> =
        old.iter().map(|run| (run.run_id.as_str(), run)).collect();
    let new_ids: std::collections::BTreeSet<&str> =
        new.iter().map(|run| run.run_id.as_str()).collect();
    let upserted = new
        .iter()
        .filter(|run| old_map.get(run.run_id.as_str()).copied() != Some(*run))
        .cloned()
        .collect();
    let deleted = old
        .iter()
        .filter(|run| !new_ids.contains(run.run_id.as_str()))
        .map(|run| run.run_id.clone())
        .collect();
    (upserted, deleted)
}

fn answer_preview(content: &str) -> String {
    let normalized = content.split_whitespace().collect::<Vec<_>>().join(" ");
    let truncated = normalized.chars().count() > 100;
    let mut preview = normalized
        .chars()
        .take(if truncated { 97 } else { 100 })
        .collect::<String>();
    if truncated {
        preview.push_str("...");
    }
    preview
}

#[cfg(test)]
mod tests {
    use super::*;
    fn entry(at: DateTime<Utc>) -> ScheduleEntry {
        serde_json::from_value(serde_json::json!({"name":"回看","prompt":"原样提示词","when":{"type":"once","at":at.to_rfc3339()},"target":{"type":"new","reuse":true}})).unwrap()
    }
    fn scope(e: ScheduleEntry, now: DateTime<Utc>) -> Scope {
        let config = ScheduleConfig {
            enabled: true,
            entries: vec![e],
            ..Default::default()
        };
        Scope {
            next: build_next(&config, now).unwrap(),
            config,
            runs: Vec::new(),
        }
    }
    #[test]
    fn next_fire_respects_status_and_once_future() {
        let now = Utc::now();
        let mut e = entry(now + chrono::Duration::hours(1));
        assert_eq!(
            next_fire_at(&e, now).unwrap(),
            Some(now + chrono::Duration::hours(1))
        );
        assert_eq!(
            next_fire_at(&e, now + chrono::Duration::hours(2)).unwrap(),
            None
        );
        e.when = ScheduleWhen::Repeat {
            cron: "*/5 * * * *".into(),
            timezone: "UTC".into(),
        };
        assert!(next_fire_at(&e, now).unwrap().unwrap() > now);
        for status in [
            ScheduleStatus::Paused,
            ScheduleStatus::Blocked,
            ScheduleStatus::Ended,
        ] {
            e.status = status;
            assert!(next_fire_at(&e, now).unwrap().is_none());
        }
    }
    #[test]
    fn once_claims_exactly_once_and_lateness_boundary_is_inclusive() {
        let now = Utc::now();
        for delay in [chrono::Duration::hours(2), chrono::Duration::hours(24)] {
            let mut s = scope(entry(now - delay), now);
            let due = claim_due(&mut s, &None, now).unwrap();
            assert_eq!(due.len(), 1);
            assert!(due[0].1.late);
            assert_eq!(due[0].0.prompt, "原样提示词");
            assert_eq!(
                s.config.entries[0].ended_reason,
                Some(ScheduleEndedReason::Fired)
            );
            assert!(claim_due(&mut s, &None, now).unwrap().is_empty());
        }
        let mut s = scope(entry(now - chrono::Duration::hours(25)), now);
        assert!(claim_due(&mut s, &None, now).unwrap().is_empty());
        assert_eq!(s.runs[0].status, ScheduleRunStatus::Missed);
        assert!(s.runs[0].fired_at.is_none());
        assert_eq!(
            s.config.entries[0].ended_reason,
            Some(ScheduleEndedReason::Missed)
        );
    }
    #[test]
    fn normal_tick_and_manual_run_do_not_consume_each_other() {
        let now = Utc::now();
        let at = now + chrono::Duration::minutes(5);
        let mut s = scope(entry(at), now);
        s.runs
            .push(record(None, "回看".into(), false, None, now, false));
        assert!(claim_due(&mut s, &None, now).unwrap().is_empty());
        let due = claim_due(&mut s, &None, at).unwrap();
        assert_eq!(due.len(), 1);
        assert!(!due[0].1.late);
        assert!(claim_due(&mut s, &None, at).unwrap().is_empty());
    }
    #[test]
    fn repeat_missed_occurrences_are_skipped_and_paused_once_is_not_claimed() {
        let now = Utc::now();
        let mut e = entry(now - chrono::Duration::days(3));
        e.status = ScheduleStatus::Paused;
        let mut s = scope(e, now);
        assert!(claim_due(&mut s, &None, now).unwrap().is_empty());
        s.config.entries[0].status = ScheduleStatus::Active;
        s.config.entries[0].when = ScheduleWhen::Repeat {
            cron: "0 9 * * *".into(),
            timezone: "UTC".into(),
        };
        s.next = build_next(&s.config, now).unwrap();
        assert!(claim_due(&mut s, &None, now).unwrap().is_empty());
    }

    #[tokio::test]
    async fn targets_reuse_heal_and_block_without_retry() {
        let root = tempfile::tempdir().unwrap();
        let host = crate::Host::build(
            crate::host::tests::write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let runtime = &host.schedule;
        let mut e = entry(Utc::now() + chrono::Duration::hours(1));
        runtime
            .mutate(&None, |c, _| {
                c.enabled = true;
                c.entries.push(e.clone());
                Ok(())
            })
            .await
            .unwrap();
        let first = runtime.resolve_session(&None, &e).await.unwrap();
        e = runtime.status(&None, &e.name).await.unwrap().entry;
        assert_eq!(runtime.resolve_session(&None, &e).await.unwrap(), first);
        host.archive_session(&first).await.unwrap();
        let healed = runtime.resolve_session(&None, &e).await.unwrap();
        assert_ne!(healed, first);
        e.target = ScheduleTarget::New {
            reuse: false,
            title: None,
        };
        assert_ne!(
            runtime.resolve_session(&None, &e).await.unwrap(),
            runtime.resolve_session(&None, &e).await.unwrap()
        );
        e.target = ScheduleTarget::Session {
            session_id: first.to_string(),
        };
        runtime
            .mutate(&None, |c, _| {
                c.entries[0] = e;
                Ok(())
            })
            .await
            .unwrap();
        let run = runtime.run_now(&None, "回看", None).await.unwrap();
        assert_eq!(run.status, ScheduleRunStatus::Skipped);
        assert_eq!(
            runtime.status(&None, "回看").await.unwrap().entry.status,
            ScheduleStatus::Blocked
        );
        host.shutdown().await;
    }

    #[tokio::test]
    async fn manual_failure_and_session_notice_identify_the_same_turn() {
        check_run_notifications(false).await;
    }

    #[tokio::test]
    async fn recurring_start_identifies_the_scheduled_run_and_session() {
        check_run_notifications(true).await;
    }

    async fn check_run_notifications(scheduled: bool) {
        use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(async move {
            while let Ok((mut stream, _)) = listener.accept().await {
                // Drain the whole prompt before closing, even if it spans
                // multiple TCP packets. Otherwise Windows can reset the socket.
                let mut reader = BufReader::new(&mut stream);
                let mut headers = String::new();
                while !headers.ends_with("\r\n\r\n") {
                    assert_ne!(reader.read_line(&mut headers).await.unwrap(), 0);
                }
                let size = headers
                    .lines()
                    .filter_map(|line| line.split_once(':'))
                    .find(|(key, _)| key.eq_ignore_ascii_case("content-length"))
                    .unwrap()
                    .1
                    .trim()
                    .parse::<usize>()
                    .unwrap();
                reader.read_exact(&mut vec![0; size]).await.unwrap();
                let body = r#"{"error":{"message":"model access denied"}}"#;
                let response = format!(
                    "HTTP/1.1 403 Forbidden\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(response.as_bytes()).await;
            }
        });
        let root = tempfile::tempdir().unwrap();
        let host = crate::Host::build(
            crate::host::tests::write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        host.handle_request(
            "test-client",
            "configure-local-provider",
            "provider.set",
            serde_json::json!({"id":"deepseek","baseUrl":url,"apiKey":"test-key"}),
        )
        .await
        .unwrap();
        let runtime = &host.schedule;
        runtime
            .mutate(&None, |c, _| {
                c.enabled = true;
                let mut task = entry(Utc::now());
                task.when = ScheduleWhen::Repeat {
                    cron: "0 9 * * *".into(),
                    timezone: "UTC".into(),
                };
                c.entries.push(task);
                Ok(())
            })
            .await
            .unwrap();
        let mut events = runtime.events.subscribe();
        let run = if scheduled {
            let mut due = runtime
                .take_due(Utc::now() + chrono::Duration::days(1))
                .await
                .unwrap();
            let (task, run) = due.pop().unwrap();
            runtime.dispatch(task, run, None).await.unwrap()
        } else {
            runtime.run_now(&None, "回看", None).await.unwrap()
        };
        assert_eq!(run.status, ScheduleRunStatus::Queued);
        let mut statuses = Vec::new();
        let mut turn = None;
        let mut notice = None;
        tokio::time::timeout(std::time::Duration::from_secs(10), async {
            while turn.is_none() || notice.is_none() {
                let event = events.recv().await.unwrap();
                let p = &event.params;
                if event.event == "schedule.run_recorded" && p["runId"] == run.run_id {
                    assert_eq!(p["scheduled"], scheduled);
                    assert_eq!(p["recurring"], true);
                    assert_eq!(p["sessionId"].as_str(), run.session_id.as_deref());
                    let status = p["status"].as_str().unwrap();
                    statuses.push(status.to_owned());
                    if status == "running" {
                        assert!(p["turnId"].is_string());
                    }
                    if status == "failed" {
                        turn = p["turnId"].as_str().map(str::to_owned);
                    }
                }
                if event.event == "session.notified" && p["kind"] == "failed" {
                    notice = p["turnId"].as_str().map(str::to_owned);
                }
            }
        })
        .await
        .unwrap();
        assert_eq!(statuses, ["queued", "running", "failed"]);
        assert_eq!(turn, notice);
        let history = runtime.history(&None, None, 1).await;
        assert_eq!(history[0].turn_id, turn);
        assert!(history[0].error.as_deref().unwrap().contains("403"));
        host.shutdown().await;
        server.abort();
    }

    #[tokio::test]
    async fn one_shot_claim_is_durable_and_manual_run_keeps_plan() {
        let root = tempfile::tempdir().unwrap();
        let host = crate::Host::build(
            crate::host::tests::write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let runtime = &host.schedule;
        let mut e = entry(Utc::now() + chrono::Duration::hours(1));
        // Missing target records a skipped manual run without contacting a model.
        e.target = ScheduleTarget::Session {
            session_id: "session-missing".into(),
        };
        runtime
            .mutate(&None, |c, _| {
                c.enabled = true;
                c.entries.push(e);
                Ok(())
            })
            .await
            .unwrap();
        runtime.run_now(&None, "回看", None).await.unwrap();
        runtime
            .mutate(&None, |c, _| {
                c.entries[0].status = ScheduleStatus::Active;
                Ok(())
            })
            .await
            .unwrap();
        let at = match runtime.status(&None, "回看").await.unwrap().entry.when {
            ScheduleWhen::Once { at } => at,
            _ => unreachable!(),
        };
        let due = runtime.take_due(at).await.unwrap();
        assert_eq!(due.len(), 1);
        assert!(runtime.take_due(at).await.unwrap().is_empty());
        let stored = db::read_config(&runtime.db, &None).unwrap().unwrap();
        assert_eq!(
            stored.entries[0].ended_reason,
            Some(ScheduleEndedReason::Fired)
        );
        assert_eq!(db::read_runs(&runtime.db, &None).unwrap().len(), 2);
        host.shutdown().await;
    }
}
