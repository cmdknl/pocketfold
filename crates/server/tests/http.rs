use std::net::SocketAddr;
use std::sync::{Arc, Mutex};

use async_trait::async_trait;
use axum::Router;
use axum::body::Body;
use axum::extract::connect_info::MockConnectInfo;
use axum::http::{Method, Request, StatusCode};
use futures_util::StreamExt;
use http_body_util::BodyExt;
use pocket_api::{
    Agent, AgentList, AgentStatus, FullToolOutput, MessagePage, Pending, PermissionMode, Project,
    ProjectList, Quest, QuestList, QuestStage, QuestStats, RespondRequest, StartQuestRequest,
    StartedAgent, StartedQuest, Stats, StreamEvent, UploadedImage,
};
use pocket_core::{PocketService, QuestTool, Result, ServiceError};
use pocket_server::{Config, LOGIN_HEADER, app, quest_tools_app};
use serde_json::{Value, json};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::sync::broadcast;
use tower::ServiceExt;

const LOGIN: &str = "owner@example.com";

/// Agent ids select behaviour: `ok`, `missing`, `blocked`, `idle`, `broken`, `bad`.
struct Mock {
    events: broadcast::Sender<StreamEvent>,
    last_limit: Mutex<Option<usize>>,
}

fn outcome(agent: &str) -> Result<()> {
    match agent {
        "ok" => Ok(()),
        "missing" => Err(ServiceError::AgentNotFound),
        "blocked" => Err(ServiceError::AgentBlocked),
        "idle" => Err(ServiceError::NotPending),
        "notx" => Err(ServiceError::NoTranscript),
        "bad" => Err(ServiceError::BadRequest("nope".into())),
        _ => Err(ServiceError::Upstream("socket /secret/path refused".into())),
    }
}

#[async_trait]
impl PocketService for Mock {
    async fn list_agents(&self) -> Result<AgentList> {
        Ok(AgentList { agents: vec![] })
    }
    async fn messages(
        &self,
        agent: &str,
        _before: Option<&str>,
        limit: usize,
    ) -> Result<MessagePage> {
        *self.last_limit.lock().expect("lock") = Some(limit);
        outcome(agent)?;
        Ok(MessagePage {
            messages: vec![],
            next_before: None,
        })
    }
    async fn full_tool_output(&self, agent: &str, message: &str) -> Result<FullToolOutput> {
        outcome(agent)?;
        if message != "m1" {
            return Err(ServiceError::MessageNotFound);
        }
        Ok(FullToolOutput {
            id: message.into(),
            text: "out".into(),
        })
    }
    async fn prompt(
        &self,
        agent: &str,
        _text: &str,
        _images: &[String],
        direct: bool,
    ) -> Result<()> {
        if agent == "member" && !direct {
            return Err(ServiceError::MemberNeedsDirect);
        }
        outcome(if agent == "member" { "ok" } else { agent })
    }
    async fn pending(&self, agent: &str) -> Result<Pending> {
        outcome(agent)?;
        Ok(Pending {
            fingerprint: "fp".into(),
            screen: "Allow?".into(),
            options: vec![],
            kind: None,
            tool: None,
            subject: None,
        })
    }
    async fn respond(&self, agent: &str, _response: RespondRequest) -> Result<()> {
        outcome(agent)
    }
    fn list_projects(&self) -> ProjectList {
        ProjectList {
            projects: vec![Project { key: "ok".into() }],
        }
    }
    async fn start_agent(
        &self,
        project: &str,
        prompt: Option<&str>,
        images: &[String],
    ) -> Result<StartedAgent> {
        match project {
            "ok" => Ok(StartedAgent {
                agent: Agent {
                    id: "new".into(),
                    title: "New".into(),
                    project: "ok".into(),
                    worktree: None,
                    status: AgentStatus::Idle,
                    permission_mode: PermissionMode::Manual,
                    last_activity: None,
                    has_transcript: false,
                    quest: None,
                    role: None,
                },
                prompt_sent: prompt.is_some() || !images.is_empty(),
            }),
            "unknown" => Err(ServiceError::ProjectNotFound),
            "dialog" => Err(ServiceError::ProjectNotReady),
            "busy" => Err(ServiceError::StartInProgress),
            _ => Err(ServiceError::Upstream("socket /secret/path refused".into())),
        }
    }
    async fn close_agent(&self, agent: &str) -> Result<()> {
        outcome(agent)
    }
    fn upload_image(&self, content_type: &str, bytes: &[u8]) -> Result<UploadedImage> {
        match content_type {
            "image/png" => Ok(UploadedImage {
                id: format!("img{}", bytes.len()),
            }),
            _ => Err(ServiceError::BadRequest("not an image".into())),
        }
    }
    async fn stats(&self) -> Result<Stats> {
        Err(ServiceError::StatsNotReady)
    }

