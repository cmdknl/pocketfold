use axum::Json;
use axum::body::Bytes;
use axum::extract::rejection::{BytesRejection, JsonRejection, QueryRejection};
use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, StatusCode, header};
use pocket_api::{
    AgentList, ApiError, FullToolOutput, Info, MessagePage, Pending, ProjectList, PromptRequest,
    Quest, QuestList, RespondAction, RespondRequest, StartAgentRequest, StartQuestRequest,
    StartedAgent, StartedQuest, Stats, UploadedImage,
};
use pocket_core::MAX_IMAGES_PER_PROMPT;
use serde::Deserialize;
use utoipa::IntoParams;

use crate::AppState;
use crate::error::AppError;

pub(crate) const MAX_PROMPT_BYTES: usize = 16 * 1024;
const DEFAULT_LIMIT: usize = 50;
const MAX_LIMIT: usize = 200;

type ApiResult<T> = Result<T, AppError>;

#[utoipa::path(
    get, path = "/v0/agents",
    responses(
        (status = 200, body = AgentList),
        (status = 403, body = ApiError),
        (status = 502, body = ApiError),
    )
)]
pub(crate) async fn list_agents(State(s): State<AppState>) -> ApiResult<Json<AgentList>> {
    Ok(Json(s.service.list_agents().await?))
}

#[utoipa::path(
    post, path = "/v0/agents",
    request_body = StartAgentRequest,
    responses(
        (status = 201, description = "Started, in manual permission mode", body = StartedAgent),
        (status = 400, description = "Invalid first prompt", body = ApiError),
        (status = 403, body = ApiError),
        (status = 404, description = "`project_not_found`", body = ApiError),
        (status = 409, description = "`project_not_ready`: Claude stopped at a startup dialog and the new tab was closed. `start_in_progress`: another session is starting.", body = ApiError),
        (status = 502, body = ApiError),
    )
)]
pub(crate) async fn start_agent(
    State(s): State<AppState>,
    body: Result<Json<StartAgentRequest>, JsonRejection>,
) -> ApiResult<(StatusCode, Json<StartedAgent>)> {
    let Json(req) = body?;
    validate_images(&req.images)?;
    if let Some(text) = &req.prompt {
        validate_prompt(text, !req.images.is_empty())?;
    }
    let started = s
        .service
        .start_agent(&req.project, req.prompt.as_deref(), &req.images)
        .await?;
    Ok((StatusCode::CREATED, Json(started)))
}

#[utoipa::path(
    delete, path = "/v0/agents/{id}",
    params(("id" = String, Path, description = "Agent id")),
    responses(
        (status = 204, description = "Closed: the session's pane is gone, and with it the tab if that was its last pane. The transcript stays on disk."),
        (status = 403, body = ApiError),
        (status = 404, body = ApiError),
        (status = 502, body = ApiError),
    )
)]
pub(crate) async fn close_agent(
    State(s): State<AppState>,
    Path(id): Path<String>,
) -> ApiResult<StatusCode> {
    s.service.close_agent(&id).await?;
    Ok(StatusCode::NO_CONTENT)
}

#[utoipa::path(
    post, path = "/v0/images",
    request_body(content = Vec<u8>, content_type = "image/*",
        description = "The image itself, at most 10 MB, with `Content-Type` `image/png`, `image/jpeg`, `image/gif` or `image/webp`. HEIC isn't supported: convert it to JPEG."),
    responses(
        (status = 201, description = "Stored. Send the id with a prompt; the image is deleted once Claude has read it, when its session closes, or after a day (an hour if never sent).", body = UploadedImage),
        (status = 400, description = "Not a PNG, JPEG, GIF or WebP image, or not the declared type", body = ApiError),
        (status = 403, body = ApiError),
        (status = 413, description = "Larger than 10 MB", body = ApiError),
        (status = 502, description = "Image uploads are off on this backend", body = ApiError),
    )
)]
pub(crate) async fn upload_image(
    State(s): State<AppState>,
    headers: HeaderMap,
    body: Result<Bytes, BytesRejection>,
) -> ApiResult<(StatusCode, Json<UploadedImage>)> {
    let bytes = body?;
    let content_type = headers
        .get(header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .unwrap_or_default();
    let image = s.service.upload_image(content_type, &bytes)?;
    Ok((StatusCode::CREATED, Json(image)))
}

#[utoipa::path(
    get, path = "/v0/info",
    responses(
        (status = 200, description = "This computer's name and the backend's version", body = Info),
        (status = 403, body = ApiError),
    )
)]
pub(crate) async fn info(State(s): State<AppState>) -> Json<Info> {
    Json(Info::clone(&s.info))
}

#[utoipa::path(
    get, path = "/v0/projects",
    responses(
        (status = 200, description = "Projects new sessions can be started in", body = ProjectList),
        (status = 403, body = ApiError),
    )
)]
pub(crate) async fn list_projects(State(s): State<AppState>) -> Json<ProjectList> {
    Json(s.service.list_projects())
}

