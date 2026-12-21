// SPDX-License-Identifier: EUPL-1.2

#![cfg(feature = "net")]

use std::sync::{Arc, Mutex};
use std::time::Duration;

use alkemio_auth::StaticTokenProvider;
use alkemio_collab::{DocumentSession, JournalStore, StoredDocument, memo::Memo};
use alkemio_domain::{
    CollabBanner, CollabIdentity, CollabPhase, CollabSaveState, CollabStatus, DocumentId,
    DocumentIntent, DomainResult, MemoCommand, MemoPoint, MemoSelection,
};
use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::watch;
use tokio_tungstenite::tungstenite::{
    Message,
    handshake::server::{Request, Response},
    protocol::{CloseFrame, frame::coding::CloseCode},
};
use tokio_tungstenite::{WebSocketStream, accept_hdr_async};
use url::Url;
use yrs::sync::SyncMessage;
use yrs::updates::{decoder::Decode, encoder::Encode};

const ID: DocumentId = DocumentId(uuid::Uuid::from_u128(2));
const FIXTURE: &[u8] = include_bytes!("fixtures/memo.v1");

#[derive(Default)]
struct MemoryStore(Mutex<MemoryState>);

#[derive(Default)]
struct MemoryState {
    document: StoredDocument,
    sequence: u64,
    checkpoints: usize,
}

impl JournalStore for MemoryStore {
    fn load(&self, id: DocumentId) -> DomainResult<StoredDocument> {
        assert_eq!(id, ID);
        let state = self.0.lock().unwrap();
        Ok(StoredDocument {
            snapshot: state.document.snapshot.clone(),
            journal: state.document.journal.clone(),
            writable: state.document.writable,
        })
    }

    fn append(&self, id: DocumentId, update: &[u8]) -> DomainResult<u64> {
        assert_eq!(id, ID);
        let mut state = self.0.lock().unwrap();
        state.sequence += 1;
        let seq = state.sequence;
        state.document.journal.push((seq, update.into()));
        Ok(seq)
    }

    fn checkpoint(
        &self,
        id: DocumentId,
        snapshot: &[u8],
        writable: bool,
        through: Option<u64>,
    ) -> DomainResult<()> {
        assert_eq!(id, ID);
        let mut state = self.0.lock().unwrap();
        state.checkpoints += 1;
        state.document.snapshot = Some(snapshot.into());
        state
            .document
            .journal
            .retain(|(seq, _)| Some(*seq) > through);
        state.document.writable = writable;
        Ok(())
    }

    fn discard(&self, id: DocumentId) -> DomainResult<()> {
        assert_eq!(id, ID);
        let mut state = self.0.lock().unwrap();
        state.document.snapshot = None;
        state.document.journal.clear();
        state.document.writable = false;
        Ok(())
    }
}

type Server = WebSocketStream<TcpStream>;

async fn accept(listener: &TcpListener) -> Server {
    let (stream, _) = tokio::time::timeout(Duration::from_secs(10), listener.accept())
        .await
        .unwrap()
        .unwrap();
    accept_hdr_async(stream, |req: &Request, response: Response| {
        assert_eq!(
            req.uri().path(),
            "/collab/00000000-0000-0000-0000-000000000002"
        );
        assert_eq!(req.uri().query(), Some("type=memo"));
        assert_eq!(
            req.headers().get("Authorization").unwrap(),
            "Bearer fixture-bearer"
        );
        Ok(response)
    })
    .await
    .unwrap()
}

async fn read(ws: &mut Server) -> Message {
    tokio::time::timeout(Duration::from_secs(10), ws.next())
        .await
        .expect("timed out receiving frame")
        .expect("connection closed")
        .unwrap()
}

async fn data(ws: &mut Server) -> Vec<u8> {
    match read(ws).await {
        Message::Binary(bytes) => bytes.to_vec(),
        frame => panic!("expected binary frame, received {frame:?}"),
    }
}

async fn send_sync(ws: &mut Server, msg: SyncMessage) {
    ws.send(Message::Binary(
        yrs::sync::Message::Sync(msg).encode_v1().into(),
    ))
    .await
    .unwrap();
}

