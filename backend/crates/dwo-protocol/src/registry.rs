use serde::Serialize;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CallerScope {
    LocalHuman,
    Agent(String),
    RemotePaired,
    RemoteLegacy,
}

impl CallerScope {
    pub fn allows_method(&self, method: &str) -> bool {
        if !method_allowed(method) {
            return false;
        }
        if matches!(
            method,
            "workspace.read"
                | "session.artifacts"
                | "session.genui.list"
                | "session.genui.manage"
                | "session.openui.list"
                | "session.openui.update"
        ) {
            return matches!(self, Self::LocalHuman | Self::RemotePaired);
        }
        if method.starts_with("terminal.") {
            return matches!(self, Self::RemotePaired);
        }
        match self {
            Self::LocalHuman => true,
            Self::Agent(_) => is_agent_allowed(method),
            Self::RemotePaired => !is_local_only(method),
            Self::RemoteLegacy => !method.starts_with("device.") || method == "device.route.list",
        }
    }

    pub fn capabilities(&self) -> ManagementCapabilities {
        capabilities_matching(|spec| self.allows_method(spec.name))
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ManagementCapabilities {
    pub protocol_version: u32,
    pub request_ids: bool,
    pub structured_errors: bool,
    pub event_cursor: bool,
    /// session.add accepts the initial model, reasoning and policy atomically.
    pub session_add_config: bool,
    /// session.add, session.set and session.prompt accept the persistent switch.
    pub session_persistent: bool,
    pub methods: Vec<&'static str>,
    pub method_specs: Vec<MethodSpec>,
    pub events: &'static [&'static str],
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum MethodOperation {
    Query,
    Command,
    Subscription,
}

#[derive(Debug, Clone, Copy, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MethodSpec {
    pub name: &'static str,
    pub operation: MethodOperation,
    pub side_effect: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub local_only: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub agent_allowed: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub event: Option<&'static str>,
}

impl MethodSpec {
    const fn local_only(mut self) -> Self {
        self.local_only = true;
        self
    }