#[utoipa::path(
    get, path = "/v0/stats",
    responses(
        (status = 200, description = "Counts and times for the overview, no message text", body = Stats),
        (status = 403, body = ApiError),
        (status = 503, description = "Still counting: the backend started moments ago", body = ApiError),
    )
)]
pub(crate) async fn stats(State(s): State<AppState>) -> ApiResult<Json<Stats>> {
    Ok(Json(s.service.stats().await?))
}

#[utoipa::path(
    get, path = "/v0/quests",
    responses(
        (status = 200, description = "Open quests, then those closed in the last 24 hours", body = QuestList),
        (status = 403, body = ApiError),
        (status = 502, body = ApiError),
    )
)]
pub(crate) async fn list_quests(State(s): State<AppState>) -> ApiResult<Json<QuestList>> {
    Ok(Json(s.service.list_quests().await?))
}

#[utoipa::path(
    post, path = "/v0/quests",
    request_body = StartQuestRequest,
    responses(
        (status = 201, description = "The leader started in a new tab, in manual mode, and was given the goal. The other roles start once the brief is agreed.", body = StartedQuest),
        (status = 400, description = "Goal or roles not valid: 1–200 characters of goal; 1–5 roles, exactly one leading, unique names of 1–16 letters, digits, spaces, `-` or `_`; summaries of 1–300 characters", body = ApiError),
        (status = 403, body = ApiError),
        (status = 404, description = "`project_not_found`", body = ApiError),
        (status = 409, description = "`project_not_ready` or `start_in_progress`, as for a session", body = ApiError),
        (status = 502, body = ApiError),
    )
)]
pub(crate) async fn start_quest(
    State(s): State<AppState>,
    body: Result<Json<StartQuestRequest>, JsonRejection>,
) -> ApiResult<(StatusCode, Json<StartedQuest>)> {
    let Json(req) = body?;
    let started = s.service.start_quest(&req).await?;
    Ok((StatusCode::CREATED, Json(started)))
}

#[utoipa::path(
    post, path = "/v0/quests/{id}/brief-ok",
    params(("id" = String, Path, description = "Quest id")),
    responses(
        (status = 200, description = "The quest is underway: the leader got \"The brief is agreed. Start the party.\" and may now start the members", body = Quest),
        (status = 403, body = ApiError),
        (status = 404, description = "`quest_not_found`, or `agent_not_found` when the leader isn't running", body = ApiError),
        (status = 409, description = "`wrong_stage`: already agreed, or closed. `agent_blocked`: the leader waits on a prompt", body = ApiError),
        (status = 502, body = ApiError),
    )
)]
pub(crate) async fn brief_ok(
    State(s): State<AppState>,
    Path(id): Path<String>,
) -> ApiResult<Json<Quest>> {
    Ok(Json(s.service.brief_ok(&id).await?))
}

#[utoipa::path(
    delete, path = "/v0/quests/{id}",
    params(("id" = String, Path, description = "Quest id")),
    responses(
        (status = 204, description = "Every member's pane is closed and the quest is done. Transcripts stay on disk."),
        (status = 403, body = ApiError),
        (status = 404, description = "`quest_not_found`", body = ApiError),
        (status = 502, body = ApiError),
    )
)]
pub(crate) async fn close_quest(
    State(s): State<AppState>,
    Path(id): Path<String>,
) -> ApiResult<StatusCode> {
    s.service.close_quest(&id).await?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Debug, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub(crate) struct MessagesQuery {
    /// Return messages older than this id (`next_before` of the previous page).
    before: Option<String>,
    /// Page size, 1–200 (default 50).
    limit: Option<usize>,
}

#[utoipa::path(
    get, path = "/v0/agents/{id}/messages",
    params(("id" = String, Path, description = "Agent id"), MessagesQuery),
    responses(
        (status = 200, body = MessagePage),
        (status = 400, body = ApiError),
        (status = 403, body = ApiError),
        (status = 404, description = "`agent_not_found`, or `no_transcript` for a session without one. A session started from the phone has an empty list until Claude writes its transcript.", body = ApiError),
        (status = 502, body = ApiError),
    )
)]
pub(crate) async fn messages(
    State(s): State<AppState>,
    Path(id): Path<String>,
    query: Result<Query<MessagesQuery>, QueryRejection>,
) -> ApiResult<Json<MessagePage>> {
    let Query(q) = query?;
    let limit = match q.limit {
        None => DEFAULT_LIMIT,
        Some(n @ 1..=MAX_LIMIT) => n,
        Some(_) => {
            return Err(AppError::BadRequest(format!(
                "limit must be between 1 and {MAX_LIMIT}"
            )));
        }
    };
    Ok(Json(
        s.service.messages(&id, q.before.as_deref(), limit).await?,
    ))
}

