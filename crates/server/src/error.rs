use axum::Json;
use axum::extract::rejection::{BytesRejection, JsonRejection, QueryRejection};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use pocket_api::ApiError;
use pocket_core::ServiceError;

#[derive(Debug)]
pub(crate) enum AppError {
    /// With the login the request came with, if it had a usable one.
    Forbidden(Option<String>),
    NotFound,
    BadRequest(String),
    PayloadTooLarge,
    Service(ServiceError),
}

impl From<ServiceError> for AppError {
    fn from(e: ServiceError) -> Self {
        Self::Service(e)
    }
}

impl From<JsonRejection> for AppError {
    fn from(e: JsonRejection) -> Self {
        if e.status() == StatusCode::PAYLOAD_TOO_LARGE {
            Self::PayloadTooLarge
        } else {
            Self::BadRequest(e.body_text())
        }
    }
}

impl From<BytesRejection> for AppError {
    fn from(e: BytesRejection) -> Self {
        if e.status() == StatusCode::PAYLOAD_TOO_LARGE {
            Self::PayloadTooLarge
        } else {
            Self::BadRequest(e.body_text())
        }
    }
}

impl From<QueryRejection> for AppError {
    fn from(e: QueryRejection) -> Self {
        Self::BadRequest(e.body_text())
    }
}

impl IntoResponse for AppError {
    fn into_response(self) -> Response {
        let (status, code, message) = match self {
            Self::Forbidden(login) => return forbidden(login),
            Self::NotFound => (StatusCode::NOT_FOUND, "not_found", "not found".to_owned()),
            Self::BadRequest(m) => (StatusCode::BAD_REQUEST, "bad_request", m),
            Self::PayloadTooLarge => (
                StatusCode::PAYLOAD_TOO_LARGE,
                "payload_too_large",
                "request body too large".to_owned(),
            ),
            Self::Service(e) => {
                let status = match e {
                    ServiceError::AgentNotFound
                    | ServiceError::MessageNotFound
                    | ServiceError::NoTranscript
                    | ServiceError::ProjectNotFound
                    | ServiceError::QuestNotFound => StatusCode::NOT_FOUND,
                    ServiceError::AgentBlocked
                    | ServiceError::NotPending
                    | ServiceError::PromptChanged
                    | ServiceError::ProjectNotReady
                    | ServiceError::StartInProgress
                    | ServiceError::MemberNeedsDirect
                    | ServiceError::WrongStage(_) => StatusCode::CONFLICT,
                    ServiceError::BadRequest(_) => StatusCode::BAD_REQUEST,
                    ServiceError::StatsNotReady => StatusCode::SERVICE_UNAVAILABLE,
                    ServiceError::Upstream(_) => StatusCode::BAD_GATEWAY,
                };
                let message = match &e {
                    // Details go to the log only.
                    ServiceError::Upstream(detail) => {
                        tracing::warn!(detail, "upstream error");
                        "upstream error".to_owned()
                    }
                    e => e.to_string(),
                };
                (status, e.code(), message)
            }
        };
        let body = ApiError {
            code: code.to_owned(),
            message,
            login: None,
            reason: None,
        };
        (status, Json(body)).into_response()
    }
}

/// The 403 says which login the request came with, so the app can show who it's signed in as;
/// nothing about who is allowed.
fn forbidden(login: Option<String>) -> Response {
    let (message, reason) = match &login {
        Some(l) => (format!("This computer doesn't allow {l}."), "not_allowed"),
        None => (
            "The request came without a Tailscale login; tagged devices have none.".to_owned(),
            "no_login",
        ),
    };
    let body = ApiError {
        code: "forbidden".to_owned(),
        message,
        login,
        reason: Some(reason.to_owned()),
    };
    (StatusCode::FORBIDDEN, Json(body)).into_response()
}

pub(crate) async fn not_found() -> AppError {
    AppError::NotFound
}
