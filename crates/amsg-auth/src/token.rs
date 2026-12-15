use std::sync::Arc;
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

/// Session + generation published atomically under one lock so readers can never
/// observe a new account's bearer paired with an older account's generation.
#[derive(Default)]
struct TokenState {
    generation: u64,
    session: Option<AuthSession>,
}

/// Single-flight token manager that serializes Hydra refresh-token rotations and logout
/// cleanup so Matrix Sliding Sync, media fetches, and GraphQL requests never race.
pub struct TokenManager {
    state: RwLock<TokenState>,
    /// Serializes refreshes, `set_session`, and `clear_session`.
    refresh_lock: Mutex<()>,
    oidc: OidcClient,
    metadata: RwLock<Option<AuthMetadata>>,
    config: OidcConfig,
    store: Arc<dyn SecureStore>,
}

impl TokenManager {
    pub fn new(oidc: OidcClient, config: OidcConfig, store: Arc<dyn SecureStore>) -> Self {
        Self {
            state: RwLock::new(TokenState::default()),
            refresh_lock: Mutex::new(()),
            oidc,
            metadata: RwLock::new(None),
            config,
            store,
        }
    }

    pub async fn set_metadata(&self, metadata: AuthMetadata) {
        *self.metadata.write().await = Some(metadata);
    }

    /// Persists a new session to `SecureStore` first, then atomically updates both
    /// `session` and `generation` under a single write lock. A `SecureStore` failure
    /// leaves the prior session and generation completely intact.
    pub async fn set_session(&self, session: AuthSession) -> DomainResult<u64> {
        let _guard = self.refresh_lock.lock().await;
        let serialized = serde_json::to_string(&session)
            .map_err(|e| DomainError::Storage(format!("serialize session: {e}")))?;
        self.store.set(SESSION_STORE_KEY, &serialized)?;

        let mut st = self.state.write().await;
        st.generation += 1;
        st.session = Some(session);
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
        let mut st = self.state.write().await;
        st.generation += 1;
        st.session = Some(session.clone());
        Ok(Some((session, st.generation)))
    }

    pub async fn current_session(&self) -> Option<AuthSession> {
        self.state.read().await.session.clone()
    }

    /// Serializes with any in-flight refresh and atomically clears session + advances
    /// generation under `state.write()` so old scoped providers immediately fail.
    pub async fn clear_session(&self) -> DomainResult<()> {
        let _guard = self.refresh_lock.lock().await;
        self.store.delete(SESSION_STORE_KEY)?;
        let mut st = self.state.write().await;
        st.generation += 1;
        st.session = None;
        drop(st);
        *self.metadata.write().await = None;
        Ok(())
    }

    pub async fn access_token_for(&self, expected_gen: u64) -> DomainResult<String> {
        let snapshot = {
            let st = self.state.read().await;
            if st.generation != expected_gen {
                return Err(DomainError::Unauthenticated(
                    "session has ended or switched".into(),
                ));
            }
            st.session
                .clone()
                .ok_or_else(|| DomainError::Unauthenticated("no active session".into()))?
        };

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

    async fn refresh_inner(
        &self,
        expected_gen: Option<u64>,
        rejected_token: Option<&str>,
    ) -> DomainResult<String> {
        let _guard = self.refresh_lock.lock().await;

        let (current_gen, mut session) = {
            let st = self.state.read().await;
            if let Some(want) = expected_gen
                && st.generation != want
            {
                return Err(DomainError::Unauthenticated(
                    "session has ended or switched".into(),
                ));
            }
            let sess = st
                .session
                .clone()
                .ok_or_else(|| DomainError::Unauthenticated("no active session".into()))?;
            (st.generation, sess)
        };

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
        self.store.set(SESSION_STORE_KEY, &serialized)?;

        let mut st = self.state.write().await;
        if st.generation != current_gen {
            return Err(DomainError::Unauthenticated(
                "session changed during refresh".into(),
            ));
        }
        st.session = Some(session);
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
        let current_gen = self.state.read().await.generation;
        self.access_token_for(current_gen).await
    }

    async fn refresh_rejected(&self, rejected_token: &str) -> DomainResult<String> {
        let current_gen = self.state.read().await.generation;
        self.refresh_inner(Some(current_gen), Some(rejected_token))
            .await
    }
}
