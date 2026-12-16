use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use alkemio_auth::{SecureStore, StoredSessionRecord, read_stored_session_record};
use alkemio_domain::{DomainError, DomainResult};
use serde::{Deserialize, Serialize};

const LEGACY_PROFILE_BINDING_KEY: &str = "amsg.cli.profile_binding.v1";

/// Expected server/client identity for a CLI profile so a saved bearer token can never
/// be restored or sent to a different `--homeserver`, `--graphql`, `--server-name`, or
/// `--client-id`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProfileBinding {
    pub homeserver_url: String,
    pub graphql_url: String,
    pub server_name: String,
    pub client_id: String,
}

/// Exclusive OS advisory lock (`flock` / `LockFileEx`) guarding a CLI `--data-dir`
/// across separate processes so concurrent `alkemio-cli` invocations cannot race
/// single-use OAuth refresh token rotation or `logout()`.
pub struct ProfileLock {
    _file: File,
    path: PathBuf,
}

impl ProfileLock {
    pub fn acquire(data_dir: &Path) -> DomainResult<Self> {
        fs::create_dir_all(data_dir).map_err(|e| {
            DomainError::Storage(format!("create profile dir {}: {e}", data_dir.display()))
        })?;
        // Preserve the original lock filename across the `amsg` -> `alkemio` rename so old
        // `amsg-cli` and new `alkemio` processes sharing a `--data-dir` contend on the same lock.
        let lock_path = data_dir.join(".amsg-cli.lock");
        let file = fs::OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(&lock_path)
            .map_err(|e| {
                DomainError::Storage(format!("open profile lock {}: {e}", lock_path.display()))
            })?;

        match file.try_lock() {
            Ok(()) => Ok(Self {
                _file: file,
                path: lock_path,
            }),
            Err(fs::TryLockError::WouldBlock) => Err(DomainError::Unavailable(format!(
                "profile {} is currently locked by another alkemio process; wait for it to finish or use a separate --data-dir",
                data_dir.display()
            ))),
            Err(fs::TryLockError::Error(err)) => Err(DomainError::Storage(format!(
                "lock profile {}: {err}",
                lock_path.display()
            ))),
        }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }
}

/// Pure atomic key/value file-backed `SecureStore` for CLI sessions and dev/QA harnesses.
///
/// Persists secrets as JSON in `<data_dir>/secrets.json` using atomic temp-file
/// write-and-rename, parent-directory `fsync`, and `0600` permissions on Unix.
/// Profile binding is derived directly from `alkemio-auth`'s self-contained
/// [`StoredSessionRecord`] with zero implicit side-effect mutations inside `set`/`delete`.
///
/// Production native shells MUST use OS keychains (`FfiSecureStore`), not this CLI adapter.
pub struct FileSecureStore {
    path: PathBuf,
    lock: Mutex<()>,
}