    const fn agent_allowed(mut self) -> Self {
        self.agent_allowed = true;
        self
    }
}

const fn query(name: &'static str) -> MethodSpec {
    MethodSpec {
        name,
        operation: MethodOperation::Query,
        side_effect: false,
        local_only: false,
        agent_allowed: false,
        event: None,
    }
}

const fn command(name: &'static str, event: Option<&'static str>) -> MethodSpec {
    MethodSpec {
        name,
        operation: MethodOperation::Command,
        side_effect: true,
        local_only: false,
        agent_allowed: false,
        event,
    }
}

const fn subscription(name: &'static str) -> MethodSpec {
    MethodSpec {
        name,
        operation: MethodOperation::Subscription,
        side_effect: false,
        local_only: false,
        agent_allowed: false,
        event: None,
    }
}

pub const METHOD_SPECS: &[MethodSpec] = &[
    // 1. Protocol & Events
    query("dwo.capabilities").agent_allowed(),
    query("host.bootstrap"),
    subscription("event.subscribe"),
    query("event.read"),
    // 2. Daemon
    query("daemon.get").agent_allowed(),
    command("daemon.set", Some("daemon.changed")).local_only(),
    command("daemon.stop", None).local_only(),
    // 3. Config, Client Prefs & Onboarding
    query("config.get"),
    command("config.set", Some("config.changed")),
    query("client.prefs.get"),
    command("client.prefs.set", Some("client.prefs.changed")),
    query("onboarding.get"),
    command("onboarding.set", None),
    // 4. Providers
    query("provider.list.active").agent_allowed(),
    query("provider.list.all").agent_allowed(),
    query("provider.get").agent_allowed(),
    command("provider.add", Some("provider.changed")),
    command("provider.set", Some("provider.changed")),
    command("provider.del", Some("provider.changed")),
    command("provider.add.autofill", None),
    // 5. Models & Families
    query("model.list.available").agent_allowed(),
    query("model.family.list.active").agent_allowed(),
    query("model.family.list.all").agent_allowed(),
    query("model.family.get").agent_allowed(),
    command("model.family.add", Some("model.changed")),
    command("model.family.set", Some("model.changed")),
    command("model.family.del", Some("model.changed")),
    query("model.catalog.get").agent_allowed(),
    command("model.catalog.sync", Some("model.changed")),
    // 6. Prompts
    query("prompt.list"),
    query("prompt.get"),
    command("prompt.set", Some("prompt.changed")),
    // 7. Sessions (unified DWO Native Protocol)
    query("session.list").agent_allowed(),
    query("session.list.compact"),
    query("session.get").agent_allowed(),
    query("session.artifacts"),
    query("session.genui.list"),
    command("session.genui.manage", Some("session.genui.changed")),
    query("session.openui.list"),
    command("session.openui.update", Some("session.openui.changed")),
    command("session.add", Some("session.changed")),
    command("session.set", Some("session.changed")).agent_allowed(),
    command("session.del", Some("session.changed")),
    query("session.turn.list").agent_allowed(),
    command("session.prompt.edit", Some("session.changed")),
    command("session.prompt.suggest", None),
    command("session.btw", None),
    command("session.btw.cancel", None),
    command("session.prompt", Some("session.changed")).agent_allowed(),
    command("session.cancel", None).agent_allowed(),
    command("session.killTerminal", None).agent_allowed(),
    command("session.resume", None).agent_allowed(),
    command("session.compact", None),
    command("session.respond", None),
    subscription("session.watch"),
    command("session.unwatch", None),
    subscription("session.progress.watch"),
    command("session.progress.unwatch", None),
    // 8. Attachments & Workspace
    command("attachment.begin", None),
    command("attachment.chunk", None),
    command("attachment.finish", None),
    command("attachment.abort", None),
    query("workspace.list"),
    query("workspace.read"),
    // 9. Projects
    query("project.list"),
    query("project.get"),
    command("project.add", Some("project.changed")),
    command("project.set", Some("project.changed")),
    command("project.del", Some("project.changed")),
    query("project.rule.get"),
    command("project.rule.set", Some("project.changed")),
    command("project.section.add", Some("project.changed")),
    command("project.section.set", Some("project.changed")),
    command("project.section.del", Some("project.changed")),
    command("project.session.set", Some("project.changed")),
    // 10. Schedules
    query("schedule.list").agent_allowed(),
    query("schedule.get").agent_allowed(),
    command("schedule.add", Some("schedule.changed")).agent_allowed(),
    command("schedule.set", Some("schedule.changed")).agent_allowed(),
    command("schedule.del", Some("schedule.changed")).agent_allowed(),
    command("schedule.run", Some("schedule.run_recorded")).agent_allowed(),
    query("schedule.run.list").agent_allowed(),
    // 11. Skills & Hooks
    query("skill.list"),
    query("skill.get"),
    command("skill.add", Some("skill.changed")),
    command("skill.set", Some("skill.changed")),
    command("skill.del", Some("skill.changed")),
    command("skill.ref.add", Some("skill.changed")),
    command("skill.ref.del", Some("skill.changed")),
    query("hook.list"),
    command("hook.set", Some("hook.changed")),
    command("hook.trust", Some("hook.changed")).local_only(),
    command("hook.open", None).local_only(),
    // 12. Storage
    query("storage.get"),
    query("storage.session.list"),
    command("storage.vacuum", None),
    command("storage.workspace.del", None),
    command("storage.log.del", None),
    command("storage.open", None).local_only(),
    // 13. Usage
    query("usage.get"),
    query("usage.period.get"),
    // 14. Channels
    query("channel.list"),
    query("channel.get"),
    command("channel.set", Some("channel.changed")),
    command("channel.bind.begin", Some("channel.changed")),
    command("channel.bind.poll", Some("channel.changed")),
    command("channel.bind.cancel", Some("channel.changed")),
    command("channel.account.set", Some("channel.changed")),
    command("channel.account.del", Some("channel.changed")),
    command("channel.send", None).agent_allowed(),
    // 15. WebSocket, Tunnels & Devices
    query("websocket.get"),
    command("websocket.set", Some("websocket.changed")).local_only(),
    query("websocket.token.get").local_only(),
    command("websocket.token.reset", Some("websocket.changed")).local_only(),
    query("tunnel.list"),
    command("tunnel.set", Some("tunnel.changed")).local_only(),
    query("device.route.list"),
    query("device.list").local_only(),
    query("device.pending.get").local_only(),
    command("device.invite.add", None).local_only(),
    command("device.pending.set", Some("device.changed")).local_only(),
    command("device.set", Some("device.changed")).local_only(),
    command("device.terminal.set", Some("device.changed")).local_only(),
    command("device.del", Some("device.changed")).local_only(),
    command("terminal.open", None),
    command("terminal.write", None),
    command("terminal.read", None),
    command("terminal.close", None),
];

pub const EVENTS: &[&str] = &[
    "config.changed",
    "config.apply_failed",
    "client.prefs.changed",
    "provider.changed",
    "model.changed",
    "prompt.changed",
    "daemon.changed",
    "websocket.changed",
    "tunnel.changed",
    "device.changed",
    "channel.changed",
    "skill.changed",
    "hook.changed",
    "project.changed",
    "session.changed",
    "session.notified",
    "session.event",
    "session.progress",
    "session.btw.delta",
    "session.genui.changed",
    "session.openui.changed",
    "schedule.changed",
    "schedule.run_recorded",
];

pub fn method_spec(method: &str) -> Option<&'static MethodSpec> {
    METHOD_SPECS.iter().find(|spec| spec.name == method)
}

