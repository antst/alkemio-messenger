use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use amsg_domain::{AuthSession, DomainError, DomainResult};
use async_trait::async_trait;
use tokio::sync::{Mutex, RwLock, watch};
use url::Url;

use crate::{
    AuthMetadata, InMemorySecureStore, OidcClient, OidcConfig, SecureStore, TokenResponse,
};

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
/// subsequent read or 401 retry fails immediately with `DomainError::Unauthenticated`
/// instead of leaking the new account's bearer token or hanging on a superseded refresh.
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

/// Non-refreshing bearer provider for static token testing or direct bearer calls.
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

#[derive(Clone)]
enum RawRefreshOutcome {
    /// Refresh succeeded with rotated tokens + the exact `AuthMetadata` used for that provider.
    Rotated(TokenResponse, AuthMetadata),
    /// Refresh stopped BEFORE dispatching the refresh token (e.g., discovery failed or session
    /// changed before dispatch); the unspent `refresh_token` and any discovered `metadata` may
    /// be safely restored onto `LogoutTokenProvider`'s isolated ephemeral session.
    NotDispatched {
        refresh_token: String,
        metadata: Option<AuthMetadata>,
    },
    /// Refresh failed AFTER (or potentially after) dispatching the refresh token; the spent
    /// single-use refresh token MUST NOT be replayed.
    Failed(DomainError),
}

type CallerRefreshTx = watch::Sender<Option<DomainResult<String>>>;
type CallerRefreshRx = watch::Receiver<Option<DomainResult<String>>>;
type RawRefreshRx = watch::Receiver<Option<RawRefreshOutcome>>;

#[derive(Clone)]
struct InflightRefresh {
    /// Notified with `Err(Unauthenticated)` immediately on `set_session` / `clear_session` /
    /// `take_session_for_logout` so foreground callers (e.g. `join_call`, `leave_call`) wake
    /// up right away instead of hanging on a superseded refresh.
    caller_tx: CallerRefreshTx,
    caller_rx: CallerRefreshRx,
    /// Always receives the raw provider response from the detached refresh task so
    /// `LogoutTokenProvider` can coalesce onto an already-in-flight rotation without ever
    /// re-submitting a single-use Hydra refresh token.
    raw_rx: RawRefreshRx,
}

/// Isolated `TokenProvider` handed back by `TokenManager::take_session_for_logout` after
/// local credentials are already wiped. Coalesces onto any already-in-flight refresh rotation
/// (never double-spending a single-use refresh token) and refreshes expired idle bearers so
/// remote `unsubscribePush` and Matrix `/logout` revoke cleanly.
pub struct LogoutTokenProvider {
    inflight: Mutex<Option<RawRefreshRx>>,
    ephemeral: Arc<TokenManager>,
    ephemeral_gen: u64,
}

impl LogoutTokenProvider {
    /// Returns the latest access token held by this logout provider without triggering a
    /// proactive refresh (used for post-Matrix-`/logout` GraphQL `unsubscribePush`, where
    /// the Matrix refresh grant is already revoked while the bearer remains valid on `/graphql`).
    pub async fn current_access_token(&self) -> Option<String> {
        self.ephemeral
            .current_session()
            .await
            .map(|s| s.access_token)
    }

    /// Returns the existing access token if it has NOT actually expired (`expires_at > now`,
    /// ignoring the 60s proactive refresh leeway). Used by GraphQL `unsubscribePush` so a
    /// still-usable bearer is attempted immediately without blocking on a potentially stalled
    /// or revoked OAuth token endpoint.
    pub async fn usable_existing_access_token(&self) -> Option<String> {
        let sess = self.ephemeral.current_session().await?;
        match sess.expires_at_unix_secs {
            Some(exp) if exp <= now_secs() => None,
            _ => Some(sess.access_token),
        }
    }

