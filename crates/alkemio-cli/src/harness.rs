use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

use alkemio_auth::{OidcClient, OidcConfig};
use alkemio_core::{CoreEvent, EngineConfig, EnqueueMediaRequest, MessengerEngine};
use alkemio_domain::{
    ActorId, AuthSession, ChatFilter, DomainError, DomainResult, MediaVariant, Mentions,
    MessageBody, MessageContent, PushTransport, RoomId, SendState, SyncStatus,
};
use serde::{Deserialize, Serialize};
use url::Url;
use uuid::Uuid;

use crate::file_store::FileSecureStore;
use crate::headless_oauth::drive_headless_oauth;
use crate::loopback::LoopbackCallbackServer;

const SHARED_DEFAULT_ACCOUNT: &str = "admin@alkem.io";

/// Minimal valid 1x1 red PNG used for cross-party media upload + Bearer download verification.
const TEST_PNG_1X1: &[u8] = &[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
    0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41, 0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
    0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D, 0xB0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
    0x44, 0xAE, 0x42, 0x60, 0x82,
];

#[derive(Debug, Clone)]
pub struct LiveTwoPartyE2eConfig {
    pub homeserver_url: Url,
    pub graphql_url: Url,
    pub server_name: String,
    pub client_id: String,
    pub alice_email: String,
    pub alice_password: String,
    pub bob_email: String,
    pub bob_password: String,
    pub data_dir: PathBuf,
    pub timeout: Duration,
}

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
             test identity (--disposable-push-account / ALKEMIO_LIVE_DISPOSABLE_PUSH_ACCOUNT=1) \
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
    let _ = logout_with_retry_returning_session(engine).await?;
    Ok(())
}