impl FileSecureStore {
    pub fn new(path: impl Into<PathBuf>) -> DomainResult<Self> {
        let path = path.into();
        if let Some(parent) = path.parent()
            && !parent.as_os_str().is_empty()
        {
            fs::create_dir_all(parent).map_err(|e| {
                DomainError::Storage(format!(
                    "create secrets parent dir {}: {e}",
                    parent.display()
                ))
            })?;
        }
        Ok(Self {
            path,
            lock: Mutex::new(()),
        })
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    /// Rejects restoring a saved session when the caller's target server/client differs
    /// from the self-contained stored session record (or legacy v1 profile binding).
    pub fn verify_binding(&self, expected: &ProfileBinding) -> DomainResult<()> {
        let Some(record) = read_stored_session_record(self)? else {
            return Err(DomainError::Unauthenticated(
                "no saved session found — run `alkemio login` first".into(),
            ));
        };
        validate_record_binding(self, &record, expected)
    }

    /// Defense-in-depth check before `alkemio-cli login`: if a saved session already exists in
    /// this `--data-dir` for a different server/client, reject before starting OAuth.
    pub fn verify_binding_if_present(&self, expected: &ProfileBinding) -> DomainResult<()> {
        let Some(record) = read_stored_session_record(self)? else {
            return Ok(());
        };
        validate_record_binding(self, &record, expected)
    }

    fn read_map(&self) -> DomainResult<BTreeMap<String, String>> {
        match fs::read_to_string(&self.path) {
            Ok(raw) => {
                if raw.trim().is_empty() {
                    return Ok(BTreeMap::new());
                }
                serde_json::from_str(&raw).map_err(|e| {
                    DomainError::Storage(format!(
                        "corrupt secrets file {}: {e}",
                        self.path.display()
                    ))
                })
            }
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(BTreeMap::new()),
            Err(err) => Err(DomainError::Storage(format!(
                "read secrets file {}: {err}",
                self.path.display()
            ))),
        }
    }

    fn write_map(&self, map: &BTreeMap<String, String>) -> DomainResult<()> {
        let json = serde_json::to_string_pretty(map)
            .map_err(|e| DomainError::Storage(format!("serialize secrets: {e}")))?;

        let tmp_name = format!(
            ".{}.{}.tmp",
            self.path
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or("secrets"),
            uuid::Uuid::new_v4()
        );
        let tmp_path = self.path.with_file_name(tmp_name);

        let mut file = open_private_file(&tmp_path)?;
        file.write_all(json.as_bytes()).map_err(|e| {
            let _ = fs::remove_file(&tmp_path);
            DomainError::Storage(format!("write temp secrets file: {e}"))
        })?;
        file.sync_all().map_err(|e| {
            let _ = fs::remove_file(&tmp_path);
            DomainError::Storage(format!("sync temp secrets file: {e}"))
        })?;
        drop(file);

        // Open parent directory BEFORE rename so missing/unopenable parent directory fails
        // before mutating the destination path.
        #[cfg(unix)]
        let parent_dir = {
            let sync_dir = match self.path.parent() {
                Some(p) if !p.as_os_str().is_empty() => p,
                _ => Path::new("."),
            };
            fs::File::open(sync_dir).map_err(|e| {
                let _ = fs::remove_file(&tmp_path);
                DomainError::Storage(format!(
                    "open secrets parent directory {}: {e}",
                    sync_dir.display()
                ))
            })?
        };

        fs::rename(&tmp_path, &self.path).map_err(|e| {
            let _ = fs::remove_file(&tmp_path);
            DomainError::Storage(format!("commit secrets file {}: {e}", self.path.display()))
        })?;
        // Sync parent directory so the atomic rename is durable before WAL callers proceed.
        #[cfg(unix)]
        parent_dir.sync_all().map_err(|e| {
            DomainError::Storage(format!(
                "sync secrets parent directory for {}: {e}",
                self.path.display()
            ))
        })?;
        Ok(())
    }
}

fn validate_record_binding(
    store: &FileSecureStore,
    record: &StoredSessionRecord,
    expected: &ProfileBinding,
) -> DomainResult<()> {
    let urls_match = record.session.homeserver_url.as_str() == expected.homeserver_url
        && record.session.graphql_url.as_str() == expected.graphql_url
        && record.session.server_name == expected.server_name;
    let legacy_binding: Option<ProfileBinding> = if record.oauth_client_id.is_empty() {
        match store.get(LEGACY_PROFILE_BINDING_KEY)? {
            Some(raw) => Some(serde_json::from_str(&raw).map_err(|e| {
                DomainError::Storage(format!("corrupt legacy profile binding: {e}"))
            })?),
            None => None,
        }
    } else {
        None
    };
    let effective_client_id = if !record.oauth_client_id.is_empty() {
        Some(record.oauth_client_id.as_str())
    } else {
        legacy_binding.as_ref().map(|b| b.client_id.as_str())
    };
    let legacy_urls_match = legacy_binding.as_ref().is_none_or(|b| {
        b.homeserver_url == expected.homeserver_url
            && b.graphql_url == expected.graphql_url
            && b.server_name == expected.server_name
    });
    let client_matches = effective_client_id.is_none_or(|cid| cid == expected.client_id);
    if urls_match && legacy_urls_match && client_matches {
        return Ok(());
    }
    Err(DomainError::InvalidConfig(format!(
        "profile server mismatch: saved session is bound to homeserver={} graphql={} server_name={} client_id={}, \
         but command requested homeserver={} graphql={} server_name={} client_id={}; use a separate --data-dir or log out first",
        record.session.homeserver_url,
        record.session.graphql_url,
        record.session.server_name,
        effective_client_id.unwrap_or("<legacy>"),
        expected.homeserver_url,
        expected.graphql_url,
        expected.server_name,
        expected.client_id
    )))
}

fn open_private_file(path: &Path) -> DomainResult<fs::File> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(path)
            .map_err(|e| {
                DomainError::Storage(format!("create private file {}: {e}", path.display()))
            })
    }
    #[cfg(not(unix))]
    {
        fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(path)
            .map_err(|e| DomainError::Storage(format!("create file {}: {e}", path.display())))
    }
}

