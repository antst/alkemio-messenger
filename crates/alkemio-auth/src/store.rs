use std::collections::HashMap;
use std::sync::RwLock;

use alkemio_domain::{DomainError, DomainResult};

/// Platform-implemented encrypted key-value store (Apple Keychain, Android Keystore,
/// Windows Credential Manager, Linux Secret Service).
pub trait SecureStore: Send + Sync {
    fn get(&self, key: &str) -> DomainResult<Option<String>>;
    fn set(&self, key: &str, value: &str) -> DomainResult<()>;
    fn delete(&self, key: &str) -> DomainResult<()>;

    /// Stable identifier of the backing credential namespace (e.g.
    /// `"file:<canonical_path>"` or `"keychain:<service>:<access_group>"`) used by
    /// `TokenManager` to enforce single active writer ownership across instances.
    fn writer_scope_id(&self) -> Option<String> {
        None
    }
}

/// In-memory store for tests and ephemeral CLI runs.
#[derive(Default)]
pub struct InMemorySecureStore {
    inner: RwLock<HashMap<String, String>>,
}

impl SecureStore for InMemorySecureStore {
    fn get(&self, key: &str) -> DomainResult<Option<String>> {
        let guard = self
            .inner
            .read()
            .map_err(|_| DomainError::Storage("secure store lock poisoned".into()))?;
        Ok(guard.get(key).cloned())
    }

    fn set(&self, key: &str, value: &str) -> DomainResult<()> {
        let mut guard = self
            .inner
            .write()
            .map_err(|_| DomainError::Storage("secure store lock poisoned".into()))?;
        guard.insert(key.to_string(), value.to_string());
        Ok(())
    }

    fn delete(&self, key: &str) -> DomainResult<()> {
        let mut guard = self
            .inner
            .write()
            .map_err(|_| DomainError::Storage("secure store lock poisoned".into()))?;
        guard.remove(key);
        Ok(())
    }
}
