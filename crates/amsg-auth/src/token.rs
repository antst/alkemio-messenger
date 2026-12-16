use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use amsg_domain::{AuthSession, DomainError, DomainResult};
use async_trait::async_trait;
use tokio::sync::{Mutex, watch};
use url::Url;

use crate::{AuthMetadata, InMemorySecureStore, OidcClient, OidcConfig, SecureStore};

const SESSION_STORE_KEY: &str = "amsg.auth.session.v1";
const REFRESH_LEEWAY_SECS: i64 = 60;

/// Abstraction shared by `amsg-matrix` and `amsg-graphql` so both protocol clients
/// obtain fresh Bearer tokens without depending on each other.
#[async_trait]
pub trait TokenProvider: Send + Sync {
    async fn access_token(&self) -> DomainResult<String>;
    async fn refresh_rejected(&self, rejected_token: &str) -> DomainResult<String>;
}

/// Session-generation-scoped `TokenProvider` bound to a specific authenticated session.
/// If the user logs out or switches accounts, all calls on an older generation immediately
/// fail with `DomainError::Unauthenticated` instead of borrowing the new account's bearer.
#[derive(Clone)]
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

/// Static bearer token provider used exclusively for one-shot post-logout cleanup
/// after credentials have already been revoked/cleared from `TokenManager`.
#[derive(Clone)]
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

/// Rotated credentials accepted by Hydra, with absolute expiration computed once upon receipt
/// and the exact `AuthMetadata` endpoint that issued them.
#[derive(Clone)]
struct RotatedCredentials {
    access_token: String,
    refresh_token: Option<String>,
    expires_at_unix_secs: Option<i64>,
    metadata: AuthMetadata,
}

#[derive(Clone)]
enum RawRefreshOutcome {
    /// Refresh succeeded with rotated credentials + the exact `AuthMetadata` used.
    Rotated(RotatedCredentials),
    /// Refresh stopped BEFORE write-ahead dispatch (discovery failed, generation changed,
    /// or WAL write failed); the unspent `refresh_token` and any discovered `metadata`
    /// may be safely restored onto `LogoutTokenProvider`'s isolated ephemeral session.
    NotDispatched {
        refresh_token: String,
        metadata: Option<AuthMetadata>,
    },
    /// Refresh failed AFTER write-ahead dispatch; the single-use refresh token MUST NOT
    /// be replayed.
    Failed(DomainError),
}

type CallerRefreshTx = watch::Sender<Option<DomainResult<String>>>;
type CallerRefreshRx = watch::Receiver<Option<DomainResult<String>>>;
type RawRefreshRx = watch::Receiver<Option<RawRefreshOutcome>>;

#[derive(Clone)]
struct InflightRefresh {
    flight_id: u64,
    /// Notified with `Err(Unauthenticated)` immediately on `set_session` / `replace_session` /
    /// `take_session_for_logout` so foreground callers wake right away instead of hanging on
    /// a superseded refresh.
    caller_tx: CallerRefreshTx,
    caller_rx: CallerRefreshRx,
    /// Receives the raw provider outcome from the detached refresh task so
    /// `LogoutTokenProvider` can adopt rotated credentials+metadata or recover an unspent
    /// refresh token without ever double-spending a single-use Hydra token.
    raw_rx: RawRefreshRx,
}

