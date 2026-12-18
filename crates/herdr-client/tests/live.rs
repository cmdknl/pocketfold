//! Read-only checks against the real herdr socket. Run with
//! `cargo test -p herdr-client -- --ignored`. These never send prompts or keys.
#![allow(clippy::unwrap_used)]

use herdr_client::{HerdrClient, PROTOCOL, ReadSource};

fn client() -> HerdrClient {
    HerdrClient::new(HerdrClient::default_path().unwrap())
}

#[tokio::test]
#[ignore = "needs a running herdr server"]
async fn live_ping() {
    let pong = client().ping().await.unwrap();
    assert_eq!(pong.protocol, PROTOCOL, "herdr {}", pong.version);
}

#[tokio::test]
#[ignore = "needs a running herdr server"]
async fn live_agent_list_and_read() {
    let client = client();
    let agents = client.agent_list().await.unwrap();
    for a in &agents {
        assert!(!a.pane_id.is_empty());
    }
    let Some(agent) = agents.first() else {
        return;
    };
    // `visible` works in every status and does not scroll the agent's UI.
    let read = client
        .agent_read(&agent.pane_id, ReadSource::Visible, None)
        .await
        .unwrap();
    assert_eq!(read.pane_id, agent.pane_id);

    let err = client.agent_get("pocket-no-such-agent").await.unwrap_err();
    assert!(err.is_not_found(), "{err:?}");
}

#[tokio::test]
#[ignore = "needs a running herdr server"]
async fn live_process_info() {
    let client = client();
    let agents = client.agent_list().await.unwrap();
    let Some(agent) = agents.first() else {
        return;
    };
    let info = client.pane_process_info(&agent.pane_id).await.unwrap();
    assert_eq!(info.pane_id, agent.pane_id);
}

/// Verifies a real `pane.agent_status_changed` event in a throwaway named
/// session (never the default one): start `herdr --session <name> server`,
/// then run with `POCKETFOLD_TEST_SESSION=<name> cargo test -p herdr-client
/// -- --ignored live_status_event`. Uses `pane.report_agent` on a fresh shell
/// pane, so no real agent is involved.
#[tokio::test]
#[ignore = "needs a throwaway named herdr session"]
async fn live_status_event_in_test_session() {
    use herdr_client::{AgentStatus, Event, Subscription};
    use serde_json::{Value, json};
    use tokio_stream::StreamExt;

    let Ok(name) = std::env::var("POCKETFOLD_TEST_SESSION") else {
        return;
    };
    assert_ne!(name, "default");
    let client = HerdrClient::new(HerdrClient::session_path(&name).unwrap());

    let ws: Value = client
        .call("workspace.create", json!({ "label": "pocket-test" }))
        .await
        .unwrap();
    let workspace_id = ws["workspace"]["workspace_id"].as_str().unwrap().to_owned();
    let panes: Value = client
        .call("pane.list", json!({ "workspace_id": workspace_id }))
        .await
        .unwrap();
    let pane_id = panes["panes"][0]["pane_id"].as_str().unwrap().to_owned();

    let mut events = client
        .subscribe(vec![Subscription::agent_status(&pane_id)])
        .await
        .unwrap();
    let report = |state: &str| json!({ "pane_id": pane_id, "source": "pocket-test", "agent": "claude", "state": state });
    let _: Value = client
        .call("pane.report_agent", report("working"))
        .await
        .unwrap();

    let event = tokio::time::timeout(std::time::Duration::from_secs(5), events.next())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    eprintln!("{event:?}");
    match event {
        Event::AgentStatusChanged(e) => {
            assert_eq!(e.pane_id, pane_id);
            assert_eq!(e.agent_status, AgentStatus::Working);
        }
        other => panic!("unexpected {other:?}"),
    }
    let agent = client.agent_get(&pane_id).await.unwrap();
    assert_eq!(agent.agent_status, AgentStatus::Working);
    let _: Value = client
        .call("workspace.close", json!({ "workspace_id": workspace_id }))
        .await
        .unwrap();
}
