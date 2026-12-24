use crate::*;

pub(crate) async fn run_schedule(command: ScheduleCommand) -> Result<()> {
    let write_json = |value: &Value| -> Result<()> {
        output::line(format_args!("{}", serde_json::to_string_pretty(value)?))?;
        Ok(())
    };
    match command {
        ScheduleCommand::List {
            json,
            all,
            project,
            global,
        } => {
            let (project_id, work) = schedule_scope(project, global).await?;
            if all {
                let mut entries: Vec<(String, ScheduleEntryStatus)> = Vec::new();
                for (label, id) in schedule_scopes().await? {
                    let value = ipc::request(
                        "schedule.list",
                        json!({"global": id.is_none(), "projectId": id}),
                    )
                    .await?;
                    let statuses: Vec<ScheduleEntryStatus> = serde_json::from_value(value)?;
                    entries.extend(statuses.into_iter().map(|status| (label.clone(), status)));
                }
                if json {
                    let value = serde_json::to_value(
                        entries.iter().map(|(_, status)| status).collect::<Vec<_>>(),
                    )?;
                    write_json(&value)?;
                } else {
                    render::write_schedule_list_all(&entries)?;
                }
            } else {
                let value = ipc::request(
                    "schedule.list",
                    json!({"global": work, "projectId": project_id}),
                )
                .await?;
                if json {
                    write_json(&value)?;
                } else {
                    let jobs: Vec<ScheduleEntryStatus> = serde_json::from_value(value)?;
                    render::write_schedule_list(&jobs)?;
                }
            }
        }
        ScheduleCommand::Status {
            job,
            json,
            project,
            global,
        } => {
            let (project_id, work) = resolve_schedule_job_scope(project, global, &job).await?;
            let value = ipc::request(
                "schedule.get",
                json!({"global": work, "projectId": project_id, "name": job}),
            )
            .await?;
            if json {
                write_json(&value)?;
            } else {
                let status: ScheduleEntryStatus = serde_json::from_value(value)?;
                render::write_schedule_status(&status)?;
            }
        }
        ScheduleCommand::Add {
            name,
            r#in,
            at,
            cron,
            timezone,
            prompt,
            to,
            session_title,
            policy,
            section,
            project,
            global,
            model,
            reasoning,
            cwd,
            disabled,
            json,
        } => {
            let target = schedule_target(
                to.as_deref(),
                std::env::var("DWO_SESSION_ID").ok().as_deref(),
                session_title.clone(),
            )?;
            if matches!(target, ScheduleTarget::Session { .. }) {
                anyhow::ensure!(
                    project.is_none()
                        && section.is_none()
                        && cwd.is_none()
                        && session_title.is_none(),
                    "session target does not allow --project/--section/--cwd/--session-title"
                );
            }
            let when = parse_schedule_when(
                r#in.as_deref(),
                at.as_deref(),
                cron.as_deref(),
                &timezone,
                chrono::Utc::now(),
            )?;
            let (project_id, work) = schedule_scope(project, global).await?;
            let section_id = match &section {
                None => None,
                Some(section) => {
                    let project_id = project_id
                        .as_deref()
                        .context("--section requires --project")?;
                    Some(resolve_section_id(project_id, section).await?)
                }
            };
            let entry: ScheduleEntry = serde_json::from_value(json!({
                "name":name,"prompt":prompt,"when":when,"target":target,
                "status":if disabled {ScheduleStatus::Paused}else{ScheduleStatus::Active},
                "cwd":cwd,"sectionId":section_id,"model":model,"reasoning":reasoning,
                "policy":policy.map(|p|SessionMode::parse(&p).map_err(anyhow::Error::msg)).transpose()?
            }))?;
            let value = ipc::request(
                "schedule.add",
                json!({"global": work, "projectId": project_id, "entry": entry}),
            )
            .await?;
            if json {
                write_json(&value)?;
            } else {
                let status: ScheduleEntryStatus = serde_json::from_value(value)?;
                output::line(format_args!("Added schedule {}", status.entry.name))?;
            }
        }
        ScheduleCommand::Resume {
            job,
            all,
            project,
            global,
        } => {
            let (project_id, work) = match job.as_deref() {
                Some(job) if !all => resolve_schedule_job_scope(project, global, job).await?,
                _ => schedule_scope(project, global).await?,
            };
            set_schedule_enabled(project_id.as_deref(), work, job, all, true).await?;
        }
        ScheduleCommand::Pause {
            job,
            all,
            project,
            global,
        } => {
            let (project_id, work) = match job.as_deref() {
                Some(job) if !all => resolve_schedule_job_scope(project, global, job).await?,
                _ => schedule_scope(project, global).await?,
            };
            set_schedule_enabled(project_id.as_deref(), work, job, all, false).await?;
        }
        ScheduleCommand::Delete {
            job,
            all,
            yes,
            project,
            global,
        } => {
            let (project_id, work) = match job.as_deref() {
                Some(job) if !all => resolve_schedule_job_scope(project, global, job).await?,
                _ => schedule_scope(project, global).await?,
            };
            anyhow::ensure!(!all || yes, "schedule delete --all requires --yes");
            ipc::request(
                "schedule.del",
                json!({"global": work, "projectId": project_id, "name": job, "all": all}),
            )
            .await?;
            output::line(format_args!(
                "Removed schedule {}",
                if all {
                    "entries".to_string()
                } else {
                    job.unwrap()
                }
            ))?;
        }
        ScheduleCommand::Run {
            job,
            json,
            project,
            global,
        } => {
            let (project_id, work) = resolve_schedule_job_scope(project, global, &job).await?;
            let value = ipc::request(
                "schedule.run",
                json!({
                    "projectId": project_id,
                    "name": job,
                    "global": work
                }),
            )
            .await?;
            if json {
                write_json(&value)?;
            } else {
                let record: ScheduleRun = serde_json::from_value(value)?;
                output::line(format_args!(
                    "Started schedule {}  run={}  session={}  turn={}",
                    record.name,
                    record.run_id,
                    record.session_id.as_deref().unwrap_or("-"),
                    record.turn_id.as_deref().unwrap_or("-")
                ))?;
            }
        }
        ScheduleCommand::History {
            job,
            limit,
            json,
            project,
            global,
        } => {
            let (project_id, work) = resolve_schedule_job_scope(project, global, &job).await?;
            let value = ipc::request(
                "schedule.run.list",
                json!({"projectId": project_id, "global": work, "name": job, "limit": limit}),
            )
            .await?;
            if json {
                write_json(&value)?;
            } else {
                render::write_value(&value)?;
            }
        }
    }
    Ok(())
}

