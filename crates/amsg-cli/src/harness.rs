use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use amsg_auth::{OidcClient, OidcConfig};
use amsg_core::{CoreEvent, EngineConfig, MessengerEngine};
use amsg_domain::{AuthSession, ChatFilter, DomainError, DomainResult, PushTransport, SyncStatus};
use serde::{Deserialize, Serialize};
use url::Url;

use crate::file_store::FileSecureStore;
use crate::headless_oauth::drive_headless_oauth;
use crate::loopback::LoopbackCallbackServer;

const SHARED_DEFAULT_ACCOUNT: &str = "admin@alkem.io";

#[derive(Debug, Clone)]
pub struct LiveE2eConfig {
    pub homeserver_url: Url,
    pub graphql_url: Url,
    pub server_name: String,
    pub client_id: String,
    pub email: String,
    pub password: String,
    pub data_dir: PathBuf,
    /// Opt-in push subscription probe. Requires both `test_push = true` AND explicit
    /// `disposable_push_account_confirmed = true` (and never the shared default `admin@alkem.io`),
    /// because `server-go` `SubscribePush` calls `TrimPush` at the user's device cap and can
    /// evict an existing subscription that logout cannot restore.
    pub test_push: bool,
    pub disposable_push_account_confirmed: bool,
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

/// Guards against running the live push probe (`subscribePush` -> `TrimPush`) on any shared
/// or non-disposable account, which could evict another active device subscription at the
/// server's device cap.
pub fn validate_push_probe_account(
    test_push: bool,
    disposable_account_confirmed: bool,
    email: &str,
) -> DomainResult<()> {
    if !test_push {
        return Ok(());
    }
    if email.trim().eq_ignore_ascii_case(SHARED_DEFAULT_ACCOUNT) {
        return Err(DomainError::InvalidConfig(format!(
            "refusing to run push probe on shared default account {SHARED_DEFAULT_ACCOUNT} \
             (SubscribePush calls TrimPush and may evict an existing device)"
        )));
    }
    if !disposable_account_confirmed {
        return Err(DomainError::InvalidConfig(
            "push probe requires explicit confirmation that the target account is a disposable \
             test identity (--disposable-push-account / AMSG_LIVE_DISPOSABLE_PUSH_ACCOUNT=1) \
             because SubscribePush triggers TrimPush at the device cap"
                .into(),
        ));
    }
    Ok(())
}

/// Retries `engine.logout()` on transient errors (including HTTP 500/502 mapped to `Protocol`
/// by `MatrixHttp` / `AlkemioGraphqlClient`) while keeping the same in-memory `MessengerEngine`
/// alive so temporary server/network errors never strand a server-side device grant.
pub async fn logout_with_retry(engine: &MessengerEngine) -> DomainResult<()> {
    let backoffs = [
        Duration::from_millis(250),
        Duration::from_millis(500),
        Duration::from_secs(1),
    ];
    let mut attempt = 0;
    loop {
        match engine.logout().await {
            Ok(()) => return Ok(()),
            Err(err) if is_retryable_logout_err(&err) && attempt < backoffs.len() => {
                tokio::time::sleep(backoffs[attempt]).await;
                attempt += 1;
            }
            Err(err) => return Err(err),
        }
    }
}

fn is_retryable_logout_err(err: &DomainError) -> bool {
    matches!(
        err,
        DomainError::Network(_)
            | DomainError::Unavailable(_)
            | DomainError::Protocol(_)
            | DomainError::RateLimited { .. }
    )
}

pub async fn run_live_e2e(cfg: LiveE2eConfig) -> DomainResult<LiveE2eReport> {
    validate_push_probe_account(
        cfg.test_push,
        cfg.disposable_push_account_confirmed,
        &cfg.email,
    )?;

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
        &cfg.homeserver_url,
        &redirect_uri,
        &cfg.email,
        &cfg.password,
    )
    .await?;
    let callback = wait_handle
        .await
        .map_err(|e| DomainError::Protocol(format!("loopback wait task panicked: {e}")))??;

    // #263 D6 requires the consent screen on EVERY sign-in.
    if !oauth_res.consent_page_seen {
        return Err(DomainError::Protocol(
            "expected Hydra consent page ('Continue to Alkemio Messenger?'), but sign-in bypassed consent"
                .into(),
        ));
    }

    steps.push(StepReport {
        name: "headless_kratos_hydra_consent".into(),
        status: "PASS".into(),
        detail: format!("consent_page_seen=true hops={}", oauth_res.hops.len()),
    });

    // 5. Complete login (PKCE token exchange + /_matrix/client/v3/account/whoami verification).
    let session = engine
        .complete_login(&callback.code, &callback.state)
        .await?;
    let device_id = session.device_id.as_str().to_string();
    let has_refresh = session.refresh_token.is_some();
    if !has_refresh {
        return Err(fail_with_cleanup(
            &engine,
            &device_id,
            DomainError::Protocol("token exchange did not return a refresh_token".into()),
        )
        .await);
    }
    steps.push(StepReport {
        name: "complete_login_whoami".into(),
        status: "PASS".into(),
        detail: format!(
            "actor={} matrix_user={} device={} refresh_token_present=true",
            session.actor_id.0, session.matrix_user_id, device_id
        ),
    });