#[utoipa::path(
    get, path = "/v0/agents/{id}/messages/{msg}/full",
    params(("id" = String, Path, description = "Agent id"), ("msg" = String, Path, description = "Message id")),
    responses(
        (status = 200, body = FullToolOutput),
        (status = 403, body = ApiError),
        (status = 404, body = ApiError),
        (status = 502, body = ApiError),
    )
)]
pub(crate) async fn full_tool_output(
    State(s): State<AppState>,
    Path((id, msg)): Path<(String, String)>,
) -> ApiResult<Json<FullToolOutput>> {
    Ok(Json(s.service.full_tool_output(&id, &msg).await?))
}

#[utoipa::path(
    post, path = "/v0/agents/{id}/prompt",
    params(("id" = String, Path, description = "Agent id")),
    request_body = PromptRequest,
    responses(
        (status = 204, description = "Submitted"),
        (status = 400, description = "Empty without images, longer than 16 KiB, contains control characters, more than 5 images, or an unknown image id", body = ApiError),
        (status = 403, body = ApiError),
        (status = 404, body = ApiError),
        (status = 409, description = "`agent_blocked`: answer the pending prompt first. `member_needs_direct`: the session is a quest member that doesn't lead; send `direct: true` to talk to it anyway.", body = ApiError),
        (status = 502, body = ApiError),
    )
)]
pub(crate) async fn prompt(
    State(s): State<AppState>,
    Path(id): Path<String>,
    body: Result<Json<PromptRequest>, JsonRejection>,
) -> ApiResult<StatusCode> {
    let Json(req) = body?;
    validate_images(&req.images)?;
    validate_prompt(&req.text, !req.images.is_empty())?;
    s.service
        .prompt(&id, &req.text, &req.images, req.direct)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

fn validate_images(images: &[String]) -> ApiResult<()> {
    if images.len() > MAX_IMAGES_PER_PROMPT {
        return Err(AppError::BadRequest(format!(
            "at most {MAX_IMAGES_PER_PROMPT} images per prompt"
        )));
    }
    Ok(())
}

/// The text is typed into a terminal, so control characters (escape sequences, Ctrl-keys)
/// would amount to arbitrary key input. Only newline and tab are allowed. Text may be empty when
/// images go with it.
fn validate_prompt(text: &str, has_images: bool) -> ApiResult<()> {
    if text.trim().is_empty() && !has_images {
        return Err(AppError::BadRequest("text must not be empty".into()));
    }
    if text.len() > MAX_PROMPT_BYTES {
        return Err(AppError::BadRequest(format!(
            "text must be at most {MAX_PROMPT_BYTES} bytes"
        )));
    }
    if text
        .chars()
        .any(|c| c.is_control() && c != '\n' && c != '\t')
    {
        return Err(AppError::BadRequest(
            "text must not contain control characters".into(),
        ));
    }
    Ok(())
}

#[utoipa::path(
    get, path = "/v0/agents/{id}/pending",
    params(("id" = String, Path, description = "Agent id")),
    responses(
        (status = 200, body = Pending),
        (status = 403, body = ApiError),
        (status = 404, body = ApiError),
        (status = 409, description = "`not_pending`", body = ApiError),
        (status = 502, body = ApiError),
    )
)]
pub(crate) async fn pending(
    State(s): State<AppState>,
    Path(id): Path<String>,
) -> ApiResult<Json<Pending>> {
    Ok(Json(s.service.pending(&id).await?))
}

#[utoipa::path(
    post, path = "/v0/agents/{id}/respond",
    params(("id" = String, Path, description = "Agent id")),
    request_body = RespondRequest,
    responses(
        (status = 204, description = "Sent"),
        (status = 400, description = "Unknown choice or option number outside 1–9", body = ApiError),
        (status = 403, body = ApiError),
        (status = 404, body = ApiError),
        (status = 409, description = "`not_pending`", body = ApiError),
        (status = 502, body = ApiError),
    )
)]
pub(crate) async fn respond(
    State(s): State<AppState>,
    Path(id): Path<String>,
    body: Result<Json<RespondRequest>, JsonRejection>,
) -> ApiResult<StatusCode> {
    let Json(req) = body?;
    if let RespondAction::Option { number } = req.action
        && !(1..=9).contains(&number)
    {
        return Err(AppError::BadRequest(
            "option number must be between 1 and 9".into(),
        ));
    }
    s.service.respond(&id, req).await?;
    Ok(StatusCode::NO_CONTENT)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prompt_validation() {
        assert!(validate_prompt("hello\n\tworld", false).is_ok());
        assert!(validate_prompt(" \n ", false).is_err());
        assert!(validate_prompt("", true).is_ok());
        assert!(validate_prompt("\x1b[A", true).is_err());
        assert!(validate_prompt("a\rb", false).is_err());
        assert!(validate_prompt(&"x".repeat(MAX_PROMPT_BYTES), false).is_ok());
        assert!(validate_prompt(&"x".repeat(MAX_PROMPT_BYTES + 1), false).is_err());
        assert!(validate_images(&vec!["a".into(); MAX_IMAGES_PER_PROMPT]).is_ok());
        assert!(validate_images(&vec!["a".into(); MAX_IMAGES_PER_PROMPT + 1]).is_err());
    }
}