    async fn adopt_inflight_if_present(&self) -> DomainResult<Option<String>> {
        let mut guard = self.inflight.lock().await;
        // Clone `watch::Receiver` instead of `.take()` before awaiting so cancelling the
        // caller (e.g., an aborted `logout()`) mid-handoff NEVER drops the rotated credential;
        // `*guard` is cleared only after `self.ephemeral` has adopted the rotated session.
        let Some(rx) = guard.clone() else {
            return Ok(None);
        };
        match wait_raw_refresh(rx).await {
            RawRefreshOutcome::Rotated(rotated, metadata) => {
                let now = now_secs();
                if let Some(mut sess) = self.ephemeral.current_session().await {
                    sess.access_token = rotated.access_token.clone();
                    if let Some(next_rt) = rotated.refresh_token {
                        sess.refresh_token = Some(next_rt);
                    }
                    sess.expires_at_unix_secs = rotated.expires_in.map(|s| now + s as i64);
                    // Update ephemeral session + bound metadata IN PLACE without changing `ephemeral_gen`.
                    let _store_guard = self.ephemeral.inner.store_lock.lock().await;
                    let mut st = self.ephemeral.inner.state.write().await;
                    st.session = Some(sess);
                    st.metadata = Some(metadata);
                }
                *guard = None;
                Ok(Some(rotated.access_token))
            }
            RawRefreshOutcome::NotDispatched {
                refresh_token,
                metadata,
            } => {
                if let Some(mut sess) = self.ephemeral.current_session().await {
                    sess.refresh_token = Some(refresh_token);
                    let _store_guard = self.ephemeral.inner.store_lock.lock().await;
                    let mut st = self.ephemeral.inner.state.write().await;
                    st.session = Some(sess);
                    if let Some(meta) = metadata {
                        st.metadata = Some(meta);
                    }
                }
                *guard = None;
                Ok(None)
            }
            RawRefreshOutcome::Failed(err) => {
                *guard = None;
                Err(err)
            }
        }
    }
}

#[async_trait]
impl TokenProvider for LogoutTokenProvider {
    async fn access_token(&self) -> DomainResult<String> {
        // If the captured access token is not locally expiring, try it directly first so
        // logout succeeds immediately when the server still accepts it; if it IS expiring
        // (or gets rejected with 401 via `refresh_rejected`), coalesce onto any in-flight
        // rotation before ever attempting a fresh refresh.
        if let Some(sess) = self.ephemeral.current_session().await
            && !TokenManager::is_expiring(sess.expires_at_unix_secs)
        {
            return Ok(sess.access_token);
        }
        if let Some(rotated_access) = self.adopt_inflight_if_present().await? {
            return Ok(rotated_access);
        }
        self.ephemeral.access_token_for(self.ephemeral_gen).await
    }

    async fn refresh_rejected(&self, rejected_token: &str) -> DomainResult<String> {
        if let Some(rotated_access) = self.adopt_inflight_if_present().await?
            && rotated_access != rejected_token
        {
            return Ok(rotated_access);
        }
        self.ephemeral
            .refresh_rejected_for(self.ephemeral_gen, rejected_token)
            .await
    }
}

/// Session + generation + bound OIDC discovery metadata + active single-flight refresh
/// published atomically under one lock so readers can never observe a new account's bearer
/// or token endpoint paired with an older account's generation, and concurrent/restarted
/// callers coalesce onto the same detached rotation.
#[derive(Default)]
struct TokenState {
    generation: u64,
    session: Option<AuthSession>,
    metadata: Option<AuthMetadata>,
    inflight_refresh: Option<InflightRefresh>,
    /// Records any `SecureStore` persistence failure after a rotated token was accepted by Hydra
    /// so `drain_inflight_refresh()` surfaces the error even if the refresh task finished before
    /// shutdown began.
    last_persist_error: Option<DomainError>,
}

struct TokenManagerInner {
    state: RwLock<TokenState>,
    /// Short-lived lock serializing ONLY `SecureStore` persistence with `state` publication.
    /// NEVER held across network I/O (`oidc.discover` / `oidc.refresh`) so a stalled token
    /// endpoint can never block `set_session`, `clear_session`, account switching, or logout.
    store_lock: Mutex<()>,
    oidc: OidcClient,
    config: OidcConfig,
    store: Arc<dyn SecureStore>,
}

