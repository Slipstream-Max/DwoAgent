use std::path::Path;
use std::time::Duration;

use dwo_host::Host;
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader};

use crate::router::{MAX_MESSAGE_BYTES, read_frame, serve};

fn profile(root: &Path, model_address: Option<std::net::SocketAddr>) -> std::path::PathBuf {
    std::fs::create_dir_all(root.join(".agents")).unwrap();
    std::fs::write(root.join(".agents/SYSTEM.md"), "Test agent").unwrap();
    std::fs::create_dir_all(root.join("config/models")).unwrap();
    std::fs::create_dir_all(root.join("config/providers")).unwrap();
    std::fs::write(
        root.join("config/models/model-extra.yaml"),
        "families:\n  deepseek:\n    displayName: DeepSeek\n    models:\n      deepseek-v4-pro:\n        modelName: DeepSeek V4 Pro\n        contextWindowTokens: 1000000\n        maxOutputTokens: 384000\n        reasoning:\n          efforts: [low, high]\n          default: high\n",
    )
    .unwrap();
    let (base_url, key_line) = model_address
        .map(|address| (format!("http://{address}/v1"), "    apiKey: test\n"))
        .unwrap_or_else(|| ("https://api.deepseek.com".to_string(), ""));
    std::fs::write(
        root.join("config/providers/provider-extra.yaml"),
        format!(
            "providers:\n  deepseek:\n    displayName: DeepSeek\n    baseUrl: {base_url}\n{key_line}    enabled: true\n    models:\n      DeepSeek V4 Pro:\n        modelId: deepseek-v4-pro\n        profile: deepseek/deepseek-v4-pro\n"
        ),
    )
    .unwrap();
    let path = root.join("profile.yaml");
    std::fs::write(
        &path,
        "policyMode: full_access\nmodel:\n  default:\n    model: deepseek/deepseek-v4-pro\n",
    )
    .unwrap();
    path
}

async fn send<W: AsyncWrite + Unpin>(write: &mut W, value: Value) {
    write
        .write_all(format!("{value}\n").as_bytes())
        .await
        .unwrap();
}

async fn until<R: AsyncRead + Unpin>(
    read: &mut BufReader<R>,
    predicate: impl Fn(&Value) -> bool,
) -> Value {
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let mut line = String::new();
            assert_ne!(read.read_line(&mut line).await.unwrap(), 0);
            let value = serde_json::from_str(&line).unwrap();
            if predicate(&value) {
                return value;
            }
        }
    })
    .await
    .unwrap()
}

fn rpc(id: &str, method: &str, params: Value) -> Value {
    json!({"jsonrpc": "2.0", "id": id, "method": method, "params": params})
}

fn find_on_path(names: &[&str]) -> Option<std::path::PathBuf> {
    let path = std::env::var_os("PATH")?;
    std::env::split_paths(&path)
        .flat_map(|directory| names.iter().map(move |name| directory.join(name)))
        .find(|candidate| candidate.is_file())
}

fn dart_command(dart: &Path) -> tokio::process::Command {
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
            return tokio::process::Command::new(executable);
        }
        let mut command = tokio::process::Command::new("cmd.exe");
        command.arg("/C").arg(dart);
        return command;
    }
    tokio::process::Command::new(dart)
}

fn dart_client() -> Option<(std::path::PathBuf, std::path::PathBuf)> {
    if std::env::var_os("DWO_SKIP_DART_TEST").is_some() {
        eprintln!("skipping the Dart IPC client test: DWO_SKIP_DART_TEST is set");
        return None;
    }
    let dart = std::env::var_os("DWO_TEST_DART")
        .map(std::path::PathBuf::from)
        .or_else(|| find_on_path(&["dart.exe", "dart.bat", "dart.cmd", "dart"]));
    let script = std::env::var_os("DWO_TEST_DART_SCRIPT")
        .map(std::path::PathBuf::from)
        .or_else(|| {
            let path = Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../../desktop/packages/dwo_rpc/test/local_connection_test.dart");
            path.is_file().then_some(path)
        });
    match (dart, script) {
        (Some(dart), Some(script)) if script.is_file() => Some((dart, script)),
        (dart, script) => {
            eprintln!(
                "skipping the Dart IPC client test: dart={}, script={}; \
                 install Dart or set DWO_TEST_DART and DWO_TEST_DART_SCRIPT",
                dart.map_or_else(|| "missing".to_string(), |path| path.display().to_string()),
                script.map_or_else(|| "missing".to_string(), |path| path.display().to_string()),
            );
            None
        }
    }
}

