// SPDX-License-Identifier: EUPL-1.2

use alkemio_domain::{CollabBanner, DocumentId, DocumentKind, DomainError, DomainResult};
use rusqlite::{Connection, OptionalExtension, params};

use crate::{LocalStore, sql_err};

pub(crate) const SCHEMA: &str = "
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
CREATE TABLE IF NOT EXISTS collab_documents (
    document_id TEXT PRIMARY KEY,
    kind TEXT,
    blocked TEXT
);
";

#[derive(Default)]
pub struct CollabRows {
    pub snapshot: Option<Vec<u8>>,
    pub journal: Vec<(u64, Vec<u8>)>,
    pub writable: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PendingCollabDocument {
    pub id: DocumentId,
    /// Legacy journals predate the type column and need a metadata lookup.
    pub kind: Option<DocumentKind>,
}
fn kind_name(kind: DocumentKind) -> &'static str {
    match kind {
        DocumentKind::Memo => "memo",
        DocumentKind::Whiteboard => "whiteboard",
    }
}
fn metadata_error(error: impl std::fmt::Display) -> DomainError {
    DomainError::Storage(format!("invalid collaboration metadata: {error}"))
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
            conn.pragma_update(None, "synchronous", "FULL")
                .map_err(sql_err)?;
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

    pub fn pending_collab_documents(&self) -> DomainResult<Vec<PendingCollabDocument>> {
        let conn = self.lock_read()?;
        let mut stmt = conn
            .prepare_cached(
                "SELECT j.document_id, d.kind FROM collab_journal j
                 LEFT JOIN collab_documents d ON d.document_id = j.document_id
                 WHERE d.blocked IS NULL
                 GROUP BY j.document_id
                 ORDER BY MIN(j.seq)",
            )
            .map_err(sql_err)?;
        let rows = stmt
            .query_map([], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, Option<String>>(1)?))
            })
            .map_err(sql_err)?;
        rows.map(|row| {
            let (id, kind) = row.map_err(sql_err)?;
            let id = DocumentId(uuid::Uuid::parse_str(&id).map_err(metadata_error)?);
            let kind = match kind.as_deref() {
                Some("memo") => Some(DocumentKind::Memo),
                Some("whiteboard") => Some(DocumentKind::Whiteboard),
                None => None,
                Some(other) => return Err(metadata_error(other)),
            };
            Ok(PendingCollabDocument { id, kind })
        })
        .collect()
    }

    pub fn remember_collab_kind(&self, id: DocumentId, kind: DocumentKind) -> DomainResult<()> {
        let _writer = self.lock()?;
        let conn = self.collab_conn()?;
        store_kind(conn.as_ref().unwrap(), id, kind)
    }

    pub fn collab_blocked(&self, id: DocumentId) -> DomainResult<Option<CollabBanner>> {
        let conn = self.collab_conn()?;
        let banner = conn
            .as_ref()
            .unwrap()
            .query_row(
                "SELECT blocked FROM collab_documents WHERE document_id = ?1",
                [id.0.to_string()],
                |row| row.get::<_, Option<String>>(0),
            )
            .optional()
            .map_err(sql_err)?
            .flatten();
        banner
            .map(|banner| serde_json::from_str(&banner).map_err(metadata_error))
            .transpose()
    }

    pub fn set_collab_blocked(
        &self,
        id: DocumentId,
        banner: Option<CollabBanner>,
    ) -> DomainResult<()> {
        let _writer = self.lock()?;
        let conn = self.collab_conn()?;
        let banner = banner
            .map(|banner| serde_json::to_string(&banner).map_err(metadata_error))
            .transpose()?;
        conn.as_ref()
            .unwrap()
            .execute(
                "INSERT INTO collab_documents(document_id,blocked) VALUES (?1,?2)
             ON CONFLICT(document_id) DO UPDATE SET blocked=excluded.blocked",
                params![id.0.to_string(), banner],
            )
            .map_err(sql_err)?;
        Ok(())
    }

    pub fn append_collab(&self, id: DocumentId, payload: &[u8]) -> DomainResult<u64> {
        self.append_collab_inner(id, None, payload)
    }

    pub fn append_collab_for(
        &self,
        id: DocumentId,
        kind: DocumentKind,
        payload: &[u8],
    ) -> DomainResult<u64> {
        self.append_collab_inner(id, Some(kind), payload)
    }

    fn append_collab_inner(
        &self,
        id: DocumentId,
        kind: Option<DocumentKind>,
        payload: &[u8],
    ) -> DomainResult<u64> {
        let _writer = self.lock()?;
        let mut conn = self.collab_conn()?;
        let tx = conn.as_mut().unwrap().transaction().map_err(sql_err)?;
        if let Some(kind) = kind {
            store_kind(&tx, id, kind)?;
        }
        tx.execute(
            "INSERT INTO collab_journal(document_id, payload) VALUES (?1, ?2)",
            params![id.0.to_string(), payload],
        )
        .map_err(sql_err)?;
        let seq = tx.last_insert_rowid() as u64;
        tx.commit().map_err(sql_err)?;
        Ok(seq)
    }

    pub fn checkpoint_collab(
        &self,
        id: DocumentId,
        snapshot: &[u8],
        writable: bool,
        through: Option<u64>,
    ) -> DomainResult<()> {
        let _writer = self.lock()?;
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
        let _writer = self.lock()?;
        let id = id.0.to_string();
        let mut conn = self.collab_conn()?;
        let tx = conn.as_mut().unwrap().transaction().map_err(sql_err)?;
        tx.execute("DELETE FROM collab_journal WHERE document_id = ?1", [&id])
            .map_err(sql_err)?;
        tx.execute("DELETE FROM collab_snapshots WHERE document_id = ?1", [&id])
            .map_err(sql_err)?;
        tx.execute("DELETE FROM collab_documents WHERE document_id = ?1", [&id])
            .map_err(sql_err)?;
        tx.commit().map_err(sql_err)
    }
}

fn store_kind(conn: &Connection, id: DocumentId, kind: DocumentKind) -> DomainResult<()> {
    conn.execute(
        "INSERT INTO collab_documents(document_id,kind) VALUES (?1,?2)
         ON CONFLICT(document_id) DO UPDATE SET kind=excluded.kind WHERE collab_documents.kind IS NULL",
        params![id.0.to_string(),kind_name(kind)],
    ).map_err(sql_err)?;
    let recorded = conn
        .query_row(
            "SELECT kind FROM collab_documents WHERE document_id=?1",
            [id.0.to_string()],
            |row| row.get::<_, String>(0),
        )
        .map_err(sql_err)?;
    if recorded != kind_name(kind) {
        return Err(DomainError::Storage(
            "collaboration journal has a different document type".into(),
        ));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use uuid::Uuid;

    #[test]
    fn journal_discovery_uses_the_committed_view_while_the_account_writes() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 0).unwrap();
        let id = DocumentId(Uuid::from_u128(1));
        assert!(store.pending_collab_documents().unwrap().is_empty());
        let writer = store.lock().unwrap();
        let transaction = writer.unchecked_transaction().unwrap();
        transaction
            .execute(
                "INSERT INTO collab_journal(document_id,payload) VALUES (?1,?2)",
                params![id.0.to_string(), &[0u8, 0]],
            )
            .unwrap();
        assert!(store.pending_collab_documents().unwrap().is_empty());
        transaction.commit().unwrap();
        assert_eq!(
            store.pending_collab_documents().unwrap(),
            [PendingCollabDocument { id, kind: None }]
        );
    }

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