/// Single-flight token manager that executes Hydra refresh-token rotations in detached
/// background tasks:
/// - Cancelling a caller (e.g. `stop_sync`) NEVER drops an accepted rotating refresh token
///   before it is persisted to `SecureStore`.
/// - Stalled refreshes from an old session NEVER block `set_session` / `clear_session` /
///   `take_session_for_logout` / account switches, and immediately wake superseded waiters
///   with `Unauthenticated`.
/// - Discovery metadata is strictly bound to each session generation so a queued refresh
///   never sends a previous session's refresh token to a replacement session's token endpoint.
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
                config,
                store,
            }),
        }
    }

    /// Persists a new session to `SecureStore` first, then atomically updates both
    /// `session` and `generation` under a single write lock, immediately waking any waiters
    /// of a superseded refresh with `Unauthenticated`. Never blocks on an in-flight network
    /// refresh from a prior session, and a `SecureStore` failure leaves the prior session intact.
    pub async fn set_session(&self, session: AuthSession) -> DomainResult<u64> {
        self.set_session_with_metadata(session, None).await
    }

    pub async fn set_session_with_metadata(
        &self,
        session: AuthSession,
        metadata: Option<AuthMetadata>,
    ) -> DomainResult<u64> {
        let _store_guard = self.inner.store_lock.lock().await;
        let serialized = serde_json::to_string(&session)
            .map_err(|e| DomainError::Storage(format!("serialize session: {e}")))?;
        self.inner.store.set(SESSION_STORE_KEY, &serialized)?;

        let mut st = self.inner.state.write().await;
        st.generation += 1;
        st.session = Some(session);
        st.metadata = metadata;
        st.last_persist_error = None;
        if let Some(old) = st.inflight_refresh.take() {
            let _ = old.caller_tx.send(Some(Err(DomainError::Unauthenticated(
                "session switched".into(),
            ))));
        }
        Ok(st.generation)
    }

    /// Like `set_session`, and also returns an isolated `LogoutTokenProvider` for the
    /// displaced previous session (coalescing onto any in-flight rotation and able to
    /// refresh an expired outgoing bearer) so direct cross-account switching can cleanly
    /// unsubscribe the previous account's push endpoint without touching `SecureStore`.
    pub async fn replace_session(
        &self,
        session: AuthSession,
    ) -> DomainResult<(u64, Option<(AuthSession, Arc<LogoutTokenProvider>)>)> {
        self.replace_session_with_metadata(session, None).await
    }

    /// Like `replace_session`, atomically binding the session's discovery `metadata` to the
    /// new generation so no concurrent or prior session can observe or overwrite it.
    pub async fn replace_session_with_metadata(
        &self,
        session: AuthSession,
        metadata: Option<AuthMetadata>,
    ) -> DomainResult<(u64, Option<(AuthSession, Arc<LogoutTokenProvider>)>)> {
        let (new_gen, prev_session, inflight_raw, prev_meta) = {
            let _store_guard = self.inner.store_lock.lock().await;
            let serialized = serde_json::to_string(&session)
                .map_err(|e| DomainError::Storage(format!("serialize session: {e}")))?;
            self.inner.store.set(SESSION_STORE_KEY, &serialized)?;

            let mut st = self.inner.state.write().await;
            st.generation += 1;
            let new_gen = st.generation;
            let prev = st.session.replace(session);
            let prev_meta = std::mem::replace(&mut st.metadata, metadata);
            st.last_persist_error = None;
            let raw_rx = st.inflight_refresh.take().map(|old| {
                let _ = old.caller_tx.send(Some(Err(DomainError::Unauthenticated(
                    "session switched".into(),
                ))));
                old.raw_rx
            });
            (new_gen, prev, raw_rx, prev_meta)
        };

        let Some(prev) = prev_session else {
            return Ok((new_gen, None));
        };

        let mut ephemeral_session = prev.clone();
        if inflight_raw.is_some() {
            ephemeral_session.refresh_token = None;
        }
        let ephemeral = Arc::new(TokenManager::new(
            self.inner.oidc.clone(),
            self.inner.config.clone(),
            Arc::new(InMemorySecureStore::default()),
        ));
        let ephemeral_gen = ephemeral
            .set_session_with_metadata(ephemeral_session, prev_meta)
            .await?;
        let provider = Arc::new(LogoutTokenProvider {
            inflight: Mutex::new(inflight_raw),
            ephemeral,
            ephemeral_gen,
        });
        Ok((new_gen, Some((prev, provider))))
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
        st.metadata = None;
        if let Some(old) = st.inflight_refresh.take() {
            let _ = old.caller_tx.send(Some(Err(DomainError::Unauthenticated(
                "session restored".into(),
            ))));
        }
        Ok(Some((session, st.generation)))
    }

    /// Restores the latest persisted session under `store_lock`, verifying that its account
    /// and deployment identity (`actor_id`, `matrix_user_id`, `device_id`, `server_name`,
    /// `homeserver_url`, `graphql_url`) still matches `expected`. This allows picking up a
    /// fresher rotated token for the same account while rejecting any concurrent cross-account
    /// or cross-deployment change in a shared `SecureStore`.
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
            || latest.graphql_url != expected.graphql_url
        {
            return Err(DomainError::Unauthenticated(
                "stored session identity changed during restore".into(),
            ));
        }
        let mut st = self.inner.state.write().await;
        st.generation += 1;
        st.session = Some(latest.clone());
        st.metadata = None;
        st.last_persist_error = None;
        if let Some(old) = st.inflight_refresh.take() {
            let _ = old.caller_tx.send(Some(Err(DomainError::Unauthenticated(
                "session restored".into(),
            ))));
        }
        Ok((latest, st.generation))
    }

    pub async fn current_session(&self) -> Option<AuthSession> {
        self.inner.state.read().await.session.clone()
    }

    /// Atomically deletes credentials from `SecureStore`, clears session state, advances
    /// generation, and wakes any in-flight waiters with `Unauthenticated`.
    pub async fn clear_session(&self) -> DomainResult<()> {
        let _ = self.take_session_for_logout().await?;
        Ok(())
    }

    /// Atomically clears `SecureStore`, wipes active session state, advances `generation`,
    /// immediately wakes superseded foreground callers with `Unauthenticated`, AND returns
    /// an isolated `TokenProvider` for remote logout revocation that coalesces onto any
    /// already-in-flight rotation (never reusing a single-use refresh token).
    pub async fn take_session_for_logout(
        &self,
    ) -> DomainResult<Option<(AuthSession, Arc<LogoutTokenProvider>)>> {
        let (captured_session, inflight_raw, prev_meta) = {
            let _store_guard = self.inner.store_lock.lock().await;
            self.inner.store.delete(SESSION_STORE_KEY)?;
            let mut st = self.inner.state.write().await;
            st.generation += 1;
            st.last_persist_error = None;
            let session = st.session.take();
            let prev_meta = st.metadata.take();
            let raw_rx = st.inflight_refresh.take().map(|old| {
                let _ = old.caller_tx.send(Some(Err(DomainError::Unauthenticated(
                    "session logged out".into(),
                ))));
                old.raw_rx
            });
            (session, raw_rx, prev_meta)
        };

        let Some(session) = captured_session else {
            return Ok(None);
        };

        let mut ephemeral_session = session.clone();
        if inflight_raw.is_some() {
            // The in-flight detached refresh has already submitted (or is submitting) this
            // single-use refresh token to Hydra. Erase it from the ephemeral fallback so a
            // lost/failed handoff response can NEVER replay a spent refresh token.
            ephemeral_session.refresh_token = None;
        }
        let ephemeral = Arc::new(TokenManager::new(
            self.inner.oidc.clone(),
            self.inner.config.clone(),
            Arc::new(InMemorySecureStore::default()),
        ));
        let ephemeral_gen = ephemeral
            .set_session_with_metadata(ephemeral_session, prev_meta)
            .await?;
        let provider = Arc::new(LogoutTokenProvider {
            inflight: Mutex::new(inflight_raw),
            ephemeral,
            ephemeral_gen,
        });
        Ok(Some((session, provider)))
    }

    pub async fn access_token_for(&self, expected_gen: u64) -> DomainResult<String> {
        let (snapshot, inflight_rx, needs_persist_retry) = {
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
            let rx = st.inflight_refresh.as_ref().map(|i| i.caller_rx.clone());
            let retry = st.last_persist_error.is_some();
            (sess, rx, retry)
        };

        if let Some(rx) = inflight_rx {
            return wait_caller_refresh(rx).await;
        }
        if needs_persist_retry {
            let _store_guard = self.inner.store_lock.lock().await;
            let mut st = self.inner.state.write().await;
            if st.generation == expected_gen && st.last_persist_error.is_some() {
                let _ = persist_session_in_state(&*self.inner.store, &mut st);
            }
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

            if let Some(ref existing) = st.inflight_refresh {
                existing.caller_rx.clone()
            } else {
                let refresh_token = session.refresh_token.clone().ok_or_else(|| {
                    DomainError::Unauthenticated("session has no refresh token".into())
                })?;
                let homeserver_url = session.homeserver_url.clone();
                let bound_metadata = st.metadata.clone();
                let (caller_tx, caller_rx) = watch::channel(None);
                let (raw_tx, raw_rx) = watch::channel(None);
                st.inflight_refresh = Some(InflightRefresh {
                    caller_tx: caller_tx.clone(),
                    caller_rx: caller_rx.clone(),
                    raw_rx,
                });

                let inner = self.inner.clone();
                tokio::spawn(async move {
                    let (caller_outcome, raw_outcome) = run_detached_refresh(
                        inner,
                        expected_gen,
                        homeserver_url,
                        bound_metadata,
                        refresh_token,
                    )
                    .await;
                    let _ = raw_tx.send(Some(raw_outcome));
                    let _ = caller_tx.send(Some(caller_outcome));
                });
                caller_rx
            }
        };

        wait_caller_refresh(rx).await
    }

    /// Waits for any detached in-flight token refresh to settle and persist its rotated
    /// refresh token to `SecureStore` before process/runtime shutdown.
    ///
    /// Returns an error if persisting an accepted rotated token failed (whether during this
    /// drain or on a rotation that completed just before shutdown began) so callers never
    /// exit silently with a spent refresh token still on disk.
    pub async fn drain_inflight_refresh(&self) -> DomainResult<()> {
        let rx = {
            let st = self.inner.state.read().await;
            st.inflight_refresh.as_ref().map(|r| r.caller_rx.clone())
        };
        if let Some(rx) = rx {
            let _ = wait_caller_refresh(rx).await;
        }
        // If an earlier rotation succeeded on Hydra but `SecureStore` persistence failed,
        // retry persisting the retained in-memory rotated session under `store_lock` before
        // returning so transient storage locks recover and persistent failures still surface.
        let _store_guard = self.inner.store_lock.lock().await;
        let mut st = self.inner.state.write().await;
        if let Some(prev_err) = st.last_persist_error.clone() {
            if st.session.is_some() {
                persist_session_in_state(&*self.inner.store, &mut st)?;
                return Ok(());
            }
            return Err(prev_err);
        }
        Ok(())
    }

    fn is_expiring(expires_at_unix_secs: Option<i64>) -> bool {
        let Some(exp) = expires_at_unix_secs else {
            return false;
        };
        now_secs() + REFRESH_LEEWAY_SECS >= exp
    }
}