#[tokio::test]
async fn desktop_ipc_manages_devices_without_an_interactive_terminal() {
    let root = tempfile::tempdir().unwrap();
    let host = Host::build(&profile(root.path(), None), dwo_channel_api::noop_factory())
        .await
        .unwrap();
    let id = host
        .create_session(Default::default())
        .await
        .unwrap()
        .to_string();
    let (client, server) = tokio::io::duplex(65536);
    let task = tokio::spawn(serve(server, host));
    let (read, mut write) = tokio::io::split(client);
    let mut read = BufReader::new(read);
    send(&mut write, rpc("caps", "dwo.capabilities", json!({}))).await;
    let caps = until(&mut read, |v| v["id"] == "caps").await;
    let methods = caps["result"]["methods"].as_array().unwrap();
    assert!(methods.iter().any(|v| v == "device.terminal.set"));
    assert!(methods.iter().any(|v| v == "session.killTerminal"));
    assert!(
        !methods
            .iter()
            .any(|v| v.as_str().unwrap().starts_with("terminal."))
    );

    // Even a valid session or a caller-supplied device ID cannot open a local PTY.
    send(
        &mut write,
        rpc(
            "open",
            "terminal.open",
            json!({"sessionId": id, "deviceId": "paired"}),
        ),
    )
    .await;
    let reply = until(&mut read, |v| v["id"] == "open").await;
    assert_eq!(reply["error"]["code"], "invalid_request");
    drop(write);
    drop(read);
    task.await.unwrap().unwrap();
}

#[tokio::test]
async fn watch_unwatch_subscription_and_parallel_rpc_share_one_connection() {
    let root = tempfile::tempdir().unwrap();
    let host = Host::build(&profile(root.path(), None), dwo_channel_api::noop_factory())
        .await
        .unwrap();
    let id = host
        .create_session(Default::default())
        .await
        .unwrap()
        .to_string();
    let (client, server) = tokio::io::duplex(65536);
    let task = tokio::spawn(serve(server, host.clone()));
    let (read, mut write) = tokio::io::split(client);
    let mut read = BufReader::new(read);

    send(&mut write, rpc("sub", "event.subscribe", json!({}))).await;
    let sub = until(&mut read, |v| v["id"] == "sub").await;
    assert!(sub["result"]["bootId"].as_str().is_some());
    assert!(sub.get("route").is_none());

    send(&mut write, rpc("caps", "dwo.capabilities", json!({}))).await;
    send(&mut write, rpc("health", "daemon.get", json!({}))).await;
    let mut caps_seen = false;
    let mut status_seen = false;
    while !caps_seen || !status_seen {
        let response = until(&mut read, |v| v.get("id").is_some()).await;
        assert!(response.get("route").is_none());
        if response["id"] == "caps" {
            assert_eq!(response["result"]["protocolVersion"], 4);
            caps_seen = true;
        } else if response["id"] == "health" {
            assert_eq!(response["result"]["healthy"], true);
            status_seen = true;
        }
    }

    send(&mut write, rpc("bad-watch", "session.watch", json!({}))).await;
    assert!(
        until(&mut read, |v| v["id"] == "bad-watch")
            .await
            .get("error")
            .is_some()
    );

    send(
        &mut write,
        rpc("watch", "session.watch", json!({"sessionId": id})),
    )
    .await;
    let view = until(&mut read, |v| v["id"] == "watch").await;
    assert_eq!(view["result"]["record"]["info"]["id"], id);
    assert!(view["result"].get("context").is_none());
    assert!(view["result"].get("snapshot").is_none());

    send(
        &mut write,
        rpc("unwatch", "session.unwatch", json!({"sessionId": id})),
    )
    .await;
    let unwatched = until(&mut read, |v| v["id"] == "unwatch").await;
    assert_eq!(unwatched["result"]["unwatched"], true);

    send(&mut write, rpc("after-watch", "daemon.get", json!({}))).await;
    assert_eq!(
        until(&mut read, |v| v["id"] == "after-watch").await["result"]["healthy"],
        true
    );

    let inventory = host
        .handle_request("test", "inventory", "session.list", json!({"all": true}))
        .await
        .unwrap();
    assert_eq!(inventory["sessions"][0]["loaded"], false);
    write.shutdown().await.unwrap();
    tokio::time::timeout(Duration::from_secs(2), task)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    assert!(!host.shutdown_token().is_cancelled());
    host.shutdown().await;
}

