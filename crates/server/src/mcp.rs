//! The quest tools: a small MCP server (streamable HTTP, JSON responses only) for quest leaders.
//!
//! It listens on its own loopback port, separate from the phone API, so `tailscale serve` never
//! exposes it. Each request carries the quest's token as a bearer token; the token is what ties a
//! leader to its own quest.

use std::sync::Arc;

use axum::Json;
use axum::Router;
use axum::body::Bytes;
use axum::extract::State;
use axum::http::{HeaderMap, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::post;
use pocket_api::QuestStage;
use pocket_core::{PocketService, QuestTool, ServiceError};
use serde_json::{Value, json};

const PROTOCOL: &str = "2025-06-18";

const INSTRUCTIONS: &str = "Tools for a quest leader: start, instruct and read the members of your \
own quest. Members' permission prompts belong to the user; none of these tools can answer them.";

pub(crate) fn app(service: Arc<dyn PocketService>) -> Router {
    Router::new()
        .route("/mcp", post(handle).get(no_stream).delete(no_stream))
        .with_state(service)
}

/// No server-to-client stream: every answer comes in the POST response.
async fn no_stream() -> StatusCode {
    StatusCode::METHOD_NOT_ALLOWED
}

async fn handle(
    State(service): State<Arc<dyn PocketService>>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let Some(token) = bearer(&headers).filter(|t| service.quest_token_valid(t)) else {
        tracing::warn!("rejected a quest tool request without a valid token");
        return StatusCode::UNAUTHORIZED.into_response();
    };
    let Ok(request) = serde_json::from_slice::<Value>(&body) else {
        return rpc_error(Value::Null, -32700, "parse error");
    };
    let Some(method) = request.get("method").and_then(Value::as_str) else {
        return rpc_error(Value::Null, -32600, "invalid request");
    };
    // A notification (no id) gets no answer.
    let Some(id) = request.get("id").cloned() else {
        return StatusCode::ACCEPTED.into_response();
    };
    let params = request.get("params").cloned().unwrap_or(Value::Null);
    let result = match method {
        "initialize" => json!({
            "protocolVersion": params
                .get("protocolVersion")
                .and_then(Value::as_str)
                .unwrap_or(PROTOCOL),
            "capabilities": {"tools": {"listChanged": false}},
            "serverInfo": {"name": "pocketfold", "version": env!("CARGO_PKG_VERSION")},
            "instructions": INSTRUCTIONS,
        }),
        "ping" => json!({}),
        "tools/list" => json!({ "tools": tools() }),
        "tools/call" => {
            let name = params
                .get("name")
                .and_then(Value::as_str)
                .unwrap_or_default();
            let args = params.get("arguments").cloned().unwrap_or(json!({}));
            let (text, is_error) = match parse_tool(name, &args) {
                Ok(tool) => match service.quest_tool(token, tool).await {
                    Ok(text) => (text, false),
                    Err(e) => (tool_message(e), true),
                },
                Err(message) => (message, true),
            };
            tracing::info!(tool = name, is_error, "quest tool");
            json!({"content": [{"type": "text", "text": text}], "isError": is_error})
        }
        _ => return rpc_error(id, -32601, "method not found"),
    };
    Json(json!({"jsonrpc": "2.0", "id": id, "result": result})).into_response()
}

fn bearer(headers: &HeaderMap) -> Option<&str> {
    headers
        .get(header::AUTHORIZATION)?
        .to_str()
        .ok()?
        .strip_prefix("Bearer ")
        .map(str::trim)
}

fn rpc_error(id: Value, code: i64, message: &str) -> Response {
    Json(json!({"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}}))
        .into_response()
}

/// What the leader reads when a tool fails. Upstream details go to the log only.
fn tool_message(e: ServiceError) -> String {
    match e {
        ServiceError::BadRequest(m) | ServiceError::WrongStage(m) => m,
        ServiceError::Upstream(detail) => {
            tracing::warn!(detail, "quest tool upstream error");
            "the backend couldn't reach herdr; try again".into()
        }
        ServiceError::QuestNotFound => "this quest is closed".into(),
        e => e.to_string(),
    }
}

fn parse_tool(name: &str, args: &Value) -> Result<QuestTool, String> {
    let text = |key: &str| {
        args.get(key)
            .and_then(Value::as_str)
            .map(str::to_owned)
            .ok_or_else(|| format!("`{key}` is required"))
    };
    let number = |key: &str| args.get(key).and_then(Value::as_u64).unwrap_or(0);
    Ok(match name {
        "status" => QuestTool::Status,
        "read_member" => QuestTool::ReadMember {
            role: text("role")?,
            last: usize::try_from(number("last")).unwrap_or(usize::MAX),
        },
        "prompt_member" => QuestTool::PromptMember {
            role: text("role")?,
            text: text("text")?,
        },
        "wait_members" => QuestTool::WaitMembers {
            roles: args
                .get("roles")
                .and_then(Value::as_array)
                .map(|a| {
                    a.iter()
                        .filter_map(Value::as_str)
                        .map(str::to_owned)
                        .collect()
                })
                .unwrap_or_default(),
            timeout_s: number("timeout_s"),
        },
        "start_members" => QuestTool::StartMembers {
            brief: text("brief")?,
        },
        "set_stage" => QuestTool::SetStage {
            stage: match text("stage")?.as_str() {
                "underway" => QuestStage::Underway,
                "review" => QuestStage::Review,
                "done" => QuestStage::Done,
                _ => return Err("`stage` must be underway, review or done".into()),
            },
            line: args.get("line").and_then(Value::as_str).map(str::to_owned),
        },
        _ => return Err(format!("unknown tool `{name}`")),
    })
}

fn tools() -> Value {
    let role = json!({"type": "string", "description": "The member's role, e.g. BUILDER."});
    json!([
        {
            "name": "status",
            "description": "Where each member of your quest is: working, ready, waiting on the user, gone or not started.",
            "inputSchema": {"type": "object", "properties": {}},
        },
        {
            "name": "read_member",
            "description": "A member's latest messages: its answers, prompts and tool calls, redacted.",
            "inputSchema": {"type": "object", "properties": {
                "role": role,
                "last": {"type": "integer", "minimum": 1, "maximum": 100, "description": "How many messages (default 20)."},
            }, "required": ["role"]},
        },
        {
            "name": "prompt_member",
            "description": "Give a member instructions. It sees them as a prompt from you. Refused while the member waits on the user.",
            "inputSchema": {"type": "object", "properties": {
                "role": role,
                "text": {"type": "string"},
            }, "required": ["role", "text"]},
        },
        {
            "name": "wait_members",
            "description": "Wait until none of the members is working (finished, or waiting on the user), then report their status.",
            "inputSchema": {"type": "object", "properties": {
                "roles": {"type": "array", "items": {"type": "string"}, "description": "Default: every member."},
                "timeout_s": {"type": "integer", "minimum": 1, "maximum": 600, "description": "Default 300."},
            }},
        },
        {
            "name": "start_members",
            "description": "Start every member that isn't running, each with its role and the agreed brief as its first prompt. Only after the user pressed BRIEF OK.",
            "inputSchema": {"type": "object", "properties": {
                "brief": {"type": "string", "description": "The brief as agreed with the user."},
            }, "required": ["brief"]},
        },
        {
            "name": "set_stage",
            "description": "Report the quest's stage and a short progress line, shown in the user's app.",
            "inputSchema": {"type": "object", "properties": {
                "stage": {"type": "string", "enum": ["underway", "review", "done"]},
                "line": {"type": "string", "maxLength": 120, "description": "e.g. \"switch done, card list next\"."},
            }, "required": ["stage"]},
        },
    ])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tool_arguments() {
        assert_eq!(parse_tool("status", &json!({})), Ok(QuestTool::Status));
        assert_eq!(
            parse_tool("prompt_member", &json!({"role": "BUILDER", "text": "go"})),
            Ok(QuestTool::PromptMember {
                role: "BUILDER".into(),
                text: "go".into()
            })
        );
        assert!(parse_tool("prompt_member", &json!({"role": "BUILDER"})).is_err());
        assert_eq!(
            parse_tool("wait_members", &json!({"roles": ["A"], "timeout_s": 5})),
            Ok(QuestTool::WaitMembers {
                roles: vec!["A".into()],
                timeout_s: 5
            })
        );
        assert!(parse_tool("set_stage", &json!({"stage": "brief"})).is_err());
        assert!(parse_tool("send_keys", &json!({})).is_err());
        let names: Vec<String> = tools()
            .as_array()
            .expect("array")
            .iter()
            .map(|t| t["name"].as_str().expect("name").to_owned())
            .collect();
        assert_eq!(
            names,
            [
                "status",
                "read_member",
                "prompt_member",
                "wait_members",
                "start_members",
                "set_stage"
            ]
        );
    }
}
