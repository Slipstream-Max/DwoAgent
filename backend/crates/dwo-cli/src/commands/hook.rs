use crate::*;

pub(crate) async fn run_hook(command: HookCommand) -> Result<()> {
    match command {
        HookCommand::List { cwd, json } => {
            let mut params = serde_json::Map::new();
            if let Some(dir) = cwd {
                params.insert("cwd".to_string(), json!(dir));
            }
            let value = ipc::request("hook.list", Value::Object(params)).await?;
            if json {
                output::line(format_args!("{}", serde_json::to_string_pretty(&value)?))?;
            } else {
                render::write_value(&value)?;
            }
        }
        HookCommand::Enable { id } => {
            ipc::request("hook.set", json!({ "id": id, "enabled": true })).await?;
            output::line(format_args!("Enabled hook {id}"))?;
        }
        HookCommand::Disable { id } => {
            ipc::request("hook.set", json!({ "id": id, "enabled": false })).await?;
            output::line(format_args!("Disabled hook {id}"))?;
        }
        HookCommand::Trust { path, revoke } => {
            let trusted = !revoke;
            let value = ipc::request(
                "hook.trust",
                json!({
                    "path": path.to_string_lossy(),
                    "trusted": trusted,
                }),
            )
            .await?;
            let display = value["path"].as_str().unwrap_or_default();
            if trusted {
                output::line(format_args!("Trusted hooks file {display}"))?;
            } else {
                output::line(format_args!("Revoked trust for hooks file {display}"))?;
            }
        }
        HookCommand::Open { path } => {
            let mut params = serde_json::Map::new();
            if let Some(p) = path {
                params.insert("path".to_string(), json!(p.to_string_lossy()));
            }
            let value = ipc::request("hook.open", Value::Object(params)).await?;
            let display = value["path"].as_str().unwrap_or_default();
            output::line(format_args!("Opened {display}"))?;
        }
    }
    Ok(())
}