/// Isolated `TokenProvider` handed back by `TokenManager::take_session_for_logout` or
/// `replace_session_with_metadata` after local credentials are already updated/wiped.
/// Coalesces onto any already-in-flight refresh rotation (never double-spending a single-use
/// refresh token) and refreshes expired idle bearers so remote `unsubscribePush` and Matrix
/// `/logout` revoke cleanly.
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
        // `*guard` is cleared only after `self.ephemeral` has adopted the outcome.
        let Some(rx) = guard.clone() else {
            return Ok(None);
        };
        match wait_raw_refresh(rx).await {
            RawRefreshOutcome::Rotated(creds) => {
                let mut st = self.ephemeral.inner.state.lock().await;
                if let Some(ref mut sess) = st.session {
                    sess.access_token = creds.access_token.clone();
                    // Never inherit the previous single-use refresh token under Hydra's contract.
                    sess.refresh_token = creds.refresh_token;
                    sess.expires_at_unix_secs = creds.expires_at_unix_secs;
                    st.metadata = Some(creds.metadata);
                }
                *guard = None;
                Ok(Some(creds.access_token))
            }
            RawRefreshOutcome::NotDispatched {
                refresh_token,
                metadata,
            } => {
                let mut st = self.ephemeral.inner.state.lock().await;
                if let Some(ref mut sess) = st.session {
                    sess.refresh_token = Some(refresh_token);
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

/// Session + generation + bound OIDC discovery metadata + active single-flight refresh +
/// persistence/shutdown state published atomically under a single `Mutex<TokenState>`.
/// All synchronous `SecureStore` mutations happen inside this critical section with no
/// intervening `.await`.
#[derive(Default)]
struct TokenState {
    generation: u64,
    next_flight_id: u64,
    session: Option<AuthSession>,
    metadata: Option<AuthMetadata>,
    inflight_refresh: Option<InflightRefresh>,
    /// True whenever in-memory `session` (or a failed pre-write rollback) has not yet been
    /// durably reconciled with `SecureStore`.
    dirty: bool,
    /// When an uncertain `SecureStore` write/delete fails and its immediate rollback to the
    /// actual pre-write disk record also fails, holds that exact pre-write raw value (`Some(raw)`
    /// or `None`) so a subsequent retry/drain restores the real pre-write record without ever
    /// wiping an un-restored profile saved on disk.
    rollback_raw: Option<Option<String>>,
    /// Last `SecureStore` persistence error for the active generation.
    last_persist_error: Option<DomainError>,
    /// Set atomically under `admission -> state` once terminal shutdown commits.
    closed: bool,
}

#[cfg(test)]
#[derive(Default)]
struct TestHooks {
    pre_wal: Option<(
        tokio::sync::oneshot::Sender<()>,
        tokio::sync::oneshot::Receiver<()>,
    )>,
    post_wal: Option<(
        tokio::sync::oneshot::Sender<()>,
        tokio::sync::oneshot::Receiver<()>,
    )>,
    shutdown_admission: Option<tokio::sync::oneshot::Sender<()>>,
}

struct TokenManagerInner {
    /// Outer admission fence acquired before `state` by foreground token acquisitions,
    /// session mutations, restores, and shutdown. Detached refresh tasks NEVER acquire
    /// `admission`, so shutdown can hold `admission` while draining an existing flight
    /// without deadlocking and while blocking any late foreground 401 from starting a new
    /// rotation.
    admission: Mutex<()>,
    /// Lock-free terminal shutdown flag set immediately by `force_shutdown()` (and under
    /// `state` by `shutdown_and_drain()`), so forced termination never blocks on a wedged
    /// synchronous `SecureStore` call.
    closed: Arc<AtomicBool>,
    state: Arc<Mutex<TokenState>>,
    oidc: OidcClient,
    config: OidcConfig,
    store: Arc<dyn SecureStore>,
    #[cfg(test)]
    hooks: std::sync::Mutex<TestHooks>,
}

/// Single-flight token manager enforcing at-most-once Hydra refresh-token submission:
/// - **Write-ahead invalidation**: before any `POST /oauth2/token` refresh is sent, the
///   single-use `refresh_token` is durably erased (`None`) in `SecureStore` and RAM under
///   `state`. If that write fails, zero HTTP requests are dispatched.
/// - **Atomic persistence + state**: every synchronous `SecureStore` mutation runs under
///   `state` with no intervening `.await`, eliminating cancellation gaps.
/// - **Generation-bound metadata**: each session generation owns its own `AuthMetadata`,
///   and detached refreshes never send a previous session's refresh token to a replacement
///   session's endpoint.
/// - **Reversible admission-fenced shutdown**: `shutdown_and_drain()` holds `admission`
///   while draining any active flight and retrying dirty persistence; if persistence fails
///   or shutdown is cancelled before commit, `admission` drops cleanly and the manager
///   remains fully live.
pub struct TokenManager {
    inner: Arc<TokenManagerInner>,
}

impl TokenManager {
    pub fn new(oidc: OidcClient, config: OidcConfig, store: Arc<dyn SecureStore>) -> Self {
        Self {
            inner: Arc::new(TokenManagerInner {
                admission: Mutex::new(()),
                closed: Arc::new(AtomicBool::new(false)),
                state: Arc::new(Mutex::new(TokenState::default())),
                oidc,
                config,
                store,
                #[cfg(test)]
                hooks: std::sync::Mutex::new(TestHooks::default()),
            }),
        }
    }

    fn new_ephemeral(
        oidc: OidcClient,
        config: OidcConfig,
        session: AuthSession,
        metadata: Option<AuthMetadata>,
    ) -> (Self, u64) {
        let initial = TokenState {
            generation: 1,
            session: Some(session),
            metadata,
            ..TokenState::default()
        };
        (
            Self {
                inner: Arc::new(TokenManagerInner {
                    admission: Mutex::new(()),
                    closed: Arc::new(AtomicBool::new(false)),
                    state: Arc::new(Mutex::new(initial)),
                    oidc,
                    config,
                    store: Arc::new(InMemorySecureStore::default()),
                    #[cfg(test)]
                    hooks: std::sync::Mutex::new(TestHooks::default()),
                }),
            },
            1,
        )
    }

    pub async fn set_session(&self, session: AuthSession) -> DomainResult<u64> {
        self.set_session_with_metadata(session, None).await
    }

    pub async fn set_session_with_metadata(
        &self,
        session: AuthSession,
        metadata: Option<AuthMetadata>,
    ) -> DomainResult<u64> {
        let (new_gen, _) = self
            .replace_session_with_metadata(session, metadata)
            .await?;
        Ok(new_gen)
    }

    pub async fn replace_session(
        &self,
        session: AuthSession,
    ) -> DomainResult<(u64, Option<(AuthSession, Arc<LogoutTokenProvider>)>)> {
        self.replace_session_with_metadata(session, None).await
    }

    /// Atomically persists `session` to `SecureStore`, updates `(generation, session, metadata)`
    /// under `admission -> state`, wakes any superseded foreground refresh waiters with
    /// `Unauthenticated`, and returns an isolated `LogoutTokenProvider` for any displaced
    /// previous session.
    pub async fn replace_session_with_metadata(
        &self,
        session: AuthSession,
        metadata: Option<AuthMetadata>,
    ) -> DomainResult<(u64, Option<(AuthSession, Arc<LogoutTokenProvider>)>)> {
        let (new_gen, displaced) = self
            .displace_session(Some((session, metadata)), "session switched")
            .await?;
        Ok((new_gen, displaced))
    }

    /// Atomically wipes credentials from `SecureStore` and memory under `admission -> state`,
    /// advances generation, wakes superseded waiters, and returns an isolated
    /// `LogoutTokenProvider` for remote logout/push cleanup.
    pub async fn take_session_for_logout(
        &self,
    ) -> DomainResult<Option<(AuthSession, Arc<LogoutTokenProvider>)>> {
        let (_, displaced) = self.displace_session(None, "session logged out").await?;
        Ok(displaced)
    }

    /// Atomically deletes credentials from `SecureStore`, clears session state, advances
    /// generation, and wakes any in-flight waiters with `Unauthenticated`.
    pub async fn clear_session(&self) -> DomainResult<()> {
        let _ = self.take_session_for_logout().await?;
        Ok(())
    }

    /// Shared synchronous displacement path for both `replace_session_with_metadata` and
    /// `take_session_for_logout`. Runs the `SecureStore` mutation + RAM state transition
    /// atomically inside `spawn_blocking` while holding `OwnedMutexGuard<TokenState>` so
    /// cancelling/timing out the caller can never split disk and RAM, and any post-rename
    /// failure rolls back or marks `dirty = true` to reconcile uncertain disk state.
    async fn displace_session(
        &self,
        replacement: Option<(AuthSession, Option<AuthMetadata>)>,
        cancel_reason: &str,
    ) -> DomainResult<(u64, Option<(AuthSession, Arc<LogoutTokenProvider>)>)> {
        let (new_gen, prev_session, prev_meta, inflight_raw) = {
            let _admission = self.inner.admission.lock().await;
            if self.inner.closed.load(Ordering::Acquire) {
                return Err(DomainError::Unavailable(
                    "token manager is shut down".into(),
                ));
            }
            let reason = cancel_reason.to_string();
            let closed_flag = self.inner.closed.clone();
            run_store_op_holding_state(
                self.inner.state.clone(),
                self.inner.store.clone(),
                move |st, store| {
                    if st.closed || closed_flag.load(Ordering::Acquire) {
                        return Err(DomainError::Unavailable(
                            "token manager is shut down".into(),
                        ));
                    }
                    // When RAM has no active session (cold CLI login), snapshot the actual
                    // pre-write disk record BEFORE mutating storage — preserving `Err(_)`
                    // distinctly from `Ok(None)` so a failed pre-write read can NEVER trigger
                    // deleting an existing profile on disk.
                    let prior_disk = if st.session.is_none() {
                        Some(store.get(SESSION_STORE_KEY))
                    } else {
                        None
                    };
                    match replacement {
                        Some((new_sess, new_meta)) => {
                            let serialized = serde_json::to_string(&new_sess).map_err(|e| {
                                DomainError::Storage(format!("serialize session: {e}"))
                            })?;
                            if let Err(err) = store.set(SESSION_STORE_KEY, &serialized) {
                                reconcile_uncertain_store_error(store, st, prior_disk, &err);
                                return Err(err);
                            }
                            // Re-check lock-free `closed_flag` AFTER `store.set`: if
                            // `force_shutdown()` fired while Keychain blocked, roll back the
                            // just-written session so a failed login can NEVER be restored on
                            // relaunch!
                            if st.closed || closed_flag.load(Ordering::Acquire) {
                                st.closed = true;
                                let unavail = DomainError::Unavailable(
                                    "token manager shut down during credential save".into(),
                                );
                                reconcile_uncertain_store_error(store, st, prior_disk, &unavail);
                                return Err(unavail);
                            }
                            st.generation += 1;
                            let g = st.generation;
                            let prev = st.session.replace(new_sess);
                            let prev_meta = std::mem::replace(&mut st.metadata, new_meta);
                            st.dirty = false;
                            st.rollback_raw = None;
                            st.last_persist_error = None;
                            let raw_rx = st.inflight_refresh.take().map(|old| {
                                let _ = old
                                    .caller_tx
                                    .send(Some(Err(DomainError::Unauthenticated(reason))));
                                old.raw_rx
                            });
                            Ok((g, prev, prev_meta, raw_rx))
                        }
                        None => {
                            if let Err(err) = store.delete(SESSION_STORE_KEY) {
                                reconcile_uncertain_store_error(store, st, prior_disk, &err);
                                return Err(err);
                            }
                            if st.closed || closed_flag.load(Ordering::Acquire) {
                                st.closed = true;
                                let unavail = DomainError::Unavailable(
                                    "token manager shut down during credential wipe".into(),
                                );
                                reconcile_uncertain_store_error(store, st, prior_disk, &unavail);
                                return Err(unavail);
                            }
                            st.generation += 1;
                            let g = st.generation;
                            let prev = st.session.take();
                            let prev_meta = st.metadata.take();
                            st.dirty = false;
                            st.rollback_raw = None;
                            st.last_persist_error = None;
                            let raw_rx = st.inflight_refresh.take().map(|old| {
                                let _ = old
                                    .caller_tx
                                    .send(Some(Err(DomainError::Unauthenticated(reason))));
                                old.raw_rx
                            });
                            Ok((g, prev, prev_meta, raw_rx))
                        }
                    }
                },
            )
            .await?
        };

        let Some(prev) = prev_session else {
            return Ok((new_gen, None));
        };

        let mut ephemeral_session = prev.clone();
        if inflight_raw.is_some() {
            // Mask the refresh token on the ephemeral session while an in-flight refresh owns
            // it; `adopt_inflight_if_present()` will either adopt `R1` or restore `R0` if the
            // flight stopped prior to WAL dispatch.
            ephemeral_session.refresh_token = None;
        }
        let (ephemeral, ephemeral_gen) = TokenManager::new_ephemeral(
            self.inner.oidc.clone(),
            self.inner.config.clone(),
            ephemeral_session,
            prev_meta,
        );
        let provider = Arc::new(LogoutTokenProvider {
            inflight: Mutex::new(inflight_raw),
            ephemeral: Arc::new(ephemeral),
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

    /// Reads the currently persisted `AuthSession` from `SecureStore` without activating it.
    pub fn read_stored_session(&self) -> DomainResult<Option<AuthSession>> {
        let Some(raw) = self.inner.store.get(SESSION_STORE_KEY)? else {
            return Ok(None);
        };
        let session: AuthSession = serde_json::from_str(&raw)
            .map_err(|e| DomainError::Storage(format!("deserialize session: {e}")))?;
        Ok(Some(session))
    }

    /// Cold-start-only restore from `SecureStore`. If a session is already active in memory,
    /// returns the live session and generation without overwriting dirty RAM state or an
    /// in-flight refresh from disk.
    pub async fn restore_session(&self) -> DomainResult<Option<(AuthSession, u64)>> {
        let _admission = self.inner.admission.lock().await;
        if self.inner.closed.load(Ordering::Acquire) {
            return Err(DomainError::Unavailable(
                "token manager is shut down".into(),
            ));
        }
        let mut st = self.inner.state.lock().await;
        if st.closed || self.inner.closed.load(Ordering::Acquire) {
            return Err(DomainError::Unavailable(
                "token manager is shut down".into(),
            ));
        }
        if let Some(ref active) = st.session {
            return Ok(Some((active.clone(), st.generation)));
        }
        if st.dirty {
            reconcile_dirty_in_state(&*self.inner.store, &mut st)?;
        }
        let Some(session) = self.read_stored_session()? else {
            return Ok(None);
        };
        st.generation += 1;
        st.session = Some(session.clone());
        st.metadata = None;
        st.dirty = false;
        st.last_persist_error = None;
        Ok(Some((session, st.generation)))
    }

    /// Cold-start-only restore verifying all 6 identity/deployment fields against `expected`.
    /// Never overwrites an active or dirty in-memory session from disk, and never copies
    /// `refresh_token` from `expected` onto a stored record whose refresh token was durably
    /// invalidated.
    pub async fn restore_matching_session(
        &self,
        expected: &AuthSession,
    ) -> DomainResult<(AuthSession, u64)> {
        let _admission = self.inner.admission.lock().await;
        if self.inner.closed.load(Ordering::Acquire) {
            return Err(DomainError::Unavailable(
                "token manager is shut down".into(),
            ));
        }
        let mut st = self.inner.state.lock().await;
        if st.closed || self.inner.closed.load(Ordering::Acquire) {
            return Err(DomainError::Unavailable(
                "token manager is shut down".into(),
            ));
        }
        if let Some(ref active) = st.session {
            if !session_identity_matches(active, expected) {
                return Err(DomainError::Unauthenticated(
                    "active session identity differs from restore target".into(),
                ));
            }
            return Ok((active.clone(), st.generation));
        }
        if st.dirty {
            reconcile_dirty_in_state(&*self.inner.store, &mut st)?;
        }
        let Some(latest) = self.read_stored_session()? else {
            return Err(DomainError::Unauthenticated(
                "stored session cleared".into(),
            ));
        };
        if !session_identity_matches(&latest, expected) {
            return Err(DomainError::Unauthenticated(
                "stored session identity changed during restore".into(),
            ));
        }
        st.generation += 1;
        st.session = Some(latest.clone());
        st.metadata = None;
        st.dirty = false;
        st.last_persist_error = None;
        Ok((latest, st.generation))
    }

    pub async fn current_session(&self) -> Option<AuthSession> {
        self.inner.state.lock().await.session.clone()
    }

    pub async fn access_token_for(&self, expected_gen: u64) -> DomainResult<String> {
        self.acquire_token_inner(expected_gen, None).await
    }

    pub async fn refresh_rejected_for(
        &self,
        expected_gen: u64,
        rejected_token: &str,
    ) -> DomainResult<String> {
        self.acquire_token_inner(expected_gen, Some(rejected_token))
            .await
    }

    /// Forces a refresh on the currently active session without re-installing any old
    /// snapshot (used by the live verification harness). Re-validates `closed` and
    /// `expected_gen` under `state` before returning the cloned `AuthSession` so an
    /// interleaved account switch can never leak another account's credentials.
    pub async fn force_refresh_current(&self) -> DomainResult<AuthSession> {
        if self.inner.closed.load(Ordering::Acquire) {
            return Err(DomainError::Unavailable(
                "token manager is shut down".into(),
            ));
        }
        let (expected_gen, current_bearer) = {
            let st = self.inner.state.lock().await;
            if st.closed || self.inner.closed.load(Ordering::Acquire) {
                return Err(DomainError::Unavailable(
                    "token manager is shut down".into(),
                ));
            }
            let sess = st
                .session
                .as_ref()
                .ok_or_else(|| DomainError::Unauthenticated("no active session".into()))?;
            (st.generation, sess.access_token.clone())
        };
        let _ = self
            .acquire_token_inner(expected_gen, Some(&current_bearer))
            .await?;
        let st = self.inner.state.lock().await;
        if st.closed || self.inner.closed.load(Ordering::Acquire) {
            return Err(DomainError::Unavailable(
                "token manager is shut down".into(),
            ));
        }
        if st.generation != expected_gen {
            return Err(DomainError::Unauthenticated(
                "session changed during refresh".into(),
            ));
        }
        st.session
            .clone()
            .ok_or_else(|| DomainError::Unauthenticated("session cleared during refresh".into()))
    }

    /// Unified credential acquisition and refresh decision under `admission -> state`.
    async fn acquire_token_inner(
        &self,
        expected_gen: u64,
        rejected_token: Option<&str>,
    ) -> DomainResult<String> {
        let rx = {
            let _admission = self.inner.admission.lock().await;
            if self.inner.closed.load(Ordering::Acquire) {
                return Err(DomainError::Unavailable(
                    "token manager is shut down".into(),
                ));
            }
            // Retry any dirty persistence off the async executor before deciding on refresh.
            let needs_dirty_retry = {
                let st = self.inner.state.lock().await;
                !st.closed && st.generation == expected_gen && st.dirty
            };
            if needs_dirty_retry {
                let _ = run_store_op_holding_state(
                    self.inner.state.clone(),
                    self.inner.store.clone(),
                    move |st, store| {
                        if !st.closed && st.generation == expected_gen && st.dirty {
                            let _ = reconcile_dirty_in_state(store, st);
                        }
                        Ok(())
                    },
                )
                .await;
            }
            let mut st = self.inner.state.lock().await;
            if st.closed || self.inner.closed.load(Ordering::Acquire) {
                return Err(DomainError::Unavailable(
                    "token manager is shut down".into(),
                ));
            }
            if st.generation != expected_gen {
                return Err(DomainError::Unauthenticated(
                    "session has ended or switched".into(),
                ));
            }
            let session = st
                .session
                .clone()
                .ok_or_else(|| DomainError::Unauthenticated("no active session".into()))?;

            // If we already have a fresh token that differs from any rejected bearer (and no
            // active flight is already rotating it when caller did not report rejection),
            // return it immediately from current state under the lock.
            match rejected_token {
                Some(rej) if session.access_token != rej => {
                    return Ok(session.access_token);
                }
                None if !Self::is_expiring(session.expires_at_unix_secs)
                    && st.inflight_refresh.is_none() =>
                {
                    return Ok(session.access_token);
                }
                _ => {}
            }

            if let Some(ref existing) = st.inflight_refresh {
                existing.caller_rx.clone()
            } else {
                let refresh_token = session.refresh_token.clone().ok_or_else(|| {
                    DomainError::Unauthenticated(
                        "session has no refresh token; sign in again".into(),
                    )
                })?;
                let homeserver_url = session.homeserver_url.clone();
                let bound_metadata = st.metadata.clone();
                st.next_flight_id += 1;
                let flight_id = st.next_flight_id;
                let (caller_tx, caller_rx) = watch::channel(None);
                let (raw_tx, raw_rx) = watch::channel(None);
                st.inflight_refresh = Some(InflightRefresh {
                    flight_id,
                    caller_tx: caller_tx.clone(),
                    caller_rx: caller_rx.clone(),
                    raw_rx,
                });

                let inner = self.inner.clone();
                tokio::spawn(async move {
                    let (caller_outcome, raw_outcome) = run_detached_refresh(
                        inner,
                        expected_gen,
                        flight_id,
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

        let _ = wait_caller_refresh(rx).await?;

        // Revalidate generation and read current bearer under `state` after waiter wakeup so
        // a replacement or shutdown occurring between notification and wakeup never leaks an
        // ended session's bearer.
        if self.inner.closed.load(Ordering::Acquire) {
            return Err(DomainError::Unavailable(
                "token manager is shut down".into(),
            ));
        }
        let st = self.inner.state.lock().await;
        if st.closed || self.inner.closed.load(Ordering::Acquire) {
            return Err(DomainError::Unavailable(
                "token manager is shut down".into(),
            ));
        }
        if st.generation != expected_gen {
            return Err(DomainError::Unauthenticated(
                "session has ended or switched".into(),
            ));
        }
        st.session
            .as_ref()
            .map(|s| s.access_token.clone())
            .ok_or_else(|| DomainError::Unauthenticated("no active session".into()))
    }

    /// Drains any in-flight refresh and flushes any dirty credentials to `SecureStore`
    /// without closing the manager (reversible).
    pub async fn drain_inflight_refresh(&self) -> DomainResult<()> {
        self.drain_inner(false).await
    }

    /// Reversible admission-fenced shutdown: holds `admission` (blocking any new foreground
    /// refresh), drains any existing flight outside `state`, retries dirty `SecureStore`
    /// persistence, and commits `closed = true` ONLY if persistence succeeds. If persistence
    /// fails or this future is cancelled before commit, `admission` drops via RAII and the
    /// manager remains fully live.
    pub async fn shutdown_and_drain(&self) -> DomainResult<()> {
        self.drain_inner(true).await
    }

    /// Explicit forced terminal shutdown ("Quit Anyway"): LOCK-FREE and strictly
    /// non-blocking. Sets the atomic `closed` flag immediately, NEVER waits on `admission`,
    /// `state`, a stalled OAuth refresh, or a wedged Keychain write, and best-effort wakes
    /// any waiters if `state` is not currently contended.
    pub async fn force_shutdown(&self) {
        self.inner.closed.store(true, Ordering::Release);
        if let Ok(mut st) = self.inner.state.try_lock() {
            st.closed = true;
            if let Some(old) = st.inflight_refresh.take() {
                let _ = old.caller_tx.send(Some(Err(DomainError::Unavailable(
                    "token manager force-shut down".into(),
                ))));
            }
        }
    }

    async fn drain_inner(&self, close_on_commit: bool) -> DomainResult<()> {
        let _admission = self.inner.admission.lock().await;
        #[cfg(test)]
        if close_on_commit {
            let hook = self.inner.hooks.lock().unwrap().shutdown_admission.take();
            if let Some(arrived) = hook {
                let _ = arrived.send(());
            }
        }
        if self.inner.closed.load(Ordering::Acquire) {
            return Ok(());
        }
        let rx = {
            let st = self.inner.state.lock().await;
            if st.closed {
                return Ok(());
            }
            st.inflight_refresh.as_ref().map(|r| r.caller_rx.clone())
        };
        if let Some(rx) = rx {
            let _ = wait_caller_refresh(rx).await;
        }
        // Step 1: Flush any dirty credentials on the blocking pool WITHOUT closing; if the
        // shutdown caller times out or is cancelled while Keychain is wedged, the blocking task
        // only saves credentials and NEVER closes `TokenManager` behind a cancelled quit!
        let needs_flush = {
            let st = self.inner.state.lock().await;
            if st.closed || self.inner.closed.load(Ordering::Acquire) {
                return Ok(());
            }
            st.dirty || st.last_persist_error.is_some()
        };
        if needs_flush {
            let closed_flag = self.inner.closed.clone();
            run_store_op_holding_state(
                self.inner.state.clone(),
                self.inner.store.clone(),
                move |st, store| {
                    if st.closed || closed_flag.load(Ordering::Acquire) {
                        st.closed = true;
                        return Ok(());
                    }
                    if st.dirty || st.last_persist_error.is_some() {
                        reconcile_dirty_in_state(store, st)?;
                    }
                    Ok(())
                },
            )
            .await?;
        }
        // Step 2: Only the live (un-cancelled, un-timed-out) shutdown caller commits terminal
        // closure while still holding `_admission` (so zero new refreshes could have started).
        if close_on_commit {
            let mut st = self.inner.state.lock().await;
            if st.closed || self.inner.closed.load(Ordering::Acquire) {
                st.closed = true;
                return Ok(());
            }
            if st.dirty || st.last_persist_error.is_some() {
                return Err(st
                    .last_persist_error
                    .clone()
                    .unwrap_or_else(|| DomainError::Storage("unpersisted session state".into())));
            }
            st.closed = true;
            st.inflight_refresh = None;
            self.inner.closed.store(true, Ordering::Release);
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

fn session_identity_matches(a: &AuthSession, b: &AuthSession) -> bool {
    a.actor_id == b.actor_id
        && a.matrix_user_id == b.matrix_user_id
        && a.device_id == b.device_id
        && a.server_name == b.server_name
        && a.homeserver_url == b.homeserver_url
        && a.graphql_url == b.graphql_url
}

async fn run_store_op_holding_state<R, F>(
    state_lock: Arc<Mutex<TokenState>>,
    store: Arc<dyn SecureStore>,
    op: F,
) -> DomainResult<R>
where
    R: Send + 'static,
    F: FnOnce(&mut TokenState, &dyn SecureStore) -> DomainResult<R> + Send + 'static,
{
    let mut guard = state_lock.lock_owned().await;
    tokio::task::spawn_blocking(move || op(&mut guard, &*store))
        .await
        .map_err(|e| DomainError::Storage(format!("secure store worker panicked: {e}")))?
}

fn persist_session_in_state(store: &dyn SecureStore, st: &mut TokenState) -> DomainResult<()> {
    let Some(ref session) = st.session else {
        return Ok(());
    };
    let serialized = serde_json::to_string(session)
        .map_err(|e| DomainError::Storage(format!("serialize session: {e}")))?;
    if let Err(err) = store.set(SESSION_STORE_KEY, &serialized) {
        st.dirty = true;
        st.rollback_raw = None;
        st.last_persist_error = Some(err.clone());
        return Err(err);
    }
    st.dirty = false;
    st.rollback_raw = None;
    st.last_persist_error = None;
    Ok(())
}

/// Reconciles `SecureStore` with either the pending pre-write rollback record (if an uncertain
/// write/delete failed when no RAM session replaced it) or the current RAM `st.session`.
fn reconcile_dirty_in_state(store: &dyn SecureStore, st: &mut TokenState) -> DomainResult<()> {
    if let Some(ref raw_opt) = st.rollback_raw {
        let res = match raw_opt {
            Some(raw) => store.set(SESSION_STORE_KEY, raw),
            None => store.delete(SESSION_STORE_KEY),
        };
        if let Err(err) = res {
            st.dirty = true;
            st.last_persist_error = Some(err.clone());
            return Err(err);
        }
        st.dirty = false;
        st.rollback_raw = None;
        st.last_persist_error = None;
        return Ok(());
    }
    if st.session.is_some() {
        persist_session_in_state(store, st)
    } else {
        st.dirty = false;
        st.last_persist_error = None;
        Ok(())
    }
}

/// Handles an uncertain `SecureStore` mutation error (e.g. a post-rename directory fsync
/// failure where the file on disk may already reflect the aborted write/delete, or a
/// `force_shutdown()` racing a blocked Keychain write):
/// - If RAM holds an active session (`st.session.is_some()`), RAM is ALWAYS authoritative
///   (preserving any freshly rotated dirty refresh token rather than rolling back to a stale
///   WAL-erased disk record!). Attempts `persist_session_in_state(store, st)`, which keeps
///   `st.dirty = true` if writing fails.
/// - If RAM is empty (`st.session.is_none()`, e.g. cold CLI login), reconciles strictly
///   against the confirmed pre-write disk snapshot:
///   - `Some(Ok(Some(raw)))` -> restore `raw` (or keep `rollback_raw` + `dirty` on failure).
///   - `Some(Ok(None))` -> confirmed empty before write -> delete (or keep `rollback_raw` + `dirty`).
///   - `Some(Err(_))` / `None` -> pre-write disk state unknown -> NEVER delete; mark `dirty`.
fn reconcile_uncertain_store_error(
    store: &dyn SecureStore,
    st: &mut TokenState,
    prior_disk: Option<DomainResult<Option<String>>>,
    err: &DomainError,
) {
    if st.session.is_some() {
        let _ = persist_session_in_state(store, st);
        return;
    }
    let Some(Ok(target_raw)) = prior_disk else {
        st.dirty = true;
        st.rollback_raw = None;
        st.last_persist_error = Some(err.clone());
        return;
    };
    let rollback = match &target_raw {
        Some(raw) => store.set(SESSION_STORE_KEY, raw),
        None => store.delete(SESSION_STORE_KEY),
    };
    if rollback.is_err() {
        st.dirty = true;
        st.rollback_raw = Some(target_raw);
        st.last_persist_error = Some(err.clone());
    } else {
        st.dirty = false;
        st.rollback_raw = None;
        st.last_persist_error = None;
    }
}

/// Detached single-flight Hydra refresh rotation with write-ahead invalidation:
/// 1. Discover metadata outside locks if not already bound to this generation.
/// 2. Under `state` (never `admission`), verify `(expected_gen, flight_id)` and durably
///    erase `refresh_token` from `SecureStore` + RAM BEFORE sending any HTTP token request.
/// 3. Submit `refresh_token` to Hydra outside locks.
/// 4. Under `state`, install rotated credentials in RAM (`dirty = true`), persist to
///    `SecureStore`, and clear `dirty` only on success.
async fn run_detached_refresh(
    inner: Arc<TokenManagerInner>,
    expected_gen: u64,
    flight_id: u64,
    homeserver_url: Url,
    bound_metadata: Option<AuthMetadata>,
    original_refresh_token: String,
) -> (DomainResult<String>, RawRefreshOutcome) {
    // Step B: Discover outside locks if metadata is not already bound to this generation.
    let metadata = match bound_metadata {
        Some(m) => m,
        None => match inner.oidc.discover(&homeserver_url).await {
            Ok(discovered) => discovered,
            Err(err) => {
                let mut st = inner.state.lock().await;
                if st.generation == expected_gen
                    && st.inflight_refresh.as_ref().map(|f| f.flight_id) == Some(flight_id)
                {
                    st.inflight_refresh = None;
                }
                return (
                    Err(err),
                    RawRefreshOutcome::NotDispatched {
                        refresh_token: original_refresh_token,
                        metadata: None,
                    },
                );
            }
        },
    };

    #[cfg(test)]
    {
        let hook = inner.hooks.lock().unwrap().pre_wal.take();
        if let Some((arrived, resume)) = hook {
            let _ = arrived.send(());
            let _ = resume.await;
        }
    }

    // Step C: Common write-ahead invalidation under `state` on the blocking pool (NO `admission`, NO HTTP yet!).
    let meta_for_wal = metadata.clone();
    let orig_rt_for_wal = original_refresh_token.clone();
    let closed_for_wal = inner.closed.clone();
    let wal_step = run_store_op_holding_state(
        inner.state.clone(),
        inner.store.clone(),
        move |st, store| {
            if st.closed || closed_for_wal.load(Ordering::Acquire) {
                st.inflight_refresh = None;
                return Ok(Err((
                    DomainError::Unavailable("token manager is shut down".into()),
                    RawRefreshOutcome::NotDispatched {
                        refresh_token: orig_rt_for_wal,
                        metadata: Some(meta_for_wal),
                    },
                )));
            }
            if st.generation != expected_gen
                || st.inflight_refresh.as_ref().map(|f| f.flight_id) != Some(flight_id)
            {
                return Ok(Err((
                    DomainError::Unauthenticated("session changed before refresh dispatch".into()),
                    RawRefreshOutcome::NotDispatched {
                        refresh_token: orig_rt_for_wal,
                        metadata: Some(meta_for_wal),
                    },
                )));
            }
            let Some(mut erased) = st.session.clone() else {
                st.inflight_refresh = None;
                let err = DomainError::Unauthenticated("no active session".into());
                return Ok(Err((err.clone(), RawRefreshOutcome::Failed(err))));
            };
            let Some(rt) = erased.refresh_token.take() else {
                st.inflight_refresh = None;
                let err = DomainError::Unauthenticated("session has no refresh token".into());
                return Ok(Err((err.clone(), RawRefreshOutcome::Failed(err))));
            };
            let serialized = match serde_json::to_string(&erased) {
                Ok(s) => s,
                Err(e) => {
                    let err = DomainError::Storage(format!("serialize session: {e}"));
                    st.inflight_refresh = None;
                    st.dirty = true;
                    st.last_persist_error = Some(err.clone());
                    return Ok(Err((
                        err,
                        RawRefreshOutcome::NotDispatched {
                            refresh_token: rt,
                            metadata: Some(meta_for_wal),
                        },
                    )));
                }
            };
            if let Err(err) = store.set(SESSION_STORE_KEY, &serialized) {
                // WAL erase failed BEFORE any HTTP dispatch: retain unspent `rt` in RAM, clear
                // flight, mark dirty, and send ZERO HTTP requests!
                st.inflight_refresh = None;
                st.dirty = true;
                st.last_persist_error = Some(err.clone());
                return Ok(Err((
                    err,
                    RawRefreshOutcome::NotDispatched {
                        refresh_token: rt,
                        metadata: Some(meta_for_wal),
                    },
                )));
            }
            // WAL committed: `rt` is durably erased on disk and in RAM; this detached task
            // exclusively owns its single submission to Hydra.
            st.session = Some(erased);
            st.metadata = Some(meta_for_wal);
            st.dirty = false;
            st.last_persist_error = None;
            Ok(Ok(rt))
        },
    )
    .await;

    let submitted_rt = match wal_step {
        Ok(Ok(rt)) => rt,
        Ok(Err((err, raw))) => return (Err(err), raw),
        Err(err) => {
            return (
                Err(err),
                RawRefreshOutcome::NotDispatched {
                    refresh_token: original_refresh_token,
                    metadata: Some(metadata),
                },
            );
        }
    };

    #[cfg(test)]
    {
        let hook = inner.hooks.lock().unwrap().post_wal.take();
        if let Some((arrived, resume)) = hook {
            let _ = arrived.send(());
            let _ = resume.await;
        }
    }

    // Step D: Submit single-use refresh token to Hydra outside locks.
    let refresh_res = inner
        .oidc
        .refresh(&metadata, &inner.config, &submitted_rt)
        .await;

    let rotated = match refresh_res {
        Ok(r) => r,
        Err(err) => {
            let mut st = inner.state.lock().await;
            if st.generation == expected_gen
                && st.inflight_refresh.as_ref().map(|f| f.flight_id) == Some(flight_id)
            {
                st.inflight_refresh = None;
            }
            return (Err(err.clone()), RawRefreshOutcome::Failed(err));
        }
    };

    // Compute absolute expiry once at receipt and NEVER resurrect the submitted refresh token.
    let expires_at_unix_secs = rotated.expires_in.map(|secs| now_secs() + secs as i64);
    let next_refresh = rotated
        .refresh_token
        .filter(|rt| !rt.is_empty() && rt.as_str() != submitted_rt.as_str());
    let creds = RotatedCredentials {
        access_token: rotated.access_token,
        refresh_token: next_refresh,
        expires_at_unix_secs,
        metadata,
    };

    let creds_for_commit = creds.clone();
    let commit_res = run_store_op_holding_state(
        inner.state.clone(),
        inner.store.clone(),
        move |st, store| {
            if st.generation != expected_gen
                || st.inflight_refresh.as_ref().map(|f| f.flight_id) != Some(flight_id)
            {
                return Err(DomainError::Unauthenticated(
                    "session changed during refresh".into(),
                ));
            }
            st.inflight_refresh = None;

            let Some(ref mut session) = st.session else {
                return Err(DomainError::Unauthenticated("no active session".into()));
            };
            session.access_token = creds_for_commit.access_token.clone();
            session.refresh_token = creds_for_commit.refresh_token.clone();
            session.expires_at_unix_secs = creds_for_commit.expires_at_unix_secs;
            st.metadata = Some(creds_for_commit.metadata);
            st.dirty = true;

            persist_session_in_state(store, st)?;
            Ok(creds_for_commit.access_token)
        },
    )
    .await;

    (commit_res, RawRefreshOutcome::Rotated(creds))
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

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use amsg_domain::{ActorId, DeviceId};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use tokio::sync::oneshot;
    use uuid::Uuid;

    use super::*;

    async fn spawn_two_endpoint_oidc_server(
        ep1_hits: Arc<AtomicUsize>,
        ep2_hits: Arc<AtomicUsize>,
    ) -> Url {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let base = Url::parse(&format!("http://{addr}")).unwrap();
        tokio::spawn(async move {
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let h1 = ep1_hits.clone();
                let h2 = ep2_hits.clone();
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 4096];
                    let n = socket.read(&mut buf).await.unwrap_or(0);
                    let req = String::from_utf8_lossy(&buf[..n]);
                    let first = req.lines().next().unwrap_or("");
                    let (status, body) = if first.starts_with("POST /token-a") {
                        h1.fetch_add(1, Ordering::SeqCst);
                        (
                            200,
                            r#"{"access_token":"at-a-rotated","token_type":"Bearer","expires_in":600,"refresh_token":"rt-a-2"}"#,
                        )
                    } else if first.starts_with("POST /token-b") {
                        h2.fetch_add(1, Ordering::SeqCst);
                        (
                            200,
                            r#"{"access_token":"at-b-rotated","token_type":"Bearer","expires_in":600,"refresh_token":"rt-b-2"}"#,
                        )
                    } else {
                        (404, "{}")
                    };
                    let resp = format!(
                        "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = socket.write_all(resp.as_bytes()).await;
                });
            }
        });
        base
    }

    #[tokio::test]
    async fn deterministic_pre_wal_and_post_wal_bound_metadata_replacement() {
        let ep_a_hits = Arc::new(AtomicUsize::new(0));
        let ep_b_hits = Arc::new(AtomicUsize::new(0));
        let base = spawn_two_endpoint_oidc_server(ep_a_hits.clone(), ep_b_hits.clone()).await;

        let meta_a = AuthMetadata {
            issuer: base.to_string(),
            authorization_endpoint: base.join("/auth-a").unwrap().to_string(),
            token_endpoint: base.join("/token-a").unwrap().to_string(),
            revocation_endpoint: None,
            registration_endpoint: None,
            account_management_uri: None,
        };
        let meta_b = AuthMetadata {
            issuer: base.to_string(),
            authorization_endpoint: base.join("/auth-b").unwrap().to_string(),
            token_endpoint: base.join("/token-b").unwrap().to_string(),
            revocation_endpoint: None,
            registration_endpoint: None,
            account_management_uri: None,
        };

        let store = Arc::new(InMemorySecureStore::default());
        let mgr = Arc::new(TokenManager::new(
            OidcClient::hardened().unwrap(),
            OidcConfig::default(),
            store.clone(),
        ));
        let actor = ActorId(Uuid::new_v4());
        let sess_a = AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: format!("@{}:alkem.io", actor.0),
            device_id: DeviceId("dev-a".into()),
            access_token: "at-a-expired".into(),
            refresh_token: Some("rt-a-1".into()),
            expires_at_unix_secs: Some(1),
        };
        let sess_b = AuthSession {
            device_id: DeviceId("dev-b".into()),
            access_token: "at-b-fresh".into(),
            refresh_token: Some("rt-b-1".into()),
            expires_at_unix_secs: Some(9_999_999_999),
            ..sess_a.clone()
        };

        // --- Part 1: Deterministic barrier BEFORE WAL commit ---
        let (arrived_tx, arrived_rx) = oneshot::channel();
        let (resume_tx, resume_rx) = oneshot::channel();
        mgr.inner.hooks.lock().unwrap().pre_wal = Some((arrived_tx, resume_rx));

        let g_a = mgr
            .set_session_with_metadata(sess_a.clone(), Some(meta_a.clone()))
            .await
            .unwrap();
        let p_a = mgr.scoped_provider(g_a);
        let refresh_a = tokio::spawn(async move { p_a.access_token().await });
        arrived_rx.await.unwrap();

        let (_, displaced_a) = mgr
            .replace_session_with_metadata(sess_b.clone(), Some(meta_b.clone()))
            .await
            .unwrap();
        assert!(matches!(
            refresh_a.await.unwrap(),
            Err(DomainError::Unauthenticated(_))
        ));
        resume_tx.send(()).unwrap();

        // Pre-WAL abort sends ZERO HTTP requests until displaced provider invokes refresh!
        let (_, logout_a) = displaced_a.unwrap();
        // Wait for raw settlement via displaced provider -> recovers R0 and hits `/token-a` ONCE!
        let tok_a = logout_a.access_token().await.unwrap();
        assert_eq!(tok_a, "at-a-rotated");
        assert_eq!(ep_a_hits.load(Ordering::SeqCst), 1);
        assert_eq!(ep_b_hits.load(Ordering::SeqCst), 0);
        // Stored session B is completely untouched.
        assert_eq!(
            mgr.read_stored_session().unwrap().unwrap().access_token,
            "at-b-fresh"
        );

        // --- Part 2: Deterministic barrier AFTER WAL commit, BEFORE HTTP ---
        let (post_arrived_tx, post_arrived_rx) = oneshot::channel();
        let (post_resume_tx, post_resume_rx) = oneshot::channel();
        mgr.inner.hooks.lock().unwrap().post_wal = Some((post_arrived_tx, post_resume_rx));

        let g_a2 = mgr
            .set_session_with_metadata(sess_a, Some(meta_a))
            .await
            .unwrap();
        let p_a2 = mgr.scoped_provider(g_a2);
        let refresh_a2 = tokio::spawn(async move { p_a2.access_token().await });
        post_arrived_rx.await.unwrap();

        // Crash snapshot check: BEFORE HTTP runs, SecureStore ALREADY has `refresh_token: None`!
        assert!(
            mgr.read_stored_session()
                .unwrap()
                .unwrap()
                .refresh_token
                .is_none()
        );

        let (_, displaced_a2) = mgr
            .replace_session_with_metadata(sess_b, Some(meta_b))
            .await
            .unwrap();
        assert!(matches!(
            refresh_a2.await.unwrap(),
            Err(DomainError::Unauthenticated(_))
        ));
        post_resume_tx.send(()).unwrap();

        // Displaced provider adopts the committed in-flight rotation (exact 1 POST to `/token-a`, 0 to `/token-b`).
        let (_, logout_a2) = displaced_a2.unwrap();
        assert_eq!(logout_a2.access_token().await.unwrap(), "at-a-rotated");
        assert_eq!(ep_a_hits.load(Ordering::SeqCst), 2);
        assert_eq!(ep_b_hits.load(Ordering::SeqCst), 0);
    }

    #[tokio::test]
    async fn deterministic_shutdown_admission_fence_and_nonblocking_force_shutdown() {
        use amsg_domain::{ActorId, DeviceId};
        use std::sync::atomic::{AtomicUsize, Ordering};
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;
        use tokio::sync::oneshot;
        use uuid::Uuid;

        let token_hits = Arc::new(AtomicUsize::new(0));
        let token_hits_srv = token_hits.clone();
        let req_started = Arc::new(tokio::sync::Notify::new());
        let req_started_srv = req_started.clone();
        let release = Arc::new(tokio::sync::Notify::new());
        let release_srv = release.clone();

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let base = Url::parse(&format!("http://{addr}")).unwrap();

        tokio::spawn(async move {
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let hits = token_hits_srv.clone();
                let started = req_started_srv.clone();
                let rel = release_srv.clone();
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 4096];
                    let _ = socket.read(&mut buf).await;
                    let n = hits.fetch_add(1, Ordering::SeqCst) + 1;
                    started.notify_waiters();
                    rel.notified().await;
                    let body = format!(
                        r#"{{"access_token":"rot-at-{n}","token_type":"Bearer","expires_in":600,"refresh_token":"rot-rt-{n}"}}"#
                    );
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = socket.write_all(resp.as_bytes()).await;
                });
            }
        });

        let meta = AuthMetadata {
            issuer: base.to_string(),
            authorization_endpoint: base.join("/auth").unwrap().to_string(),
            token_endpoint: base.join("/token").unwrap().to_string(),
            revocation_endpoint: None,
            registration_endpoint: None,
            account_management_uri: None,
        };
        let actor = ActorId(Uuid::new_v4());
        let make_sess = |dev: &str, at: &str, rt: &str| AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: format!("@{}:alkem.io", actor.0),
            device_id: DeviceId(dev.into()),
            access_token: at.into(),
            refresh_token: Some(rt.into()),
            expires_at_unix_secs: Some(1),
        };

        // Part 1: Deterministic barrier proving `late_401` arrives strictly AFTER
        // `shutdown_and_drain` acquires `admission` (zero `yield_now()`).
        let mgr = Arc::new(TokenManager::new(
            OidcClient::hardened().unwrap(),
            OidcConfig::default(),
            Arc::new(InMemorySecureStore::default()),
        ));
        let g1 = mgr
            .set_session_with_metadata(make_sess("dev-fence", "old-at", "rt-1"), Some(meta.clone()))
            .await
            .unwrap();
        let p1 = mgr.scoped_provider(g1);

        let p1_inflight = p1.clone();
        let inflight_call = tokio::spawn(async move { p1_inflight.access_token().await });
        req_started.notified().await;

        let (adm_tx, adm_rx) = oneshot::channel();
        mgr.inner.hooks.lock().unwrap().shutdown_admission = Some(adm_tx);
        let mgr_shut = mgr.clone();
        let shut_task = tokio::spawn(async move { mgr_shut.shutdown_and_drain().await });
        adm_rx.await.unwrap();

        // Spawn `late_401` ONLY AFTER `shutdown_and_drain` holds `admission`.
        let p1_late = p1.clone();
        let late_401 = tokio::spawn(async move { p1_late.refresh_rejected("rot-at-1").await });
        release.notify_waiters();

        shut_task.await.unwrap().unwrap();
        let _ = inflight_call.await.unwrap();
        assert!(matches!(
            late_401.await.unwrap(),
            Err(DomainError::Unavailable(_))
        ));
        assert_eq!(token_hits.load(Ordering::SeqCst), 1);

        // Part 2: `force_shutdown()` returns IMMEDIATELY even while a refresh HTTP call is stalled
        // indefinitely (never hanging macOS Quit Anyway).
        let mgr2 = Arc::new(TokenManager::new(
            OidcClient::hardened().unwrap(),
            OidcConfig::default(),
            Arc::new(InMemorySecureStore::default()),
        ));
        let g2 = mgr2
            .set_session_with_metadata(make_sess("dev-stall", "old-at-2", "rt-2"), Some(meta))
            .await
            .unwrap();
        let p2 = mgr2.scoped_provider(g2);
        let p2_stalled = p2.clone();
        let stalled_call = tokio::spawn(async move { p2_stalled.access_token().await });
        req_started.notified().await;

        tokio::time::timeout(std::time::Duration::from_millis(500), mgr2.force_shutdown())
            .await
            .expect("force_shutdown must return immediately even when OAuth refresh is stalled");
        assert!(matches!(
            stalled_call.await.unwrap(),
            Err(DomainError::Unavailable(_))
        ));
        assert!(matches!(
            p2.access_token().await,
            Err(DomainError::Unavailable(_))
        ));
    }
}
