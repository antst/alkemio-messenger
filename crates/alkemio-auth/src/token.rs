use std::collections::HashSet;
use std::sync::atomic::{AtomicU8, Ordering};
use std::sync::{Arc, Mutex as StdMutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use alkemio_domain::{AuthSession, DomainError, DomainResult};
use async_trait::async_trait;
use serde::{Deserialize, Serialize};
use tokio::sync::{Mutex, watch};
use url::Url;
use uuid::Uuid;

use crate::{AuthMetadata, InMemorySecureStore, OidcClient, OidcConfig, SecureStore};

const LEGACY_SESSION_KEY: &str = "amsg.auth.session.v1";
const LEGACY_SLOT_A_KEY: &str = "amsg.auth.session.a";
const LEGACY_SLOT_B_KEY: &str = "amsg.auth.session.b";
const SESSION_SLOT_KEY_PREFIX: &str = "amsg.auth.session.slot.";
const SESSION_HEAD_KEY: &str = "amsg.auth.session.head";
const REFRESH_LEEWAY_SECS: i64 = 60;

fn slot_key(id: Uuid) -> String {
    format!("{SESSION_SLOT_KEY_PREFIX}{id}")
}

/// Legacy Round 20 fixed-slot selector compatibility (`amsg.auth.session.a` / `.b`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
enum LegacySlot {
    A,
    B,
}

impl LegacySlot {
    fn key(self) -> &'static str {
        match self {
            Self::A => LEGACY_SLOT_A_KEY,
            Self::B => LEGACY_SLOT_B_KEY,
        }
    }
}

fn head_slot_key(slot: Option<LegacySlot>, id: Uuid) -> String {
    match slot {
        Some(legacy) => legacy.key().to_string(),
        None => slot_key(id),
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
enum Head {
    Empty,
    Active {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        slot: Option<LegacySlot>,
        id: Uuid,
    },
}

/// Process-wide single-writer lease preventing two live `TokenManager` instances from
/// concurrently sharing the same `SecureStore` (or native Keychain namespace), which would
/// risk double-spending single-use Hydra refresh tokens or clobbering selectors.
struct StoreWriterLease {
    key: String,
}

impl StoreWriterLease {
    fn acquire(store: &Arc<dyn SecureStore>) -> DomainResult<Self> {
        let key = store
            .writer_scope_id()
            .unwrap_or_else(|| format!("store-ptr:{:x}", Arc::as_ptr(store) as *const () as usize));
        let mut guard = active_writer_registry()
            .lock()
            .map_err(|_| DomainError::Storage("writer lease registry poisoned".into()))?;
        if !guard.insert(key.clone()) {
            return Err(DomainError::Unavailable(format!(
                "credential store ({key}) is already owned by another active session manager"
            )));
        }
        Ok(Self { key })
    }
}

impl Drop for StoreWriterLease {
    fn drop(&mut self) {
        release_writer_lease(&self.key);
    }
}

fn active_writer_registry() -> &'static StdMutex<HashSet<String>> {
    static ACTIVE_WRITERS: OnceLock<StdMutex<HashSet<String>>> = OnceLock::new();
    ACTIVE_WRITERS.get_or_init(|| StdMutex::new(HashSet::new()))
}

fn release_writer_lease(key: &str) {
    if let Ok(mut guard) = active_writer_registry().lock() {
        guard.remove(key);
    }
}

/// Exact rollback target for `SESSION_HEAD_KEY`, preserving the distinction between
/// an absent selector (which falls back to legacy v1) and an explicit `Head::Empty`.
#[derive(Debug, Clone, PartialEq, Eq)]
enum HeadTarget {
    Absent,
    Present(Head),
}

/// Self-contained persisted session record binding the session's deployment URLs and
/// OAuth `client_id` atomically inside a single `SecureStore` value.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct StoredSessionRecord {
    pub session: AuthSession,
    pub oauth_client_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct CredentialSlot {
    id: Uuid,
    record: StoredSessionRecord,
}

/// Error returned by [`TokenManager::replace_session_with_metadata_checked`] distinguishing
/// whether an uncertain selector failure may have already made the new credential restorable
/// on disk (in which case callers MUST retain its revocation handle until `TokenManager`
/// reconciles the selector and emits its `uncertain_slot_id`).
#[derive(Debug, Clone)]
pub struct ReplaceSessionError {
    pub error: DomainError,
    pub uncertain_slot_id: Option<Uuid>,
}

impl ReplaceSessionError {
    pub fn may_have_persisted(&self) -> bool {
        self.uncertain_slot_id.is_some()
    }
}

impl From<DomainError> for ReplaceSessionError {
    fn from(error: DomainError) -> Self {
        Self {
            error,
            uncertain_slot_id: None,
        }
    }
}

/// Atomic publication boundary coordinating `displace_session` publication vs lock-free
/// `force_shutdown()` ("Quit Anyway") via compare-and-exchange:
/// - `OPEN -> CLOSED`: force wins before publication; staged inactive slot stays invisible.
/// - `OPEN -> PUBLISHING`: publication irrevocably admitted to write `SESSION_HEAD_KEY`.
/// - `PUBLISHING -> CLOSING_AFTER_PUBLISH`: force arrived during publication; no further admission.
/// - `PUBLISHING -> OPEN` / `CLOSING_AFTER_PUBLISH -> CLOSED`: publication finished.
#[derive(Clone)]
struct PublishGate(Arc<AtomicU8>);

const PUBLISH_OPEN: u8 = 0;
const PUBLISH_ACTIVE: u8 = 1;
const PUBLISH_CLOSED: u8 = 2;
const PUBLISH_CLOSING_AFTER: u8 = 3;

impl PublishGate {
    fn new() -> Self {
        Self(Arc::new(AtomicU8::new(PUBLISH_OPEN)))
    }

    fn is_closed(&self) -> bool {
        matches!(
            self.0.load(Ordering::Acquire),
            PUBLISH_CLOSED | PUBLISH_CLOSING_AFTER
        )
    }

    fn claim_publish(&self) -> bool {
        self.0
            .compare_exchange(
                PUBLISH_OPEN,
                PUBLISH_ACTIVE,
                Ordering::AcqRel,
                Ordering::Acquire,
            )
            .is_ok()
    }

    fn finish_publish(&self) {
        if self
            .0
            .compare_exchange(
                PUBLISH_ACTIVE,
                PUBLISH_OPEN,
                Ordering::AcqRel,
                Ordering::Acquire,
            )
            .is_err()
        {
            let _ = self.0.compare_exchange(
                PUBLISH_CLOSING_AFTER,
                PUBLISH_CLOSED,
                Ordering::AcqRel,
                Ordering::Acquire,
            );
        }
    }

    fn force_close(&self) {
        loop {
            let cur = self.0.load(Ordering::Acquire);
            match cur {
                PUBLISH_OPEN => {
                    if self
                        .0
                        .compare_exchange(
                            PUBLISH_OPEN,
                            PUBLISH_CLOSED,
                            Ordering::AcqRel,
                            Ordering::Acquire,
                        )
                        .is_ok()
                    {
                        return;
                    }
                }
                PUBLISH_ACTIVE => {
                    if self
                        .0
                        .compare_exchange(
                            PUBLISH_ACTIVE,
                            PUBLISH_CLOSING_AFTER,
                            Ordering::AcqRel,
                            Ordering::Acquire,
                        )
                        .is_ok()
                    {
                        return;
                    }
                }
                _ => return,
            }
        }
    }

    fn commit_graceful_close(&self) {
        self.0.store(PUBLISH_CLOSED, Ordering::Release);
    }
}

struct PublishClaimGuard {
    gate: PublishGate,
}

impl Drop for PublishClaimGuard {
    fn drop(&mut self) {
        self.gate.finish_publish();
    }
}

/// Reads the authoritative persisted [`StoredSessionRecord`] from `store` without mutating
/// storage. Reads ONLY the slot selected by `amsg.auth.session.head` (never scanning inactive
/// slots), falling back to legacy `amsg.auth.session.v1` ONLY when `amsg.auth.session.head`
/// does not exist at all.
pub fn read_stored_session_record(
    store: &dyn SecureStore,
) -> DomainResult<Option<StoredSessionRecord>> {
    let (_, record, _) = read_head_and_record(store)?;
    Ok(record)
}

fn read_head_only(store: &dyn SecureStore) -> DomainResult<(Head, bool /* has_head_key */)> {
    match store.get(SESSION_HEAD_KEY)? {
        Some(raw) => {
            let head: Head = serde_json::from_str(&raw)
                .map_err(|e| DomainError::Storage(format!("corrupt session head: {e}")))?;
            Ok((head, true))
        }
        None => Ok((Head::Empty, false)),
    }
}

fn read_head_and_record(
    store: &dyn SecureStore,
) -> DomainResult<(Head, Option<StoredSessionRecord>, bool /* is_legacy */)> {
    let (head, has_head_key) = read_head_only(store)?;
    if has_head_key {
        match head {
            Head::Empty => Ok((Head::Empty, None, false)),
            Head::Active { slot, id } => {
                let key = head_slot_key(slot, id);
                let raw = store.get(&key)?.ok_or_else(|| {
                    DomainError::Storage(format!("selected credential slot {key} is missing"))
                })?;
                let slot_rec: CredentialSlot = serde_json::from_str(&raw)
                    .map_err(|e| DomainError::Storage(format!("corrupt credential slot: {e}")))?;
                if slot_rec.id != id {
                    return Err(DomainError::Storage(
                        "selected credential slot id mismatch".into(),
                    ));
                }
                Ok((Head::Active { slot, id }, Some(slot_rec.record), false))
            }
        }
    } else {
        match store.get(LEGACY_SESSION_KEY)? {
            Some(raw) => {
                let session: AuthSession = serde_json::from_str(&raw).map_err(|e| {
                    DomainError::Storage(format!("corrupt legacy saved session: {e}"))
                })?;
                Ok((
                    Head::Empty,
                    Some(StoredSessionRecord {
                        session,
                        oauth_client_id: String::new(),
                    }),
                    true,
                ))
            }
            None => Ok((Head::Empty, None, false)),
        }
    }
}

/// Abstraction shared by `alkemio-matrix` and `alkemio-graphql` so both protocol clients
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
    caller_tx: CallerRefreshTx,
    caller_rx: CallerRefreshRx,
    raw_rx: RawRefreshRx,
}

