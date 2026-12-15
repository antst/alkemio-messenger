use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use amsg_auth::SecureStore;
use amsg_domain::{DomainError, DomainResult};
use serde::{Deserialize, Serialize};

const PROFILE_BINDING_KEY: &str = "amsg.cli.profile_binding.v1";

/// Persisted server/client identity bound to a CLI profile so a saved bearer token
/// can never be sent to a different `--homeserver`, `--graphql`, `--server-name`, or `--client-id`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProfileBinding {
    pub homeserver_url: String,
    pub graphql_url: String,
    pub server_name: String,
    pub client_id: String,
}

/// Exclusive OS advisory lock (`flock` / `LockFileEx`) guarding a CLI `--data-dir`
/// across separate processes so concurrent `amsg-cli` invocations cannot race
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
                "profile {} is currently locked by another amsg-cli process; wait for it to finish or use a separate --data-dir",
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

/// File-backed `SecureStore` for CLI sessions and dev/QA harnesses.
///
/// Persists secrets as JSON in `<data_dir>/secrets.json` using atomic temp-file
/// write-and-rename and `0600` permissions on Unix. Production native shells
/// MUST use OS keychains (`FfiSecureStore`), not this CLI adapter.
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

    pub fn save_binding(&self, binding: &ProfileBinding) -> DomainResult<()> {
        let raw = serde_json::to_string(binding)
            .map_err(|e| DomainError::Storage(format!("serialize profile binding: {e}")))?;
        self.set(PROFILE_BINDING_KEY, &raw)
    }

    pub fn load_binding(&self) -> DomainResult<Option<ProfileBinding>> {
        let Some(raw) = self.get(PROFILE_BINDING_KEY)? else {
            return Ok(None);
        };
        let binding = serde_json::from_str(&raw)
            .map_err(|e| DomainError::Storage(format!("corrupt profile binding: {e}")))?;
        Ok(Some(binding))
    }

    pub fn clear_binding(&self) -> DomainResult<()> {
        self.delete(PROFILE_BINDING_KEY)
    }

    /// Rejects restoring a saved session when the caller's target server/client differs
    /// from the profile's bound server/client.
    pub fn verify_binding(&self, expected: &ProfileBinding) -> DomainResult<()> {
        match self.load_binding()? {
            Some(bound) if bound == *expected => Ok(()),
            Some(bound) => Err(DomainError::InvalidConfig(format!(
                "profile server mismatch: saved session is bound to homeserver={} graphql={} server_name={} client_id={}, \
                 but command requested homeserver={} graphql={} server_name={} client_id={}; use a separate --data-dir or log out first",
                bound.homeserver_url,
                bound.graphql_url,
                bound.server_name,
                bound.client_id,
                expected.homeserver_url,
                expected.graphql_url,
                expected.server_name,
                expected.client_id
            ))),
            None => Err(DomainError::Unauthenticated(
                "profile has no server binding — run `amsg-cli login` first".into(),
            )),
        }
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

        fs::rename(&tmp_path, &self.path).map_err(|e| {
            let _ = fs::remove_file(&tmp_path);
            DomainError::Storage(format!("commit secrets file {}: {e}", self.path.display()))
        })?;
        Ok(())
    }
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
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn persists_overwrites_deletes_and_sets_0600_mode() {
        let dir = std::env::temp_dir().join(format!("amsg-cli-store-{}", uuid::Uuid::new_v4()));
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

    #[test]
    fn profile_lock_prevents_concurrent_access_and_binding_rejects_server_mismatch() {
        let dir = std::env::temp_dir().join(format!("amsg-cli-lock-{}", uuid::Uuid::new_v4()));
        let lock1 = ProfileLock::acquire(&dir).unwrap();
        assert!(matches!(
            ProfileLock::acquire(&dir),
            Err(DomainError::Unavailable(_))
        ));
        drop(lock1);
        let _lock2 = ProfileLock::acquire(&dir).unwrap();

        let store = FileSecureStore::new(dir.join("secrets.json")).unwrap();
        let bound = ProfileBinding {
            homeserver_url: "http://localhost:3620/".into(),
            graphql_url: "http://localhost:3620/graphql".into(),
            server_name: "localhost:3620".into(),
            client_id: "alkemio-messenger".into(),
        };
        store.save_binding(&bound).unwrap();
        store.verify_binding(&bound).unwrap();

        let different_graphql = ProfileBinding {
            graphql_url: "https://evil.example/graphql".into(),
            ..bound.clone()
        };
        assert!(matches!(
            store.verify_binding(&different_graphql),
            Err(DomainError::InvalidConfig(_))
        ));

        let _ = fs::remove_dir_all(&dir);
    }
}