pub(crate) fn schedule_target(
    to: Option<&str>,
    caller: Option<&str>,
    title: Option<String>,
) -> Result<ScheduleTarget> {
    match to {
        Some("new")=>Ok(ScheduleTarget::New{reuse:true,title}),
        Some("new-each")=>Ok(ScheduleTarget::New{reuse:false,title}),
        Some("self")|None=>Ok(ScheduleTarget::Session{session_id:caller.context("--to self requires an agent session; external shells must explicitly pass --to")?.to_owned()}),
        Some(id) => {
            anyhow::ensure!(
                !id.is_empty()
                    && id
                        .chars()
                        .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_')),
                "invalid SessionId"
            );
            Ok(ScheduleTarget::Session {
                session_id: id.to_owned(),
            })
        }
    }
}

pub(crate) fn parse_schedule_when(
    relative: Option<&str>,
    absolute: Option<&str>,
    cron: Option<&str>,
    timezone: &str,
    now: chrono::DateTime<chrono::Utc>,
) -> Result<ScheduleWhen> {
    use chrono::{DateTime, Local, NaiveDateTime, TimeZone, Utc};
    anyhow::ensure!(
        [relative.is_some(), absolute.is_some(), cron.is_some()]
            .into_iter()
            .filter(|b| *b)
            .count()
            == 1,
        "give exactly one of --in/--at/--cron"
    );
    if let Some(value) = relative {
        let unit = value
            .chars()
            .last()
            .context("--in requires a positive duration with s/m/h/d")?;
        let amount = value
            .strip_suffix(unit)
            .unwrap_or_default()
            .parse::<i64>()
            .context("--in requires a positive duration with s/m/h/d")?;
        anyhow::ensure!(amount > 0, "--in must be positive");
        let multiplier = match unit {
            's' => 1,
            'm' => 60,
            'h' => 3600,
            'd' => 86400,
            _ => bail!("--in supports s/m/h/d"),
        };
        let seconds = amount
            .checked_mul(multiplier)
            .context("--in duration overflow")?;
        let delta = chrono::Duration::try_seconds(seconds).context("--in duration overflow")?;
        return Ok(ScheduleWhen::Once {
            at: now
                .checked_add_signed(delta)
                .context("--in time overflow")?,
        });
    }
    if let Some(value) = absolute {
        let at = if let Ok(at) = DateTime::parse_from_rfc3339(value) {
            at.with_timezone(&Utc)
        } else {
            let naive = [
                "%Y-%m-%d %H:%M",
                "%Y-%m-%d %H:%M:%S",
                "%Y-%m-%dT%H:%M",
                "%Y-%m-%dT%H:%M:%S",
            ]
            .into_iter()
            .find_map(|f| NaiveDateTime::parse_from_str(value, f).ok())
            .context("invalid --at time")?;
            let at = if timezone == "local" {
                Local
                    .from_local_datetime(&naive)
                    .single()
                    .context(
                        "--at is ambiguous or nonexistent in local timezone; supply an explicit offset",
                    )?
                    .with_timezone(&Utc)
            } else if timezone.eq_ignore_ascii_case("utc")
                || timezone.eq_ignore_ascii_case("etc/utc")
                || timezone.eq_ignore_ascii_case("gmt")
                || timezone == "Z"
            {
                naive.and_utc()
            } else if let Some(offset) = parse_fixed_offset(timezone) {
                offset
                    .from_local_datetime(&naive)
                    .single()
                    .context("--at is ambiguous or nonexistent; supply an explicit offset")?
                    .with_timezone(&Utc)
            } else {
                bail!(
                    "--at with named timezone '{timezone}' requires an explicit RFC3339 offset \
                     (e.g. 2026-11-20T09:00:00+08:00) or UTC/local/+HH:MM"
                );
            };
            at
        };
        anyhow::ensure!(at > now, "--at time is in the past");
        return Ok(ScheduleWhen::Once { at });
    }
    let cron = cron.unwrap();
    anyhow::ensure!(
        cron.split_whitespace().count() == 5,
        "schedule cron must use five fields: minute hour day month weekday"
    );
    Ok(ScheduleWhen::Repeat {
        cron: cron.into(),
        timezone: timezone.into(),
    })
}