/// Isolated `TokenProvider` handed back by `TokenManager::take_session_for_logout` or
/// `replace_session_with_metadata` after local credentials are already updated/wiped.
/// Coalesces onto any already-in-flight refresh rotation (never double-spending a single-use
/// Hydra refresh token), then falls back to an ephemeral in-memory `TokenManager`.
pub struct LogoutTokenProvider {
    inflight: Mutex<Option<RawRefreshRx>>,
    ephemeral: Arc<TokenManager>,
    ephemeral_gen: u64,
}

impl LogoutTokenProvider {
    /// Returns the currently held access token without triggering a network refresh or
    /// waiting on a potentially stalled in-flight refresh.
    pub async fn current_access_token(&self) -> Option<String> {
        self.ephemeral
            .current_session()
            .await
            .map(|s| s.access_token)
    }

    /// Returns the latest `AuthSession` held by this logout provider, reflecting any
    /// adopted in-flight refresh or mid-logout OAuth token rotation.
    pub async fn current_session(&self) -> Option<AuthSession> {
        self.ephemeral.current_session().await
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
        let Some(ref rx) = *guard else {
            return Ok(None);
        };
        let raw_outcome = wait_raw_refresh(rx.clone()).await?;
        let adopted_access = match raw_outcome {
            RawRefreshOutcome::Rotated(creds) => {
                let mut st = self.ephemeral.inner.state.lock().await;
                if let Some(ref mut sess) = st.session {
                    sess.access_token = creds.access_token.clone();
                    sess.refresh_token = creds.refresh_token.clone();
                    sess.expires_at_unix_secs = creds.expires_at_unix_secs;
                }
                st.metadata = Some(creds.metadata);
                Some(creds.access_token)
            }
            RawRefreshOutcome::NotDispatched {
                refresh_token,
                metadata,
            } => {
                let mut st = self.ephemeral.inner.state.lock().await;
                if let Some(ref mut sess) = st.session {
                    sess.refresh_token = Some(refresh_token);
                }
                if let Some(meta) = metadata {
                    st.metadata = Some(meta);
                }
                None
            }
            RawRefreshOutcome::Failed(err) => {
                *guard = None;
                return Err(err);
            }
        };
        *guard = None;
        Ok(adopted_access)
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

/// Explicit persistence reconciliation state for `TokenState`.
#[derive(Debug, Clone, Default)]
enum Persistence {
    #[default]
    Clean,
    /// Active RAM `session` (in `active_slot_id`) has unpersisted mutations (e.g. rotated RT).
    SaveCurrent(DomainError),
    /// An uncertain `SESSION_HEAD_KEY` write failed; reconcile back to `target` (preserving
    /// absent selector vs explicit `Head::Empty`) and persist `st.session` if present before
    /// allowing another displacement or clean shutdown.
    RestoreHead {
        target: HeadTarget,
        attempted_head: Head,
        rejected_slot_id: Option<Uuid>,
        error: DomainError,
    },
}

impl Persistence {
    fn is_dirty(&self) -> bool {
        !matches!(self, Self::Clean)
    }

    fn is_restore_head(&self) -> bool {
        matches!(self, Self::RestoreHead { .. })
    }
}

#[derive(Default)]
struct TokenState {
    generation: u64,
    next_flight_id: u64,
    session: Option<AuthSession>,
    /// Unique publication ID selected by `SESSION_HEAD_KEY` for `session`.
    active_slot_id: Option<Uuid>,
    metadata: Option<AuthMetadata>,
    inflight_refresh: Option<InflightRefresh>,
    persistence: Persistence,
    /// Rejected staged slot IDs whose `RestoreHead` rollback has now succeeded on disk,
    /// confirming those credentials are no longer restorable so callers may safely revoke them.
    reconciled_rejected_slots: Vec<Uuid>,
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
    before_publish_claim: Option<(std::sync::mpsc::Sender<()>, std::sync::mpsc::Receiver<()>)>,
    after_publish_claim: Option<(std::sync::mpsc::Sender<()>, std::sync::mpsc::Receiver<()>)>,
}

struct TokenManagerInner {
    /// Outer admission fence acquired before `state` by foreground token acquisitions,
    /// session mutations, restores, and shutdown. Detached refresh tasks NEVER acquire
    /// `admission`, so shutdown can hold `admission` while draining an existing flight
    /// without deadlocking and while blocking any late foreground 401 from starting a new
    /// rotation.
    admission: Mutex<()>,
    /// Atomic publication/closure gate coordinating staged credential publication against
    /// strictly non-blocking `force_shutdown()` ("Quit Anyway").
    publish_gate: PublishGate,
    state: Arc<Mutex<TokenState>>,
    oidc: OidcClient,
    config: OidcConfig,
    store: Arc<dyn SecureStore>,
    /// Exclusive in-process writer lease for `store`, released automatically on `Drop`.
    _writer_lease: Option<StoreWriterLease>,
    #[cfg(test)]
    hooks: Arc<std::sync::Mutex<TestHooks>>,
}

/// Single-flight token manager enforcing at-most-once Hydra refresh-token submission,
/// single-writer store ownership, and UUID-keyed staged credential publication:
/// - **Single-writer store ownership**: [`TokenManager::new`] acquires an exclusive in-process
///   [`StoreWriterLease`] keyed by `SecureStore::writer_scope_id()` (or store pointer), paired
///   with OS `flock` locks in `MessengerEngine`, `alkemio-cli::ProfileLock`, and `KeychainSecureStore`.
/// - **UUID-keyed staged publication (`slot.<uuid>` / `head`)**: logins and account switches write
///   self-contained [`StoredSessionRecord`]s into a fresh UUID key, claim publication via
///   [`PublishGate`] CAS, and flip `head` atomically. Forced termination before publication
///   leaves staged credentials invisible on disk.
/// - **In-place write-ahead invalidation**: before any `POST /oauth2/token` refresh is sent,
///   the single-use `refresh_token` is durably erased (`None`) in the active slot in place
///   (keeping its slot ID and `head` untouched). If WAL write fails, zero HTTP requests fire.
/// - **Blocking-pool isolation**: every synchronous `SecureStore` call runs inside
///   `spawn_blocking` while holding `OwnedMutexGuard<TokenState>` so Tokio timers stay
///   responsive even if OS Keychain blocks, while `force_shutdown()` stays lock-free.
pub struct TokenManager {
    inner: Arc<TokenManagerInner>,
}

impl TokenManager {
    pub fn new(
        oidc: OidcClient,
        config: OidcConfig,
        store: Arc<dyn SecureStore>,
    ) -> DomainResult<Self> {
        let writer_lease = StoreWriterLease::acquire(&store)?;
        Ok(Self {
            inner: Arc::new(TokenManagerInner {
                admission: Mutex::new(()),
                publish_gate: PublishGate::new(),
                state: Arc::new(Mutex::new(TokenState::default())),
                oidc,
                config,
                store,
                _writer_lease: Some(writer_lease),
                #[cfg(test)]
                hooks: Arc::new(std::sync::Mutex::new(TestHooks::default())),
            }),
        })
    }

    fn new_ephemeral(
        oidc: OidcClient,
        config: OidcConfig,
        session: AuthSession,
        metadata: Option<AuthMetadata>,
    ) -> (Self, u64) {
        let slot_id = Uuid::new_v4();
        let store: Arc<dyn SecureStore> = Arc::new(InMemorySecureStore::default());
        let record = StoredSessionRecord {
            session: session.clone(),
            oauth_client_id: config.client_id.clone(),
        };
        if let Ok(slot_raw) = serde_json::to_string(&CredentialSlot {
            id: slot_id,
            record,
        }) {
            let _ = store.set(&slot_key(slot_id), &slot_raw);
        }
        if let Ok(head_raw) = serde_json::to_string(&Head::Active {
            slot: None,
            id: slot_id,
        }) {
            let _ = store.set(SESSION_HEAD_KEY, &head_raw);
        }
        let initial = TokenState {
            generation: 1,
            session: Some(session),
            active_slot_id: Some(slot_id),
            metadata,
            ..TokenState::default()
        };
        (
            Self {
                inner: Arc::new(TokenManagerInner {
                    admission: Mutex::new(()),
                    publish_gate: PublishGate::new(),
                    state: Arc::new(Mutex::new(initial)),
                    oidc,
                    config,
                    store,
                    _writer_lease: None,
                    #[cfg(test)]
                    hooks: Arc::new(std::sync::Mutex::new(TestHooks::default())),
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

    pub async fn replace_session_with_metadata(
        &self,
        session: AuthSession,
        metadata: Option<AuthMetadata>,
    ) -> DomainResult<(u64, Option<(AuthSession, Arc<LogoutTokenProvider>)>)> {
        self.replace_session_with_metadata_checked(session, metadata)
            .await
            .map_err(|e| e.error)
    }

    /// Like [`Self::replace_session_with_metadata`], returning [`ReplaceSessionError`] so
    /// login callers know whether an uncertain selector error may have already made the
    /// incoming credential restorable (preventing accidental revocation of a live session).
    pub async fn replace_session_with_metadata_checked(
        &self,
        session: AuthSession,
        metadata: Option<AuthMetadata>,
    ) -> Result<(u64, Option<(AuthSession, Arc<LogoutTokenProvider>)>), ReplaceSessionError> {
        self.displace_session(Some((session, metadata)), "session switched")
            .await
    }

    /// Atomically publishes `Head::Empty` to `SecureStore`, clears memory under
    /// `admission -> state`, advances generation, wakes superseded waiters, and returns an
    /// isolated `LogoutTokenProvider` for remote logout/push cleanup.
    pub async fn take_session_for_logout(
        &self,
    ) -> DomainResult<Option<(AuthSession, Arc<LogoutTokenProvider>)>> {
        let (_, displaced) = self
            .displace_session(None, "session logged out")
            .await
            .map_err(|e| e.error)?;
        Ok(displaced)
    }

    pub async fn clear_session(&self) -> DomainResult<()> {
        let _ = self.take_session_for_logout().await?;
        Ok(())
    }

    /// Clears the active session from RAM and `SecureStore` ONLY if the manager's current
    /// generation still equals `expected_gen`. Returns `Ok(true)` if cleared, `Ok(false)` if
    /// another login/logout already superseded `expected_gen`.
    pub async fn clear_session_if_generation(&self, expected_gen: u64) -> DomainResult<bool> {
        match self
            .displace_session_inner(None, "session expired", Some(expected_gen))
            .await
        {
            Ok((_, displaced)) => Ok(displaced.is_some()),
            Err(err) => Err(err.error),
        }
    }

    async fn displace_session(
        &self,
        replacement: Option<(AuthSession, Option<AuthMetadata>)>,
        cancel_reason: &str,
    ) -> Result<(u64, Option<(AuthSession, Arc<LogoutTokenProvider>)>), ReplaceSessionError> {
        self.displace_session_inner(replacement, cancel_reason, None)
            .await
    }

    async fn displace_session_inner(
        &self,
        replacement: Option<(AuthSession, Option<AuthMetadata>)>,
        cancel_reason: &str,
        expected_gen: Option<u64>,
    ) -> Result<(u64, Option<(AuthSession, Arc<LogoutTokenProvider>)>), ReplaceSessionError> {
        let (new_gen, prev_session, prev_meta, inflight_raw) = {
            let _admission = self.inner.admission.lock().await;
            if self.inner.publish_gate.is_closed() {
                return Err(DomainError::Unavailable("token manager is shut down".into()).into());
            }
            let reason = cancel_reason.to_string();
            let publish_gate = self.inner.publish_gate.clone();
            let client_id = self.inner.config.client_id.clone();
            #[cfg(test)]
            let hooks = self.inner.hooks.clone();
            run_store_op_holding_state_custom(self.inner.clone(), move |st, store| {
                if st.closed || publish_gate.is_closed() {
                    return Err(
                        DomainError::Unavailable("token manager is shut down".into()).into(),
                    );
                }
                if let Some(g) = expected_gen
                    && st.generation != g
                {
                    return Ok((st.generation, None, None, None));
                }
                // Resolve any outstanding `RestoreHead` rollback BEFORE mutating storage.
                if st.persistence.is_restore_head() {
                    reconcile_persistence_in_state(store, st, &client_id)?;
                }
                // Fail BEFORE any write/delete if the current selector cannot be read.
                let (current_head, has_head_key) = read_head_only(store)?;
                let previous_target = if has_head_key {
                    HeadTarget::Present(current_head.clone())
                } else {
                    HeadTarget::Absent
                };

                match replacement {
                    Some((new_sess, new_meta)) => {
                        // Stage into a fresh UUID-keyed slot so concurrent managers sharing
                        // a Keychain can NEVER collide on a staging key or mismatch `head.id`.
                        let next_id = Uuid::new_v4();
                        let next_key = slot_key(next_id);
                        let slot_payload = CredentialSlot {
                            id: next_id,
                            record: StoredSessionRecord {
                                session: new_sess.clone(),
                                oauth_client_id: client_id.clone(),
                            },
                        };
                        let slot_raw = serde_json::to_string(&slot_payload).map_err(|e| {
                            DomainError::Storage(format!("serialize credential slot: {e}"))
                        })?;
                        // Step 2: Stage credentials into the unique unreferenced slot. `head`
                        // is untouched, so any failure or forced shutdown here leaves staged
                        // credentials invisible to restore.
                        store.set(&next_key, &slot_raw)?;

                        #[cfg(test)]
                        {
                            let hook = hooks.lock().unwrap().before_publish_claim.take();
                            if let Some((arrived, resume)) = hook {
                                let _ = arrived.send(());
                                let _ = resume.recv();
                            }
                        }

                        // Step 3: Atomically claim permission to publish via CAS.
                        if !publish_gate.claim_publish() {
                            let _ = store.delete(&next_key);
                            return Err(DomainError::Unavailable(
                                "token manager shut down before credential publication".into(),
                            )
                            .into());
                        }
                        let _claim_guard = PublishClaimGuard {
                            gate: publish_gate.clone(),
                        };

                        #[cfg(test)]
                        {
                            let hook = hooks.lock().unwrap().after_publish_claim.take();
                            if let Some((arrived, resume)) = hook {
                                let _ = arrived.send(());
                                let _ = resume.recv();
                            }
                        }

                        // Step 4: Publish new selector atomically.
                        let new_head = Head::Active {
                            slot: None,
                            id: next_id,
                        };
                        let new_head_raw = serde_json::to_string(&new_head).map_err(|e| {
                            DomainError::Storage(format!("serialize session head: {e}"))
                        })?;
                        if let Err(err) = store.set(SESSION_HEAD_KEY, &new_head_raw) {
                            // Resolve uncertain selector write before declaring failure so
                            // we never revoke a credential that is now restorable on disk.
                            let outcome = resolve_uncertain_head_write(
                                store,
                                st,
                                &previous_target,
                                &new_head,
                                Some(next_id),
                                err,
                            );
                            return Err(outcome);
                        }

                        // Step 5: Publish RAM state (even if `force_shutdown` raced into
                        // `CLOSING_AFTER_PUBLISH` during step 4, the irrevocable commit
                        // boundary already passed, so RAM matches disk and caller disarms
                        // revocation).
                        st.generation += 1;
                        let g = st.generation;
                        let prev = st.session.replace(new_sess);
                        let prev_slot = st.active_slot_id.replace(next_id);
                        let prev_meta = std::mem::replace(&mut st.metadata, new_meta);
                        st.persistence = Persistence::Clean;
                        if publish_gate.is_closed() {
                            st.closed = true;
                        }
                        let raw_rx = st.inflight_refresh.take().map(|old| {
                            let _ = old
                                .caller_tx
                                .send(Some(Err(DomainError::Unauthenticated(reason))));
                            old.raw_rx
                        });

                        // Step 6: Best-effort cleanup of ONLY the previously superseded slot
                        // and any legacy v1/Round-20 key.
                        if let Head::Active {
                            slot: old_slot,
                            id: old_id,
                        } = current_head
                            && (old_slot.is_some() || old_id != next_id)
                        {
                            let _ = store.delete(&head_slot_key(old_slot, old_id));
                        }
                        if let Some(old_id) = prev_slot
                            && old_id != next_id
                        {
                            let _ = store.delete(&slot_key(old_id));
                        }
                        let _ = store.delete(LEGACY_SESSION_KEY);
                        Ok((g, prev, prev_meta, raw_rx))
                    }
                    None => {
                        // Store-boundary ownership guard: never clear or delete a newer
                        // selector that does not match this manager's active session.
                        if let (Some(my_id), Head::Active { id: disk_id, .. }) =
                            (st.active_slot_id, &current_head)
                            && *disk_id != my_id
                        {
                            return Err(DomainError::Storage(
                                "stored session selector was modified externally".into(),
                            )
                            .into());
                        }
                        let empty_raw = serde_json::to_string(&Head::Empty).map_err(|e| {
                            DomainError::Storage(format!("serialize empty head: {e}"))
                        })?;
                        if let Err(err) = store.set(SESSION_HEAD_KEY, &empty_raw) {
                            let outcome = resolve_uncertain_head_write(
                                store,
                                st,
                                &previous_target,
                                &Head::Empty,
                                None,
                                err,
                            );
                            return Err(outcome);
                        }
                        st.generation += 1;
                        let g = st.generation;
                        let prev = st.session.take();
                        let prev_slot = st.active_slot_id.take();
                        let prev_meta = st.metadata.take();
                        st.persistence = Persistence::Clean;
                        let raw_rx = st.inflight_refresh.take().map(|old| {
                            let _ = old
                                .caller_tx
                                .send(Some(Err(DomainError::Unauthenticated(reason))));
                            old.raw_rx
                        });
                        if let Head::Active {
                            slot: old_slot,
                            id: old_id,
                        } = current_head
                        {
                            let _ = store.delete(&head_slot_key(old_slot, old_id));
                        }
                        if let Some(old_id) = prev_slot {
                            let _ = store.delete(&slot_key(old_id));
                        }
                        let _ = store.delete(LEGACY_SESSION_KEY);
                        Ok((g, prev, prev_meta, raw_rx))
                    }
                }
            })
            .await?
        };

        let Some(prev) = prev_session else {
            return Ok((new_gen, None));
        };

        let mut ephemeral_session = prev.clone();
        if inflight_raw.is_some() {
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

    pub fn scoped_provider(self: &Arc<Self>, generation: u64) -> Arc<dyn TokenProvider> {
        Arc::new(ScopedTokenProvider {
            manager: self.clone(),
            generation,
        })
    }

    /// Reads the currently persisted `AuthSession` from `SecureStore` without activating it.
    pub fn read_stored_session(&self) -> DomainResult<Option<AuthSession>> {
        Ok(read_stored_session_record(&*self.inner.store)?.map(|r| r.session))
    }

    /// Cold-start-only restore from `SecureStore` (routed through the blocking pool).
    /// Validates `oauth_client_id` for v2 records and migrates validated legacy v1 records
    /// into Slot A + `Head::Active`. Never overwrites an active or dirty in-memory session.
    pub async fn restore_session(&self) -> DomainResult<Option<(AuthSession, u64)>> {
        let _admission = self.inner.admission.lock().await;
        if self.inner.publish_gate.is_closed() {
            return Err(DomainError::Unavailable(
                "token manager is shut down".into(),
            ));
        }
        let publish_gate = self.inner.publish_gate.clone();
        let expected_client_id = self.inner.config.client_id.clone();
        run_store_op_holding_state(self.inner.clone(), move |st, store| {
            if st.closed || publish_gate.is_closed() {
                return Err(DomainError::Unavailable(
                    "token manager is shut down".into(),
                ));
            }
            if let Some(ref active) = st.session {
                return Ok(Some((active.clone(), st.generation)));
            }
            if st.persistence.is_dirty() {
                reconcile_persistence_in_state(store, st, &expected_client_id)?;
            }
            let (head, record_opt, is_legacy) = read_head_and_record(store)?;
            let Some(record) = record_opt else {
                return Ok(None);
            };
            if !record.oauth_client_id.is_empty() && record.oauth_client_id != expected_client_id {
                return Err(DomainError::InvalidConfig(format!(
                    "saved session belongs to OAuth client {}, expected {}",
                    record.oauth_client_id, expected_client_id
                )));
            }
            let slot_id = match (head, is_legacy) {
                (Head::Active { slot: None, id }, false) => id,
                (
                    Head::Active {
                        slot: Some(legacy_slot),
                        ..
                    },
                    false,
                ) => {
                    let client_id = if record.oauth_client_id.is_empty() {
                        expected_client_id.as_str()
                    } else {
                        record.oauth_client_id.as_str()
                    };
                    migrate_to_uuid_slot(
                        store,
                        &record.session,
                        client_id,
                        Some(legacy_slot.key()),
                    )?
                }
                (_, true) => migrate_to_uuid_slot(
                    store,
                    &record.session,
                    &expected_client_id,
                    Some(LEGACY_SESSION_KEY),
                )?,
                _ => {
                    return Err(DomainError::Storage(
                        "inconsistent credential head state".into(),
                    ));
                }
            };
            st.generation += 1;
            st.session = Some(record.session.clone());
            st.active_slot_id = Some(slot_id);
            st.metadata = None;
            st.persistence = Persistence::Clean;
            Ok(Some((record.session, st.generation)))
        })
        .await
    }

    /// Cold-start-only restore verifying all 6 identity/deployment fields + `oauth_client_id`
    /// against `expected` (routed through the blocking pool).
    pub async fn restore_matching_session(
        &self,
        expected: &AuthSession,
    ) -> DomainResult<(AuthSession, u64)> {
        let _admission = self.inner.admission.lock().await;
        if self.inner.publish_gate.is_closed() {
            return Err(DomainError::Unavailable(
                "token manager is shut down".into(),
            ));
        }
        let expected = expected.clone();
        let publish_gate = self.inner.publish_gate.clone();
        let expected_client_id = self.inner.config.client_id.clone();
        run_store_op_holding_state(self.inner.clone(), move |st, store| {
            if st.closed || publish_gate.is_closed() {
                return Err(DomainError::Unavailable(
                    "token manager is shut down".into(),
                ));
            }
            if let Some(ref active) = st.session {
                if !session_identity_matches(active, &expected) {
                    return Err(DomainError::Unauthenticated(
                        "active session identity differs from restore target".into(),
                    ));
                }
                return Ok((active.clone(), st.generation));
            }
            if st.persistence.is_dirty() {
                reconcile_persistence_in_state(store, st, &expected_client_id)?;
            }
            let (head, record_opt, is_legacy) = read_head_and_record(store)?;
            let Some(record) = record_opt else {
                return Err(DomainError::Unauthenticated(
                    "stored session cleared".into(),
                ));
            };
            if !record.oauth_client_id.is_empty() && record.oauth_client_id != expected_client_id {
                return Err(DomainError::InvalidConfig(format!(
                    "saved session belongs to OAuth client {}, expected {}",
                    record.oauth_client_id, expected_client_id
                )));
            }
            if !session_identity_matches(&record.session, &expected) {
                return Err(DomainError::Unauthenticated(
                    "stored session identity changed during restore".into(),
                ));
            }
            let slot_id = match (head, is_legacy) {
                (Head::Active { slot: None, id }, false) => id,
                (
                    Head::Active {
                        slot: Some(legacy_slot),
                        ..
                    },
                    false,
                ) => {
                    let client_id = if record.oauth_client_id.is_empty() {
                        expected_client_id.as_str()
                    } else {
                        record.oauth_client_id.as_str()
                    };
                    migrate_to_uuid_slot(
                        store,
                        &record.session,
                        client_id,
                        Some(legacy_slot.key()),
                    )?
                }
                (_, true) => migrate_to_uuid_slot(
                    store,
                    &record.session,
                    &expected_client_id,
                    Some(LEGACY_SESSION_KEY),
                )?,
                _ => {
                    return Err(DomainError::Storage(
                        "inconsistent credential head state".into(),
                    ));
                }
            };
            st.generation += 1;
            st.session = Some(record.session.clone());
            st.active_slot_id = Some(slot_id);
            st.metadata = None;
            st.persistence = Persistence::Clean;
            Ok((record.session, st.generation))
        })
        .await
    }

    pub async fn current_session(&self) -> Option<AuthSession> {
        self.inner.state.lock().await.session.clone()
    }

    /// Drains any rejected staged slot IDs whose deferred `RestoreHead` rollback has now
    /// succeeded on disk, confirming those credentials are no longer restorable and may
    /// safely be revoked remotely.
    pub async fn take_reconciled_rejected_slots(&self) -> Vec<Uuid> {
        let mut st = self.inner.state.lock().await;
        std::mem::take(&mut st.reconciled_rejected_slots)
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

    /// Forces a refresh on the currently active session without reinstalling any old
    /// snapshot. Validates `!closed && generation == expected_gen` under `state` before
    /// cloning the refreshed `AuthSession`.
    pub async fn force_refresh_current(&self) -> DomainResult<AuthSession> {
        if self.inner.publish_gate.is_closed() {
            return Err(DomainError::Unavailable(
                "token manager is shut down".into(),
            ));
        }
        let (expected_gen, current_bearer) = {
            let st = self.inner.state.lock().await;
            if st.closed || self.inner.publish_gate.is_closed() {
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
        if st.closed || self.inner.publish_gate.is_closed() {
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

    async fn acquire_token_inner(
        &self,
        expected_gen: u64,
        rejected_token: Option<&str>,
    ) -> DomainResult<String> {
        let rx = {
            let _admission = self.inner.admission.lock().await;
            if self.inner.publish_gate.is_closed() {
                return Err(DomainError::Unavailable(
                    "token manager is shut down".into(),
                ));
            }
            let needs_dirty_retry = {
                let st = self.inner.state.lock().await;
                !st.closed && st.generation == expected_gen && st.persistence.is_dirty()
            };
            if needs_dirty_retry {
                let client_id = self.inner.config.client_id.clone();
                let _ = run_store_op_holding_state(self.inner.clone(), move |st, store| {
                    if !st.closed && st.generation == expected_gen && st.persistence.is_dirty() {
                        let _ = reconcile_persistence_in_state(store, st, &client_id);
                    }
                    Ok(())
                })
                .await;
            }
            let mut st = self.inner.state.lock().await;
            if st.closed || self.inner.publish_gate.is_closed() {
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
                    // Guard guarantees that even an unexpected panic or blocking-pool exit
                    // clears `inflight_refresh` and notifies all waiters so callers never hang.
                    let mut guard = FlightCleanupGuard {
                        inner: inner.clone(),
                        expected_gen,
                        flight_id,
                        caller_tx: Some(caller_tx),
                        raw_tx: Some(raw_tx),
                    };
                    let (caller_outcome, raw_outcome) = run_detached_refresh(
                        inner,
                        expected_gen,
                        flight_id,
                        homeserver_url,
                        bound_metadata,
                        refresh_token,
                    )
                    .await;
                    guard.complete(caller_outcome, raw_outcome);
                });
                caller_rx
            }
        };

        let _ = wait_caller_refresh(rx).await?;

        if self.inner.publish_gate.is_closed() {
            return Err(DomainError::Unavailable(
                "token manager is shut down".into(),
            ));
        }
        let st = self.inner.state.lock().await;
        if st.closed || self.inner.publish_gate.is_closed() {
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

    pub async fn drain_inflight_refresh(&self) -> DomainResult<()> {
        self.drain_inner(false).await
    }

    pub async fn shutdown_and_drain(&self) -> DomainResult<()> {
        self.drain_inner(true).await
    }

    /// Strictly lock-free forced terminal shutdown ("Quit Anyway"): advances [`PublishGate`]
    /// via CAS (`OPEN -> CLOSED`, `PUBLISHING -> CLOSING_AFTER_PUBLISH`), never blocks on
    /// `admission`, `state`, a stalled refresh, or a wedged Keychain write, and best-effort
    /// wakes any waiters if `state` is uncontended.
    pub async fn force_shutdown(&self) {
        self.inner.publish_gate.force_close();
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
        if self.inner.publish_gate.is_closed() {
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
        // Step 1: Flush dirty persistence on `spawn_blocking` WITHOUT closing, so a timed-out
        // quit never closes `TokenManager` behind a cancelled quit.
        let needs_flush = {
            let st = self.inner.state.lock().await;
            if st.closed || self.inner.publish_gate.is_closed() {
                return Ok(());
            }
            st.persistence.is_dirty()
        };
        if needs_flush {
            let publish_gate = self.inner.publish_gate.clone();
            let client_id = self.inner.config.client_id.clone();
            run_store_op_holding_state(self.inner.clone(), move |st, store| {
                if st.closed || publish_gate.is_closed() {
                    st.closed = true;
                    return Ok(());
                }
                if st.persistence.is_dirty() {
                    reconcile_persistence_in_state(store, st, &client_id)?;
                }
                Ok(())
            })
            .await?;
        }
        // Step 2: Only the live (un-cancelled) shutdown caller commits terminal closure while
        // still holding `_admission`.
        if close_on_commit {
            let mut st = self.inner.state.lock().await;
            if st.closed || self.inner.publish_gate.is_closed() {
                st.closed = true;
                return Ok(());
            }
            match &st.persistence {
                Persistence::Clean => {}
                Persistence::SaveCurrent(err) | Persistence::RestoreHead { error: err, .. } => {
                    return Err(err.clone());
                }
            }
            st.closed = true;
            st.inflight_refresh = None;
            self.inner.publish_gate.commit_graceful_close();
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

struct FlightCleanupGuard {
    inner: Arc<TokenManagerInner>,
    expected_gen: u64,
    flight_id: u64,
    caller_tx: Option<CallerRefreshTx>,
    raw_tx: Option<watch::Sender<Option<RawRefreshOutcome>>>,
}

impl FlightCleanupGuard {
    fn complete(&mut self, caller_outcome: DomainResult<String>, raw_outcome: RawRefreshOutcome) {
        if let Some(raw_tx) = self.raw_tx.take() {
            let _ = raw_tx.send(Some(raw_outcome));
        }
        if let Some(caller_tx) = self.caller_tx.take() {
            let _ = caller_tx.send(Some(caller_outcome));
        }
    }
}

impl Drop for FlightCleanupGuard {
    fn drop(&mut self) {
        if self.caller_tx.is_some() || self.raw_tx.is_some() {
            let err = DomainError::Storage("refresh task terminated unexpectedly".into());
            let inner = self.inner.clone();
            let expected_gen = self.expected_gen;
            let flight_id = self.flight_id;
            let raw_tx = self.raw_tx.take();
            let caller_tx = self.caller_tx.take();
            if let Ok(handle) = tokio::runtime::Handle::try_current() {
                handle.spawn(async move {
                    let mut st = inner.state.lock().await;
                    if st.generation == expected_gen
                        && st.inflight_refresh.as_ref().map(|f| f.flight_id) == Some(flight_id)
                    {
                        st.inflight_refresh = None;
                    }
                    drop(st);
                    if let Some(tx) = raw_tx {
                        let _ = tx.send(Some(RawRefreshOutcome::Failed(err.clone())));
                    }
                    if let Some(tx) = caller_tx {
                        let _ = tx.send(Some(Err(err)));
                    }
                });
            } else {
                if let Some(tx) = raw_tx {
                    let _ = tx.send(Some(RawRefreshOutcome::Failed(err.clone())));
                }
                if let Some(tx) = caller_tx {
                    let _ = tx.send(Some(Err(err)));
                }
            }
        }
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

/// Runs a synchronous `SecureStore` operation inside `spawn_blocking` while retaining BOTH
/// `OwnedMutexGuard<TokenState>` AND `Arc<TokenManagerInner>` (including `_writer_lease`),
/// so cancelling the caller and dropping the last `TokenManager` handle can NEVER release the
/// writer lease while a blocked Keychain write or rollback is still executing.
async fn run_store_op_holding_state<R, F>(inner: Arc<TokenManagerInner>, op: F) -> DomainResult<R>
where
    R: Send + 'static,
    F: FnOnce(&mut TokenState, &dyn SecureStore) -> DomainResult<R> + Send + 'static,
{
    let mut guard = inner.state.clone().lock_owned().await;
    tokio::task::spawn_blocking(move || op(&mut guard, &*inner.store))
        .await
        .map_err(|e| DomainError::Storage(format!("secure store worker panicked: {e}")))?
}

async fn run_store_op_holding_state_custom<R, E, F>(
    inner: Arc<TokenManagerInner>,
    op: F,
) -> Result<R, E>
where
    R: Send + 'static,
    E: From<DomainError> + Send + 'static,
    F: FnOnce(&mut TokenState, &dyn SecureStore) -> Result<R, E> + Send + 'static,
{
    let mut guard = inner.state.clone().lock_owned().await;
    tokio::task::spawn_blocking(move || op(&mut guard, &*inner.store))
        .await
        .map_err(|e| {
            E::from(DomainError::Storage(format!(
                "secure store worker panicked: {e}"
            )))
        })?
}

fn write_active_slot_in_state(
    store: &dyn SecureStore,
    st: &mut TokenState,
    client_id: &str,
) -> DomainResult<()> {
    let Some(ref session) = st.session else {
        return Err(DomainError::Storage(
            "SaveCurrent requires an active RAM session".into(),
        ));
    };
    let Some(slot_id) = st.active_slot_id else {
        return Err(DomainError::Storage(
            "active RAM session missing credential slot binding".into(),
        ));
    };
    let serialized = serde_json::to_string(&CredentialSlot {
        id: slot_id,
        record: StoredSessionRecord {
            session: session.clone(),
            oauth_client_id: client_id.to_string(),
        },
    })
    .map_err(|e| DomainError::Storage(format!("serialize credential slot: {e}")))?;
    if let Err(err) = store.set(&slot_key(slot_id), &serialized) {
        if !st.persistence.is_restore_head() {
            st.persistence = Persistence::SaveCurrent(err.clone());
        }
        return Err(err);
    }
    if !st.persistence.is_restore_head() {
        st.persistence = Persistence::Clean;
    }
    Ok(())
}

fn restore_head_target(store: &dyn SecureStore, target: &HeadTarget) -> DomainResult<()> {
    match target {
        HeadTarget::Absent => store.delete(SESSION_HEAD_KEY),
        HeadTarget::Present(head) => {
            let head_raw = serde_json::to_string(head)
                .map_err(|e| DomainError::Storage(format!("serialize head rollback: {e}")))?;
            store.set(SESSION_HEAD_KEY, &head_raw)
        }
    }
}

fn reconcile_persistence_in_state(
    store: &dyn SecureStore,
    st: &mut TokenState,
    client_id: &str,
) -> DomainResult<()> {
    match st.persistence.clone() {
        Persistence::Clean => Ok(()),
        Persistence::SaveCurrent(_) => write_active_slot_in_state(store, st, client_id),
        Persistence::RestoreHead {
            target,
            attempted_head,
            rejected_slot_id,
            ..
        } => {
            // Store-boundary ownership guard: verify `head` has not been superseded by
            // another external writer before restoring `target`.
            let (observed_head, observed_has_key) = read_head_only(store)?;
            let observed_target = if observed_has_key {
                HeadTarget::Present(observed_head)
            } else {
                HeadTarget::Absent
            };
            let attempted_target = HeadTarget::Present(attempted_head.clone());
            if observed_target != attempted_target && observed_target != target {
                let err = DomainError::Storage(
                    "stored session selector was modified externally before rollback".into(),
                );
                st.persistence = Persistence::RestoreHead {
                    target,
                    attempted_head,
                    rejected_slot_id,
                    error: err.clone(),
                };
                return Err(err);
            }
            if let Err(err) = restore_head_target(store, &target) {
                st.persistence = Persistence::RestoreHead {
                    target,
                    attempted_head,
                    rejected_slot_id,
                    error: err.clone(),
                };
                return Err(err);
            }
            if let Some(rej_id) = rejected_slot_id {
                let _ = store.delete(&slot_key(rej_id));
                st.reconciled_rejected_slots.push(rej_id);
            }
            st.persistence = Persistence::Clean;
            if st.session.is_some() {
                write_active_slot_in_state(store, st, client_id)?;
            }
            Ok(())
        }
    }
}

fn resolve_uncertain_head_write(
    store: &dyn SecureStore,
    st: &mut TokenState,
    previous_target: &HeadTarget,
    attempted_head: &Head,
    rejected_slot_id: Option<Uuid>,
    err: DomainError,
) -> ReplaceSessionError {
    let attempted_target = HeadTarget::Present(attempted_head.clone());
    match read_head_only(store) {
        Ok((observed_head, observed_has_key)) => {
            let observed_target = if observed_has_key {
                HeadTarget::Present(observed_head)
            } else {
                HeadTarget::Absent
            };
            if observed_target != attempted_target {
                // Our attempted selector is NOT selected on disk (either unchanged or
                // superseded by a concurrent writer); clean up our staged slot and allow revoke.
                if let Some(id) = rejected_slot_id {
                    let _ = store.delete(&slot_key(id));
                }
                return ReplaceSessionError {
                    error: err,
                    uncertain_slot_id: None,
                };
            }
            if *previous_target == attempted_target {
                return ReplaceSessionError {
                    error: err,
                    uncertain_slot_id: None,
                };
            }
            // Our write mutated `SESSION_HEAD_KEY` on disk! Restore `previous_target`.
            if restore_head_target(store, previous_target).is_ok() {
                if let Some(id) = rejected_slot_id {
                    let _ = store.delete(&slot_key(id));
                }
                ReplaceSessionError {
                    error: err,
                    uncertain_slot_id: None,
                }
            } else {
                // Rollback also failed: `attempted_head` may still be selected on disk!
                st.persistence = Persistence::RestoreHead {
                    target: previous_target.clone(),
                    attempted_head: attempted_head.clone(),
                    rejected_slot_id,
                    error: err.clone(),
                };
                ReplaceSessionError {
                    error: err,
                    uncertain_slot_id: rejected_slot_id,
                }
            }
        }
        Err(_) => {
            // Cannot read selector to resolve whether `attempted_head` became visible.
            st.persistence = Persistence::RestoreHead {
                target: previous_target.clone(),
                attempted_head: attempted_head.clone(),
                rejected_slot_id,
                error: err.clone(),
            };
            ReplaceSessionError {
                error: err,
                uncertain_slot_id: rejected_slot_id,
            }
        }
    }
}

fn migrate_to_uuid_slot(
    store: &dyn SecureStore,
    session: &AuthSession,
    client_id: &str,
    cleanup_legacy_key: Option<&str>,
) -> DomainResult<Uuid> {
    let slot_id = Uuid::new_v4();
    let slot_raw = serde_json::to_string(&CredentialSlot {
        id: slot_id,
        record: StoredSessionRecord {
            session: session.clone(),
            oauth_client_id: client_id.to_string(),
        },
    })
    .map_err(|e| DomainError::Storage(format!("serialize migrated slot: {e}")))?;
    store.set(&slot_key(slot_id), &slot_raw)?;
    let head_raw = serde_json::to_string(&Head::Active {
        slot: None,
        id: slot_id,
    })
    .map_err(|e| DomainError::Storage(format!("serialize migrated head: {e}")))?;
    store.set(SESSION_HEAD_KEY, &head_raw)?;
    if let Some(old_key) = cleanup_legacy_key {
        let _ = store.delete(old_key);
    }
    Ok(slot_id)
}

async fn run_detached_refresh(
    inner: Arc<TokenManagerInner>,
    expected_gen: u64,
    flight_id: u64,
    homeserver_url: Url,
    bound_metadata: Option<AuthMetadata>,
    original_refresh_token: String,
) -> (DomainResult<String>, RawRefreshOutcome) {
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

    // Step C: In-place write-ahead invalidation in the active slot (keeps `head` untouched).
    let meta_for_wal = metadata.clone();
    let orig_rt_for_wal = original_refresh_token.clone();
    let publish_gate_wal = inner.publish_gate.clone();
    let client_id_wal = inner.config.client_id.clone();
    let wal_step = run_store_op_holding_state(inner.clone(), move |st, store| {
        if st.closed || publish_gate_wal.is_closed() {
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
        let (Some(mut erased), Some(slot_id)) = (st.session.clone(), st.active_slot_id) else {
            st.inflight_refresh = None;
            let err = DomainError::Unauthenticated("no active session".into());
            return Ok(Err((err.clone(), RawRefreshOutcome::Failed(err))));
        };
        let Some(rt) = erased.refresh_token.take() else {
            st.inflight_refresh = None;
            let err = DomainError::Unauthenticated("session has no refresh token".into());
            return Ok(Err((err.clone(), RawRefreshOutcome::Failed(err))));
        };
        let serialized = match serde_json::to_string(&CredentialSlot {
            id: slot_id,
            record: StoredSessionRecord {
                session: erased.clone(),
                oauth_client_id: client_id_wal,
            },
        }) {
            Ok(s) => s,
            Err(e) => {
                let err = DomainError::Storage(format!("serialize slot WAL: {e}"));
                st.inflight_refresh = None;
                if !st.persistence.is_restore_head() {
                    st.persistence = Persistence::SaveCurrent(err.clone());
                }
                return Ok(Err((
                    err,
                    RawRefreshOutcome::NotDispatched {
                        refresh_token: rt,
                        metadata: Some(meta_for_wal),
                    },
                )));
            }
        };
        if let Err(err) = store.set(&slot_key(slot_id), &serialized) {
            st.inflight_refresh = None;
            if !st.persistence.is_restore_head() {
                st.persistence = Persistence::SaveCurrent(err.clone());
            }
            return Ok(Err((
                err,
                RawRefreshOutcome::NotDispatched {
                    refresh_token: rt,
                    metadata: Some(meta_for_wal),
                },
            )));
        }
        st.session = Some(erased);
        st.metadata = Some(meta_for_wal);
        if !st.persistence.is_restore_head() {
            st.persistence = Persistence::Clean;
        }
        Ok(Ok(rt))
    })
    .await;

    let submitted_rt = match wal_step {
        Ok(Ok(rt)) => rt,
        Ok(Err((err, raw))) => return (Err(err), raw),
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
        .refresh_typed(&metadata, &inner.config, &submitted_rt)
        .await;

    let rotated = match refresh_res {
        Ok(r) => r,
        Err(crate::oidc::TokenEndpointError::PreDispatchNetwork(msg)) => {
            // Connection failed before any HTTP request bytes were transmitted to Hydra
            // (offline / DNS / refused / TLS handshake failure). The single-use refresh
            // token is guaranteed unspent, so restore it to RAM and Keychain so waking up
            // offline (e.g. iOS background wake) never destroys a 14-day session.
            let rt_restore = submitted_rt.clone();
            let meta_restore = metadata.clone();
            let client_id_restore = inner.config.client_id.clone();
            let _ = run_store_op_holding_state(inner.clone(), move |st, store| {
                if st.generation != expected_gen
                    || st.inflight_refresh.as_ref().map(|f| f.flight_id) != Some(flight_id)
                {
                    return Ok(());
                }
                st.inflight_refresh = None;
                if let Some(ref mut session) = st.session {
                    session.refresh_token = Some(rt_restore);
                }
                st.metadata = Some(meta_restore);
                let _ = write_active_slot_in_state(store, st, &client_id_restore);
                Ok(())
            })
            .await;
            let err = DomainError::Network(msg);
            return (
                Err(err),
                RawRefreshOutcome::NotDispatched {
                    refresh_token: submitted_rt,
                    metadata: Some(metadata),
                },
            );
        }
        Err(other) => {
            let err = other.into_domain_error();
            let mut st = inner.state.lock().await;
            if st.generation == expected_gen
                && st.inflight_refresh.as_ref().map(|f| f.flight_id) == Some(flight_id)
            {
                st.inflight_refresh = None;
            }
            return (Err(err.clone()), RawRefreshOutcome::Failed(err));
        }
    };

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
    let client_id_commit = inner.config.client_id.clone();
    let commit_res = run_store_op_holding_state(inner.clone(), move |st, store| {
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

        write_active_slot_in_state(store, st, &client_id_commit)?;
        Ok(creds_for_commit.access_token)
    })
    .await;

    if commit_res.is_err() {
        let mut st = inner.state.lock().await;
        if st.generation == expected_gen
            && st.inflight_refresh.as_ref().map(|f| f.flight_id) == Some(flight_id)
        {
            st.inflight_refresh = None;
        }
    }

    (commit_res, RawRefreshOutcome::Rotated(creds))
}

async fn wait_caller_refresh(mut rx: CallerRefreshRx) -> DomainResult<String> {
    loop {
        if let Some(res) = rx.borrow().clone() {
            return res;
        }
        if rx.changed().await.is_err() {
            return Err(DomainError::Unavailable("refresh task cancelled".into()));
        }
    }
}

async fn wait_raw_refresh(mut rx: RawRefreshRx) -> DomainResult<RawRefreshOutcome> {
    loop {
        if let Some(res) = rx.borrow().clone() {
            return Ok(res);
        }
        if rx.changed().await.is_err() {
            return Err(DomainError::Unavailable("refresh task cancelled".into()));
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
    use super::*;
    use alkemio_domain::{ActorId, DeviceId};
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::mpsc;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use tokio::sync::oneshot;

    #[tokio::test]
    async fn deterministic_pre_wal_and_post_wal_bound_metadata_replacement() {
        let ep_a_hits = Arc::new(AtomicUsize::new(0));
        let ep_b_hits = Arc::new(AtomicUsize::new(0));
        let ep_a_srv = ep_a_hits.clone();
        let ep_b_srv = ep_b_hits.clone();

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let base = Url::parse(&format!("http://{addr}")).unwrap();

        tokio::spawn(async move {
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let ha = ep_a_srv.clone();
                let hb = ep_b_srv.clone();
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 4096];
                    let n = socket.read(&mut buf).await.unwrap_or(0);
                    let req = String::from_utf8_lossy(&buf[..n]);
                    let first = req.lines().next().unwrap_or("");
                    let (status, body) = if first.starts_with("POST /token-a") {
                        ha.fetch_add(1, Ordering::SeqCst);
                        (
                            200,
                            r#"{"access_token":"at-a-rotated","token_type":"Bearer","expires_in":600,"refresh_token":"rt-a-2"}"#,
                        )
                    } else if first.starts_with("POST /token-b") {
                        hb.fetch_add(1, Ordering::SeqCst);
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

        let store = Arc::new(InMemorySecureStore::default());
        let mgr = Arc::new(
            TokenManager::new(
                OidcClient::hardened().unwrap(),
                OidcConfig::default(),
                store,
            )
            .unwrap(),
        );

        // --- Part 1: Deterministic barrier BEFORE WAL ---
        let (pre_arrived_tx, pre_arrived_rx) = oneshot::channel();
        let (pre_resume_tx, pre_resume_rx) = oneshot::channel();
        mgr.inner.hooks.lock().unwrap().pre_wal = Some((pre_arrived_tx, pre_resume_rx));

        let g_a = mgr
            .set_session_with_metadata(sess_a.clone(), Some(meta_a.clone()))
            .await
            .unwrap();
        let p_a = mgr.scoped_provider(g_a);
        let refresh_a = tokio::spawn(async move { p_a.access_token().await });
        pre_arrived_rx.await.unwrap();

        let (_, displaced_a) = mgr
            .replace_session_with_metadata(sess_b.clone(), Some(meta_b.clone()))
            .await
            .unwrap();
        assert!(matches!(
            refresh_a.await.unwrap(),
            Err(DomainError::Unauthenticated(_))
        ));
        pre_resume_tx.send(()).unwrap();

        let (_, logout_a) = displaced_a.unwrap();
        let tok_a = logout_a.access_token().await.unwrap();
        assert_eq!(tok_a, "at-a-rotated");
        assert_eq!(ep_a_hits.load(Ordering::SeqCst), 1);
        assert_eq!(ep_b_hits.load(Ordering::SeqCst), 0);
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

        let (_, logout_a2) = displaced_a2.unwrap();
        assert_eq!(logout_a2.access_token().await.unwrap(), "at-a-rotated");
        assert_eq!(ep_a_hits.load(Ordering::SeqCst), 2);
        assert_eq!(ep_b_hits.load(Ordering::SeqCst), 0);
    }

    #[tokio::test]
    async fn deterministic_shutdown_admission_fence_and_nonblocking_force_shutdown() {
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

        let mgr = Arc::new(
            TokenManager::new(
                OidcClient::hardened().unwrap(),
                OidcConfig::default(),
                Arc::new(InMemorySecureStore::default()),
            )
            .unwrap(),
        );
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

        let mgr2 = Arc::new(
            TokenManager::new(
                OidcClient::hardened().unwrap(),
                OidcConfig::default(),
                Arc::new(InMemorySecureStore::default()),
            )
            .unwrap(),
        );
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

    #[tokio::test]
    async fn deterministic_publish_boundary_before_and_after_claim() {
        let base = Url::parse("https://alkem.io").unwrap();
        let actor = ActorId(Uuid::new_v4());
        let make_sess = |dev: &str, at: &str| AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: format!("@{}:alkem.io", actor.0),
            device_id: DeviceId(dev.into()),
            access_token: at.into(),
            refresh_token: Some(format!("rt-{dev}")),
            expires_at_unix_secs: Some(9_999_999_999),
        };

        // Case 1: `force_shutdown()` fires AFTER inactive slot is staged, BEFORE publication claim.
        // Crash snapshot BEFORE returning control MUST still select session A (NEVER B)!
        let store1 = Arc::new(InMemorySecureStore::default());
        let mgr1 = Arc::new(
            TokenManager::new(
                OidcClient::hardened().unwrap(),
                OidcConfig::default(),
                store1.clone(),
            )
            .unwrap(),
        );
        mgr1.set_session(make_sess("dev-a", "at-a")).await.unwrap();

        let (arr_tx, arr_rx) = mpsc::channel();
        let (rel_tx, rel_rx) = mpsc::channel();
        mgr1.inner.hooks.lock().unwrap().before_publish_claim = Some((arr_tx, rel_rx));

        let m1 = mgr1.clone();
        let sess_b = make_sess("dev-b", "at-b");
        let login_b =
            tokio::spawn(
                async move { m1.replace_session_with_metadata_checked(sess_b, None).await },
            );
        tokio::task::spawn_blocking(move || arr_rx.recv().unwrap())
            .await
            .unwrap();

        // Inactive slot B is ALREADY written to storage, yet fresh restore STILL sees only A!
        let crash_restore = read_stored_session_record(&*store1).unwrap().unwrap();
        assert_eq!(crash_restore.session.access_token, "at-a");

        mgr1.force_shutdown().await;
        let _ = rel_tx.send(());
        let err = login_b.await.unwrap().err().expect("expected Unavailable");
        assert!(matches!(err.error, DomainError::Unavailable(_)));
        assert!(!err.may_have_persisted());
        assert_eq!(
            read_stored_session_record(&*store1)
                .unwrap()
                .unwrap()
                .session
                .access_token,
            "at-a"
        );

        // Case 2: `force_shutdown()` fires IMMEDIATELY AFTER publication claim (`OPEN -> PUBLISHING`
        // already succeeded -> `PUBLISHING -> CLOSING_AFTER_PUBLISH`). Documented irrevocable
        // commit boundary: publication completes cleanly, selector points to B, and manager closes.
        let store2 = Arc::new(InMemorySecureStore::default());
        let mgr2 = Arc::new(
            TokenManager::new(
                OidcClient::hardened().unwrap(),
                OidcConfig::default(),
                store2.clone(),
            )
            .unwrap(),
        );
        mgr2.set_session(make_sess("dev-a2", "at-a2"))
            .await
            .unwrap();

        let (arr2_tx, arr2_rx) = mpsc::channel();
        let (rel2_tx, rel2_rx) = mpsc::channel();
        mgr2.inner.hooks.lock().unwrap().after_publish_claim = Some((arr2_tx, rel2_rx));

        let m2 = mgr2.clone();
        let sess_b2 = make_sess("dev-b2", "at-b2");
        let login_b2 = tokio::spawn(async move {
            m2.replace_session_with_metadata_checked(sess_b2, None)
                .await
        });
        tokio::task::spawn_blocking(move || arr2_rx.recv().unwrap())
            .await
            .unwrap();

        mgr2.force_shutdown().await;
        let _ = rel2_tx.send(());
        let (gen_b2, _) = login_b2.await.unwrap().expect("admitted publish commits");
        assert_eq!(
            read_stored_session_record(&*store2)
                .unwrap()
                .unwrap()
                .session
                .access_token,
            "at-b2"
        );
        // Subsequent token calls observe terminal closure!
        assert!(matches!(
            mgr2.scoped_provider(gen_b2).access_token().await,
            Err(DomainError::Unavailable(_))
        ));
    }
}
