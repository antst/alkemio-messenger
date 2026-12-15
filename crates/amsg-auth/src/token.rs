use std::collections::HashMap;
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use amsg_domain::{AuthSession, DomainError, DomainResult};
use async_trait::async_trait;
use tokio::sync::{Mutex, RwLock, watch};
use url::Url;

use crate::{AuthMetadata, OidcClient, OidcConfig, SecureStore, TokenResponse};

const SESSION_STORE_KEY: &str = "amsg.auth.session.v1";
const REFRESH_LEEWAY_SECS: i64 = 60;

/// Shared bearer token provider consumed by both `amsg-matrix` and `amsg-graphql`.
#[async_trait]
pub trait TokenProvider: Send + Sync {
    async fn access_token(&self) -> DomainResult<String>;
    /// Forces token renewal when `rejected_token` was rejected with HTTP 401, coalescing
    /// concurrent callers that observed the same rejected token into a single refresh.
    async fn refresh_rejected(&self, rejected_token: &str) -> DomainResult<String>;
}

/// Session-bound `TokenProvider` pinned to a single authenticated generation of
/// `TokenManager`. Once that session logs out or another account signs in, every
/// subsequent read or 401 retry fails with `DomainError::Unauthenticated` instead
/// of leaking the new account's bearer token to an in-flight request.
pub struct ScopedTokenProvider {
    manager: Arc<TokenManager>,
    generation: u64,
}

#[async_trait]
impl TokenProvider for ScopedTokenProvider {
    async fn access_token(&self) -> DomainResult<String> {
        self.manager.access_token_for(self.generation).await
    }

    async fn refresh_rejected(&self, rejected_token: &str) -> DomainResult<String> {
        self.manager
            .refresh_rejected_for(self.generation, rejected_token)
            .await
    }
}

/// Non-refreshing bearer provider used for best-effort sign-out cleanup (`logout`,
/// `unsubscribePush`, `leave_call`) so sign-out NEVER blocks on a stalled OAuth token endpoint.
pub struct StaticTokenProvider {
    token: String,
}

impl StaticTokenProvider {
    pub fn new(token: impl Into<String>) -> Self {
        Self {
            token: token.into(),
        }
    }
}

#[async_trait]
impl TokenProvider for StaticTokenProvider {
    async fn access_token(&self) -> DomainResult<String> {
        Ok(self.token.clone())
    }

    async fn refresh_rejected(&self, _rejected_token: &str) -> DomainResult<String> {
        Err(DomainError::Unauthenticated(
            "static token provider does not refresh".into(),
        ))
    }
}

type RefreshResultRx = watch::Receiver<Option<DomainResult<String>>>;

/// Session + generation + active single-flight refresh published atomically under one lock
/// so readers can never observe a new account's bearer paired with an older account's
/// generation, and concurrent/restarted callers coalesce onto the same detached rotation.
#[derive(Default)]
struct TokenState {
    generation: u64,
    session: Option<AuthSession>,
    inflight_refresh: Option<RefreshResultRx>,
}

struct TokenManagerInner {
    state: RwLock<TokenState>,
    /// Short-lived lock serializing ONLY `SecureStore` persistence with `state` publication.
    /// NEVER held across network I/O (`oidc.discover` / `oidc.refresh`) so a stalled token
    /// endpoint can never block `set_session`, `clear_session`, account switching, or logout.
    store_lock: Mutex<()>,
    oidc: OidcClient,
    /// OIDC discovery cache strictly keyed by `homeserver_url` and populated only when
    /// the discovering generation is still active, preventing cross-provider token leakage.
    metadata_by_homeserver: RwLock<HashMap<Url, AuthMetadata>>,
    config: OidcConfig,
    store: Arc<dyn SecureStore>,
}

/// Single-flight token manager that executes Hydra refresh-token rotations in detached
/// background tasks:
/// - Cancelling a caller (e.g. `stop_sync`) NEVER drops an accepted rotating refresh token
///   before it is persisted to `SecureStore`.
/// - Stalled refreshes from an old session NEVER block `set_session` / `clear_session` /
///   account switches, and late responses from superseded generations are discarded cleanly.
pub struct TokenManager {
    inner: Arc<TokenManagerInner>,
}

impl TokenManager {
    pub fn new(oidc: OidcClient, config: OidcConfig, store: Arc<dyn SecureStore>) -> Self {
        Self {
            inner: Arc::new(TokenManagerInner {
                state: RwLock::new(TokenState::default()),
                store_lock: Mutex::new(()),
                oidc,
                metadata_by_homeserver: RwLock::new(HashMap::new()),
                config,
                store,
            }),
        }
    }

    pub async fn set_metadata(&self, homeserver_url: Url, metadata: AuthMetadata) {
        self.inner
            .metadata_by_homeserver
            .write()
            .await
            .insert(homeserver_url, metadata);
    }

