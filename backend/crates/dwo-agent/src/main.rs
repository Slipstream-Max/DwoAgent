use std::path::PathBuf;

fn main() -> anyhow::Result<()> {
    // 进程级 rustls CryptoProvider 统一固定为 ring：reqwest 启用 rustls-no-provider
    // 复用同一套 ring，彻底避免引入 aws-lc-rs/cmake。
    let _ = rustls::crypto::ring::default_provider().install_default();
    dwo_cli::prepare_environment()?;
    // Bound worker and blocking pools so an I/O-bound personal daemon does not
    // commit 12+ idle thread stacks on high-core-count machines, and let
    // blocking threads expire promptly once SQLite/file bursts settle.
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .max_blocking_threads(8)
        .thread_keep_alive(std::time::Duration::from_secs(2))
        .enable_all()
        .build()?
        .block_on(dwo_cli::run(run_daemon))
}

async fn run_daemon(config_path: PathBuf) -> anyhow::Result<()> {
    let _ = rustls::crypto::ring::default_provider().install_default();
    let _logging = dwo_host::logging::init(&config_path)?;
    tracing::info!(
        event = "daemon.starting",
        config_path = %config_path.display(),
        "daemon starting"
    );
    // Take the daemon lock before anything touches profile state.
    let _instance = match dwo_client::InstanceLock::acquire() {
        Ok(instance) => instance,
        Err(error) => {
            tracing::error!(
                event = "daemon.instance_locked",
                error = %format!("{error:#}"),
                "another daemon already owns this profile"
            );
            return Err(error);
        }
    };
    // Install signal listeners before the host exists: a stop request during
    // startup must reach the same shutdown path instead of killing the process
    // through the default signal action.
    let shutdown_requested = tokio_util::sync::CancellationToken::new();
    spawn_shutdown_listener(shutdown_requested.clone());
    let result = async {
        let host = dwo_host::Host::build(&config_path, dwo_channels::default_factory()).await?;
        // Signals can arrive while the profile is still being loaded. Hand them
        // to the host's existing shutdown token so every transport, channel and
        // session stops through the same path as `dwo daemon stop`.
        let host_shutdown = host.shutdown_token();
        if shutdown_requested.is_cancelled() {
            tracing::warn!(
                event = "daemon.shutdown_during_startup",
                "shutdown signal received while the daemon was starting"
            );
            host_shutdown.cancel();
        } else {
            let early = shutdown_requested.clone();
            tokio::spawn(async move {
                early.cancelled().await;
                host_shutdown.cancel();
            });
        }
        tracing::info!(
            event = "daemon.ready",
            endpoint = %dwo_client::endpoint(),
            "daemon ready"
        );
        let ipc_host = host.clone();
        let transports = tokio::try_join!(
            dwo_server::ipc::serve_with(host.shutdown_token(), move |stream, peer| {
                dwo_server::router::serve_with_peer(stream, ipc_host.clone(), peer)
            }),
            dwo_server::websocket::serve(host.clone()),
        );
        host.shutdown().await;
        transports.map(|_| ())
    }
    .await;
    match &result {
        Ok(()) => tracing::info!(event = "daemon.stopped", "daemon stopped"),
        Err(error) => tracing::error!(
            event = "daemon.failed",
            error = %format!("{error:#}"),
            "daemon failed"
        ),
    }
    result
}

/// Installs the shutdown listeners once, before the host exists.
///
/// The platform receivers are registered synchronously here and then handed to
/// the task, which waits on the *same* receivers twice. Re-registering between
/// the two waits would open a window where the second signal is lost.
fn spawn_shutdown_listener(shutdown: tokio_util::sync::CancellationToken) {
    let mut signals = ShutdownSignals::register();
    tokio::spawn(async move {
        let signal = signals.recv().await;
        tracing::info!(
            event = "daemon.shutdown_requested",
            signal,
            "shutdown signal received"
        );
        shutdown.cancel();
        // A second signal means graceful shutdown is stuck; stop now instead of
        // letting the service manager end the process with SIGKILL.
        let signal = signals.recv().await;
        tracing::warn!(
            event = "daemon.shutdown_forced",
            signal,
            "second shutdown signal received; exiting without waiting for cleanup"
        );
        std::process::exit(1);
    });
}