enum FetchRotatedError {
    /// Failed or aborted BEFORE dispatching the refresh token (safe to restore on logout).
    BeforeDispatch {
        err: DomainError,
        metadata: Option<AuthMetadata>,
    },
    /// Failed AFTER dispatching the refresh token (must NEVER replay single-use token).
    AfterDispatch(DomainError),
}

async fn fetch_rotated_tokens(
    inner: &TokenManagerInner,
    expected_gen: u64,
    homeserver_url: &Url,
    bound_metadata: Option<AuthMetadata>,
    refresh_token: &str,
) -> Result<(TokenResponse, AuthMetadata, Option<AuthMetadata>), FetchRotatedError> {
    let (metadata, newly_discovered) = match bound_metadata {
        Some(m) => (m, None),
        None => {
            // Do NOT cache discovered metadata yet — cache only after verifying
            // `st.generation == expected_gen` so a superseded session's discovery
            // can never pollute a newer session's metadata.
            let discovered = inner.oidc.discover(homeserver_url).await.map_err(|err| {
                FetchRotatedError::BeforeDispatch {
                    err,
                    metadata: None,
                }
            })?;
            // Recheck generation BEFORE dispatching the refresh token so a superseded
            // session never sends its refresh token after a replacement session took over.
            if inner.state.read().await.generation != expected_gen {
                return Err(FetchRotatedError::BeforeDispatch {
                    err: DomainError::Unauthenticated(
                        "session changed before refresh dispatch".into(),
                    ),
                    metadata: Some(discovered),
                });
            }
            (discovered.clone(), Some(discovered))
        }
    };

    let rotated = inner
        .oidc
        .refresh(&metadata, &inner.config, refresh_token)
        .await
        .map_err(FetchRotatedError::AfterDispatch)?;
    Ok((rotated, metadata, newly_discovered))
}