    fn subscribe(&self) -> broadcast::Receiver<StreamEvent> {
        self.events.subscribe()
    }

    async fn list_quests(&self) -> Result<QuestList> {
        Ok(QuestList {
            quests: vec![quest()],
        })
    }

    async fn start_quest(&self, request: &StartQuestRequest) -> Result<StartedQuest> {
        match request.project.as_str() {
            "unknown" => Err(ServiceError::ProjectNotFound),
            "bad" => Err(ServiceError::BadRequest(
                "exactly one role must lead".into(),
            )),
            _ => Err(ServiceError::StartInProgress),
        }
    }

    async fn brief_ok(&self, quest_id: &str) -> Result<Quest> {
        match quest_id {
            "q1" => Ok(quest()),
            "q2" => Err(ServiceError::WrongStage(
                "the brief was already agreed".into(),
            )),
            _ => Err(ServiceError::QuestNotFound),
        }
    }

    async fn close_quest(&self, quest_id: &str) -> Result<()> {
        match quest_id {
            "q1" => Ok(()),
            _ => Err(ServiceError::QuestNotFound),
        }
    }

    async fn quest_tool(&self, token: &str, tool: QuestTool) -> Result<String> {
        assert_eq!(token, "good");
        match tool {
            QuestTool::StartMembers { .. } => Err(ServiceError::BadRequest(
                "the user hasn't agreed the brief yet".into(),
            )),
            tool => Ok(format!("{tool:?}")),
        }
    }

    fn quest_token_valid(&self, token: &str) -> bool {
        token == "good"
    }
}

fn quest() -> Quest {
    Quest {
        id: "q1".into(),
        project: "ok".into(),
        goal: "Goal".into(),
        stage: QuestStage::Underway,
        line: None,
        created_at: "2026-11-16T08:00:00Z".into(),
        brief_agreed_at: None,
        closed_at: None,
        roles: vec![],
        stats: QuestStats::default(),
    }
}

fn config() -> Config {
    Config {
        listen: "127.0.0.1:0".parse().expect("addr"),
        allowed_logins: vec![LOGIN.into()],
        projects: Default::default(),
        quest_tools_listen: "127.0.0.1:0".parse().expect("addr"),
        herdr_socket: None,
        claude_config_dir: None,
        name: Some("mybox".into()),
    }
}

fn mock() -> Arc<Mock> {
    Arc::new(Mock {
        events: broadcast::channel(4).0,
        last_limit: Mutex::new(None),
    })
}

fn router(mock: Arc<Mock>, peer: [u8; 4]) -> Router {
    app(mock, &config()).layer(MockConnectInfo(SocketAddr::from((peer, 50000))))
}

async fn call(
    router: Router,
    method: Method,
    uri: &str,
    login: Option<&str>,
    body: Option<Value>,
) -> (StatusCode, Value) {
    let mut req = Request::builder().method(method).uri(uri);
    if let Some(login) = login {
        req = req.header(LOGIN_HEADER, login);
    }
    let body = match body {
        Some(b) => {
            req = req.header("content-type", "application/json");
            Body::from(b.to_string())
        }
        None => Body::empty(),
    };
    let resp = router
        .oneshot(req.body(body).expect("request"))
        .await
        .expect("response");
    let status = resp.status();
    let bytes = resp.into_body().collect().await.expect("body").to_bytes();
    let json = serde_json::from_slice(&bytes).unwrap_or(Value::Null);
    (status, json)
}

