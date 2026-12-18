#![allow(clippy::unwrap_used)]

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::UnixListener;
use tokio::sync::mpsc;

use super::*;

/// Fake herdr: answers each connection's single request line with the next
/// scripted reply lines, then closes. Requests are forwarded on the channel.
struct FakeServer {
    _dir: tempfile::TempDir,
    path: PathBuf,
    requests: mpsc::UnboundedReceiver<Value>,
    accepts: Arc<AtomicUsize>,
}

impl FakeServer {
    fn start(replies: Vec<Vec<String>>) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("herdr.sock");
        let listener = UnixListener::bind(&path).unwrap();
        let (tx, requests) = mpsc::unbounded_channel();
        let accepts = Arc::new(AtomicUsize::new(0));
        let counter = accepts.clone();
        tokio::spawn(async move {
            for lines in replies {
                let (stream, _) = listener.accept().await.unwrap();
                counter.fetch_add(1, Ordering::SeqCst);
                let mut stream = BufReader::new(stream);
                let mut req = String::new();
                stream.read_line(&mut req).await.unwrap();
                tx.send(serde_json::from_str(&req).unwrap()).unwrap();
                for line in lines {
                    stream.get_mut().write_all(line.as_bytes()).await.unwrap();
                    stream.get_mut().write_all(b"\n").await.unwrap();
                }
                // Dropping the stream closes the connection, like herdr does.
            }
        });
        Self {
            _dir: dir,
            path,
            requests,
            accepts,
        }
    }

    fn client(&self) -> HerdrClient {
        HerdrClient::new(&self.path)
            .with_timeouts(Duration::from_millis(500), Duration::from_millis(500))
    }
}

fn one(line: Value) -> Vec<String> {
    vec![line.to_string()]
}

const AGENT: &str = r#"{"terminal_id":"term_1","name":"craft1","agent":"claude",
  "terminal_title":"✳ Craft1","terminal_title_stripped":"Craft1","agent_status":"idle",
  "agent_session":{"source":"herdr:claude","agent":"claude","kind":"id","value":"df46"},
  "workspace_id":"w1","tab_id":"w1:t3","pane_id":"w1:pE","focused":false,
  "state_change_seq":780,"cwd":"/home/x","foreground_cwd":"/home/x/sub","revision":3,
  "some_future_field":{"nested":true}}"#;

#[tokio::test]
async fn ping_sends_request_shape_and_parses_pong() {
    let mut srv = FakeServer::start(vec![one(json!({
        "id": "pocket:ping",
        "result": {"type": "pong", "version": "0.9.1", "protocol": 22,
                   "capabilities": {"live_handoff": true}}
    }))]);
    let pong = srv.client().ping().await.unwrap();
    assert_eq!(pong.version, "0.9.1");
    assert_eq!(pong.protocol, PROTOCOL);

    let req = srv.requests.recv().await.unwrap();
    assert_eq!(req["method"], "ping");
    assert_eq!(req["params"], json!({}));
    assert!(req["id"].is_string());
}

#[tokio::test]
async fn agent_list_parses_and_ignores_unknown_fields() {
    let agent: Value = serde_json::from_str(AGENT).unwrap();
    let mut no_session = agent.clone();
    no_session.as_object_mut().unwrap().remove("agent_session");
    no_session["agent_status"] = json!("thinking_hard");
    no_session["pane_id"] = json!("w4:p1");

    let srv = FakeServer::start(vec![one(json!({
        "id": "x", "result": {"type": "agent_list", "agents": [agent, no_session]}
    }))]);
    let agents = srv.client().agent_list().await.unwrap();
    assert_eq!(agents.len(), 2);
    let a = &agents[0];
    assert_eq!(a.pane_id, "w1:pE");
    assert_eq!(a.agent.as_deref(), Some("claude"));
    assert_eq!(a.agent_status, AgentStatus::Idle);
    assert_eq!(a.agent_session.as_ref().unwrap().value, "df46");
    assert_eq!(a.terminal_title_stripped.as_deref(), Some("Craft1"));
    assert_eq!(a.foreground_cwd.as_deref(), Some("/home/x/sub"));
    assert_eq!(a.state_change_seq, 780);
    assert_eq!(agents[1].agent_session, None);
    assert_eq!(agents[1].agent_status, AgentStatus::Unknown);
}