    pub async fn cached_metadata(&self, homeserver_url: &Url) -> Option<AuthMetadata> {
        self.inner
            .metadata_by_homeserver
            .read()
            .await
            .get(homeserver_url)
            .cloned()
    }

    /// Persists a new session to `SecureStore` first, then atomically updates both
    /// `session` and `generation` under a single write lock. Never blocks on an in-flight
    /// network refresh from a prior session, and a `SecureStore` failure leaves the prior
    /// session and generation completely intact.
    pub async fn set_session(&self, session: AuthSession) -> DomainResult<u64> {
        let _store_guard = self.inner.store_lock.lock().await;
        let serialized = serde_json::to_string(&session)
            .map_err(|e| DomainError::Storage(format!("serialize session: {e}")))?;
        self.inner.store.set(SESSION_STORE_KEY, &serialized)?;

        let mut st = self.inner.state.write().await;
        st.generation += 1;
        st.session = Some(session);
        st.inflight_refresh = None;
        Ok(st.generation)
    }

    /// Creates a `TokenProvider` strictly bound to `generation`.
    pub fn scoped_provider(self: &Arc<Self>, generation: u64) -> Arc<dyn TokenProvider> {
        Arc::new(ScopedTokenProvider {
            manager: self.clone(),
            generation,
        })
    }

    /// Reads the stored session from `SecureStore` without activating it yet.
    pub fn read_stored_session(&self) -> DomainResult<Option<AuthSession>> {
        let Some(raw) = self.inner.store.get(SESSION_STORE_KEY)? else {
            return Ok(None);
        };
        let session: AuthSession = serde_json::from_str(&raw)
            .map_err(|e| DomainError::Storage(format!("deserialize session: {e}")))?;
        Ok(Some(session))
    }

    pub async fn restore_session(&self) -> DomainResult<Option<(AuthSession, u64)>> {
        let _store_guard = self.inner.store_lock.lock().await;
        let Some(session) = self.read_stored_session()? else {
            return Ok(None);
        };
        let mut st = self.inner.state.write().await;
        st.generation += 1;
        st.session = Some(session.clone());
        st.inflight_refresh = None;
        Ok(Some((session, st.generation)))
    }

    /// Restores the latest persisted session under `store_lock`, verifying that its account
    /// identity (`actor_id`, `matrix_user_id`, `device_id`, `server_name`, `homeserver_url`)
    /// still matches `expected`. This allows picking up a fresher rotated token for the same
    /// account while rejecting any concurrent cross-account change in a shared `SecureStore`.
    pub async fn restore_matching_session(
        &self,
        expected: &AuthSession,
    ) -> DomainResult<(AuthSession, u64)> {
        let _store_guard = self.inner.store_lock.lock().await;
        let Some(latest) = self.read_stored_session()? else {
            return Err(DomainError::Unauthenticated(
                "stored session cleared".into(),
            ));
        };
        if latest.actor_id != expected.actor_id
            || latest.matrix_user_id != expected.matrix_user_id
            || latest.device_id != expected.device_id
            || latest.server_name != expected.server_name
            || latest.homeserver_url != expected.homeserver_url
        {
            return Err(DomainError::Unauthenticated(
                "stored session identity changed during restore".into(),
            ));
        }
        let mut st = self.inner.state.write().await;
        st.generation += 1;
        st.session = Some(latest.clone());
        st.inflight_refresh = None;
        Ok((latest, st.generation))
    }

    pub async fn current_session(&self) -> Option<AuthSession> {
        self.inner.state.read().await.session.clone()
    }

    /// Atomically deletes credentials from `SecureStore`, clears session state, and advances
    /// generation so old scoped providers fail immediately and late old-generation refreshes
    /// cannot overwrite storage.
    pub async fn clear_session(&self) -> DomainResult<()> {
        let _store_guard = self.inner.store_lock.lock().await;
        self.inner.store.delete(SESSION_STORE_KEY)?;
        let mut st = self.inner.state.write().await;
        st.generation += 1;
        st.session = None;
        st.inflight_refresh = None;
        drop(st);
        self.inner.metadata_by_homeserver.write().await.clear();
        Ok(())
    }

    pub async fn access_token_for(&self, expected_gen: u64) -> DomainResult<String> {
        let (snapshot, inflight) = {
            let st = self.inner.state.read().await;
            if st.generation != expected_gen {
                return Err(DomainError::Unauthenticated(
                    "session has ended or switched".into(),
                ));
            }
            let sess = st
                .session
                .clone()
                .ok_or_else(|| DomainError::Unauthenticated("no active session".into()))?;
            (sess, st.inflight_refresh.clone())
        };

        if let Some(rx) = inflight {
            return wait_refresh_result(rx).await;
        }
        if !Self::is_expiring(snapshot.expires_at_unix_secs) {
            return Ok(snapshot.access_token);
        }

        self.refresh_inner(expected_gen, None).await
    }

