//! `/v0` auth: the TCP peer must be loopback (i.e. `tailscale serve` on this machine) and
//! `Tailscale-User-Login` must be an allowlisted login. Tailscale strips client-supplied
//! copies of the header, so the loopback check is what makes trusting it sound.

use std::net::SocketAddr;

use axum::extract::rejection::ExtensionRejection;
use axum::extract::{ConnectInfo, Request, State};
use axum::http::HeaderMap;
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};

use crate::AppState;
use crate::error::AppError;

pub const LOGIN_HEADER: &str = "tailscale-user-login";

/// The authenticated login, attached to the response for the access log.
#[derive(Clone)]
pub(crate) struct Login(pub String);

pub(crate) async fn require_login(
    State(state): State<AppState>,
    peer: Result<ConnectInfo<SocketAddr>, ExtensionRejection>,
    req: Request,
    next: Next,
) -> Response {
    // Missing peer info (not served with connect info) fails closed.
    let peer_is_loopback =
        peer.is_ok_and(|ConnectInfo(addr)| addr.ip().to_canonical().is_loopback());
    let login = match login(req.headers()) {
        Some(login) if peer_is_loopback && state.allowed_logins.contains(login) => login.to_owned(),
        other => {
            tracing::warn!(peer_is_loopback, "rejected unauthenticated request");
            return AppError::Forbidden(other.map(str::to_owned)).into_response();
        }
    };
    let mut resp = next.run(req).await;
    resp.extensions_mut().insert(Login(login));
    resp
}

/// Exactly one header value, plain ASCII. RFC 2047 encoded-words (`=?utf-8?q?...?=`, which
/// Tailscale uses for non-ASCII values) are rejected rather than decoded: allowlisted logins
/// are plain addresses, and never matching an encoded form avoids normalization ambiguity.
fn login(headers: &HeaderMap) -> Option<&str> {
    let mut values = headers.get_all(LOGIN_HEADER).iter();
    let value = values.next()?;
    if values.next().is_some() {
        return None;
    }
    let value = value.to_str().ok()?;
    (!value.is_empty() && !value.contains("=?")).then_some(value)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn headers(values: &[&str]) -> HeaderMap {
        let mut h = HeaderMap::new();
        for v in values {
            h.append(LOGIN_HEADER, v.parse().expect("valid header"));
        }
        h
    }

    #[test]
    fn parses_single_plain_login() {
        assert_eq!(login(&headers(&["a@b.c"])), Some("a@b.c"));
        assert_eq!(login(&headers(&[])), None);
        assert_eq!(login(&headers(&[""])), None);
        assert_eq!(login(&headers(&["a@b.c", "a@b.c"])), None);
        assert_eq!(login(&headers(&["=?utf-8?q?a=40b.c?="])), None);
    }
}
