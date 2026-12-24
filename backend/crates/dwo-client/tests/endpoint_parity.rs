//! Cross-language check: the Dart client must derive exactly the same local
//! endpoint and lock path as `dwo-ipc`.
//!
//! `desktop/packages/dwo_rpc/test/endpoint_parity_test.dart` prints one JSON
//! line with its own answer; this test compares it field by field. It never
//! talks to an installed daemon and skips - with an explicit note - when Dart
//! or the package is unavailable.
//!
//! `DWO_TEST_DART_PACKAGE` points at a copy of the package instead of the one
//! in this checkout. A Linux verification must use such a copy: `dart pub get`
//! in the working tree would rewrite its `.dart_tool` for Linux and break the
//! Windows build until it is generated again.

use std::path::{Path, PathBuf};
use std::process::Command;

#[test]
fn dart_client_derives_the_same_endpoint_and_lock_path() {
    let Some(dart) = dart_exe() else {
        eprintln!("SKIP endpoint parity: no Dart SDK found (set DWO_TEST_DART)");
        return;
    };
    let Some(package) = dwo_rpc_package() else {
        eprintln!("SKIP endpoint parity: desktop/packages/dwo_rpc is missing");
        return;
    };

    let output = dart_command(&dart)
        .arg("run")
        .arg("test/endpoint_parity_test.dart")
        .arg("--json")
        .current_dir(&package)
        .output()
        .unwrap_or_else(|error| panic!("run {}: {error}", dart.display()));
    assert!(
        output.status.success(),
        "the Dart endpoint probe failed\nstdout={}\nstderr={}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    let stdout = String::from_utf8(output.stdout).expect("the Dart probe prints UTF-8");
    let line = stdout
        .lines()
        .find(|line| line.trim_start().starts_with('{'))
        .unwrap_or_else(|| panic!("no JSON line in the Dart output: {stdout:?}"));
    let reported: serde_json::Value = serde_json::from_str(line).expect("valid JSON");

    // WSL - and any environment with a mixed PATH - can run a Windows
    // `dart.exe` that reports a Windows endpoint. That only proves the Windows
    // branch, so it is not a parity result for this host and must not be
    // mistaken for one: compare the OS the Dart process actually runs on.
    let host = std::env::consts::OS;
    let guest = reported["os"].as_str().unwrap_or("unknown");
    if guest != host {
        eprintln!(
            "SKIP endpoint parity: the Dart SDK runs on {guest}, the host is {host}; \
             set DWO_TEST_DART to a native SDK"
        );
        return;
    }

    let endpoint = dwo_client::endpoint();
    let lock = dwo_client::instance_lock_path();
    let runtime = dwo_client::runtime_dir();
    assert_eq!(reported["endpoint"], endpoint);
    assert_eq!(reported["lock"], lock.to_string_lossy().as_ref());
    assert_eq!(reported["runtimeDir"], runtime.to_string_lossy().as_ref());
}

fn dart_exe() -> Option<PathBuf> {
    if std::env::var_os("DWO_SKIP_DART_TEST").is_some() {
        eprintln!("SKIP endpoint parity: DWO_SKIP_DART_TEST is set");
        return None;
    }
    if let Some(configured) = std::env::var_os("DWO_TEST_DART") {
        return Some(PathBuf::from(configured));
    }
    let path = std::env::var_os("PATH")?;
    let candidates = ["dart.exe", "dart.bat", "dart.cmd", "dart"]
        .iter()
        .flat_map(|name| std::env::split_paths(&path).map(move |directory| directory.join(name)))
        .filter(|candidate| candidate.is_file())
        // On Unix a Windows binary on PATH (WSL interop, mounted drives) may
        // even execute, so never take one as native evidence.
        .filter(|candidate| cfg!(windows) || !is_windows_binary(candidate));
    for candidate in candidates {
        // WSL and other mixed PATHs can contain a Windows `dart.bat` that this
        // platform cannot execute; only a working SDK counts.
        let usable = dart_command(&candidate)
            .arg("--version")
            .output()
            .map(|output| output.status.success())
            .unwrap_or(false);
        if usable {
            return Some(candidate);
        }
    }
    None
}

fn is_windows_binary(path: &Path) -> bool {
    path.extension().is_some_and(|extension| {
        ["exe", "bat", "cmd"]
            .iter()
            .any(|name| extension.eq_ignore_ascii_case(name))
    })
}

fn dwo_rpc_package() -> Option<PathBuf> {
    if let Some(configured) = std::env::var_os("DWO_TEST_DART_PACKAGE") {
        let package = PathBuf::from(configured).canonicalize().ok()?;
        return package
            .join("test/endpoint_parity_test.dart")
            .is_file()
            .then_some(package);
    }
    let package = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../desktop/packages/dwo_rpc")
        .canonicalize()
        .ok()?;
    package
        .join("test/endpoint_parity_test.dart")
        .is_file()
        .then_some(package)
}

/// Flutter ships `dart.bat`, which `CreateProcess` cannot execute directly.
fn dart_command(dart: &Path) -> Command {
    let batch = cfg!(windows)
        && dart.extension().is_some_and(|extension| {
            extension.eq_ignore_ascii_case("bat") || extension.eq_ignore_ascii_case("cmd")
        });
    if batch {
        if let Some(executable) = dart
            .parent()
            .map(|directory| directory.join("cache/dart-sdk/bin/dart.exe"))
            .filter(|executable| executable.is_file())
        {
            return Command::new(executable);
        }
        let mut command = Command::new("cmd.exe");
        command.arg("/C").arg(dart);
        return command;
    }
    Command::new(dart)
}