async fn read_ui_request(stream: &mut tokio::net::TcpStream) -> String {
    // The normal session includes the full tool schema. Drain its whole
    // request body before replying, or a close can reset the TCP socket.
    let mut input = BufReader::new(stream);
    let mut header = String::new();
    let mut length = 0;
    loop {
        header.clear();
        assert!(input.read_line(&mut header).await.unwrap() > 0);
        if header.trim().is_empty() {
            break;
        }
        if let Some(len) = header.to_ascii_lowercase().strip_prefix("content-length:") {
            length = len.trim().parse::<usize>().unwrap();
        }
    }
    assert!(length > 0);
    let mut request = vec![0; length];
    input.read_exact(&mut request).await.unwrap();

    String::from_utf8(request).unwrap()
}

// Exercise the root tool via real model streaming, actor dispatch, persisted
// storage and the same change event a second client subscribes to.
#[tokio::test]
async fn genui_agent_updates_one_live_page_in_place() {
    let root = tempfile::tempdir().unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let host = Host::build(
        &profile(root.path(), Some(listener.local_addr().unwrap())),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    let id = host
        .create_session(dwo_host::HostSessionOptions {
            title: Some("Genui".into()),
            ..Default::default()
        })
        .await
        .unwrap()
        .to_string();
    let (client, server) = tokio::io::duplex(65536);
    let router = tokio::spawn(serve(server, host.clone()));
    let (read, mut write) = tokio::io::split(client);
    let mut read = BufReader::new(read);
    send(
        &mut write,
        rpc(
            "sub",
            "event.subscribe",
            json!({"event":"session.genui.changed"}),
        ),
    )
    .await;
    until(&mut read, |v| v["id"] == "sub").await;
    send(
        &mut write,
        rpc(
            "run",
            "session.prompt",
            json!({"sessionId":id,"endpointId":"test","message":"创建页面，随后更新它。"}),
        ),
    )
    .await;
    let mut page = Value::Null;
    for n in 0..=2 {
        let (mut stream, _) = tokio::time::timeout(Duration::from_secs(8), listener.accept())
            .await
            .unwrap()
            .unwrap();
        let request = read_ui_request(&mut stream).await;
        if n == 0 {
            assert!(request.contains("genui_page"));
        } else {
            assert!(
                request.contains(page.as_str().unwrap()),
                "model didn't receive the page ID"
            );
        }
        let call = |args: Value| json!({"type":"function_call","name":"genui_page","call_id":format!("call_{n}"),"id":format!("fc_{n}"),"status":"completed","arguments":args.to_string()});
        let output = match n {
            0 => call(
                json!({"action":"create","title":"行程","source":"root=Col([Title(\"第一天\")])"}),
            ),
            1 => call(
                json!({"action":"update","page_id":page,"expected_revision":1,"source":"root=Col([Title(\"第二天\")])"}),
            ),
            _ => {
                json!({"type":"message","role":"assistant","content":[{"type":"output_text","text":"已更新"}]})
            }
        };
        let body = format!(
            "data: {}\n\ndata: {}\n\n",
            json!({"type":"response.output_item.done","output_index":0,"item":output}),
            json!({"type":"response.completed","response":{"status":"completed","output":[output],"usage":{"input_tokens":10,"output_tokens":2,"total_tokens":12}}})
        );
        let wire = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
            body.len()
        );
        stream.write_all(wire.as_bytes()).await.unwrap();
        stream.shutdown().await.unwrap();
        if n == 2 {
            break;
        }
        let note = until(&mut read, |v| v["method"] == "session.genui.changed").await;
        let params = &note["params"]["params"];
        if n == 0 {
            page = params["pageId"].clone();
            assert!(page.is_string());
        }
        assert_eq!(
            params,
            &json!({"sessionId":id,"pageId":page,"revision":n+1,"deleted":false})
        );
    }
    send(
        &mut write,
        rpc("lib", "session.genui.list", json!({"sessionId":id})),
    )
    .await;
    let lib = until(&mut read, |v| v["id"] == "lib").await;
    let pages = lib["result"]["pages"].as_array().unwrap();
    assert_eq!(pages.len(), 1);
    assert_eq!(pages[0]["pageId"], page);
    assert_eq!(pages[0]["source"], "root=Col([Title(\"第二天\")])");
    write.shutdown().await.unwrap();
    router.await.unwrap().unwrap();
    host.shutdown().await;
}