async fn control(ws: &mut Server, value: Value) {
    let mut bytes = vec![3];
    bytes.extend(serde_json::to_vec(&value).unwrap());
    ws.send(Message::Binary(bytes.into())).await.unwrap();
}

async fn request(ws: &mut Server) -> String {
    loop {
        let bytes = data(ws).await;
        if bytes[0] == 4 {
            let frame: Value = serde_json::from_slice(&bytes[1..]).unwrap();
            assert_eq!(frame.as_object().unwrap().len(), 1);
            let id = frame["requestId"].as_str().unwrap();
            assert!(
                !id.is_empty()
                    && id.len() <= 64
                    && id
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
            );
            return id.into();
        }
        assert_eq!(bytes[0], 1, "expected awareness while waiting for barrier");
    }
}

async fn wait_for(session: &DocumentSession, predicate: impl Fn(CollabStatus) -> bool) {
    let mut changed = session.subscribe();
    tokio::time::timeout(Duration::from_secs(10), async {
        while !predicate(session.status()) {
            changed.changed().await.unwrap();
        }
    })
    .await
    .expect("expected session status");
}

fn open(origin: &Url, store: Arc<MemoryStore>, cancel: &watch::Sender<bool>) -> DocumentSession {
    DocumentSession::open(
        ID,
        DocumentIntent::Edit,
        origin,
        Arc::new(StaticTokenProvider::new("fixture-bearer")),
        store,
        CollabIdentity {
            name: "Native".into(),
            color: "#222222".into(),
        },
        cancel.subscribe(),
    )
    .unwrap()
}

async fn listen() -> (TcpListener, Url) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = Url::parse(&format!(
        "http://{}/graphql",
        listener.local_addr().unwrap()
    ))
    .unwrap();
    (listener, url)
}

async fn handshake(ws: &mut Server, mode: &str, reason: &str, seed: &[u8]) -> Vec<u8> {
    control(
        ws,
        json!({"kind":"admission","mode": mode, "reason":reason}),
    )
    .await;
    send_sync(ws, SyncMessage::SyncStep1(Default::default())).await;
    let step1 = data(ws).await;
    assert_eq!(&step1[..2], &[0, 0]);
    let reply = data(ws).await;
    send_sync(ws, SyncMessage::SyncStep2(seed.into())).await;
    reply
}

fn insert(session: &DocumentSession, text: &str) {
    let point = MemoPoint {
        segment: 0,
        cell: None,
        offset: 0,
    };
    session
        .command(
            session.snapshot().revision,
            MemoCommand::Replace {
                range: MemoSelection {
                    anchor: point.clone(),
                    head: point,
                },
                text: text.into(),
            },
        )
        .unwrap();
}

#[tokio::test]
async fn read_admission_sends_only_empty_step2_and_holds_recovered_edits() {
    let (listener, origin) = listen().await;
    let store = Arc::new(MemoryStore::default());
    store.checkpoint(ID, FIXTURE, true, None).unwrap();
    let mut local = Memo::default();
    local.apply(FIXTURE).unwrap();
    let point = MemoPoint {
        segment: 0,
        cell: None,
        offset: 0,
    };
    local
        .command(
            1,
            MemoCommand::Replace {
                range: MemoSelection {
                    anchor: point.clone(),
                    head: point,
                },
                text: "Offline ".into(),
            },
        )
        .unwrap();
    store.append(ID, &local.encode()).unwrap();
    let cancel = watch::channel(false).0;
    let session = open(&origin, store.clone(), &cancel);
    let mut ws = accept(&listener).await;
    assert!(
        tokio::time::timeout(Duration::from_millis(30), ws.next())
            .await
            .is_err(),
        "native sent a frame before admission"
    );
    assert_eq!(
        handshake(&mut ws, "read", "no-update-access", FIXTURE).await,
        [0, 1, 2, 0, 0]
    );
    wait_for(&session, |s| {
        s.banner == Some(CollabBanner::AccessChangedWithLocalEdits)
    })
    .await;
    assert!(session.status().has_unsaved_edits);
    assert!(!session.status().editable);
    assert!(session.markdown().contains("Offline"));
    assert_eq!(store.load(ID).unwrap().journal.len(), 1);
    // A second sync/update or durability frame would cause a terminal 1008.
    assert!(!matches!(ws.next().await, Some(Ok(Message::Binary(_)))));
}