#[tokio::test]
async fn each_request_uses_a_fresh_connection() {
    let agent: Value = serde_json::from_str(AGENT).unwrap();
    let mut srv = FakeServer::start(vec![
        one(json!({"id": "a", "result": {"type": "agent_info", "agent": agent}})),
        one(json!({"id": "b", "result": {"type": "pane_read", "read": {
            "pane_id": "w1:pE", "workspace_id": "w1", "tab_id": "w1:t3",
            "source": "visible", "format": "text", "text": "secret-ish", "revision": 0,
            "truncated": true}}})),
        one(json!({"id": "c", "result": {"type": "ok"}})),
    ]);
    let client = srv.client();

    assert_eq!(client.agent_get("craft1").await.unwrap().pane_id, "w1:pE");
    let read = client
        .agent_read("w1:pE", ReadSource::Visible, Some(40))
        .await
        .unwrap();
    assert_eq!(read.text, "secret-ish");
    assert!(read.truncated);
    assert!(!format!("{read:?}").contains("secret-ish"));
    client.agent_send_keys("w1:pE", &["esc"]).await.unwrap();
    assert_eq!(srv.accepts.load(Ordering::SeqCst), 3);

    let get = srv.requests.recv().await.unwrap();
    assert_eq!(get["method"], "agent.get");
    assert_eq!(get["params"], json!({"target": "craft1"}));
    let read = srv.requests.recv().await.unwrap();
    assert_eq!(
        read["params"],
        json!({"target": "w1:pE", "source": "visible", "lines": 40})
    );
    let keys = srv.requests.recv().await.unwrap();
    assert_eq!(keys["method"], "agent.send_keys");
    assert_eq!(keys["params"], json!({"target": "w1:pE", "keys": ["esc"]}));
}

#[tokio::test]
async fn prompt_without_wait_and_blocked_error() {
    let mut srv = FakeServer::start(vec![one(json!({
        "id": "pocket:agent.prompt",
        "error": {"code": "agent_blocked", "message": "agent is blocked"}
    }))]);
    let err = srv.client().agent_prompt("w1:pE", "hi").await.unwrap_err();
    assert!(err.is_agent_blocked());
    assert!(!err.is_not_found());

    let req = srv.requests.recv().await.unwrap();
    assert_eq!(req["method"], "agent.prompt");
    assert_eq!(req["params"], json!({"target": "w1:pE", "text": "hi"}));
}

#[tokio::test]
async fn error_with_empty_id_is_mapped() {
    let srv = FakeServer::start(vec![one(json!({
        "id": "", "error": {"code": "invalid_request", "message": "unknown variant"}
    }))]);
    let err = srv.client().call::<Value>("bogus.method", json!({})).await;
    match err {
        Err(e @ Error::Herdr { .. }) => {
            assert!(e.is_invalid_request());
            assert_eq!(e.code(), Some("invalid_request"));
        }
        other => panic!("unexpected {other:?}"),
    }
}

#[tokio::test]
async fn pane_process_info_parses_pids() {
    let mut srv = FakeServer::start(vec![one(json!({
        "id": "x", "result": {"type": "pane_process_info", "process_info": {
            "pane_id": "w1:p1", "shell_pid": 9940, "foreground_process_group_id": 10071,
            "foreground_processes": [{"pid": 10071, "name": "claude", "cwd": "/home/x",
                                      "argv": ["claude"], "cmdline": "claude"}]}}
    }))]);
    let info = srv.client().pane_process_info("w1:p1").await.unwrap();
    assert_eq!(info.shell_pid, Some(9940));
    assert_eq!(info.foreground_processes[0].pid, 10071);
    assert_eq!(info.foreground_processes[0].name, "claude");
    let req = srv.requests.recv().await.unwrap();
    assert_eq!(req["method"], "pane.process_info");
    assert_eq!(req["params"], json!({"pane_id": "w1:p1"}));
}

#[tokio::test]
async fn closed_without_response_is_protocol_error() {
    let srv = FakeServer::start(vec![vec![]]);
    let err = srv.client().ping().await.unwrap_err();
    assert!(matches!(err, Error::Protocol(_)), "{err:?}");
}

#[tokio::test]
async fn garbage_response_is_protocol_error() {
    let srv = FakeServer::start(vec![vec!["not json".into()]]);
    let err = srv.client().ping().await.unwrap_err();
    assert!(matches!(err, Error::Protocol(_)), "{err:?}");
}

#[tokio::test]
async fn silent_server_times_out() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("herdr.sock");
    let listener = UnixListener::bind(&path).unwrap();
    let hold = tokio::spawn(async move {
        let (_stream, _) = listener.accept().await.unwrap();
        tokio::time::sleep(Duration::from_secs(5)).await;
    });
    let client =
        HerdrClient::new(&path).with_timeouts(Duration::from_secs(1), Duration::from_millis(100));
    let err = client.ping().await.unwrap_err();
    assert!(
        matches!(err, Error::Timeout { method: "ping", .. }),
        "{err:?}"
    );
    hold.abort();
}