#[tokio::test]
async fn openui_replays_real_assistant_content_and_broadcasts_only_the_revision() {
    let root = tempfile::tempdir().unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let host = Host::build(
        &profile(root.path(), Some(listener.local_addr().unwrap())),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    let id = host
        .create_session(dwo_host::HostSessionOptions {
            title: Some("Genui".into()),
            ..Default::default()
        })
        .await
        .unwrap()
        .to_string();
    let unrelated = host
        .create_session(Default::default())
        .await
        .unwrap()
        .to_string();
    let model = tokio::spawn(async move {
        let (mut stream, _) = listener.accept().await.unwrap();
        read_ui_request(&mut stream).await;
        let answer = "前言\n~~~openui-lang\nroot = Stack([CardHeader(\"行程\"),Input(\"date\",\"日期\")])\n~~~\n后记";
        let body = format!(
            "data: {}\n\ndata: {}\n\n",
            json!({"type":"response.output_text.delta","delta":answer}),
            json!({"type":"response.completed","response":{"status":"completed",
                "output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":answer}]}],
                "usage":{"input_tokens":10,"output_tokens":2,"total_tokens":12}}})
        );
        let wire = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
            body.len()
        );
        stream.write_all(wire.as_bytes()).await.unwrap();
    });
    let (client, server) = tokio::io::duplex(65536);
    let (observer, other) = tokio::io::duplex(65536);
    let router = tokio::spawn(serve(server, host.clone()));
    let observer_router = tokio::spawn(serve(other, host.clone()));
    let (read, mut write) = tokio::io::split(client);
    let (events, mut subscribe) = tokio::io::split(observer);
    let mut events = BufReader::new(events);
    let mut read = BufReader::new(read);
    send(
        &mut subscribe,
        rpc(
            "watch",
            "event.subscribe",
            json!({"event":"session.openui.changed"}),
        ),
    )
    .await;
    let watch = until(&mut events, |v| v["id"] == "watch").await;
    assert!(watch["result"].is_object(), "{watch}");
    send(
        &mut write,
        rpc(
            "prompt",
            "session.prompt",
            json!({"sessionId":id,"endpointId":"test","message":"出行方案"}),
        ),
    )
    .await;
    let prompt = until(&mut read, |v| v["id"] == "prompt").await;
    assert!(prompt["error"].is_null(), "{prompt}");
    let view = tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            send(
                &mut write,
                rpc("list", "session.openui.list", json!({"sessionId":id})),
            )
            .await;
            let page = until(&mut read, |v| v["id"] == "list").await;
            assert!(page["error"].is_null(), "{page}");
            if !page["result"]["views"][0].is_null() {
                break page["result"]["views"][0].clone();
            }
            tokio::time::sleep(Duration::from_millis(30)).await;
        }
    })
    .await;
    if view.is_err() {
        send(
            &mut write,
            rpc("debug", "session.get", json!({"sessionId":id})),
        )
        .await;
        let debug = until(&mut read, |v| v["id"] == "debug").await;
        panic!(
            "OpenUI response not persisted, provider done={}, session={debug}",
            model.is_finished()
        );
    }
    let view = view.unwrap();
    assert_eq!(
        view["source"],
        "root = Stack([CardHeader(\"行程\"),Input(\"date\",\"日期\")])\n"
    );
    assert_eq!(view["overrides"], json!({}));
    let patch = json!({"messageId":view["messageId"],"blockIndex":0,"expectedRevision":0,"set":{"date":"1 月 3 日"}});
    send(
        &mut write,
        rpc(
            "wrong",
            "session.openui.update",
            json!({"sessionId":unrelated,"patch":patch}),
        ),
    )
    .await;
    assert!(until(&mut read, |v| v["id"] == "wrong").await["error"].is_object());
    send(
        &mut write,
        rpc(
            "save",
            "session.openui.update",
            json!({"sessionId":id,"patch":patch}),
        ),
    )
    .await;
    let saved = until(&mut read, |v| v["id"] == "save").await;
    assert_eq!(saved["result"]["applied"], true, "{saved}");
    let event = until(&mut events, |v| v["method"] == "session.openui.changed").await;
    assert_eq!(
        event["params"]["params"],
        json!({"sessionId":id,"messageId":view["messageId"],"blockIndex":0,"revision":1})
    );
    send(
        &mut subscribe,
        rpc(
            "fetch",
            "session.openui.list",
            json!({"sessionId":id,"messageId":view["messageId"]}),
        ),
    )
    .await;
    let fetched = until(&mut events, |v| v["id"] == "fetch").await;
    assert_eq!(fetched["result"]["views"][0]["overrides"], patch["set"]);
    send(
        &mut subscribe,
        rpc(
            "pages",
            "event.subscribe",
            json!({"event":"session.genui.changed"}),
        ),
    )
    .await;
    let watcher = until(&mut events, |v| v["id"] == "pages").await;
    assert!(watcher["result"].is_object(), "{watcher}");
    send(
        &mut write,
        rpc("empty", "session.genui.list", json!({"sessionId":id})),
    )
    .await;
    let empty = until(&mut read, |v| v["id"] == "empty").await;
    assert_eq!(empty["result"]["pages"], json!([]), "{empty}");
    send(&mut write,rpc("pin","session.genui.manage",json!({"sessionId":id,"command":{"action":"save","messageId":view["messageId"],"blockIndex":0,"title":"行程"}}))).await;
    let pinned = until(&mut read, |v| v["id"] == "pin").await;
    let key = &pinned["result"]["page"]["pageId"];
    assert_eq!(pinned["result"]["changed"], true, "{pinned}");
    let note = until(&mut events, |v| v["method"] == "session.genui.changed").await;
    assert_eq!(
        note["params"]["params"],
        json!({"sessionId":id,"pageId":key,"revision":1,"stateRevision":0,"deleted":false})
    );
    send(
        &mut subscribe,
        rpc(
            "lookup",
            "session.genui.list",
            json!({"sessionId":id,"pageId":key}),
        ),
    )
    .await;
    let lookup = until(&mut events, |v| v["id"] == "lookup").await;
    assert_eq!(lookup["result"]["pages"][0]["overrides"], patch["set"]);
    assert_eq!(lookup["result"]["pages"][0]["source"], view["source"]);
    write.shutdown().await.unwrap();
    subscribe.shutdown().await.unwrap();
    router.await.unwrap().unwrap();
    observer_router.await.unwrap().unwrap();
    model.await.unwrap();
    host.shutdown().await;
}

