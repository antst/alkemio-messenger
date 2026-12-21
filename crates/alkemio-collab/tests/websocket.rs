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
    blocked: Option<CollabBanner>,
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
        state.blocked = None;
        Ok(())
    }

    fn blocked(&self, id: DocumentId) -> DomainResult<Option<CollabBanner>> {
        assert_eq!(id, ID);
        Ok(self.0.lock().unwrap().blocked)
    }

    fn set_blocked(&self, id: DocumentId, banner: Option<CollabBanner>) -> DomainResult<()> {
        assert_eq!(id, ID);
        self.0.lock().unwrap().blocked = banner;
        Ok(())
    }
}

type Server = WebSocketStream<TcpStream>;

async fn accept(listener: &TcpListener) -> Server {
    accept_for(listener, "type=memo").await
}

async fn accept_for(listener: &TcpListener, query: &str) -> Server {
    let (stream, _) = tokio::time::timeout(Duration::from_secs(10), listener.accept())
        .await
        .unwrap()
        .unwrap();
    accept_hdr_async(stream, |req: &Request, response: Response| {
        assert_eq!(
            req.uri().path(),
            "/collab/00000000-0000-0000-0000-000000000002"
        );
        assert_eq!(req.uri().query(), Some(query));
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

async fn board_awareness(ws: &mut Server, clock: u32, bounds: [u32; 4]) {
    use yrs::ClientID;
    use yrs::sync::{AwarenessUpdate, awareness::AwarenessUpdateEntry};
    let update=AwarenessUpdate{clients:[(ClientID::new(42),AwarenessUpdateEntry{clock,json:json!({"user":{"username":"Web Viewer","color":"#123456"},"pointer":{"x":28,"y":35,"tool":"laser"},"button":"down","viewportBounds":bounds,"selectedElementIds":{"rect":true}}).to_string().into()})].into()};
    ws.send(Message::Binary(
        yrs::sync::Message::Awareness(update).encode_v1().into(),
    ))
    .await
    .unwrap();
}
async fn board_ephemeral(ws: &mut Server, value: Value) {
    use yrs::encoding::write::Write;
    let mut bytes = vec![2];
    bytes.write_string(&value.to_string());
    ws.send(Message::Binary(bytes.into())).await.unwrap();
}

#[tokio::test]
async fn whiteboard_stays_read_only_and_pulls_scene_presence_follow_and_ephemera() {
    use alkemio_collab::{BoardSession, BoardViewer, board::Board};
    use alkemio_domain::{BoardCameraRequest, BoardEffect, BoardFrame, BoardRect};

    const RICH: &[u8] = include_bytes!("fixtures/board-viewer.v1");
    async fn pull(
        session: &BoardSession,
        view: &BoardViewer,
        since: &mut Option<u64>,
        test: impl Fn(&BoardFrame) -> bool,
    ) -> BoardFrame {
        let mut changed = session.subscribe();
        tokio::time::timeout(Duration::from_secs(10), async {
            loop {
                let frame = view.take_frame(*since).unwrap();
                *since = Some(frame.rev);
                if test(&frame) {
                    return frame;
                }
                changed.changed().await.unwrap();
            }
        })
        .await
        .expect("expected board frame")
    }

    let (listener, origin) = listen().await;
    let store = Arc::new(MemoryStore::default());
    store.0.lock().unwrap().document.snapshot = Some(RICH.into());
    let cancel = watch::channel(false).0;
    let identity = CollabIdentity {
        name: "Native Viewer".into(),
        color: "#112233".into(),
    };
    let session = BoardSession::open(
        ID,
        DocumentIntent::View,
        &origin,
        Arc::new(StaticTokenProvider::new("fixture-bearer")),
        store.clone(),
        identity,
        cancel.subscribe(),
    )
    .unwrap();
    let view = session.attach().unwrap();
    assert!(matches!(
        view.command(alkemio_domain::BoardCommand::SelectAll),
        Err(alkemio_domain::DomainError::Forbidden(_))
    ));
    let peer_window = session.attach().unwrap();
    let mut ws = accept_for(&listener, "type=whiteboard&mode=view").await;
    // Even a write admission from a server without a viewer slot must not
    // send cached content or ever request durable persistence.
    let response = handshake(&mut ws, "write", "", &[0, 0]).await;
    assert_eq!(response, [0, 1, 2, 0, 0]);
    let mut changed = session.subscribe();
    tokio::time::timeout(Duration::from_secs(10), async {
        while session.status().phase != CollabPhase::Live {
            changed.changed().await.unwrap();
        }
    })
    .await
    .unwrap();
    assert!(session.status().view_only && !session.status().editable);
    let mut rev = None;
    let full = pull(&session, &view, &mut rev, |frame| {
        frame.full && frame.upserts.len() == 15
    })
    .await;
    assert!(peer_window.take_frame(None).unwrap().full);

    let peer = Board::default();
    peer.apply(RICH).unwrap();
    let mut peer = peer;
    peer.patch("rect", [("x".into(), Some(json!(39)))].into())
        .unwrap();
    peer.delete("diamond", 1700000000002).unwrap();
    send_sync(&mut ws, SyncMessage::Update(peer.encode())).await;
    let delta = pull(&session, &view, &mut rev, |frame| {
        frame.removes.iter().any(|id| id == "diamond")
    })
    .await;
    assert!(!delta.full && delta.rev > full.rev);
    assert!(
        delta
            .upserts
            .iter()
            .any(|item| item.id == "rect" && item.x == 39.0)
    );

    board_awareness(&mut ws, 1, [10, 20, 110, 220]).await;
    let presence = pull(&session, &view, &mut rev, |frame| {
        frame
            .overlay
            .as_ref()
            .is_some_and(|o| !o.cursors.is_empty())
    })
    .await
    .overlay
    .unwrap();
    assert_eq!(presence.cursors[0].display_name, "Web Viewer");
    assert_eq!(presence.cursors[0].selected_element_ids, ["rect"]);
    assert_eq!(presence.laser_trails[0].points.len(), 1);
    view.follow(Some(42)).unwrap();
    let follow = pull(&session, &view, &mut rev, |frame| {
        frame.camera_request.is_some()
    })
    .await;
    assert_eq!(
        follow.camera_request,
        Some(BoardCameraRequest::FitRect {
            rect: BoardRect {
                x: 10.0,
                y: 20.0,
                width: 100.0,
                height: 200.0
            }
        })
    );
    board_awareness(&mut ws, 2, [12, 20, 112, 220]).await;
    let moved = pull(&session, &view, &mut rev, |frame| {
        frame.camera_request.is_some()
    })
    .await;
    assert!(matches!(moved.camera_request,Some(BoardCameraRequest::FitRect{rect}) if rect.x==12.0));
    assert!(
        peer_window
            .take_frame(None)
            .unwrap()
            .camera_request
            .is_none()
    );

    board_ephemeral(&mut ws,json!({"type":"EMOJI_REACTION","payload":{"id":"fixture-reaction","emoji":"👏","x":10,"y":40}})).await;
    let reaction = pull(&session, &view, &mut rev, |frame| !frame.effects.is_empty()).await;
    assert!(matches!(&reaction.effects[..],[BoardEffect::Reaction{emoji,..}] if emoji=="👏"));
    assert!(view.take_frame(rev).unwrap().effects.is_empty());
    board_ephemeral(&mut ws,json!({"type":"COUNTDOWN_TIMER","payload":{"remainingSeconds":20,"active":true,"startedBy":"Web Viewer"}})).await;
    let timer = pull(&session, &view, &mut rev, |frame| {
        frame.effects.contains(&BoardEffect::TimerChanged)
    })
    .await;
    assert_eq!(timer.overlay.unwrap().timer.unwrap().remaining_seconds, 20);

    view.set_viewport(BoardRect {
        x: 4.0,
        y: 5.0,
        width: 30.0,
        height: 40.0,
    })
    .unwrap();
    loop {
        let outgoing = data(&mut ws).await;
        assert_eq!(outgoing[0], 1, "a viewer only sends presence after sync");
        let mut reader = yrs::updates::decoder::DecoderV1::from(outgoing.as_slice());
        let message = yrs::sync::Message::decode(&mut reader).unwrap();
        let yrs::sync::Message::Awareness(message) = message else {
            panic!("expected awareness");
        };
        if message.clients.values().any(|entry| {
            serde_json::from_str::<Value>(&entry.json).unwrap()["viewportBounds"]
                == json!([4.0, 5.0, 34.0, 45.0])
        }) {
            break;
        }
    }
    let minimap = view.minimap().unwrap();
    assert_eq!(
        minimap.viewport,
        Some(BoardRect {
            x: 4.,
            y: 5.,
            width: 30.,
            height: 40.
        })
    );
    assert!(peer_window.minimap().unwrap().viewport.is_none());
    assert!(minimap.items.iter().any(|item| item.id == "rect"));
    let hit = view
        .find_text("frame")
        .unwrap()
        .into_iter()
        .find(|hit| hit.is_frame)
        .unwrap();
    view.fit_element(&hit.element_id).unwrap();
    let fitted = view.take_frame(rev).unwrap();
    assert_eq!(
        fitted.camera_request,
        Some(BoardCameraRequest::FitRect { rect: hit.bounds })
    );
    view.close().unwrap();
    assert!(peer_window.status().is_ok());
    peer_window.close().unwrap();
    loop {
        match read(&mut ws).await {
            Message::Close(_) => break,
            Message::Binary(bytes) => assert_eq!(bytes[0], 1),
            other => panic!("unexpected viewer frame: {other:?}"),
        }
    }
    let cached = store.load(ID).unwrap();
    assert!(cached.journal.is_empty() && !cached.writable);
    let restored = Board::default();
    restored.apply(&cached.snapshot.unwrap()).unwrap();
    assert_eq!(
        restored
            .elements()
            .iter()
            .find(|e| e.id == "rect")
            .unwrap()
            .fields["x"],
        json!(39)
    );
}

#[tokio::test]
async fn whiteboard_read_admission_never_uploads_nonempty_cached_state() {
    use alkemio_collab::BoardSession;
    const RICH: &[u8] = include_bytes!("fixtures/board-viewer.v1");
    let (listener, origin) = listen().await;
    let store = Arc::new(MemoryStore::default());
    store.0.lock().unwrap().document.snapshot = Some(RICH.into());
    let cancel = watch::channel(false).0;
    let session = BoardSession::open(
        ID,
        DocumentIntent::View,
        &origin,
        Arc::new(StaticTokenProvider::new("fixture-bearer")),
        store,
        CollabIdentity {
            name: "Reader".into(),
            color: "#112233".into(),
        },
        cancel.subscribe(),
    )
    .unwrap();
    let viewer = session.attach().unwrap();
    let mut ws = accept_for(&listener, "type=whiteboard&mode=view").await;
    assert_eq!(
        handshake(&mut ws, "read", "multi-user-not-allowed", &[0, 0]).await,
        [0, 1, 2, 0, 0]
    );
    assert_eq!(viewer.take_frame(None).unwrap().upserts.len(), 15);
    viewer.close().unwrap();
    loop {
        match read(&mut ws).await {
            Message::Close(_) => break,
            Message::Binary(bytes) => assert_eq!(bytes.first(), Some(&1)),
            other => panic!("unexpected whiteboard frame: {other:?}"),
        }
    }
}

fn edit_board(
    origin: &Url,
    store: Arc<MemoryStore>,
    cancel: &watch::Sender<bool>,
) -> alkemio_collab::BoardSession {
    alkemio_collab::BoardSession::open(
        ID,
        DocumentIntent::Edit,
        origin,
        Arc::new(StaticTokenProvider::new("fixture-bearer")),
        store,
        CollabIdentity {
            name: "Board Editor".into(),
            color: "#112233".into(),
        },
        cancel.subscribe(),
    )
    .unwrap()
}

async fn board_status(session: &alkemio_collab::BoardSession, test: impl Fn(CollabStatus) -> bool) {
    let mut changed = session.subscribe();
    tokio::time::timeout(Duration::from_secs(10), async {
        while !test(session.status()) {
            changed.changed().await.unwrap();
        }
    })
    .await
    .expect("expected whiteboard status");
}

fn board_rectangle(view: &alkemio_collab::BoardViewer) {
    use alkemio_domain::*;
    view.command(BoardCommand::SetTool {
        tool: BoardTool::Rectangle,
    })
    .unwrap();
    let sample = |phase, x, y| BoardPointerSample {
        position: BoardPoint { x, y },
        phase,
        device: BoardPointerDevice::Mouse,
        modifiers: BoardModifiers::default(),
        pressure: 0.5,
        predicted: false,
        click_count: 1,
    };
    view.pointer_batch(
        &[
            sample(BoardPointerPhase::Down, 10., 20.),
            sample(BoardPointerPhase::Up, 130., 90.),
        ],
        BoardCamera {
            origin: BoardPoint { x: 0., y: 0. },
            zoom: 1.,
        },
    )
    .unwrap();
}

#[tokio::test]
async fn whiteboard_journals_wire_updates_and_drains_only_on_correlated_persisted() {
    use alkemio_collab::board::Board;
    use yrs::encoding::read::Read;
    use yrs::updates::decoder::DecoderV1;

    let (listener, origin) = listen().await;
    let store = Arc::new(MemoryStore::default());
    let cancel = watch::channel(false).0;
    let session = edit_board(&origin, store.clone(), &cancel);
    let view = session.attach().unwrap();
    let mut ws = accept_for(&listener, "type=whiteboard").await;
    assert_eq!(
        handshake(&mut ws, "write", "", &[0, 0]).await,
        [0, 1, 2, 0, 0]
    );
    let baseline = request(&mut ws).await;
    control(&mut ws, json!({"kind":"persisted","requestId":baseline})).await;
    board_status(&session, |s| s.save == CollabSaveState::Saved && s.editable).await;
    board_rectangle(&view);
    let journal = store.load(ID).unwrap();
    assert_eq!(journal.journal.len(), 1);
    let doc = Board::default();
    doc.apply(&journal.journal[0].1).unwrap();
    assert_eq!(doc.elements().len(), 1);

    loop {
        let bytes = data(&mut ws).await;
        if bytes[0] == 0 {
            let yrs::sync::Message::Sync(SyncMessage::Update(update)) =
                yrs::sync::Message::decode_v1(&bytes).unwrap()
            else {
                panic!("expected a local board update");
            };
            assert_eq!(update, journal.journal[0].1);
            break;
        }
        assert_eq!(bytes[0], 1);
    }

    view.send_reaction("👍".into(), 17., 25.).unwrap();
    view.start_timer(1).unwrap();
    let mut events = Vec::new();
    while events.len() < 3 {
        let bytes = data(&mut ws).await;
        if bytes[0] == 2 {
            let mut reader = DecoderV1::from(&bytes[1..]);
            events.push(serde_json::from_slice::<Value>(reader.read_buf().unwrap()).unwrap());
        } else {
            assert_eq!(bytes[0], 1);
        }
    }
    assert_eq!(events[0]["payload"]["senderName"], "Board Editor");
    assert_eq!(events[0]["payload"]["emoji"], "👍");
    assert_eq!(events[1]["payload"]["remainingSeconds"], 1);
    assert_eq!(events[2]["payload"]["remainingSeconds"], 0);
    view.cancel_timer().unwrap();
    loop {
        let bytes = data(&mut ws).await;
        if bytes[0] == 2 {
            let mut reader = DecoderV1::from(&bytes[1..]);
            let event: Value = serde_json::from_slice(reader.read_buf().unwrap()).unwrap();
            assert_eq!(event["payload"]["active"], false);
            break;
        }
        assert_eq!(bytes[0], 1);
    }

    view.close().unwrap();
    let pending = request(&mut ws).await;
    assert_ne!(baseline, pending);
    control(&mut ws, json!({"kind":"persisted","requestId":baseline})).await;
    control(&mut ws, json!({"kind":"saved"})).await;
    assert_eq!(session.status().save, CollabSaveState::Saving);
    assert_eq!(store.load(ID).unwrap().journal.len(), 1);
    let reopened = session.attach().unwrap();
    assert_eq!(reopened.take_frame(None).unwrap().upserts.len(), 1);
    control(&mut ws, json!({"kind":"persisted","requestId":pending})).await;
    board_status(&session, |s| s.save == CollabSaveState::Saved).await;
    let stored = store.load(ID).unwrap();
    assert!(stored.journal.is_empty());
    assert!(stored.writable);
    reopened.close().unwrap();
}

#[tokio::test]
async fn whiteboard_offline_journal_reopens_and_read_admission_keeps_local_edits() {
    use alkemio_collab::board::Board;
    let (listener, origin) = listen().await;
    let store = Arc::new(MemoryStore::default());
    store.0.lock().unwrap().document.writable = true;
    let cancel = watch::channel(false).0;
    let session = edit_board(&origin, store.clone(), &cancel);
    let view = session.attach().unwrap();
    board_rectangle(&view);
    view.close().unwrap();
    drop(view);
    board_status(&session, |s| s.phase == CollabPhase::Closed).await;
    assert!(session.attach().is_none());
    assert_eq!(store.load(ID).unwrap().journal.len(), 1);
    // The closed session may have queued a TCP connection before close.
    drop(listener);
    let (listener, origin) = listen().await;
    let session = edit_board(&origin, store.clone(), &cancel);
    let view = session.attach().unwrap();
    assert_eq!(view.take_frame(None).unwrap().upserts.len(), 1);
    let mut ws = accept_for(&listener, "type=whiteboard").await;
    let update = handshake(&mut ws, "write", "", &[0, 0]).await;
    let yrs::sync::Message::Sync(SyncMessage::SyncStep2(update)) =
        yrs::sync::Message::decode_v1(&update).unwrap()
    else {
        panic!("expected replay during handshake");
    };
    let peer = Board::default();
    peer.apply(&update).unwrap();
    assert_eq!(peer.elements().len(), 1);
    let id = request(&mut ws).await;
    control(&mut ws, json!({"kind":"persisted","requestId":id})).await;
    board_status(&session, |s| {
        s.banner == Some(CollabBanner::JournalRestored)
    })
    .await;
    assert!(store.load(ID).unwrap().journal.is_empty());
    board_rectangle(&view);
    view.close().unwrap();
    drop(ws);
    board_status(&session, |s| s.phase == CollabPhase::Closed).await;
    assert_eq!(store.load(ID).unwrap().journal.len(), 1);

    let session = edit_board(&origin, store.clone(), &cancel);
    let view = session.attach().unwrap();
    let mut ws = accept_for(&listener, "type=whiteboard").await;
    assert_eq!(
        handshake(&mut ws, "read", "multi-user-not-allowed", &[0, 0]).await,
        [0, 1, 2, 0, 0]
    );
    board_status(&session, |s| {
        s.banner == Some(CollabBanner::AccessChangedWithLocalEdits)
    })
    .await;
    assert!(!view.status().unwrap().editable);
    assert_eq!(store.load(ID).unwrap().journal.len(), 1);
    assert!(!store.load(ID).unwrap().writable);
}

#[tokio::test]
async fn whiteboard_explicit_persist_waits_for_the_covering_reply() {
    let (listener, origin) = listen().await;
    let store = Arc::new(MemoryStore::default());
    let cancel = watch::channel(false).0;
    let session = edit_board(&origin, store.clone(), &cancel);
    let view = Arc::new(session.attach().unwrap());
    assert!(view.persist().await.is_err());
    let mut ws = accept_for(&listener, "type=whiteboard").await;
    assert_eq!(
        handshake(&mut ws, "write", "", &[0, 0]).await,
        [0, 1, 2, 0, 0]
    );
    let baseline = request(&mut ws).await;
    board_rectangle(&view);
    let caller = view.clone();
    let waiting = tokio::spawn(async move { caller.persist().await });
    loop {
        let bytes = data(&mut ws).await;
        if bytes[0] == 0 {
            assert_eq!(bytes[1], 2);
            break;
        }
        assert_eq!(bytes[0], 1);
    }
    control(&mut ws, json!({"kind":"persisted","requestId":baseline})).await;
    let save = request(&mut ws).await;
    assert_ne!(save, baseline);
    control(&mut ws, json!({"kind":"saved"})).await;
    control(&mut ws, json!({"kind":"persisted","requestId":baseline})).await;
    assert!(!waiting.is_finished());
    assert_eq!(store.load(ID).unwrap().journal.len(), 1);
    control(&mut ws, json!({"kind":"persisted","requestId":save})).await;
    tokio::time::timeout(Duration::from_secs(5), waiting)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    assert!(store.load(ID).unwrap().journal.is_empty());
    assert_eq!(view.status().unwrap().save, CollabSaveState::Saved);
    view.close().unwrap();
}

#[tokio::test]
async fn whiteboard_retry_resets_read_admission_presence_and_old_save_waiters() {
    let (listener, origin) = listen().await;
    let cancel = watch::channel(false).0;
    let session = edit_board(&origin, Arc::new(MemoryStore::default()), &cancel);
    let view = Arc::new(session.attach().unwrap());
    let mut ws = accept_for(&listener, "type=whiteboard").await;
    handshake(&mut ws, "read", "multi-user-not-allowed", &[0, 0]).await;
    board_awareness(&mut ws, 1, [10, 20, 110, 220]).await;
    board_ephemeral(&mut ws, json!({"type":"COUNTDOWN_TIMER","payload":{"remainingSeconds":20,"active":true,"startedBy":"Web Viewer"}})).await;
    control(&mut ws, json!({"kind":"room-user-change","users":2})).await;
    board_status(&session, |s| s.users == 2).await;
    assert_eq!(session.status().banner, Some(CollabBanner::SingleEditor));
    assert!(session.status().view_only);
    let overlay = view.take_frame(None).unwrap().overlay.unwrap();
    assert_eq!(overlay.cursors.len(), 1);
    assert!(overlay.timer.is_some());

    view.retry().unwrap();
    let mut ws = accept_for(&listener, "type=whiteboard").await;
    let status = session.status();
    assert_eq!(status.phase, CollabPhase::Connecting);
    assert_eq!(status.banner, None);
    assert_eq!(status.users, 0);
    assert!(!status.view_only);
    let overlay = view.take_frame(None).unwrap().overlay.unwrap_or_default();
    assert!(overlay.cursors.is_empty());
    assert!(overlay.timer.is_none());
    handshake(&mut ws, "write", "", &[0, 0]).await;
    let baseline = request(&mut ws).await;
    control(&mut ws, json!({"kind":"persisted","requestId":baseline})).await;
    board_status(&session, |s| s.save == CollabSaveState::Saved).await;
    assert!(session.status().editable);
    assert_eq!(session.status().banner, None);

    board_rectangle(&view);
    let caller = view.clone();
    let waiting = tokio::spawn(async move { caller.persist().await });
    while data(&mut ws).await[0] != 4 {}
    view.retry().unwrap();
    let _next = accept_for(&listener, "type=whiteboard").await;
    let result = tokio::time::timeout(Duration::from_secs(5), waiting)
        .await
        .unwrap()
        .unwrap();
    assert!(matches!(
        result,
        Err(alkemio_domain::DomainError::Network(_))
    ));
}

#[tokio::test]
async fn whiteboard_persist_preserves_terminal_errors_after_a_failed_barrier() {
    use alkemio_domain::DomainError;
    for (code, disposition, expected) in [
        (
            "forbidden",
            "terminal",
            DomainError::Forbidden(String::new()),
        ),
        (
            "document-size-limit-exceeded",
            "manual",
            DomainError::InvalidConfig(String::new()),
        ),
        (
            "content-refused",
            "terminal",
            DomainError::Protocol(String::new()),
        ),
        (
            "document-deleted",
            "terminal",
            DomainError::NotFound(String::new()),
        ),
    ] {
        let (listener, origin) = listen().await;
        let store = Arc::new(MemoryStore::default());
        let cancel = watch::channel(false).0;
        let session = edit_board(&origin, store.clone(), &cancel);
        let view = Arc::new(session.attach().unwrap());
        let mut ws = accept_for(&listener, "type=whiteboard").await;
        handshake(&mut ws, "write", "", &[0, 0]).await;
        let baseline = request(&mut ws).await;
        control(&mut ws, json!({"kind":"persisted","requestId":baseline})).await;
        board_status(&session, |s| s.save == CollabSaveState::Saved).await;

        board_rectangle(&view);
        let caller = view.clone();
        let waiting = tokio::spawn(async move { caller.persist().await });
        let barrier = loop {
            let frame = data(&mut ws).await;
            if frame[0] == 4 {
                break serde_json::from_slice::<Value>(&frame[1..]).unwrap();
            }
        };
        let reason = if code == "document-deleted" {
            "the room ended before the document could be persisted"
        } else {
            "the update this request covered was rejected"
        };
        control(
            &mut ws,
            json!({"kind":"persist-failed","requestId":barrier["requestId"],"error":reason}),
        )
        .await;
        if code == "forbidden" {
            // The close reason must also work if the peer only sees the close.
            ws.close(Some(CloseFrame {
                code: CloseCode::Policy,
                reason: code.into(),
            }))
            .await
            .unwrap();
        } else {
            control(
                &mut ws,
                json!({"kind":"session-end","code":code,"disposition":disposition}),
            )
            .await;
        }
        let result = tokio::time::timeout(Duration::from_secs(5), waiting)
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            std::mem::discriminant(&result.unwrap_err()),
            std::mem::discriminant(&expected),
            "{code}"
        );
        board_status(&session, |s| s.phase == CollabPhase::Ended).await;
        let error = view.persist().await.unwrap_err();
        assert_eq!(
            std::mem::discriminant(&error),
            std::mem::discriminant(&expected),
            "{code}"
        );
        assert_eq!(store.load(ID).unwrap().journal.len(), 1);
    }
}

#[tokio::test]
async fn whiteboard_persist_surfaces_a_rejected_token_as_forbidden() {
    use alkemio_domain::DomainError;
    use tokio_tungstenite::tungstenite::http::{Response, StatusCode};
    let (listener, origin) = listen().await;
    let cancel = watch::channel(false).0;
    let session = edit_board(&origin, Arc::new(MemoryStore::default()), &cancel);
    let view = session.attach().unwrap();
    let (socket, _) = tokio::time::timeout(Duration::from_secs(5), listener.accept())
        .await
        .unwrap()
        .unwrap();
    let result = accept_hdr_async(socket, |request: &Request, _| {
        assert_eq!(request.headers()["authorization"], "Bearer fixture-bearer");
        Err(Response::builder()
            .status(StatusCode::UNAUTHORIZED)
            .body(None)
            .unwrap())
    })
    .await;
    assert!(result.is_err());
    board_status(&session, |s| s.phase == CollabPhase::Ended).await;
    assert!(matches!(
        view.persist().await,
        Err(DomainError::Forbidden(_))
    ));
}

#[tokio::test]
async fn whiteboard_discard_and_reload_replace_the_unsaveable_document_for_all_windows() {
    use alkemio_domain::*;
    let (listener, origin) = listen().await;
    let store = Arc::new(MemoryStore::default());
    store.0.lock().unwrap().document.writable = true;
    let cancel = watch::channel(false).0;
    let session = edit_board(&origin, store.clone(), &cancel);
    let first = session.attach().unwrap();
    let second = session.attach().unwrap();
    board_rectangle(&first);
    let before = second.take_frame(None).unwrap();
    assert_eq!(before.upserts.len(), 1);
    let mut ws = accept_for(&listener, "type=whiteboard").await;
    assert_eq!(
        handshake(&mut ws, "read", "no-edit-permission", &[0, 0]).await,
        [0, 1, 2, 0, 0]
    );
    board_status(&session, |s| {
        s.banner == Some(CollabBanner::AccessChangedWithLocalEdits)
    })
    .await;
    assert_eq!(
        store.blocked(ID).unwrap(),
        Some(CollabBanner::AccessChangedWithLocalEdits)
    );
    assert!(store.load(ID).unwrap().snapshot.is_some());

    first.discard_local_edits().unwrap();
    let rows = store.load(ID).unwrap();
    assert!(rows.snapshot.is_none() && rows.journal.is_empty());
    assert_eq!(store.blocked(ID).unwrap(), None);
    assert!(!first.status().unwrap().has_unsaved_edits);
    let empty = second.take_frame(Some(before.rev)).unwrap();
    assert!(empty.full && empty.upserts.is_empty());

    first.reload_saved().unwrap();
    let mut ws = accept_for(&listener, "type=whiteboard").await;
    assert_eq!(
        handshake(
            &mut ws,
            "write",
            "",
            include_bytes!("fixtures/board-viewer.v1")
        )
        .await,
        [0, 1, 2, 0, 0]
    );
    let barrier = request(&mut ws).await;
    control(&mut ws, json!({"kind":"persisted","requestId":barrier})).await;
    board_status(&session, |s| s.save == CollabSaveState::Saved).await;
    let authoritative = second.take_frame(None).unwrap();
    assert!(authoritative.upserts.iter().any(|item| item.id == "rect"));
    assert!(
        authoritative
            .upserts
            .iter()
            .all(|item| item.id != before.upserts[0].id)
    );
    assert!(store.load(ID).unwrap().journal.is_empty());
}

#[tokio::test]
async fn losing_editability_removes_lifted_items_before_disabled_cancel() {
    use alkemio_domain::*;
    let (listener, origin) = listen().await;
    let store = Arc::new(MemoryStore::default());
    store.0.lock().unwrap().document.writable = true;
    let cancel = watch::channel(false).0;
    let session = edit_board(&origin, store.clone(), &cancel);
    let view = session.attach().unwrap();
    view.command(BoardCommand::SetTool {
        tool: BoardTool::Draw,
    })
    .unwrap();
    let sample = |phase, x| BoardPointerSample {
        position: BoardPoint { x, y: x },
        phase,
        device: BoardPointerDevice::Pen,
        modifiers: BoardModifiers::default(),
        pressure: 0.5,
        predicted: false,
        click_count: 1,
    };
    let camera = BoardCamera {
        origin: BoardPoint { x: 0., y: 0. },
        zoom: 1.,
    };
    view.pointer_batch(
        &[
            sample(BoardPointerPhase::Down, 5.),
            sample(BoardPointerPhase::Move, 25.),
        ],
        camera,
    )
    .unwrap();
    let preview = view.take_frame(None).unwrap();
    assert!(
        preview
            .upserts
            .iter()
            .any(|item| item.layer == BoardLayer::Lifted)
    );
    let mut ws = accept_for(&listener, "type=whiteboard").await;
    handshake(&mut ws, "read", "no-edit-permission", &[0, 0]).await;
    board_status(&session, |s| s.phase == CollabPhase::Live && !s.editable).await;
    let after = view.take_frame(Some(preview.rev)).unwrap();
    assert!(after.upserts.is_empty());
    let retained = view.take_frame(None).unwrap();
    assert!(retained.upserts.is_empty());
    assert!(matches!(
        view.pointer_batch(&[sample(BoardPointerPhase::Up, 25.)], camera),
        Err(DomainError::Forbidden(_))
    ));
    for _ in 0..2 {
        view.pointer_batch(&[sample(BoardPointerPhase::Cancel, 25.)], camera)
            .unwrap();
    }
    assert!(store.load(ID).unwrap().journal.is_empty());
}

#[tokio::test]
async fn closed_memo_and_whiteboard_replay_after_connectivity_returns() {
    use alkemio_collab::{BoardSession, board::Board};
    enum Drain {
        Memo(DocumentSession),
        Board(BoardSession),
    }
    for kind in ["memo", "whiteboard"] {
        let (listener, origin) = listen().await;
        let addr = listener.local_addr().unwrap();
        drop(listener);
        let store = Arc::new(MemoryStore::default());
        store.0.lock().unwrap().document.writable = true;
        let cancel = watch::channel(false).0;
        let drain = if kind == "memo" {
            store.checkpoint(ID, FIXTURE, true, None).unwrap();
            let session = open(&origin, store.clone(), &cancel);
            insert(&session, "pending memo");
            session.close().unwrap();
            wait_for(&session, |s| s.phase == CollabPhase::Closed).await;
            drop(session);
            Drain::Memo(
                DocumentSession::open_background(
                    ID,
                    &origin,
                    Arc::new(StaticTokenProvider::new("fixture-bearer")),
                    store.clone(),
                    cancel.subscribe(),
                )
                .unwrap(),
            )
        } else {
            let session = edit_board(&origin, store.clone(), &cancel);
            let view = session.attach().unwrap();
            board_rectangle(&view);
            view.close().unwrap();
            board_status(&session, |s| s.phase == CollabPhase::Closed).await;
            drop(session);
            Drain::Board(
                BoardSession::open_background(
                    ID,
                    &origin,
                    Arc::new(StaticTokenProvider::new("fixture-bearer")),
                    store.clone(),
                    cancel.subscribe(),
                )
                .unwrap(),
            )
        };
        match &drain {
            Drain::Memo(s) => wait_for(s, |s| s.phase == CollabPhase::Offline).await,
            Drain::Board(s) => board_status(s, |s| s.phase == CollabPhase::Offline).await,
        }
        assert_eq!(store.load(ID).unwrap().journal.len(), 1);
        let listener = TcpListener::bind(addr).await.unwrap();
        let mut ws = accept_for(&listener, &format!("type={kind}")).await;
        let reply = handshake(&mut ws, "write", "", &[0, 0]).await;
        let yrs::sync::Message::Sync(SyncMessage::SyncStep2(update)) =
            yrs::sync::Message::decode_v1(&reply).unwrap()
        else {
            panic!("expected journal replay in SyncStep2");
        };
        if kind == "memo" {
            let mut memo = Memo::default();
            memo.apply(&update).unwrap();
            assert!(memo.markdown().contains("pending memo"));
        } else {
            let board = Board::default();
            board.apply(&update).unwrap();
            assert_eq!(board.elements().len(), 1);
        }
        let bytes = data(&mut ws).await;
        assert_eq!(
            bytes[0], 4,
            "a headless session does not announce awareness"
        );
        let barrier: Value = serde_json::from_slice(&bytes[1..]).unwrap();
        assert_eq!(store.load(ID).unwrap().journal.len(), 1);
        control(
            &mut ws,
            json!({"kind":"persisted","requestId":barrier["requestId"]}),
        )
        .await;
        match &drain {
            Drain::Memo(s) => wait_for(s, |s| s.phase == CollabPhase::Closed).await,
            Drain::Board(s) => board_status(s, |s| s.phase == CollabPhase::Closed).await,
        }
        let rows = store.load(ID).unwrap();
        assert!(rows.journal.is_empty());
        assert!(rows.snapshot.is_some());
    }
}