#[tokio::test]
async fn only_correlated_persisted_replies_release_the_covered_journal_prefix() {
    let (listener, origin) = listen().await;
    let store = Arc::new(MemoryStore::default());
    let cancel = watch::channel(false).0;
    let session = Arc::new(open(&origin, store.clone(), &cancel));
    let mut ws = accept(&listener).await;
    handshake(&mut ws, "write", "", FIXTURE).await;
    let baseline = request(&mut ws).await;
    control(&mut ws, json!({"kind":"saved","version":1})).await;
    control(
        &mut ws,
        json!({"kind":"persisted","requestId":"other-client"}),
    )
    .await;
    control(&mut ws, json!({"kind":"room-user-change","users":2})).await;
    wait_for(&session, |s| s.users == 2).await;
    assert_eq!(session.status().save, CollabSaveState::Unconfirmed);
    control(&mut ws, json!({"kind":"persisted","requestId":baseline})).await;
    wait_for(&session, |s| s.save == CollabSaveState::Saved).await;
    insert(&session, "first ");
    assert_eq!(store.load(ID).unwrap().journal.len(), 1);
    assert_eq!(&data(&mut ws).await[..2], &[0, 2]);
    let flush = tokio::spawn({
        let session = session.clone();
        async move { session.persist().await }
    });
    let first = request(&mut ws).await;
    insert(&session, "second ");
    assert_eq!(&data(&mut ws).await[..2], &[0, 2]);
    control(&mut ws, json!({"kind":"persisted","requestId":first})).await;
    flush.await.unwrap().unwrap();
    assert_eq!(store.load(ID).unwrap().journal.len(), 1);
    assert_eq!(session.status().save, CollabSaveState::Saving);
    session.close().unwrap();
    let second = request(&mut ws).await;
    assert_ne!(first, second);
    control(&mut ws, json!({"kind":"persisted","requestId":second})).await;
    // The local awareness removal is sent before the normal close.
    assert_eq!(data(&mut ws).await[0], 1);
    assert!(matches!(read(&mut ws).await, Message::Close(_)));
    wait_for(&session, |s| s.phase == CollabPhase::Closed).await;
    assert!(store.load(ID).unwrap().journal.is_empty());
}

#[tokio::test]
async fn offline_close_reopens_and_drains_exactly_the_recovered_edit() {
    let (listener, origin) = listen().await;
    let address = listener.local_addr().unwrap();
    drop(listener);
    let store = Arc::new(MemoryStore::default());
    store.checkpoint(ID, FIXTURE, true, None).unwrap();
    let cancel = watch::channel(false).0;
    let session = open(&origin, store.clone(), &cancel);
    wait_for(&session, |s| s.phase == CollabPhase::Offline).await;
    assert!(session.status().editable);
    insert(&session, "recovered ");
    session.close().unwrap();
    wait_for(&session, |s| s.phase == CollabPhase::Closed).await;
    drop(session);
    let listener = TcpListener::bind(address).await.unwrap();
    let session = open(&origin, store.clone(), &cancel);
    assert!(session.markdown().contains("recovered"));
    let mut ws = accept(&listener).await;
    let contents = handshake(&mut ws, "write", "", FIXTURE).await;
    let yrs::sync::Message::Sync(SyncMessage::SyncStep2(update)) =
        yrs::sync::Message::decode_v1(&contents).unwrap()
    else {
        panic!("expected handshake diff")
    };
    let mut server = Memo::default();
    server.apply(&update).unwrap();
    assert!(server.markdown().contains("recovered"));
    let barrier = request(&mut ws).await;
    control(&mut ws, json!({"kind":"persisted","requestId": barrier})).await;
    wait_for(&session, |s| {
        s.banner == Some(CollabBanner::JournalRestored)
    })
    .await;
    assert!(store.load(ID).unwrap().journal.is_empty());
}

