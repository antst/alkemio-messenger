use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use amsg_auth::{OidcClient, OidcConfig};
use amsg_core::{CoreEvent, EngineConfig, MessengerEngine};
use amsg_domain::{ChatFilter, DomainError, DomainResult, PushTransport, SyncStatus};
use serde::Serialize;
use url::Url;

use crate::file_store::FileSecureStore;
use crate::headless_oauth::drive_headless_oauth;
use crate::loopback::LoopbackCallbackServer;

#[derive(Debug, Clone)]
pub struct LiveE2eConfig {
    pub homeserver_url: Url,
    pub graphql_url: Url,
    pub server_name: String,
    pub client_id: String,
    pub email: String,
    pub password: String,
    pub data_dir: PathBuf,
    pub test_push: bool,
    pub timeout: Duration,
}

#[derive(Debug, Clone, Serialize)]
pub struct StepReport {
    pub name: String,
    pub status: String,
    pub detail: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct LiveE2eReport {
    pub passed: bool,
    pub homeserver_url: String,
    pub server_name: String,
    pub client_id: String,
    pub steps: Vec<StepReport>,
}

/// Derives the default Matrix `server_name` from a homeserver URL matching
/// `alkem-io/server-go`'s `MATRIX_SERVER_NAME` convention (`host` for default ports,
/// `host:port` for non-default ports such as `localhost:3620`).
pub fn default_server_name(homeserver_url: &Url) -> DomainResult<String> {
    let host = homeserver_url.host_str().ok_or_else(|| {
        DomainError::InvalidConfig(format!("homeserver_url has no host: {homeserver_url}"))
    })?;
    match homeserver_url.port() {
        Some(port) => Ok(format!("{host}:{port}")),
        None => Ok(host.to_string()),
    }
}

/// Derives `<homeserver>/graphql` from a homeserver base URL.
pub fn default_graphql_url(homeserver_url: &Url) -> DomainResult<Url> {
    homeserver_url
        .join("/graphql")
        .map_err(|e| DomainError::InvalidConfig(format!("derive graphql url: {e}")))
}

pub async fn run_live_e2e(cfg: LiveE2eConfig) -> DomainResult<LiveE2eReport> {
    let mut steps = Vec::new();

    // 1. Bind RFC 8252 loopback callback listener (`http://127.0.0.1:<port>/callback`).
    let loopback = LoopbackCallbackServer::bind().await?;
    let redirect_uri = loopback.redirect_uri().clone();
    steps.push(StepReport {
        name: "loopback_bind".into(),
        status: "PASS".into(),
        detail: redirect_uri.to_string(),
    });

    // 2. Construct MessengerEngine with FileSecureStore in isolated data_dir.
    let store = Arc::new(FileSecureStore::new(cfg.data_dir.join("secrets.json"))?);
    let engine = MessengerEngine::new(
        EngineConfig::new(
            cfg.homeserver_url.clone(),
            cfg.graphql_url.clone(),
            cfg.server_name.clone(),
            cfg.data_dir.clone(),
            OidcConfig {
                client_id: cfg.client_id.clone(),
                redirect_uri: redirect_uri.clone(),
                audiences: Vec::new(),
            },
        ),
        store,
    )?;

    // 3. OIDC discovery + PKCE authorize request verification.
    let auth_req = engine.begin_login().await?;
    let query_scope = auth_req
        .authorize_url
        .query_pairs()
        .find(|(k, _)| k == "scope")
        .map(|(_, v)| v.into_owned())
        .unwrap_or_default();
    let expected_scope = format!(
        "urn:matrix:client:api:* urn:matrix:client:device:{}",
        auth_req.device_id.as_str()
    );
    if query_scope != expected_scope {
        return Err(DomainError::Protocol(format!(
            "unexpected authorize scope: got {query_scope:?}, expected {expected_scope:?}"
        )));
    }
    if auth_req.state.len() < 8 {
        return Err(DomainError::Protocol(format!(
            "OAuth state shorter than 8 chars: {}",
            auth_req.state.len()
        )));
    }
    steps.push(StepReport {
        name: "oidc_begin_login".into(),
        status: "PASS".into(),
        detail: format!(
            "device_id={} scope={query_scope:?} state_len={}",
            auth_req.device_id.as_str(),
            auth_req.state.len()
        ),
    });

    // 4. Drive headless Kratos login + Hydra consent -> loopback callback concurrently.
    let expected_state = auth_req.state.clone();
    let timeout = cfg.timeout;
    let wait_handle =
        tokio::spawn(async move { loopback.wait_for_callback(&expected_state, timeout).await });

    let oauth_res = drive_headless_oauth(
        &auth_req.authorize_url,
        &redirect_uri,
        &cfg.email,
        &cfg.password,
    )
    .await?;
    let callback = wait_handle
        .await
        .map_err(|e| DomainError::Protocol(format!("loopback wait task panicked: {e}")))??;

    steps.push(StepReport {
        name: "headless_kratos_hydra_consent".into(),
        status: "PASS".into(),
        detail: format!(
            "consent_page_seen={} hops={}",
            oauth_res.consent_page_seen,
            oauth_res.hops.len()
        ),
    });

    // 5. Complete login (PKCE token exchange + /_matrix/client/v3/account/whoami verification).
    let session = engine
        .complete_login(&callback.code, &callback.state)
        .await?;
    let has_refresh = session.refresh_token.is_some();
    if !has_refresh {
        return Err(DomainError::Protocol(
            "token exchange did not return a refresh_token".into(),
        ));
    }
    steps.push(StepReport {
        name: "complete_login_whoami".into(),
        status: "PASS".into(),
        detail: format!(
            "actor={} matrix_user={} device={} refresh_token_present={has_refresh}",
            session.actor_id.0,
            session.matrix_user_id,
            session.device_id.as_str()
        ),
    });

    // 6. Verify GraphQL viewer() with the same combined bearer token (#263 D5).
    let viewer = engine.viewer().await?;
    steps.push(StepReport {
        name: "graphql_viewer".into(),
        status: "PASS".into(),
        detail: format!(
            "actor={} matrix_user={} unread_notifications={} second_factor_required={}",
            viewer.actor_id.0,
            viewer.matrix_user_id,
            viewer.unread_notifications,
            viewer.second_factor_required
        ),
    });

    // 7. Start Sliding Sync (MSC4186 / simplified MSC3575) and wait for SyncStatus::Syncing.
    let mut events = engine.subscribe();
    engine.start_sync().await?;
    let sync_wait = tokio::time::timeout(cfg.timeout, async {
        loop {
            match events.recv().await {
                Ok(CoreEvent::SyncStatusChanged(SyncStatus::Syncing)) => return Ok(()),
                Ok(CoreEvent::Error { message }) => {
                    return Err(DomainError::Protocol(format!("sync error: {message}")));
                }
                Ok(_) => continue,
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                Err(tokio::sync::broadcast::error::RecvError::Closed) => {
                    return Err(DomainError::Protocol("event bus closed during sync".into()));
                }
            }
        }
    })
    .await
    .map_err(|_| {
        DomainError::Unavailable("timed out waiting for Sliding Sync Syncing state".into())
    })?;
    sync_wait?;
    let rooms = engine.cached_conversations(&ChatFilter::All, false)?;
    engine.stop_sync().await;
    steps.push(StepReport {
        name: "matrix_sliding_sync".into(),
        status: "PASS".into(),
        detail: format!("reached Syncing, cached_rooms={}", rooms.len()),
    });

    // 8. Verify rotating OAuth refresh via TokenManager + GraphQL + Matrix on rotated token.
    let mut expired_session = session.clone();
    expired_session.expires_at_unix_secs = Some(1);
    engine.login_with_session(expired_session).await?;
    let viewer_after_refresh = engine.viewer().await?;
    let _users_after_refresh = engine.search_users("admin", 5).await?;
    let rotated = engine
        .restore_session()
        .await?
        .ok_or_else(|| DomainError::Storage("missing session after refresh".into()))?;
    if rotated.access_token == session.access_token {
        return Err(DomainError::Protocol(
            "expected rotated access_token after refresh".into(),
        ));
    }
    if rotated.refresh_token == session.refresh_token || rotated.refresh_token.is_none() {
        return Err(DomainError::Protocol(
            "expected rotated refresh_token after refresh".into(),
        ));
    }
    steps.push(StepReport {
        name: "rotating_refresh_matrix_and_graphql".into(),
        status: "PASS".into(),
        detail: format!(
            "rotated access+refresh persisted; actor={} graphql+matrix OK",
            viewer_after_refresh.actor_id.0
        ),
    });

    // 9. Optional push subscription lifecycle verification.
    if cfg.test_push {
        let synthetic_token = format!("amsg-e2e-apns-{}", uuid::Uuid::new_v4().simple());
        match engine
            .register_push_token(PushTransport::Apns, &synthetic_token, Some("amsg-cli-e2e"))
            .await
        {
            Ok(info) => {
                steps.push(StepReport {
                    name: "graphql_subscribe_push".into(),
                    status: "PASS".into(),
                    detail: format!("subscription_id={} status={}", info.id, info.status),
                });
            }
            Err(DomainError::Unavailable(msg)) => {
                steps.push(StepReport {
                    name: "graphql_subscribe_push".into(),
                    status: "SKIP".into(),
                    detail: format!("push disabled on dev stack: {msg}"),
                });
            }
            Err(err) => return Err(err),
        }
    }

    // 10. Clean logout (Matrix /v3/logout + push unsubscribe + local session wipe)
    //     and verify Matrix token + refresh token are revoked server-side.
    engine.logout().await?;
    let restored = engine.restore_session().await?;
    if restored.is_some() {
        return Err(DomainError::Storage(
            "restore_session returned Some after logout".into(),
        ));
    }
    let http = reqwest::Client::new();
    let whoami_url = cfg
        .homeserver_url
        .join("/_matrix/client/v3/account/whoami")
        .map_err(|e| DomainError::InvalidConfig(format!("whoami url: {e}")))?;
    let post_logout_whoami = http
        .get(whoami_url)
        .bearer_auth(&rotated.access_token)
        .send()
        .await
        .map_err(|e| DomainError::Network(format!("post-logout whoami: {e}")))?;
    if post_logout_whoami.status().as_u16() != 401 {
        return Err(DomainError::Protocol(format!(
            "expected HTTP 401 on post-logout Matrix whoami, got {}",
            post_logout_whoami.status().as_u16()
        )));
    }
    let oidc = OidcClient::new(http);
    let metadata = oidc.discover(&cfg.homeserver_url).await?;
    let oidc_cfg = OidcConfig {
        client_id: cfg.client_id.clone(),
        redirect_uri: redirect_uri.clone(),
        audiences: Vec::new(),
    };
    let refresh_after_logout = oidc
        .refresh(
            &metadata,
            &oidc_cfg,
            rotated.refresh_token.as_deref().unwrap_or_default(),
        )
        .await;
    if !matches!(refresh_after_logout, Err(DomainError::Unauthenticated(_))) {
        return Err(DomainError::Protocol(format!(
            "expected Unauthenticated on post-logout refresh, got {refresh_after_logout:?}"
        )));
    }
    steps.push(StepReport {
        name: "logout_and_revocation".into(),
        status: "PASS".into(),
        detail:
            "logout 200, local wipe OK, post-logout Matrix whoami=401, refresh=400 invalid_grant"
                .into(),
    });

    Ok(LiveE2eReport {
        passed: true,
        homeserver_url: cfg.homeserver_url.to_string(),
        server_name: cfg.server_name,
        client_id: cfg.client_id,
        steps,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn derives_server_name_and_graphql_url_accurately() {
        let dev = Url::parse("http://localhost:3620").unwrap();
        assert_eq!(default_server_name(&dev).unwrap(), "localhost:3620");
        assert_eq!(
            default_graphql_url(&dev).unwrap().as_str(),
            "http://localhost:3620/graphql"
        );

        let prod = Url::parse("https://alkem.io").unwrap();
        assert_eq!(default_server_name(&prod).unwrap(), "alkem.io");
        assert_eq!(
            default_graphql_url(&prod).unwrap().as_str(),
            "https://alkem.io/graphql"
        );
    }
}