#[tokio::test]
async fn shutdown_rpc_delivers_its_response_before_closing_the_connection() {
    let root = tempfile::tempdir().unwrap();
    let host = Host::build(&profile(root.path(), None), dwo_channel_api::noop_factory())
        .await
        .unwrap();
    let shutdown = host.shutdown_token();
    let (client, server) = tokio::io::duplex(8192);
    let router = tokio::spawn(serve(server, host.clone()));
    let (read, mut write) = tokio::io::split(client);
    let mut read = BufReader::new(read);

    send(&mut write, rpc("shutdown", "daemon.stop", json!({}))).await;
    let response = tokio::time::timeout(
        Duration::from_secs(1),
        until(&mut read, |value| value["id"] == "shutdown"),
    )
    .await
    .expect("shutdown acknowledgement must not wait for timeout");
    assert_eq!(response["result"], json!({"stopping": true}));
    tokio::time::timeout(Duration::from_secs(1), shutdown.cancelled())
        .await
        .expect("daemon shutdown should follow the acknowledgement");
    tokio::time::timeout(Duration::from_secs(2), router)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    host.shutdown().await;
}

#[tokio::test]
async fn btw_streams_from_provider_before_the_final_response() {
    let root = tempfile::tempdir().unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let host = Host::build(
        &profile(root.path(), Some(listener.local_addr().unwrap())),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    let id = host.create_session(Default::default()).await.unwrap();
    let (done, wait) = tokio::sync::oneshot::channel();
    let model = tokio::spawn(async move {
        let (mut stream, _) = listener.accept().await.unwrap();
        let mut request = [0; 8192];
        assert!(stream.read(&mut request).await.unwrap() > 0);
        let first = format!(
            "data: {}\n\n",
            json!({"type":"response.output_text.delta","delta":"第一段"})
        );
        let last = format!(
            "data: {}\n\ndata: {}\n\n",
            json!({"type":"response.output_text.delta","delta":"第二段"}),
            json!({"type":"response.completed","response":{"status":"completed",
                "output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"第一段第二段"}]}],
                "usage":{"input_tokens":10,"output_tokens":2,"total_tokens":12}}})
        );
        let header = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            first.len() + last.len()
        );
        stream
            .write_all(format!("{header}{first}").as_bytes())
            .await
            .unwrap();
        // The provider cannot possibly complete until the client sees text.
        wait.await.unwrap();
        stream.write_all(last.as_bytes()).await.unwrap();
    });
    let (client, server) = tokio::io::duplex(65536);
    let router = tokio::spawn(serve(server, host.clone()));
    let (read, mut write) = tokio::io::split(client);
    let mut read = BufReader::new(read);
    send(
        &mut write,
        rpc(
            "ask",
            "session.btw",
            json!({
                "sessionId":id.to_string(), "requestId":"q", "stream":true,
                "question":"解释一下", "history":[], "context":"父会话"
            }),
        ),
    )
    .await;
    let first = until(&mut read, |_| true).await;
    assert_eq!(first["method"], "session.btw.delta", "{first}");
    assert_eq!(
        first["params"],
        json!({"sessionId":id.to_string(),"requestId":"q","text":"第一段"})
    );
    done.send(()).unwrap();
    assert_eq!(until(&mut read, |_| true).await["params"]["text"], "第二段");
    assert_eq!(
        until(&mut read, |v| v["id"] == "ask").await["result"]["answer"],
        "第一段第二段"
    );
    write.shutdown().await.unwrap();
    router.await.unwrap().unwrap();
    model.await.unwrap();
    host.shutdown().await;
}

