use std::path::PathBuf;
use std::sync::Arc;

use anyhow::{Context, Result, bail, ensure};
use serde::Deserialize;
use serde_json::{Value, json};

use super::Host;
use dwo_agent_service::SessionId;
use dwo_channel_api::{ChannelControl, ChannelGatewayApi, ChannelKind, ChannelPollParams};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ChannelParam {
    channel: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ChannelGetParam {
    channel: Option<String>,
    account_id: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ChannelCredentialsInput {
    token: Option<String>,
    app_id: Option<String>,
    app_secret: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ChannelSetParam {
    channel: String,
    config: Option<Value>,
    credentials: Option<ChannelCredentialsInput>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ChannelBindPollParam {
    channel: String,
    binding_id: String,
    verify_code: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ChannelBindCancelParam {
    channel: String,
    binding_id: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ChannelAccountSetParam {
    channel: Option<String>,
    account_id: String,
    name: Option<String>,
    notify: Option<bool>,
    enabled: Option<bool>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ChannelAccountDelParam {
    channel: Option<String>,
    account_id: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ChannelSendParam {
    account_id: Option<String>,
    text: Option<String>,
    path: Option<PathBuf>,
    caller_session_id: Option<String>,
}

fn parse_channel(raw: &str) -> Result<ChannelKind> {
    ChannelKind::parse(raw.trim()).with_context(|| format!("unknown channel: {raw}"))
}

impl Host {
    pub(crate) fn channels(&self) -> Arc<dyn ChannelControl> {
        self.channels.clone()
    }

    pub(crate) fn gateway(&self) -> Arc<dyn ChannelGatewayApi> {
        self.channel_gateway.clone()
    }

    pub(crate) async fn dispatch_channel(
        self: &Arc<Self>,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        match method {
            "channel.list" => self.channel_list().await,
            "channel.get" => {
                let p: ChannelGetParam = serde_json::from_value(params)?;
                ensure!(
                    p.channel.is_some() ^ p.account_id.is_some(),
                    "channel.get requires exactly one of channel or accountId"
                );
                if let Some(channel) = p.channel {
                    self.channel_get(parse_channel(&channel)?).await
                } else {
                    self.channel_get_account(&p.account_id.unwrap()).await
                }
            }
            "channel.set" => {
                let p: ChannelSetParam = serde_json::from_value(params)?;
                self.channel_set(p).await
            }
            "channel.bind.begin" => {
                let p: ChannelParam = serde_json::from_value(params)?;
                self.channel_begin_bind(parse_channel(&p.channel)?).await
            }
            "channel.bind.poll" => {
                let p: ChannelBindPollParam = serde_json::from_value(params)?;
                let channel = parse_channel(&p.channel)?;
                self.channel_poll_bind(
                    channel,
                    ChannelPollParams {
                        binding_id: p.binding_id,
                        verify_code: p.verify_code,
                    },
                )
                .await
            }
            "channel.bind.cancel" => {
                let p: ChannelBindCancelParam = serde_json::from_value(params)?;
                let channel = parse_channel(&p.channel)?;
                self.gateway().cancel_bind(channel, &p.binding_id).await?;
                self.publish_channel_changed(channel).await?;
                Ok(json!({"cancelled": true}))
            }
            "channel.account.set" => {
                let p: ChannelAccountSetParam = serde_json::from_value(params)?;
                self.channel_account_set(p).await
            }
            "channel.account.del" => {
                let p: ChannelAccountDelParam = serde_json::from_value(params)?;
                self.channel_unbind_account(p.channel.as_deref(), &p.account_id)
                    .await
            }
            "channel.send" => {
                let p: ChannelSendParam = serde_json::from_value(params)?;
                ensure!(
                    p.text.is_some() ^ p.path.is_some(),
                    "channel.send requires exactly one of text or path"
                );
                self.channel_send(p).await
            }
            other => bail!("unknown channel method: {other}"),
        }
    }

    pub(crate) async fn channel_list(&self) -> Result<Value> {
        let summaries = self.channels().list().await?;
        let mut items = Vec::with_capacity(summaries.len());
        for summary in summaries {
            let mut value = serde_json::to_value(&summary)?;
            if let Some(obj) = value.as_object_mut()
                && let Some(kind) = ChannelKind::parse(&summary.name)
            {
                obj.insert("config".to_string(), self.channel_config_snapshot(kind));
            }
            items.push(value);
        }
        Ok(Value::Array(items))
    }

    pub(crate) async fn channel_get(&self, channel: ChannelKind) -> Result<Value> {
        let mut value = serde_json::to_value(self.channels().summary(channel).await?)?;
        if let Some(obj) = value.as_object_mut() {
            obj.insert("channel".to_string(), channel.as_str().into());
            obj.insert("config".to_string(), self.channel_config_snapshot(channel));
        }
        Ok(value)
    }

    async fn channel_get_account(&self, account_ref: &str) -> Result<Value> {
        let (channel, account) = self.channels().find_account(account_ref).await?;
        Ok(json!({
            "channel": channel.as_str(),
            "account": account,
            "config": self.channel_config_snapshot(channel),
        }))
    }

    async fn channel_set(self: &Arc<Self>, params: ChannelSetParam) -> Result<Value> {
        let channel = parse_channel(&params.channel)?;
        ensure!(
            params.config.is_some() || params.credentials.is_some(),
            "channel.set requires config or credentials"
        );
        if let Some(creds) = params.credentials {
            match (creds.token, creds.app_id, creds.app_secret) {
                (Some(token), None, None) => {
                    self.channel_save_token(channel, &token).await?;
                }
                (None, Some(app_id), Some(app_secret)) => {
                    self.channel_save_credentials(channel, &app_id, &app_secret)
                        .await?;
                }
                _ => bail!("credentials requires either token or appId + appSecret"),
            }
        }
        if let Some(config) = params.config {
            ensure!(config.is_object(), "channel config must be an object");
            let mapping = config.as_object().expect("validated object");
            ensure!(
                !mapping.contains_key("enabled"),
                "enabled is managed per account via channel.account.set"
            );
            let name = channel.as_str().to_string();
            self.edit_profile(|profile| {
                let entry = profile
                    .channels
                    .entry(name.clone())
                    .or_insert_with(|| dwo_channel_api::default_channel_config(&name));
                let object = entry
                    .as_object_mut()
                    .context("channel config must be an object")?;
                object.remove("enabled");
                for (key, value) in mapping {
                    object.insert(key.clone(), value.clone());
                }
                Ok(())
            })
            .await?;
        }
        self.channel_get(channel).await
    }

    async fn resolve_channel_account(
        &self,
        channel: Option<&str>,
        account_ref: &str,
    ) -> Result<(ChannelKind, String)> {
        let (found_channel, account) = self.channels().find_account(account_ref).await?;
        if let Some(raw_channel) = channel {
            let expected = parse_channel(raw_channel)?;
            ensure!(
                found_channel == expected,
                "channel account '{account_ref}' does not belong to {}",
                expected.as_str()
            );
        }
        Ok((found_channel, account.id))
    }

    async fn channel_account_set(
        self: &Arc<Self>,
        params: ChannelAccountSetParam,
    ) -> Result<Value> {
        ensure!(
            params.name.is_some() || params.notify.is_some() || params.enabled.is_some(),
            "channel.account.set requires name, notify, or enabled"
        );
        let (channel, account_id) = self
            .resolve_channel_account(params.channel.as_deref(), &params.account_id)
            .await?;
        if let Some(name) = params.name.as_deref() {
            self.channels()
                .rename_account(channel, &account_id, name)
                .await?;
        }
        if let Some(notify) = params.notify {
            self.channels()
                .set_notify(channel, &account_id, notify)
                .await?;
        }
        if let Some(enabled) = params.enabled {
            self.gateway()
                .set_account_enabled(channel, &account_id, enabled, self.clone())
                .await?;
        }
        self.publish_channel_changed(channel).await?;
        self.channel_get(channel).await
    }

    pub(crate) async fn channel_begin_bind(
        self: &Arc<Self>,
        channel: ChannelKind,
    ) -> Result<Value> {
        let result = self.gateway().begin_bind(channel, self.clone()).await?;
        let mut event = self.channel_get(channel).await?;
        if let Some(obj) = event.as_object_mut() {
            obj.insert("binding".to_string(), Value::Bool(true));
        }
        self.events.publish("channel.changed", event).await;
        Ok(result)
    }

    pub(crate) async fn channel_poll_bind(
        self: &Arc<Self>,
        channel: ChannelKind,
        params: ChannelPollParams,
    ) -> Result<Value> {
        let progress = self
            .gateway()
            .poll_bind(channel, self.clone(), params)
            .await?;
        if matches!(
            progress,
            dwo_channel_api::ChannelBindingProgress::Confirmed { .. }
        ) {
            self.publish_channel_changed(channel).await?;
        }
        Ok(serde_json::to_value(progress)?)
    }

    pub(super) async fn publish_channel_changed(&self, channel: ChannelKind) -> Result<()> {
        let payload = self.channel_get(channel).await?;
        self.events.publish("channel.changed", payload).await;
        Ok(())
    }

    pub(crate) async fn channel_unbind_account(
        self: &Arc<Self>,
        channel: Option<&str>,
        account_ref: &str,
    ) -> Result<Value> {
        let (channel, account_id) = self.resolve_channel_account(channel, account_ref).await?;
        let removed = self.gateway().unbind_account(channel, &account_id).await?;
        self.publish_channel_changed(channel).await?;
        Ok(json!({
            "unbound": removed,
            "channel": channel.as_str(),
            "accountId": account_id,
        }))
    }

    pub(super) fn channel_config_snapshot(&self, channel: ChannelKind) -> Value {
        let name = channel.as_str();
        let config = self
            .profile
            .read()
            .config
            .channels
            .get(name)
            .cloned()
            .unwrap_or_else(|| dwo_channel_api::default_channel_config(name));
        let mut value = serde_json::to_value(config).expect("channel config is JSON");
        if let Some(object) = value.as_object_mut() {
            object.remove("enabled");
        }
        value
    }

    pub(crate) async fn channel_save_token(
        &self,
        channel: ChannelKind,
        token: &str,
    ) -> Result<Value> {
        ensure!(!token.trim().is_empty(), "token must not be empty");
        self.gateway().save_token(channel, token).await?;
        Ok(json!({"saved": true}))
    }

    pub(crate) async fn channel_save_credentials(
        &self,
        channel: ChannelKind,
        app_id: &str,
        app_secret: &str,
    ) -> Result<Value> {
        ensure!(
            channel == ChannelKind::Feishu,
            "channel {} does not support credential storage",
            channel.as_str()
        );
        ensure!(
            !app_id.trim().is_empty() && !app_secret.trim().is_empty(),
            "app id / secret must not be empty"
        );
        self.gateway()
            .save_feishu_credentials(app_id, app_secret)
            .await?;
        Ok(json!({"saved": true}))
    }

    async fn resolve_send_account(
        &self,
        account_ref: Option<&str>,
        caller_session_id: Option<&str>,
    ) -> Result<(ChannelKind, String)> {
        if let Some(account_ref) = account_ref.map(str::trim).filter(|s| !s.is_empty()) {
            let (channel, account) = self.channels().find_account(account_ref).await?;
            ensure!(
                account.enabled,
                "channel account {} ({}) is disabled; enable it first",
                account.id,
                channel.as_str()
            );
            return Ok((channel, account.id));
        }
        if let Some(caller) = caller_session_id
            && let Ok(session_id) = SessionId::parse(caller.to_string())
            && let Ok(status) = self.service.status(&session_id).await
            && let Some(origin_id) = status.record.info.origin_account_id
        {
            let (channel, account) = self.channels().find_account(&origin_id).await?;
            ensure!(
                account.enabled,
                "origin channel account {} ({}) is disabled; enable it first",
                account.id,
                channel.as_str()
            );
            return Ok((channel, account.id));
        }
        let mut enabled_accounts = Vec::new();
        for summary in self.channels().list().await? {
            let Some(kind) = ChannelKind::parse(&summary.name) else {
                continue;
            };
            for account in summary.accounts {
                if account.enabled {
                    enabled_accounts.push((kind, account.id));
                }
            }
        }
        match enabled_accounts.len() {
            0 => bail!("no enabled channel account bound"),
            1 => Ok(enabled_accounts.into_iter().next().unwrap()),
            n => bail!("multiple enabled channel accounts ({n}); specify --account <id>"),
        }
    }

    async fn channel_send(&self, params: ChannelSendParam) -> Result<Value> {
        let (channel, account_id) = self
            .resolve_send_account(
                params.account_id.as_deref(),
                params.caller_session_id.as_deref(),
            )
            .await?;
        let (account_id, target) = self
            .channels()
            .bound_target(channel, Some(&account_id))
            .await?;
        if let Some(text) = params.text {
            self.gateway()
                .send_message(channel, Some(&account_id), &text)
                .await?;
            Ok(json!({
                "sent": true,
                "channel": channel.as_str(),
                "accountId": account_id,
                "to": target,
            }))
        } else {
            let path = params.path.expect("validated path");
            self.gateway()
                .send_file(channel, Some(&account_id), &path)
                .await?;
            Ok(json!({
                "sent": true,
                "channel": channel.as_str(),
                "accountId": account_id,
                "to": target,
                "path": path,
            }))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use dwo_channel_api::{
        ChannelAccount, ChannelBindingProgress, ChannelBundle, ChannelFactory, ChannelHost,
        ChannelSummary,
    };
    use std::collections::BTreeMap;
    use std::path::Path;
    use std::sync::Mutex as StdMutex;

    #[test]
    fn parse_channel_accepts_known_kinds_and_rejects_unknown() {
        for channel in ChannelKind::ALL {
            assert_eq!(parse_channel(channel.as_str()).unwrap(), channel);
        }
        assert!(parse_channel("unknown").is_err());
    }

    #[derive(Clone)]
    struct MockChannelState {
        accounts: Arc<StdMutex<Vec<(ChannelKind, ChannelAccount)>>>,
        sent: Arc<StdMutex<Vec<(ChannelKind, String, String)>>>,
    }

    struct MockFactory(MockChannelState);

    #[async_trait::async_trait]
    impl ChannelFactory for MockFactory {
        async fn create(
            &self,
            _profile_root: &Path,
            _channels: &BTreeMap<String, serde_json::Value>,
        ) -> Result<ChannelBundle> {
            Ok(ChannelBundle {
                control: Arc::new(self.0.clone()),
                gateway: Arc::new(self.0.clone()),
            })
        }
    }

    #[async_trait::async_trait]
    impl ChannelControl for MockChannelState {
        async fn list(&self) -> Result<Vec<ChannelSummary>> {
            let mut out = Vec::new();
            for kind in ChannelKind::ALL {
                out.push(self.summary(kind).await?);
            }
            Ok(out)
        }

        async fn summary(&self, channel: ChannelKind) -> Result<ChannelSummary> {
            let accounts: Vec<ChannelAccount> = self
                .accounts
                .lock()
                .unwrap()
                .iter()
                .filter(|(k, _)| *k == channel)
                .map(|(_, a)| a.clone())
                .collect();
            let enabled = accounts.iter().any(|a| a.enabled);
            Ok(ChannelSummary {
                name: channel.as_str().to_string(),
                enabled,
                connected: !accounts.is_empty(),
                credentials_configured: true,
                accounts,
            })
        }

        async fn find_account(&self, account_ref: &str) -> Result<(ChannelKind, ChannelAccount)> {
            let needle = account_ref.trim().to_ascii_lowercase();
            let accounts = self.accounts.lock().unwrap();
            if let Some(exact) = accounts
                .iter()
                .find(|(_, a)| a.id.eq_ignore_ascii_case(&needle))
            {
                return Ok(exact.clone());
            }
            let matches: Vec<_> = accounts
                .iter()
                .filter(|(_, a)| a.id.to_ascii_lowercase().starts_with(&needle))
                .cloned()
                .collect();
            ensure!(matches.len() == 1, "account not found or ambiguous");
            Ok(matches.into_iter().next().unwrap())
        }

        async fn rename_account(
            &self,
            channel: ChannelKind,
            account_id: &str,
            name: &str,
        ) -> Result<()> {
            let mut accounts = self.accounts.lock().unwrap();
            let (_, acc) = accounts
                .iter_mut()
                .find(|(k, a)| *k == channel && a.id == account_id)
                .context("account not found")?;
            acc.display_name = (!name.trim().is_empty()).then(|| name.trim().to_string());
            Ok(())
        }

        async fn set_notify(
            &self,
            channel: ChannelKind,
            account_id: &str,
            notify: bool,
        ) -> Result<()> {
            let mut accounts = self.accounts.lock().unwrap();
            let (_, acc) = accounts
                .iter_mut()
                .find(|(k, a)| *k == channel && a.id == account_id)
                .context("account not found")?;
            acc.notify = notify;
            Ok(())
        }

        async fn set_enabled(
            &self,
            channel: ChannelKind,
            account_id: &str,
            enabled: bool,
        ) -> Result<()> {
            let mut accounts = self.accounts.lock().unwrap();
            let (_, acc) = accounts
                .iter_mut()
                .find(|(k, a)| *k == channel && a.id == account_id)
                .context("account not found")?;
            acc.enabled = enabled;
            Ok(())
        }

        async fn bound_target(
            &self,
            channel: ChannelKind,
            account_id: Option<&str>,
        ) -> Result<(String, String)> {
            let accounts = self.accounts.lock().unwrap();
            let (_, acc) = accounts
                .iter()
                .find(|(k, a)| *k == channel && account_id.is_none_or(|id| a.id == id))
                .context("account not found")?;
            Ok((acc.id.clone(), acc.user_id.clone()))
        }
    }

    #[async_trait::async_trait]
    impl ChannelGatewayApi for MockChannelState {
        async fn begin_bind(&self, _: ChannelKind, _: Arc<dyn ChannelHost>) -> Result<Value> {
            bail!("unused")
        }
        async fn poll_bind(
            self: Arc<Self>,
            _: ChannelKind,
            _: Arc<dyn ChannelHost>,
            _: ChannelPollParams,
        ) -> Result<ChannelBindingProgress> {
            bail!("unused")
        }
        async fn cancel_bind(&self, _: ChannelKind, _: &str) -> Result<()> {
            Ok(())
        }
        async fn unbind(&self, _: ChannelKind, _: Arc<dyn ChannelHost>) -> Result<bool> {
            Ok(false)
        }
        async fn unbind_account(&self, channel: ChannelKind, account_id: &str) -> Result<bool> {
            let mut accounts = self.accounts.lock().unwrap();
            let before = accounts.len();
            accounts.retain(|(k, a)| !(*k == channel && a.id == account_id));
            Ok(accounts.len() < before)
        }
        async fn set_account_enabled(
            self: Arc<Self>,
            channel: ChannelKind,
            account_id: &str,
            enabled: bool,
            _: Arc<dyn ChannelHost>,
        ) -> Result<()> {
            self.set_enabled(channel, account_id, enabled).await
        }
        async fn save_token(&self, _: ChannelKind, _: &str) -> Result<()> {
            Ok(())
        }
        async fn save_feishu_credentials(&self, _: &str, _: &str) -> Result<()> {
            Ok(())
        }
        async fn start_all(self: Arc<Self>, _: Arc<dyn ChannelHost>) {}
        fn validate_config(&self, _: &BTreeMap<String, serde_json::Value>) -> Result<()> {
            Ok(())
        }
        async fn apply_config(
            self: Arc<Self>,
            _: Arc<dyn ChannelHost>,
            _: &BTreeMap<String, serde_json::Value>,
        ) -> Result<()> {
            Ok(())
        }
        async fn stop_all(&self) {}
        async fn send_message(
            &self,
            channel: ChannelKind,
            account_id: Option<&str>,
            text: &str,
        ) -> Result<()> {
            self.sent.lock().unwrap().push((
                channel,
                account_id.unwrap_or_default().to_string(),
                text.to_string(),
            ));
            Ok(())
        }
        async fn send_file(
            &self,
            channel: ChannelKind,
            account_id: Option<&str>,
            path: &Path,
        ) -> Result<()> {
            self.sent.lock().unwrap().push((
                channel,
                account_id.unwrap_or_default().to_string(),
                format!("file:{}", path.display()),
            ));
            Ok(())
        }
    }

    #[tokio::test]
    async fn channel_send_routes_by_session_origin_and_per_account_toggle_controls_channel() {
        let root = tempfile::tempdir().unwrap();
        let path = super::super::tests::write_test_profile(root.path());
        let qq_id = "11111111-2222-3333-4444-555555555555".to_string();
        let wx_id = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee".to_string();
        let state = MockChannelState {
            accounts: Arc::new(StdMutex::new(vec![
                (
                    ChannelKind::Qq,
                    ChannelAccount {
                        id: qq_id.clone(),
                        user_id: "qq-user".into(),
                        display_name: Some("我的QQ".into()),
                        selected_session_id: None,
                        enabled: true,
                        notify: false,
                    },
                ),
                (
                    ChannelKind::Weixin,
                    ChannelAccount {
                        id: wx_id.clone(),
                        user_id: "wx-user".into(),
                        display_name: Some("工作微信".into()),
                        selected_session_id: None,
                        enabled: true,
                        notify: false,
                    },
                ),
            ])),
            sent: Arc::new(StdMutex::new(Vec::new())),
        };
        let host = Host::build(&path, Arc::new(MockFactory(state.clone())))
            .await
            .unwrap();

        // 1. Session originated from QQ account: zero-arg channel.send routes back to QQ!
        let session = host
            .create_session(super::super::HostSessionOptions::default())
            .await
            .unwrap();
        host.record_session_origin(&session, &qq_id).await.unwrap();

        let sent = host
            .dispatch_channel(
                "channel.send",
                json!({
                    "callerSessionId": session.as_str(),
                    "text": "任务完成了",
                }),
            )
            .await
            .unwrap();
        assert_eq!(sent["channel"], "qq");
        assert_eq!(sent["accountId"], qq_id);

        // 2. Explicit short-prefix --account routes cross-channel to Weixin without --channel!
        let sent_wx = host
            .dispatch_channel(
                "channel.send",
                json!({
                    "accountId": "aaaaaaaa",
                    "path": "report.pdf",
                }),
            )
            .await
            .unwrap();
        assert_eq!(sent_wx["channel"], "weixin");
        assert_eq!(sent_wx["accountId"], wx_id);

        // 3. Scheduled task created by that QQ session inherits origin_account_id!
        let future = (chrono::Utc::now() + chrono::Duration::hours(1)).to_rfc3339();
        let added = host
            .dispatch_schedule(
                "schedule.add",
                json!({
                    "callerSessionId": session.as_str(),
                    "entry": {
                        "name": "qq-daily",
                        "prompt": "汇报状态",
                        "when": {"type": "once", "at": future},
                        "target": {"type": "new", "reuse": false}
                    }
                }),
            )
            .await
            .unwrap();
        assert_eq!(added["entry"]["originAccountId"], qq_id);

        // 4. Disabling QQ account deactivates QQ while leaving Weixin active;
        //    zero-arg send without origin now falls back to sole enabled account (Weixin).
        let after_disable = host
            .dispatch_channel(
                "channel.account.set",
                json!({"accountId": "11111111", "enabled": false}),
            )
            .await
            .unwrap();
        assert_eq!(after_disable["enabled"], false);
        assert_eq!(after_disable["accounts"][0]["enabled"], false);

        let fallback = host
            .dispatch_channel("channel.send", json!({"text": "solo fallback"}))
            .await
            .unwrap();
        assert_eq!(fallback["channel"], "weixin");
        assert_eq!(fallback["accountId"], wx_id);
    }
}