    // Once the server-side device grant is active, run all post-login checks inside a helper
    // so ANY error retries remote `engine.logout()` on this live engine and surfaces any
    // incomplete revocation explicitly.
    let rotated = match run_authenticated_steps(&engine, &cfg, &session, &mut steps).await {
        Ok(rotated) => rotated,
        Err(err) => {
            engine.stop_sync().await;
            return Err(fail_with_cleanup(&engine, &device_id, err).await);
        }
    };

    // 10. Clean logout (Matrix /v3/logout + push unsubscribe + local session wipe)
    //     and verify Matrix token (HTTP 401) + refresh token (HTTP 400 error=invalid_grant).
    if let Err(err) = logout_with_retry(&engine).await {
        return Err(DomainError::Unavailable(format!(
            "remote logout cleanup incomplete for device_id={device_id}: {err}"
        )));
    }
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

    let oidc = OidcClient::new(http.clone());
    let metadata = oidc.discover(&cfg.homeserver_url).await?;
    verify_refresh_revoked_invalid_grant(
        &http,
        &metadata.token_endpoint,
        &cfg.client_id,
        rotated.refresh_token.as_deref().unwrap_or_default(),
    )
    .await?;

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

async fn fail_with_cleanup(
    engine: &MessengerEngine,
    device_id: &str,
    primary_err: DomainError,
) -> DomainError {
    match logout_with_retry(engine).await {
        Ok(()) => primary_err,
        Err(cleanup_err) => DomainError::Unavailable(format!(
            "{primary_err}; WARNING: remote logout cleanup also failed for device_id={device_id} ({cleanup_err})"
        )),
    }
}

async fn run_authenticated_steps(
    engine: &MessengerEngine,
    cfg: &LiveE2eConfig,
    session: &AuthSession,
    steps: &mut Vec<StepReport>,
) -> DomainResult<AuthSession> {
    // 6. Verify GraphQL viewer() with the same combined bearer token (#263 D5).
    let viewer = engine.viewer().await?;
    steps.push(StepReport {
        name: "graphql_viewer".into(),
        status: "PASS".into(),
        detail: format!(
            "actor={} unread_notifications={} second_factor_required={}",
            viewer.actor_id.0, viewer.unread_notifications, viewer.second_factor_required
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

    // 9. Opt-in push subscription verification (only allowed on dedicated test identity).
    if cfg.test_push {
        let synthetic_token = format!("amsg-e2e-apns-{}", uuid::Uuid::new_v4().simple());
        let info = engine
            .register_push_token(PushTransport::Apns, &synthetic_token, Some("amsg-cli-e2e"))
            .await?;
        steps.push(StepReport {
            name: "graphql_subscribe_push".into(),
            status: "PASS".into(),
            detail: format!("subscription_id={} status={}", info.id, info.status),
        });
    }

    Ok(rotated)
}

#[derive(Debug, Deserialize)]
struct OAuthErrorBody {
    error: Option<String>,
}

/// Directly asserts that the OAuth token endpoint rejects the revoked refresh token with
/// exact HTTP `400` and JSON `{"error": "invalid_grant"}`, without ever logging tokens.
async fn verify_refresh_revoked_invalid_grant(
    http: &reqwest::Client,
    token_endpoint: &str,
    client_id: &str,
    refresh_token: &str,
) -> DomainResult<()> {
    let resp = http
        .post(token_endpoint)
        .form(&[
            ("grant_type", "refresh_token"),
            ("client_id", client_id),
            ("refresh_token", refresh_token),
        ])
        .send()
        .await
        .map_err(|e| DomainError::Network(format!("post-logout refresh check: {e}")))?;

    let status = resp.status().as_u16();
    if status != 400 {
        return Err(DomainError::Protocol(format!(
            "expected HTTP 400 invalid_grant on post-logout refresh, got HTTP {status} (token response redacted)"
        )));
    }
    let parsed: OAuthErrorBody = resp.json().await.map_err(|_| {
        DomainError::Protocol(
            "post-logout refresh returned HTTP 400 with non-JSON error body".into(),
        )
    })?;
    if parsed.error.as_deref() != Some("invalid_grant") {
        return Err(DomainError::Protocol(format!(
            "expected OAuth error=invalid_grant on post-logout refresh, got {:?}",
            parsed.error
        )));
    }
    Ok(())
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

    #[test]
    fn push_probe_requires_dedicated_non_default_identity() {
        validate_push_probe_account(false, false, "admin@alkem.io").unwrap();
        assert!(matches!(
            validate_push_probe_account(true, true, "admin@alkem.io"),
            Err(DomainError::InvalidConfig(_))
        ));
        assert!(matches!(
            validate_push_probe_account(true, true, " ADMIN@ALKEM.IO "),
            Err(DomainError::InvalidConfig(_))
        ));
        // Any non-default account without explicit disposable confirmation is also rejected.
        assert!(matches!(
            validate_push_probe_account(true, false, "other-user@alkem.io"),
            Err(DomainError::InvalidConfig(_))
        ));
        validate_push_probe_account(true, true, "e2e-push-bot@alkem.io").unwrap();
    }

    #[tokio::test]
    async fn logout_with_retry_recovers_from_transient_http_500_on_same_engine() {
        use amsg_auth::InMemorySecureStore;
        use amsg_domain::{ActorId, DeviceId};
        use std::sync::atomic::{AtomicUsize, Ordering};
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let hits = Arc::new(AtomicUsize::new(0));
        let hits_srv = hits.clone();

        tokio::spawn(async move {
            for _ in 0..2 {
                let (mut sock, _) = listener.accept().await.unwrap();
                let mut buf = [0u8; 2048];
                let _ = sock.read(&mut buf).await;
                let n = hits_srv.fetch_add(1, Ordering::SeqCst);
                let resp = if n == 0 {
                    "HTTP/1.1 500 Internal Server Error\r\nContent-Type: application/json\r\nContent-Length: 23\r\n\r\n{\"error\":\"db glitch\"}"
                } else {
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}"
                };
                let _ = sock.write_all(resp.as_bytes()).await;
                let _ = sock.shutdown().await;
            }
        });

        let dir = std::env::temp_dir().join(format!("amsg-cli-logout500-{}", uuid::Uuid::new_v4()));
        let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();
        let graphql = base.join("/graphql").unwrap();
        let store = Arc::new(InMemorySecureStore::default());
        let engine = MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                graphql.clone(),
                format!("127.0.0.1:{port}"),
                dir.clone(),
                OidcConfig::default(),
            ),
            store,
        )
        .unwrap();

        let actor_id = ActorId(uuid::Uuid::new_v4());
        engine
            .login_with_session(AuthSession {
                homeserver_url: base,
                graphql_url: graphql,
                server_name: format!("127.0.0.1:{port}"),
                actor_id,
                matrix_user_id: format!("@{}:127.0.0.1:{port}", actor_id.0),
                device_id: DeviceId("dev-500-retry".into()),
                access_token: "live-at".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(i64::MAX / 2),
            })
            .await
            .unwrap();

        logout_with_retry(&engine).await.unwrap();
        assert_eq!(hits.load(Ordering::SeqCst), 2);
        assert!(engine.restore_session().await.unwrap().is_none());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn verify_refresh_revoked_requires_exact_400_invalid_grant_and_redacts_secrets() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        async fn spawn_one_shot(response: &'static str) -> String {
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let addr = listener.local_addr().unwrap();
            tokio::spawn(async move {
                let (mut sock, _) = listener.accept().await.unwrap();
                let mut buf = [0u8; 2048];
                let _ = sock.read(&mut buf).await;
                let _ = sock.write_all(response.as_bytes()).await;
                let _ = sock.shutdown().await;
            });
            format!("http://127.0.0.1:{}/token", addr.port())
        }

        let http = reqwest::Client::new();

        // Exact 400 invalid_grant passes
        let ok_url = spawn_one_shot(
            "HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\nContent-Length: 25\r\n\r\n{\"error\":\"invalid_grant\"}",
        )
        .await;
        verify_refresh_revoked_invalid_grant(&http, &ok_url, "alkemio-messenger", "rt-1")
            .await
            .unwrap();

        // 401 is rejected (not treated as 400 invalid_grant)
        let err_401_url = spawn_one_shot(
            "HTTP/1.1 401 Unauthorized\r\nContent-Type: application/json\r\nContent-Length: 25\r\n\r\n{\"error\":\"invalid_grant\"}",
        )
        .await;
        assert!(
            verify_refresh_revoked_invalid_grant(&http, &err_401_url, "alkemio-messenger", "rt-1")
                .await
                .is_err()
        );

        // Unexpected 200 with secret tokens fails AND NEVER leaks tokens in the error string
        let secret_body = "{\"access_token\":\"TOPSECRET_AT\",\"refresh_token\":\"TOPSECRET_RT\"}";
        let resp_200 = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{secret_body}",
            secret_body.len()
        );
        let leaked_url = spawn_one_shot(Box::leak(resp_200.into_boxed_str())).await;
        let err =
            verify_refresh_revoked_invalid_grant(&http, &leaked_url, "alkemio-messenger", "rt-1")
                .await
                .unwrap_err()
                .to_string();
        assert!(!err.contains("TOPSECRET_AT"));
        assert!(!err.contains("TOPSECRET_RT"));
    }
}
