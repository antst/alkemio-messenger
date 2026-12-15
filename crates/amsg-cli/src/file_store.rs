use std::collections::BTreeMap;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use amsg_auth::SecureStore;
use amsg_domain::{DomainError, DomainResult};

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

        // Re-open in a fresh instance to verify on-disk persistence.
        let store2 = FileSecureStore::new(&secrets_path).unwrap();
        assert_eq!(store2.get("session").unwrap().as_deref(), Some("token-1"));

        store2.set("session", "token-2").unwrap();
        assert_eq!(store2.get("session").unwrap().as_deref(), Some("token-2"));

        store2.delete("session").unwrap();
        assert_eq!(store2.get("session").unwrap(), None);

        let _ = fs::remove_dir_all(&dir);
    }
}