impl SecureStore for FileSecureStore {
    fn get(&self, key: &str) -> DomainResult<Option<String>> {
        let _guard = self
            .lock
            .lock()
            .map_err(|_| DomainError::Storage("file secure store lock poisoned".into()))?;
        let map = self.read_map()?;
        Ok(map.get(key).cloned())
    }

    fn set(&self, key: &str, value: &str) -> DomainResult<()> {
        let _guard = self
            .lock
            .lock()
            .map_err(|_| DomainError::Storage("file secure store lock poisoned".into()))?;
        let mut map = self.read_map()?;
        map.insert(key.to_string(), value.to_string());
        self.write_map(&map)
    }

    fn delete(&self, key: &str) -> DomainResult<()> {
        let _guard = self
            .lock
            .lock()
            .map_err(|_| DomainError::Storage("file secure store lock poisoned".into()))?;
        let mut map = self.read_map()?;
        if map.remove(key).is_some() {
            self.write_map(&map)?;
        }
        Ok(())
    }

    fn writer_scope_id(&self) -> Option<String> {
        let normalized = fs::canonicalize(&self.path).unwrap_or_else(|_| {
            self.path
                .parent()
                .and_then(|p| fs::canonicalize(p).ok())
                .and_then(|p| self.path.file_name().map(|f| p.join(f)))
                .unwrap_or_else(|| self.path.clone())
        });
        Some(format!("file:{}", normalized.display()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use alkemio_auth::{OidcClient, OidcConfig, TokenManager};
    use alkemio_domain::{ActorId, AuthSession, DeviceId};
    use std::sync::Arc;
    use url::Url;

    #[test]
    fn persists_overwrites_deletes_and_sets_0600_mode() {
        let dir = std::env::temp_dir().join(format!("alkemio-cli-store-{}", uuid::Uuid::new_v4()));
        let secrets_path = dir.join("secrets.json");

        let store = FileSecureStore::new(&secrets_path).unwrap();
        assert_eq!(store.get("session").unwrap(), None);

        store.set("session", "token-1").unwrap();
        assert_eq!(store.get("session").unwrap().as_deref(), Some("token-1"));

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = fs::metadata(&secrets_path).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode, 0o600);
        }

        let store2 = FileSecureStore::new(&secrets_path).unwrap();
        assert_eq!(store2.get("session").unwrap().as_deref(), Some("token-1"));

        store2.set("session", "token-2").unwrap();
        assert_eq!(store2.get("session").unwrap().as_deref(), Some("token-2"));

        store2.delete("session").unwrap();
        assert_eq!(store2.get("session").unwrap(), None);

        let _ = fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn profile_lock_self_contained_binding_and_legacy_recovery() {
        let dir = std::env::temp_dir().join(format!("alkemio-cli-lock-{}", uuid::Uuid::new_v4()));
        let lock1 = ProfileLock::acquire(&dir).unwrap();
        assert!(matches!(
            ProfileLock::acquire(&dir),
            Err(DomainError::Unavailable(_))
        ));
        drop(lock1);
        let _lock2 = ProfileLock::acquire(&dir).unwrap();

        let bound = ProfileBinding {
            homeserver_url: "http://localhost:3620/".into(),
            graphql_url: "http://localhost:3620/graphql".into(),
            server_name: "localhost:3620".into(),
            client_id: "alkemio-messenger".into(),
        };

        let store = Arc::new(FileSecureStore::new(dir.join("secrets.json")).unwrap());
        store.verify_binding_if_present(&bound).unwrap();

        let mgr = TokenManager::new(
            OidcClient::hardened().unwrap(),
            OidcConfig::default(),
            store.clone(),
        )
        .unwrap();
        let sess = AuthSession {
            homeserver_url: Url::parse("http://localhost:3620/").unwrap(),
            graphql_url: Url::parse("http://localhost:3620/graphql").unwrap(),
            server_name: "localhost:3620".into(),
            actor_id: ActorId(uuid::Uuid::new_v4()),
            matrix_user_id: "@test:localhost:3620".into(),
            device_id: DeviceId("dev-1".into()),
            access_token: "at".into(),
            refresh_token: Some("rt".into()),
            expires_at_unix_secs: None,
        };
        mgr.set_session(sess.clone()).await.unwrap();

        // Fresh store validates both deployment URLs AND embedded OAuth client_id.
        let fresh_store = FileSecureStore::new(dir.join("secrets.json")).unwrap();
        fresh_store.verify_binding(&bound).unwrap();
        fresh_store.verify_binding_if_present(&bound).unwrap();

        let different_graphql = ProfileBinding {
            graphql_url: "https://evil.example/graphql".into(),
            ..bound.clone()
        };
        let different_client = ProfileBinding {
            client_id: "other-client".into(),
            ..bound.clone()
        };
        assert!(matches!(
            fresh_store.verify_binding(&different_graphql),
            Err(DomainError::InvalidConfig(_))
        ));
        assert!(matches!(
            fresh_store.verify_binding(&different_client),
            Err(DomainError::InvalidConfig(_))
        ));
        assert!(matches!(
            fresh_store.verify_binding_if_present(&different_client),
            Err(DomainError::InvalidConfig(_))
        ));

        // Clear session -> binding check reports Unauthenticated, login check allows fresh login.
        mgr.clear_session().await.unwrap();
        assert!(matches!(
            fresh_store.verify_binding(&bound),
            Err(DomainError::Unauthenticated(_))
        ));
        fresh_store
            .verify_binding_if_present(&different_client)
            .unwrap();

        // Legacy v1 record (no `amsg.auth.session.head`) recovers when URLs match AND
        // honors any legacy `amsg.cli.profile_binding.v1` OAuth client_id before migration!
        let legacy_dir =
            std::env::temp_dir().join(format!("alkemio-cli-legacy-{}", uuid::Uuid::new_v4()));
        let legacy_store = FileSecureStore::new(legacy_dir.join("secrets.json")).unwrap();
        legacy_store
            .set(
                "amsg.auth.session.v1",
                &serde_json::to_string(&sess).unwrap(),
            )
            .unwrap();
        legacy_store
            .set(
                LEGACY_PROFILE_BINDING_KEY,
                &serde_json::to_string(&bound).unwrap(),
            )
            .unwrap();
        legacy_store.verify_binding(&bound).unwrap();
        legacy_store.verify_binding_if_present(&bound).unwrap();
        assert!(matches!(
            legacy_store.verify_binding(&different_graphql),
            Err(DomainError::InvalidConfig(_))
        ));
        assert!(matches!(
            legacy_store.verify_binding(&different_client),
            Err(DomainError::InvalidConfig(_))
        ));
        assert!(matches!(
            legacy_store.verify_binding_if_present(&different_client),
            Err(DomainError::InvalidConfig(_))
        ));

        let _ = fs::remove_dir_all(&dir);
        let _ = fs::remove_dir_all(&legacy_dir);
    }
}
