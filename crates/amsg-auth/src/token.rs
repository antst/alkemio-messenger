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
    async fn force_refresh(&self) -> DomainResult<String>;
}

/// Single-flight token manager that serializes Hydra refresh-token rotations so
/// Matrix Sliding Sync, media fetches, and GraphQL requests never race.
pub struct TokenManager {
    session: RwLock<Option<AuthSession>>,
    refresh_lock: Mutex<()>,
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
        let serialized = serde_json::to_string(&session)
            .map_err(|e| DomainError::Storage(format!("serialize session: {e}")))?;
        self.store.set(SESSION_STORE_KEY, &serialized)?;
        *self.session.write().await = Some(session);
        Ok(())
    }

    pub async fn restore_session(&self) -> DomainResult<Option<AuthSession>> {
        let Some(raw) = self.store.get(SESSION_STORE_KEY)? else {
            return Ok(None);
        };
        let session: AuthSession = serde_json::from_str(&raw)
            .map_err(|e| DomainError::Storage(format!("deserialize session: {e}")))?;
        *self.session.write().await = Some(session.clone());
        Ok(Some(session))
    }

    pub async fn current_session(&self) -> Option<AuthSession> {
        self.session.read().await.clone()
    }

    pub async fn clear_session(&self) -> DomainResult<()> {
        *self.session.write().await = None;
        self.store.delete(SESSION_STORE_KEY)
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

        self.force_refresh().await
    }

    async fn force_refresh(&self) -> DomainResult<String> {
        let _guard = self.refresh_lock.lock().await;

        let mut session = self
            .session
            .read()
            .await
            .clone()
            .ok_or_else(|| DomainError::Unauthenticated("no active session".into()))?;

        // Re-check after acquiring the single-flight lock in case another task just refreshed.
        if !Self::is_expiring(session.expires_at_unix_secs) {
            return Ok(session.access_token);
        }

        let refresh_token = session
            .refresh_token
            .clone()
            .ok_or_else(|| DomainError::Unauthenticated("session has no refresh token".into()))?;

        let metadata = match self.metadata.read().await.clone() {
            Some(m) => m,
            None => {
                let m = self.oidc.discover(&session.homeserver_url).await?;
                *self.metadata.write().await = Some(m.clone());
                m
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

        self.set_session(session).await?;
        Ok(rotated.access_token)
    }
}
