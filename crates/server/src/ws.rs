use std::time::Duration;

use axum::extract::State;
use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::response::Response;
use pocket_api::StreamEvent;
use tokio::sync::broadcast::{self, error::RecvError};
use tokio::time::{MissedTickBehavior, interval};

use crate::AppState;

const PING_INTERVAL: Duration = Duration::from_secs(20);

#[utoipa::path(
    get, path = "/v0/stream",
    description = "WebSocket. The server sends `StreamEvent` JSON text frames; events are hints to refetch. \
                   After a gap (slow client) it sends `agents_changed`. Client messages are ignored. \
                   The server pings every 20 s and closes the socket if a ping goes unanswered.",
    responses(
        (status = 101, description = "Switching protocols; then `StreamEvent` text frames"),
        (status = 403, body = pocket_api::ApiError),
    )
)]
pub(crate) async fn stream(State(s): State<AppState>, ws: WebSocketUpgrade) -> Response {
    // Subscribe before the upgrade so nothing between handshake and first poll is lost.
    let events = s.service.subscribe();
    ws.max_message_size(4 * 1024)
        .on_upgrade(move |socket| forward(socket, events))
}

async fn forward(mut socket: WebSocket, mut events: broadcast::Receiver<StreamEvent>) {
    let mut ping = interval(PING_INTERVAL);
    ping.set_missed_tick_behavior(MissedTickBehavior::Delay);
    ping.tick().await; // first tick is immediate
    let mut awaiting_pong = false;

    loop {
        let out = tokio::select! {
            event = events.recv() => match event {
                Ok(event) => event,
                Err(RecvError::Lagged(_)) => StreamEvent::AgentsChanged,
                Err(RecvError::Closed) => break,
            },
            _ = ping.tick() => {
                if awaiting_pong {
                    tracing::debug!("websocket ping timed out");
                    break;
                }
                awaiting_pong = true;
                if socket.send(Message::Ping(Default::default())).await.is_err() {
                    return;
                }
                continue;
            }
            msg = socket.recv() => match msg {
                Some(Ok(Message::Pong(_))) => { awaiting_pong = false; continue; }
                Some(Ok(Message::Close(_))) | Some(Err(_)) | None => return,
                Some(Ok(_)) => continue,
            },
        };
        let json = match serde_json::to_string(&out) {
            Ok(json) => json,
            Err(e) => {
                tracing::error!(%e, "serializing stream event");
                continue;
            }
        };
        if socket.send(Message::Text(json.into())).await.is_err() {
            return;
        }
    }
    let _ = socket.send(Message::Close(None)).await;
}
