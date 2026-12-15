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

/// Single-flight token manager that serializes Hydra refresh-token rotations and logout
/// cleanup so Matrix Sliding Sync, media fetches, and GraphQL requests never race.
pub struct TokenManager {
    session: RwLock<Option<AuthSession>>,
    /// Serializes refreshes and `clear_session` so an in-flight refresh can never
    /// resurrect credentials after logout.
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

    pub async fn set_session(&self, session: AuthSession) -> DomainResult<()> {
        let _guard = self.refresh_lock.lock().await;
        self.generation.fetch_add(1, Ordering::SeqCst);
        self.persist_session_locked(session).await
    }

    pub async fn restore_session(&self) -> DomainResult<Option<AuthSession>> {
        let _guard = self.refresh_lock.lock().await;
        let Some(raw) = self.store.get(SESSION_STORE_KEY)? else {
            return Ok(None);
        };
        let session: AuthSession = serde_json::from_str(&raw)
            .map_err(|e| DomainError::Storage(format!("deserialize session: {e}")))?;
        self.generation.fetch_add(1, Ordering::SeqCst);
        *self.session.write().await = Some(session.clone());
        Ok(Some(session))
    }

    pub async fn current_session(&self) -> Option<AuthSession> {
        self.session.read().await.clone()
    }

    /// Serializes with any in-flight refresh and increments the session generation so
    /// cleared credentials are never re-persisted.
    pub async fn clear_session(&self) -> DomainResult<()> {
        let _guard = self.refresh_lock.lock().await;
        self.generation.fetch_add(1, Ordering::SeqCst);
        *self.session.write().await = None;
        *self.metadata.write().await = None;
        self.store.delete(SESSION_STORE_KEY)
    }

    async fn persist_session_locked(&self, session: AuthSession) -> DomainResult<()> {
        let serialized = serde_json::to_string(&session)
            .map_err(|e| DomainError::Storage(format!("serialize session: {e}")))?;
        self.store.set(SESSION_STORE_KEY, &serialized)?;
        *self.session.write().await = Some(session);
        Ok(())
    }

    async fn refresh_inner(&self, rejected_token: Option<&str>) -> DomainResult<String> {
        let _guard = self.refresh_lock.lock().await;
        let start_gen = self.generation.load(Ordering::SeqCst);

        let mut session = self
            .session
            .read()
            .await
            .clone()
            .ok_or_else(|| DomainError::Unauthenticated("no active session".into()))?;

        // Coalesce concurrent callers:
        // - For 401 retries: if another task already rotated away from `rejected_token`,
        //   return the fresh token without issuing a duplicate refresh.
        // - For proactive expiry refresh: if another task already renewed the expiry, reuse it.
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

        // Guard against any concurrent session clear (belt-and-suspenders alongside refresh_lock).
        if self.generation.load(Ordering::SeqCst) != start_gen {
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
        let snapshot = self
            .session
            .read()
            .await
            .clone()
            .ok_or_else(|| DomainError::Unauthenticated("no active session".into()))?;

        if !Self::is_expiring(snapshot.expires_at_unix_secs) {
            return Ok(snapshot.access_token);
        }

        self.refresh_inner(None).await
    }

    async fn refresh_rejected(&self, rejected_token: &str) -> DomainResult<String> {
        self.refresh_inner(Some(rejected_token)).await
    }
}