#[tokio::test]
async fn typed_end_and_bare_close_map_to_distinct_banners() {
    let cases = [
        (
            Some(("document-deleted", "terminal")),
            CloseCode::Policy,
            "document-deleted",
            CollabBanner::DocumentDeleted,
        ),
        (
            Some(("edits-not-saved", "terminal")),
            CloseCode::Policy,
            "edits-not-saved",
            CollabBanner::EditsNotSaved,
        ),
        (
            Some(("document-size-limit-exceeded", "manual")),
            CloseCode::Policy,
            "document-size-limit-exceeded",
            CollabBanner::SizeLimit,
        ),
        (
            Some(("content-refused", "manual")),
            CloseCode::Policy,
            "content-refused",
            CollabBanner::ContentRefused,
        ),
        (
            None,
            CloseCode::Policy,
            "forbidden",
            CollabBanner::Unavailable,
        ),
        (
            None,
            CloseCode::Again,
            "room-capacity-reached",
            CollabBanner::RoomFull,
        ),
    ];
    for (end, code, reason, banner) in cases {
        let (listener, origin) = listen().await;
        let cancel = watch::channel(false).0;
        let session = open(&origin, Arc::new(MemoryStore::default()), &cancel);
        let mut ws = accept(&listener).await;
        if let Some((code, disposition)) = end {
            control(&mut ws, json!({"kind":"session-end", "code":code, "disposition":disposition, "scope":"document"})).await;
        }
        let _ = ws
            .close(Some(CloseFrame {
                code,
                reason: reason.into(),
            }))
            .await;
        wait_for(&session, |s| s.banner == Some(banner)).await;
        assert!(!session.status().editable);
    }
}

#[tokio::test]
async fn read_reasons_surface_without_sending_content_or_barriers() {
    for (reason, banner) in [
        ("no-update-access", CollabBanner::NoEditPermission),
        ("multi-user-not-allowed", CollabBanner::SingleEditor),
    ] {
        let (listener, origin) = listen().await;
        let cancel = watch::channel(false).0;
        let session = open(&origin, Arc::new(MemoryStore::default()), &cancel);
        let mut ws = accept(&listener).await;
        assert_eq!(
            handshake(&mut ws, "read", reason, FIXTURE).await,
            [0, 1, 2, 0, 0]
        );
        assert_eq!(data(&mut ws).await[0], 1);
        wait_for(&session, |s| s.phase == CollabPhase::Live).await;
        assert_eq!(session.status().banner, Some(banner));
        assert!(session.status().view_only);
        session.persist().await.unwrap();
        session.close().unwrap();
        assert_eq!(data(&mut ws).await[0], 1);
        assert!(matches!(read(&mut ws).await, Message::Close(_)));
    }
}

#[tokio::test]
async fn reopening_during_drain_retains_the_transport_and_barrier() {
    let (listener, origin) = listen().await;
    let store = Arc::new(MemoryStore::default());
    let cancel = watch::channel(false).0;
    let session = open(&origin, store.clone(), &cancel);
    let mut ws = accept(&listener).await;
    handshake(&mut ws, "write", "", FIXTURE).await;
    let baseline = request(&mut ws).await;
    control(&mut ws, json!({"kind":"persisted","requestId":baseline})).await;
    wait_for(&session, |s| s.save == CollabSaveState::Saved).await;
    insert(&session, "draining ");
    assert_eq!(&data(&mut ws).await[..2], &[0, 2]);
    session.close().unwrap();
    let barrier = request(&mut ws).await;
    assert_eq!(session.status().phase, CollabPhase::Draining);
    assert!(session.reopen());
    assert_eq!(session.status().phase, CollabPhase::Live);
    insert(&session, "new window ");
    assert_eq!(&data(&mut ws).await[..2], &[0, 2]);
    control(&mut ws, json!({"kind":"persisted","requestId":barrier})).await;
    control(&mut ws, json!({"kind":"room-user-change","users":2})).await;
    wait_for(&session, |s| s.users == 2).await;
    assert!(session.status().editable);
    assert_eq!(store.load(ID).unwrap().journal.len(), 1);
    assert!(session.markdown().contains("new window"));
}