#[tokio::test]
async fn missing_socket_is_io_error() {
    let dir = tempfile::tempdir().unwrap();
    let err = HerdrClient::new(dir.path().join("nope.sock"))
        .ping()
        .await
        .unwrap_err();
    assert!(matches!(err, Error::Io(_)), "{err:?}");
}

#[tokio::test]
async fn subscribe_streams_events_until_close() {
    let mut srv = FakeServer::start(vec![vec![
        json!({"id": "pocket:events.subscribe", "result": {"type": "subscription_started"}})
            .to_string(),
        json!({"event": "pane.agent_status_changed", "data": {
            "pane_id": "w1:pE", "workspace_id": "w1", "agent_status": "blocked",
            "agent": "claude", "display_agent": null, "title": null, "state_labels": {}}})
        .to_string(),
        String::new(),
        json!({"event": "pane.created", "data": {"pane": {"pane_id": "w1:pZ"}}}).to_string(),
        json!({"id": "pocket:events.subscribe",
               "error": {"code": "events_lost", "message": "subscriber lagged"}})
        .to_string(),
    ]]);
    let mut events = srv
        .client()
        .subscribe(vec![
            Subscription::agent_status("w1:pE"),
            Subscription::AgentStatusChanged {
                pane_id: "w1:pF".into(),
                agent_status: Some(AgentStatus::Blocked),
            },
            Subscription::PaneCreated,
        ])
        .await
        .unwrap();

    let req = srv.requests.recv().await.unwrap();
    assert_eq!(req["method"], "events.subscribe");
    assert_eq!(
        req["params"],
        json!({"subscriptions": [
            {"type": "pane.agent_status_changed", "pane_id": "w1:pE"},
            {"type": "pane.agent_status_changed", "pane_id": "w1:pF", "agent_status": "blocked"},
            {"type": "pane.created"},
        ]})
    );

    match events.next().await.unwrap().unwrap() {
        Event::AgentStatusChanged(e) => {
            assert_eq!(e.pane_id, "w1:pE");
            assert_eq!(e.agent_status, AgentStatus::Blocked);
        }
        other => panic!("unexpected {other:?}"),
    }
    let created = events.next().await.unwrap().unwrap();
    assert_eq!(created.name(), "pane.created");
    assert_eq!(created.pane_id(), Some("w1:pZ"));
    assert!(events.next().await.unwrap().unwrap_err().is_events_lost());
    assert!(events.next().await.is_none());
}

#[tokio::test]
async fn subscribe_rejection_is_an_error() {
    let srv = FakeServer::start(vec![one(json!({
        "id": "", "error": {"code": "invalid_request", "message": "missing field pane_id"}
    }))]);
    let err = srv
        .client()
        .subscribe(vec![Subscription::PaneClosed])
        .await
        .err()
        .unwrap();
    assert!(err.is_invalid_request());
}

#[tokio::test]
async fn starting_an_agent_sends_tab_and_start_params() {
    let agent: Value = serde_json::from_str(AGENT).unwrap();
    let mut srv = FakeServer::start(vec![
        one(json!({"id": "x", "result": {"type": "tab_created",
            "tab": {"tab_id": "w1:t9", "label": "new"},
            "root_pane": {"pane_id": "w1:p9", "terminal_id": "term_9"}}})),
        one(
            json!({"id": "x", "result": {"type": "agent_started", "agent": agent, "argv": ["claude"]}}),
        ),
        one(json!({"id": "x", "error": {"code": "agent_pane_busy", "message": "no shell"}})),
        one(json!({"id": "x", "result": {"type": "ok"}})),
    ]);
    let client = srv.client();
    let tab = client
        .tab_create(Some("w1"), Path::new("/home/x"), "new", &BTreeMap::new())
        .await
        .unwrap();
    assert_eq!(tab.tab.tab_id, "w1:t9");
    assert_eq!(tab.root_pane.pane_id, "w1:p9");
    let req = srv.requests.recv().await.unwrap();
    assert_eq!(req["method"], "tab.create");
    assert_eq!(
        req["params"],
        json!({"workspace_id": "w1", "cwd": "/home/x", "label": "new", "focus": false})
    );

    let args = ["--permission-mode", "manual"];
    let started = client
        .agent_start("pocket-1", "claude", "w1:p9", &args)
        .await
        .unwrap();
    assert_eq!(started.terminal_id, "term_1");
    let req = srv.requests.recv().await.unwrap();
    assert_eq!(req["method"], "agent.start");
    assert_eq!(
        req["params"],
        json!({"name": "pocket-1", "kind": "claude", "pane_id": "w1:p9",
               "args": ["--permission-mode", "manual"]})
    );

    let err = client
        .agent_start("pocket-2", "claude", "w1:p9", &args)
        .await
        .unwrap_err();
    assert!(err.is_pane_busy());
    srv.requests.recv().await.unwrap();

    client.pane_close("w1:p9").await.unwrap();
    let req = srv.requests.recv().await.unwrap();
    assert_eq!(req["method"], "pane.close");
    assert_eq!(req["params"], json!({"pane_id": "w1:p9"}));
}