pub(crate) fn parse_fixed_offset(value: &str) -> Option<chrono::FixedOffset> {
    let raw = value
        .strip_prefix("UTC")
        .or_else(|| value.strip_prefix("utc"))
        .unwrap_or(value);
    let sign = match raw.as_bytes().first()? {
        b'+' => 1,
        b'-' => -1,
        _ => return None,
    };
    let rest = &raw[1..];
    let (hours, minutes) = if let Some((h, m)) = rest.split_once(':') {
        (h.parse::<i32>().ok()?, m.parse::<i32>().ok()?)
    } else if rest.len() <= 2 {
        (rest.parse::<i32>().ok()?, 0)
    } else {
        return None;
    };
    if !(0..=23).contains(&hours) || !(0..=59).contains(&minutes) {
        return None;
    }
    chrono::FixedOffset::east_opt(sign * (hours * 3600 + minutes * 60))
}

/// `--project` 的解析：先按 id 认，再按名字认（重名时要求传 id）。
pub(crate) async fn resolve_project_id(project: &str) -> Result<String> {
    let value = ipc::request("project.list", json!({})).await?;
    let projects: Vec<Value> = serde_json::from_value(value)?;
    if projects
        .iter()
        .any(|item| item["id"].as_str() == Some(project))
    {
        return Ok(project.to_string());
    }
    let matches = projects
        .iter()
        .filter(|item| item["name"].as_str() == Some(project))
        .collect::<Vec<_>>();
    match matches.as_slice() {
        [single] => Ok(single["id"].as_str().unwrap_or_default().to_string()),
        [] => bail!("unknown project: {project}"),
        _ => bail!("multiple projects named {project}, use the project id instead"),
    }
}