#[tokio::test]
async fn a_poisoned_durability_barrier_reconnects_and_replays_the_journal() {
    let (listener, origin) = listen().await;
    let store = Arc::new(MemoryStore::default());
    let cancel = watch::channel(false).0;
    let session = Arc::new(open(&origin, store.clone(), &cancel));
    let mut ws = accept(&listener).await;
    handshake(&mut ws, "write", "", FIXTURE).await;
    let baseline = request(&mut ws).await;
    control(&mut ws, json!({"kind":"persisted","requestId":baseline})).await;
    wait_for(&session, |s| s.save == CollabSaveState::Saved).await;
    insert(&session, "replay ");
    assert_eq!(&data(&mut ws).await[..2], &[0, 2]);
    let flush = tokio::spawn({
        let session = session.clone();
        async move { session.persist().await }
    });
    let bad = request(&mut ws).await;
    control(&mut ws, json!({
        "kind":"persist-failed","requestId":bad,"error":"a previous update from this session was not accepted"
    })).await;
    assert!(flush.await.unwrap().is_err());
    let mut ws = accept(&listener).await;
    assert_eq!(store.load(ID).unwrap().journal.len(), 1);
    let update = handshake(&mut ws, "write", "", FIXTURE).await;
    let yrs::sync::Message::Sync(SyncMessage::SyncStep2(update)) =
        yrs::sync::Message::decode_v1(&update).unwrap()
    else {
        panic!("expected handshake diff")
    };
    let mut server = Memo::default();
    server.apply(&update).unwrap();
    assert!(server.markdown().contains("replay"));
    let fresh = request(&mut ws).await;
    assert_ne!(bad, fresh);
    control(&mut ws, json!({"kind":"persisted","requestId":fresh})).await;
    wait_for(&session, |s| s.save == CollabSaveState::Saved).await;
    assert!(store.load(ID).unwrap().journal.is_empty());
}

#[tokio::test]
async fn remote_burst_checkpoints_once_before_a_dependent_local_edit() {
    let (listener, origin) = listen().await;
    let store = Arc::new(MemoryStore::default());
    let cancel = watch::channel(false).0;
    let session = open(&origin, store.clone(), &cancel);
    let mut ws = accept(&listener).await;
    handshake(&mut ws, "write", "", FIXTURE).await;
    let baseline = request(&mut ws).await;
    control(&mut ws, json!({"kind":"persisted","requestId":baseline})).await;
    wait_for(&session, |s| s.save == CollabSaveState::Saved).await;
    let before = store.0.lock().unwrap().checkpoints;
    let mut peer = Memo::default();
    peer.apply(FIXTURE).unwrap();
    let at = MemoPoint {
        segment: 0,
        cell: None,
        offset: 0,
    };
    for _ in 0..6 {
        peer.command(
            peer.snapshot().revision,
            MemoCommand::Replace {
                range: MemoSelection {
                    anchor: at.clone(),
                    head: at.clone(),
                },
                text: "web ".into(),
            },
        )
        .unwrap();
        send_sync(&mut ws, SyncMessage::Update(peer.encode())).await;
    }
    control(&mut ws, json!({"kind":"room-user-change","users":2})).await;
    wait_for(&session, |s| s.users == 2).await;
    assert_eq!(store.0.lock().unwrap().checkpoints, before);
    let at = MemoPoint { offset: 4, ..at };
    session
        .command(
            session.snapshot().revision,
            MemoCommand::Replace {
                range: MemoSelection {
                    anchor: at.clone(),
                    head: at,
                },
                text: "local ".into(),
            },
        )
        .unwrap();
    let stored = store.load(ID).unwrap();
    assert_eq!(store.0.lock().unwrap().checkpoints, before + 1);
    let mut replay = Memo::default();
    replay.apply(&stored.snapshot.unwrap()).unwrap();
    for (_, update) in stored.journal {
        replay.apply(&update).unwrap();
    }
    assert_eq!(session.markdown(), replay.markdown());
}