/// Like [`logout_with_retry`], returning the exact final `AuthSession` credential pair held
/// by the logout provider AFTER any in-flight adoption or mid-logout OAuth token rotation.
///
/// Acquires a [`alkemio_core::LogoutHandle`] once via `begin_logout()` and retries
/// `finish_logout(&handle)` with that exact handle so retries stay strictly bound to this
/// logout entry and never lose a confirmed Matrix revocation across late push retries.
pub async fn logout_with_retry_returning_session(
    engine: &MessengerEngine,
) -> DomainResult<Option<AuthSession>> {
    let backoffs = [
        Duration::from_millis(250),
        Duration::from_millis(500),
        Duration::from_secs(1),
    ];
    let mut attempt = 0;
    let handle = loop {
        match engine.begin_logout().await {
            Ok(h) => break h,
            Err(err) if is_retryable_logout_err(&err) && attempt < backoffs.len() => {
                tokio::time::sleep(backoffs[attempt]).await;
                attempt += 1;
            }
            Err(err) => return Err(err),
        }
    };
    loop {
        match engine.finish_logout(&handle).await {
            Ok(session) => return Ok(session),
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
            "expected Hydra consent page ('Continue to Alkemio?'), but sign-in bypassed consent"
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
    if let Err(err) = run_authenticated_steps(&engine, &cfg, &session, &mut steps).await {
        engine.stop_sync().await;
        return Err(fail_with_cleanup(&engine, &device_id, err).await);
    }

    // 10. Clean logout (Matrix /v3/logout + push unsubscribe + local session wipe)
    //     and verify Matrix token (HTTP 401) + refresh token (HTTP 400 error=invalid_grant)
    //     using the exact final credential pair held by the logout provider AFTER any
    //     mid-logout OAuth rotation (never running a fallible pre-logout snapshot that could
    //     skip logout cleanup).
    let revoked_session = match logout_with_retry_returning_session(&engine).await {
        Ok(Some(sess)) => sess,
        Ok(None) => {
            return Err(DomainError::Protocol(format!(
                "logout completed for device_id={device_id} but could not establish revoked credential pair"
            )));
        }
        Err(err) => {
            return Err(DomainError::Unavailable(format!(
                "remote logout cleanup incomplete for device_id={device_id}: {err}"
            )));
        }
    };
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
        .bearer_auth(&revoked_session.access_token)
        .send()
        .await
        .map_err(|e| DomainError::Network(format!("post-logout whoami: {e}")))?;
    if post_logout_whoami.status().as_u16() != 401 {
        return Err(DomainError::Protocol(format!(
            "expected HTTP 401 on post-logout Matrix whoami, got {}",
            post_logout_whoami.status().as_u16()
        )));
    }

    let revoked_refresh = revoked_session
        .refresh_token
        .as_deref()
        .filter(|t| !t.is_empty())
        .ok_or_else(|| {
            DomainError::Protocol("revoked session after logout had no refresh_token".into())
        })?;
    let oidc = OidcClient::new(http.clone());
    let metadata = oidc.discover(&cfg.homeserver_url).await?;
    verify_refresh_revoked_invalid_grant(
        &http,
        &metadata.token_endpoint,
        &cfg.client_id,
        revoked_refresh,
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
    let mut events = engine.try_subscribe()?;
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
    let rotated = engine.force_refresh().await?;
    let viewer_after_refresh = engine.viewer().await?;
    let _users_after_refresh = engine.search_users("admin", 5).await?;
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
        let synthetic_token = format!("alkemio-e2e-apns-{}", uuid::Uuid::new_v4().simple());
        let info = engine
            .register_push_token(
                PushTransport::Apns,
                &synthetic_token,
                Some("alkemio-cli-e2e"),
            )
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

struct SignedInParty {
    engine: MessengerEngine,
    actor_id: ActorId,
    device_id: String,
}

async fn sign_in_live_party(
    label: &str,
    cfg: &LiveTwoPartyE2eConfig,
    email: &str,
    password: &str,
    party_dir: PathBuf,
    steps: &mut Vec<StepReport>,
) -> DomainResult<SignedInParty> {
    let loopback = LoopbackCallbackServer::bind().await?;
    let redirect_uri = loopback.redirect_uri().clone();
    let store = Arc::new(FileSecureStore::new(party_dir.join("secrets.json"))?);
    let engine = MessengerEngine::new(
        EngineConfig::new(
            cfg.homeserver_url.clone(),
            cfg.graphql_url.clone(),
            cfg.server_name.clone(),
            party_dir,
            OidcConfig {
                client_id: cfg.client_id.clone(),
                redirect_uri: redirect_uri.clone(),
                audiences: Vec::new(),
            },
        ),
        store,
    )?;

    let auth_req = engine.begin_login().await?;
    let expected_state = auth_req.state.clone();
    let timeout = cfg.timeout;
    let wait_handle =
        tokio::spawn(async move { loopback.wait_for_callback(&expected_state, timeout).await });

    let oauth_res = drive_headless_oauth(
        &auth_req.authorize_url,
        &cfg.homeserver_url,
        &redirect_uri,
        email,
        password,
    )
    .await?;
    let callback = wait_handle
        .await
        .map_err(|e| DomainError::Protocol(format!("{label} loopback task panicked: {e}")))??;
    if !oauth_res.consent_page_seen {
        return Err(DomainError::Protocol(format!(
            "{label}: expected Hydra consent page, but sign-in bypassed consent"
        )));
    }

    let session = engine
        .complete_login(&callback.code, &callback.state)
        .await?;
    let device_id = session.device_id.as_str().to_string();
    if session.refresh_token.is_none() {
        return Err(fail_with_cleanup(
            &engine,
            &device_id,
            DomainError::Protocol(format!(
                "{label}: token exchange did not return a refresh_token"
            )),
        )
        .await);
    }
    let viewer = match engine.viewer().await {
        Ok(v) => v,
        Err(err) => return Err(fail_with_cleanup(&engine, &device_id, err).await),
    };
    steps.push(StepReport {
        name: format!("{label}_login_whoami_viewer"),
        status: "PASS".into(),
        detail: format!(
            "actor={} device={} consent_hops={} viewer_ok=true",
            viewer.actor_id.0,
            device_id,
            oauth_res.hops.len()
        ),
    });

    Ok(SignedInParty {
        engine,
        actor_id: session.actor_id,
        device_id,
    })
}

async fn start_sync_and_wait(engine: &MessengerEngine, timeout: Duration) -> DomainResult<u128> {
    let started = Instant::now();
    let mut events = engine.try_subscribe()?;
    engine.start_sync().await?;
    let res = tokio::time::timeout(timeout, async {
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
    .map_err(|_| DomainError::Unavailable("timed out waiting for Sliding Sync Syncing".into()))?;
    res?;
    Ok(started.elapsed().as_millis())
}

async fn poll_until<T, F>(timeout: Duration, label: &str, mut check: F) -> DomainResult<T>
where
    F: FnMut() -> DomainResult<Option<T>>,
{
    let deadline = tokio::time::Instant::now() + timeout;
    loop {
        if let Some(value) = check()? {
            return Ok(value);
        }
        if tokio::time::Instant::now() >= deadline {
            return Err(DomainError::Unavailable(format!(
                "timed out after {}s waiting for {label}",
                timeout.as_secs()
            )));
        }
        tokio::time::sleep(Duration::from_millis(75)).await;
    }
}

async fn verify_party_logout_revoked(
    label: &str,
    party: &SignedInParty,
    homeserver_url: &Url,
    client_id: &str,
    timeout: Duration,
) -> DomainResult<()> {
    // Always execute logout first without any fallible pre-logout snapshot that could skip
    // remote cleanup, and capture the exact final credential pair held by the logout provider
    // AFTER any in-flight adoption or mid-logout OAuth token rotation.
    let revoked_session = match tokio::time::timeout(
        timeout,
        logout_with_retry_returning_session(&party.engine),
    )
    .await
    {
        Ok(Ok(Some(session))) => session,
        Ok(Ok(None)) => {
            return Err(DomainError::Protocol(format!(
                "{label}: logout succeeded for device_id={} but could not establish revoked credential pair",
                party.device_id
            )));
        }
        Ok(Err(err)) => {
            return Err(DomainError::Unavailable(format!(
                "remote logout cleanup incomplete for {label} device_id={}: {err}",
                party.device_id
            )));
        }
        Err(_) => {
            return Err(DomainError::Unavailable(format!(
                "remote logout cleanup timed out after {}ms for {label} device_id={}",
                timeout.as_millis(),
                party.device_id
            )));
        }
    };
    if party.engine.restore_session().await?.is_some() {
        return Err(DomainError::Storage(format!(
            "{label}: restore_session returned Some after logout"
        )));
    }
    let http = reqwest::Client::builder()
        .timeout(timeout)
        .build()
        .map_err(|e| DomainError::Network(format!("{label} build post-logout http client: {e}")))?;
    let whoami_url = homeserver_url
        .join("/_matrix/client/v3/account/whoami")
        .map_err(|e| DomainError::InvalidConfig(format!("whoami url: {e}")))?;
    let resp = http
        .get(whoami_url)
        .bearer_auth(&revoked_session.access_token)
        .send()
        .await
        .map_err(|e| DomainError::Network(format!("{label} post-logout whoami: {e}")))?;
    if resp.status().as_u16() != 401 {
        return Err(DomainError::Protocol(format!(
            "{label}: expected HTTP 401 on post-logout whoami, got {}",
            resp.status().as_u16()
        )));
    }
    let refresh_token = revoked_session
        .refresh_token
        .as_deref()
        .filter(|t| !t.is_empty())
        .ok_or_else(|| {
            DomainError::Protocol(format!(
                "{label}: revoked session after logout had no refresh_token"
            ))
        })?;
    let oidc = OidcClient::new(http.clone());
    let metadata = oidc.discover(homeserver_url).await?;
    verify_refresh_revoked_invalid_grant(&http, &metadata.token_endpoint, client_id, refresh_token)
        .await
}

/// Runs a complete two-party live end-to-end verification across two independent `MessengerEngine`
/// instances (`alice` and `bob`) connected to a real `alkem-io/server-go` stack:
/// OIDC PKCE sign-in, fast first sync timing, temporary group creation & discovery, real-time
/// Markdown + code-block message delivery, typing indicators, replies & thread isolation, edits,
/// reaction toggle (add + un-react), `m.read` / `m.fully_read` receipts, authenticated media
/// upload/download, redaction, and guaranteed room-leave + logout cleanup for both accounts.
pub async fn run_live_two_party_e2e(cfg: LiveTwoPartyE2eConfig) -> DomainResult<LiveE2eReport> {
    if cfg
        .alice_email
        .trim()
        .eq_ignore_ascii_case(cfg.bob_email.trim())
    {
        return Err(DomainError::InvalidConfig(
            "two-party E2E requires two distinct user accounts (alice_email != bob_email)".into(),
        ));
    }

    let mut steps = Vec::new();
    let alice = sign_in_live_party(
        "alice",
        &cfg,
        &cfg.alice_email,
        &cfg.alice_password,
        cfg.data_dir.join("alice"),
        &mut steps,
    )
    .await?;

    let bob = match sign_in_live_party(
        "bob",
        &cfg,
        &cfg.bob_email,
        &cfg.bob_password,
        cfg.data_dir.join("bob"),
        &mut steps,
    )
    .await
    {
        Ok(b) => b,
        Err(err) => {
            return Err(fail_with_cleanup(&alice.engine, &alice.device_id, err).await);
        }
    };

    if alice.actor_id == bob.actor_id {
        let err = DomainError::InvalidConfig(
            "alice and bob resolved to the same actor_id; provide two distinct test accounts"
                .into(),
        );
        let err = fail_with_cleanup(&bob.engine, &bob.device_id, err).await;
        return Err(fail_with_cleanup(&alice.engine, &alice.device_id, err).await);
    }

    let mut temp_room_id: Option<RoomId> = None;
    let body_res = run_two_party_steps(&alice, &bob, &cfg, &mut temp_room_id, &mut steps).await;

    alice.engine.stop_sync().await;
    bob.engine.stop_sync().await;

    let leave_timeout = cfg.timeout;
    if let Err(primary_err) = body_res {
        let (alice_td, bob_td) = tokio::join!(
            run_party_teardown(
                "alice",
                temp_room_id,
                leave_timeout,
                |rid| alice.engine.leave_room(rid),
                || logout_with_retry(&alice.engine),
            ),
            run_party_teardown(
                "bob",
                temp_room_id,
                leave_timeout,
                |rid| bob.engine.leave_room(rid),
                || logout_with_retry(&bob.engine),
            ),
        );
        let leave_errors: Vec<String> = [bob_td.leave_error, alice_td.leave_error]
            .into_iter()
            .flatten()
            .collect();
        return Err(combine_failure_with_two_party_cleanup(
            primary_err,
            &leave_errors,
            (&alice.device_id, alice_td.logout_result),
            (&bob.device_id, bob_td.logout_result),
        ));
    }

    let (alice_td, bob_td) = tokio::join!(
        run_party_teardown(
            "alice",
            temp_room_id,
            leave_timeout,
            |rid| alice.engine.leave_room(rid),
            || verify_party_logout_revoked(
                "alice",
                &alice,
                &cfg.homeserver_url,
                &cfg.client_id,
                cfg.timeout,
            ),
        ),
        run_party_teardown(
            "bob",
            temp_room_id,
            leave_timeout,
            |rid| bob.engine.leave_room(rid),
            || verify_party_logout_revoked(
                "bob",
                &bob,
                &cfg.homeserver_url,
                &cfg.client_id,
                cfg.timeout,
            ),
        ),
    );
    let leave_errors: Vec<String> = [bob_td.leave_error, alice_td.leave_error]
        .into_iter()
        .flatten()
        .collect();
    finalize_two_party_cleanup(&leave_errors, alice_td.logout_result, bob_td.logout_result)?;

    steps.push(StepReport {
        name: "cleanup_leave_and_logout".into(),
        status: "PASS".into(),
        detail: "left temp group, logged out both devices, verified 401 whoami + 400 invalid_grant"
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

struct PartyTeardownOutcome {
    leave_error: Option<String>,
    logout_result: DomainResult<()>,
}

/// Runs a single party's `leave_room` and `logout` phases, bounding EACH phase by `phase_timeout`
/// so two parties' teardown pipelines never block each other and neither a stalled `leave_room`
/// nor a stalled `/logout` can hang the harness indefinitely.
async fn run_party_teardown<LeaveFut, LogoutFut>(
    label: &str,
    room_id: Option<RoomId>,
    phase_timeout: Duration,
    leave_fn: impl FnOnce(RoomId) -> LeaveFut,
    logout_fn: impl FnOnce() -> LogoutFut,
) -> PartyTeardownOutcome
where
    LeaveFut: std::future::Future<Output = DomainResult<()>>,
    LogoutFut: std::future::Future<Output = DomainResult<()>>,
{
    let leave_error = match room_id {
        Some(rid) => match tokio::time::timeout(phase_timeout, leave_fn(rid)).await {
            Ok(Ok(())) => None,
            Ok(Err(err)) => Some(format!("{label} leave_room({}): {err}", rid.0)),
            Err(_) => Some(format!(
                "{label} leave_room({}) timed out after {}ms",
                rid.0,
                phase_timeout.as_millis()
            )),
        },
        None => None,
    };
    let logout_result = match tokio::time::timeout(phase_timeout, logout_fn()).await {
        Ok(res) => res,
        Err(_) => Err(DomainError::Unavailable(format!(
            "{label} logout timed out after {}ms",
            phase_timeout.as_millis()
        ))),
    };
    PartyTeardownOutcome {
        leave_error,
        logout_result,
    }
}

fn combine_failure_with_two_party_cleanup(
    primary_err: DomainError,
    leave_errors: &[String],
    alice_logout: (&str, DomainResult<()>),
    bob_logout: (&str, DomainResult<()>),
) -> DomainError {
    let mut warnings: Vec<String> = leave_errors.to_vec();
    let mut logout_failed = false;
    if let Err(err) = alice_logout.1 {
        logout_failed = true;
        warnings.push(format!(
            "alice remote logout cleanup failed for device_id={}: {err}",
            alice_logout.0
        ));
    }
    if let Err(err) = bob_logout.1 {
        logout_failed = true;
        warnings.push(format!(
            "bob remote logout cleanup failed for device_id={}: {err}",
            bob_logout.0
        ));
    }
    if warnings.is_empty() {
        primary_err
    } else if logout_failed {
        DomainError::Unavailable(format!(
            "{primary_err}; WARNING: remote logout cleanup incomplete ({})",
            warnings.join("; ")
        ))
    } else {
        DomainError::Unavailable(format!(
            "{primary_err}; WARNING: room teardown failed ({})",
            warnings.join("; ")
        ))
    }
}

fn finalize_two_party_cleanup(
    leave_errors: &[String],
    alice_logout_res: DomainResult<()>,
    bob_logout_res: DomainResult<()>,
) -> DomainResult<()> {
    let mut errors: Vec<String> = leave_errors.to_vec();
    let mut logout_failed = false;
    if let Err(err) = alice_logout_res {
        logout_failed = true;
        errors.push(format!("alice logout/revocation: {err}"));
    }
    if let Err(err) = bob_logout_res {
        logout_failed = true;
        errors.push(format!("bob logout/revocation: {err}"));
    }
    if errors.is_empty() {
        Ok(())
    } else if logout_failed {
        Err(DomainError::Unavailable(format!(
            "remote logout cleanup failed: {}",
            errors.join("; ")
        )))
    } else {
        Err(DomainError::Unavailable(format!(
            "temp room leave cleanup failed: {}",
            errors.join("; ")
        )))
    }
}

async fn run_two_party_steps(
    alice: &SignedInParty,
    bob: &SignedInParty,
    cfg: &LiveTwoPartyE2eConfig,
    temp_room_id: &mut Option<RoomId>,
    steps: &mut Vec<StepReport>,
) -> DomainResult<()> {
    // 1. Fast first sync for both Alice and Bob.
    let (alice_sync_ms, bob_sync_ms) = tokio::try_join!(
        start_sync_and_wait(&alice.engine, cfg.timeout),
        start_sync_and_wait(&bob.engine, cfg.timeout),
    )?;
    let alice_rooms = alice.engine.cached_conversations(&ChatFilter::All, false)?;
    let bob_rooms = bob.engine.cached_conversations(&ChatFilter::All, false)?;
    steps.push(StepReport {
        name: "fast_first_sync".into(),
        status: "PASS".into(),
        detail: format!(
            "alice_sync_ms={alice_sync_ms} (rooms={}) bob_sync_ms={bob_sync_ms} (rooms={})",
            alice_rooms.len(),
            bob_rooms.len()
        ),
    });

    // 2. Create a uniquely named temporary group room and verify live discovery on both sides.
    let tag = &Uuid::new_v4().simple().to_string()[..8];
    let group_name = format!("Alkemio E2E {tag}");
    let room_id = alice
        .engine
        .create_group(
            Some(&group_name),
            Some("Two-party live E2E verification"),
            &[bob.actor_id],
            None,
        )
        .await?;
    *temp_room_id = Some(room_id);

    poll_until(cfg.timeout, "alice group room discovery", || {
        let rooms = alice.engine.cached_conversations(&ChatFilter::All, false)?;
        Ok(rooms.into_iter().find(|r| r.id == room_id))
    })
    .await?;
    let bob_group = poll_until(cfg.timeout, "bob group room discovery", || {
        let rooms = bob.engine.cached_conversations(&ChatFilter::All, false)?;
        Ok(rooms.into_iter().find(|r| r.id == room_id))
    })
    .await?;
    steps.push(StepReport {
        name: "create_and_discover_temp_group".into(),
        status: "PASS".into(),
        detail: format!("room_id={} bob_title={:?}", room_id.0, bob_group.title),
    });

    // 3. Real-time Markdown + code block + emoji message send & delivery + unread counter.
    let plain_text =
        format!("Hello **Bob** `{tag}` 🎉\n```rust\nfn ping_{tag}() -> u8 {{ 42 }}\n```");
    let _echo = alice
        .engine
        .enqueue_text_message(
            room_id,
            MessageBody {
                plain: plain_text.clone(),
                html: None,
                mentions: Mentions::default(),
            },
            None,
            None,
        )
        .await?;
    let alice_sent = poll_until(cfg.timeout, "alice outbox promotion", || {
        let items = alice.engine.cached_timeline(room_id, None, 30)?;
        Ok(items.into_iter().find(|m| {
            m.send_state == SendState::Sent
                && matches!(&m.content, MessageContent::Text(b) if b.plain == plain_text)
        }))
    })
    .await?;
    let alice_msg_id = alice_sent.id;

    let bob_received = poll_until(cfg.timeout, "bob receiving alice message", || {
        let items = bob.engine.cached_timeline(room_id, None, 30)?;
        Ok(items.into_iter().find(|m| m.id == alice_msg_id))
    })
    .await?;
    match &bob_received.content {
        MessageContent::Text(body) => {
            if body.plain != plain_text {
                return Err(DomainError::Protocol(format!(
                    "bob message plain mismatch: got {:?}",
                    body.plain
                )));
            }
            let html = body.html.as_deref().unwrap_or("");
            if !html.contains("<strong>Bob</strong>") || !html.contains("<pre><code") {
                return Err(DomainError::Protocol(format!(
                    "bob message missing expected rich HTML formatting: {html:?}"
                )));
            }
        }
        other => {
            return Err(DomainError::Protocol(format!(
                "expected Text message on bob, got {other:?}"
            )));
        }
    }
    let bob_room_unread = poll_until(cfg.timeout, "bob unread_count >= 1", || {
        let rooms = bob.engine.cached_conversations(&ChatFilter::All, false)?;
        Ok(rooms
            .into_iter()
            .find(|r| r.id == room_id && r.unread_count >= 1))
    })
    .await?;
    steps.push(StepReport {
        name: "realtime_markdown_message_and_unread".into(),
        status: "PASS".into(),
        detail: format!(
            "event_id={} bob_unread={}",
            alice_msg_id.0, bob_room_unread.unread_count
        ),
    });

    // 4. Typing indicator propagation (Bob -> Alice).
    bob.engine.set_typing(room_id, true).await?;
    poll_until(cfg.timeout, "alice observing bob typing", || {
        let rooms = alice.engine.cached_conversations(&ChatFilter::All, false)?;
        Ok(rooms
            .into_iter()
            .find(|r| r.id == room_id && r.typing_actors.contains(&bob.actor_id)))
    })
    .await?;
    let _ = bob.engine.set_typing(room_id, false).await;
    steps.push(StepReport {
        name: "typing_indicator_propagation".into(),
        status: "PASS".into(),
        detail: "alice observed bob in typing_actors".into(),
    });

    // 5. Reply + Thread reply propagation and main-timeline thread isolation.
    let reply_text = format!("Direct reply to {tag}");
    let thread_text = format!("Thread-only reply {tag}");
    let _ = bob
        .engine
        .enqueue_text_message(
            room_id,
            MessageBody {
                plain: reply_text.clone(),
                html: None,
                mentions: Mentions::default(),
            },
            Some(alice_msg_id),
            None,
        )
        .await?;
    let _ = bob
        .engine
        .enqueue_text_message(
            room_id,
            MessageBody {
                plain: thread_text.clone(),
                html: None,
                mentions: Mentions::default(),
            },
            None,
            Some(alice_msg_id),
        )
        .await?;
    let alice_saw_reply = poll_until(cfg.timeout, "alice receiving reply", || {
        let items = alice.engine.cached_timeline(room_id, None, 30)?;
        Ok(items.into_iter().find(|m| {
            matches!(&m.content, MessageContent::Text(b) if b.plain == reply_text)
                && m.reply_to
                    .as_ref()
                    .is_some_and(|r| r.target_message_id == alice_msg_id)
        }))
    })
    .await?;
    let thread_page =
        {
            let deadline = tokio::time::Instant::now() + cfg.timeout;
            loop {
                let page = alice
                    .engine
                    .fetch_thread_replies(room_id, alice_msg_id, None, 20)
                    .await?;
                if let Some(found) = page.items.iter().find(
                    |m| matches!(&m.content, MessageContent::Text(b) if b.plain == thread_text),
                ) {
                    break found.clone();
                }
                if tokio::time::Instant::now() >= deadline {
                    return Err(DomainError::Unavailable(
                        "timed out waiting for thread reply on alice".into(),
                    ));
                }
                tokio::time::sleep(Duration::from_millis(150)).await;
            }
        };
    let alice_main_timeline = alice.engine.cached_timeline(room_id, None, 50)?;
    if alice_main_timeline.iter().any(|m| m.id == thread_page.id) {
        return Err(DomainError::Protocol(
            "thread reply leaked into main cached_timeline".into(),
        ));
    }
    steps.push(StepReport {
        name: "reply_and_thread_isolation".into(),
        status: "PASS".into(),
        detail: format!(
            "reply_id={} thread_reply_id={} isolated_from_main=true",
            alice_saw_reply.id.0, thread_page.id.0
        ),
    });

    // 6. Edit propagation (Alice edits -> Bob sees updated text + is_edited=true).
    let edited_text = format!("Edited by Alice **{tag}**");
    let _edit_id = alice
        .engine
        .edit_message(
            room_id,
            alice_msg_id,
            MessageBody {
                plain: edited_text.clone(),
                html: None,
                mentions: Mentions::default(),
            },
        )
        .await?;
    poll_until(cfg.timeout, "bob observing edited message", || {
        let items = bob.engine.cached_timeline(room_id, None, 30)?;
        Ok(items.into_iter().find(|m| {
            m.id == alice_msg_id
                && m.is_edited
                && matches!(&m.content, MessageContent::Text(b) if b.plain == edited_text)
        }))
    })
    .await?;
    steps.push(StepReport {
        name: "edit_propagation".into(),
        status: "PASS".into(),
        detail: format!("bob observed edited text on {}", alice_msg_id.0),
    });

    // 7. Authoritative reaction toggle (add + un-react via redaction) propagated to Alice.
    let added = bob
        .engine
        .toggle_reaction(room_id, alice_msg_id, "🚀")
        .await?;
    if !added {
        return Err(DomainError::Protocol(
            "expected first toggle_reaction to add 🚀".into(),
        ));
    }
    poll_until(cfg.timeout, "alice observing 🚀 reaction added", || {
        let items = alice.engine.cached_timeline(room_id, None, 30)?;
        Ok(items.into_iter().find(|m| {
            m.id == alice_msg_id && m.reactions.iter().any(|r| r.key == "🚀" && r.count == 1)
        }))
    })
    .await?;
    let still_added = bob
        .engine
        .toggle_reaction(room_id, alice_msg_id, "🚀")
        .await?;
    if still_added {
        return Err(DomainError::Protocol(
            "expected second toggle_reaction to remove 🚀".into(),
        ));
    }
    poll_until(cfg.timeout, "alice observing 🚀 reaction removed", || {
        let items = alice.engine.cached_timeline(room_id, None, 30)?;
        Ok(items.into_iter().find(|m| {
            m.id == alice_msg_id && !m.reactions.iter().any(|r| r.key == "🚀" && r.count > 0)
        }))
    })
    .await?;
    steps.push(StepReport {
        name: "reaction_toggle_add_and_unreact".into(),
        status: "PASS".into(),
        detail: "alice observed 🚀 count 0 -> 1 -> 0".into(),
    });

    // 8. Media upload + authenticated Bearer download across parties (1x1 PNG + caption).
    let png_path = cfg.data_dir.join(format!("e2e-{tag}.png"));
    std::fs::write(&png_path, TEST_PNG_1X1)
        .map_err(|e| DomainError::Storage(format!("write temp png: {e}")))?;
    let caption_text = format!("Image caption {tag}");
    let _ = alice
        .engine
        .enqueue_media_message(EnqueueMediaRequest {
            room_id,
            local_path: png_path.to_string_lossy().into_owned(),
            filename: format!("e2e-{tag}.png"),
            mime_type: "image/png".into(),
            caption: Some(MessageBody {
                plain: caption_text.clone(),
                html: None,
                mentions: Mentions::default(),
            }),
            is_voice_note: false,
            reply_to: None,
            thread_root: None,
            clear_draft_rev: None,
            expected_membership_gen: None,
        })
        .await?;
    let bob_media_item = poll_until(cfg.timeout, "bob receiving image message", || {
        let items = bob.engine.cached_timeline(room_id, None, 50)?;
        Ok(items.into_iter().find(|m| {
            matches!(
                &m.content,
                MessageContent::Image { media, .. } if media.mxc_uri.starts_with("mxc://")
            )
        }))
    })
    .await?;
    let mxc_uri = match &bob_media_item.content {
        MessageContent::Image { media, .. } => media.mxc_uri.clone(),
        _ => unreachable!(),
    };
    let downloaded_path = bob
        .engine
        .fetch_media_path(&mxc_uri, MediaVariant::Original)
        .await?;
    let downloaded_bytes = std::fs::read(&downloaded_path)
        .map_err(|e| DomainError::Storage(format!("read downloaded media: {e}")))?;
    // `server-go`'s `file` service re-encodes uploaded images (e.g. via libvips) to strip
    // metadata/normalize color profiles, so verify the downloaded payload is a valid PNG.
    if downloaded_bytes.len() < 8 || !downloaded_bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        return Err(DomainError::Protocol(format!(
            "downloaded PNG missing valid PNG header (got {} bytes)",
            downloaded_bytes.len()
        )));
    }
    steps.push(StepReport {
        name: "media_upload_and_bearer_download".into(),
        status: "PASS".into(),
        detail: format!(
            "mxc={mxc_uri} bytes={} valid_png=true",
            downloaded_bytes.len()
        ),
    });

    // 9. Read markers (`m.fully_read`) and peer `m.read` receipt checkmarks (Bob -> Alice).
    bob.engine
        .mark_read(room_id, bob_media_item.id, false, None)
        .await?;
    let bob_room_read = poll_until(cfg.timeout, "bob unread=0 & fully_read updated", || {
        let rooms = bob.engine.cached_conversations(&ChatFilter::All, false)?;
        Ok(rooms.into_iter().find(|r| {
            r.id == room_id
                && r.unread_count == 0
                && r.fully_read_event_id == Some(bob_media_item.id)
        }))
    })
    .await?;
    let alice_saw_receipt = poll_until(
        cfg.timeout,
        "alice observing bob peer m.read receipt",
        || {
            let rooms = alice.engine.cached_conversations(&ChatFilter::All, false)?;
            Ok(rooms.into_iter().find(|r| {
                r.id == room_id
                    && r.peer_read_up_to_ts_ms
                        .is_some_and(|ts| ts >= bob_media_item.timestamp_ms)
            }))
        },
    )
    .await?;
    steps.push(StepReport {
        name: "read_markers_and_peer_receipts".into(),
        status: "PASS".into(),
        detail: format!(
            "bob_unread={} bob_fully_read={} alice_peer_read_ts={:?}",
            bob_room_read.unread_count,
            bob_media_item.id.0,
            alice_saw_receipt.peer_read_up_to_ts_ms
        ),
    });

    // 10. Message redaction propagation (Alice redacts -> Bob sees Redacted).
    let _redact_id = alice
        .engine
        .redact_message(room_id, alice_msg_id, Some("e2e cleanup"))
        .await?;
    poll_until(cfg.timeout, "bob observing redacted message", || {
        let items = bob.engine.cached_timeline(room_id, None, 50)?;
        Ok(items
            .into_iter()
            .find(|m| m.id == alice_msg_id && m.content == MessageContent::Redacted))
    })
    .await?;
    steps.push(StepReport {
        name: "redaction_propagation".into(),
        status: "PASS".into(),
        detail: format!("bob observed Redacted on {}", alice_msg_id.0),
    });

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
        use alkemio_auth::InMemorySecureStore;
        use alkemio_domain::{ActorId, DeviceId};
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

        let dir =
            std::env::temp_dir().join(format!("alkemio-cli-logout500-{}", uuid::Uuid::new_v4()));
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

    #[test]
    fn two_party_cleanup_reports_leave_and_both_logout_failures() {
        // Leave failure alone must NOT report PASS.
        let leave_err =
            finalize_two_party_cleanup(&["bob leave_room(r1): 500".into()], Ok(()), Ok(()))
                .unwrap_err()
                .to_string();
        assert!(leave_err.contains("bob leave_room(r1)"));

        // Alice logout failure must still combine Bob's logout failure rather than short-circuiting.
        let both_err = finalize_two_party_cleanup(
            &["alice leave_room(r1): 503".into()],
            Err(DomainError::Network("alice logout timeout".into())),
            Err(DomainError::Protocol("bob whoami returned 200".into())),
        )
        .unwrap_err()
        .to_string();
        assert!(both_err.contains("remote logout cleanup"));
        assert!(both_err.contains("alice leave_room(r1)"));
        assert!(both_err.contains("alice logout timeout"));
        assert!(both_err.contains("bob whoami returned 200"));

        // Primary failure combined with both cleanups reports all failures.
        let primary_combo = combine_failure_with_two_party_cleanup(
            DomainError::Protocol("step failed".into()),
            &["bob leave_room(r1): 500".into()],
            ("dev-a", Err(DomainError::Network("a500".into()))),
            ("dev-b", Err(DomainError::Network("b500".into()))),
        )
        .to_string();
        assert!(primary_combo.contains("step failed"));
        assert!(primary_combo.contains("remote logout cleanup"));
        assert!(primary_combo.contains("dev-a"));
        assert!(primary_combo.contains("dev-b"));
    }

    #[tokio::test]
    async fn verify_party_logout_revoked_bounds_stalled_post_logout_whoami() {
        use alkemio_auth::InMemorySecureStore;
        use alkemio_domain::{ActorId, DeviceId};
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        tokio::spawn(async move {
            for i in 0..2 {
                let (mut sock, _) = listener.accept().await.unwrap();
                let mut buf = [0u8; 2048];
                let _ = sock.read(&mut buf).await;
                if i == 0 {
                    // Logout succeeds immediately.
                    let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}";
                    let _ = sock.write_all(resp.as_bytes()).await;
                    let _ = sock.shutdown().await;
                } else {
                    // Post-logout whoami stalls forever; client timeout MUST fire promptly.
                    tokio::time::sleep(Duration::from_secs(10)).await;
                }
            }
        });

        let dir = std::env::temp_dir().join(format!("alkemio-cli-stall-{}", uuid::Uuid::new_v4()));
        let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();
        let graphql = base.join("/graphql").unwrap();
        let engine = MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                graphql.clone(),
                format!("127.0.0.1:{port}"),
                dir.clone(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap();
        let actor_id = ActorId(uuid::Uuid::new_v4());
        let session = AuthSession {
            homeserver_url: base.clone(),
            graphql_url: graphql,
            server_name: format!("127.0.0.1:{port}"),
            actor_id,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", actor_id.0),
            device_id: DeviceId("dev-stall".into()),
            access_token: "live-at".into(),
            refresh_token: None,
            expires_at_unix_secs: Some(i64::MAX / 2),
        };
        engine.login_with_session(session).await.unwrap();
        let party = SignedInParty {
            engine,
            actor_id,
            device_id: "dev-stall".into(),
        };

        let started = Instant::now();
        let err = verify_party_logout_revoked(
            "alice",
            &party,
            &base,
            "alkemio-messenger",
            Duration::from_millis(200),
        )
        .await
        .unwrap_err();
        assert!(
            started.elapsed() < Duration::from_secs(3),
            "post-logout check must respect timeout instead of hanging: {err}"
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn stalled_leave_room_does_not_block_either_partys_logout() {
        use std::sync::atomic::{AtomicBool, Ordering};

        let room_id = RoomId(Uuid::new_v4());
        let alice_logged_out = Arc::new(AtomicBool::new(false));
        let bob_logged_out = Arc::new(AtomicBool::new(false));
        let bob_finished_before_alice_timeout = Arc::new(AtomicBool::new(false));
        let alice_timed_out_flag = Arc::new(AtomicBool::new(false));

        let a_out = alice_logged_out.clone();
        let a_flag = alice_timed_out_flag.clone();
        let b_out = bob_logged_out.clone();
        let b_early = bob_finished_before_alice_timeout.clone();
        let a_flag_for_bob = alice_timed_out_flag.clone();

        let started = Instant::now();
        let (alice_td, bob_td) = tokio::join!(
            run_party_teardown(
                "alice",
                Some(room_id),
                Duration::from_millis(80),
                |_rid| std::future::pending::<DomainResult<()>>(),
                move || async move {
                    a_flag.store(true, Ordering::SeqCst);
                    a_out.store(true, Ordering::SeqCst);
                    Ok(())
                },
            ),
            run_party_teardown(
                "bob",
                Some(room_id),
                Duration::from_millis(80),
                |_rid| async { Ok(()) },
                move || async move {
                    if !a_flag_for_bob.load(Ordering::SeqCst) {
                        b_early.store(true, Ordering::SeqCst);
                    }
                    b_out.store(true, Ordering::SeqCst);
                    Ok(())
                },
            ),
        );

        assert!(
            started.elapsed() < Duration::from_secs(2),
            "teardown must complete promptly after leave timeout"
        );
        assert!(
            bob_finished_before_alice_timeout.load(Ordering::SeqCst),
            "bob logout must proceed immediately without waiting on alice's stalled leave_room"
        );
        assert!(alice_logged_out.load(Ordering::SeqCst));
        assert!(bob_logged_out.load(Ordering::SeqCst));
        assert!(alice_td.logout_result.is_ok());
        assert!(bob_td.logout_result.is_ok());
        assert!(bob_td.leave_error.is_none());
        assert!(
            alice_td
                .leave_error
                .as_deref()
                .is_some_and(|m| m.contains("timed out")),
            "expected alice leave timeout error, got {:?}",
            alice_td.leave_error
        );
    }

    #[tokio::test]
    async fn stalled_logout_is_bounded_and_does_not_block_other_party() {
        use std::sync::atomic::{AtomicBool, Ordering};

        let room_id = RoomId(Uuid::new_v4());
        let bob_done = Arc::new(AtomicBool::new(false));
        let b_done = bob_done.clone();

        let started = Instant::now();
        let (alice_td, bob_td) = tokio::join!(
            run_party_teardown(
                "alice",
                Some(room_id),
                Duration::from_millis(80),
                |_rid| async { Ok(()) },
                std::future::pending::<DomainResult<()>>,
            ),
            run_party_teardown(
                "bob",
                Some(room_id),
                Duration::from_millis(80),
                |_rid| async { Ok(()) },
                move || async move {
                    b_done.store(true, Ordering::SeqCst);
                    Ok(())
                },
            ),
        );

        assert!(
            started.elapsed() < Duration::from_secs(2),
            "stalled logout must time out promptly"
        );
        assert!(bob_done.load(Ordering::SeqCst));
        assert!(bob_td.logout_result.is_ok());
        assert!(
            alice_td
                .logout_result
                .as_ref()
                .err()
                .is_some_and(|e| e.to_string().contains("timed out")),
            "expected alice logout timeout error, got {:?}",
            alice_td.logout_result
        );
    }

    #[tokio::test]
    async fn verify_party_logout_revoked_probes_rotated_active_credentials_not_initial_signin_pair()
    {
        use alkemio_auth::InMemorySecureStore;
        use alkemio_domain::{ActorId, DeviceId};
        use std::sync::Mutex;
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        #[derive(Clone, Copy)]
        enum RevocationBehavior {
            /// Original pair is invalid, rotated access token STILL returns 200 on whoami.
            AccessStillUsable,
            /// Original pair is invalid, rotated access returns 401, rotated refresh STILL returns 200.
            RefreshStillUsable,
            /// Original pair is invalid, AND rotated pair is properly revoked (401 + 400 invalid_grant).
            PairRevoked,
        }

        async fn run_case(behavior: RevocationBehavior) -> (DomainResult<()>, Vec<String>) {
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let port = listener.local_addr().unwrap().port();
            let observed = Arc::new(Mutex::new(Vec::<String>::new()));
            let observed_srv = observed.clone();

            let srv = tokio::spawn(async move {
                let mut orig_rt_spent = false;
                loop {
                    let Ok((mut sock, _)) = listener.accept().await else {
                        break;
                    };
                    let mut buf = vec![0u8; 8192];
                    let n = sock.read(&mut buf).await.unwrap_or(0);
                    if n == 0 {
                        continue;
                    }
                    let req = String::from_utf8_lossy(&buf[..n]).to_string();
                    let first_line = req.lines().next().unwrap_or("");
                    let path = first_line.split_whitespace().nth(1).unwrap_or("");
                    let body = req.split("\r\n\r\n").nth(1).unwrap_or("");
                    let auth_header = req
                        .lines()
                        .find(|l| l.to_ascii_lowercase().starts_with("authorization:"))
                        .map(|l| l.split_once(':').map(|(_, v)| v.trim()).unwrap_or(""))
                        .unwrap_or("");

                    let (status, resp_body) = if path == "/_matrix/client/v1/auth_metadata" {
                        (
                            "200 OK",
                            format!(
                                r#"{{"issuer":"http://127.0.0.1:{port}","authorization_endpoint":"http://127.0.0.1:{port}/auth","token_endpoint":"http://127.0.0.1:{port}/oauth2/token"}}"#
                            ),
                        )
                    } else if path == "/oauth2/token" {
                        if body.contains("refresh_token=orig-rt") {
                            if !orig_rt_spent {
                                orig_rt_spent = true;
                                (
                                    "200 OK",
                                    r#"{"access_token":"rotated-at","token_type":"Bearer","expires_in":3600,"refresh_token":"rotated-rt"}"#.to_string(),
                                )
                            } else {
                                observed_srv
                                    .lock()
                                    .unwrap()
                                    .push("token:orig-rt".to_string());
                                (
                                    "400 Bad Request",
                                    r#"{"error":"invalid_grant"}"#.to_string(),
                                )
                            }
                        } else if body.contains("refresh_token=rotated-rt") {
                            observed_srv
                                .lock()
                                .unwrap()
                                .push("token:rotated-rt".to_string());
                            match behavior {
                                RevocationBehavior::RefreshStillUsable
                                | RevocationBehavior::AccessStillUsable => (
                                    "200 OK",
                                    r#"{"access_token":"still-alive-at","token_type":"Bearer","expires_in":3600,"refresh_token":"still-alive-rt"}"#.to_string(),
                                ),
                                RevocationBehavior::PairRevoked => {
                                    ("400 Bad Request", r#"{"error":"invalid_grant"}"#.to_string())
                                }
                            }
                        } else {
                            (
                                "400 Bad Request",
                                r#"{"error":"invalid_grant"}"#.to_string(),
                            )
                        }
                    } else if path == "/_matrix/client/v3/logout" {
                        ("200 OK", "{}".to_string())
                    } else if path == "/_matrix/client/v3/account/whoami" {
                        observed_srv
                            .lock()
                            .unwrap()
                            .push(format!("whoami:{auth_header}"));
                        if auth_header == "Bearer orig-at" {
                            // Original access token already expired before logout.
                            (
                                "401 Unauthorized",
                                r#"{"errcode":"M_UNKNOWN_TOKEN","error":"expired"}"#.to_string(),
                            )
                        } else if auth_header == "Bearer rotated-at" {
                            match behavior {
                                RevocationBehavior::AccessStillUsable => (
                                    "200 OK",
                                    r#"{"user_id":"@00000000-0000-0000-0000-000000000001:localhost","device_id":"dev-rot"}"#.to_string(),
                                ),
                                RevocationBehavior::RefreshStillUsable
                                | RevocationBehavior::PairRevoked => (
                                    "401 Unauthorized",
                                    r#"{"errcode":"M_UNKNOWN_TOKEN","error":"revoked"}"#.to_string(),
                                ),
                            }
                        } else {
                            (
                                "401 Unauthorized",
                                r#"{"errcode":"M_UNKNOWN_TOKEN"}"#.to_string(),
                            )
                        }
                    } else {
                        ("404 Not Found", "{}".to_string())
                    };

                    let resp = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{resp_body}",
                        resp_body.len()
                    );
                    let _ = sock.write_all(resp.as_bytes()).await;
                    let _ = sock.shutdown().await;
                }
            });

            let dir =
                std::env::temp_dir().join(format!("alkemio-cli-rot-rev-{}", uuid::Uuid::new_v4()));
            let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();
            let graphql = base.join("/graphql").unwrap();
            let engine = MessengerEngine::new(
                EngineConfig::new(
                    base.clone(),
                    graphql.clone(),
                    format!("127.0.0.1:{port}"),
                    dir.clone(),
                    OidcConfig::default(),
                ),
                Arc::new(InMemorySecureStore::default()),
            )
            .unwrap();
            let actor_id = ActorId(uuid::Uuid::new_v4());
            let initial_session = AuthSession {
                homeserver_url: base.clone(),
                graphql_url: graphql,
                server_name: format!("127.0.0.1:{port}"),
                actor_id,
                matrix_user_id: format!("@{}:127.0.0.1:{port}", actor_id.0),
                device_id: DeviceId("dev-rot".into()),
                access_token: "orig-at".into(),
                refresh_token: Some("orig-rt".into()),
                expires_at_unix_secs: Some(i64::MAX / 2),
            };
            engine.login_with_session(initial_session).await.unwrap();

            // Simulate mid-run credential rotation inside the live engine:
            // `orig-at` is now expired and `orig-rt` is spent, while `rotated-at` / `rotated-rt`
            // are the active credentials immediately before logout.
            let rotated = engine.force_refresh().await.unwrap();
            assert_eq!(rotated.access_token, "rotated-at");
            assert_eq!(rotated.refresh_token.as_deref(), Some("rotated-rt"));

            let party = SignedInParty {
                engine,
                actor_id,
                device_id: "dev-rot".into(),
            };
            let result = verify_party_logout_revoked(
                "alice",
                &party,
                &base,
                "alkemio-messenger",
                Duration::from_secs(5),
            )
            .await;

            srv.abort();
            let _ = std::fs::remove_dir_all(&dir);
            let log = observed.lock().unwrap().clone();
            (result, log)
        }

        // Case 1: Original pair is invalid, rotated access token is still usable -> MUST FAIL.
        let (res_at, log_at) = run_case(RevocationBehavior::AccessStillUsable).await;
        let err_at = res_at
            .expect_err("unrevoked rotated access token must fail post-logout verification")
            .to_string();
        assert!(
            err_at.contains("HTTP 401") && err_at.contains("200"),
            "unexpected error for unrevoked rotated access token: {err_at}"
        );
        assert!(
            log_at.iter().any(|e| e == "whoami:Bearer rotated-at"),
            "expected whoami probe with rotated-at, observed {log_at:?}"
        );

        // Case 2: Original pair is invalid, rotated access is 401, rotated refresh is still usable -> MUST FAIL.
        let (res_rt, log_rt) = run_case(RevocationBehavior::RefreshStillUsable).await;
        let err_rt = res_rt
            .expect_err("unrevoked rotated refresh token must fail post-logout verification")
            .to_string();
        assert!(
            err_rt.contains("invalid_grant") && err_rt.contains("200"),
            "unexpected error for unrevoked rotated refresh token: {err_rt}"
        );
        assert!(
            log_rt.iter().any(|e| e == "whoami:Bearer rotated-at")
                && log_rt.iter().any(|e| e == "token:rotated-rt"),
            "expected probes with rotated-at and rotated-rt, observed {log_rt:?}"
        );

        // Case 3: Rotated pair is actually revoked -> MUST PASS and probe rotated credentials.
        let (res_ok, log_ok) = run_case(RevocationBehavior::PairRevoked).await;
        res_ok.expect("properly revoked rotated pair must pass");
        assert!(
            log_ok.iter().any(|e| e == "whoami:Bearer rotated-at")
                && log_ok.iter().any(|e| e == "token:rotated-rt"),
            "expected probes with rotated-at and rotated-rt, observed {log_ok:?}"
        );
        assert!(
            !log_ok.iter().any(|e| e.contains("orig-")),
            "must never probe stale sign-in credentials: {log_ok:?}"
        );
    }

    #[tokio::test]
    async fn verify_party_logout_revoked_probes_credentials_rotated_during_logout() {
        use alkemio_auth::InMemorySecureStore;
        use alkemio_domain::{ActorId, DeviceId};
        use std::sync::Mutex;
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        #[derive(Clone, Copy)]
        enum MidLogoutRevocation {
            AccessStillUsable,
            RefreshStillUsable,
            PairRevokedAfter500Retry,
        }

        async fn run_case(behavior: MidLogoutRevocation) -> (DomainResult<()>, Vec<String>) {
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let port = listener.local_addr().unwrap().port();
            let observed = Arc::new(Mutex::new(Vec::<String>::new()));
            let observed_srv = observed.clone();

            let srv = tokio::spawn(async move {
                let mut orig_rt_spent = false;
                let mut logout_500_sent = false;
                loop {
                    let Ok((mut sock, _)) = listener.accept().await else {
                        break;
                    };
                    let mut buf = vec![0u8; 8192];
                    let n = sock.read(&mut buf).await.unwrap_or(0);
                    if n == 0 {
                        continue;
                    }
                    let req = String::from_utf8_lossy(&buf[..n]).to_string();
                    let first_line = req.lines().next().unwrap_or("");
                    let path = first_line.split_whitespace().nth(1).unwrap_or("");
                    let body = req.split("\r\n\r\n").nth(1).unwrap_or("");
                    let auth_header = req
                        .lines()
                        .find(|l| l.to_ascii_lowercase().starts_with("authorization:"))
                        .map(|l| l.split_once(':').map(|(_, v)| v.trim()).unwrap_or(""))
                        .unwrap_or("");

                    let (status, resp_body) = if path == "/_matrix/client/v1/auth_metadata" {
                        (
                            "200 OK",
                            format!(
                                r#"{{"issuer":"http://127.0.0.1:{port}","authorization_endpoint":"http://127.0.0.1:{port}/auth","token_endpoint":"http://127.0.0.1:{port}/oauth2/token"}}"#
                            ),
                        )
                    } else if path == "/oauth2/token" {
                        if body.contains("refresh_token=orig-rt") {
                            if !orig_rt_spent {
                                orig_rt_spent = true;
                                (
                                    "200 OK",
                                    r#"{"access_token":"mid-logout-at","token_type":"Bearer","expires_in":3600,"refresh_token":"mid-logout-rt"}"#.to_string(),
                                )
                            } else {
                                observed_srv
                                    .lock()
                                    .unwrap()
                                    .push("token:orig-rt".to_string());
                                (
                                    "400 Bad Request",
                                    r#"{"error":"invalid_grant"}"#.to_string(),
                                )
                            }
                        } else if body.contains("refresh_token=mid-logout-rt") {
                            observed_srv
                                .lock()
                                .unwrap()
                                .push("token:mid-logout-rt".to_string());
                            match behavior {
                                MidLogoutRevocation::AccessStillUsable
                                | MidLogoutRevocation::RefreshStillUsable => (
                                    "200 OK",
                                    r#"{"access_token":"leaked-at","token_type":"Bearer","expires_in":3600,"refresh_token":"leaked-rt"}"#.to_string(),
                                ),
                                MidLogoutRevocation::PairRevokedAfter500Retry => {
                                    ("400 Bad Request", r#"{"error":"invalid_grant"}"#.to_string())
                                }
                            }
                        } else {
                            (
                                "400 Bad Request",
                                r#"{"error":"invalid_grant"}"#.to_string(),
                            )
                        }
                    } else if path == "/_matrix/client/v3/logout" {
                        observed_srv
                            .lock()
                            .unwrap()
                            .push(format!("logout:{auth_header}"));
                        if auth_header == "Bearer orig-at" {
                            // Force LogoutTokenProvider to rotate credentials DURING logout!
                            (
                                "401 Unauthorized",
                                r#"{"errcode":"M_UNKNOWN_TOKEN","error":"expired"}"#.to_string(),
                            )
                        } else if matches!(behavior, MidLogoutRevocation::PairRevokedAfter500Retry)
                            && !logout_500_sent
                        {
                            // Also exercise transient HTTP 500 retry after mid-logout rotation.
                            logout_500_sent = true;
                            (
                                "500 Internal Server Error",
                                r#"{"error":"transient glitch"}"#.to_string(),
                            )
                        } else {
                            ("200 OK", "{}".to_string())
                        }
                    } else if path == "/_matrix/client/v3/account/whoami" {
                        observed_srv
                            .lock()
                            .unwrap()
                            .push(format!("whoami:{auth_header}"));
                        if auth_header == "Bearer orig-at" {
                            (
                                "401 Unauthorized",
                                r#"{"errcode":"M_UNKNOWN_TOKEN","error":"expired"}"#.to_string(),
                            )
                        } else if auth_header == "Bearer mid-logout-at" {
                            match behavior {
                                MidLogoutRevocation::AccessStillUsable => (
                                    "200 OK",
                                    r#"{"user_id":"@00000000-0000-0000-0000-000000000001:localhost","device_id":"dev-mid"}"#.to_string(),
                                ),
                                MidLogoutRevocation::RefreshStillUsable
                                | MidLogoutRevocation::PairRevokedAfter500Retry => (
                                    "401 Unauthorized",
                                    r#"{"errcode":"M_UNKNOWN_TOKEN","error":"revoked"}"#.to_string(),
                                ),
                            }
                        } else {
                            (
                                "401 Unauthorized",
                                r#"{"errcode":"M_UNKNOWN_TOKEN"}"#.to_string(),
                            )
                        }
                    } else {
                        ("404 Not Found", "{}".to_string())
                    };

                    let resp = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{resp_body}",
                        resp_body.len()
                    );
                    let _ = sock.write_all(resp.as_bytes()).await;
                    let _ = sock.shutdown().await;
                }
            });

            let dir = std::env::temp_dir().join(format!(
                "alkemio-cli-mid-logout-rot-{}",
                uuid::Uuid::new_v4()
            ));
            let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();
            let graphql = base.join("/graphql").unwrap();
            let engine = MessengerEngine::new(
                EngineConfig::new(
                    base.clone(),
                    graphql.clone(),
                    format!("127.0.0.1:{port}"),
                    dir.clone(),
                    OidcConfig::default(),
                ),
                Arc::new(InMemorySecureStore::default()),
            )
            .unwrap();
            let actor_id = ActorId(uuid::Uuid::new_v4());
            engine
                .login_with_session(AuthSession {
                    homeserver_url: base.clone(),
                    graphql_url: graphql,
                    server_name: format!("127.0.0.1:{port}"),
                    actor_id,
                    matrix_user_id: format!("@{}:127.0.0.1:{port}", actor_id.0),
                    device_id: DeviceId("dev-mid".into()),
                    access_token: "orig-at".into(),
                    refresh_token: Some("orig-rt".into()),
                    expires_at_unix_secs: Some(i64::MAX / 2),
                })
                .await
                .unwrap();

            let party = SignedInParty {
                engine,
                actor_id,
                device_id: "dev-mid".into(),
            };
            // Do NOT refresh before logout; `/_matrix/client/v3/logout` returns 401 for `orig-at`,
            // forcing `LogoutTokenProvider` to rotate to `(mid-logout-at, mid-logout-rt)` DURING logout.
            let result = verify_party_logout_revoked(
                "alice",
                &party,
                &base,
                "alkemio-messenger",
                Duration::from_secs(5),
            )
            .await;

            srv.abort();
            let _ = std::fs::remove_dir_all(&dir);
            let log = observed.lock().unwrap().clone();
            (result, log)
        }

        // Case 1: Mid-logout rotation happened, original pair is invalid, replacement access token still works -> FAIL.
        let (res_at, log_at) = run_case(MidLogoutRevocation::AccessStillUsable).await;
        let err_at = res_at
            .expect_err("unrevoked mid-logout rotated access token must fail verification")
            .to_string();
        assert!(
            err_at.contains("HTTP 401") && err_at.contains("200"),
            "{err_at}"
        );
        assert!(
            log_at.iter().any(|e| e == "whoami:Bearer mid-logout-at"),
            "expected whoami probe with mid-logout-at, observed {log_at:?}"
        );

        // Case 2: Mid-logout rotation happened, replacement access is 401, replacement refresh still works -> FAIL.
        let (res_rt, log_rt) = run_case(MidLogoutRevocation::RefreshStillUsable).await;
        let err_rt = res_rt
            .expect_err("unrevoked mid-logout rotated refresh token must fail verification")
            .to_string();
        assert!(
            err_rt.contains("invalid_grant") && err_rt.contains("200"),
            "{err_rt}"
        );
        assert!(
            log_rt.iter().any(|e| e == "whoami:Bearer mid-logout-at")
                && log_rt.iter().any(|e| e == "token:mid-logout-rt"),
            "expected probes with mid-logout-at and mid-logout-rt, observed {log_rt:?}"
        );

        // Case 3: Mid-logout rotation + transient HTTP 500 retry on `/logout`, replacement pair revoked -> PASS.
        let (res_ok, log_ok) = run_case(MidLogoutRevocation::PairRevokedAfter500Retry).await;
        res_ok.expect("properly revoked mid-logout rotated pair after retry must pass");
        assert!(
            log_ok.iter().any(|e| e == "whoami:Bearer mid-logout-at")
                && log_ok.iter().any(|e| e == "token:mid-logout-rt"),
            "expected probes with mid-logout-at and mid-logout-rt, observed {log_ok:?}"
        );
        assert!(
            !log_ok
                .iter()
                .any(|e| e.starts_with("whoami:Bearer orig-") || e.starts_with("token:orig-")),
            "must never probe stale pre-rotation credentials: {log_ok:?}"
        );
    }
}
