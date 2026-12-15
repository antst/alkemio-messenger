use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use amsg_domain::{AuthSession, DomainError, DomainResult};
use async_trait::async_trait;
use tokio::sync::{Mutex, RwLock};

use crate::{AuthMetadata, OidcClient, OidcConfig, SecureStore};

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

/// Single-flight token manager that serializes Hydra refresh-token rotations and logout
/// cleanup so Matrix Sliding Sync, media fetches, and GraphQL requests never race.
pub struct TokenManager {
    session: RwLock<Option<AuthSession>>,
    /// Serializes refreshes, `set_session`, and `clear_session` so an in-flight refresh
    /// can never resurrect credentials after logout or cross account boundaries.
    refresh_lock: Mutex<()>,
    generation: AtomicU64,
    oidc: OidcClient,
    metadata: RwLock<Option<AuthMetadata>>,
    config: OidcConfig,
    store: Arc<dyn SecureStore>,
}

impl TokenManager {
    pub fn new(oidc: OidcClient, config: OidcConfig, store: Arc<dyn SecureStore>) -> Self {
        Self {
            session: RwLock::new(None),
            refresh_lock: Mutex::new(()),
            generation: AtomicU64::new(0),
            oidc,
            metadata: RwLock::new(None),
            config,
            store,
        }
    }

    pub async fn set_metadata(&self, metadata: AuthMetadata) {
        *self.metadata.write().await = Some(metadata);
    }

    /// Persists a new session to `SecureStore` first and only advances the session generation
    /// once persistence succeeds (so a storage write failure never invalidates the prior session).
    pub async fn set_session(&self, session: AuthSession) -> DomainResult<u64> {
        let _guard = self.refresh_lock.lock().await;
        self.persist_session_locked(session).await?;
        let next_gen = self.generation.fetch_add(1, Ordering::SeqCst) + 1;
        Ok(next_gen)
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
        let Some(raw) = self.store.get(SESSION_STORE_KEY)? else {
            return Ok(None);
        };
        let session: AuthSession = serde_json::from_str(&raw)
            .map_err(|e| DomainError::Storage(format!("deserialize session: {e}")))?;
        Ok(Some(session))
    }

    pub async fn restore_session(&self) -> DomainResult<Option<(AuthSession, u64)>> {
        let _guard = self.refresh_lock.lock().await;
        let Some(session) = self.read_stored_session()? else {
            return Ok(None);
        };
        let next_gen = self.generation.fetch_add(1, Ordering::SeqCst) + 1;
        *self.session.write().await = Some(session.clone());
        Ok(Some((session, next_gen)))
    }

    pub async fn current_session(&self) -> Option<AuthSession> {
        self.session.read().await.clone()
    }

    /// Serializes with any in-flight refresh and increments the session generation so
    /// cleared credentials are never re-persisted and old scoped providers immediately fail.
    pub async fn clear_session(&self) -> DomainResult<()> {
        let _guard = self.refresh_lock.lock().await;
        self.generation.fetch_add(1, Ordering::SeqCst);
        *self.session.write().await = None;
        *self.metadata.write().await = None;
        self.store.delete(SESSION_STORE_KEY)
    }

    pub async fn access_token_for(&self, expected_gen: u64) -> DomainResult<String> {
        if self.generation.load(Ordering::SeqCst) != expected_gen {
            return Err(DomainError::Unauthenticated(
                "session has ended or switched".into(),
            ));
        }

        let snapshot = self
            .session
            .read()
            .await
            .clone()
            .ok_or_else(|| DomainError::Unauthenticated("no active session".into()))?;

        // Re-verify generation after reading session snapshot.
        if self.generation.load(Ordering::SeqCst) != expected_gen {
            return Err(DomainError::Unauthenticated(
                "session has ended or switched".into(),
            ));
        }

        if !Self::is_expiring(snapshot.expires_at_unix_secs) {
            return Ok(snapshot.access_token);
        }

        self.refresh_inner(Some(expected_gen), None).await
    }

    pub async fn refresh_rejected_for(
        &self,
        expected_gen: u64,
        rejected_token: &str,
    ) -> DomainResult<String> {
        self.refresh_inner(Some(expected_gen), Some(rejected_token))
            .await
    }

    async fn persist_session_locked(&self, session: AuthSession) -> DomainResult<()> {
        let serialized = serde_json::to_string(&session)
            .map_err(|e| DomainError::Storage(format!("serialize session: {e}")))?;
        self.store.set(SESSION_STORE_KEY, &serialized)?;
        *self.session.write().await = Some(session);
        Ok(())
    }

    async fn refresh_inner(
        &self,
        expected_gen: Option<u64>,
        rejected_token: Option<&str>,
    ) -> DomainResult<String> {
        let _guard = self.refresh_lock.lock().await;
        let current_gen = self.generation.load(Ordering::SeqCst);
        if let Some(want) = expected_gen
            && current_gen != want
        {
            return Err(DomainError::Unauthenticated(
                "session has ended or switched".into(),
            ));
        }

        let mut session = self
            .session
            .read()
            .await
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

        let refresh_token = session
            .refresh_token
            .clone()
            .ok_or_else(|| DomainError::Unauthenticated("session has no refresh token".into()))?;

        // Drop the read lock BEFORE awaiting discovery / acquiring the write lock.
        let cached_metadata = { self.metadata.read().await.clone() };
        let metadata = match cached_metadata {
            Some(m) => m,
            None => {
                let discovered = self.oidc.discover(&session.homeserver_url).await?;
                *self.metadata.write().await = Some(discovered.clone());
                discovered
            }
        };

        let rotated = self
            .oidc
            .refresh(&metadata, &self.config, &refresh_token)
            .await?;

        if self.generation.load(Ordering::SeqCst) != current_gen {
            return Err(DomainError::Unauthenticated(
                "session changed during refresh".into(),
            ));
        }

        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);

        session.access_token = rotated.access_token.clone();
        if let Some(next_refresh) = rotated.refresh_token {
            session.refresh_token = Some(next_refresh);
        }
        session.expires_at_unix_secs = rotated.expires_in.map(|secs| now + secs as i64);

        self.persist_session_locked(session).await?;
        Ok(rotated.access_token)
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

#[async_trait]
impl TokenProvider for TokenManager {
    async fn access_token(&self) -> DomainResult<String> {
        let current_gen = self.generation.load(Ordering::SeqCst);
        self.access_token_for(current_gen).await
    }

    async fn refresh_rejected(&self, rejected_token: &str) -> DomainResult<String> {
        let current_gen = self.generation.load(Ordering::SeqCst);
        self.refresh_inner(Some(current_gen), Some(rejected_token))
            .await
    }
}