pub fn method_allowed(method: &str) -> bool {
    method_spec(method).is_some()
}

pub fn is_side_effect_method(method: &str) -> bool {
    method_spec(method).is_some_and(|spec| spec.side_effect)
}

pub fn is_local_only(method: &str) -> bool {
    method_spec(method).is_some_and(|spec| spec.local_only)
}

pub fn is_agent_allowed(method: &str) -> bool {
    method_spec(method).is_some_and(|spec| spec.agent_allowed)
}

pub fn capabilities() -> ManagementCapabilities {
    capabilities_for(false, false)
}

pub fn capabilities_for(remote_paired: bool, agent: bool) -> ManagementCapabilities {
    capabilities_matching(|spec| {
        (!remote_paired || !spec.local_only)
            && (remote_paired || !spec.name.starts_with("terminal."))
            && (!agent || spec.agent_allowed)
    })
}

fn capabilities_matching(allowed: impl Fn(&MethodSpec) -> bool) -> ManagementCapabilities {
    let specs = METHOD_SPECS
        .iter()
        .filter(|spec| allowed(spec))
        .copied()
        .collect::<Vec<_>>();
    ManagementCapabilities {
        protocol_version: 4,
        request_ids: true,
        structured_errors: true,
        event_cursor: true,
        session_add_config: specs.iter().any(|spec| spec.name == "session.add"),
        session_persistent: specs.iter().any(|spec| spec.name == "session.set"),
        methods: specs.iter().map(|spec| spec.name).collect(),
        method_specs: specs,
        events: EVENTS,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn terminal_only_advertised_to_paired_clients() {
        for scope in [
            CallerScope::LocalHuman,
            CallerScope::RemoteLegacy,
            CallerScope::RemotePaired,
            CallerScope::Agent("test".into()),
        ] {
            assert_eq!(
                scope.allows_method("device.terminal.set"),
                scope == CallerScope::LocalHuman
            );
            for method in [
                "terminal.open",
                "terminal.write",
                "terminal.read",
                "terminal.close",
            ] {
                let allowed = scope == CallerScope::RemotePaired;
                assert_eq!(scope.allows_method(method), allowed);
                assert_eq!(scope.capabilities().methods.contains(&method), allowed);
                assert!(!capabilities().methods.contains(&method));
                assert!(capabilities_for(true, false).methods.contains(&method));
            }
        }
    }

    #[test]
    fn unified_registry_exposes_all_session_and_management_methods() {
        assert!(method_allowed("session.prompt"));
        assert!(method_allowed("session.killTerminal"));
        assert!(method_allowed("session.respond"));
        assert!(method_allowed("session.watch"));
        assert!(method_allowed("session.unwatch"));
        assert!(method_allowed("session.turn.list"));
        assert!(method_allowed("host.bootstrap"));
        assert!(method_allowed("client.prefs.get"));
        assert!(method_allowed("client.prefs.set"));
        assert!(method_allowed("onboarding.get"));
        assert!(method_allowed("onboarding.set"));
        assert!(method_allowed("channel.list"));
        assert!(method_allowed("websocket.get"));
        assert!(!method_allowed("channel.telegram.status"));
        assert!(!method_allowed("channel.unknown.status"));
    }

    #[test]
    fn only_mutations_are_idempotency_candidates() {
        assert!(is_side_effect_method("session.prompt"));
        assert!(is_side_effect_method("session.prompt.suggest"));
        assert!(is_side_effect_method("session.btw"));
        assert!(is_side_effect_method("session.btw.cancel"));
        assert!(!is_side_effect_method("dwo.capabilities"));
        assert!(!is_side_effect_method("session.turn.list"));
        assert!(!is_side_effect_method("session.watch"));
    }

    #[test]
    fn local_runtime_mutations_announce_daemon_changed() {
        assert!(EVENTS.contains(&"daemon.changed"));
        assert_eq!(
            method_spec("daemon.set").and_then(|spec| spec.event),
            Some("daemon.changed"),
            "daemon.set must announce daemon.changed"
        );
        assert!(method_allowed("daemon.set"));
    }

    #[test]
    fn method_specs_are_unique_and_match_unified_surface() {
        let mut seen = std::collections::HashSet::new();
        for spec in METHOD_SPECS {
            assert!(seen.insert(spec.name), "duplicate method: {}", spec.name);
        }
        assert_eq!(
            METHOD_SPECS.len(),
            128,
            "unified protocol defines 128 methods"
        );
        assert_eq!(EVENTS.len(), 23, "unified protocol defines 23 events");
        assert!(capabilities().events.contains(&"session.btw.delta"));
        assert!(capabilities().events.contains(&"session.genui.changed"));
        assert_eq!(
            method_spec("session.genui.manage").and_then(|spec| spec.event),
            Some("session.genui.changed")
        );
        assert_eq!(capabilities().protocol_version, 4);
    }

    #[test]
    fn access_scopes_protect_local_only_and_restrict_agents() {
        assert!(CallerScope::RemotePaired.allows_method("daemon.get"));
        assert!(CallerScope::RemotePaired.allows_method("session.prompt"));
        assert!(CallerScope::RemotePaired.allows_method("session.watch"));
        assert!(CallerScope::RemotePaired.allows_method("session.list.compact"));
        assert!(CallerScope::RemoteLegacy.allows_method("session.list.compact"));
        assert!(!is_agent_allowed("session.list.compact"));
        assert!(CallerScope::RemotePaired.allows_method("tunnel.list"));
        assert!(CallerScope::RemotePaired.allows_method("websocket.get"));
        assert!(CallerScope::RemotePaired.allows_method("device.route.list"));
        assert!(CallerScope::RemotePaired.allows_method("workspace.list"));
        for method in [
            "workspace.read",
            "session.artifacts",
            "session.genui.list",
            "session.genui.manage",
            "session.openui.list",
            "session.openui.update",
        ] {
            assert!(CallerScope::RemotePaired.allows_method(method));
            assert!(CallerScope::LocalHuman.allows_method(method));
            assert!(!CallerScope::RemoteLegacy.allows_method(method));
            assert!(!CallerScope::Agent("test".into()).allows_method(method));
        }
        for method in [
            "daemon.set",
            "daemon.stop",
            "tunnel.set",
            "storage.open",
            "websocket.set",
            "websocket.token.get",
            "websocket.token.reset",
            "device.list",
            "device.pending.get",
            "device.invite.add",
            "device.pending.set",
            "device.set",
            "device.del",
        ] {
            assert!(is_local_only(method), "{method} must be local_only");
            assert!(!CallerScope::RemotePaired.allows_method(method));
        }
        let agent = CallerScope::Agent("session-1".into());
        assert!(agent.allows_method("daemon.get"));
        assert!(agent.allows_method("session.prompt"));
        assert!(agent.allows_method("session.killTerminal"));
        assert!(agent.allows_method("session.set"));
        assert!(agent.allows_method("schedule.add"));
        assert!(agent.allows_method("channel.send"));
        assert!(agent.allows_method("provider.list.active"));
        assert!(agent.allows_method("provider.list.all"));
        assert!(agent.allows_method("provider.get"));
        assert!(agent.allows_method("model.list.available"));
        assert!(agent.allows_method("model.family.list.all"));
        for method in [
            "session.add",
            "session.del",
            "session.respond",
            "session.prompt.edit",
            "session.prompt.suggest",
            "session.btw",
            "session.btw.cancel",
            "session.compact",
            "config.set",
            "provider.add",
            "provider.set",
            "provider.del",
            "model.family.add",
            "daemon.set",
            "daemon.stop",
        ] {
            assert!(
                !agent.allows_method(method),
                "{method} must not be agent_allowed"
            );
        }
        let remote_caps = CallerScope::RemotePaired.capabilities();
        assert!(remote_caps.methods.contains(&"session.watch"));
        assert!(remote_caps.methods.contains(&"session.prompt"));
        assert!(!remote_caps.methods.contains(&"daemon.stop"));
        assert!(!remote_caps.methods.contains(&"device.list"));
    }

    #[test]
    fn agents_can_inspect_models_but_not_mutate_providers() {
        let agent = CallerScope::Agent("session-1".into());
        for method in [
            "provider.list.active",
            "provider.list.all",
            "provider.get",
            "model.list.available",
            "model.family.list.active",
            "model.family.list.all",
            "model.family.get",
            "model.catalog.get",
        ] {
            assert!(
                agent.allows_method(method),
                "{method} must be readable from an agent terminal"
            );
        }
        for method in [
            "provider.add",
            "provider.set",
            "provider.del",
            "provider.add.autofill",
            "model.family.add",
            "model.family.set",
            "model.family.del",
            "model.catalog.sync",
        ] {
            assert!(
                !agent.allows_method(method),
                "{method} must stay blocked for agents"
            );
        }
        let caps = agent.capabilities();
        assert!(caps.methods.contains(&"provider.list.all"));
        assert!(caps.methods.contains(&"model.list.available"));
        assert!(!caps.methods.contains(&"provider.set"));
    }
}