    pub async fn refresh_rejected_for(
        &self,
        expected_gen: u64,
        rejected_token: &str,
    ) -> DomainResult<String> {
        self.refresh_inner(expected_gen, Some(rejected_token)).await
    }

    async fn refresh_inner(
        &self,
        expected_gen: u64,
        rejected_token: Option<&str>,
    ) -> DomainResult<String> {
        let rx = {
            let mut st = self.inner.state.write().await;
            if st.generation != expected_gen {
                return Err(DomainError::Unauthenticated(
                    "session has ended or switched".into(),
                ));
            }
            let session = st
                .session
                .clone()
                .ok_or_else(|| DomainError::Unauthenticated("no active session".into()))?;

            match rejected_token {
                Some(bad) if session.access_token != bad => {
                    return Ok(session.access_token);
                }
                None if !Self::is_expiring(session.expires_at_unix_secs) => {
                    return Ok(session.access_token);
                }
                _ => {}
            }

            if let Some(existing_rx) = st.inflight_refresh.clone() {
                existing_rx
            } else {
                let refresh_token = session.refresh_token.clone().ok_or_else(|| {
                    DomainError::Unauthenticated("session has no refresh token".into())
                })?;
                let homeserver_url = session.homeserver_url.clone();
                let (tx, rx) = watch::channel(None);
                st.inflight_refresh = Some(rx.clone());

                let inner = self.inner.clone();
                tokio::spawn(async move {
                    let outcome =
                        run_detached_refresh(inner, expected_gen, homeserver_url, refresh_token)
                            .await;
                    let _ = tx.send(Some(outcome));
                });
                rx
            }
        };

        wait_refresh_result(rx).await
    }

    fn is_expiring(expires_at_unix_secs: Option<i64>) -> bool {
        let Some(exp) = expires_at_unix_secs else {
            return false;
        };
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        now + REFRESH_LEEWAY_SECS >= exp
    }
}

async fn fetch_rotated_tokens(
    inner: &TokenManagerInner,
    homeserver_url: &Url,
    refresh_token: &str,
) -> DomainResult<(TokenResponse, Option<AuthMetadata>)> {
    let cached_metadata = {
        inner
            .metadata_by_homeserver
            .read()
            .await
            .get(homeserver_url)
            .cloned()
    };
    let (metadata, newly_discovered) = match cached_metadata {
        Some(m) => (m, None),
        None => {
            // Do NOT cache discovered metadata yet — cache only after verifying
            // `st.generation == expected_gen` so a superseded session's discovery
            // can never pollute a newer session's metadata cache.
            let discovered = inner.oidc.discover(homeserver_url).await?;
            (discovered.clone(), Some(discovered))
        }
    };

    let rotated = inner
        .oidc
        .refresh(&metadata, &inner.config, refresh_token)
        .await?;
    Ok((rotated, newly_discovered))
}

/// Runs the Hydra refresh-token exchange in a detached task so cancelling any waiting caller
/// never discards a rotated refresh token before persistence, while verifying `expected_gen`
/// under `store_lock` so a superseded session never overwrites a newer account's credentials
/// or discovery metadata.
async fn run_detached_refresh(
    inner: Arc<TokenManagerInner>,
    expected_gen: u64,
    homeserver_url: Url,
    refresh_token: String,
) -> DomainResult<String> {
    let fetch_res = fetch_rotated_tokens(&inner, &homeserver_url, &refresh_token).await;

    let _store_guard = inner.store_lock.lock().await;
    let mut st = inner.state.write().await;
    if st.generation != expected_gen {
        return Err(DomainError::Unauthenticated(
            "session changed during refresh".into(),
        ));
    }
    st.inflight_refresh = None;

    let (rotated, newly_discovered) = match fetch_res {
        Ok(r) => r,
        Err(err) => return Err(err),
    };

    if let Some(meta) = newly_discovered {
        inner
            .metadata_by_homeserver
            .write()
            .await
            .insert(homeserver_url, meta);
    }

    let Some(mut session) = st.session.clone() else {
        return Err(DomainError::Unauthenticated("no active session".into()));
    };

    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);

    session.access_token = rotated.access_token.clone();
    if let Some(next_refresh) = rotated.refresh_token {
        session.refresh_token = Some(next_refresh);
    }
    session.expires_at_unix_secs = rotated.expires_in.map(|secs| now + secs as i64);

    let serialized = serde_json::to_string(&session)
        .map_err(|e| DomainError::Storage(format!("serialize session: {e}")))?;
    inner.store.set(SESSION_STORE_KEY, &serialized)?;
    st.session = Some(session);

    Ok(rotated.access_token)
}

async fn wait_refresh_result(mut rx: RefreshResultRx) -> DomainResult<String> {
    loop {
        if let Some(res) = rx.borrow_and_update().clone() {
            return res;
        }
        if rx.changed().await.is_err() {
            return Err(DomainError::Unavailable(
                "token refresh task terminated".into(),
            ));
        }
    }
}