/// Signal sources registered once for the lifetime of the daemon.
///
/// Unix: SIGINT (Ctrl-C) and SIGTERM (`systemctl stop`, launchd, `kill`).
/// Windows: console control events, when a console is available. This is not
/// a separate session-ending listener for a detached, console-less daemon;
/// ordinary background shutdown uses the existing RPC path.
#[cfg(unix)]
struct ShutdownSignals {
    interrupt: Option<tokio::signal::unix::Signal>,
    terminate: Option<tokio::signal::unix::Signal>,
}

#[cfg(unix)]
impl ShutdownSignals {
    fn register() -> Self {
        use tokio::signal::unix::{SignalKind, signal};

        let interrupt = match signal(SignalKind::interrupt()) {
            Ok(stream) => Some(stream),
            Err(error) => {
                tracing::error!(
                    event = "daemon.signal_listener_failed",
                    signal = "SIGINT",
                    error = %error,
                    "cannot listen for SIGINT"
                );
                None
            }
        };
        let terminate = match signal(SignalKind::terminate()) {
            Ok(stream) => Some(stream),
            Err(error) => {
                tracing::error!(
                    event = "daemon.signal_listener_failed",
                    signal = "SIGTERM",
                    error = %error,
                    "cannot listen for SIGTERM"
                );
                None
            }
        };
        Self {
            interrupt,
            terminate,
        }
    }

    async fn recv(&mut self) -> &'static str {
        let Self {
            interrupt,
            terminate,
        } = self;
        if interrupt.is_none() && terminate.is_none() {
            return std::future::pending::<&'static str>().await;
        }
        tokio::select! {
            _ = async {
                match interrupt.as_mut() {
                    Some(stream) => {
                        if stream.recv().await.is_none() {
                            std::future::pending::<()>().await;
                        }
                    }
                    None => std::future::pending::<()>().await,
                }
            } => "SIGINT",
            _ = async {
                match terminate.as_mut() {
                    Some(stream) => {
                        if stream.recv().await.is_none() {
                            std::future::pending::<()>().await;
                        }
                    }
                    None => std::future::pending::<()>().await,
                }
            } => "SIGTERM",
        }
    }
}

#[cfg(windows)]
struct ShutdownSignals {
    receiver: tokio::sync::mpsc::UnboundedReceiver<&'static str>,
}

#[cfg(windows)]
impl ShutdownSignals {
    fn register() -> Self {
        use tokio::signal::windows;
        use tokio::sync::mpsc;

        let (sender, receiver) = mpsc::unbounded_channel();
        macro_rules! forward {
            ($signal:expr, $name:literal) => {
                if let Ok(mut signal) = $signal {
                    let sender = sender.clone();
                    tokio::spawn(async move {
                        while signal.recv().await.is_some() {
                            if sender.send($name).is_err() {
                                break;
                            }
                        }
                    });
                }
            };
        }
        forward!(windows::ctrl_c(), "CTRL_C");
        forward!(windows::ctrl_break(), "CTRL_BREAK");
        forward!(windows::ctrl_close(), "CTRL_CLOSE");
        forward!(windows::ctrl_logoff(), "CTRL_LOGOFF");
        forward!(windows::ctrl_shutdown(), "CTRL_SHUTDOWN");
        drop(sender);
        Self { receiver }
    }

    async fn recv(&mut self) -> &'static str {
        match self.receiver.recv().await {
            Some(signal) => signal,
            // Every console signal was unavailable (no console). There is
            // nothing to wait for, but returning would stop the daemon at once.
            None => std::future::pending::<&'static str>().await,
        }
    }
}

#[cfg(not(any(unix, windows)))]
struct ShutdownSignals;

#[cfg(not(any(unix, windows)))]
impl ShutdownSignals {
    fn register() -> Self {
        Self
    }

    async fn recv(&mut self) -> &'static str {
        std::future::pending::<&'static str>().await
    }
}