/// 解析 schedule 的作用域：`--project <name|id>` / `--global` / 跟随调用方。
pub(crate) async fn schedule_scope(
    project: Option<String>,
    global: bool,
) -> Result<(Option<String>, bool)> {
    match (project, global) {
        (Some(project), false) => Ok((Some(resolve_project_id(&project).await?), false)),
        (None, true) => Ok((None, true)),
        (None, false) => Ok((None, false)),
        (Some(_), true) => bail!("--project and --global cannot be combined"),
    }
}

/// `--section` 的解析：分区必须属于给定的项目（先按 id 认，再按名字认）。
pub(crate) async fn resolve_section_id(project_id: &str, section: &str) -> Result<String> {
    let value = ipc::request("project.get", json!({"projectId": project_id}))
        .await
        .with_context(|| format!("load project {project_id}"))?;
    let sections = value["sections"].as_array().cloned().unwrap_or_default();
    if sections
        .iter()
        .any(|item| item["id"].as_str() == Some(section))
    {
        return Ok(section.to_string());
    }
    let matches = sections
        .iter()
        .filter(|item| item["name"].as_str() == Some(section))
        .collect::<Vec<_>>();
    match matches.as_slice() {
        [single] => Ok(single["id"].as_str().unwrap_or_default().to_string()),
        [] => bail!("project has no section named {section}"),
        _ => bail!("multiple sections named {section}, use the section id instead"),
    }
}

/// `list --all` 要遍历的 scope：`global` + 每个项目。
pub(crate) async fn schedule_scopes() -> Result<Vec<(String, Option<String>)>> {
    let value = ipc::request("project.list", json!({})).await?;
    let projects: Vec<Value> = serde_json::from_value(value)?;
    let mut scopes: Vec<(String, Option<String>)> = vec![("global".to_string(), None)];
    for project in projects {
        let id = project["id"].as_str().unwrap_or_default().to_string();
        let name = project["name"]
            .as_str()
            .map(str::to_string)
            .unwrap_or_else(|| id.clone());
        scopes.push((name, Some(id)));
    }
    Ok(scopes)
}

/// Resolve a job by name across every scope when the caller did not pass a scope.
pub(crate) async fn resolve_schedule_job_scope(
    project: Option<String>,
    global: bool,
    job: &str,
) -> Result<(Option<String>, bool)> {
    if project.is_some() || global {
        return schedule_scope(project, global).await;
    }
    let mut matches = Vec::new();
    for (label, project_id) in schedule_scopes().await? {
        let value = ipc::request(
            "schedule.list",
            json!({"global": project_id.is_none(), "projectId": &project_id}),
        )
        .await?;
        let statuses: Vec<ScheduleEntryStatus> = serde_json::from_value(value)?;
        if statuses.iter().any(|status| status.entry.name == job) {
            matches.push((label, project_id));
        }
    }
    pick_schedule_job_scope(job, matches)
}

pub(crate) fn pick_schedule_job_scope(
    job: &str,
    matches: Vec<(String, Option<String>)>,
) -> Result<(Option<String>, bool)> {
    match matches.as_slice() {
        [] => bail!("schedule job not found: {job}"),
        [(_, project_id)] => Ok((project_id.clone(), project_id.is_none())),
        _ => {
            let scopes = matches
                .iter()
                .map(|(label, _)| label.as_str())
                .collect::<Vec<_>>()
                .join(", ");
            bail!(
                "multiple schedule jobs named {job}: {scopes}; use --project <name|id> or --global"
            )
        }
    }
}

pub(crate) async fn set_schedule_enabled(
    project_id: Option<&str>,
    work: bool,
    job: Option<String>,
    all: bool,
    enabled: bool,
) -> Result<()> {
    let status = if enabled { "active" } else { "paused" };
    ipc::request(
        "schedule.set",
        json!({"global": work, "projectId": project_id, "name": job, "all": all, "status": status}),
    )
    .await?;
    output::line(format_args!(
        "{} schedule {}",
        if enabled { "Resumed" } else { "Paused" },
        if all {
            "jobs".to_string()
        } else {
            job.expect("clap requires a job unless --all is present")
        }
    ))?;
    Ok(())
}
