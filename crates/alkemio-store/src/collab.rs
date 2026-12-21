// SPDX-License-Identifier: EUPL-1.2

use alkemio_domain::{DocumentId, DomainError, DomainResult};
use rusqlite::{Connection, OptionalExtension, params};

use crate::{LocalStore, sql_err};

const SCHEMA: &str = "
PRAGMA synchronous = FULL;
CREATE TABLE IF NOT EXISTS collab_snapshots (
    document_id TEXT PRIMARY KEY,
    snapshot BLOB NOT NULL,
    writable INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS collab_journal (
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    document_id TEXT NOT NULL,
    payload BLOB NOT NULL
);
CREATE INDEX IF NOT EXISTS collab_journal_doc_seq ON collab_journal(document_id, seq);
";

#[derive(Default)]
pub struct CollabRows {
    pub snapshot: Option<Vec<u8>>,
    pub journal: Vec<(u64, Vec<u8>)>,
    pub writable: bool,
}

impl LocalStore {
    fn collab_conn(&self) -> DomainResult<std::sync::MutexGuard<'_, Option<Connection>>> {
        if self.is_retired() {
            return Err(DomainError::Unavailable(
                "local store retired by sign-out or shutdown".into(),
            ));
        }
        let mut slot = self
            .collab
            .lock()
            .map_err(|_| DomainError::Storage("collaboration database lock poisoned".into()))?;
        if slot.is_none() {
            let conn =
                Connection::open(self.account_dir.join("amsg-local.sqlite3")).map_err(sql_err)?;
            conn.execute_batch(SCHEMA).map_err(sql_err)?;
            let retired = self.retired.clone();
            let external = self.external_retired.clone();
            conn.commit_hook(Some(move || {
                retired.load(std::sync::atomic::Ordering::SeqCst)
                    || external.load(std::sync::atomic::Ordering::SeqCst)
            }));
            *slot = Some(conn);
        }
        Ok(slot)
    }

    pub fn load_collab(&self, id: DocumentId) -> DomainResult<CollabRows> {
        let id = id.0.to_string();
        let mut conn = self.collab_conn()?;
        let tx = conn.as_mut().unwrap().transaction().map_err(sql_err)?;
        let cached = tx
            .query_row(
                "SELECT snapshot, writable FROM collab_snapshots WHERE document_id = ?1",
                [&id],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()
            .map_err(sql_err)?;
        let mut stm = tx
            .prepare_cached(
                "SELECT seq, payload FROM collab_journal WHERE document_id = ?1 ORDER BY seq",
            )
            .map_err(sql_err)?;
        let journal = stm
            .query_map([id], |row| Ok((row.get(0)?, row.get(1)?)))
            .map_err(sql_err)?
            .collect::<Result<_, _>>()
            .map_err(sql_err)?;
        let (snapshot, writable) = cached.map_or((None, false), |(snapshot, writable)| {
            (Some(snapshot), writable)
        });
        Ok(CollabRows {
            snapshot,
            journal,
            writable,
        })
    }

    pub fn append_collab(&self, id: DocumentId, payload: &[u8]) -> DomainResult<u64> {
        let conn = self.collab_conn()?;
        let conn = conn.as_ref().unwrap();
        conn.execute(
            "INSERT INTO collab_journal(document_id, payload) VALUES (?1, ?2)",
            params![id.0.to_string(), payload],
        )
        .map_err(sql_err)?;
        Ok(conn.last_insert_rowid() as u64)
    }

    pub fn checkpoint_collab(
        &self,
        id: DocumentId,
        snapshot: &[u8],
        writable: bool,
        through: Option<u64>,
    ) -> DomainResult<()> {
        let id = id.0.to_string();
        let mut conn = self.collab_conn()?;
        let tx = conn.as_mut().unwrap().transaction().map_err(sql_err)?;
        tx.execute("INSERT INTO collab_snapshots(document_id, snapshot, writable) VALUES (?1, ?2, ?3)
            ON CONFLICT(document_id) DO UPDATE SET snapshot = excluded.snapshot, writable = excluded.writable",
            params![id, snapshot, writable]).map_err(sql_err)?;
        if let Some(seq) = through {
            tx.execute(
                "DELETE FROM collab_journal WHERE document_id = ?1 AND seq <= ?2",
                params![id, seq],
            )
            .map_err(sql_err)?;
        }
        tx.commit().map_err(sql_err)
    }

    pub fn discard_collab(&self, id: DocumentId) -> DomainResult<()> {
        let id = id.0.to_string();
        let mut conn = self.collab_conn()?;
        let tx = conn.as_mut().unwrap().transaction().map_err(sql_err)?;
        tx.execute("DELETE FROM collab_journal WHERE document_id = ?1", [&id])
            .map_err(sql_err)?;
        tx.execute("DELETE FROM collab_snapshots WHERE document_id = ?1", [&id])
            .map_err(sql_err)?;
        tx.commit().map_err(sql_err)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use uuid::Uuid;

    #[test]
    fn journal_survives_reopen_and_checkpoint_only_prunes_covered_entries() {
        let account = tempfile::tempdir().unwrap();
        let other_account = tempfile::tempdir().unwrap();
        let a = DocumentId(Uuid::from_u128(1));
        let b = DocumentId(Uuid::from_u128(2));
        let covered;
        {
            let store = LocalStore::open(account.path(), 0).unwrap();
            store.checkpoint_collab(a, &[1, 2], true, None).unwrap();
            covered = store.append_collab(a, &[3]).unwrap();
            store.append_collab(a, &[4]).unwrap();
            store.append_collab(b, &[5]).unwrap();
        }
        let store = LocalStore::open(account.path(), 0).unwrap();
        let loaded = store.load_collab(a).unwrap();
        assert_eq!(loaded.snapshot, Some(vec![1, 2]));
        assert!(loaded.writable);
        assert_eq!(
            loaded.journal.iter().map(|(_, p)| p[0]).collect::<Vec<_>>(),
            [3, 4]
        );
        store
            .checkpoint_collab(a, &[1, 2, 3], true, Some(covered))
            .unwrap();
        let loaded = store.load_collab(a).unwrap();
        assert_eq!(loaded.snapshot, Some(vec![1, 2, 3]));
        assert_eq!(loaded.journal.len(), 1);
        assert_eq!(loaded.journal[0].1, [4]);
        assert_eq!(store.load_collab(b).unwrap().journal[0].1, [5]);
        let isolated = LocalStore::open(other_account.path(), 0).unwrap();
        assert!(isolated.load_collab(a).unwrap().journal.is_empty());
        store.discard_collab(a).unwrap();
        assert!(store.load_collab(a).unwrap().snapshot.is_none());
        assert!(store.load_collab(a).unwrap().journal.is_empty());
        assert_eq!(store.load_collab(b).unwrap().journal.len(), 1);
        assert!(store.append_collab(a, &[6]).unwrap() > covered);
    }
}