async fn get(uri: &str) -> (StatusCode, Value) {
    call(
        router(mock(), [127, 0, 0, 1]),
        Method::GET,
        uri,
        Some(LOGIN),
        None,
    )
    .await
}

async fn post(uri: &str, body: Value) -> (StatusCode, Value) {
    call(
        router(mock(), [127, 0, 0, 1]),
        Method::POST,
        uri,
        Some(LOGIN),
        Some(body),
    )
    .await
}

#[tokio::test]
async fn auth_allows_listed_login_from_loopback() {
    let (status, body) = get("/v0/agents").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, json!({"agents": []}));
}

#[tokio::test]
async fn auth_denies_missing_unknown_and_encoded_logins() {
    for login in [
        None,
        Some("intruder@example.com"),
        Some("OWNER@example.com"),
        Some("=?utf-8?q?owner=40example.com?="),
    ] {
        let (status, body) = call(
            router(mock(), [127, 0, 0, 1]),
            Method::GET,
            "/v0/agents",
            login,
            None,
        )
        .await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{login:?}");
        assert_eq!(body["code"], "forbidden");
        // The login it came with, so the app can say who it's signed in as; an encoded one
        // counts as none.
        match login.filter(|l| !l.contains("=?")) {
            Some(l) => {
                assert_eq!(body["login"], l);
                assert_eq!(body["reason"], "not_allowed");
            }
            None => {
                assert!(body.get("login").is_none(), "{body}");
                assert_eq!(body["reason"], "no_login");
            }
        }
        assert!(!body.to_string().contains("owner@example.com"), "{body}");
    }
}