#[tokio::test]
async fn pending_chat_does_not_block_management_or_cancel_on_disconnect() {
    let root = tempfile::tempdir().unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let (accepted, ready) = tokio::sync::oneshot::channel();
    let model = tokio::spawn(async move {
        let (mut stream, _) = listener.accept().await.unwrap();
        let mut bytes = [0_u8; 4096];
        let _ = stream.read(&mut bytes).await;
        let _ = accepted.send(());
        std::future::pending::<()>().await;
    });
    let host = Host::build(
        &profile(root.path(), Some(address)),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    let id = host.create_session(Default::default()).await.unwrap();
    let (client, server) = tokio::io::duplex(65536);
    let router = tokio::spawn(serve(server, host.clone()));
    let (read, mut write) = tokio::io::split(client);
    let mut read = BufReader::new(read);

    send(
        &mut write,
        rpc(
            "prompt",
            "session.prompt",
            json!({
                "sessionId": id.to_string(),
                "endpointId": "test-client",
                "message": "test"
            }),
        ),
    )
    .await;
    until(&mut read, |v| v["id"] == "prompt").await;
    tokio::time::timeout(Duration::from_secs(5), ready)
        .await
        .unwrap()
        .unwrap();
    send(&mut write, rpc("alive", "daemon.get", json!({}))).await;
    assert_eq!(
        until(&mut read, |v| v["id"] == "alive").await["result"]["healthy"],
        true
    );
    write.shutdown().await.unwrap();
    tokio::time::timeout(Duration::from_secs(2), router)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    let status = host
        .handle_request(
            "test",
            "status",
            "session.get",
            json!({"sessionId": id.to_string()}),
        )
        .await
        .unwrap();
    assert_eq!(
        status["phase"], "running",
        "disconnect cancelled the accepted turn"
    );
    host.shutdown().await;
    model.abort();
}

#[tokio::test]
async fn frame_reader_survives_cancellation_and_rejects_oversize() {
    let (mut writer, reader) = tokio::io::duplex(64);
    let mut reader = BufReader::new(reader);
    let mut frame = Vec::new();
    writer.write_all(b"{\"x\":").await.unwrap();
    assert!(
        tokio::time::timeout(
            Duration::from_millis(10),
            read_frame(&mut reader, &mut frame)
        )
        .await
        .is_err()
    );
    writer
        .write_all("\"你好\"}\n{\"next\":true}\n".as_bytes())
        .await
        .unwrap();
    assert!(read_frame(&mut reader, &mut frame).await.unwrap());
    assert_eq!(
        serde_json::from_slice::<Value>(&frame).unwrap()["x"],
        "你好"
    );
    frame.clear();
    assert!(read_frame(&mut reader, &mut frame).await.unwrap());
    assert_eq!(
        serde_json::from_slice::<Value>(&frame).unwrap()["next"],
        true
    );
    frame = vec![b'x'; MAX_MESSAGE_BYTES];
    writer.write_all(b"x").await.unwrap();
    assert!(read_frame(&mut reader, &mut frame).await.is_err());
}

#[tokio::test]
async fn native_dart_client_uses_real_local_listener_without_helper_processes() {
    let Some((dart, script)) = dart_client() else {
        return;
    };
    let root = tempfile::tempdir().unwrap();
    let host = Host::build(&profile(root.path(), None), dwo_channel_api::noop_factory())
        .await
        .unwrap();
    #[cfg(windows)]
    let endpoint = format!(r"\\.\pipe\dwo-test-{}", uuid::Uuid::new_v4());
    #[cfg(unix)]
    let endpoint = root.path().join("test.sock").to_string_lossy().into_owned();
    let server_host = host.clone();
    let server =
        crate::ipc::serve_at_with(host.shutdown_token(), &endpoint, move |stream, _peer| {
            serve(stream, server_host.clone())
        });
    let client = async {
        tokio::time::sleep(Duration::from_millis(100)).await;
        let mut command = dart_command(&dart);
        command.arg(&script).arg(&endpoint);
        let result = tokio::time::timeout(Duration::from_secs(30), command.output()).await;
        host.shutdown_token().cancel();
        let output = result.unwrap().unwrap();
        assert!(
            output.status.success(),
            "stdout={} stderr={}",
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr)
        );
    };
    let (server, _) = tokio::join!(server, client);
    server.unwrap();
    host.shutdown().await;
}
