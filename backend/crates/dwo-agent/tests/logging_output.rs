use std::process::Command;

#[test]
fn daemon_startup_failure_is_written_as_jsonl() {
    let profile = tempfile::tempdir().unwrap();
    let root = profile.path().join(".dwoagent");
    std::fs::create_dir(&root).unwrap();
    let config_path = root.join("profile.yaml");
    std::fs::write(
        &config_path,
        r#"
policyMode: confirm
logging:
  level: info
  retentionDays: 3
model:
  default:
    model: deepseek/deepseek-v4-pro
  providers:
    deepseek:
"#,
    )
    .unwrap();

    // This incomplete profile cannot start a healthy daemon. Linux can use a
    // private XDG runtime directory; Windows/macOS still use the OS user's
    // instance lock, so an existing daemon may reject this start before Host
    // validation. Both failure paths must be visible in structured logs.
    let mut command = Command::new(env!("CARGO_BIN_EXE_dwo"));
    #[cfg(target_os = "linux")]
    command.env("XDG_RUNTIME_DIR", profile.path());
    let output = command
        .arg("serve")
        .env(
            if cfg!(windows) { "USERPROFILE" } else { "HOME" },
            profile.path(),
        )
        .env("DWO_PROFILE", &root)
        // Isolate legacy-lock probes as well. These variables intentionally do
        // not override the current per-user lock on Windows/macOS.
        .env("TMP", profile.path())
        .env("TEMP", profile.path())
        .env("TMPDIR", profile.path())
        .env_remove("DWO_LOG")
        .output()
        .unwrap();

    assert!(!output.status.success());
    assert!(output.stdout.is_empty());
    let log_dir = root.join("logs");
    let files = std::fs::read_dir(&log_dir)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .collect::<Vec<_>>();
    assert_eq!(files.len(), 1);
    let contents = std::fs::read_to_string(&files[0]).unwrap();
    let events = contents
        .lines()
        .map(|line| serde_json::from_str::<serde_json::Value>(line).unwrap())
        .collect::<Vec<_>>();
    assert!(
        events
            .iter()
            .any(|event| event["event"] == "logging.initialized")
    );
    assert!(
        events
            .iter()
            .any(|event| event["event"] == "daemon.starting")
    );
    assert!(
        events.iter().any(|event| {
            event["event"] == "daemon.failed" || event["event"] == "daemon.instance_locked"
        }),
        "startup failure must be logged: {contents}"
    );
}