#[tokio::test]
async fn auth_denies_spoofed_header_from_non_loopback_peer() {
    let (status, body) = call(
        router(mock(), [100, 64, 0, 5]),
        Method::GET,
        "/v0/agents",
        Some(LOGIN),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(body["code"], "forbidden");
}

#[tokio::test]
async fn auth_fails_closed_without_connect_info() {
    let (status, _) = call(
        app(mock(), &config()),
        Method::GET,
        "/v0/agents",
        Some(LOGIN),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn auth_covers_unknown_v0_paths_and_healthz_is_open() {
    let r = || router(mock(), [127, 0, 0, 1]);
    let (status, _) = call(r(), Method::GET, "/v0/nope", None, None).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (status, body) = call(r(), Method::GET, "/v0/nope", Some(LOGIN), None).await;
    assert_eq!(
        (status, &body["code"]),
        (StatusCode::NOT_FOUND, &json!("not_found"))
    );
    let (status, _) = call(r(), Method::GET, "/healthz", None, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
}

#[tokio::test]
async fn service_errors_map_to_status_and_code() {
    let cases = [
        ("missing", StatusCode::NOT_FOUND, "agent_not_found"),
        ("notx", StatusCode::NOT_FOUND, "no_transcript"),
        ("blocked", StatusCode::CONFLICT, "agent_blocked"),
        ("idle", StatusCode::CONFLICT, "not_pending"),
        ("bad", StatusCode::BAD_REQUEST, "bad_request"),
        ("broken", StatusCode::BAD_GATEWAY, "upstream"),
    ];
    for (agent, want, code) in cases {
        let routes = [
            get(&format!("/v0/agents/{agent}/messages")).await,
            get(&format!("/v0/agents/{agent}/messages/m1/full")).await,
            get(&format!("/v0/agents/{agent}/pending")).await,
            post(&format!("/v0/agents/{agent}/prompt"), json!({"text": "hi"})).await,
            post(
                &format!("/v0/agents/{agent}/respond"),
                json!({"fingerprint": "fp", "action": {"choice": "approve"}}),
            )
            .await,
        ];
        for (status, body) in routes {
            assert_eq!(
                (status, body["code"].as_str()),
                (want, Some(code)),
                "{agent}"
            );
        }
    }
    let (_, body) = get("/v0/agents/broken/pending").await;
    assert!(
        !body["message"]
            .as_str()
            .unwrap_or_default()
            .contains("secret")
    );
    let (status, body) = get("/v0/agents/ok/messages/other/full").await;
    assert_eq!(
        (status, body["code"].as_str()),
        (StatusCode::NOT_FOUND, Some("message_not_found"))
    );
}

#[tokio::test]
async fn success_routes() {
    assert_eq!(
        get("/v0/agents/ok/messages?before=m9&limit=10").await.0,
        StatusCode::OK
    );
    assert_eq!(get("/v0/agents/ok/messages/m1/full").await.1["text"], "out");
    assert_eq!(get("/v0/agents/ok/pending").await.1["screen"], "Allow?");
    assert_eq!(
        post("/v0/agents/ok/prompt", json!({"text": "hi"})).await.0,
        StatusCode::NO_CONTENT
    );
    for choice in [
        json!({"fingerprint": "fp", "action": {"choice": "approve"}}),
        json!({"fingerprint": "fp", "action": {"choice": "reject"}}),
        json!({"fingerprint": "fp", "action": {"choice": "option", "number": 9}}),
    ] {
        assert_eq!(
            post("/v0/agents/ok/respond", choice).await.0,
            StatusCode::NO_CONTENT
        );
    }
}

#[tokio::test]
async fn messages_limit_defaults_and_bounds() {
    let m = mock();
    let r = || router(m.clone(), [127, 0, 0, 1]);
    call(
        r(),
        Method::GET,
        "/v0/agents/ok/messages",
        Some(LOGIN),
        None,
    )
    .await;
    assert_eq!(*m.last_limit.lock().expect("lock"), Some(50));
    call(
        r(),
        Method::GET,
        "/v0/agents/ok/messages?limit=200",
        Some(LOGIN),
        None,
    )
    .await;
    assert_eq!(*m.last_limit.lock().expect("lock"), Some(200));
    for q in ["limit=0", "limit=201", "limit=abc"] {
        let (status, body) = call(
            r(),
            Method::GET,
            &format!("/v0/agents/ok/messages?{q}"),
            Some(LOGIN),
            None,
        )
        .await;
        assert_eq!(
            (status, body["code"].as_str()),
            (StatusCode::BAD_REQUEST, Some("bad_request")),
            "{q}"
        );
    }
}

#[tokio::test]
async fn prompt_and_respond_validation() {
    let bad = [
        ("prompt", json!({"text": ""})),
        ("prompt", json!({"text": "  \n"})),
        ("prompt", json!({"text": "x".repeat(16 * 1024 + 1)})),
        ("prompt", json!({"text": "hi\u{1b}[A"})),
        ("prompt", json!({"txt": "hi"})),
        (
            "respond",
            json!({"fingerprint": "fp", "action": {"choice": "option", "number": 0}}),
        ),
        (
            "respond",
            json!({"fingerprint": "fp", "action": {"choice": "option", "number": 10}}),
        ),
        (
            "respond",
            json!({"fingerprint": "fp", "action": {"choice": "keys", "keys": "rm -rf /"}}),
        ),
        ("respond", json!({"action": {"choice": "approve"}})),
    ];
    for (route, body) in bad {
        let (status, resp) = post(&format!("/v0/agents/ok/{route}"), body.clone()).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{route} {body}");
        assert_eq!(resp["code"], "bad_request");
    }
    let (status, resp) = post(
        "/v0/agents/ok/prompt",
        json!({"text": "x".repeat(200 * 1024)}),
    )
    .await;
    assert_eq!(
        (status, resp["code"].as_str()),
        (StatusCode::PAYLOAD_TOO_LARGE, Some("payload_too_large"))
    );
}

#[test]
fn config_validation() {
    let parse = |s: &str| toml::from_str::<Config>(s).expect("toml");
    let c = parse(r#"allowed_logins = ["a@b.c"]"#);
    assert_eq!(c.listen, "127.0.0.1:8742".parse().expect("addr"));
    assert!(c.validate().is_ok());
    assert!(
        parse(
            r#"listen = "[::1]:9000"
allowed_logins = ["a@b.c"]"#
        )
        .validate()
        .is_ok()
    );
    assert!(
        parse(
            r#"listen = "0.0.0.0:8742"
allowed_logins = ["a@b.c"]"#
        )
        .validate()
        .is_err()
    );
    assert!(parse("allowed_logins = []").validate().is_err());
    assert_eq!(
        c.quest_tools_listen,
        "127.0.0.1:8744".parse().expect("addr")
    );
    for odd in [
        r#"quest_tools_listen = "0.0.0.0:8744""#,
        r#"quest_tools_listen = "127.0.0.1:8742""#,
    ] {
        let c = parse(&format!("allowed_logins = [\"a@b.c\"]\n{odd}"));
        assert!(c.validate().is_err(), "{odd}");
    }
    for (name, ok) in [
        ("mybox", true),
        ("Mac mini", true),
        ("Café Lisboa", true),
        ("", false),
        (" padded", false),
        ("two\\nlines", false),
        ("a very long name that goes on and on", false),
    ] {
        let c = parse(&format!("allowed_logins = [\"a@b.c\"]\nname = \"{name}\""));
        assert_eq!(c.validate().is_ok(), ok, "{name:?}");
    }
}

#[test]
fn openapi_doc_is_current() {
    let json = pocket_server::openapi().to_pretty_json().expect("json");
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/../../docs/api/openapi.json");
    let on_disk = std::fs::read_to_string(path).unwrap_or_default();
    assert_eq!(
        on_disk.trim(),
        json.trim(),
        "docs/api/openapi.json is stale: run `cargo run -p pocket-server -- openapi > docs/api/openapi.json`"
    );
}

async fn serve(mock: Arc<Mock>) -> SocketAddr {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .expect("bind");
    let addr = listener.local_addr().expect("addr");
    let app = app(mock, &config()).into_make_service_with_connect_info::<SocketAddr>();
    tokio::spawn(async move { axum::serve(listener, app).await.expect("serve") });
    addr
}

async fn raw_status(addr: SocketAddr, headers: &str) -> String {
    let mut s = tokio::net::TcpStream::connect(addr).await.expect("connect");
    let req = format!("GET /v0/agents HTTP/1.1\r\nhost: x\r\nconnection: close\r\n{headers}\r\n");
    s.write_all(req.as_bytes()).await.expect("write");
    let mut out = String::new();
    s.read_to_string(&mut out).await.expect("read");
    out.lines().next().unwrap_or_default().to_owned()
}

#[tokio::test]
async fn real_listener_uses_peer_address() {
    let addr = serve(mock()).await;
    assert_eq!(
        raw_status(addr, &format!("{LOGIN_HEADER}: {LOGIN}\r\n")).await,
        "HTTP/1.1 200 OK"
    );
    assert_eq!(raw_status(addr, "").await, "HTTP/1.1 403 Forbidden");
}

async fn next_event<S>(ws: &mut S) -> Value
where
    S: futures_util::Stream<
            Item = std::result::Result<
                tokio_tungstenite::tungstenite::Message,
                tokio_tungstenite::tungstenite::Error,
            >,
        > + Unpin,
{
    use tokio_tungstenite::tungstenite::Message;
    match tokio::time::timeout(std::time::Duration::from_secs(5), ws.next()).await {
        Ok(Some(Ok(Message::Text(t)))) => serde_json::from_str(&t).expect("json"),
        other => panic!("unexpected {other:?}"),
    }
}

#[tokio::test]
async fn websocket_forwards_events_and_reports_lag() {
    use tokio_tungstenite::tungstenite::client::IntoClientRequest;
    let m = mock();
    let addr = serve(m.clone()).await;
    let mut req = format!("ws://{addr}/v0/stream")
        .into_client_request()
        .expect("req");
    req.headers_mut()
        .insert(LOGIN_HEADER, LOGIN.parse().expect("header"));
    let (mut ws, _) = tokio_tungstenite::connect_async(req)
        .await
        .expect("connect");

    // The subscription exists before the upgrade completes, so this is not lost.
    m.events
        .send(StreamEvent::StatusChanged {
            id: "ok".into(),
            status: AgentStatus::Working,
        })
        .expect("send");
    assert_eq!(
        next_event(&mut ws).await,
        json!({"type": "status_changed", "id": "ok", "status": "working"})
    );

    // Overflow the 4-slot channel: the client gets `agents_changed` instead of the gap.
    for _ in 0..10 {
        m.events
            .send(StreamEvent::MessagesAppended {
                id: "ok".into(),
                after: None,
            })
            .expect("send");
    }
    assert_eq!(next_event(&mut ws).await, json!({"type": "agents_changed"}));

    let mut unauth = format!("ws://{addr}/v0/stream")
        .into_client_request()
        .expect("req");
    unauth.headers_mut().remove(LOGIN_HEADER);
    assert!(tokio_tungstenite::connect_async(unauth).await.is_err());
}

#[tokio::test]
async fn info_gives_name_and_version() {
    let (status, body) = get("/v0/info").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        body,
        json!({"name": "mybox", "version": env!("CARGO_PKG_VERSION")})
    );
    let (status, _) = call(
        router(mock(), [127, 0, 0, 1]),
        Method::GET,
        "/v0/info",
        None,
        None,
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn projects_expose_keys_only() {
    let (status, body) = get("/v0/projects").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, json!({"projects": [{"key": "ok"}]}));
}

#[tokio::test]
async fn starting_a_session_returns_it() {
    let (status, body) = post("/v0/agents", json!({"project": "ok", "prompt": "hi"})).await;
    assert_eq!(status, StatusCode::CREATED);
    assert_eq!(body["agent"]["id"], "new");
    assert_eq!(body["agent"]["permission_mode"], "manual");
    assert_eq!(body["prompt_sent"], true);

    let (status, body) = post("/v0/agents", json!({"project": "ok"})).await;
    assert_eq!(status, StatusCode::CREATED);
    assert_eq!(body["prompt_sent"], false);
}

#[tokio::test]
async fn starting_a_session_reports_why_it_failed() {
    for (project, expected, code) in [
        ("unknown", StatusCode::NOT_FOUND, "project_not_found"),
        ("dialog", StatusCode::CONFLICT, "project_not_ready"),
        ("busy", StatusCode::CONFLICT, "start_in_progress"),
        ("broken", StatusCode::BAD_GATEWAY, "upstream"),
    ] {
        let (status, body) = post("/v0/agents", json!({"project": project})).await;
        assert_eq!(status, expected, "{project}");
        assert_eq!(body["code"], code, "{project}");
        assert!(!body.to_string().contains("/secret/path"));
    }
}

#[tokio::test]
async fn a_first_prompt_is_validated_like_any_prompt() {
    for prompt in ["", "\u{1b}[A"] {
        let (status, _) = post("/v0/agents", json!({"project": "ok", "prompt": prompt})).await;
        assert_eq!(status, StatusCode::BAD_REQUEST);
    }
}

#[tokio::test]
async fn starting_a_session_needs_an_allowed_login() {
    let (status, _) = call(
        router(mock(), [127, 0, 0, 1]),
        Method::POST,
        "/v0/agents",
        Some("intruder@example.com"),
        Some(json!({"project": "ok"})),
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

async fn upload(content_type: &str, body: Vec<u8>) -> (StatusCode, Value) {
    let req = Request::builder()
        .method(Method::POST)
        .uri("/v0/images")
        .header(LOGIN_HEADER, LOGIN)
        .header("content-type", content_type)
        .body(Body::from(body))
        .expect("request");
    let resp = router(mock(), [127, 0, 0, 1])
        .oneshot(req)
        .await
        .expect("response");
    let status = resp.status();
    let bytes = resp.into_body().collect().await.expect("body").to_bytes();
    (
        status,
        serde_json::from_slice(&bytes).unwrap_or(Value::Null),
    )
}

#[tokio::test]
async fn uploading_an_image() {
    let (status, body) = upload("image/png", vec![0; 200 * 1024]).await;
    assert_eq!(status, StatusCode::CREATED);
    assert_eq!(body["id"], format!("img{}", 200 * 1024));

    let (status, body) = upload("text/plain", vec![1]).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["code"], "bad_request");

    let (status, body) = upload("image/png", vec![0; pocket_core::MAX_IMAGE_BYTES + 1]).await;
    assert_eq!(status, StatusCode::PAYLOAD_TOO_LARGE);
    assert_eq!(body["code"], "payload_too_large");
}

#[tokio::test]
async fn prompts_can_carry_images() {
    let ok = |body| async move { post("/v0/agents/ok/prompt", body).await.0 };
    assert_eq!(
        ok(json!({"text": "", "images": ["a"]})).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(ok(json!({"images": ["a"]})).await, StatusCode::NO_CONTENT);
    assert_eq!(ok(json!({"text": ""})).await, StatusCode::BAD_REQUEST);
    assert_eq!(
        ok(json!({"text": "hi", "images": ["a", "b", "c", "d", "e", "f"]})).await,
        StatusCode::BAD_REQUEST
    );

    let (status, body) = post("/v0/agents", json!({"project": "ok", "images": ["a"]})).await;
    assert_eq!(status, StatusCode::CREATED);
    assert_eq!(body["prompt_sent"], true);
}

async fn delete(agent: &str, login: &str) -> (StatusCode, Value) {
    let uri = format!("/v0/agents/{agent}");
    call(
        router(mock(), [127, 0, 0, 1]),
        Method::DELETE,
        &uri,
        Some(login),
        None,
    )
    .await
}

#[tokio::test]
async fn closing_a_session() {
    assert_eq!(delete("ok", LOGIN).await.0, StatusCode::NO_CONTENT);
    let (status, body) = delete("missing", LOGIN).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    assert_eq!(body["code"], "agent_not_found");
    assert_eq!(
        delete("ok", "intruder@example.com").await.0,
        StatusCode::FORBIDDEN
    );
}

#[test]
fn config_refuses_relative_paths_and_odd_keys() {
    let with = |key: &str, path: &str| Config {
        projects: [(key.to_owned(), path.into())].into(),
        ..config()
    };
    assert!(
        with("garden-notes", "/home/x/garden-notes")
            .validate()
            .is_ok()
    );
    assert!(with("garden-notes", "garden-notes").validate().is_err());
    assert!(with("garden-notes", "~/garden-notes").validate().is_err());
    assert!(with("a b", "/home/x").validate().is_err());
    assert!(with("", "/home/x").validate().is_err());
}

#[tokio::test]
async fn stats_say_when_they_are_still_being_counted() {
    let (status, body) = get("/v0/stats").await;
    assert_eq!(
        (status, body["code"].as_str()),
        (StatusCode::SERVICE_UNAVAILABLE, Some("stats_not_ready"))
    );
    let (status, _) = call(
        router(mock(), [127, 0, 0, 1]),
        Method::GET,
        "/v0/stats",
        None,
        None,
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn quests_list_start_agree_and_close() {
    let (status, body) = get("/v0/quests").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["quests"][0]["id"], "q1");
    assert_eq!(body["quests"][0]["stage"], "underway");

    let form = |project: &str| {
        json!({"project": project, "goal": "Goal",
               "roles": [{"name": "LEAD", "summary": "Leads.", "leads": true}]})
    };
    for (project, status, code) in [
        ("unknown", StatusCode::NOT_FOUND, "project_not_found"),
        ("bad", StatusCode::BAD_REQUEST, "bad_request"),
        ("busy", StatusCode::CONFLICT, "start_in_progress"),
    ] {
        let (got, body) = post("/v0/quests", form(project)).await;
        assert_eq!(
            (got, body["code"].as_str()),
            (status, Some(code)),
            "{project}"
        );
    }
    let (status, _) = post("/v0/quests", json!({"project": "ok"})).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    let (status, body) = post("/v0/quests/q1/brief-ok", json!(null)).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["id"], "q1");
    let (status, body) = post("/v0/quests/q2/brief-ok", json!(null)).await;
    assert_eq!(
        (status, body["code"].as_str()),
        (StatusCode::CONFLICT, Some("wrong_stage"))
    );
    let (status, body) = post("/v0/quests/q9/brief-ok", json!(null)).await;
    assert_eq!(
        (status, body["code"].as_str()),
        (StatusCode::NOT_FOUND, Some("quest_not_found"))
    );

    let close = |id: &'static str| {
        call(
            router(mock(), [127, 0, 0, 1]),
            Method::DELETE,
            Box::leak(format!("/v0/quests/{id}").into_boxed_str()),
            Some(LOGIN),
            None,
        )
    };
    assert_eq!(close("q1").await.0, StatusCode::NO_CONTENT);
    assert_eq!(close("q9").await.0, StatusCode::NOT_FOUND);
    let (status, _) = call(
        router(mock(), [127, 0, 0, 1]),
        Method::GET,
        "/v0/quests",
        None,
        None,
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn quest_members_need_direct_prompts() {
    let (status, body) = post("/v0/agents/member/prompt", json!({"text": "hi"})).await;
    assert_eq!(
        (status, body["code"].as_str()),
        (StatusCode::CONFLICT, Some("member_needs_direct"))
    );
    let (status, _) = post(
        "/v0/agents/member/prompt",
        json!({"text": "hi", "direct": true}),
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
}

async fn tool_call(token: Option<&str>, body: Value) -> (StatusCode, Value) {
    let mut req = Request::builder()
        .method(Method::POST)
        .uri("/mcp")
        .header("content-type", "application/json");
    if let Some(token) = token {
        req = req.header("authorization", format!("Bearer {token}"));
    }
    let resp = quest_tools_app(mock())
        .oneshot(req.body(Body::from(body.to_string())).expect("request"))
        .await
        .expect("response");
    let status = resp.status();
    let bytes = resp.into_body().collect().await.expect("body").to_bytes();
    (
        status,
        serde_json::from_slice(&bytes).unwrap_or(Value::Null),
    )
}

#[tokio::test]
async fn quest_tools_need_the_quest_token() {
    let init = json!({"jsonrpc": "2.0", "id": 1, "method": "initialize",
                      "params": {"protocolVersion": "2025-06-18"}});
    assert_eq!(
        tool_call(None, init.clone()).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        tool_call(Some("bad"), init.clone()).await.0,
        StatusCode::UNAUTHORIZED
    );

    let (status, body) = tool_call(Some("good"), init).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["result"]["protocolVersion"], "2025-06-18");
    assert_eq!(body["id"], 1);

    let note = json!({"jsonrpc": "2.0", "method": "notifications/initialized"});
    assert_eq!(tool_call(Some("good"), note).await.0, StatusCode::ACCEPTED);

    let list = json!({"jsonrpc": "2.0", "id": 2, "method": "tools/list"});
    let (_, body) = tool_call(Some("good"), list).await;
    assert_eq!(body["result"]["tools"].as_array().map(Vec::len), Some(6));

    let call = |name: &str, args: Value| {
        json!({"jsonrpc": "2.0", "id": 3, "method": "tools/call",
               "params": {"name": name, "arguments": args}})
    };
    let (_, body) = tool_call(
        Some("good"),
        call("prompt_member", json!({"role": "BUILDER", "text": "go"})),
    )
    .await;
    assert_eq!(body["result"]["isError"], false);
    assert!(
        body["result"]["content"][0]["text"]
            .as_str()
            .unwrap_or_default()
            .contains("PromptMember")
    );

    let (_, body) = tool_call(Some("good"), call("start_members", json!({"brief": "b"}))).await;
    assert_eq!(body["result"]["isError"], true);
    assert_eq!(
        body["result"]["content"][0]["text"],
        "the user hasn't agreed the brief yet"
    );

    let (_, body) = tool_call(Some("good"), call("answer_prompt", json!({}))).await;
    assert_eq!(body["result"]["isError"], true);

    let (_, body) = tool_call(
        Some("good"),
        json!({"jsonrpc": "2.0", "id": 4, "method": "resources/list"}),
    )
    .await;
    assert_eq!(body["error"]["code"], -32601);
}

#[tokio::test]
async fn a_taken_port_is_named_in_the_error() {
    let taken = std::net::TcpListener::bind("127.0.0.1:0").expect("bind");
    let addr = taken.local_addr().expect("addr");
    let config = Config {
        quest_tools_listen: addr,
        ..config()
    };
    let err = pocket_server::run(mock(), &config)
        .await
        .expect_err("port is taken");
    assert_eq!(err.kind(), std::io::ErrorKind::AddrInUse);
    let text = err.to_string();
    assert!(text.contains(&addr.to_string()), "{text}");
    assert!(text.contains("quest_tools_listen"), "{text}");
}