#[tokio::test]
async fn creating_a_workspace_and_naming_its_tab() {
    let mut srv = FakeServer::start(vec![
        one(
            json!({"id": "x", "result": {"type": "workspace_list", "workspaces": [
            {"workspace_id": "w1", "label": "Setup", "number": 1, "focused": false,
             "pane_count": 1, "tab_count": 1, "active_tab_id": "w1:t1", "agent_status": "idle"}]}}),
        ),
        one(json!({"id": "x", "result": {"type": "workspace_created",
            "workspace": {"workspace_id": "w2", "label": "rea"},
            "tab": {"tab_id": "w2:t1", "label": "1"},
            "root_pane": {"pane_id": "w2:p1"}}})),
        one(json!({"id": "x", "result": {"type": "ok"}})),
        one(json!({"id": "x", "error": {"code": "pane_not_found", "message": "gone"}})),
    ]);
    let client = srv.client();
    let workspaces = client.workspace_list().await.unwrap();
    assert_eq!(workspaces[0].label, "Setup");
    srv.requests.recv().await.unwrap();

    let created = client
        .workspace_create(Path::new("/home/x/rea"), "rea", &BTreeMap::new())
        .await
        .unwrap();
    assert_eq!(created.workspace.workspace_id, "w2");
    assert_eq!(created.root_pane.pane_id, "w2:p1");
    let req = srv.requests.recv().await.unwrap();
    assert_eq!(req["method"], "workspace.create");
    assert_eq!(
        req["params"],
        json!({"cwd": "/home/x/rea", "label": "rea", "focus": false})
    );

    client.tab_rename("w2:t1", "rea").await.unwrap();
    let req = srv.requests.recv().await.unwrap();
    assert_eq!(req["method"], "tab.rename");
    assert_eq!(req["params"], json!({"tab_id": "w2:t1", "label": "rea"}));

    let err = client.pane_close("w2:p1").await.unwrap_err();
    assert!(err.is_not_found());
}

#[tokio::test]
async fn splitting_a_pane_with_env() {
    let mut srv = FakeServer::start(vec![one(
        json!({"id": "x", "result": {"type": "pane_split",
            "pane": {"pane_id": "w1:p4", "terminal_id": "term_4"}}}),
    )]);
    let client = srv.client();
    let env = BTreeMap::from([("TOKEN".to_owned(), "t".to_owned())]);
    let pane = client
        .pane_split("w1:p1", SplitDirection::Right, Path::new("/home/x"), &env)
        .await
        .unwrap();
    assert_eq!(pane.pane_id, "w1:p4");
    let req = srv.requests.recv().await.unwrap();
    assert_eq!(req["method"], "pane.split");
    assert_eq!(
        req["params"],
        json!({"target_pane_id": "w1:p1", "direction": "right", "cwd": "/home/x",
               "focus": false, "env": {"TOKEN": "t"}})
    );
}

#[test]
fn claude_by_name_or_by_how_it_was_started() {
    let process = |name: &str, argv0: Option<&str>, argv: &[&str]| PaneProcess {
        pid: 1,
        name: name.into(),
        argv0: argv0.map(Into::into),
        argv: argv.iter().map(|a| (*a).into()).collect(),
        cwd: None,
    };
    assert!(process("claude", None, &[]).is_claude());
    // macOS, native installer: the process is named after the version file.
    assert!(process("2.1.319", Some("claude"), &["claude"]).is_claude());
    assert!(
        process(
            "2.1.319",
            None,
            &["/Users/u/.local/bin/claude", "--resume", "x"]
        )
        .is_claude()
    );
    assert!(!process("node", Some("node"), &["node", "/x/codegraph", "serve"]).is_claude());
    assert!(!process("claude-helper", None, &["claude-helper"]).is_claude());
}