/// Runs the Hydra refresh-token exchange in a detached task so cancelling any waiting caller
/// never discards a rotated refresh token before persistence, while verifying `expected_gen`
/// under `store_lock` so a superseded session never overwrites a newer account's credentials
/// or discovery metadata. Returns `(caller_outcome, raw_outcome)` so `LogoutTokenProvider`
/// can either adopt rotated tokens+metadata OR recover an unspent refresh token if stopped
/// prior to dispatch.
async fn run_detached_refresh(
    inner: Arc<TokenManagerInner>,
    expected_gen: u64,
    homeserver_url: Url,
    bound_metadata: Option<AuthMetadata>,
    refresh_token: String,
) -> (DomainResult<String>, RawRefreshOutcome) {
    let fetch_res = fetch_rotated_tokens(
        &inner,
        expected_gen,
        &homeserver_url,
        bound_metadata,
        &refresh_token,
    )
    .await;

    let _store_guard = inner.store_lock.lock().await;
    let mut st = inner.state.write().await;

    let (rotated, used_metadata, newly_discovered) = match fetch_res {
        Ok(triple) => triple,
        Err(FetchRotatedError::BeforeDispatch { err, metadata }) => {
            if st.generation == expected_gen {
                st.inflight_refresh = None;
            }
            return (
                Err(err),
                RawRefreshOutcome::NotDispatched {
                    refresh_token,
                    metadata,
                },
            );
        }
        Err(FetchRotatedError::AfterDispatch(err)) => {
            if st.generation == expected_gen {
                st.inflight_refresh = None;
                // Hydra single-use refresh token was dispatched and its outcome is unknown/failed;
                // erase it from both memory AND `SecureStore` so neither a retry, logout, nor
                // cold app/CLI restart can ever replay a potentially spent token.
                if let Some(ref mut sess) = st.session
                    && sess.refresh_token.as_deref() == Some(refresh_token.as_str())
                {
                    sess.refresh_token = None;
                    let _ = persist_session_in_state(&*inner.store, &mut st);
                }
            }
            return (Err(err.clone()), RawRefreshOutcome::Failed(err));
        }
    };

    if st.generation != expected_gen {
        return (
            Err(DomainError::Unauthenticated(
                "session changed during refresh".into(),
            )),
            RawRefreshOutcome::Rotated(rotated, used_metadata),
        );
    }
    st.inflight_refresh = None;

    if let Some(meta) = newly_discovered {
        st.metadata = Some(meta);
    }

    let Some(mut session) = st.session.clone() else {
        return (
            Err(DomainError::Unauthenticated("no active session".into())),
            RawRefreshOutcome::Rotated(rotated, used_metadata),
        );
    };

    let now = now_secs();
    session.access_token = rotated.access_token.clone();
    if let Some(ref next_refresh) = rotated.refresh_token {
        session.refresh_token = Some(next_refresh.clone());
    }
    session.expires_at_unix_secs = rotated.expires_in.map(|secs| now + secs as i64);

    // Retain the accepted rotated credentials in memory BEFORE `SecureStore::set` so:
    // - the spent refresh token can never be replayed if persistence fails,
    // - logout still holds the live rotated bearer to revoke the grant on Matrix,
    // - and subsequent foreground calls or `drain_inflight_refresh()` retry persistence.
    st.session = Some(session);
    if let Err(err) = persist_session_in_state(&*inner.store, &mut st) {
        return (Err(err), RawRefreshOutcome::Rotated(rotated, used_metadata));
    }

    (
        Ok(rotated.access_token.clone()),
        RawRefreshOutcome::Rotated(rotated, used_metadata),
    )
}

fn persist_session_in_state(store: &dyn SecureStore, st: &mut TokenState) -> DomainResult<()> {
    let Some(ref session) = st.session else {
        return Ok(());
    };
    let serialized = serde_json::to_string(session)
        .map_err(|e| DomainError::Storage(format!("serialize session: {e}")))?;
    if let Err(err) = store.set(SESSION_STORE_KEY, &serialized) {
        st.last_persist_error = Some(err.clone());
        return Err(err);
    }
    st.last_persist_error = None;
    Ok(())
}

async fn wait_caller_refresh(mut rx: CallerRefreshRx) -> DomainResult<String> {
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

async fn wait_raw_refresh(mut rx: RawRefreshRx) -> RawRefreshOutcome {
    loop {
        if let Some(res) = rx.borrow_and_update().clone() {
            return res;
        }
        if rx.changed().await.is_err() {
            return RawRefreshOutcome::Failed(DomainError::Unavailable(
                "token refresh task terminated".into(),
            ));
        }
    }
}

fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}
