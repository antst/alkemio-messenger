use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use alkemio_auth::{InMemorySecureStore, OidcConfig, SecureStore};
use alkemio_core::{CoreEvent, EngineConfig, EnqueueMediaRequest, MessengerEngine};
use alkemio_domain::{
    ActorId, AuthSession, ChatFilter, DeviceId, DomainError, DomainResult, MatrixIdCodec, Mentions,
    MessageBody, MessageContent, MessageId, RoomId, SendState,
};
use serde_json::json;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use url::Url;
use uuid::Uuid;

#[derive(Debug, Clone)]
struct Req {
    method: String,
    path: String,
    auth: Option<String>,
    body: String,
}

async fn spawn_mock<F>(handler: F) -> (Url, Arc<Mutex<Vec<Req>>>)
where
    F: Fn(&Req) -> (u16, Vec<u8>) + Send + Sync + 'static,
{
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let recorded = Arc::new(Mutex::new(Vec::new()));
    let rec_clone = recorded.clone();
    let handler = Arc::new(handler);

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let rec = rec_clone.clone();
            let handler = handler.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 32 * 1024];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                    return;
                };
                let mut lines = head.lines();
                let req_line = lines.next().unwrap_or("");
                let mut parts = req_line.split_whitespace();
                let method = parts.next().unwrap_or("").to_string();
                let path = parts.next().unwrap_or("").to_string();
                let mut auth = None;
                let mut content_len = 0usize;
                for line in lines {
                    if let Some((k, v)) = line.split_once(':') {
                        if k.eq_ignore_ascii_case("authorization") {
                            auth = Some(v.trim().to_string());
                        } else if k.eq_ignore_ascii_case("content-length") {
                            content_len = v.trim().parse().unwrap_or(0);
                        }
                    }
                }
                let mut body = body_part.to_string();
                while body.len() < content_len {
                    let Ok(m) = socket.read(&mut buf).await else {
                        break;
                    };
                    if m == 0 {
                        break;
                    }
                    body.push_str(&String::from_utf8_lossy(&buf[..m]));
                }
                let r = Req {
                    method,
                    path,
                    auth,
                    body,
                };
                rec.lock().unwrap().push(r.clone());
                let (status, resp_body) = tokio::task::spawn_blocking(move || handler(&r))
                    .await
                    .unwrap();
                let header = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_body.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_body).await;
            });
        }
    });

    (Url::parse(&format!("http://{addr}")).unwrap(), recorded)
}

#[tokio::test]
async fn complete_login_verifies_identity_via_whoami_without_caller_actor_uuid() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let actor = ActorId(Uuid::new_v4());
    let user_str = codec.format_user(actor);
    let device_holder: Arc<Mutex<Option<String>>> = Arc::new(Mutex::new(None));
    let device_for_handler = device_holder.clone();
    let base_holder: Arc<Mutex<Option<String>>> = Arc::new(Mutex::new(None));
    let base_for_handler = base_holder.clone();

    let (base, recorded) = spawn_mock(move |req| {
        let base_url = base_for_handler.lock().unwrap().clone().unwrap();
        if req.path == "/_matrix/client/v1/auth_metadata" {
            let body = serde_json::to_vec(&json!({
                "issuer": base_url,
                "authorization_endpoint": format!("{base_url}oauth2/auth"),
                "token_endpoint": format!("{base_url}oauth2/token")
            }))
            .unwrap();
            (200, body)
        } else if req.path == "/oauth2/token" {
            let body = serde_json::to_vec(&json!({
                "access_token": "tok-verified",
                "token_type": "Bearer",
                "expires_in": 600,
                "refresh_token": "ref-verified"
            }))
            .unwrap();
            (200, body)
        } else if req.path == "/_matrix/client/v3/account/whoami" {
            assert_eq!(req.auth.as_deref(), Some("Bearer tok-verified"));
            let dev = device_for_handler.lock().unwrap().clone().unwrap();
            let body = serde_json::to_vec(&json!({
                "user_id": user_str,
                "device_id": dev
            }))
            .unwrap();
            (200, body)
        } else {
            (404, b"{}".to_vec())
        }
    })
    .await;
    *base_holder.lock().unwrap() = Some(base.to_string());

    let tmp = tempfile::tempdir().unwrap();
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine = MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap();

    // Unauthenticated reads must fail before login.
    assert!(matches!(
        engine.cached_conversations(&ChatFilter::All, false),
        Err(DomainError::Unauthenticated(_))
    ));

    let login_req = engine.begin_login().await.unwrap();
    *device_holder.lock().unwrap() = Some(login_req.device_id.0.clone());

    let session = engine
        .complete_login("auth-code-1", &login_req.state)
        .await
        .unwrap();
    assert_eq!(session.actor_id, actor);
    assert_eq!(session.device_id, login_req.device_id);
    assert!(
        recorded
            .lock()
            .unwrap()
            .iter()
            .any(|r| r.path == "/oauth2/token" && r.body.contains("code=auth-code-1"))
    );
}

#[tokio::test]
async fn outbox_failure_marks_echo_failed_and_media_retry_reuses_uploaded_mxc() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let confirmed_id = MessageId(Uuid::now_v7());
    let confirmed_str = codec.format_event(confirmed_id);
    let media_id = Uuid::new_v4();
    let mxc_str = format!("mxc://alkem.io/{media_id}");

    let fail_send = Arc::new(AtomicBool::new(true));
    let fail_send_clone = fail_send.clone();
    let upload_count = Arc::new(AtomicUsize::new(0));
    let upload_count_clone = upload_count.clone();

    let (base, _) = spawn_mock(move |req| {
        if req.method == "POST" && req.path.starts_with("/_matrix/media/v3/upload") {
            upload_count_clone.fetch_add(1, Ordering::SeqCst);
            let body = serde_json::to_vec(&json!({ "content_uri": mxc_str })).unwrap();
            (200, body)
        } else if req.method == "PUT" && req.path.contains("/send/m.room.message/") {
            if fail_send_clone.load(Ordering::SeqCst) {
                (
                    500,
                    b"{\"errcode\":\"M_UNKNOWN\",\"error\":\"transient\"}".to_vec(),
                )
            } else {
                let body = serde_json::to_vec(&json!({ "event_id": confirmed_str })).unwrap();
                (200, body)
            }
        } else if req.path == "/_matrix/client/v3/logout" {
            (200, b"{}".to_vec())
        } else {
            (404, b"{}".to_vec())
        }
    })
    .await;

    let tmp = tempfile::tempdir().unwrap();
    let upload_file = tmp.path().join("photo.png");
    std::fs::write(&upload_file, b"fake-png-data").unwrap();

    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine = MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap();
    let mut events = engine.subscribe();

    let actor1 = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor1,
            matrix_user_id: codec.format_user(actor1),
            device_id: DeviceId("dev-1".into()),
            access_token: "tok-1".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let room_id = RoomId(Uuid::new_v4());
    {
        let acct_dir = alkemio_core::account_storage_dir(
            tmp.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor1,
        );
        let acct_store = alkemio_store::LocalStore::open(&acct_dir, 1024 * 1024).unwrap();
        acct_store
            .upsert_room(&alkemio_domain::RoomSummary {
                id: room_id,
                matrix_room_id: codec.format_room(room_id),
                kind: alkemio_domain::RoomKind::Direct,
                title: "Upload Room".into(),
                topic: None,
                avatar_mxc: None,
                avatar_monogram: "UR".into(),
                avatar_color_index: 0,
                unread_count: 0,
                highlight_count: 0,
                last_message_id: None,
                last_message_preview: None,
                last_message_ts_ms: None,
                typing_actors: vec![],
                typing_names: Vec::new(),
                is_pinned: false,
                is_muted: false,
                is_archived: false,
                is_marked_unread: false,
                draft_text: None,
                peer_presence: None,
                fully_read_event_id: None,
                fully_read_up_to_ts_ms: None,
                peer_read_event_id: None,
                peer_read_up_to_ts_ms: None,
                direct_peer_id: None,
                is_virtual_contributor: false,
                active_call_id: None,
                active_call_participants: vec![],
                active_call_memberships: vec![],
                folder_ids: Vec::new(),
                context: None,
                capabilities: alkemio_domain::RoomCapabilities::default(),
            })
            .unwrap();
    }
    let receipt = engine
        .enqueue_media_message(EnqueueMediaRequest {
            room_id,
            local_path: upload_file.to_string_lossy().to_string(),
            filename: "photo.png".into(),
            mime_type: "image/png".into(),
            caption: Some(MessageBody {
                plain: "Check this".into(),
                html: None,
                mentions: Mentions::default(),
            }),
            is_voice_note: false,
            reply_to: None,
            thread_root: None,
            clear_draft_rev: None,
            expected_membership_gen: None,
        })
        .await
        .unwrap();

    // Wait for upload to succeed and send to fail -> echo must show SendState::Failed.
    let mut saw_failed = false;
    for _ in 0..30 {
        let tl = engine.cached_timeline(room_id, None, 10).unwrap();
        if tl.len() == 1 && tl[0].send_state == SendState::Failed {
            saw_failed = true;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert!(
        saw_failed,
        "failed media echo did not transition to SendState::Failed"
    );
    assert_eq!(upload_count.load(Ordering::SeqCst), 1);

    // Allow send to succeed and retry the failed outbox item -> MUST NOT upload a second time!
    fail_send.store(false, Ordering::SeqCst);
    engine.retry_outbox_item(receipt.txn_id).await.unwrap();

    let mut promoted = false;
    for _ in 0..30 {
        let tl = engine.cached_timeline(room_id, None, 10).unwrap();
        if tl.len() == 1 && tl[0].id == confirmed_id && tl[0].send_state == SendState::Sent {
            match &tl[0].content {
                MessageContent::Image { media, .. } => {
                    assert_eq!(media.mxc_uri, format!("mxc://alkem.io/{media_id}"));
                }
                other => panic!("expected Image, got {other:?}"),
            }
            promoted = true;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert!(promoted, "retried media echo was not promoted to Sent");
    assert_eq!(
        upload_count.load(Ordering::SeqCst),
        1,
        "media retry re-uploaded file instead of reusing persisted MXC URI"
    );

    // Verify TimelineUpdated broadcast occurred.
    let mut saw_timeline = false;
    while let Ok(ev) = events.try_recv() {
        if matches!(ev, CoreEvent::TimelineUpdated { room_id: rid } if rid == room_id) {
            saw_timeline = true;
        }
    }
    assert!(saw_timeline);

    // Logout must isolate account state and block cached reads.
    engine.logout().await.unwrap();
    assert!(matches!(
        engine.cached_timeline(room_id, None, 10),
        Err(DomainError::Unauthenticated(_))
    ));

    // Logging in as a second actor must NOT see actor1's cached timeline.
    let actor2 = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor2,
            matrix_user_id: codec.format_user(actor2),
            device_id: DeviceId("dev-2".into()),
            access_token: "tok-2".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    assert!(
        engine
            .cached_timeline(room_id, None, 10)
            .unwrap()
            .is_empty()
    );
}

#[tokio::test]
async fn call_rejoin_failure_orders_cancel_and_leave_retry_are_safe() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let delay1 = Uuid::new_v4().to_string();
    let delay2 = Uuid::new_v4().to_string();
    let d1 = delay1.clone();
    let d2 = delay2.clone();
    let join_num = Arc::new(AtomicUsize::new(0));
    let join_num_clone = join_num.clone();
    let fail_sfu = Arc::new(AtomicBool::new(false));
    let fail_sfu_clone = fail_sfu.clone();
    let fail_cancel = Arc::new(AtomicBool::new(false));
    let fail_cancel_clone = fail_cancel.clone();
    let fail_leave = Arc::new(AtomicBool::new(true));
    let fail_leave_clone = fail_leave.clone();
    let base_holder: Arc<Mutex<Option<String>>> = Arc::new(Mutex::new(None));
    let base_for_handler = base_holder.clone();

    let (base, recorded) = spawn_mock(move |req| {
        let base_url = base_for_handler.lock().unwrap().clone().unwrap();
        if req.path == "/_matrix/client/unstable/org.matrix.msc4143/rtc/transports" {
            let body = serde_json::to_vec(&json!({
                "rtc_transports": [{ "type": "livekit", "livekit_service_url": base_url }]
            }))
            .unwrap();
            (200, body)
        } else if req.path.ends_with("/openid/request_token") {
            let body = serde_json::to_vec(&json!({
                "access_token": "oid",
                "token_type": "Bearer",
                "matrix_server_name": "alkem.io",
                "expires_in": 3600
            }))
            .unwrap();
            (200, body)
        } else if req.path == "/sfu/get" {
            if fail_sfu_clone.load(Ordering::SeqCst) {
                return (503, b"{\"error\":\"sfu unavailable\"}".to_vec());
            }
            let body = serde_json::to_vec(&json!({
                "url": "wss://livekit.alkem.io",
                "jwt": "lk-jwt"
            }))
            .unwrap();
            (200, body)
        } else if req
            .path
            .contains("/delayed_event/org.matrix.msc3401.call.member/")
        {
            let idx = join_num_clone.fetch_add(1, Ordering::SeqCst);
            let did = if idx == 0 { d1.clone() } else { d2.clone() };
            (
                200,
                serde_json::to_vec(&json!({ "delay_id": did })).unwrap(),
            )
        } else if req.path.contains("/state/org.matrix.msc3401.call.member/") {
            if req.body == "{}" && fail_leave_clone.load(Ordering::SeqCst) {
                (500, b"{\"errcode\":\"M_UNKNOWN\"}".to_vec())
            } else {
                (
                    200,
                    b"{\"event_id\":\"$01960f0c-6c2d-7a2b-8f1e-123456789abc\"}".to_vec(),
                )
            }
        } else if req.path
            == format!("/_matrix/client/unstable/org.matrix.msc4140/delayed_events/{d1}/cancel")
        {
            if fail_cancel_clone.load(Ordering::SeqCst) {
                (500, b"{\"errcode\":\"M_UNKNOWN\"}".to_vec())
            } else {
                (200, b"{}".to_vec())
            }
        } else if req.path
            == format!("/_matrix/client/unstable/org.matrix.msc4140/delayed_events/{d2}/send")
        {
            if fail_leave_clone.load(Ordering::SeqCst) {
                (500, b"{\"errcode\":\"M_UNKNOWN\"}".to_vec())
            } else {
                (200, b"{}".to_vec())
            }
        } else {
            (404, b"{}".to_vec())
        }
    })
    .await;
    *base_holder.lock().unwrap() = Some(base.to_string());

    let tmp = tempfile::tempdir().unwrap();
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine = MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap();
    let actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-call".into()),
            access_token: "tok-call".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let room_id = RoomId(Uuid::new_v4());
    let c1 = engine.join_call(room_id, "call-1").await.unwrap();
    assert_eq!(c1.delayed_leave_id.as_deref(), Some(delay1.as_str()));

    // Failure order 1: SFU token exchange fails -> MUST NOT cancel delay1 or drop c1 handle.
    fail_sfu.store(true, Ordering::SeqCst);
    assert!(engine.join_call(room_id, "call-sfu-fail").await.is_err());
    assert!(!recorded.lock().unwrap().iter().any(|r| {
        r.path
            == format!("/_matrix/client/unstable/org.matrix.msc4140/delayed_events/{delay1}/cancel")
    }));
    fail_sfu.store(false, Ordering::SeqCst);

    // Failure order 2: cancel(delay1) returns 500 -> MUST abort rejoin without publishing call-2.
    fail_cancel.store(true, Ordering::SeqCst);
    let count_before = join_num.load(Ordering::SeqCst);
    assert!(engine.join_call(room_id, "call-cancel-fail").await.is_err());
    assert_eq!(join_num.load(Ordering::SeqCst), count_before);
    fail_cancel.store(false, Ordering::SeqCst);

    // Now rejoin succeeds: cancels delay1, publishes call-2 with delay2.
    let c2 = engine.join_call(room_id, "call-2").await.unwrap();
    assert_eq!(c2.delayed_leave_id.as_deref(), Some(delay2.as_str()));
    assert!(recorded.lock().unwrap().iter().any(|r| {
        r.path
            == format!("/_matrix/client/unstable/org.matrix.msc4140/delayed_events/{delay1}/cancel")
    }));

    // Failed leave retains handle so a retry succeeds.
    assert!(engine.leave_call(room_id).await.is_err());
    fail_leave.store(false, Ordering::SeqCst);
    engine.leave_call(room_id).await.unwrap();
    assert!(recorded.lock().unwrap().iter().any(|r| {
        r.path
            == format!("/_matrix/client/unstable/org.matrix.msc4140/delayed_events/{delay2}/send")
    }));
}

#[tokio::test]
async fn room_reconcile_backfills_across_multiple_pages_and_retries_after_failure() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_id = RoomId(Uuid::new_v4());
    let sender = ActorId(Uuid::new_v4());
    let sender_str = codec.format_user(sender);

    let ev1 = MessageId(Uuid::now_v7());
    let ev2 = MessageId(Uuid::now_v7());
    let ev3 = MessageId(Uuid::now_v7());
    let e1 = codec.format_event(ev1);
    let e2 = codec.format_event(ev2);
    let e3 = codec.format_event(ev3);

    let fail_first_fetch = Arc::new(AtomicBool::new(true));
    let fail_clone = fail_first_fetch.clone();
    let messages_requests = Arc::new(AtomicUsize::new(0));
    let messages_requests_clone = messages_requests.clone();

    let (base, _) = spawn_mock(move |req| {
        if req.method == "GET" && req.path.contains("/messages?") {
            messages_requests_clone.fetch_add(1, Ordering::SeqCst);
            if fail_clone.swap(false, Ordering::SeqCst) {
                return (503, b"{\"errcode\":\"M_UNKNOWN\"}".to_vec());
            }
            if req.path.contains("from=page2") {
                let body = serde_json::to_vec(&json!({
                    "chunk": [{
                        "type": "m.room.message",
                        "event_id": e1,
                        "sender": sender_str,
                        "origin_server_ts": 1000,
                        "content": { "msgtype": "m.text", "body": "msg-1" }
                    }]
                }))
                .unwrap();
                (200, body)
            } else {
                let body = serde_json::to_vec(&json!({
                    "chunk": [
                        {
                            "type": "m.room.message",
                            "event_id": e3,
                            "sender": sender_str,
                            "origin_server_ts": 3000,
                            "content": { "msgtype": "m.text", "body": "msg-3" }
                        },
                        {
                            "type": "m.room.message",
                            "event_id": e2,
                            "sender": sender_str,
                            "origin_server_ts": 2000,
                            "content": { "msgtype": "m.text", "body": "msg-2" }
                        }
                    ],
                    "end": "page2"
                }))
                .unwrap();
                (200, body)
            }
        } else {
            (404, b"{}".to_vec())
        }
    })
    .await;

    let tmp = tempfile::tempdir().unwrap();
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine = MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap();
    let actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-rec".into()),
            access_token: "tok-rec".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            tmp.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Group,
            title: "Reconcile Room".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: None,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();
    // Seed a prior synced anchor (`ev1`) so this exercises incremental multi-page catch-up
    // across `page1` (ev3, ev2) -> `page2` (ev1).
    acct_store
        .complete_room_reconcile(alkemio_store::RoomReconcileCommit {
            room_id,
            items: &[],
            event_timestamps: &[],
            missing_events: &[],
            rechecked_fully_read: alkemio_store::FullyReadRecheckOutcome::NotRequested,
            relation_links: &[],
            redacted_reactions: &[],
            newest_event_id: Some(ev1),
            expected_fence: None,
            max_event_write_seq: None,
            cleared_targets: &[],
        })
        .unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();

    // First reconcile hits 503 -> room MUST remain dirty.
    engine.reconcile_pending_rooms().await.unwrap();
    assert_eq!(acct_store.list_dirty_rooms().unwrap(), vec![room_id]);
    assert_eq!(messages_requests.load(Ordering::SeqCst), 1);

    // Second reconcile catches up BOTH pages (ev3, ev2, ev1) until reaching anchor `ev1`
    // and clears dirty flag.
    engine.reconcile_pending_rooms().await.unwrap();
    assert!(acct_store.list_dirty_rooms().unwrap().is_empty());
    assert_eq!(messages_requests.load(Ordering::SeqCst), 3);
    let tl = engine.cached_timeline(room_id, None, 10).unwrap();
    assert_eq!(tl.len(), 3);
    assert_eq!(tl[0].id, ev1);
    assert_eq!(tl[1].id, ev2);
    assert_eq!(tl[2].id, ev3);

    // Cold initial reconcile (`stop_at == None`) fetches ONLY 1 recent page instead of
    // crawling multi-year history (older pages load lazily on scroll via `fetch_room_history`).
    let before_cold = messages_requests.load(Ordering::SeqCst);
    acct_store.clear_room_sync_state(room_id).unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();
    engine.reconcile_pending_rooms().await.unwrap();
    assert_eq!(
        messages_requests.load(Ordering::SeqCst) - before_cold,
        1,
        "cold initial reconcile must issue exactly one /messages page request"
    );
    assert!(acct_store.list_dirty_rooms().unwrap().is_empty());
    assert_eq!(
        acct_store.get_last_synced_event_id(room_id).unwrap(),
        Some(ev3)
    );
}

#[tokio::test]
async fn sync_to_cache_refreshes_older_edited_message_and_drops_departed_rooms() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_id = RoomId(Uuid::new_v4());
    let room_str = codec.format_room(room_id);
    let actor = ActorId(Uuid::new_v4());
    let user_str = codec.format_user(actor);
    let old_ev = MessageId(Uuid::now_v7());
    let edit_ev = MessageId(Uuid::now_v7());
    let old_ev_str = codec.format_event(old_ev);
    let edit_ev_str = codec.format_event(edit_ev);
    let sync_step = Arc::new(AtomicUsize::new(0));
    let sync_step_clone = sync_step.clone();

    let (base, _) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            let body = serde_json::to_vec(&json!({
                "versions": ["v1.11"],
                "unstable_features": { "org.matrix.simplified_msc3575": true }
            }))
            .unwrap();
            (200, body)
        } else if req
            .path
            .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        {
            let step = sync_step_clone.fetch_add(1, Ordering::SeqCst);
            if step == 0 {
                let body = serde_json::to_vec(&json!({
                    "pos": "1",
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                    "rooms": {
                        room_str.clone(): {
                            "name": "Sync Test",
                            "initial": true,
                            "required_state": [{
                                "type": "m.room.create",
                                "state_key": "",
                                "sender": user_str,
                                "origin_server_ts": 1000,
                                "event_id": "$01960f0c-6c2d-7a2b-8f1e-000000000001",
                                "content": {}
                            }],
                            "timeline": [{
                                "type": "m.room.message",
                                "event_id": old_ev_str,
                                "sender": user_str,
                                "origin_server_ts": 1000,
                                "content": { "msgtype": "m.text", "body": "v1 original" }
                            }]
                        }
                    }
                }))
                .unwrap();
                (200, body)
            } else if step == 1 {
                let body = serde_json::to_vec(&json!({
                    "pos": "2",
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                    "rooms": {
                        room_str.clone(): {
                            "timeline": [{
                                "type": "m.room.message",
                                "event_id": edit_ev_str,
                                "sender": user_str,
                                "origin_server_ts": 2000,
                                "content": {
                                    "msgtype": "m.text",
                                    "body": "* v2 edited",
                                    "m.new_content": { "msgtype": "m.text", "body": "v2 edited" },
                                    "m.relates_to": {
                                        "rel_type": "m.replace",
                                        "event_id": old_ev_str
                                    }
                                }
                            }]
                        }
                    }
                }))
                .unwrap();
                (200, body)
            } else if step == 2 {
                // Step 2: user leaves the room (MSC4186 delivers membership transitions in `required_state`)
                // -> must drop room and clear sync state.
                let body = serde_json::to_vec(&json!({
                    "pos": "3",
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 0 } },
                    "rooms": {
                        room_str.clone(): {
                            "required_state": [{
                                "type": "m.room.member",
                                "state_key": user_str,
                                "event_id": "$01960f0c-6c2d-7a2b-8f1e-000000000009",
                                "sender": user_str,
                                "origin_server_ts": 3000,
                                "content": { "membership": "leave" }
                            }]
                        }
                    }
                }))
                .unwrap();
                (200, body)
            } else {
                // Keep sync quiet while assertions finish.
                let body = serde_json::to_vec(&json!({
                    "pos": "4",
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 0 } },
                    "rooms": {}
                }))
                .unwrap();
                (200, body)
            }
        } else if req.method == "GET" && req.path.contains("/messages?") {
            let step = sync_step_clone.load(Ordering::SeqCst);
            if step <= 1 {
                let body = serde_json::to_vec(&json!({
                    "chunk": [{
                        "type": "m.room.message",
                        "event_id": old_ev_str,
                        "sender": user_str,
                        "origin_server_ts": 1000,
                        "content": { "msgtype": "m.text", "body": "v1 original" }
                    }]
                }))
                .unwrap();
                (200, body)
            } else {
                // Simulate newest page NOT containing the older message (only newer noise),
                // so refresh MUST happen via `/event/{old_ev}`!
                let body = serde_json::to_vec(&json!({ "chunk": [] })).unwrap();
                (200, body)
            }
        } else if req.method == "GET" && req.path.contains("/event/") {
            let body = serde_json::to_vec(&json!({
                "type": "m.room.message",
                "event_id": old_ev_str,
                "sender": user_str,
                "origin_server_ts": 1000,
                "content": { "msgtype": "m.text", "body": "v1 original" },
                "unsigned": {
                    "m.relations": {
                        "m.replace": {
                            "content": {
                                "m.new_content": { "msgtype": "m.text", "body": "v2 edited" }
                            }
                        }
                    }
                }
            }))
            .unwrap();
            (200, body)
        } else {
            (404, b"{}".to_vec())
        }
    })
    .await;

    let tmp = tempfile::tempdir().unwrap();
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine = MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-sync-e2e".into()),
            access_token: "tok-sync".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    engine.start_sync().await.unwrap();

    let mut saw_v2 = false;
    let mut saw_departed = false;
    for _ in 0..80 {
        if !saw_v2
            && let Ok(tl) = engine.cached_timeline(room_id, None, 10)
            && let Some(item) = tl.iter().find(|m| m.id == old_ev)
            && item.is_edited
            && matches!(&item.content, MessageContent::Text(b) if b.plain == "v2 edited")
        {
            saw_v2 = true;
        }
        if saw_v2
            && let Ok(rooms) = engine.cached_conversations(&ChatFilter::All, false)
            && rooms.is_empty()
        {
            saw_departed = true;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    engine.stop_sync().await;
    assert!(
        saw_v2,
        "sync edit targeting older cached message did not refresh via /event/{{id}}"
    );
    assert!(
        saw_departed,
        "departed room was not dropped from cached conversations after leave event"
    );
    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            tmp.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor,
        ),
        1024 * 1024,
    )
    .unwrap();
    assert!(acct_store.list_dirty_rooms().unwrap().is_empty());
    assert!(acct_store.list_dirty_targets(room_id).unwrap().is_empty());
}

#[tokio::test]
async fn failed_rejoin_after_cancel_cleans_up_remote_membership_and_failed_activation_preserves_prior_session()
 {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let delay1 = Uuid::new_v4().to_string();
    let d1 = delay1.clone();
    let fail_publish = Arc::new(AtomicBool::new(false));
    let fail_publish_clone = fail_publish.clone();
    let base_holder: Arc<Mutex<Option<String>>> = Arc::new(Mutex::new(None));
    let base_for_handler = base_holder.clone();

    let (base, recorded) = spawn_mock(move |req| {
        let base_url = base_for_handler.lock().unwrap().clone().unwrap();
        if req.path == "/_matrix/client/unstable/org.matrix.msc4143/rtc/transports" {
            (
                200,
                serde_json::to_vec(&json!({
                    "rtc_transports": [{ "type": "livekit", "livekit_service_url": base_url }]
                }))
                .unwrap(),
            )
        } else if req.path.ends_with("/openid/request_token") {
            (
                200,
                serde_json::to_vec(&json!({
                    "access_token": "oid",
                    "token_type": "Bearer",
                    "matrix_server_name": "alkem.io",
                    "expires_in": 3600
                }))
                .unwrap(),
            )
        } else if req.path == "/sfu/get" {
            (
                200,
                serde_json::to_vec(&json!({ "url": "wss://lk.alkem.io", "jwt": "jwt" })).unwrap(),
            )
        } else if req
            .path
            .contains("/delayed_event/org.matrix.msc3401.call.member/")
        {
            (200, serde_json::to_vec(&json!({ "delay_id": d1 })).unwrap())
        } else if req.path
            == format!("/_matrix/client/unstable/org.matrix.msc4140/delayed_events/{d1}/cancel")
        {
            (200, b"{}".to_vec())
        } else if req.path.contains("/state/org.matrix.msc3401.call.member/") {
            if req.body != "{}" && fail_publish_clone.load(Ordering::SeqCst) {
                (500, b"{\"errcode\":\"M_UNKNOWN\"}".to_vec())
            } else {
                (
                    200,
                    b"{\"event_id\":\"$01960f0c-6c2d-7a2b-8f1e-123456789abc\"}".to_vec(),
                )
            }
        } else {
            (404, b"{}".to_vec())
        }
    })
    .await;
    *base_holder.lock().unwrap() = Some(base.to_string());

    let tmp = tempfile::tempdir().unwrap();
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine = MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap();
    let actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-c".into()),
            access_token: "tok-c".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    // Failed activation (invalid matrix_user_id) must leave prior session completely usable!
    assert!(
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: ActorId(Uuid::new_v4()),
                matrix_user_id: "not-a-valid-matrix-id".into(),
                device_id: DeviceId("dev-bad".into()),
                access_token: "tok-bad".into(),
                refresh_token: None,
                expires_at_unix_secs: None,
            })
            .await
            .is_err()
    );
    assert!(engine.cached_conversations(&ChatFilter::All, false).is_ok());

    // Join call-1, then fail replacement publish after cancel(delay1) succeeds ->
    // core MUST clear remote membership with `{}` so it is not stranded without a timer!
    let room_id = RoomId(Uuid::new_v4());
    engine.join_call(room_id, "call-1").await.unwrap();
    fail_publish.store(true, Ordering::SeqCst);
    assert!(engine.join_call(room_id, "call-2-fail").await.is_err());

    let last = recorded.lock().unwrap().last().cloned().unwrap();
    assert_eq!(last.method, "PUT");
    assert!(last.path.contains("/state/org.matrix.msc3401.call.member/"));
    assert_eq!(last.body, "{}");
}

#[tokio::test]
async fn reconcile_tracks_backfill_mutations_cascades_redacted_reactions_and_history_preserves_dirty()
 {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_id = RoomId(Uuid::new_v4());
    let sender = ActorId(Uuid::new_v4());
    let sender_str = codec.format_user(sender);

    let reacted_msg = MessageId(Uuid::now_v7());
    let other_reacted_msg = MessageId(Uuid::now_v7());
    let edited_msg = MessageId(Uuid::now_v7());
    let rxn_ev = MessageId(Uuid::now_v7());
    let other_rxn_ev = MessageId(Uuid::now_v7());
    let edit_ev = MessageId(Uuid::now_v7());
    let new_msg = MessageId(Uuid::now_v7());

    let reacted_str = codec.format_event(reacted_msg);
    let other_reacted_str = codec.format_event(other_reacted_msg);
    let edited_str = codec.format_event(edited_msg);
    let rxn_str = codec.format_event(rxn_ev);
    let other_rxn_str = codec.format_event(other_rxn_ev);
    let edit_str = codec.format_event(edit_ev);
    let new_str = codec.format_event(new_msg);

    let (base, _) = spawn_mock(move |req| {
        if req.method == "GET" && req.path.contains("/messages?") {
            // Simulate a multi-event catch-up chunk matching pinned `server-go` (`native_sync.sql#L89`):
            // - a newer normal message,
            // - an `m.replace` edit event targeting an older cached message outside the window,
            // - an unmapped redacted `m.reaction` (`content: {}`, `unsigned.redacted_because`)
            //   included directly inside `/messages`!
            let body = serde_json::to_vec(&json!({
                "chunk": [
                    {
                        "type": "m.room.message",
                        "event_id": new_str,
                        "sender": sender_str,
                        "origin_server_ts": 5000,
                        "content": { "msgtype": "m.text", "body": "latest" }
                    },
                    {
                        "type": "m.room.message",
                        "event_id": edit_str,
                        "sender": sender_str,
                        "origin_server_ts": 4500,
                        "content": {
                            "msgtype": "m.text",
                            "body": "* edited in catchup",
                            "m.new_content": { "msgtype": "m.text", "body": "edited in catchup" },
                            "m.relates_to": {
                                "rel_type": "m.replace",
                                "event_id": edited_str
                            }
                        }
                    },
                    {
                        "type": "m.reaction",
                        "event_id": other_rxn_str,
                        "sender": sender_str,
                        "origin_server_ts": 4200,
                        "content": {},
                        "unsigned": {
                            "redacted_because": { "type": "m.room.redaction" }
                        }
                    }
                ]
            }))
            .unwrap();
            (200, body)
        } else if req.method == "GET" && req.path.ends_with(&format!("/event/%24{}", rxn_ev.0)) {
            // Exact pinned `alkem-io/server-go` redacted reaction shape: `content: {}` (no `m.relates_to`).
            let body = serde_json::to_vec(&json!({
                "type": "m.reaction",
                "event_id": rxn_str,
                "sender": sender_str,
                "origin_server_ts": 2000,
                "content": {},
                "unsigned": {
                    "redacted_because": { "type": "m.room.redaction" }
                }
            }))
            .unwrap();
            (200, body)
        } else if req.method == "GET"
            && req.path.ends_with(&format!("/event/%24{}", other_rxn_ev.0))
        {
            // Exact pinned `alkem-io/server-go` redacted reaction shape for an unmapped other-user reaction.
            let body = serde_json::to_vec(&json!({
                "type": "m.reaction",
                "event_id": other_rxn_str,
                "sender": sender_str,
                "origin_server_ts": 2100,
                "content": {},
                "unsigned": {
                    "redacted_because": { "type": "m.room.redaction" }
                }
            }))
            .unwrap();
            (200, body)
        } else if req.method == "GET" && req.path.ends_with(&format!("/event/%24{}", reacted_msg.0))
        {
            // Parent message now has 0 aggregated reactions after reaction redaction.
            let body = serde_json::to_vec(&json!({
                "type": "m.room.message",
                "event_id": reacted_str,
                "sender": sender_str,
                "origin_server_ts": 1000,
                "content": { "msgtype": "m.text", "body": "was reacted" }
            }))
            .unwrap();
            (200, body)
        } else if req.method == "GET"
            && req
                .path
                .ends_with(&format!("/event/%24{}", other_reacted_msg.0))
        {
            // Parent message's other-user reaction count dropped from 2 to 1.
            let body = serde_json::to_vec(&json!({
                "type": "m.room.message",
                "event_id": other_reacted_str,
                "sender": sender_str,
                "origin_server_ts": 1200,
                "content": { "msgtype": "m.text", "body": "other user reacted" },
                "unsigned": {
                    "m.relations": {
                        "m.annotation": {
                            "chunk": [{ "type": "m.reaction", "key": "🔥", "count": 1 }]
                        }
                    }
                }
            }))
            .unwrap();
            (200, body)
        } else if req.method == "GET" && req.path.ends_with(&format!("/event/%24{}", edited_msg.0))
        {
            let body = serde_json::to_vec(&json!({
                "type": "m.room.message",
                "event_id": edited_str,
                "sender": sender_str,
                "origin_server_ts": 1500,
                "content": { "msgtype": "m.text", "body": "original" },
                "unsigned": {
                    "m.relations": {
                        "m.replace": {
                            "content": {
                                "m.new_content": { "msgtype": "m.text", "body": "edited in catchup" }
                            }
                        }
                    }
                }
            }))
            .unwrap();
            (200, body)
        } else {
            (404, b"{}".to_vec())
        }
    })
    .await;

    let tmp = tempfile::tempdir().unwrap();
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine = MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap();
    let actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-cascade".into()),
            access_token: "tok-cascade".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            tmp.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Group,
            title: "Cascade Room".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: None,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();
    // Seed older messages into cache:
    // 1. `reacted_msg` has `my_reaction_event_id: Some(rxn_ev)` (automatically indexed in `room_relation_targets`).
    // 2. `other_reacted_msg` has an aggregated count of 2 from other users (`my_reaction_event_id: None`, never mapped).
    // 3. `edited_msg` is unedited.
    acct_store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: reacted_msg,
            matrix_event_id: codec.format_event(reacted_msg),
            room_id,
            sender_id: sender,
            sender_name: None,
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 1000,
            content: MessageContent::Text(MessageBody {
                plain: "was reacted".into(),
                html: None,
                mentions: Mentions::default(),
            }),
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![alkemio_domain::ReactionGroup {
                key: "👍".into(),
                count: 1,
                reacted_by_me: true,
                my_reaction_event_id: Some(rxn_ev),
                preview_senders: Vec::new(),
            }],
            send_state: SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();
    acct_store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: other_reacted_msg,
            matrix_event_id: codec.format_event(other_reacted_msg),
            room_id,
            sender_id: sender,
            sender_name: None,
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 1200,
            content: MessageContent::Text(MessageBody {
                plain: "other user reacted".into(),
                html: None,
                mentions: Mentions::default(),
            }),
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![alkemio_domain::ReactionGroup {
                key: "🔥".into(),
                count: 2,
                reacted_by_me: false,
                my_reaction_event_id: None,
                preview_senders: Vec::new(),
            }],
            send_state: SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();
    acct_store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: edited_msg,
            matrix_event_id: codec.format_event(edited_msg),
            room_id,
            sender_id: sender,
            sender_name: None,
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 1500,
            content: MessageContent::Text(MessageBody {
                plain: "original".into(),
                html: None,
                mentions: Mentions::default(),
            }),
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![],
            send_state: SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();
    // Only `rxn_ev` is pre-marked in `room_dirty_targets`; `other_rxn_ev` arrives ONLY inside
    // `/messages` catch-up backfill (proving backfill-only redacted reactions trigger fallback!).
    acct_store.mark_dirty_targets(&[(room_id, rxn_ev)]).unwrap();

    // Manual `fetch_room_history` MUST NOT clear `needs_reconcile` or `room_dirty_targets`!
    let _ = engine.fetch_room_history(room_id, None, 10).await.unwrap();
    assert_eq!(acct_store.list_dirty_rooms().unwrap(), vec![room_id]);
    assert_eq!(
        acct_store.list_dirty_targets(room_id).unwrap(),
        vec![rxn_ev]
    );

    // Reconcile must:
    // 1) discover `edited_msg` from the `/messages` catch-up chunk and refresh it via `/event`,
    // 2) NOT insert the raw `m.replace` event as a duplicate timeline item,
    // 3) resolve `rxn_ev` via `room_relation_targets` even though `/event/{rxn_ev}` returns `content: {}`,
    // 4) detect unmapped redacted `other_rxn_ev` (`content: {}`) and refresh `other_reacted_msg` from count 2 -> 1!
    engine.reconcile_pending_rooms().await.unwrap();
    assert!(acct_store.list_dirty_rooms().unwrap().is_empty());
    assert!(acct_store.list_dirty_targets(room_id).unwrap().is_empty());

    let tl = engine.cached_timeline(room_id, None, 20).unwrap();
    assert!(
        !tl.iter().any(|m| m.id == edit_ev),
        "m.replace event must not appear as a standalone timeline bubble"
    );
    assert!(
        !tl.iter().any(|m| m.id == other_rxn_ev),
        "redacted m.reaction in /messages must not appear as a phantom redacted timeline bubble"
    );
    let refreshed_edited = tl.iter().find(|m| m.id == edited_msg).unwrap();
    assert!(refreshed_edited.is_edited);
    assert!(matches!(
        &refreshed_edited.content,
        MessageContent::Text(b) if b.plain == "edited in catchup"
    ));
    let refreshed_reacted = tl.iter().find(|m| m.id == reacted_msg).unwrap();
    assert!(
        refreshed_reacted.reactions.is_empty(),
        "known redacted reaction with content:{{}} did not refresh parent message"
    );
    let refreshed_other = tl.iter().find(|m| m.id == other_reacted_msg).unwrap();
    assert_eq!(refreshed_other.reactions.len(), 1);
    assert_eq!(
        refreshed_other.reactions[0].count, 1,
        "unmapped redacted reaction with content:{{}} did not refresh parent reaction count"
    );
}

struct ToggleFailSecureStore {
    inner: InMemorySecureStore,
    fail_writes: AtomicBool,
    on_write: Option<Arc<tokio::sync::Notify>>,
}

impl SecureStore for ToggleFailSecureStore {
    fn get(&self, key: &str) -> DomainResult<Option<String>> {
        self.inner.get(key)
    }

    fn set(&self, key: &str, value: &str) -> DomainResult<()> {
        if self.fail_writes.load(Ordering::SeqCst) {
            return Err(DomainError::Storage(
                "simulated keychain write failure".into(),
            ));
        }
        let res = self.inner.set(key, value);
        if res.is_ok()
            && let Some(ref notify) = self.on_write
        {
            notify.notify_waiters();
        }
        res
    }

    fn delete(&self, key: &str) -> DomainResult<()> {
        self.inner.delete(key)
    }
}

#[tokio::test]
async fn cancelled_call_rejoin_during_heartbeat_and_cancelled_activation_are_both_safe() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let delay1 = Uuid::new_v4().to_string();
    let d1 = delay1.clone();
    let room_id = RoomId(Uuid::new_v4());
    let room_str = codec.format_room(room_id);
    let actor1 = ActorId(Uuid::new_v4());
    let actor1_str = codec.format_user(actor1);

    let heartbeat_started = Arc::new(tokio::sync::Notify::new());
    let heartbeat_started_clone = heartbeat_started.clone();
    let release_heartbeat = Arc::new(tokio::sync::Notify::new());
    let release_heartbeat_clone = release_heartbeat.clone();
    let publish_started = Arc::new(tokio::sync::Notify::new());
    let publish_started_clone = publish_started.clone();
    let release_publish = Arc::new(tokio::sync::Notify::new());
    let release_publish_clone = release_publish.clone();
    let block_heartbeat = Arc::new(AtomicBool::new(true));
    let block_heartbeat_clone = block_heartbeat.clone();

    let messages_started = Arc::new(tokio::sync::Notify::new());
    let messages_started_clone = messages_started.clone();
    let release_messages = Arc::new(tokio::sync::Notify::new());
    let release_messages_clone = release_messages.clone();
    let block_messages = Arc::new(AtomicBool::new(true));
    let block_messages_clone = block_messages.clone();
    let sync_step = Arc::new(AtomicUsize::new(0));
    let sync_step_clone = sync_step.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = base.to_string();
    let recorded = Arc::new(Mutex::new(Vec::<Req>::new()));
    let rec_clone = recorded.clone();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let rec = rec_clone.clone();
            let base_url = base_str.clone();
            let d1 = d1.clone();
            let room_str = room_str.clone();
            let actor1_str = actor1_str.clone();
            let heartbeat_started = heartbeat_started_clone.clone();
            let release_heartbeat = release_heartbeat_clone.clone();
            let publish_started = publish_started_clone.clone();
            let release_publish = release_publish_clone.clone();
            let block_heartbeat = block_heartbeat_clone.clone();
            let messages_started = messages_started_clone.clone();
            let release_messages = release_messages_clone.clone();
            let block_messages = block_messages_clone.clone();
            let sync_step = sync_step_clone.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16 * 1024];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                    return;
                };
                let mut lines = head.lines();
                let req_line = lines.next().unwrap_or("");
                let mut parts = req_line.split_whitespace();
                let method = parts.next().unwrap_or("").to_string();
                let path = parts.next().unwrap_or("").to_string();
                let mut auth = None;
                for line in lines {
                    if let Some((k, v)) = line.split_once(':')
                        && k.eq_ignore_ascii_case("authorization")
                    {
                        auth = Some(v.trim().to_string());
                    }
                }
                let r = Req {
                    method,
                    path,
                    auth,
                    body: body_part.to_string(),
                };
                rec.lock().unwrap().push(r.clone());

                let (status, resp_body) = if r.path == "/_matrix/client/versions" {
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "versions": ["v1.11"],
                            "unstable_features": { "org.matrix.simplified_msc3575": true }
                        }))
                        .unwrap(),
                    )
                } else if r
                    .path
                    .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
                {
                    let step = sync_step.fetch_add(1, Ordering::SeqCst);
                    if step == 0 {
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "pos": "1",
                                "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                                "rooms": {
                                    room_str: {
                                        "name": "Sync Block",
                                        "initial": true,
                                        "required_state": [{
                                            "type": "m.room.create",
                                            "state_key": "",
                                            "sender": actor1_str,
                                            "origin_server_ts": 1000,
                                            "event_id": "$01960f0c-6c2d-7a2b-8f1e-000000000001",
                                            "content": {}
                                        }],
                                        "timeline": []
                                    }
                                }
                            }))
                            .unwrap(),
                        )
                    } else {
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "pos": "2",
                                "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                                "rooms": {}
                            }))
                            .unwrap(),
                        )
                    }
                } else if r.method == "GET" && r.path.contains("/messages?") {
                    if block_messages.swap(false, Ordering::SeqCst) {
                        messages_started.notify_one();
                        release_messages.notified().await;
                    }
                    (200, serde_json::to_vec(&json!({ "chunk": [] })).unwrap())
                } else if r.path == "/_matrix/client/unstable/org.matrix.msc4143/rtc/transports" {
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "rtc_transports": [{ "type": "livekit", "livekit_service_url": base_url }]
                        }))
                        .unwrap(),
                    )
                } else if r.path.ends_with("/openid/request_token") {
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "access_token": "oid",
                            "token_type": "Bearer",
                            "matrix_server_name": "alkem.io",
                            "expires_in": 3600
                        }))
                        .unwrap(),
                    )
                } else if r.path == "/sfu/get" {
                    (
                        200,
                        serde_json::to_vec(&json!({ "url": "wss://lk.alkem.io", "jwt": "jwt" }))
                            .unwrap(),
                    )
                } else if r
                    .path
                    .contains("/delayed_event/org.matrix.msc3401.call.member/")
                {
                    (200, serde_json::to_vec(&json!({ "delay_id": d1 })).unwrap())
                } else if r.path
                    == format!(
                        "/_matrix/client/unstable/org.matrix.msc4140/delayed_events/{d1}/restart"
                    )
                {
                    if block_heartbeat.swap(false, Ordering::SeqCst) {
                        heartbeat_started.notify_one();
                        release_heartbeat.notified().await;
                    }
                    (200, b"{}".to_vec())
                } else if r.path
                    == format!(
                        "/_matrix/client/unstable/org.matrix.msc4140/delayed_events/{d1}/cancel"
                    )
                {
                    (200, b"{}".to_vec())
                } else if r.path.contains("/state/org.matrix.msc3401.call.member/") {
                    if r.body.contains("\"call-2\"") {
                        publish_started.notify_one();
                        release_publish.notified().await;
                    }
                    (
                        200,
                        b"{\"event_id\":\"$01960f0c-6c2d-7a2b-8f1e-123456789abc\"}".to_vec(),
                    )
                } else if r.path.contains("/typing/") || r.path == "/_matrix/client/v3/logout" {
                    (200, b"{}".to_vec())
                } else {
                    (404, b"{}".to_vec())
                };
                let header = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_body.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_body).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let keychain_written = Arc::new(tokio::sync::Notify::new());
    let secure_store = Arc::new(ToggleFailSecureStore {
        inner: InMemorySecureStore::default(),
        fail_writes: AtomicBool::new(false),
        on_write: Some(keychain_written.clone()),
    });
    let mut config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    config.call_heartbeat_interval = std::time::Duration::from_millis(10);
    let engine = Arc::new(MessengerEngine::new(config, secure_store.clone()).unwrap());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor1,
            matrix_user_id: codec.format_user(actor1),
            device_id: DeviceId("dev-1".into()),
            access_token: "tok-actor-1".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    // 1) Simulate keychain failure during account switch -> actor1 session & bearer MUST stay usable!
    secure_store.fail_writes.store(true, Ordering::SeqCst);
    let actor2 = ActorId(Uuid::new_v4());
    assert!(
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor2,
                matrix_user_id: codec.format_user(actor2),
                device_id: DeviceId("dev-2".into()),
                access_token: "tok-actor-2".into(),
                refresh_token: None,
                expires_at_unix_secs: None,
            })
            .await
            .is_err()
    );
    engine.set_typing(room_id, true).await.unwrap();
    assert!(
        recorded
            .lock()
            .unwrap()
            .iter()
            .any(|r| r.path.contains("/typing/") && r.auth.as_deref() == Some("Bearer tok-actor-1"))
    );
    secure_store.fail_writes.store(false, Ordering::SeqCst);

    // 2) Start call-1 whose heartbeat stalls in `/restart`, then rejoin with call-2:
    //    heartbeat shutdown aborts immediately on `stop_rx` (WITHOUT waiting for `/restart`),
    //    and cancelling `join_call` mid-publish still retains cleanup ownership for `leave_call`!
    engine.join_call(room_id, "call-1").await.unwrap();
    heartbeat_started.notified().await;

    let engine_rejoin = engine.clone();
    let rejoin_task = tokio::spawn(async move { engine_rejoin.join_call(room_id, "call-2").await });
    // Reaches `publish_call_membership` immediately even while `/restart` is still blocked!
    publish_started.notified().await;
    rejoin_task.abort();
    let _ = rejoin_task.await;
    release_publish.notify_waiters();
    release_heartbeat.notify_waiters();

    engine.leave_call(room_id).await.unwrap();
    assert!(recorded.lock().unwrap().iter().any(|r| {
        r.method == "PUT"
            && r.path.contains("/state/org.matrix.msc3401.call.member/")
            && r.body == "{}"
    }));

    // 3) Cancel `login_with_session(actor2)` AFTER `SecureStore` commits while actor1's sync
    //    worker is STILL STALLED in `/messages` -> shutdown MUST interrupt the stalled `/messages`
    //    immediately (WITHOUT ever releasing `release_messages`!), preserving actor1's dirty room
    //    for retry while the detached post-commit task finishes switching to actor2!
    engine.start_sync().await.unwrap();
    messages_started.notified().await;

    let mut events = engine.subscribe();
    let engine_switch = engine.clone();
    let base_for_switch = base.clone();
    let switch_task = tokio::spawn(async move {
        engine_switch
            .login_with_session(AuthSession {
                homeserver_url: base_for_switch.clone(),
                graphql_url: base_for_switch.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor2,
                matrix_user_id: codec.format_user(actor2),
                device_id: DeviceId("dev-2".into()),
                access_token: "tok-actor-2".into(),
                refresh_token: None,
                expires_at_unix_secs: None,
            })
            .await
    });
    keychain_written.notified().await;
    // Cancel caller immediately after keychain commit (while `/messages` is STILL stalled!).
    switch_task.abort();
    let _ = switch_task.await;

    // WITHOUT releasing `release_messages`, post-commit activation MUST complete promptly!
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            if let Ok(CoreEvent::SessionChanged {
                authenticated: true,
            }) = events.recv().await
            {
                break;
            }
        }
    })
    .await
    .expect("detached post-commit activation froze on stalled /messages request");

    // Actor1's room remained dirty in actor1's store because the stalled `/messages` was aborted
    // cleanly before `complete_room_reconcile` could clear it!
    let actor1_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            tmp.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor1,
        ),
        1024 * 1024,
    )
    .unwrap();
    assert_eq!(actor1_store.list_dirty_rooms().unwrap(), vec![room_id]);

    // Engine now serves actor2 with valid `tok-actor-2` bearer (never stranded on actor1)!
    engine.set_typing(room_id, false).await.unwrap();
    assert!(
        recorded
            .lock()
            .unwrap()
            .iter()
            .any(|r| r.path.contains("/typing/") && r.auth.as_deref() == Some("Bearer tok-actor-2"))
    );

    release_messages.notify_waiters();
}

#[tokio::test]
async fn stalled_token_refresh_does_not_block_account_switch_and_stop_sync_preserves_rotated_refresh()
 {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let actor1 = ActorId(Uuid::new_v4());
    let actor2 = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());

    let seen_refresh_tokens = Arc::new(Mutex::new(std::collections::HashSet::<String>::new()));
    let seen_clone = seen_refresh_tokens.clone();
    let refresh_accepted = Arc::new(tokio::sync::Notify::new());
    let refresh_accepted_clone = refresh_accepted.clone();
    let release_refresh = Arc::new(tokio::sync::Notify::new());
    let release_refresh_clone = release_refresh.clone();
    let refresh_count = Arc::new(AtomicUsize::new(0));
    let refresh_count_clone = refresh_count.clone();
    let force_sync_401 = Arc::new(AtomicBool::new(false));
    let force_sync_401_clone = force_sync_401.clone();
    let saw_rotated_sync = Arc::new(AtomicBool::new(false));
    let saw_rotated_sync_clone = saw_rotated_sync.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");
    let recorded = Arc::new(Mutex::new(Vec::<Req>::new()));
    let rec_clone = recorded.clone();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let rec = rec_clone.clone();
            let seen = seen_clone.clone();
            let accepted = refresh_accepted_clone.clone();
            let release = release_refresh_clone.clone();
            let rcount = refresh_count_clone.clone();
            let force_401 = force_sync_401_clone.clone();
            let saw_rotated = saw_rotated_sync_clone.clone();
            let base_url = base_str.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16 * 1024];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                    return;
                };
                let mut lines = head.lines();
                let req_line = lines.next().unwrap_or("");
                let mut parts = req_line.split_whitespace();
                let method = parts.next().unwrap_or("").to_string();
                let path = parts.next().unwrap_or("").to_string();
                let mut auth = None;
                for line in lines {
                    if let Some((k, v)) = line.split_once(':')
                        && k.eq_ignore_ascii_case("authorization")
                    {
                        auth = Some(v.trim().to_string());
                    }
                }
                let r = Req {
                    method,
                    path,
                    auth,
                    body: body_part.to_string(),
                };
                rec.lock().unwrap().push(r.clone());

                let (status, resp_body) = if r.path == "/_matrix/client/v1/auth_metadata" {
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "issuer": format!("{base_url}/"),
                            "authorization_endpoint": format!("{base_url}/oauth2/auth"),
                            "token_endpoint": format!("{base_url}/oauth2/token")
                        }))
                        .unwrap(),
                    )
                } else if r.method == "POST" && r.path == "/oauth2/token" {
                    let form: std::collections::HashMap<String, String> =
                        url::form_urlencoded::parse(r.body.as_bytes())
                            .into_owned()
                            .collect();
                    let rt = form.get("refresh_token").cloned().unwrap_or_default();
                    if !seen.lock().unwrap().insert(rt) {
                        (
                            400,
                            b"{\"error\":\"invalid_grant\",\"error_description\":\"reused\"}"
                                .to_vec(),
                        )
                    } else {
                        let idx = rcount.fetch_add(1, Ordering::SeqCst) + 1;
                        accepted.notify_waiters();
                        release.notified().await;
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "access_token": format!("rotated-tok-{idx}"),
                                "token_type": "Bearer",
                                "expires_in": 600,
                                "refresh_token": format!("rotated-ref-{idx}")
                            }))
                            .unwrap(),
                        )
                    }
                } else if r.path == "/_matrix/client/versions" {
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "versions": ["v1.11"],
                            "unstable_features": { "org.matrix.simplified_msc3575": true }
                        }))
                        .unwrap(),
                    )
                } else if r
                    .path
                    .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
                {
                    if r.auth.as_deref() == Some("Bearer old-tok-1")
                        || force_401.load(Ordering::SeqCst)
                    {
                        (
                            401,
                            b"{\"errcode\":\"M_UNKNOWN_TOKEN\",\"error\":\"expired\"}".to_vec(),
                        )
                    } else {
                        if r.auth.as_deref() == Some("Bearer rotated-tok-1") {
                            saw_rotated.store(true, Ordering::SeqCst);
                        }
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "pos": "1",
                                "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 0 } },
                                "rooms": {}
                            }))
                            .unwrap(),
                        )
                    }
                } else if r.path.contains("/typing/") || r.path == "/_matrix/client/v3/logout" {
                    (200, b"{}".to_vec())
                } else {
                    (404, b"{}".to_vec())
                };

                let header = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_body.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_body).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let secure_store = Arc::new(InMemorySecureStore::default());
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine = MessengerEngine::new(config, secure_store).unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor1,
            matrix_user_id: codec.format_user(actor1),
            device_id: DeviceId("dev-rot".into()),
            access_token: "old-tok-1".into(),
            refresh_token: Some("ref-1".into()),
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    // Part A: sync hits 401 -> provider accepts `ref-1` -> caller stops sync AND calls
    // `restore_session()` while the rotation is in flight -> `stop_sync()` finishes immediately,
    // `restore_session()` preserves the active generation/in-flight rotation (does NOT overwrite
    // or discard `rotated-ref-1`), and restarting sync uses `rotated-tok-1` without reusing `ref-1`!
    engine.start_sync().await.unwrap();
    refresh_accepted.notified().await;
    tokio::time::timeout(std::time::Duration::from_secs(2), engine.stop_sync())
        .await
        .expect("stop_sync blocked on in-flight token refresh");
    assert!(engine.restore_session().await.unwrap().is_some());

    // Release the provider's response AFTER `stop_sync()` and `restore_session()` finished!
    release_refresh.notify_waiters();

    engine.start_sync().await.unwrap();
    for _ in 0..60 {
        if saw_rotated_sync.load(Ordering::SeqCst) {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    }
    assert!(
        saw_rotated_sync.load(Ordering::SeqCst),
        "restarted sync did not receive rotated token persisted after stop_sync + restore_session"
    );
    assert_eq!(refresh_count.load(Ordering::SeqCst), 1);

    // Part B: force a second 401 so actor1's sync stalls in `/oauth2/token` (`rotated-ref-1`) ->
    // switching to actor2 MUST complete immediately WITHOUT releasing the stalled token endpoint!
    force_sync_401.store(true, Ordering::SeqCst);
    refresh_accepted.notified().await;

    tokio::time::timeout(
        std::time::Duration::from_secs(3),
        engine.login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor2,
            matrix_user_id: codec.format_user(actor2),
            device_id: DeviceId("dev-actor2".into()),
            access_token: "tok-actor-2".into(),
            refresh_token: Some("ref-actor-2".into()),
            expires_at_unix_secs: None,
        }),
    )
    .await
    .expect("account switch froze on old session's stalled token refresh")
    .unwrap();

    engine.set_typing(room_id, true).await.unwrap();
    assert!(
        recorded
            .lock()
            .unwrap()
            .iter()
            .any(|r| r.path.contains("/typing/") && r.auth.as_deref() == Some("Bearer tok-actor-2"))
    );

    // Part C: actor2's sync hits 401 and stalls in `/oauth2/token` (`ref-actor-2`) ->
    // `logout()` MUST complete immediately without waiting on the stalled token endpoint,
    // clearing local credentials and sending `/_matrix/client/v3/logout` with captured bearer!
    engine.start_sync().await.unwrap();
    refresh_accepted.notified().await;

    tokio::time::timeout(std::time::Duration::from_secs(3), engine.logout())
        .await
        .expect("logout froze on stalled token refresh")
        .unwrap();
    assert!(matches!(
        engine.cached_conversations(&ChatFilter::All, false),
        Err(DomainError::Unauthenticated(_))
    ));
    assert!(recorded.lock().unwrap().iter().any(|r| {
        r.path == "/_matrix/client/v3/logout" && r.auth.as_deref() == Some("Bearer tok-actor-2")
    }));

    release_refresh.notify_waiters();
}

#[tokio::test]
async fn logout_handles_active_call_stalled_refresh_expired_idle_revocation_and_remote_errors() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let actor = ActorId(Uuid::new_v4());
    let actor2 = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let delay_id = Uuid::new_v4().to_string();
    let delay_id_clone = delay_id.clone();
    let push_sub_id = Uuid::new_v4().to_string();
    let push_sub_clone = push_sub_id.clone();

    let stall_token = Arc::new(AtomicBool::new(true));
    let stall_token_clone = stall_token.clone();
    let fail_logout = Arc::new(AtomicBool::new(false));
    let fail_logout_clone = fail_logout.clone();
    let token_hit = Arc::new(tokio::sync::Notify::new());
    let token_hit_clone = token_hit.clone();
    let release_token = Arc::new(tokio::sync::Notify::new());
    let release_token_clone = release_token.clone();
    let seen_refresh_tokens = Arc::new(Mutex::new(std::collections::HashSet::<String>::new()));
    let seen_clone = seen_refresh_tokens.clone();
    let reject_live_call_tok = Arc::new(AtomicBool::new(false));
    let reject_live_clone = reject_live_call_tok.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");
    let recorded = Arc::new(Mutex::new(Vec::<Req>::new()));
    let rec_clone = recorded.clone();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let rec = rec_clone.clone();
            let base_url = base_str.clone();
            let delay_id = delay_id_clone.clone();
            let push_sub = push_sub_clone.clone();
            let stall_tok = stall_token_clone.clone();
            let fail_lo = fail_logout_clone.clone();
            let tok_hit = token_hit_clone.clone();
            let rel_tok = release_token_clone.clone();
            let seen = seen_clone.clone();
            let reject_live = reject_live_clone.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16 * 1024];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                    return;
                };
                let mut lines = head.lines();
                let req_line = lines.next().unwrap_or("");
                let mut parts = req_line.split_whitespace();
                let method = parts.next().unwrap_or("").to_string();
                let path = parts.next().unwrap_or("").to_string();
                let mut auth = None;
                for line in lines {
                    if let Some((k, v)) = line.split_once(':')
                        && k.eq_ignore_ascii_case("authorization")
                    {
                        auth = Some(v.trim().to_string());
                    }
                }
                let r = Req {
                    method,
                    path,
                    auth,
                    body: body_part.to_string(),
                };
                rec.lock().unwrap().push(r.clone());

                let is_rejected_bearer = r.auth.as_deref() == Some("Bearer expired-idle-tok")
                    || r.auth.as_deref() == Some("Bearer early-rejected-tok")
                    || (reject_live.load(Ordering::SeqCst)
                        && r.auth.as_deref() == Some("Bearer live-call-tok"));

                let (status, resp_body) = if r.path == "/_matrix/client/v1/auth_metadata" {
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "issuer": format!("{base_url}/"),
                            "authorization_endpoint": format!("{base_url}/oauth2/auth"),
                            "token_endpoint": format!("{base_url}/oauth2/token")
                        }))
                        .unwrap(),
                    )
                } else if r.method == "POST" && r.path == "/oauth2/token" {
                    let form: std::collections::HashMap<String, String> =
                        url::form_urlencoded::parse(r.body.as_bytes())
                            .into_owned()
                            .collect();
                    let rt = form.get("refresh_token").cloned().unwrap_or_default();
                    if !seen.lock().unwrap().insert(rt) {
                        // Strict Hydra single-use enforcement: reusing a refresh token MUST fail!
                        (
                            400,
                            b"{\"error\":\"invalid_grant\",\"error_description\":\"reused\"}"
                                .to_vec(),
                        )
                    } else {
                        tok_hit.notify_waiters();
                        if stall_tok.load(Ordering::SeqCst) {
                            rel_tok.notified().await;
                        }
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "access_token": "refreshed-for-logout",
                                "token_type": "Bearer",
                                "expires_in": 600,
                                "refresh_token": "refreshed-rt"
                            }))
                            .unwrap(),
                        )
                    }
                } else if is_rejected_bearer {
                    (
                        401,
                        b"{\"errcode\":\"M_UNKNOWN_TOKEN\",\"error\":\"expired\"}".to_vec(),
                    )
                } else if r.path == "/_matrix/client/unstable/org.matrix.msc4143/rtc/transports" {
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "rtc_transports": [{ "type": "livekit", "livekit_service_url": base_url }]
                        }))
                        .unwrap(),
                    )
                } else if r.path.ends_with("/openid/request_token") {
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "access_token": "oid",
                            "token_type": "Bearer",
                            "matrix_server_name": "alkem.io",
                            "expires_in": 3600
                        }))
                        .unwrap(),
                    )
                } else if r.path == "/sfu/get" {
                    (
                        200,
                        serde_json::to_vec(&json!({ "url": "wss://lk.alkem.io", "jwt": "jwt" }))
                            .unwrap(),
                    )
                } else if r
                    .path
                    .contains("/delayed_event/org.matrix.msc3401.call.member/")
                {
                    (
                        200,
                        serde_json::to_vec(&json!({ "delay_id": delay_id })).unwrap(),
                    )
                } else if r.path.contains("/state/org.matrix.msc3401.call.member/") {
                    (
                        200,
                        b"{\"event_id\":\"$01960f0c-6c2d-7a2b-8f1e-123456789abc\"}".to_vec(),
                    )
                } else if r.path.ends_with("/restart")
                    || r.path.ends_with("/send")
                    || r.path.contains("/typing/")
                {
                    (200, b"{}".to_vec())
                } else if r.path == "/graphql" {
                    if r.body.contains("unsubscribePush") {
                        (
                            200,
                            serde_json::to_vec(&json!({ "data": { "unsubscribePush": true } }))
                                .unwrap(),
                        )
                    } else {
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "data": {
                                    "subscribePush": {
                                        "id": push_sub,
                                        "transport": "apns",
                                        "status": "ACTIVE",
                                        "userAgent": null
                                    }
                                }
                            }))
                            .unwrap(),
                        )
                    }
                } else if r.path == "/_matrix/client/v3/logout" {
                    if fail_lo.load(Ordering::SeqCst) {
                        (
                            500,
                            b"{\"errcode\":\"M_UNKNOWN\",\"error\":\"server down\"}".to_vec(),
                        )
                    } else {
                        (200, b"{}".to_vec())
                    }
                } else {
                    (404, b"{}".to_vec())
                };

                let header = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_body.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_body).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let mut config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    config.call_heartbeat_interval = std::time::Duration::from_millis(10);
    let engine =
        Arc::new(MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap());

    // Case 1: Active call + foreground `join_call` holding `call_lock` while waiting on a
    // stalled single-use refresh (`rt-call`), AND `/logout` rejects `live-call-tok` with 401:
    // - `logout()` MUST clear local credentials immediately, wake the foreground `join_call`
    //   with `Unauthenticated`, and release `lifecycle_lock` so a new `actor2` sign-in works
    //   EVEN WHILE `rt-call` is still stalled!
    // - Once `rt-call` finishes rotating on Hydra, `logout()` MUST coalesce onto that EXACT
    //   rotation (NEVER re-submitting `rt-call`!) and revoke via `Bearer refreshed-for-logout`!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-call-lo".into()),
            access_token: "live-call-tok".into(),
            refresh_token: Some("rt-call".into()),
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine.join_call(room_id, "call-lo").await.unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "apns-same-acct", None)
        .await
        .unwrap();

    reject_live_call_tok.store(true, Ordering::SeqCst);
    let eng_fg = engine.clone();
    let fg_join = tokio::spawn(async move { eng_fg.join_call(room_id, "call-fg").await });
    token_hit.notified().await;

    let mut events = engine.subscribe();
    let eng_lo = engine.clone();
    let logout_task = tokio::spawn(async move { eng_lo.logout().await });

    // Local sign-out finishes IMMEDIATELY even while `rt-call` is STILL stalled!
    tokio::time::timeout(std::time::Duration::from_secs(2), async {
        loop {
            if let Ok(CoreEvent::SessionChanged {
                authenticated: false,
            }) = events.recv().await
            {
                break;
            }
        }
    })
    .await
    .expect("logout blocked before clearing local session");

    // Foreground `join_call` wakes immediately with `Unauthenticated` (not stuck on stalled refresh).
    let fg_res = tokio::time::timeout(std::time::Duration::from_secs(2), fg_join)
        .await
        .expect("foreground join_call remained stuck on stalled refresh after logout")
        .unwrap();
    assert!(matches!(fg_res, Err(DomainError::Unauthenticated(_))));
    assert!(matches!(
        engine.cached_conversations(&ChatFilter::All, false),
        Err(DomainError::Unauthenticated(_))
    ));

    // `lifecycle_lock` is ALREADY released: sign THE SAME `actor` back in and re-register
    // the same push endpoint (server reuses `push_sub_id`!) while actor's previous logout
    // is still waiting on Hydra's stalled `rt-call` rotation!
    tokio::time::timeout(
        std::time::Duration::from_secs(2),
        engine.login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-relogin".into()),
            access_token: "actor-relogin-tok".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        }),
    )
    .await
    .expect("next sign-in blocked on logout's stalled remote revocation")
    .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "apns-same-acct", None)
        .await
        .unwrap();
    engine.set_typing(room_id, true).await.unwrap();

    // Release `rt-call` rotation -> delayed logout coalesces onto `refreshed-for-logout`
    // (NEVER re-submitting `rt-call`!), revokes the old Matrix device, AND MUST NOT call
    // `unsubscribePush` for the reused `push_sub_id`!
    release_token.notify_waiters();
    tokio::time::timeout(std::time::Duration::from_secs(2), logout_task)
        .await
        .expect("logout did not finish after releasing rotation")
        .unwrap()
        .unwrap();
    {
        let reqs = recorded.lock().unwrap();
        assert!(reqs.iter().any(|r| {
            r.path == "/_matrix/client/v3/logout"
                && r.auth.as_deref() == Some("Bearer refreshed-for-logout")
        }));
        assert!(
            !reqs.iter().any(|r| {
                r.path == "/graphql"
                    && r.body.contains("unsubscribePush")
                    && r.auth.as_deref() == Some("Bearer refreshed-for-logout")
            }),
            "delayed logout deleted same-account re-login's reused push subscription!"
        );
    }
    // Re-logged-in session remains active and functional!
    assert!(engine.cached_conversations(&ChatFilter::All, false).is_ok());

    // Case 2: No active call + bearer rejected with 401 BEFORE recorded expiry (`expires_at_unix_secs: None`)
    // -> BOTH Matrix `/logout` AND GraphQL `unsubscribePush` must refresh/retry and succeed!
    stall_token.store(false, Ordering::SeqCst);
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor2,
            matrix_user_id: codec.format_user(actor2),
            device_id: DeviceId("dev-early-401".into()),
            access_token: "live-sub-tok".into(),
            refresh_token: Some("rt-early-401".into()),
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "apns-tok-early", None)
        .await
        .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor2,
            matrix_user_id: codec.format_user(actor2),
            device_id: DeviceId("dev-early-401".into()),
            access_token: "early-rejected-tok".into(),
            refresh_token: Some("rt-early-401".into()),
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine.logout().await.unwrap();
    let reqs = recorded.lock().unwrap().clone();
    assert!(reqs.iter().any(|r| {
        r.path == "/graphql"
            && r.body.contains("unsubscribePush")
            && r.auth.as_deref() == Some("Bearer refreshed-for-logout")
    }));

    // Case 3: Idle session whose access token expired (`expires_at_unix_secs: Some(1)`) while
    // token endpoint IS healthy -> `logout()` MUST refresh and actually revoke push + Matrix!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-idle".into()),
            access_token: "live-sub-tok".into(),
            refresh_token: Some("rt-idle".into()),
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "apns-tok", None)
        .await
        .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-idle".into()),
            access_token: "expired-idle-tok".into(),
            refresh_token: Some("rt-idle".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    engine.logout().await.unwrap();

    // Case 3: Remote revocation returns 500 -> `logout()` MUST report Err (never falsely Ok)
    // while STILL having wiped local credentials!
    fail_logout.store(true, Ordering::SeqCst);
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-err".into()),
            access_token: "live-err-tok".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    assert!(engine.logout().await.is_err());
    assert!(matches!(
        engine.cached_conversations(&ChatFilter::All, false),
        Err(DomainError::Unauthenticated(_))
    ));
}

#[tokio::test]
async fn logout_push_edge_cases_orphan_registration_different_endpoint_and_post_logout_leeway() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let actor = ActorId(Uuid::new_v4());
    let actor_b = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let delay_id = Uuid::new_v4().to_string();
    let delay_id_clone = delay_id.clone();
    let sub_a = Uuid::new_v4();
    let sub_b = Uuid::new_v4();
    let sub_orphan = Uuid::new_v4();
    let sub_dup = Uuid::new_v4();

    let sub_started = Arc::new(tokio::sync::Notify::new());
    let sub_started_clone = sub_started.clone();
    let release_sub = Arc::new(tokio::sync::Notify::new());
    let release_sub_clone = release_sub.clone();
    let logout_started = Arc::new(tokio::sync::Notify::new());
    let logout_started_clone = logout_started.clone();
    let release_logout = Arc::new(tokio::sync::Notify::new());
    let release_logout_clone = release_logout.clone();
    let block_logout = Arc::new(AtomicBool::new(false));
    let block_logout_clone = block_logout.clone();
    let block_dup_sub = Arc::new(AtomicBool::new(false));
    let block_dup_sub_clone = block_dup_sub.clone();
    let fail_orphan_unsub = Arc::new(AtomicBool::new(false));
    let fail_orphan_unsub_clone = fail_orphan_unsub.clone();
    let orphan_not_found = Arc::new(AtomicBool::new(false));
    let orphan_not_found_clone = orphan_not_found.clone();
    let block_orphan_unsub = Arc::new(AtomicBool::new(false));
    let block_orphan_unsub_clone = block_orphan_unsub.clone();
    let orphan_unsub_started = Arc::new(tokio::sync::Notify::new());
    let orphan_unsub_started_clone = orphan_unsub_started.clone();
    let release_orphan_unsub = Arc::new(tokio::sync::Notify::new());
    let release_orphan_unsub_clone = release_orphan_unsub.clone();
    let matrix_revoked = Arc::new(AtomicBool::new(false));
    let matrix_revoked_clone = matrix_revoked.clone();
    let fail_sub_b_once = Arc::new(AtomicBool::new(false));
    let fail_sub_b_once_clone = fail_sub_b_once.clone();
    let fail_sub_a_once = Arc::new(AtomicBool::new(false));
    let fail_sub_a_once_clone = fail_sub_a_once.clone();
    let sub_a_not_found_for_a = Arc::new(AtomicBool::new(false));
    let sub_a_not_found_for_a_clone = sub_a_not_found_for_a.clone();
    let deleted_subs = Arc::new(Mutex::new(std::collections::HashSet::<String>::new()));
    let deleted_subs_clone = deleted_subs.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");
    let recorded = Arc::new(Mutex::new(Vec::<Req>::new()));
    let rec_clone = recorded.clone();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let rec = rec_clone.clone();
            let base_url = base_str.clone();
            let delay_id = delay_id_clone.clone();
            let sub_started = sub_started_clone.clone();
            let release_sub = release_sub_clone.clone();
            let logout_started = logout_started_clone.clone();
            let release_logout = release_logout_clone.clone();
            let block_logout = block_logout_clone.clone();
            let block_dup_sub = block_dup_sub_clone.clone();
            let fail_orphan_unsub = fail_orphan_unsub_clone.clone();
            let orphan_not_found = orphan_not_found_clone.clone();
            let block_orphan_unsub = block_orphan_unsub_clone.clone();
            let orphan_unsub_started = orphan_unsub_started_clone.clone();
            let release_orphan_unsub = release_orphan_unsub_clone.clone();
            let matrix_revoked = matrix_revoked_clone.clone();
            let fail_sub_b_once = fail_sub_b_once_clone.clone();
            let fail_sub_a_once = fail_sub_a_once_clone.clone();
            let sub_a_not_found_for_a = sub_a_not_found_for_a_clone.clone();
            let deleted_subs = deleted_subs_clone.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16 * 1024];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                    return;
                };
                let mut lines = head.lines();
                let req_line = lines.next().unwrap_or("");
                let mut parts = req_line.split_whitespace();
                let method = parts.next().unwrap_or("").to_string();
                let path = parts.next().unwrap_or("").to_string();
                let mut auth = None;
                for line in lines {
                    if let Some((k, v)) = line.split_once(':')
                        && k.eq_ignore_ascii_case("authorization")
                    {
                        auth = Some(v.trim().to_string());
                    }
                }
                let r = Req {
                    method,
                    path,
                    auth,
                    body: body_part.to_string(),
                };
                rec.lock().unwrap().push(r.clone());

                let (status, resp_body) = if r.path == "/_matrix/client/v1/auth_metadata" {
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "issuer": format!("{base_url}/"),
                            "authorization_endpoint": format!("{base_url}/oauth2/auth"),
                            "token_endpoint": format!("{base_url}/oauth2/token")
                        }))
                        .unwrap(),
                    )
                } else if r.path == "/oauth2/token" {
                    if matrix_revoked.load(Ordering::SeqCst) {
                        (400, b"{\"error\":\"invalid_grant\"}".to_vec())
                    } else if r.body.contains("rt-switch-a") {
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "access_token": "tok-refreshed-switch-a",
                                "token_type": "Bearer",
                                "expires_in": 600,
                                "refresh_token": "rt-switch-a-2"
                            }))
                            .unwrap(),
                        )
                    } else {
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "access_token": "tok-short-life",
                                "token_type": "Bearer",
                                "expires_in": 30,
                                "refresh_token": "rt-short"
                            }))
                            .unwrap(),
                        )
                    }
                } else if r.path == "/_matrix/client/unstable/org.matrix.msc4143/rtc/transports" {
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "rtc_transports": [{ "type": "livekit", "livekit_service_url": base_url }]
                        }))
                        .unwrap(),
                    )
                } else if r.path.ends_with("/openid/request_token") {
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "access_token": "oid",
                            "token_type": "Bearer",
                            "matrix_server_name": "alkem.io",
                            "expires_in": 3600
                        }))
                        .unwrap(),
                    )
                } else if r.path == "/sfu/get" {
                    (
                        200,
                        serde_json::to_vec(&json!({ "url": "wss://lk.alkem.io", "jwt": "jwt" }))
                            .unwrap(),
                    )
                } else if r
                    .path
                    .contains("/delayed_event/org.matrix.msc3401.call.member/")
                {
                    (
                        200,
                        serde_json::to_vec(&json!({ "delay_id": delay_id })).unwrap(),
                    )
                } else if r.path.contains("/state/org.matrix.msc3401.call.member/") {
                    (
                        200,
                        b"{\"event_id\":\"$01960f0c-6c2d-7a2b-8f1e-123456789abc\"}".to_vec(),
                    )
                } else if r.path.ends_with("/restart") || r.path.ends_with("/send") {
                    (200, b"{}".to_vec())
                } else if r.path == "/_matrix/client/v3/logout" {
                    if block_logout.swap(false, Ordering::SeqCst) {
                        logout_started.notify_waiters();
                        release_logout.notified().await;
                    }
                    matrix_revoked.store(true, Ordering::SeqCst);
                    (200, b"{}".to_vec())
                } else if r.path == "/graphql" {
                    if r.body.contains("unsubscribePush") {
                        if r.body.contains(&sub_orphan.to_string())
                            && block_orphan_unsub.swap(false, Ordering::SeqCst)
                        {
                            orphan_unsub_started.notify_waiters();
                            release_orphan_unsub.notified().await;
                        }
                        if r.body.contains(&sub_orphan.to_string())
                            && fail_orphan_unsub.load(Ordering::SeqCst)
                        {
                            (503, b"{\"error\":\"unavailable\"}".to_vec())
                        } else if r.body.contains(&sub_orphan.to_string())
                            && orphan_not_found.load(Ordering::SeqCst)
                        {
                            // Exact `server-go` GraphQL NOT_FOUND shape when row was already deleted.
                            (
                                200,
                                serde_json::to_vec(&json!({
                                    "errors": [{
                                        "message": "not found",
                                        "extensions": { "code": "NOT_FOUND" }
                                    }]
                                }))
                                .unwrap(),
                            )
                        } else if r.body.contains(&sub_dup.to_string()) {
                            // Match pinned `server-go`: deleting a missing row returns an error!
                            let first = deleted_subs.lock().unwrap().insert(sub_dup.to_string());
                            if first {
                                (
                                    200,
                                    serde_json::to_vec(
                                        &json!({ "data": { "unsubscribePush": true } }),
                                    )
                                    .unwrap(),
                                )
                            } else {
                                (
                                    200,
                                    serde_json::to_vec(&json!({
                                        "errors": [{ "message": "notification device not found" }]
                                    }))
                                    .unwrap(),
                                )
                            }
                        } else if r.body.contains(&sub_a.to_string())
                            && r.auth.as_deref() == Some("Bearer tok-owner-a")
                        {
                            if fail_sub_a_once.swap(false, Ordering::SeqCst) {
                                (503, b"{\"error\":\"unavailable\"}".to_vec())
                            } else if sub_a_not_found_for_a.load(Ordering::SeqCst) {
                                (
                                    200,
                                    serde_json::to_vec(&json!({
                                        "errors": [{
                                            "message": "not found",
                                            "extensions": { "code": "NOT_FOUND" }
                                        }]
                                    }))
                                    .unwrap(),
                                )
                            } else {
                                (
                                    200,
                                    serde_json::to_vec(
                                        &json!({ "data": { "unsubscribePush": true } }),
                                    )
                                    .unwrap(),
                                )
                            }
                        } else if r.body.contains(&sub_b.to_string())
                            && fail_sub_b_once.swap(false, Ordering::SeqCst)
                        {
                            (503, b"{\"error\":\"unavailable\"}".to_vec())
                        } else {
                            (
                                200,
                                serde_json::to_vec(&json!({ "data": { "unsubscribePush": true } }))
                                    .unwrap(),
                            )
                        }
                    } else if r.body.contains("ep-orphan") {
                        sub_started.notify_waiters();
                        release_sub.notified().await;
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "data": {
                                    "subscribePush": {
                                        "id": sub_orphan.to_string(),
                                        "transport": "apns",
                                        "status": "ACTIVE",
                                        "userAgent": null
                                    }
                                }
                            }))
                            .unwrap(),
                        )
                    } else if r.body.contains("ep-dup") {
                        if block_dup_sub.swap(false, Ordering::SeqCst) {
                            sub_started.notify_waiters();
                            release_sub.notified().await;
                        }
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "data": {
                                    "subscribePush": {
                                        "id": sub_dup.to_string(),
                                        "transport": "apns",
                                        "status": "ACTIVE",
                                        "userAgent": null
                                    }
                                }
                            }))
                            .unwrap(),
                        )
                    } else {
                        let id = if r.body.contains("ep-b") {
                            sub_b
                        } else {
                            sub_a
                        };
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "data": {
                                    "subscribePush": {
                                        "id": id.to_string(),
                                        "transport": "apns",
                                        "status": "ACTIVE",
                                        "userAgent": null
                                    }
                                }
                            }))
                            .unwrap(),
                        )
                    }
                } else {
                    (404, b"{}".to_vec())
                };

                let header = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_body.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_body).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap());

    // 1) Orphan `subscribePush` whose compensating `unsubscribePush` hits 503 ->
    //    NEITHER `register_push_token` NOR `logout()` may report success while orphan stays
    //    active, and a follow-up `logout()` retries and cleans up `sub_orphan`!
    fail_orphan_unsub.store(true, Ordering::SeqCst);
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-1".into()),
            access_token: "tok-orphan".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    let eng_reg = engine.clone();
    let reg_task = tokio::spawn(async move {
        eng_reg
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-orphan", None)
            .await
    });
    sub_started.notified().await;

    let mut events = engine.subscribe();
    let eng_lo = engine.clone();
    let lo_task = tokio::spawn(async move { eng_lo.logout().await });
    // Local sign-out completes immediately even while `subscribePush` holds `push_lock`.
    tokio::time::timeout(std::time::Duration::from_secs(2), async {
        loop {
            if let Ok(CoreEvent::SessionChanged {
                authenticated: false,
            }) = events.recv().await
            {
                break;
            }
        }
    })
    .await
    .unwrap();
    release_sub.notify_waiters();
    assert!(matches!(
        reg_task.await.unwrap(),
        Err(DomainError::Unavailable(_))
    ));
    assert!(matches!(
        lo_task.await.unwrap(),
        Err(DomainError::Unavailable(_))
    ));

    // Cancel a retry `logout()` mid-flight while `unsubscribePush(sub_orphan)` is pending ->
    // `sub_orphan` MUST remain queued (never drained/dropped before completion)!
    fail_orphan_unsub.store(false, Ordering::SeqCst);
    block_orphan_unsub.store(true, Ordering::SeqCst);
    let eng_cancel_lo = engine.clone();
    let cancel_lo_task = tokio::spawn(async move { eng_cancel_lo.logout().await });
    orphan_unsub_started.notified().await;
    cancel_lo_task.abort();
    let _ = cancel_lo_task.await;
    release_orphan_unsub.notify_waiters();

    // Now simulate that the previous deletion committed on server before response was lost
    // -> server returns `NOT_FOUND` -> next `logout()` actually sends one more retry,
    // treats `NOT_FOUND` as cleaned up, and succeeds!
    orphan_not_found.store(true, Ordering::SeqCst);
    let unsub_count_before = recorded
        .lock()
        .unwrap()
        .iter()
        .filter(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_orphan.to_string())
        })
        .count();
    engine.logout().await.unwrap();
    let unsub_count_after = recorded
        .lock()
        .unwrap()
        .iter()
        .filter(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_orphan.to_string())
        })
        .count();
    assert_eq!(
        unsub_count_after,
        unsub_count_before + 1,
        "post-cancellation follow-up logout did not send a retry unsubscribePush!"
    );
    orphan_not_found.store(false, Ordering::SeqCst);

    // 2) Re-registering the SAME endpoint (`ep-dup` -> `sub_dup`) while `logout()` runs ->
    //    orphan cleanup deletes `sub_dup` ONCE; `logout()` MUST NOT double-delete it!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-dup".into()),
            access_token: "tok-dup".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-dup", None)
        .await
        .unwrap();
    block_dup_sub.store(true, Ordering::SeqCst);
    let eng_dup_reg = engine.clone();
    let dup_reg_task = tokio::spawn(async move {
        eng_dup_reg
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-dup", None)
            .await
    });
    sub_started.notified().await;
    let mut dup_events = engine.subscribe();
    let eng_dup_lo = engine.clone();
    let dup_lo_task = tokio::spawn(async move { eng_dup_lo.logout().await });
    tokio::time::timeout(std::time::Duration::from_secs(2), async {
        loop {
            if let Ok(CoreEvent::SessionChanged {
                authenticated: false,
            }) = dup_events.recv().await
            {
                break;
            }
        }
    })
    .await
    .unwrap();
    release_sub.notify_waiters();
    assert!(matches!(
        dup_reg_task.await.unwrap(),
        Err(DomainError::Unauthenticated(_))
    ));
    // Must succeed cleanly with ZERO duplicate `unsubscribePush(sub_dup)` error!
    dup_lo_task.await.unwrap().unwrap();
    assert_eq!(
        recorded
            .lock()
            .unwrap()
            .iter()
            .filter(|r| {
                r.path == "/graphql"
                    && r.body.contains("unsubscribePush")
                    && r.body.contains(&sub_dup.to_string())
            })
            .count(),
        1
    );

    // 3) Same-account re-login registers a DIFFERENT endpoint (`ep-b` -> `sub_b`) while delayed
    //    logout of `sub_a` is pending -> delayed logout MUST still unsubscribe `sub_a`!
    matrix_revoked.store(false, Ordering::SeqCst);
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-2".into()),
            access_token: "tok-a".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
        .await
        .unwrap();

    block_logout.store(true, Ordering::SeqCst);
    let eng_lo2 = engine.clone();
    let lo_task2 = tokio::spawn(async move { eng_lo2.logout().await });
    logout_started.notified().await;

    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-3".into()),
            access_token: "tok-b".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-b", None)
        .await
        .unwrap();

    release_logout.notify_waiters();
    lo_task2.await.unwrap().unwrap();
    assert!(recorded.lock().unwrap().iter().any(|r| {
        r.path == "/graphql"
            && r.body.contains("unsubscribePush")
            && r.body.contains(&sub_a.to_string())
    }));

    // 4) Post-Matrix-`/logout` leeway: Matrix `/logout` refreshes to `tok-short-life` (expires
    //    in 30s, inside the 60s leeway window) and revokes the refresh grant -> GraphQL
    //    `unsubscribePush` MUST send `Bearer tok-short-life` directly without failing to refresh!
    matrix_revoked.store(false, Ordering::SeqCst);
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-leeway".into()),
            access_token: "tok-exp".into(),
            refresh_token: Some("rt-leeway".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    engine.logout().await.unwrap();
    assert!(recorded.lock().unwrap().iter().any(|r| {
        r.path == "/graphql"
            && r.body.contains("unsubscribePush")
            && r.body.contains(&sub_b.to_string())
            && r.auth.as_deref() == Some("Bearer tok-short-life")
    }));

    // 5) Direct account switch without `logout()` drains `active_calls` AND refreshes
    //    Account A's EXPIRED bearer via its refresh token to unsubscribe Account A's push!
    matrix_revoked.store(false, Ordering::SeqCst);
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-call-a".into()),
            access_token: "tok-call-a".into(),
            refresh_token: Some("rt-switch-a".into()),
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine.join_call(room_id, "call-a").await.unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
        .await
        .unwrap();
    // Simulate Account A's bearer expiring before direct switch to Account B.
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-call-a".into()),
            access_token: "tok-call-a-expired".into(),
            refresh_token: Some("rt-switch-a".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();

    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: codec.format_user(actor_b),
            device_id: DeviceId("dev-call-b".into()),
            access_token: "tok-call-b".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine.leave_call(room_id).await.unwrap();
    assert!(
        !recorded
            .lock()
            .unwrap()
            .iter()
            .any(|r| r.auth.as_deref() == Some("Bearer tok-call-b")),
        "Account B's bearer was used to leave Account A's call after direct account switch!"
    );
    let mut saw_displaced_unsub = false;
    for _ in 0..40 {
        if recorded.lock().unwrap().iter().any(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_a.to_string())
                && r.auth.as_deref() == Some("Bearer tok-refreshed-switch-a")
        }) {
            saw_displaced_unsub = true;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    assert!(
        saw_displaced_unsub,
        "direct account switch did not refresh Account A's expired bearer to unsubscribe push!"
    );

    // 6) Same-UUID owner change (Account A -> Account B registers same `sub_a`):
    //    Account A's displaced cleanup hits 503 initially (staying queued), Account B registers
    //    the exact same `sub_a` (taking ownership on `server-go`), then on Account B's `logout()`
    //    Account A's retry receives `NOT_FOUND` -> MUST NOT suppress Account B's own
    //    `unsubscribePush(sub_a)`!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-owner-a".into()),
            access_token: "tok-owner-a".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
        .await
        .unwrap();

    fail_sub_a_once.store(true, Ordering::SeqCst);
    sub_a_not_found_for_a.store(true, Ordering::SeqCst);
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: codec.format_user(actor_b),
            device_id: DeviceId("dev-owner-b".into()),
            access_token: "tok-owner-b".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    // Wait until Account A's first background attempt hits 503 (leaving `(actor, sub_a)` pending).
    for _ in 0..40 {
        if !fail_sub_a_once.load(Ordering::SeqCst) {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    assert!(!fail_sub_a_once.load(Ordering::SeqCst));
    // Account B registers the exact same endpoint (`ep-a` -> `sub_a`) and then logs out!
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
        .await
        .unwrap();
    engine.logout().await.unwrap();
    // Account B's own unsubscribePush MUST have completed synchronously during Account B's logout!
    assert!(
        recorded.lock().unwrap().iter().any(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_a.to_string())
                && r.auth.as_deref() == Some("Bearer tok-owner-b")
        }),
        "Account A's NOT_FOUND cleanup suppressed Account B's logout unsubscribe for same sub_id!"
    );
    // Account A's idle pending entry is retried in a detached background task (never blocking B).
    let mut saw_owner_a_retry = false;
    for _ in 0..40 {
        if recorded
            .lock()
            .unwrap()
            .iter()
            .filter(|r| {
                r.path == "/graphql"
                    && r.body.contains("unsubscribePush")
                    && r.body.contains(&sub_a.to_string())
                    && r.auth.as_deref() == Some("Bearer tok-owner-a")
            })
            .count()
            >= 2
        {
            saw_owner_a_retry = true;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    assert!(
        saw_owner_a_retry,
        "Account A's pending unsubscribe was not retried!"
    );

    // 7) First `logout()` hitting 503 on `unsubscribePush(sub_b)` retains `(actor_b, sub_b)`
    //    in `pending_push_unsubscribes` so a follow-up `logout()` retries and succeeds!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: codec.format_user(actor_b),
            device_id: DeviceId("dev-retry-lo".into()),
            access_token: "tok-retry-lo".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-b", None)
        .await
        .unwrap();
    fail_sub_b_once.store(true, Ordering::SeqCst);
    assert!(matches!(
        engine.logout().await,
        Err(DomainError::Unavailable(_))
    ));
    let retry_count_before = recorded
        .lock()
        .unwrap()
        .iter()
        .filter(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_b.to_string())
                && r.auth.as_deref() == Some("Bearer tok-retry-lo")
        })
        .count();
    assert_eq!(retry_count_before, 1);
    engine.logout().await.unwrap();
    let retry_count_after = recorded
        .lock()
        .unwrap()
        .iter()
        .filter(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_b.to_string())
                && r.auth.as_deref() == Some("Bearer tok-retry-lo")
        })
        .count();
    assert_eq!(
        retry_count_after, 2,
        "follow-up logout did not retry the failed first-attempt unsubscribePush!"
    );
}

#[tokio::test]
async fn logout_round16_secure_store_cancel_handoff_stalled_switch_and_overlap() {
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, Mutex};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    struct FailDeleteOnceStore {
        inner: InMemorySecureStore,
        fail_delete: AtomicBool,
    }
    impl alkemio_auth::SecureStore for FailDeleteOnceStore {
        fn get(&self, key: &str) -> alkemio_domain::DomainResult<Option<String>> {
            self.inner.get(key)
        }
        fn set(&self, key: &str, value: &str) -> alkemio_domain::DomainResult<()> {
            if key == "amsg.auth.session.head" && self.fail_delete.swap(false, Ordering::SeqCst) {
                return Err(DomainError::Storage("keychain temporarily locked".into()));
            }
            self.inner.set(key, value)
        }
        fn delete(&self, key: &str) -> alkemio_domain::DomainResult<()> {
            if self.fail_delete.swap(false, Ordering::SeqCst) {
                return Err(DomainError::Storage("keychain temporarily locked".into()));
            }
            self.inner.delete(key)
        }
    }

    #[derive(Clone, Debug)]
    struct Req {
        path: String,
        auth: Option<String>,
        body: String,
    }

    let actor_a = ActorId(Uuid::new_v4());
    let actor_b = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let sub_a = Uuid::new_v4();
    let sub_b = Uuid::new_v4();
    let codec = MatrixIdCodec::new("alkem.io").unwrap();

    let stall_token = Arc::new(AtomicBool::new(false));
    let stall_token_c = stall_token.clone();
    let token_hit = Arc::new(tokio::sync::Notify::new());
    let token_hit_c = token_hit.clone();
    let release_token = Arc::new(tokio::sync::Notify::new());
    let release_token_c = release_token.clone();
    let seen_rts = Arc::new(Mutex::new(std::collections::HashSet::<String>::new()));
    let seen_rts_c = seen_rts.clone();

    let block_logout = Arc::new(AtomicBool::new(false));
    let block_logout_c = block_logout.clone();
    let logout_hit = Arc::new(tokio::sync::Notify::new());
    let logout_hit_c = logout_hit.clone();
    let release_logout = Arc::new(tokio::sync::Notify::new());
    let release_logout_c = release_logout.clone();
    let lost_logout_resp = Arc::new(AtomicBool::new(false));
    let lost_logout_resp_c = lost_logout_resp.clone();
    let lost_grant_revoked = Arc::new(AtomicBool::new(false));
    let lost_grant_revoked_c = lost_grant_revoked.clone();
    let fail_blocked_logout = Arc::new(AtomicBool::new(false));
    let fail_blocked_logout_c = fail_blocked_logout.clone();
    let stall_gql_unsub_a = Arc::new(AtomicBool::new(false));
    let stall_gql_unsub_a_c = stall_gql_unsub_a.clone();
    let gql_unsub_a_hit = Arc::new(tokio::sync::Notify::new());
    let gql_unsub_a_hit_c = gql_unsub_a_hit.clone();
    let release_gql_unsub_a = Arc::new(tokio::sync::Notify::new());
    let release_gql_unsub_a_c = release_gql_unsub_a.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");
    let recorded = Arc::new(Mutex::new(Vec::<Req>::new()));
    let rec_c = recorded.clone();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let rec = rec_c.clone();
            let base_url = base_str.clone();
            let stall_tok = stall_token_c.clone();
            let tok_hit = token_hit_c.clone();
            let rel_tok = release_token_c.clone();
            let seen = seen_rts_c.clone();
            let blk_lo = block_logout_c.clone();
            let lo_hit = logout_hit_c.clone();
            let rel_lo = release_logout_c.clone();
            let lost_lo = lost_logout_resp_c.clone();
            let lost_rev = lost_grant_revoked_c.clone();
            let fail_blk_lo = fail_blocked_logout_c.clone();
            let stall_unsub_a = stall_gql_unsub_a_c.clone();
            let unsub_a_hit = gql_unsub_a_hit_c.clone();
            let rel_unsub_a = release_gql_unsub_a_c.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16 * 1024];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                    return;
                };
                let mut lines = head.lines();
                let req_line = lines.next().unwrap_or("");
                let path = req_line.split_whitespace().nth(1).unwrap_or("").to_string();
                let mut auth = None;
                for line in lines {
                    if let Some((k, v)) = line.split_once(':')
                        && k.eq_ignore_ascii_case("authorization")
                    {
                        auth = Some(v.trim().to_string());
                    }
                }
                let r = Req {
                    path,
                    auth,
                    body: body_part.to_string(),
                };
                rec.lock().unwrap().push(r.clone());

                let (status, resp_body) = if r.path == "/_matrix/client/v1/auth_metadata" {
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "issuer": format!("{base_url}/"),
                            "authorization_endpoint": format!("{base_url}/oauth2/auth"),
                            "token_endpoint": format!("{base_url}/oauth2/token")
                        }))
                        .unwrap(),
                    )
                } else if r.path == "/oauth2/token" {
                    let form: std::collections::HashMap<String, String> =
                        url::form_urlencoded::parse(r.body.as_bytes())
                            .into_owned()
                            .collect();
                    let rt = form.get("refresh_token").cloned().unwrap_or_default();
                    if (rt.starts_with("rt-lost-resp") && lost_rev.load(Ordering::SeqCst))
                        || !seen.lock().unwrap().insert(rt.clone())
                    {
                        (400, b"{\"error\":\"invalid_grant\"}".to_vec())
                    } else {
                        tok_hit.notify_waiters();
                        if stall_tok.load(Ordering::SeqCst) {
                            rel_tok.notified().await;
                        }
                        let (tok, exp) = if rt == "rt-handoff" {
                            ("tok-after-cancel-handoff", 600)
                        } else if rt == "rt-lost-resp" {
                            ("tok-lost-resp-short", 30)
                        } else {
                            ("tok-stalled-switch-refreshed", 600)
                        };
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "access_token": tok,
                                "token_type": "Bearer",
                                "expires_in": exp,
                                "refresh_token": format!("{rt}-next")
                            }))
                            .unwrap(),
                        )
                    }
                } else if r.path.contains("/typing/") {
                    (200, b"{}".to_vec())
                } else if r.path == "/_matrix/client/v3/logout" {
                    if blk_lo.swap(false, Ordering::SeqCst) {
                        lo_hit.notify_waiters();
                        rel_lo.notified().await;
                        if fail_blk_lo.swap(false, Ordering::SeqCst) {
                            let body = b"{\"errcode\":\"M_UNKNOWN\",\"error\":\"server down\"}";
                            let hdr = format!(
                                "HTTP/1.1 503 Service Unavailable\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                                body.len()
                            );
                            let _ = socket.write_all(hdr.as_bytes()).await;
                            let _ = socket.write_all(body).await;
                            return;
                        }
                    }
                    if r.auth.as_deref() == Some("Bearer tok-lost-resp-short") {
                        if lost_lo.swap(false, Ordering::SeqCst) {
                            // Server revoked the device + refresh grant, then TCP connection dropped!
                            // Also stall `/oauth2/token` to prove push cleanup does NOT wait on OAuth!
                            lost_rev.store(true, Ordering::SeqCst);
                            stall_tok.store(true, Ordering::SeqCst);
                            drop(socket);
                            return;
                        } else if lost_rev.load(Ordering::SeqCst) {
                            (
                                401,
                                b"{\"errcode\":\"M_UNKNOWN_TOKEN\",\"error\":\"revoked\"}".to_vec(),
                            )
                        } else {
                            (200, b"{}".to_vec())
                        }
                    } else {
                        (200, b"{}".to_vec())
                    }
                } else if r.path == "/graphql" {
                    if r.body.contains("unsubscribePush") {
                        if r.auth.as_deref() == Some("Bearer tok-stalled-gql-a")
                            && stall_unsub_a.swap(false, Ordering::SeqCst)
                        {
                            unsub_a_hit.notify_waiters();
                            rel_unsub_a.notified().await;
                        }
                        (
                            200,
                            serde_json::to_vec(&json!({ "data": { "unsubscribePush": true } }))
                                .unwrap(),
                        )
                    } else {
                        let id = if r.body.contains("ep-b") {
                            sub_b
                        } else {
                            sub_a
                        };
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "data": {
                                    "subscribePush": {
                                        "id": id.to_string(),
                                        "transport": "apns",
                                        "status": "ACTIVE",
                                        "userAgent": null
                                    }
                                }
                            }))
                            .unwrap(),
                        )
                    }
                } else {
                    (404, b"{}".to_vec())
                };

                let header = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_body.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_body).await;
            });
        }
    });

    let store = Arc::new(FailDeleteOnceStore {
        inner: InMemorySecureStore::default(),
        fail_delete: AtomicBool::new(false),
    });
    let tmp = tempfile::tempdir().unwrap();
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine = Arc::new(MessengerEngine::new(config, store.clone()).unwrap());

    // 1) SecureStore::delete failure during `logout()` MUST NOT clear `push_subscription_id`
    //    or `runtime`; a retry `logout()` clears the session AND unsubscribes `sub_a`!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-store-fail".into()),
            access_token: "tok-store-fail".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
        .await
        .unwrap();
    store.fail_delete.store(true, Ordering::SeqCst);
    assert!(matches!(
        engine.logout().await,
        Err(DomainError::Storage(_))
    ));
    // Session still intact -> follow-up logout succeeds and sends `unsubscribePush(sub_a)`!
    engine.logout().await.unwrap();
    assert!(
        recorded.lock().unwrap().iter().any(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_a.to_string())
                && r.auth.as_deref() == Some("Bearer tok-store-fail")
        }),
        "SecureStore::delete failure lost active push subscription on follow-up logout!"
    );

    // 2) Cancelling `logout()` while `LogoutTokenProvider::adopt_inflight_if_present` awaits
    //    a stalled single-use refresh (`rt-handoff`) MUST keep the watch receiver intact so a
    //    follow-up `logout()` adopts the rotated token and unsubscribes `sub_a`!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-handoff".into()),
            access_token: "tok-live".into(),
            refresh_token: Some("rt-handoff".into()),
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
        .await
        .unwrap();
    // Mark access token expired so foreground typing starts a detached refresh (`rt-handoff`).
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-handoff".into()),
            access_token: "tok-expired-handoff".into(),
            refresh_token: Some("rt-handoff".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    stall_token.store(true, Ordering::SeqCst);
    let eng_fg = engine.clone();
    let fg_typing = tokio::spawn(async move { eng_fg.set_typing(room_id, true).await });
    token_hit.notified().await;

    let mut events = engine.subscribe();
    let eng_cancel_lo = engine.clone();
    let cancel_lo = tokio::spawn(async move { eng_cancel_lo.logout().await });
    // Wait until local teardown finishes (meaning `logout()` now awaits `adopt_inflight_if_present`).
    tokio::time::timeout(std::time::Duration::from_secs(2), async {
        loop {
            if let Ok(CoreEvent::SessionChanged {
                authenticated: false,
            }) = events.recv().await
            {
                break;
            }
        }
    })
    .await
    .unwrap();
    assert!(matches!(
        fg_typing.await.unwrap(),
        Err(DomainError::Unauthenticated(_))
    ));
    // Give `cancel_lo` a tick to enter `adopt_inflight_if_present`, then ABORT it!
    tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    cancel_lo.abort();
    let _ = cancel_lo.await;

    // Release the detached rotation -> follow-up `logout()` MUST adopt `tok-after-cancel-handoff`
    // AND execute BOTH Matrix `/logout` AND GraphQL `unsubscribePush(sub_a)`!
    stall_token.store(false, Ordering::SeqCst);
    release_token.notify_waiters();
    engine.logout().await.unwrap();
    assert!(
        recorded.lock().unwrap().iter().any(|r| {
            r.path == "/_matrix/client/v3/logout"
                && r.auth.as_deref() == Some("Bearer tok-after-cancel-handoff")
        }),
        "cancelling logout mid-handoff left Matrix device grant live on follow-up logout!"
    );
    assert!(
        recorded.lock().unwrap().iter().any(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_a.to_string())
                && r.auth.as_deref() == Some("Bearer tok-after-cancel-handoff")
        }),
        "cancelling logout mid-handoff lost the rotated credential for follow-up unsubscribePush!"
    );

    // 3) Stalled outgoing OAuth refresh during direct cross-account switch MUST NOT block
    //    the new account's `register_push_token()`!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-stalled-a".into()),
            access_token: "tok-live-a".into(),
            refresh_token: Some("rt-stalled-switch".into()),
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
        .await
        .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-stalled-a".into()),
            access_token: "tok-expired-a".into(),
            refresh_token: Some("rt-stalled-switch".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();

    stall_token.store(true, Ordering::SeqCst);
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: codec.format_user(actor_b),
            device_id: DeviceId("dev-new-b".into()),
            access_token: "tok-new-b".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    // Wait until Account A's background cleanup hits `/oauth2/token` and stalls!
    token_hit.notified().await;
    // Account B's `register_push_token` AND Account B's `logout()` MUST BOTH succeed
    // immediately while Account A's OAuth refresh is STILL stalled!
    tokio::time::timeout(
        std::time::Duration::from_secs(2),
        engine.register_push_token(alkemio_domain::PushTransport::Apns, "ep-b", None),
    )
    .await
    .expect(
        "new account's register_push_token blocked on displaced account's stalled OAuth refresh!",
    )
    .unwrap();
    tokio::time::timeout(std::time::Duration::from_secs(2), engine.logout())
        .await
        .expect("new account's logout() blocked on displaced account's stalled OAuth refresh!")
        .unwrap();
    assert!(
        recorded.lock().unwrap().iter().any(|r| {
            r.path == "/_matrix/client/v3/logout" && r.auth.as_deref() == Some("Bearer tok-new-b")
        }),
        "new account's Matrix /logout did not run while old account's refresh was stalled!"
    );
    assert!(
        recorded.lock().unwrap().iter().any(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_b.to_string())
                && r.auth.as_deref() == Some("Bearer tok-new-b")
        }),
        "new account's unsubscribePush did not run while old account's refresh was stalled!"
    );
    // Release Account A's OAuth refresh and confirm its displaced unsubscribe completes.
    stall_token.store(false, Ordering::SeqCst);
    release_token.notify_waiters();
    let mut saw_stalled_unsub = false;
    for _ in 0..40 {
        if recorded.lock().unwrap().iter().any(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_a.to_string())
                && r.auth.as_deref() == Some("Bearer tok-stalled-switch-refreshed")
        }) {
            saw_stalled_unsub = true;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    assert!(saw_stalled_unsub);

    // 4) Earlier delayed `logout_1` MUST NOT discard `(actor_a, sub_a)` queued by a later
    //    `logout_2` after same-account re-login reuses `sub_a`!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-overlap-1".into()),
            access_token: "tok-overlap-1".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
        .await
        .unwrap();
    block_logout.store(true, Ordering::SeqCst);
    let eng_lo1 = engine.clone();
    let lo1 = tokio::spawn(async move { eng_lo1.logout().await });
    logout_hit.notified().await;

    // Same account logs back in and re-registers `ep-a` (`sub_a`).
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-overlap-2".into()),
            access_token: "tok-overlap-2".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
        .await
        .unwrap();

    // Release `logout_1` concurrently with `logout_2` -> `sub_a` MUST be unsubscribed with
    // `tok-overlap-2` (never discarded by `logout_1` seeing a stale active snapshot)!
    let eng_lo2 = engine.clone();
    let lo2 = tokio::spawn(async move { eng_lo2.logout().await });
    release_logout.notify_waiters();
    lo1.await.unwrap().unwrap();
    lo2.await.unwrap().unwrap();
    assert!(
        recorded.lock().unwrap().iter().any(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_a.to_string())
                && r.auth.as_deref() == Some("Bearer tok-overlap-2")
        }),
        "earlier logout discarded the subscription queued by the later logout!"
    );

    // 5) Lost Matrix `/logout` response after server revoked the grant while the bearer has
    //    30s left (inside the 60s proactive refresh leeway) AND `/oauth2/token` is STALLED:
    //    - First `logout()` returns `Err(Network)` for the dropped `/logout` response, YET
    //      GraphQL `unsubscribePush(sub_a)` MUST complete IMMEDIATELY with `tok-lost-resp-short`
    //      without ever waiting on the stalled `/oauth2/token` endpoint!
    //    - Follow-up `logout()` retries Matrix `/logout`, observes `Unauthenticated`, and MUST
    //      surface `Err(Unauthenticated)` (NEVER falsely returning `Ok(())` when revocation
    //      could not be confirmed)!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-lost-resp".into()),
            access_token: "tok-lost-init".into(),
            refresh_token: Some("rt-lost-resp".into()),
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
        .await
        .unwrap();
    // Expire initial token so Matrix `/logout` refreshes to `tok-lost-resp-short` (expires_in: 30s).
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-lost-resp".into()),
            access_token: "tok-lost-expired".into(),
            refresh_token: Some("rt-lost-resp".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    lost_logout_resp.store(true, Ordering::SeqCst);
    // First logout returns Err(Network) IMMEDIATELY (never stalling on `/oauth2/token`!)...
    let first_lost_res = tokio::time::timeout(std::time::Duration::from_secs(2), engine.logout())
        .await
        .expect("push cleanup stalled waiting on OAuth instead of trying still-usable bearer!");
    assert!(matches!(first_lost_res, Err(DomainError::Network(_))));
    // ...AND GraphQL `unsubscribePush(sub_a)` ALREADY succeeded via `tok-lost-resp-short`!
    assert!(
        recorded.lock().unwrap().iter().any(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_a.to_string())
                && r.auth.as_deref() == Some("Bearer tok-lost-resp-short")
        }),
        "lost Matrix /logout response stranded GraphQL unsubscribePush during 60s refresh leeway!"
    );
    // Unstall token endpoint -> follow-up logout retries Matrix `/logout`, gets 401/invalid_grant,
    // and MUST report `Err(Unauthenticated)` (never falsely claiming confirmed revocation!).
    stall_token.store(false, Ordering::SeqCst);
    release_token.notify_waiters();
    assert!(
        matches!(engine.logout().await, Err(DomainError::Unauthenticated(_))),
        "Matrix logout Unauthenticated was silently treated as confirmed revocation!"
    );

    // 6) Follow-up `logout()` while a prior `logout()` is STILL stalled inside Matrix `/logout`
    //    MUST coalesce onto the running revocation and report its real result (NEVER falsely
    //    returning `Ok(())` early before Matrix revocation finishes)!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-coalesce".into()),
            access_token: "tok-coalesce".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    block_logout.store(true, Ordering::SeqCst);
    fail_blocked_logout.store(true, Ordering::SeqCst);
    let eng_c1 = engine.clone();
    let lo_c1 = tokio::spawn(async move { eng_c1.logout().await });
    logout_hit.notified().await;

    let eng_c2 = engine.clone();
    let lo_c2 = tokio::spawn(async move { eng_c2.logout().await });
    tokio::time::sleep(std::time::Duration::from_millis(30)).await;
    assert!(
        !lo_c2.is_finished(),
        "follow-up logout returned early while Matrix revocation was still in flight!"
    );
    release_logout.notify_waiters();
    assert!(matches!(
        lo_c1.await.unwrap(),
        Err(DomainError::Unavailable(_))
    ));
    assert!(
        matches!(lo_c2.await.unwrap(), Err(DomainError::Unavailable(_))),
        "follow-up logout did not observe the in-flight Matrix revocation failure!"
    );
    // Retry now succeeds cleanly and clears the pending Matrix logout.
    engine.logout().await.unwrap();

    // 7) Stalled GraphQL `unsubscribePush` for Account A (holding `push_locks[actor_a]`)
    //    MUST NOT block Account B's `register_push_token()` OR Account B's `logout()`!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-gql-stall-a".into()),
            access_token: "tok-stalled-gql-a".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
        .await
        .unwrap();

    stall_gql_unsub_a.store(true, Ordering::SeqCst);
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: codec.format_user(actor_b),
            device_id: DeviceId("dev-gql-stall-b".into()),
            access_token: "tok-gql-b".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    // Wait until Account A's background task is actively stalled INSIDE GraphQL `unsubscribePush`!
    gql_unsub_a_hit.notified().await;
    // Account B MUST BOTH register push AND log out immediately while Account A is stalled in GraphQL!
    tokio::time::timeout(
        std::time::Duration::from_secs(2),
        engine.register_push_token(alkemio_domain::PushTransport::Apns, "ep-b", None),
    )
    .await
    .expect("Account B's register_push_token blocked on Account A's stalled GraphQL unsubscribe!")
    .unwrap();
    tokio::time::timeout(std::time::Duration::from_secs(2), engine.logout())
        .await
        .expect("Account B's logout() blocked on Account A's stalled GraphQL unsubscribe!")
        .unwrap();
    assert!(
        recorded.lock().unwrap().iter().any(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_b.to_string())
                && r.auth.as_deref() == Some("Bearer tok-gql-b")
        }),
        "Account B's unsubscribePush did not execute while Account A was stalled in GraphQL!"
    );
    release_gql_unsub_a.notify_waiters();
}

#[tokio::test]
async fn logout_round19_same_endpoint_terminal_error_retry_reg_and_concurrent_push() {
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, Mutex};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    #[derive(Clone, Debug)]
    struct Req {
        path: String,
        auth: Option<String>,
        body: String,
    }

    let actor_a = ActorId(Uuid::new_v4());
    let actor_b = ActorId(Uuid::new_v4());
    let sub_shared = Uuid::new_v4();
    let sub_orphan = Uuid::new_v4();
    let sub_lost = Uuid::new_v4();
    let codec = MatrixIdCodec::new("alkem.io").unwrap();

    let block_sub_a = Arc::new(AtomicBool::new(false));
    let block_sub_a_c = block_sub_a.clone();
    let sub_a_hit = Arc::new(tokio::sync::Notify::new());
    let sub_a_hit_c = sub_a_hit.clone();
    let release_sub_a = Arc::new(tokio::sync::Notify::new());
    let release_sub_a_c = release_sub_a.clone();

    let block_unauth_logout = Arc::new(AtomicBool::new(false));
    let block_unauth_logout_c = block_unauth_logout.clone();
    let unauth_logout_hit = Arc::new(tokio::sync::Notify::new());
    let unauth_logout_hit_c = unauth_logout_hit.clone();
    let release_unauth_logout = Arc::new(tokio::sync::Notify::new());
    let release_unauth_logout_c = release_unauth_logout.clone();

    let fail_orphan_unsub_once = Arc::new(AtomicBool::new(false));
    let fail_orphan_unsub_once_c = fail_orphan_unsub_once.clone();

    let lost_logout_drop = Arc::new(AtomicBool::new(false));
    let lost_logout_drop_c = lost_logout_drop.clone();
    let lost_revoked = Arc::new(AtomicBool::new(false));
    let lost_revoked_c = lost_revoked.clone();
    let stall_token = Arc::new(AtomicBool::new(false));
    let stall_token_c = stall_token.clone();
    let release_token = Arc::new(tokio::sync::Notify::new());
    let release_token_c = release_token.clone();
    let block_lost_unsub = Arc::new(AtomicBool::new(false));
    let block_lost_unsub_c = block_lost_unsub.clone();
    let lost_unsub_hit = Arc::new(tokio::sync::Notify::new());
    let lost_unsub_hit_c = lost_unsub_hit.clone();
    let release_lost_unsub = Arc::new(tokio::sync::Notify::new());
    let release_lost_unsub_c = release_lost_unsub.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");
    let recorded = Arc::new(Mutex::new(Vec::<Req>::new()));
    let rec_c = recorded.clone();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let rec = rec_c.clone();
            let base_url = base_str.clone();
            let blk_sub_a = block_sub_a_c.clone();
            let sub_hit = sub_a_hit_c.clone();
            let rel_sub_a = release_sub_a_c.clone();
            let blk_unauth = block_unauth_logout_c.clone();
            let unauth_hit = unauth_logout_hit_c.clone();
            let rel_unauth = release_unauth_logout_c.clone();
            let fail_orphan_once = fail_orphan_unsub_once_c.clone();
            let lost_drop = lost_logout_drop_c.clone();
            let lost_rev = lost_revoked_c.clone();
            let stall_tok = stall_token_c.clone();
            let rel_tok = release_token_c.clone();
            let blk_lost_unsub = block_lost_unsub_c.clone();
            let lost_u_hit = lost_unsub_hit_c.clone();
            let rel_lost_unsub = release_lost_unsub_c.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16 * 1024];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                    return;
                };
                let mut lines = head.lines();
                let req_line = lines.next().unwrap_or("");
                let path = req_line.split_whitespace().nth(1).unwrap_or("").to_string();
                let mut auth = None;
                for line in lines {
                    if let Some((k, v)) = line.split_once(':')
                        && k.eq_ignore_ascii_case("authorization")
                    {
                        auth = Some(v.trim().to_string());
                    }
                }
                let r = Req {
                    path,
                    auth,
                    body: body_part.to_string(),
                };
                rec.lock().unwrap().push(r.clone());

                let (status, resp_body) = if r.path == "/_matrix/client/v1/auth_metadata" {
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "issuer": format!("{base_url}/"),
                            "authorization_endpoint": format!("{base_url}/oauth2/auth"),
                            "token_endpoint": format!("{base_url}/oauth2/token")
                        }))
                        .unwrap(),
                    )
                } else if r.path == "/oauth2/token" {
                    if stall_tok.load(Ordering::SeqCst) {
                        rel_tok.notified().await;
                    }
                    if lost_rev.load(Ordering::SeqCst) {
                        (400, b"{\"error\":\"invalid_grant\"}".to_vec())
                    } else {
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "access_token": "tok-lost-r19-short",
                                "token_type": "Bearer",
                                "expires_in": 30,
                                "refresh_token": "rt-lost-r19-next"
                            }))
                            .unwrap(),
                        )
                    }
                } else if r.path == "/_matrix/client/v3/logout" {
                    if r.auth.as_deref() == Some("Bearer tok-unauth-lo")
                        && blk_unauth.swap(false, Ordering::SeqCst)
                    {
                        unauth_hit.notify_waiters();
                        rel_unauth.notified().await;
                        (
                            401,
                            b"{\"errcode\":\"M_UNKNOWN_TOKEN\",\"error\":\"revoked\"}".to_vec(),
                        )
                    } else if r.auth.as_deref() == Some("Bearer tok-lost-r19-short") {
                        if lost_drop.swap(false, Ordering::SeqCst) {
                            lost_rev.store(true, Ordering::SeqCst);
                            stall_tok.store(true, Ordering::SeqCst);
                            drop(socket);
                            return;
                        } else if lost_rev.load(Ordering::SeqCst) {
                            (
                                401,
                                b"{\"errcode\":\"M_UNKNOWN_TOKEN\",\"error\":\"revoked\"}".to_vec(),
                            )
                        } else {
                            (200, b"{}".to_vec())
                        }
                    } else {
                        (200, b"{}".to_vec())
                    }
                } else if r.path == "/graphql" {
                    if r.body.contains("unsubscribePush") {
                        if r.body.contains(&sub_orphan.to_string())
                            && fail_orphan_once.swap(false, Ordering::SeqCst)
                        {
                            (503, b"{\"error\":\"unavailable\"}".to_vec())
                        } else if r.body.contains(&sub_lost.to_string())
                            && blk_lost_unsub.swap(false, Ordering::SeqCst)
                        {
                            lost_u_hit.notify_waiters();
                            rel_lost_unsub.notified().await;
                            (
                                200,
                                serde_json::to_vec(&json!({ "data": { "unsubscribePush": true } }))
                                    .unwrap(),
                            )
                        } else {
                            (
                                200,
                                serde_json::to_vec(&json!({ "data": { "unsubscribePush": true } }))
                                    .unwrap(),
                            )
                        }
                    } else {
                        if (r.body.contains("ep-shared") || r.body.contains("ep-orphan-r19"))
                            && blk_sub_a.swap(false, Ordering::SeqCst)
                        {
                            sub_hit.notify_waiters();
                            rel_sub_a.notified().await;
                        }
                        let id = if r.body.contains("ep-orphan-r19") {
                            sub_orphan
                        } else if r.body.contains("ep-lost-r19") {
                            sub_lost
                        } else {
                            sub_shared
                        };
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "data": {
                                    "subscribePush": {
                                        "id": id.to_string(),
                                        "transport": "apns",
                                        "status": "ACTIVE",
                                        "userAgent": null
                                    }
                                }
                            }))
                            .unwrap(),
                        )
                    }
                } else {
                    (404, b"{}".to_vec())
                };

                let header = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_body.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_body).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap());

    // 1) Same-endpoint registration race across accounts: Account A starts `subscribePush("ep-shared")`
    //    and stalls; engine switches to Account B and starts `subscribePush("ep-shared")`.
    //    Account B MUST wait on `push_register_lock` until Account A's `subscribePush` AND orphan
    //    `unsubscribePush` finish, so Account B's `subscribePush` lands LAST and is never overwritten!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-shared-a".into()),
            access_token: "tok-shared-a".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    block_sub_a.store(true, Ordering::SeqCst);
    let eng_reg_a = engine.clone();
    let reg_a = tokio::spawn(async move {
        eng_reg_a
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-shared", None)
            .await
    });
    sub_a_hit.notified().await;

    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: codec.format_user(actor_b),
            device_id: DeviceId("dev-shared-b".into()),
            access_token: "tok-shared-b".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    let eng_reg_b = engine.clone();
    let reg_b = tokio::spawn(async move {
        eng_reg_b
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-shared", None)
            .await
    });
    tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    assert!(
        !reg_b.is_finished(),
        "Account B's same-endpoint subscribePush raced concurrently with Account A's!"
    );
    release_sub_a.notify_waiters();
    assert!(matches!(
        reg_a.await.unwrap(),
        Err(DomainError::Unauthenticated(_))
    ));
    reg_b.await.unwrap().unwrap();
    // Verify strict order: A subscribePush -> A orphan unsubscribePush -> B subscribePush!
    let gql_ops: Vec<(String, String)> = recorded
        .lock()
        .unwrap()
        .iter()
        .filter(|r| {
            r.path == "/graphql"
                && (r.auth.as_deref() == Some("Bearer tok-shared-a")
                    || r.auth.as_deref() == Some("Bearer tok-shared-b"))
        })
        .map(|r| {
            let op = if r.body.contains("unsubscribePush") {
                "unsub"
            } else {
                "sub"
            };
            (r.auth.clone().unwrap_or_default(), op.to_string())
        })
        .collect();
    assert_eq!(
        gql_ops,
        vec![
            ("Bearer tok-shared-a".to_string(), "sub".to_string()),
            ("Bearer tok-shared-a".to_string(), "unsub".to_string()),
            ("Bearer tok-shared-b".to_string(), "sub".to_string()),
        ],
        "same-endpoint registration across accounts landed out of order!"
    );
    engine.logout().await.unwrap();

    // 2) Overlapping `logout()` coalescing onto a terminal `Unauthenticated` Matrix error:
    //    BOTH `lo1` AND `lo2` MUST observe `Err(DomainError::Unauthenticated(_))` (never `Ok(())`)!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-unauth-lo".into()),
            access_token: "tok-unauth-lo".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    block_unauth_logout.store(true, Ordering::SeqCst);
    let eng_u1 = engine.clone();
    let lo_u1 = tokio::spawn(async move { eng_u1.logout().await });
    unauth_logout_hit.notified().await;

    let eng_u2 = engine.clone();
    let lo_u2 = tokio::spawn(async move { eng_u2.logout().await });
    tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    assert!(!lo_u2.is_finished());
    release_unauth_logout.notify_waiters();
    assert!(matches!(
        lo_u1.await.unwrap(),
        Err(DomainError::Unauthenticated(_))
    ));
    assert!(
        matches!(lo_u2.await.unwrap(), Err(DomainError::Unauthenticated(_))),
        "overlapping logout missed terminal Unauthenticated error and returned Ok!"
    );

    // 3) Retry `logout()` with `current_actor == None` after `logout_1` was cancelled while
    //    `register_push_token` was still in flight MUST wait on `push_register_lock` and clean
    //    up the queued orphan subscription!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-orphan-r19".into()),
            access_token: "tok-orphan-r19".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    block_sub_a.store(true, Ordering::SeqCst);
    fail_orphan_unsub_once.store(true, Ordering::SeqCst);
    let eng_reg_o = engine.clone();
    let reg_o = tokio::spawn(async move {
        eng_reg_o
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-orphan-r19", None)
            .await
    });
    sub_a_hit.notified().await;

    let mut events = engine.subscribe();
    let eng_lo_o1 = engine.clone();
    let lo_o1 = tokio::spawn(async move { eng_lo_o1.logout().await });
    tokio::time::timeout(std::time::Duration::from_secs(2), async {
        loop {
            if let Ok(CoreEvent::SessionChanged {
                authenticated: false,
            }) = events.recv().await
            {
                break;
            }
        }
    })
    .await
    .unwrap();
    // Abort `lo_o1` while `reg_o` is STILL blocked inside `subscribePush`!
    lo_o1.abort();
    let _ = lo_o1.await;

    // Now start retry `lo_o2` (`current_actor == None`): MUST wait for `reg_o`!
    let eng_lo_o2 = engine.clone();
    let lo_o2 = tokio::spawn(async move { eng_lo_o2.logout().await });
    tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    assert!(
        !lo_o2.is_finished(),
        "retry logout returned before in-flight register_push_token finished!"
    );
    release_sub_a.notify_waiters();
    assert!(matches!(
        reg_o.await.unwrap(),
        Err(DomainError::Unavailable(_))
    ));
    lo_o2.await.unwrap().unwrap();
    assert!(
        recorded
            .lock()
            .unwrap()
            .iter()
            .filter(|r| {
                r.path == "/graphql"
                    && r.body.contains("unsubscribePush")
                    && r.body.contains(&sub_orphan.to_string())
            })
            .count()
            >= 2,
        "retry logout did not retry the queued orphan unsubscribePush!"
    );

    // 4) Cancelled lost-response logout -> retry logout runs Matrix retry AND GraphQL push
    //    cleanup CONCURRENTLY so even while the Matrix retry stalls on `/oauth2/token`, GraphQL
    //    `unsubscribePush(sub_lost)` executes IMMEDIATELY with the still-usable `tok-lost-r19-short`!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-lost-r19".into()),
            access_token: "tok-lost-r19-init".into(),
            refresh_token: Some("rt-lost-r19".into()),
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-lost-r19", None)
        .await
        .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-lost-r19".into()),
            access_token: "tok-lost-r19-exp".into(),
            refresh_token: Some("rt-lost-r19".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    lost_logout_drop.store(true, Ordering::SeqCst);
    block_lost_unsub.store(true, Ordering::SeqCst);
    let eng_lost_1 = engine.clone();
    let lo_lost_1 = tokio::spawn(async move { eng_lost_1.logout().await });
    // Wait until `lo_lost_1` reaches `unsubscribePush` (after Matrix `/logout` dropped TCP and
    // stalled `/oauth2/token`), then ABORT `lo_lost_1` BEFORE `unsubscribePush` completes!
    lost_unsub_hit.notified().await;
    lo_lost_1.abort();
    let _ = lo_lost_1.await;
    release_lost_unsub.notify_waiters();

    // Now start retry `lo_lost_2` WHILE `/oauth2/token` is STILL stalled!
    // GraphQL `unsubscribePush(sub_lost)` MUST execute immediately without waiting for Matrix retry!
    let unsub_before = recorded
        .lock()
        .unwrap()
        .iter()
        .filter(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_lost.to_string())
                && r.auth.as_deref() == Some("Bearer tok-lost-r19-short")
        })
        .count();
    let eng_lost_2 = engine.clone();
    let lo_lost_2 = tokio::spawn(async move { eng_lost_2.logout().await });
    let mut saw_concurrent_unsub = false;
    for _ in 0..40 {
        let count = recorded
            .lock()
            .unwrap()
            .iter()
            .filter(|r| {
                r.path == "/graphql"
                    && r.body.contains("unsubscribePush")
                    && r.body.contains(&sub_lost.to_string())
                    && r.auth.as_deref() == Some("Bearer tok-lost-r19-short")
            })
            .count();
        if count > unsub_before {
            saw_concurrent_unsub = true;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    assert!(
        saw_concurrent_unsub,
        "retry logout blocked GraphQL unsubscribePush behind stalled Matrix OAuth retry!"
    );
    // Unstall OAuth so Matrix retry settles with `Unauthenticated`.
    stall_token.store(false, Ordering::SeqCst);
    release_token.notify_waiters();
    assert!(matches!(
        lo_lost_2.await.unwrap(),
        Err(DomainError::Unauthenticated(_))
    ));
}

#[tokio::test]
async fn logout_round20_register_push_lock_order_cancel_commit_and_no_cross_account() {
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, Mutex};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    #[derive(Clone, Debug)]
    struct Req {
        path: String,
        auth: Option<String>,
        body: String,
    }

    let actor_a = ActorId(Uuid::new_v4());
    let actor_b = ActorId(Uuid::new_v4());
    let sub_a = Uuid::new_v4();
    let sub_b = Uuid::new_v4();
    let sub_cancel = Uuid::new_v4();
    let codec = MatrixIdCodec::new("alkem.io").unwrap();

    let stall_unsub_a = Arc::new(AtomicBool::new(false));
    let stall_unsub_a_c = stall_unsub_a.clone();
    let unsub_a_hit = Arc::new(tokio::sync::Notify::new());
    let unsub_a_hit_c = unsub_a_hit.clone();
    let release_unsub_a = Arc::new(tokio::sync::Notify::new());
    let release_unsub_a_c = release_unsub_a.clone();

    let stall_sub_cancel = Arc::new(AtomicBool::new(false));
    let stall_sub_cancel_c = stall_sub_cancel.clone();
    let sub_cancel_hit = Arc::new(tokio::sync::Notify::new());
    let sub_cancel_hit_c = sub_cancel_hit.clone();
    let release_sub_cancel = Arc::new(tokio::sync::Notify::new());
    let release_sub_cancel_c = release_sub_cancel.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let recorded = Arc::new(Mutex::new(Vec::<Req>::new()));
    let rec_c = recorded.clone();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let rec = rec_c.clone();
            let st_unsub_a = stall_unsub_a_c.clone();
            let u_hit = unsub_a_hit_c.clone();
            let rel_u = release_unsub_a_c.clone();
            let st_sub_c = stall_sub_cancel_c.clone();
            let s_hit = sub_cancel_hit_c.clone();
            let rel_s = release_sub_cancel_c.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16 * 1024];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                    return;
                };
                let path = head
                    .lines()
                    .next()
                    .unwrap_or("")
                    .split_whitespace()
                    .nth(1)
                    .unwrap_or("")
                    .to_string();
                let mut auth = None;
                for line in head.lines().skip(1) {
                    if let Some((k, v)) = line.split_once(':')
                        && k.eq_ignore_ascii_case("authorization")
                    {
                        auth = Some(v.trim().to_string());
                    }
                }
                let r = Req {
                    path,
                    auth,
                    body: body_part.to_string(),
                };
                rec.lock().unwrap().push(r.clone());

                let (status, resp_body) = if r.path == "/_matrix/client/v3/logout" {
                    (200, b"{}".to_vec())
                } else if r.path == "/graphql" {
                    if r.body.contains("unsubscribePush") {
                        if r.body.contains(&sub_a.to_string())
                            && st_unsub_a.swap(false, Ordering::SeqCst)
                        {
                            u_hit.notify_waiters();
                            rel_u.notified().await;
                        }
                        (
                            200,
                            serde_json::to_vec(&json!({ "data": { "unsubscribePush": true } }))
                                .unwrap(),
                        )
                    } else {
                        if r.body.contains("ep-cancel-commit")
                            && st_sub_c.swap(false, Ordering::SeqCst)
                        {
                            s_hit.notify_waiters();
                            rel_s.notified().await;
                        }
                        let id = if r.body.contains("ep-cancel-commit") {
                            sub_cancel
                        } else if r.body.contains("ep-b") {
                            sub_b
                        } else {
                            sub_a
                        };
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "data": {
                                    "subscribePush": {
                                        "id": id.to_string(),
                                        "transport": "apns",
                                        "status": "ACTIVE",
                                        "userAgent": null
                                    }
                                }
                            }))
                            .unwrap(),
                        )
                    }
                } else {
                    (404, b"{}".to_vec())
                };

                let header = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_body.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_body).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap());

    // 1 + 3) Account A's old `unsubscribePush(sub_a)` stalls holding `push_locks[actor_a]`.
    //        Account A logs back in and queues `register_push_token("ep-a-re")` (waiting on
    //        `push_locks[actor_a]` WITHOUT holding `push_register_lock`!).
    //        Switch to Account B ->
    //        (a) Account B's `register_push_token("ep-b")` MUST succeed IMMEDIATELY!
    //        (b) When Account A's stalled unsubscribe releases, Account A's queued registration
    //            MUST fail with `Unauthenticated` and NEVER send `"ep-a-re"` under Account B!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-a1".into()),
            access_token: "tok-a1".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
        .await
        .unwrap();

    stall_unsub_a.store(true, Ordering::SeqCst);
    let eng_lo_a = engine.clone();
    let lo_a = tokio::spawn(async move { eng_lo_a.logout().await });
    unsub_a_hit.notified().await;

    // Account A logs back in and calls `register_push_token("ep-a-re")` -> blocks on `push_locks[actor_a]`.
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-a2".into()),
            access_token: "tok-a2".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    let eng_reg_a = engine.clone();
    let reg_a_queued = tokio::spawn(async move {
        eng_reg_a
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
            .await
    });
    tokio::time::sleep(std::time::Duration::from_millis(20)).await;

    // Switch to Account B while Account A's `unsubscribePush` AND `register_push_token` are STILL stalled!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: codec.format_user(actor_b),
            device_id: DeviceId("dev-b1".into()),
            access_token: "tok-b1".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    tokio::time::timeout(
        std::time::Duration::from_secs(2),
        engine.register_push_token(alkemio_domain::PushTransport::Apns, "ep-b", None),
    )
    .await
    .expect("Account B's register_push_token blocked behind Account A's stalled unsubscribe!")
    .unwrap();

    // Release Account A's stalled unsubscribe -> `reg_a_queued` MUST fail with `Unauthenticated`
    // and NEVER cross into Account B's runtime!
    release_unsub_a.notify_waiters();
    lo_a.await.unwrap().unwrap();
    assert!(
        matches!(
            reg_a_queued.await.unwrap(),
            Err(DomainError::Unauthenticated(_))
        ),
        "queued Account A registration crossed into Account B's session!"
    );
    assert!(
        !recorded.lock().unwrap().iter().any(|r| {
            r.body.contains("ep-a")
                && (r.auth.as_deref() == Some("Bearer tok-a2")
                    || r.auth.as_deref() == Some("Bearer tok-b1"))
        }),
        "queued Account A registration sent ep-a after account switch!"
    );

    // 2) Cancelling `register_push_token("ep-cancel-commit")` AFTER the server received
    //    `subscribePush` (committing `sub_cancel`) MUST still record/clean up `sub_cancel`
    //    in the detached task before releasing locks so `logout()` unsubscribes `sub_cancel`!
    stall_sub_cancel.store(true, Ordering::SeqCst);
    let eng_reg_c = engine.clone();
    let reg_c = tokio::spawn(async move {
        eng_reg_c
            .register_push_token(
                alkemio_domain::PushTransport::Apns,
                "ep-cancel-commit",
                None,
            )
            .await
    });
    sub_cancel_hit.notified().await;
    // Caller cancels `register_push_token` BEFORE the server sends back `sub_cancel`!
    reg_c.abort();
    let _ = reg_c.await;

    // Now start `logout()` and release the server's `subscribePush` response:
    // `logout()` MUST wait for the detached task and ensure `sub_cancel` IS unsubscribed!
    let eng_lo_b = engine.clone();
    let lo_b = tokio::spawn(async move { eng_lo_b.logout().await });
    tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    assert!(
        !lo_b.is_finished(),
        "logout returned before detached cancelled registration received sub_cancel!"
    );
    release_sub_cancel.notify_waiters();
    lo_b.await.unwrap().unwrap();
    assert!(
        recorded.lock().unwrap().iter().any(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_cancel.to_string())
                && r.auth.as_deref() == Some("Bearer tok-b1")
        }),
        "cancelling register_push_token after server commit left sub_cancel enabled after logout!"
    );
}

#[tokio::test]
async fn logout_round21_per_endpoint_orphan_stall_lost_sub_response_and_multi_endpoint() {
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, Mutex};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    #[derive(Clone, Debug)]
    struct Req {
        path: String,
        auth: Option<String>,
        body: String,
    }

    let actor_a = ActorId(Uuid::new_v4());
    let actor_b = ActorId(Uuid::new_v4());
    let sub_a = Uuid::new_v4();
    let sub_b = Uuid::new_v4();
    let sub_lost = Uuid::new_v4();
    let sub_one = Uuid::new_v4();
    let sub_two = Uuid::new_v4();
    let codec = MatrixIdCodec::new("alkem.io").unwrap();

    let stall_sub_a = Arc::new(AtomicBool::new(false));
    let stall_sub_a_c = stall_sub_a.clone();
    let sub_a_hit = Arc::new(tokio::sync::Notify::new());
    let sub_a_hit_c = sub_a_hit.clone();
    let release_sub_a = Arc::new(tokio::sync::Notify::new());
    let release_sub_a_c = release_sub_a.clone();

    let stall_orphan_a = Arc::new(AtomicBool::new(false));
    let stall_orphan_a_c = stall_orphan_a.clone();
    let orphan_a_hit = Arc::new(tokio::sync::Notify::new());
    let orphan_a_hit_c = orphan_a_hit.clone();
    let release_orphan_a = Arc::new(tokio::sync::Notify::new());
    let release_orphan_a_c = release_orphan_a.clone();

    let drop_lost_sub_once = Arc::new(AtomicBool::new(false));
    let drop_lost_sub_once_c = drop_lost_sub_once.clone();
    // Faithful server-go `push_subscription` table: endpoint -> (id, user_agent).
    let push_table = Arc::new(Mutex::new(std::collections::HashMap::<
        String,
        (Uuid, Option<String>),
    >::new()));
    let push_table_c = push_table.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let recorded = Arc::new(Mutex::new(Vec::<Req>::new()));
    let rec_c = recorded.clone();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let rec = rec_c.clone();
            let st_sub_a = stall_sub_a_c.clone();
            let s_a_hit = sub_a_hit_c.clone();
            let rel_s_a = release_sub_a_c.clone();
            let st_orph_a = stall_orphan_a_c.clone();
            let o_a_hit = orphan_a_hit_c.clone();
            let rel_o_a = release_orphan_a_c.clone();
            let drop_lost = drop_lost_sub_once_c.clone();
            let ptable = push_table_c.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16 * 1024];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                    return;
                };
                let path = head
                    .lines()
                    .next()
                    .unwrap_or("")
                    .split_whitespace()
                    .nth(1)
                    .unwrap_or("")
                    .to_string();
                let mut auth = None;
                for line in head.lines().skip(1) {
                    if let Some((k, v)) = line.split_once(':')
                        && k.eq_ignore_ascii_case("authorization")
                    {
                        auth = Some(v.trim().to_string());
                    }
                }
                let r = Req {
                    path,
                    auth,
                    body: body_part.to_string(),
                };
                rec.lock().unwrap().push(r.clone());

                let (status, resp_body) = if r.path == "/_matrix/client/v3/logout" {
                    (200, b"{}".to_vec())
                } else if r.path == "/graphql" {
                    if r.body.contains("AlkemioPushSubscriptions") {
                        let subs: Vec<serde_json::Value> = ptable
                            .lock()
                            .unwrap()
                            .values()
                            .map(|(id, ua)| {
                                json!({
                                    "id": id.to_string(),
                                    "transport": "apns",
                                    "status": "ACTIVE",
                                    "userAgent": ua
                                })
                            })
                            .collect();
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "data": { "viewer": { "pushSubscriptions": subs } }
                            }))
                            .unwrap(),
                        )
                    } else if r.body.contains("unsubscribePush") {
                        if r.body.contains(&sub_a.to_string())
                            && st_orph_a.swap(false, Ordering::SeqCst)
                        {
                            o_a_hit.notify_waiters();
                            rel_o_a.notified().await;
                        }
                        if let Ok(v) = serde_json::from_str::<serde_json::Value>(&r.body)
                            && let Some(id_s) = v["variables"]["id"].as_str()
                        {
                            ptable
                                .lock()
                                .unwrap()
                                .retain(|_, (id, _)| id.to_string() != id_s);
                        }
                        (
                            200,
                            serde_json::to_vec(&json!({ "data": { "unsubscribePush": true } }))
                                .unwrap(),
                        )
                    } else {
                        if r.body.contains("ep-a") && st_sub_a.swap(false, Ordering::SeqCst) {
                            s_a_hit.notify_waiters();
                            rel_s_a.notified().await;
                        }
                        let parsed_v = serde_json::from_str::<serde_json::Value>(&r.body).ok();
                        let ep = parsed_v
                            .as_ref()
                            .and_then(|v| v["variables"]["endpoint"].as_str())
                            .unwrap_or("")
                            .to_string();
                        let ua = parsed_v
                            .as_ref()
                            .and_then(|v| v["variables"]["userAgent"].as_str())
                            .map(ToOwned::to_owned);
                        let id = if r.body.contains("ep-lost-sub") {
                            sub_lost
                        } else if r.body.contains("ep-one") {
                            sub_one
                        } else if r.body.contains("ep-two") {
                            sub_two
                        } else if r.body.contains("ep-b") {
                            sub_b
                        } else {
                            sub_a
                        };
                        ptable.lock().unwrap().insert(ep, (id, ua.clone()));
                        if r.body.contains("ep-lost-sub") && drop_lost.swap(false, Ordering::SeqCst)
                        {
                            // Server committed `sub_lost`, then TCP connection dropped!
                            drop(socket);
                            return;
                        }
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "data": {
                                    "subscribePush": {
                                        "id": id.to_string(),
                                        "transport": "apns",
                                        "status": "ACTIVE",
                                        "userAgent": ua
                                    }
                                }
                            }))
                            .unwrap(),
                        )
                    }
                } else {
                    (404, b"{}".to_vec())
                };

                let header = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_body.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_body).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap());

    // 1) Account A's `register_push_token("ep-a")` becomes orphaned during switch to Account B
    //    and its orphan `unsubscribePush(sub_a)` STALLS -> Account B registering a DIFFERENT
    //    endpoint `"ep-b"` MUST succeed IMMEDIATELY!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-a".into()),
            access_token: "tok-a".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    stall_sub_a.store(true, Ordering::SeqCst);
    stall_orphan_a.store(true, Ordering::SeqCst);
    let eng_reg_a = engine.clone();
    let reg_a = tokio::spawn(async move {
        eng_reg_a
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
            .await
    });
    sub_a_hit.notified().await;

    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: codec.format_user(actor_b),
            device_id: DeviceId("dev-b".into()),
            access_token: "tok-b".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    // Release A's subscribePush -> A enters stalled orphan unsubscribePush(sub_a)!
    release_sub_a.notify_waiters();
    orphan_a_hit.notified().await;

    // While A's orphan unsubscribePush(sub_a) is STILL stalled, B registers `"ep-b"` IMMEDIATELY!
    tokio::time::timeout(
        std::time::Duration::from_secs(2),
        engine.register_push_token(alkemio_domain::PushTransport::Apns, "ep-b", None),
    )
    .await
    .expect("Account B's different-endpoint register_push_token blocked on Account A's stalled orphan unsubscribe!")
    .unwrap();
    release_orphan_a.notify_waiters();
    assert!(matches!(
        reg_a.await.unwrap(),
        Err(DomainError::Unauthenticated(_))
    ));
    engine.logout().await.unwrap();

    // 2) Lost `subscribePush` response: server commits `sub_lost` and drops TCP ->
    //    `register_push_token` returns `Err(Network)`, AND subsequent `logout()` recovers
    //    `sub_lost` idempotently and calls `unsubscribePush(sub_lost)`!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: codec.format_user(actor_b),
            device_id: DeviceId("dev-b-lost".into()),
            access_token: "tok-b-lost".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    drop_lost_sub_once.store(true, Ordering::SeqCst);
    assert!(matches!(
        engine
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-lost-sub", None)
            .await,
        Err(DomainError::Network(_))
    ));
    engine.logout().await.unwrap();
    assert!(
        recorded.lock().unwrap().iter().any(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_lost.to_string())
                && r.auth.as_deref() == Some("Bearer tok-b-lost")
        }),
        "logout did not recover and unsubscribe the lost-response subscribePush endpoint!"
    );

    // 3) Multiple distinct endpoints registered in one session (`ep-one` + `ep-two`):
    //    `logout()` MUST unsubscribe BOTH `sub_one` AND `sub_two`!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: codec.format_user(actor_b),
            device_id: DeviceId("dev-b-multi".into()),
            access_token: "tok-b-multi".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-one", None)
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-two", None)
        .await
        .unwrap();
    engine.logout().await.unwrap();
    let reqs = recorded.lock().unwrap();
    assert!(
        reqs.iter().any(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_one.to_string())
                && r.auth.as_deref() == Some("Bearer tok-b-multi")
        }),
        "registering a second endpoint dropped cleanup ownership of the first endpoint!"
    );
    assert!(
        reqs.iter().any(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_two.to_string())
                && r.auth.as_deref() == Some("Bearer tok-b-multi")
        }),
        "second registered endpoint was not unsubscribed on logout!"
    );
}

#[tokio::test]
async fn logout_round22_token_err_no_recovery_unconfirmed_handover_and_indirect_endpoint_isolation()
{
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, Mutex};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    #[derive(Clone, Debug)]
    struct Req {
        path: String,
        auth: Option<String>,
        body: String,
    }

    let actor_a = ActorId(Uuid::new_v4());
    let actor_b = ActorId(Uuid::new_v4());
    let sub_a = Uuid::new_v4();
    let sub_b = Uuid::new_v4();
    let sub_handover = Uuid::new_v4();
    let codec = MatrixIdCodec::new("alkem.io").unwrap();

    let fail_token = Arc::new(AtomicBool::new(false));
    let fail_token_c = fail_token.clone();
    let stall_token = Arc::new(AtomicBool::new(false));
    let stall_token_c = stall_token.clone();
    let token_hit = Arc::new(tokio::sync::Notify::new());
    let token_hit_c = token_hit.clone();
    let release_token = Arc::new(tokio::sync::Notify::new());
    let release_token_c = release_token.clone();

    let drop_handover_sub = Arc::new(AtomicBool::new(false));
    let drop_handover_sub_c = drop_handover_sub.clone();
    let fail_precommit_sub = Arc::new(AtomicBool::new(false));
    let fail_precommit_sub_c = fail_precommit_sub.clone();
    // Faithful server-go `push_subscription` table: endpoint -> (owner_tag, id, user_agent).
    let push_table = Arc::new(Mutex::new(std::collections::HashMap::<
        String,
        (&'static str, Uuid, Option<String>),
    >::new()));
    let push_table_c = push_table.clone();

    let stall_sub_a = Arc::new(AtomicBool::new(false));
    let stall_sub_a_c = stall_sub_a.clone();
    let sub_a_hit = Arc::new(tokio::sync::Notify::new());
    let sub_a_hit_c = sub_a_hit.clone();
    let release_sub_a = Arc::new(tokio::sync::Notify::new());
    let release_sub_a_c = release_sub_a.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");
    let recorded = Arc::new(Mutex::new(Vec::<Req>::new()));
    let rec_c = recorded.clone();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let rec = rec_c.clone();
            let base_url = base_str.clone();
            let fail_tok = fail_token_c.clone();
            let stall_tok = stall_token_c.clone();
            let tok_hit = token_hit_c.clone();
            let rel_tok = release_token_c.clone();
            let drop_ho = drop_handover_sub_c.clone();
            let fail_pre = fail_precommit_sub_c.clone();
            let ptable = push_table_c.clone();
            let st_sub_a = stall_sub_a_c.clone();
            let s_a_hit = sub_a_hit_c.clone();
            let rel_s_a = release_sub_a_c.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16 * 1024];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                    return;
                };
                let path = head
                    .lines()
                    .next()
                    .unwrap_or("")
                    .split_whitespace()
                    .nth(1)
                    .unwrap_or("")
                    .to_string();
                let mut auth = None;
                for line in head.lines().skip(1) {
                    if let Some((k, v)) = line.split_once(':')
                        && k.eq_ignore_ascii_case("authorization")
                    {
                        auth = Some(v.trim().to_string());
                    }
                }
                let r = Req {
                    path,
                    auth,
                    body: body_part.to_string(),
                };
                rec.lock().unwrap().push(r.clone());

                let (status, resp_body) = if r.path == "/_matrix/client/v1/auth_metadata" {
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "issuer": format!("{base_url}/"),
                            "authorization_endpoint": format!("{base_url}/oauth2/auth"),
                            "token_endpoint": format!("{base_url}/oauth2/token")
                        }))
                        .unwrap(),
                    )
                } else if r.path == "/oauth2/token" {
                    tok_hit.notify_waiters();
                    if stall_tok.load(Ordering::SeqCst) {
                        rel_tok.notified().await;
                    }
                    if fail_tok.load(Ordering::SeqCst) {
                        (503, b"{\"error\":\"temporarily_unavailable\"}".to_vec())
                    } else {
                        let tok = if r.body.contains("rt-handover-a") {
                            "tok-handover-a-refreshed"
                        } else {
                            "tok-recovered"
                        };
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "access_token": tok,
                                "token_type": "Bearer",
                                "expires_in": 600,
                                "refresh_token": "rt-next"
                            }))
                            .unwrap(),
                        )
                    }
                } else if r.path == "/_matrix/client/v3/logout" {
                    (200, b"{}".to_vec())
                } else if r.path == "/graphql" {
                    let owner = if r
                        .auth
                        .as_deref()
                        .is_some_and(|a| a.contains("-b") || a.contains("tok-ho-b"))
                    {
                        "B"
                    } else {
                        "A"
                    };
                    if r.body.contains("AlkemioPushSubscriptions") {
                        let subs: Vec<serde_json::Value> = ptable
                            .lock()
                            .unwrap()
                            .values()
                            .filter(|(o, _, _)| *o == owner)
                            .map(|(_, id, ua)| {
                                json!({
                                    "id": id.to_string(),
                                    "transport": "apns",
                                    "status": "ACTIVE",
                                    "userAgent": ua
                                })
                            })
                            .collect();
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "data": { "viewer": { "pushSubscriptions": subs } }
                            }))
                            .unwrap(),
                        )
                    } else if r.body.contains("unsubscribePush") {
                        if let Ok(v) = serde_json::from_str::<serde_json::Value>(&r.body)
                            && let Some(id_s) = v["variables"]["id"].as_str()
                        {
                            ptable
                                .lock()
                                .unwrap()
                                .retain(|_, (o, id, _)| !(*o == owner && id.to_string() == id_s));
                        }
                        (
                            200,
                            serde_json::to_vec(&json!({ "data": { "unsubscribePush": true } }))
                                .unwrap(),
                        )
                    } else {
                        // Simulate a pre-commit 503 failure (NO row written to `push_table`!).
                        if fail_pre.swap(false, Ordering::SeqCst) {
                            (503, b"{\"error\":\"unavailable before commit\"}".to_vec())
                        } else {
                            if r.body.contains("ep-a") && st_sub_a.swap(false, Ordering::SeqCst) {
                                s_a_hit.notify_waiters();
                                rel_s_a.notified().await;
                            }
                            let parsed_v = serde_json::from_str::<serde_json::Value>(&r.body).ok();
                            let ep = parsed_v
                                .as_ref()
                                .and_then(|v| v["variables"]["endpoint"].as_str())
                                .unwrap_or("")
                                .to_string();
                            let ua = parsed_v
                                .as_ref()
                                .and_then(|v| v["variables"]["userAgent"].as_str())
                                .map(ToOwned::to_owned);
                            let id = if r.body.contains("ep-handover") {
                                sub_handover
                            } else if r.body.contains("ep-b") {
                                sub_b
                            } else {
                                sub_a
                            };
                            ptable.lock().unwrap().insert(ep, (owner, id, ua.clone()));
                            if r.body.contains("ep-handover")
                                && drop_ho.swap(false, Ordering::SeqCst)
                            {
                                drop(socket);
                                return;
                            }
                            (
                                200,
                                serde_json::to_vec(&json!({
                                    "data": {
                                        "subscribePush": {
                                            "id": id.to_string(),
                                            "transport": "apns",
                                            "status": "ACTIVE",
                                            "userAgent": ua
                                        }
                                    }
                                }))
                                .unwrap(),
                            )
                        }
                    }
                } else {
                    (404, b"{}".to_vec())
                };

                let header = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_body.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_body).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap());

    // 1) Token acquisition error BEFORE sending `subscribePush` MUST NOT record an unconfirmed
    //    registration (so `logout()` sends ZERO synthetic `subscribePush`/`unsubscribePush`!).
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-tok-err".into()),
            access_token: "tok-expired".into(),
            refresh_token: Some("rt-tok-err".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    fail_token.store(true, Ordering::SeqCst);
    assert!(
        engine
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-tok-fail", None)
            .await
            .is_err()
    );
    fail_token.store(false, Ordering::SeqCst);
    // After an ambiguous post-dispatch `/oauth2/token` 503, the single-use refresh token is
    // marked unusable (never replayed), so remote Matrix logout returns `Unauthenticated`
    // while local state is cleared and ZERO GraphQL push calls are issued for `ep-tok-fail`.
    assert!(matches!(
        engine.logout().await,
        Err(DomainError::Unauthenticated(_))
    ));
    assert_eq!(
        recorded
            .lock()
            .unwrap()
            .iter()
            .filter(|r| r.path == "/oauth2/token" && r.body.contains("rt-tok-err"))
            .count(),
        1,
        "ambiguous post-dispatch refresh token must never be replayed on logout!"
    );
    assert!(
        !recorded
            .lock()
            .unwrap()
            .iter()
            .any(|r| r.path == "/graphql" && r.body.contains("ep-tok-fail")),
        "token-acquisition error triggered synthetic subscribePush recovery on logout!"
    );

    // 2) Account A has an unconfirmed registration on `"ep-handover"` (lost response), then
    //    Account B switches in and ALSO has an unconfirmed registration on `"ep-handover"`:
    //    Account A's delayed cleanup MUST see Account B's `active_unconfirmed_endpoints` and
    //    NEVER rebind/delete `"ep-handover"` under Account A!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-ho-a".into()),
            access_token: "tok-ho-a".into(),
            refresh_token: Some("rt-handover-a".into()),
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    drop_handover_sub.store(true, Ordering::SeqCst);
    assert!(matches!(
        engine
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-handover", None)
            .await,
        Err(DomainError::Network(_))
    ));
    // Expire A's bearer so A's displaced cleanup stalls at `/oauth2/token` during switch to B!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-ho-a".into()),
            access_token: "tok-ho-a-exp".into(),
            refresh_token: Some("rt-handover-a".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    stall_token.store(true, Ordering::SeqCst);
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: codec.format_user(actor_b),
            device_id: DeviceId("dev-ho-b".into()),
            access_token: "tok-ho-b".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    token_hit.notified().await;

    // Account B registers the SAME `"ep-handover"` and also loses its response (active unconfirmed!).
    drop_handover_sub.store(true, Ordering::SeqCst);
    assert!(matches!(
        engine
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-handover", None)
            .await,
        Err(DomainError::Network(_))
    ));

    // Release Account A's OAuth refresh -> A's read-only `pushSubscriptions` sees B owns
    // `ep-handover` now, so A MUST send ZERO `subscribePush` and ZERO `unsubscribePush`!
    stall_token.store(false, Ordering::SeqCst);
    release_token.notify_waiters();
    tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    assert!(
        !recorded.lock().unwrap().iter().any(|r| {
            r.path == "/graphql"
                && r.auth.as_deref() == Some("Bearer tok-handover-a-refreshed")
                && (r.body.contains("subscribePush") || r.body.contains("unsubscribePush"))
        }),
        "Account A's delayed recovery mutated/deleted Account B's unconfirmed registration!"
    );
    // Account B logs out -> Account B cleanly discovers `sub_handover` via read-only
    // `pushSubscriptions` and unsubscribes it (NEVER replaying `subscribePush`!).
    engine.logout().await.unwrap();
    assert!(
        recorded.lock().unwrap().iter().any(|r| {
            r.path == "/graphql"
                && r.body.contains("unsubscribePush")
                && r.body.contains(&sub_handover.to_string())
                && r.auth.as_deref() == Some("Bearer tok-ho-b")
        }),
        "Account B did not recover and unsubscribe its own unconfirmed endpoint on logout!"
    );
    assert!(
        push_table.lock().unwrap().is_empty(),
        "push_table still had active rows after Account B logout!"
    );

    // 2b) Round-23 Findings #1 & #2:
    //     - Account A commits `ep-handover` and loses response (row owned by A in `push_table`!).
    //     - Switch to Account B; Account B's `register_push_token("ep-handover")` FAILS BEFORE
    //       COMMIT (`503`, so A STILL owns `ep-handover` in `push_table`!).
    //     - Account A's read-only recovery MUST NOT be discarded by B's failed attempt — A MUST
    //       discover its own committed row via `pushSubscriptions` and delete it!
    //     - Account B's logout MUST send ZERO `subscribePush` and ZERO `unsubscribePush` for
    //       its pre-commit failed attempt (never creating a row that could evict another device!).
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-r23-a".into()),
            access_token: "tok-r23-a".into(),
            refresh_token: Some("rt-handover-a".into()),
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    drop_handover_sub.store(true, Ordering::SeqCst);
    assert!(matches!(
        engine
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-handover", None)
            .await,
        Err(DomainError::Network(_))
    ));
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-r23-a".into()),
            access_token: "tok-r23-a-exp".into(),
            refresh_token: Some("rt-handover-a".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    stall_token.store(true, Ordering::SeqCst);
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: codec.format_user(actor_b),
            device_id: DeviceId("dev-r23-b".into()),
            access_token: "tok-r23-b".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    token_hit.notified().await;

    // Account B's registration fails BEFORE commit (503, NO write to `push_table`!).
    fail_precommit_sub.store(true, Ordering::SeqCst);
    assert!(matches!(
        engine
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-handover", None)
            .await,
        Err(DomainError::Unavailable(_))
    ));
    // Release Account A's OAuth -> A MUST still clean up its committed row in `push_table`!
    stall_token.store(false, Ordering::SeqCst);
    release_token.notify_waiters();
    let mut a_cleaned = false;
    for _ in 0..40 {
        if push_table.lock().unwrap().is_empty() {
            a_cleaned = true;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    assert!(
        a_cleaned,
        "Account B's pre-commit failure discarded Account A's cleanup record and left A's subscription active!"
    );
    let b_sub_count_before_logout = recorded
        .lock()
        .unwrap()
        .iter()
        .filter(|r| {
            r.path == "/graphql"
                && r.auth.as_deref() == Some("Bearer tok-r23-b")
                && (r.body.contains("subscribePush") || r.body.contains("unsubscribePush"))
        })
        .count();
    engine.logout().await.unwrap();
    let b_sub_count_after_logout = recorded
        .lock()
        .unwrap()
        .iter()
        .filter(|r| {
            r.path == "/graphql"
                && r.auth.as_deref() == Some("Bearer tok-r23-b")
                && (r.body.contains("subscribePush") || r.body.contains("unsubscribePush"))
        })
        .count();
    assert_eq!(
        b_sub_count_after_logout, b_sub_count_before_logout,
        "Account B's pre-commit failure triggered a mutating subscribePush/unsubscribePush during logout!"
    );

    // 3) Indirect endpoint isolation: Account A holds `push_endpoint_locks["ep-a"]`, Account B
    //    queues `register_push_token("ep-a")` behind A -> Account B MUST STILL be able to
    //    register `"ep-b"` AND run `logout()` cleanup for `"ep-b"` IMMEDIATELY!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-iso-a".into()),
            access_token: "tok-iso-a".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    stall_sub_a.store(true, Ordering::SeqCst);
    let eng_iso_a = engine.clone();
    let reg_iso_a = tokio::spawn(async move {
        eng_iso_a
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
            .await
    });
    sub_a_hit.notified().await;

    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: codec.format_user(actor_b),
            device_id: DeviceId("dev-iso-b".into()),
            access_token: "tok-iso-b".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    // Account B queues a registration for `"ep-a"` (blocks behind A's `push_endpoint_locks["ep-a"]`).
    let eng_iso_b_a = engine.clone();
    let reg_iso_b_a = tokio::spawn(async move {
        eng_iso_b_a
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-a", None)
            .await
    });
    tokio::time::sleep(std::time::Duration::from_millis(20)).await;

    // While B's `"ep-a"` is waiting behind A, B registers `"ep-b"` AND logs out IMMEDIATELY!
    tokio::time::timeout(
        std::time::Duration::from_secs(2),
        engine.register_push_token(alkemio_domain::PushTransport::Apns, "ep-b", None),
    )
    .await
    .expect("Account B's ep-b registration blocked behind Account B's queued ep-a registration!")
    .unwrap();
    tokio::time::timeout(std::time::Duration::from_secs(2), engine.logout())
        .await
        .expect("Account B's logout blocked behind Account B's queued ep-a registration!")
        .unwrap();
    assert!(recorded.lock().unwrap().iter().any(|r| {
        r.path == "/graphql"
            && r.body.contains("unsubscribePush")
            && r.body.contains(&sub_b.to_string())
            && r.auth.as_deref() == Some("Bearer tok-iso-b")
    }));

    release_sub_a.notify_waiters();
    assert!(matches!(
        reg_iso_a.await.unwrap(),
        Err(DomainError::Unauthenticated(_))
    ));
    assert!(matches!(
        reg_iso_b_a.await.unwrap(),
        Err(DomainError::Unauthenticated(_))
    ));
}

#[tokio::test]
async fn logout_during_inflight_complete_login_prevents_session_commit() {
    let actor = ActorId(Uuid::new_v4());
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let matrix_user = codec.format_user(actor);
    let expected_device: Arc<Mutex<Option<String>>> = Arc::new(Mutex::new(None));
    let expected_device_srv = expected_device.clone();

    let token_started = Arc::new(tokio::sync::Notify::new());
    let release_token = Arc::new(tokio::sync::Notify::new());
    let token_started_srv = token_started.clone();
    let release_token_srv = release_token.clone();
    let pause_token = Arc::new(AtomicBool::new(true));
    let pause_token_srv = pause_token.clone();
    let discover_started = Arc::new(tokio::sync::Notify::new());
    let release_discover = Arc::new(tokio::sync::Notify::new());
    let discover_started_srv = discover_started.clone();
    let release_discover_srv = release_discover.clone();
    let pause_discover = Arc::new(AtomicBool::new(false));
    let pause_discover_srv = pause_discover.clone();
    let fail_whoami = Arc::new(AtomicBool::new(false));
    let fail_whoami_srv = fail_whoami.clone();
    let pause_whoami = Arc::new(AtomicBool::new(false));
    let pause_whoami_srv = pause_whoami.clone();
    let whoami_started = Arc::new(tokio::sync::Notify::new());
    let whoami_started_srv = whoami_started.clone();
    let release_whoami = Arc::new(tokio::sync::Notify::new());
    let release_whoami_srv = release_whoami.clone();
    let token_seq = Arc::new(AtomicUsize::new(0));
    let token_seq_srv = token_seq.clone();
    let logout_bearers: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let logout_bearers_srv = logout_bearers.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let base_url = base_str.clone();
            let matrix_user = matrix_user.clone();
            let dev_slot = expected_device_srv.clone();
            let started = token_started_srv.clone();
            let release = release_token_srv.clone();
            let pause_tok = pause_token_srv.clone();
            let disc_started = discover_started_srv.clone();
            let disc_release = release_discover_srv.clone();
            let pause_disc = pause_discover_srv.clone();
            let fail_who = fail_whoami_srv.clone();
            let pause_who = pause_whoami_srv.clone();
            let who_started = whoami_started_srv.clone();
            let who_release = release_whoami_srv.clone();
            let tok_seq = token_seq_srv.clone();
            let revoked = logout_bearers_srv.clone();
            tokio::spawn(async move {
                let mut raw_bytes = Vec::new();
                let mut chunk = [0u8; 4096];
                let mut header_end = None;
                let mut content_len = 0usize;
                loop {
                    let n = socket.read(&mut chunk).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw_bytes.extend_from_slice(&chunk[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw_bytes.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        let end = pos + 4;
                        header_end = Some(end);
                        let hdr = String::from_utf8_lossy(&raw_bytes[..pos]);
                        for line in hdr.lines() {
                            if let Some((k, v)) = line.split_once(':')
                                && k.eq_ignore_ascii_case("content-length")
                            {
                                content_len = v.trim().parse().unwrap_or(0);
                            }
                        }
                    }
                    if let Some(end) = header_end
                        && raw_bytes.len() >= end + content_len
                    {
                        break;
                    }
                }
                let raw = String::from_utf8_lossy(&raw_bytes);
                let first = raw.lines().next().unwrap_or("");
                let mut parts = first.split_whitespace();
                let method = parts.next().unwrap_or("");
                let path = parts.next().unwrap_or("");
                let auth = raw
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("authorization")
                            .then(|| v.trim().to_string())
                    })
                    .unwrap_or_default();

                let (status, body) = if method == "GET"
                    && path == "/_matrix/client/v1/auth_metadata"
                {
                    if pause_disc.load(Ordering::SeqCst) {
                        disc_started.notify_waiters();
                        disc_release.notified().await;
                    }
                    (
                        200,
                        format!(
                            r#"{{"issuer":"{base_url}/","authorization_endpoint":"{base_url}/oauth2/auth","token_endpoint":"{base_url}/oauth2/token"}}"#
                        ),
                    )
                } else if method == "POST" && path == "/oauth2/token" {
                    let seq = tok_seq.fetch_add(1, Ordering::SeqCst) + 1;
                    if pause_tok.load(Ordering::SeqCst) {
                        started.notify_waiters();
                        release.notified().await;
                    }
                    (
                        200,
                        format!(
                            r#"{{"access_token":"late-login-at-{seq}","token_type":"Bearer","expires_in":600,"refresh_token":"late-login-rt-{seq}"}}"#
                        ),
                    )
                } else if method == "GET" && path == "/_matrix/client/v3/account/whoami" {
                    if pause_who.load(Ordering::SeqCst) {
                        who_started.notify_waiters();
                        who_release.notified().await;
                    }
                    if fail_who.load(Ordering::SeqCst) {
                        (500, r#"{"errcode":"M_UNKNOWN","error":"boom"}"#.to_string())
                    } else {
                        let dev = dev_slot.lock().unwrap().clone().unwrap_or_default();
                        (
                            200,
                            format!(r#"{{"user_id":"{matrix_user}","device_id":"{dev}"}}"#),
                        )
                    }
                } else if method == "POST" && path == "/_matrix/client/v3/logout" {
                    revoked.lock().unwrap().push(auth);
                    (200, "{}".to_string())
                } else {
                    (404, r#"{"errcode":"M_NOT_FOUND"}"#.to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let secure_store = Arc::new(InMemorySecureStore::default());
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            secure_store,
        )
        .unwrap(),
    );

    // 1. Stale callback state MUST NOT consume the active `pending_auth` flow.
    let req = engine.begin_login().await.unwrap();
    *expected_device.lock().unwrap() = Some(req.device_id.as_str().to_string());
    let mismatch = engine.complete_login("stale-code", "wrong-state").await;
    assert!(matches!(mismatch, Err(DomainError::Unauthenticated(_))));

    // 2. Concurrent `logout()` during in-flight `complete_login()` prevents commit AND revokes
    //    the discarded bearer on `POST /_matrix/client/v3/logout`.
    let eng_login = engine.clone();
    let state = req.state.clone();
    let login_task =
        tokio::spawn(async move { eng_login.complete_login("auth-code", &state).await });

    token_started.notified().await;
    engine.logout().await.unwrap();
    release_token.notify_waiters();

    let err = login_task.await.unwrap().unwrap_err();
    assert!(matches!(err, DomainError::Unauthenticated(_)));
    assert!(engine.restore_session().await.unwrap().is_none());
    assert!(
        logout_bearers
            .lock()
            .unwrap()
            .iter()
            .any(|b| b == "Bearer late-login-at-1"),
        "expected cancelled login bearer to be revoked via POST /_matrix/client/v3/logout"
    );

    // 3. `whoami` failure after code exchange MUST also revoke the newly issued Matrix grant.
    pause_token.store(false, Ordering::SeqCst);
    fail_whoami.store(true, Ordering::SeqCst);
    let req2 = engine.begin_login().await.unwrap();
    let err2 = engine.complete_login("auth-code-2", &req2.state).await;
    assert!(err2.is_err());
    assert!(engine.restore_session().await.unwrap().is_none());
    assert!(
        logout_bearers
            .lock()
            .unwrap()
            .iter()
            .any(|b| b == "Bearer late-login-at-2"),
        "expected whoami-failed login bearer to be revoked via POST /_matrix/client/v3/logout"
    );

    // 4. Stalled `begin_login()` discovery superseded by `logout()` MUST NOT publish `pending_auth`.
    pause_discover.store(true, Ordering::SeqCst);
    let eng_disc = engine.clone();
    let stalled_begin = tokio::spawn(async move { eng_disc.begin_login().await });
    discover_started.notified().await;
    engine.logout().await.unwrap();
    release_discover.notify_waiters();
    assert!(matches!(
        stalled_begin.await.unwrap(),
        Err(DomainError::Unauthenticated(_))
    ));

    // 5. Dropping `complete_login()` while `whoami` is pending MUST still revoke the exchanged bearer.
    pause_discover.store(false, Ordering::SeqCst);
    fail_whoami.store(false, Ordering::SeqCst);
    pause_whoami.store(true, Ordering::SeqCst);
    let req3 = engine.begin_login().await.unwrap();
    let eng_drop = engine.clone();
    let state3 = req3.state.clone();
    let drop_task =
        tokio::spawn(async move { eng_drop.complete_login("auth-code-3", &state3).await });
    whoami_started.notified().await;
    drop_task.abort();
    let _ = drop_task.await;
    release_whoami.notify_waiters();
    tokio::time::timeout(std::time::Duration::from_secs(2), async {
        loop {
            if logout_bearers
                .lock()
                .unwrap()
                .iter()
                .any(|b| b == "Bearer late-login-at-3")
            {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(10)).await;
        }
    })
    .await
    .expect(
        "expected dropped complete_login bearer to be revoked via POST /_matrix/client/v3/logout",
    );
}

#[tokio::test]
async fn shutdown_is_reversible_on_storage_failure_and_terminal_shutdown_fences_late_login() {
    use std::sync::atomic::AtomicU8;

    struct FlakyStore {
        inner: InMemorySecureStore,
        fail_mode: AtomicU8, // 0 = ok, 1 = fail rotated writes
    }

    impl SecureStore for FlakyStore {
        fn get(&self, key: &str) -> DomainResult<Option<String>> {
            self.inner.get(key)
        }
        fn set(&self, key: &str, value: &str) -> DomainResult<()> {
            if self.fail_mode.load(Ordering::SeqCst) == 1 && value.contains("shut-rotated-at") {
                return Err(DomainError::Storage("keychain locked".into()));
            }
            self.inner.set(key, value)
        }
        fn delete(&self, key: &str) -> DomainResult<()> {
            self.inner.delete(key)
        }
    }

    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let actor = ActorId(Uuid::new_v4());
    let matrix_user = codec.format_user(actor);
    let room_id = RoomId(Uuid::new_v4());
    let confirmed_event = codec.format_event(MessageId(Uuid::now_v7()));

    let pause_discover = Arc::new(AtomicBool::new(false));
    let pause_discover_srv = pause_discover.clone();
    let discover_started = Arc::new(tokio::sync::Notify::new());
    let discover_started_srv = discover_started.clone();
    let release_discover = Arc::new(tokio::sync::Notify::new());
    let release_discover_srv = release_discover.clone();

    let pause_token = Arc::new(AtomicBool::new(false));
    let pause_token_srv = pause_token.clone();
    let token_started = Arc::new(tokio::sync::Notify::new());
    let token_started_srv = token_started.clone();
    let release_token = Arc::new(tokio::sync::Notify::new());
    let release_token_srv = release_token.clone();

    let send_count = Arc::new(AtomicUsize::new(0));
    let send_count_srv = send_count.clone();
    let logout_bearers: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let logout_bearers_srv = logout_bearers.clone();
    let token_seq = Arc::new(AtomicUsize::new(0));
    let token_seq_srv = token_seq.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let base_url = base_str.clone();
            let confirmed_event = confirmed_event.clone();
            let pause_disc = pause_discover_srv.clone();
            let disc_started = discover_started_srv.clone();
            let disc_release = release_discover_srv.clone();
            let pause_tok = pause_token_srv.clone();
            let tok_started = token_started_srv.clone();
            let tok_release = release_token_srv.clone();
            let sends = send_count_srv.clone();
            let logouts = logout_bearers_srv.clone();
            let seq = token_seq_srv.clone();
            tokio::spawn(async move {
                let mut raw_bytes = Vec::new();
                let mut chunk = [0u8; 4096];
                let mut header_end = None;
                let mut content_len = 0usize;
                loop {
                    let n = socket.read(&mut chunk).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw_bytes.extend_from_slice(&chunk[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw_bytes.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        let end = pos + 4;
                        header_end = Some(end);
                        let hdr = String::from_utf8_lossy(&raw_bytes[..pos]);
                        for line in hdr.lines() {
                            if let Some((k, v)) = line.split_once(':')
                                && k.eq_ignore_ascii_case("content-length")
                            {
                                content_len = v.trim().parse().unwrap_or(0);
                            }
                        }
                    }
                    if let Some(end) = header_end
                        && raw_bytes.len() >= end + content_len
                    {
                        break;
                    }
                }
                let raw = String::from_utf8_lossy(&raw_bytes);
                let first = raw.lines().next().unwrap_or("");
                let mut parts = first.split_whitespace();
                let method = parts.next().unwrap_or("");
                let path = parts.next().unwrap_or("");
                let auth = raw
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("authorization")
                            .then(|| v.trim().to_string())
                    })
                    .unwrap_or_default();

                let (status, body) = if method == "GET"
                    && path == "/_matrix/client/v1/auth_metadata"
                {
                    if pause_disc.load(Ordering::SeqCst) {
                        disc_started.notify_waiters();
                        disc_release.notified().await;
                    }
                    (
                        200,
                        format!(
                            r#"{{"issuer":"{base_url}/","authorization_endpoint":"{base_url}/oauth2/auth","token_endpoint":"{base_url}/oauth2/token"}}"#
                        ),
                    )
                } else if method == "POST" && path == "/oauth2/token" {
                    let n = seq.fetch_add(1, Ordering::SeqCst) + 1;
                    if pause_tok.load(Ordering::SeqCst) {
                        tok_started.notify_waiters();
                        tok_release.notified().await;
                    }
                    let (at, rt) = if n == 1 {
                        ("shut-rotated-at", "shut-rotated-rt")
                    } else {
                        ("late-post-shutdown-at", "late-post-shutdown-rt")
                    };
                    (
                        200,
                        format!(
                            r#"{{"access_token":"{at}","token_type":"Bearer","expires_in":600,"refresh_token":"{rt}"}}"#
                        ),
                    )
                } else if method == "PUT" && path.contains("/send/m.room.message/") {
                    sends.fetch_add(1, Ordering::SeqCst);
                    (200, format!(r#"{{"event_id":"{confirmed_event}"}}"#))
                } else if method == "POST" && path == "/_matrix/client/v3/logout" {
                    logouts.lock().unwrap().push(auth);
                    (200, "{}".to_string())
                } else {
                    (404, "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let secure_store = Arc::new(FlakyStore {
        inner: InMemorySecureStore::default(),
        fail_mode: AtomicU8::new(0),
    });
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            secure_store.clone(),
        )
        .unwrap(),
    );

    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: matrix_user,
            device_id: DeviceId("dev-shut".into()),
            access_token: "expired-at".into(),
            refresh_token: Some("initial-rt".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();

    // 1. Trigger a dirty rotation whose final persistence fails, then attempt `shutdown()`.
    secure_store.fail_mode.store(1, Ordering::SeqCst);
    assert!(matches!(
        engine.force_refresh().await,
        Err(DomainError::Storage(_))
    ));
    let shut_err = engine.shutdown().await.unwrap_err();
    assert!(matches!(shut_err, DomainError::Storage(_)));

    // 2. Because `shutdown()` failed cleanly before closing, the engine and outbox worker MUST
    //    still be fully alive! Once storage recovers, sending a message via outbox succeeds.
    secure_store.fail_mode.store(0, Ordering::SeqCst);
    engine
        .enqueue_text_message(
            room_id,
            MessageBody {
                plain: "still alive after cancelled quit".into(),
                html: None,
                mentions: Mentions::default(),
            },
            None,
            None,
        )
        .await
        .unwrap();
    tokio::time::timeout(std::time::Duration::from_secs(2), async {
        loop {
            if send_count.load(Ordering::SeqCst) >= 1 {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(10)).await;
        }
    })
    .await
    .expect("outbox worker must remain alive after failed shutdown()");

    // 3. `begin_login()` immediately invalidates a prior `pending_auth` while discovery is in flight.
    let req_old = engine.begin_login().await.unwrap();
    pause_discover.store(true, Ordering::SeqCst);
    let eng_b = engine.clone();
    let new_begin = tokio::spawn(async move { eng_b.begin_login().await });
    discover_started.notified().await;
    assert!(matches!(
        engine.complete_login("stale-code", &req_old.state).await,
        Err(DomainError::Unauthenticated(_))
    ));
    release_discover.notify_waiters();
    pause_discover.store(false, Ordering::SeqCst);
    let req_active = new_begin.await.unwrap().unwrap();

    // 4. Start `complete_login()` paused during token exchange:
    //    4a. `shutdown_with_timeout(Some(80ms))` MUST time out cleanly with `Unavailable` while
    //        leaving the engine alive (so macOS can show Retry / Cancel / Quit Anyway).
    //    4b. Graceful `shutdown()` MUST wait until `complete_login()` receives the newly activated
    //        bearer AND finishes `POST /_matrix/client/v3/logout` BEFORE returning `Ok(())` (so
    //        AppKit exiting immediately after `shutdown()` returns can NEVER orphan a live device!).
    pause_token.store(true, Ordering::SeqCst);
    let eng_late = engine.clone();
    let state_active = req_active.state.clone();
    let late_login = tokio::spawn(async move {
        eng_late
            .complete_login("code-after-shut", &state_active)
            .await
    });
    token_started.notified().await;

    let timeout_err = engine
        .shutdown_with_timeout(Some(std::time::Duration::from_millis(80)))
        .await
        .unwrap_err();
    assert!(matches!(timeout_err, DomainError::Unavailable(_)));

    let eng_shut = engine.clone();
    let mut shut_task = tokio::spawn(async move { eng_shut.shutdown().await });
    // `shutdown()` must stay pending while `complete_login()` is still awaiting `exchange_code`.
    assert!(
        tokio::time::timeout(std::time::Duration::from_millis(60), &mut shut_task)
            .await
            .is_err(),
        "graceful shutdown returned BEFORE in-flight complete_login exchange & revocation finished"
    );

    release_token.notify_waiters();
    shut_task.await.unwrap().unwrap();
    // IMMEDIATELY upon `shutdown()` returning `Ok(())` (before awaiting `late_login` or sleeping),
    // the newly activated Matrix bearer MUST ALREADY have been revoked on `/v3/logout`!
    assert!(
        logout_bearers
            .lock()
            .unwrap()
            .iter()
            .any(|b| b == "Bearer late-post-shutdown-at"),
        "graceful shutdown returned before late login bearer was revoked on POST /_matrix/client/v3/logout"
    );

    let late_err = late_login.await.unwrap().unwrap_err();
    assert!(
        matches!(late_err, DomainError::Unavailable(_)),
        "expected Unavailable for post-shutdown complete_login, got {late_err:?}"
    );
    assert!(matches!(
        engine.begin_login().await,
        Err(DomainError::Unavailable(_))
    ));
    assert!(matches!(
        engine.restore_session().await,
        Err(DomainError::Unavailable(_))
    ));
    assert!(matches!(
        engine.start_sync().await,
        Err(DomainError::Unavailable(_))
    ));

    // 5. `force_shutdown()` ("Quit Anyway") MUST return immediately even when an OAuth login
    //    exchange is permanently stalled!
    let tmp2 = tempfile::tempdir().unwrap();
    let engine2 = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp2.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let req_stall = engine2.begin_login().await.unwrap();
    let eng2_login = engine2.clone();
    let state_stall = req_stall.state.clone();
    let _stalled_login = tokio::spawn(async move {
        eng2_login
            .complete_login("stalled-code", &state_stall)
            .await
    });
    token_started.notified().await;
    tokio::time::timeout(
        std::time::Duration::from_millis(500),
        engine2.force_shutdown(),
    )
    .await
    .expect("force_shutdown must return immediately even when OAuth exchange is stalled");
    assert!(matches!(
        engine2.begin_login().await,
        Err(DomainError::Unavailable(_))
    ));
}

#[tokio::test]
async fn shutdown_retries_failed_login_revocation_surfaces_lost_exchange_bounds_workers_and_fences_activation()
 {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let actor = ActorId(Uuid::new_v4());
    let matrix_user = codec.format_user(actor);

    let fail_logout = Arc::new(AtomicBool::new(true));
    let fail_logout_srv = fail_logout.clone();
    let drop_token_conn = Arc::new(AtomicBool::new(false));
    let drop_token_conn_srv = drop_token_conn.clone();
    let pause_token = Arc::new(AtomicBool::new(false));
    let pause_token_srv = pause_token.clone();
    let token_started = Arc::new(tokio::sync::Notify::new());
    let token_started_srv = token_started.clone();
    let release_token = Arc::new(tokio::sync::Notify::new());
    let release_token_srv = release_token.clone();
    let sync_started = Arc::new(tokio::sync::Notify::new());
    let sync_started_srv = sync_started.clone();
    let revoked_ok: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let revoked_ok_srv = revoked_ok.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let base_url = base_str.clone();
            let fail_lo = fail_logout_srv.clone();
            let drop_tok = drop_token_conn_srv.clone();
            let pause_tok = pause_token_srv.clone();
            let tok_started = token_started_srv.clone();
            let tok_release = release_token_srv.clone();
            let s_started = sync_started_srv.clone();
            let rev_ok = revoked_ok_srv.clone();
            tokio::spawn(async move {
                let mut raw_bytes = Vec::new();
                let mut chunk = [0u8; 4096];
                let mut header_end = None;
                let mut content_len = 0usize;
                loop {
                    let n = socket.read(&mut chunk).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw_bytes.extend_from_slice(&chunk[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw_bytes.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        let end = pos + 4;
                        header_end = Some(end);
                        let hdr = String::from_utf8_lossy(&raw_bytes[..pos]);
                        for line in hdr.lines() {
                            if let Some((k, v)) = line.split_once(':')
                                && k.eq_ignore_ascii_case("content-length")
                            {
                                content_len = v.trim().parse().unwrap_or(0);
                            }
                        }
                    }
                    if let Some(end) = header_end
                        && raw_bytes.len() >= end + content_len
                    {
                        break;
                    }
                }
                let raw = String::from_utf8_lossy(&raw_bytes);
                let first = raw.lines().next().unwrap_or("");
                let mut parts = first.split_whitespace();
                let method = parts.next().unwrap_or("");
                let path = parts.next().unwrap_or("");
                let auth = raw
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("authorization")
                            .then(|| v.trim().to_string())
                    })
                    .unwrap_or_default();

                let (status, body) = if method == "GET"
                    && path == "/_matrix/client/v1/auth_metadata"
                {
                    (
                        200,
                        format!(
                            r#"{{"issuer":"{base_url}/","authorization_endpoint":"{base_url}/oauth2/auth","token_endpoint":"{base_url}/oauth2/token"}}"#
                        ),
                    )
                } else if method == "POST" && path == "/oauth2/token" {
                    if pause_tok.load(Ordering::SeqCst) {
                        tok_started.notify_waiters();
                        tok_release.notified().await;
                    }
                    if drop_tok.load(Ordering::SeqCst) {
                        drop(socket);
                        return;
                    }
                    (
                        200,
                        r#"{"access_token":"retry-revoke-at","token_type":"Bearer","expires_in":600,"refresh_token":"retry-revoke-rt"}"#.to_string(),
                    )
                } else if method == "POST" && path == "/_matrix/client/v3/logout" {
                    if fail_lo.load(Ordering::SeqCst) {
                        (503, r#"{"errcode":"M_UNKNOWN","error":"temp"}"#.to_string())
                    } else {
                        rev_ok.lock().unwrap().push(auth);
                        (200, "{}".to_string())
                    }
                } else if method == "GET" && path == "/_matrix/client/versions" {
                    (
                        200,
                        r#"{"versions":["v1.11"],"unstable_features":{"org.matrix.simplified_msc3575":true}}"#.to_string(),
                    )
                } else if path.contains("/org.matrix.simplified_msc3575/sync") {
                    s_started.notify_waiters();
                    // Stall sync response indefinitely to prove shutdown_with_timeout bounds worker teardown!
                    std::future::pending::<()>().await;
                    unreachable!()
                } else {
                    (404, "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    // 1. Aborted login whose `/v3/logout` returns 503 MUST fail graceful `shutdown()` and retry
    //    cleanly once the server recovers!
    let tmp1 = tempfile::tempdir().unwrap();
    let engine1 = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp1.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let req1 = engine1.begin_login().await.unwrap();
    pause_token.store(true, Ordering::SeqCst);
    let e1_login = engine1.clone();
    let st1 = req1.state.clone();
    let login1 = tokio::spawn(async move { e1_login.complete_login("c1", &st1).await });
    token_started.notified().await;

    let e1_shut = engine1.clone();
    let shut1 = tokio::spawn(async move { e1_shut.shutdown().await });
    tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    release_token.notify_waiters();

    assert!(matches!(
        shut1.await.unwrap(),
        Err(DomainError::Unavailable(_))
    ));
    let _ = login1.await;
    assert!(revoked_ok.lock().unwrap().is_empty());

    // Server recovers -> retry `shutdown()` revokes `retry-revoke-at` and succeeds!
    fail_logout.store(false, Ordering::SeqCst);
    engine1.shutdown().await.unwrap();
    assert!(
        revoked_ok
            .lock()
            .unwrap()
            .iter()
            .any(|b| b == "Bearer retry-revoke-at")
    );

    // 2. Lost `exchange_code` response (dropped socket) MUST surface an error on graceful `shutdown()`.
    let tmp2 = tempfile::tempdir().unwrap();
    let engine2 = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp2.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    pause_token.store(false, Ordering::SeqCst);
    drop_token_conn.store(true, Ordering::SeqCst);
    let req2 = engine2.begin_login().await.unwrap();
    assert!(engine2.complete_login("c2", &req2.state).await.is_err());
    assert!(matches!(
        engine2.shutdown().await,
        Err(DomainError::Network(_))
    ));
    // Warning is STICKY: Retry MUST NOT silently acknowledge an unconfirmed activation!
    assert!(matches!(
        engine2.shutdown().await,
        Err(DomainError::Network(_))
    ));
    // Only explicit `force_shutdown()` ("Quit Anyway") acknowledges the risk and closes.
    engine2.force_shutdown().await;

    // 3. Hung sync worker MUST NOT exceed `shutdown_with_timeout()` deadline!
    let tmp3 = tempfile::tempdir().unwrap();
    let engine3 = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp3.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    engine3
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: matrix_user.clone(),
            device_id: DeviceId("dev-sync-bound".into()),
            access_token: "at-sync".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    engine3.start_sync().await.unwrap();
    sync_started.notified().await;
    tokio::time::timeout(
        std::time::Duration::from_millis(600),
        engine3.shutdown_with_timeout(Some(std::time::Duration::from_millis(120))),
    )
    .await
    .expect("shutdown_with_timeout must bound worker teardown too")
    .unwrap();

    // 4. `force_shutdown()` racing `activate_session_locked` while blocked on `.outbox-media.lock`
    //    MUST NOT allow activation to publish `runtime` or start the outbox worker after teardown!
    let tmp4 = tempfile::tempdir().unwrap();
    let acct_dir = alkemio_core::account_storage_dir(
        tmp4.path(),
        &base,
        &base.join("/graphql").unwrap(),
        "alkem.io",
        actor,
    );
    let ext_store = alkemio_store::LocalStore::open(&acct_dir, 1024 * 1024).unwrap();
    let held_lock = ext_store.lock_outbox_media().unwrap();

    let engine4 = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp4.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let e4_act = engine4.clone();
    let sess4 = AuthSession {
        homeserver_url: base.clone(),
        graphql_url: base.join("/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: actor,
        matrix_user_id: matrix_user,
        device_id: DeviceId("dev-race".into()),
        access_token: "at-race".into(),
        refresh_token: None,
        expires_at_unix_secs: None,
    };
    let act_task = tokio::spawn(async move { e4_act.login_with_session(sess4).await });
    // Wait until activation has committed credentials into `SecureStore` and parked on `lock_outbox_media()`.
    tokio::time::sleep(std::time::Duration::from_millis(40)).await;

    tokio::time::timeout(
        std::time::Duration::from_millis(300),
        engine4.force_shutdown(),
    )
    .await
    .expect("force_shutdown must not block on activation waiting on outbox media lock");

    drop(held_lock);
    let act_res = act_task.await.unwrap();
    assert!(
        matches!(act_res, Err(DomainError::Unavailable(_))),
        "expected late activation after force_shutdown to fail Unavailable, got {act_res:?}"
    );
    assert!(matches!(
        engine4.cached_conversations(&ChatFilter::All, false),
        Err(DomainError::Unauthenticated(_))
    ));
}

#[tokio::test]
async fn shutdown_cancel_preserves_revocations_401_refreshes_grant_and_force_shutdown_skips_wedged_keychain_commit()
 {
    use std::sync::mpsc;

    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let actor = ActorId(Uuid::new_v4());
    let matrix_user = codec.format_user(actor);
    let device_slot: Arc<Mutex<Option<String>>> = Arc::new(Mutex::new(None));
    let device_slot_srv = device_slot.clone();

    let logout_mode = Arc::new(std::sync::atomic::AtomicU8::new(0));
    // 0 = 503, 1 = stall until release, 2 = 401 on initial bearer + 200 on refreshed bearer
    let logout_mode_srv = logout_mode.clone();
    let logout_stalled = Arc::new(tokio::sync::Notify::new());
    let logout_stalled_srv = logout_stalled.clone();
    let logout_release = Arc::new(tokio::sync::Notify::new());
    let logout_release_srv = logout_release.clone();
    let token_pause = Arc::new(AtomicBool::new(false));
    let token_pause_srv = token_pause.clone();
    let token_started = Arc::new(tokio::sync::Notify::new());
    let token_started_srv = token_started.clone();
    let token_release = Arc::new(tokio::sync::Notify::new());
    let token_release_srv = token_release.clone();
    let revoked_bearers: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let revoked_bearers_srv = revoked_bearers.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let base_url = base_str.clone();
            let user = matrix_user.clone();
            let dev_slot = device_slot_srv.clone();
            let lo_mode = logout_mode_srv.clone();
            let lo_stalled = logout_stalled_srv.clone();
            let lo_release = logout_release_srv.clone();
            let tok_pause = token_pause_srv.clone();
            let tok_started = token_started_srv.clone();
            let tok_release = token_release_srv.clone();
            let revoked = revoked_bearers_srv.clone();
            tokio::spawn(async move {
                let mut raw_bytes = Vec::new();
                let mut chunk = [0u8; 4096];
                let mut header_end = None;
                let mut content_len = 0usize;
                loop {
                    let n = socket.read(&mut chunk).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw_bytes.extend_from_slice(&chunk[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw_bytes.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        let end = pos + 4;
                        header_end = Some(end);
                        let hdr = String::from_utf8_lossy(&raw_bytes[..pos]);
                        for line in hdr.lines() {
                            if let Some((k, v)) = line.split_once(':')
                                && k.eq_ignore_ascii_case("content-length")
                            {
                                content_len = v.trim().parse().unwrap_or(0);
                            }
                        }
                    }
                    if let Some(end) = header_end
                        && raw_bytes.len() >= end + content_len
                    {
                        break;
                    }
                }
                let raw = String::from_utf8_lossy(&raw_bytes);
                let first = raw.lines().next().unwrap_or("");
                let mut parts = first.split_whitespace();
                let method = parts.next().unwrap_or("");
                let path = parts.next().unwrap_or("");
                let auth = raw
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("authorization")
                            .then(|| v.trim().to_string())
                    })
                    .unwrap_or_default();

                let (status, body) = if method == "GET"
                    && path == "/_matrix/client/v1/auth_metadata"
                {
                    (
                        200,
                        format!(
                            r#"{{"issuer":"{base_url}/","authorization_endpoint":"{base_url}/oauth2/auth","token_endpoint":"{base_url}/oauth2/token"}}"#
                        ),
                    )
                } else if method == "POST" && path == "/oauth2/token" {
                    if tok_pause.load(Ordering::SeqCst) {
                        tok_started.notify_one();
                        tok_release.notified().await;
                    }
                    if raw.contains("grant_type=refresh_token") {
                        (
                            200,
                            r#"{"access_token":"refreshed-logout-at","token_type":"Bearer","expires_in":600,"refresh_token":"refreshed-logout-rt"}"#.to_string(),
                        )
                    } else {
                        (
                            200,
                            r#"{"access_token":"expired-initial-at","token_type":"Bearer","expires_in":600,"refresh_token":"live-14day-rt"}"#.to_string(),
                        )
                    }
                } else if method == "GET" && path == "/_matrix/client/v3/account/whoami" {
                    let dev = dev_slot.lock().unwrap().clone().unwrap_or_default();
                    (
                        200,
                        format!(r#"{{"user_id":"{user}","device_id":"{dev}"}}"#),
                    )
                } else if method == "POST" && path == "/_matrix/client/v3/logout" {
                    match lo_mode.load(Ordering::SeqCst) {
                        0 => (503, r#"{"errcode":"M_UNKNOWN"}"#.to_string()),
                        1 => {
                            lo_stalled.notify_one();
                            lo_release.notified().await;
                            (503, r#"{"errcode":"M_UNKNOWN"}"#.to_string())
                        }
                        _ => {
                            if auth == "Bearer expired-initial-at" {
                                (401, r#"{"errcode":"M_UNKNOWN_TOKEN"}"#.to_string())
                            } else {
                                revoked.lock().unwrap().push(auth);
                                (200, "{}".to_string())
                            }
                        }
                    }
                } else {
                    (404, "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    // 1. Aborted login fails `/v3/logout` with 503 -> queued for shutdown retry.
    //    Timeout during `shutdown_with_timeout()` MUST NOT erase the pending entry!
    //    Then on Retry, server returns 401 for the expired initial bearer -> client MUST refresh
    //    via `live-14day-rt` and revoke `Bearer refreshed-logout-at` on `/v3/logout`!
    let tmp1 = tempfile::tempdir().unwrap();
    let engine1 = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp1.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let req1 = engine1.begin_login().await.unwrap();
    token_pause.store(true, Ordering::SeqCst);
    let e1_login = engine1.clone();
    let st1 = req1.state.clone();
    let login1 = tokio::spawn(async move { e1_login.complete_login("c1", &st1).await });
    token_started.notified().await;
    let e1_shut = engine1.clone();
    let shut_first = tokio::spawn(async move { e1_shut.shutdown().await });
    tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    token_release.notify_one();
    assert!(matches!(
        shut_first.await.unwrap(),
        Err(DomainError::Unavailable(_))
    ));
    let _ = login1.await;

    // Now stall `/v3/logout` and time out `shutdown_with_timeout()` -> detached revocation task
    // stays in flight and the entry MUST stay queued! Releasing it settles its 503 (coalesced
    // if a retry arrives before it finishes); then with mode=2 the next retry gets 401 for
    // `expired-initial-at`, refreshes via `live-14day-rt`, and revokes `Bearer refreshed-logout-at`!
    logout_mode.store(1, Ordering::SeqCst);
    assert!(matches!(
        engine1
            .shutdown_with_timeout(Some(std::time::Duration::from_millis(80)))
            .await,
        Err(DomainError::Unavailable(_))
    ));
    // Re-attach to the stalled detached revocation before releasing so we deterministically
    // observe its 503 settle without spawning a duplicate HTTP call.
    let e1_coalesced = engine1.clone();
    let coalesced = tokio::spawn(async move { e1_coalesced.shutdown().await });
    tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    logout_release.notify_one();
    assert!(matches!(
        coalesced.await.unwrap(),
        Err(DomainError::Unavailable(_))
    ));

    // Now server returns 401 for `expired-initial-at` -> shutdown MUST refresh via `live-14day-rt`
    // and call `/v3/logout` with `Bearer refreshed-logout-at`!
    token_pause.store(false, Ordering::SeqCst);
    logout_mode.store(2, Ordering::SeqCst);
    engine1.shutdown().await.unwrap();
    assert!(
        revoked_bearers
            .lock()
            .unwrap()
            .iter()
            .any(|b| b == "Bearer refreshed-logout-at"),
        "401 on expired login bearer must refresh and revoke the live refresh grant"
    );

    // 2. Cancelling `complete_login()` mid-`exchange_code` MUST record `ambiguous_login_activation`
    //    BEFORE decrementing `active_login_exchanges`, so graceful `shutdown()` surfaces `Network`.
    let tmp2 = tempfile::tempdir().unwrap();
    let engine2 = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp2.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let req2 = engine2.begin_login().await.unwrap();
    token_pause.store(true, Ordering::SeqCst);
    let e2_login = engine2.clone();
    let st2 = req2.state.clone();
    let cancel_login = tokio::spawn(async move { e2_login.complete_login("c2", &st2).await });
    token_started.notified().await;
    cancel_login.abort();
    let _ = cancel_login.await;
    token_release.notify_one();
    assert!(matches!(
        engine2.shutdown().await,
        Err(DomainError::Network(_))
    ));

    // 3. `force_shutdown()` ("Quit Anyway") MUST return immediately even when `complete_login()`'s
    //    `commit_task` is holding `pending_auth.write()` across a wedged Keychain write!
    struct WedgedStore {
        inner: InMemorySecureStore,
        blocked_tx: Mutex<Option<mpsc::Sender<()>>>,
        release_rx: Mutex<Option<mpsc::Receiver<()>>>,
    }
    impl SecureStore for WedgedStore {
        fn get(&self, key: &str) -> DomainResult<Option<String>> {
            self.inner.get(key)
        }
        fn set(&self, key: &str, value: &str) -> DomainResult<()> {
            if let Some(tx) = self.blocked_tx.lock().unwrap().take() {
                let _ = tx.send(());
            }
            if let Some(rx) = self.release_rx.lock().unwrap().take() {
                let _ = rx.recv();
            }
            self.inner.set(key, value)
        }
        fn delete(&self, key: &str) -> DomainResult<()> {
            self.inner.delete(key)
        }
    }

    let (b_tx, b_rx) = mpsc::channel();
    let (r_tx, r_rx) = mpsc::channel();
    let tmp3 = tempfile::tempdir().unwrap();
    let wedged_store = Arc::new(WedgedStore {
        inner: InMemorySecureStore::default(),
        blocked_tx: Mutex::new(Some(b_tx)),
        release_rx: Mutex::new(Some(r_rx)),
    });
    let engine3 = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp3.path().to_path_buf(),
                OidcConfig::default(),
            ),
            wedged_store.clone(),
        )
        .unwrap(),
    );
    token_pause.store(false, Ordering::SeqCst);
    let req3 = engine3.begin_login().await.unwrap();
    *device_slot.lock().unwrap() = Some(req3.device_id.as_str().to_string());
    let e3_login = engine3.clone();
    let st3 = req3.state.clone();
    let wedged_login = tokio::spawn(async move { e3_login.complete_login("c3", &st3).await });
    tokio::task::spawn_blocking(move || b_rx.recv().unwrap())
        .await
        .unwrap();

    // `commit_task` is now blocked inside wedged `Keychain::set` on the INACTIVE slot!
    // Crash snapshot BEFORE `force_shutdown()` or releasing `r_tx` MUST see NO restorable session!
    assert!(
        alkemio_auth::read_stored_session_record(&*wedged_store)
            .unwrap()
            .is_none(),
        "staged inactive-slot write must be invisible to fresh restore before publication"
    );
    tokio::time::timeout(
        std::time::Duration::from_millis(250),
        engine3.force_shutdown(),
    )
    .await
    .expect("force_shutdown must not hang on pending_auth.write() held across wedged Keychain");
    // Even AFTER `r_tx` releases the blocked slot write, `PublishGate` CAS fails before writing
    // `head`, so fresh restore STILL sees `None` (no reliance on post-write rollback)!
    let _ = r_tx.send(());
    let wedged_res = wedged_login.await.unwrap();
    assert!(
        matches!(wedged_res, Err(DomainError::Unavailable(_))),
        "wedged login unblocking after force_shutdown must fail Unavailable, got {wedged_res:?}"
    );
    assert!(
        alkemio_auth::read_stored_session_record(&*wedged_store)
            .unwrap()
            .is_none(),
        "aborted post-force_shutdown login must never be restorable"
    );

    // 4. Ambiguous 503 during refresh inside `revoke_matrix_grant()` on 401 MUST NEVER be
    //    mistaken for confirmed revocation (must return Err to quit prompt, and never replay rt)!
    let refresh_hits = Arc::new(AtomicUsize::new(0));
    let refresh_hits_srv = refresh_hits.clone();
    let amb_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let amb_addr = amb_listener.local_addr().unwrap();
    let amb_base = Url::parse(&format!("http://{amb_addr}")).unwrap();
    let amb_base_str = format!("http://{amb_addr}");
    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = amb_listener.accept().await else {
                break;
            };
            let b = amb_base_str.clone();
            let rh = refresh_hits_srv.clone();
            tokio::spawn(async move {
                let mut raw_bytes = Vec::new();
                let mut chunk = [0u8; 4096];
                let mut header_end = None;
                let mut content_len = 0usize;
                loop {
                    let n = socket.read(&mut chunk).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw_bytes.extend_from_slice(&chunk[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw_bytes.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        let end = pos + 4;
                        header_end = Some(end);
                        let hdr = String::from_utf8_lossy(&raw_bytes[..pos]);
                        for line in hdr.lines() {
                            if let Some((k, v)) = line.split_once(':')
                                && k.eq_ignore_ascii_case("content-length")
                            {
                                content_len = v.trim().parse().unwrap_or(0);
                            }
                        }
                    }
                    if let Some(end) = header_end
                        && raw_bytes.len() >= end + content_len
                    {
                        break;
                    }
                }
                let raw = String::from_utf8_lossy(&raw_bytes);
                let first = raw.lines().next().unwrap_or("");
                let mut parts = first.split_whitespace();
                let method = parts.next().unwrap_or("");
                let path = parts.next().unwrap_or("");
                let (status, body) = if method == "GET"
                    && path == "/_matrix/client/v1/auth_metadata"
                {
                    (
                        200,
                        format!(
                            r#"{{"issuer":"{b}/","authorization_endpoint":"{b}/oauth2/auth","token_endpoint":"{b}/oauth2/token"}}"#
                        ),
                    )
                } else if method == "POST" && path == "/oauth2/token" {
                    if raw.contains("grant_type=refresh_token") {
                        rh.fetch_add(1, Ordering::SeqCst);
                        (503, r#"{"error":"server_error"}"#.to_string())
                    } else {
                        (
                            200,
                            r#"{"access_token":"amb-at","token_type":"Bearer","expires_in":600,"refresh_token":"amb-single-use-rt"}"#.to_string(),
                        )
                    }
                } else if method == "GET" && path == "/_matrix/client/v3/account/whoami" {
                    // Fail whoami so `RevokeTokenGuard` runs immediately!
                    (500, r#"{"errcode":"M_UNKNOWN"}"#.to_string())
                } else if method == "POST" && path == "/_matrix/client/v3/logout" {
                    // Expired access token -> forces refresh attempt, which returns 503!
                    (401, r#"{"errcode":"M_UNKNOWN_TOKEN"}"#.to_string())
                } else {
                    (404, "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });
    let tmp4 = tempfile::tempdir().unwrap();
    let engine4 = MessengerEngine::new(
        EngineConfig::new(
            amb_base.clone(),
            amb_base.join("/graphql").unwrap(),
            "alkem.io",
            tmp4.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    let req4 = engine4.begin_login().await.unwrap();
    assert!(engine4.complete_login("c4", &req4.state).await.is_err());
    // Because refresh failed ambiguously with 503 after spending `amb-single-use-rt`,
    // `shutdown()` MUST surface an error (NOT silently succeed as confirmed revoked!) and
    // MUST NOT replay `amb-single-use-rt`!
    assert!(engine4.shutdown().await.is_err());
    assert_eq!(refresh_hits.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn detached_login_revocation_survives_shutdown_timeout_coalesces_overlaps_and_keeps_sticky_warnings()
 {
    let refresh_hits = Arc::new(AtomicUsize::new(0));
    let refresh_hits_srv = refresh_hits.clone();
    let refresh_started = Arc::new(tokio::sync::Notify::new());
    let refresh_started_srv = refresh_started.clone();
    let refresh_release = Arc::new(tokio::sync::Notify::new());
    let refresh_release_srv = refresh_release.clone();
    let pause_refresh = Arc::new(AtomicBool::new(false));
    let pause_refresh_srv = pause_refresh.clone();
    let refresh_invalid_client = Arc::new(AtomicBool::new(false));
    let refresh_invalid_client_srv = refresh_invalid_client.clone();
    let fail_first_logout = Arc::new(AtomicBool::new(true));
    let fail_first_logout_srv = fail_first_logout.clone();
    let stall_logout_b = Arc::new(AtomicBool::new(false));
    let stall_logout_b_srv = stall_logout_b.clone();
    let logout_b_release = Arc::new(tokio::sync::Notify::new());
    let logout_b_release_srv = logout_b_release.clone();
    let token_seq = Arc::new(AtomicUsize::new(0));
    let token_seq_srv = token_seq.clone();
    let revoked_ok: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let revoked_ok_srv = revoked_ok.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");

    tokio::spawn(async move {
        loop {
            let Ok((mut sock, _)) = listener.accept().await else {
                break;
            };
            let b = base_str.clone();
            let rh = refresh_hits_srv.clone();
            let rs = refresh_started_srv.clone();
            let rr = refresh_release_srv.clone();
            let pr = pause_refresh_srv.clone();
            let ric = refresh_invalid_client_srv.clone();
            let ffl = fail_first_logout_srv.clone();
            let slb = stall_logout_b_srv.clone();
            let lbr = logout_b_release_srv.clone();
            let tseq = token_seq_srv.clone();
            let rok = revoked_ok_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let n = sock.read(&mut buf).await.unwrap_or(0);
                let raw = String::from_utf8_lossy(&buf[..n]);
                let first = raw.lines().next().unwrap_or("");
                let mut parts = first.split_whitespace();
                let method = parts.next().unwrap_or("");
                let path = parts.next().unwrap_or("");
                let auth = raw
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("authorization")
                            .then(|| v.trim().to_string())
                    })
                    .unwrap_or_default();

                let (status, body) = if method == "GET"
                    && path == "/_matrix/client/v1/auth_metadata"
                {
                    (
                        200,
                        format!(
                            r#"{{"issuer":"{b}/","authorization_endpoint":"{b}/oauth2/auth","token_endpoint":"{b}/oauth2/token"}}"#
                        ),
                    )
                } else if method == "POST" && path == "/oauth2/token" {
                    if raw.contains("grant_type=refresh_token") {
                        rh.fetch_add(1, Ordering::SeqCst);
                        if pr.load(Ordering::SeqCst) {
                            rs.notify_waiters();
                            rr.notified().await;
                        }
                        if ric.load(Ordering::SeqCst) {
                            (400, r#"{"error":"invalid_client"}"#.to_string())
                        } else {
                            (
                                200,
                                r#"{"access_token":"detached-rot-at","token_type":"Bearer","expires_in":600,"refresh_token":"detached-rot-rt"}"#.to_string(),
                            )
                        }
                    } else {
                        let n = tseq.fetch_add(1, Ordering::SeqCst) + 1;
                        (
                            200,
                            format!(
                                r#"{{"access_token":"init-at-{n}","token_type":"Bearer","expires_in":600,"refresh_token":"init-rt-{n}"}}"#
                            ),
                        )
                    }
                } else if method == "GET" && path == "/_matrix/client/v3/account/whoami" {
                    // Fail whoami so RevokeTokenGuard runs on every test login!
                    (500, r#"{"errcode":"M_UNKNOWN"}"#.to_string())
                } else if method == "POST" && path == "/_matrix/client/v3/logout" {
                    if auth == "Bearer detached-rot-at" {
                        rok.lock().unwrap().push(auth);
                        (200, "{}".to_string())
                    } else if auth == "Bearer init-at-1" {
                        if ffl.swap(false, Ordering::SeqCst) {
                            (503, r#"{"errcode":"M_UNKNOWN"}"#.to_string())
                        } else {
                            (401, r#"{"errcode":"M_UNKNOWN_TOKEN"}"#.to_string())
                        }
                    } else if auth == "Bearer init-at-2" {
                        // Retryable A in test 2
                        if ffl.load(Ordering::SeqCst) {
                            (503, r#"{"errcode":"M_UNKNOWN"}"#.to_string())
                        } else {
                            rok.lock().unwrap().push(auth);
                            (200, "{}".to_string())
                        }
                    } else if auth == "Bearer init-at-3" {
                        // Unconfirmable B (`401` -> `400 invalid_client`)
                        (401, r#"{"errcode":"M_UNKNOWN_TOKEN"}"#.to_string())
                    } else if auth == "Bearer init-at-4" {
                        if slb.load(Ordering::SeqCst) {
                            lbr.notified().await;
                        }
                        (503, r#"{"errcode":"M_UNKNOWN"}"#.to_string())
                    } else {
                        (401, r#"{"errcode":"M_UNKNOWN_TOKEN"}"#.to_string())
                    }
                } else {
                    (404, "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = sock.write_all(resp.as_bytes()).await;
            });
        }
    });

    // 1. Shutdown timeout during Hydra refresh + two overlapping shutdown calls:
    //    detached InFlightSlot keeps running, completes rotation & `/v3/logout` with EXACTLY 1
    //    refresh POST, and follow-up `shutdown()` succeeds cleanly!
    let tmp1 = tempfile::tempdir().unwrap();
    let engine1 = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp1.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let r1 = engine1.begin_login().await.unwrap();
    assert!(engine1.complete_login("c1", &r1.state).await.is_err());

    // Now pause Hydra refresh and run TWO overlapping `shutdown_with_timeout()` calls!
    pause_refresh.store(true, Ordering::SeqCst);
    let e1_a = engine1.clone();
    let s1 = tokio::spawn(async move {
        e1_a.shutdown_with_timeout(Some(std::time::Duration::from_millis(80)))
            .await
    });
    refresh_started.notified().await;
    let e1_b = engine1.clone();
    let s2 = tokio::spawn(async move {
        e1_b.shutdown_with_timeout(Some(std::time::Duration::from_millis(80)))
            .await
    });
    assert!(matches!(
        s1.await.unwrap(),
        Err(DomainError::Unavailable(_))
    ));
    assert!(matches!(
        s2.await.unwrap(),
        Err(DomainError::Unavailable(_))
    ));
    // Release Hydra AFTER both shutdown callers timed out -> detached task finishes `/v3/logout`!
    refresh_release.notify_waiters();
    engine1.shutdown().await.unwrap();
    assert_eq!(refresh_hits.load(Ordering::SeqCst), 1);
    assert!(
        revoked_ok
            .lock()
            .unwrap()
            .iter()
            .any(|b| b == "Bearer detached-rot-at")
    );

    // 2. Retryable A (`init-at-2` 503) + Unconfirmable B (`init-at-3` 401 -> 400 `invalid_client`)
    //    + Stalled C (`init-at-4` timeout): B's sticky warning MUST NEVER be masked by A's
    //    retryable error OR erased by C's timeout, and remains observable after A recovers!
    pause_refresh.store(false, Ordering::SeqCst);
    fail_first_logout.store(true, Ordering::SeqCst);
    refresh_invalid_client.store(true, Ordering::SeqCst);

    let tmp2 = tempfile::tempdir().unwrap();
    let engine2 = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp2.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    // Queue Retryable A (`init-at-2`)
    let r2 = engine2.begin_login().await.unwrap();
    assert!(engine2.complete_login("c2", &r2.state).await.is_err());
    // Trigger Unconfirmable B (`init-at-3`: 401 -> 400 invalid_client -> sets sticky warning!)
    let r3 = engine2.begin_login().await.unwrap();
    assert!(engine2.complete_login("c3", &r3.state).await.is_err());
    // Queue Stalled C (`init-at-4`)
    let r4 = engine2.begin_login().await.unwrap();
    assert!(engine2.complete_login("c4", &r4.state).await.is_err());

    // Timeout on stalled C MUST NOT erase B's sticky warning!
    stall_logout_b.store(true, Ordering::SeqCst);
    assert!(matches!(
        engine2
            .shutdown_with_timeout(Some(std::time::Duration::from_millis(80)))
            .await,
        Err(DomainError::Unavailable(_))
    ));
    stall_logout_b.store(false, Ordering::SeqCst);
    logout_b_release.notify_waiters();

    // Recover A (`init-at-2` now 200) -> even after A succeeds, B's sticky warning MUST STILL
    // block graceful shutdown (only `force_shutdown()` acknowledges it)!
    fail_first_logout.store(false, Ordering::SeqCst);
    assert!(engine2.shutdown().await.is_err());
    assert!(
        revoked_ok
            .lock()
            .unwrap()
            .iter()
            .any(|b| b == "Bearer init-at-2")
    );
    engine2.force_shutdown().await;
}

#[tokio::test]
async fn deferred_uncertain_login_grant_revoked_once_selector_rollback_succeeds() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let actor_a = ActorId(Uuid::new_v4());
    let actor_b = ActorId(Uuid::new_v4());
    let actor_b_mx = codec.format_user(actor_b);

    let revoked_bearers = Arc::new(Mutex::new(Vec::<String>::new()));
    let revoked_srv = revoked_bearers.clone();
    let last_device = Arc::new(Mutex::new(String::new()));
    let last_device_srv = last_device.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_srv = base.to_string();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let b = base_srv.clone();
            let rev = revoked_srv.clone();
            let b_mx = actor_b_mx.clone();
            let ldev = last_device_srv.clone();
            tokio::spawn(async move {
                let mut raw_bytes = Vec::new();
                let mut chunk = [0u8; 4096];
                let mut header_end = None;
                let mut content_len = 0usize;
                loop {
                    let n = socket.read(&mut chunk).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw_bytes.extend_from_slice(&chunk[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw_bytes.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        let end = pos + 4;
                        header_end = Some(end);
                        let hdr = String::from_utf8_lossy(&raw_bytes[..pos]);
                        for line in hdr.lines() {
                            if let Some((k, v)) = line.split_once(':')
                                && k.eq_ignore_ascii_case("content-length")
                            {
                                content_len = v.trim().parse().unwrap_or(0);
                            }
                        }
                    }
                    if let Some(end) = header_end
                        && raw_bytes.len() >= end + content_len
                    {
                        break;
                    }
                }
                let raw = String::from_utf8_lossy(&raw_bytes);
                let first = raw.lines().next().unwrap_or("");
                let auth = raw
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        if k.eq_ignore_ascii_case("authorization") {
                            Some(v.trim().to_string())
                        } else {
                            None
                        }
                    })
                    .unwrap_or_default();
                let (status, body) = if first.starts_with("GET /_matrix/client/v1/auth_metadata") {
                    (
                        200,
                        format!(
                            r#"{{"issuer":"{b}","authorization_endpoint":"{b}auth","token_endpoint":"{b}token"}}"#
                        ),
                    )
                } else if first.starts_with("POST /token") {
                    (
                        200,
                        r#"{"access_token":"at-b-deferred","token_type":"Bearer","expires_in":600,"refresh_token":"rt-b-deferred"}"#
                            .to_string(),
                    )
                } else if first.starts_with("GET /_matrix/client/v3/account/whoami") {
                    let dev = ldev.lock().unwrap().clone();
                    (
                        200,
                        format!(r#"{{"user_id":"{b_mx}","device_id":"{dev}"}}"#),
                    )
                } else if first.starts_with("POST /_matrix/client/v3/logout") {
                    rev.lock().unwrap().push(auth);
                    (200, "{}".to_string())
                } else {
                    (404, "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    struct UncertainHeadStore {
        inner: InMemorySecureStore,
        fail_head: AtomicBool,
        wrote_once: AtomicBool,
    }
    impl alkemio_auth::SecureStore for UncertainHeadStore {
        fn get(&self, key: &str) -> alkemio_domain::DomainResult<Option<String>> {
            self.inner.get(key)
        }
        fn set(&self, key: &str, value: &str) -> alkemio_domain::DomainResult<()> {
            if key == "amsg.auth.session.head" && self.fail_head.load(Ordering::SeqCst) {
                if !self.wrote_once.swap(true, Ordering::SeqCst) {
                    let _ = self.inner.set(key, value);
                }
                return Err(DomainError::Storage("head write uncertain".into()));
            }
            self.inner.set(key, value)
        }
        fn delete(&self, key: &str) -> alkemio_domain::DomainResult<()> {
            if key == "amsg.auth.session.head" && self.fail_head.load(Ordering::SeqCst) {
                return Err(DomainError::Storage("head delete failed".into()));
            }
            self.inner.delete(key)
        }
    }

    let store = Arc::new(UncertainHeadStore {
        inner: InMemorySecureStore::default(),
        fail_head: AtomicBool::new(false),
        wrote_once: AtomicBool::new(false),
    });
    let tmp = tempfile::tempdir().unwrap();
    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            tmp.path().to_path_buf(),
            OidcConfig::default(),
        ),
        store.clone(),
    )
    .unwrap();

    // Activate session A first.
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-a".into()),
            access_token: "at-a".into(),
            refresh_token: Some("rt-a".into()),
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();

    // Complete login B while `head` fails uncertainly AND immediate rollback fails:
    // `complete_login()` MUST NOT revoke `at-b-deferred` yet (since disk currently points to B!).
    let req = engine.begin_login().await.unwrap();
    *last_device.lock().unwrap() = req.device_id.as_str().to_string();
    store.fail_head.store(true, Ordering::SeqCst);
    assert!(matches!(
        engine.complete_login("code-b", &req.state).await,
        Err(DomainError::Storage(_))
    ));
    assert!(
        revoked_bearers.lock().unwrap().is_empty(),
        "must NOT revoke grant while disk selector may still point to it"
    );

    // Shutdown while `head` STILL fails MUST return Storage and STILL NOT revoke B!
    assert!(matches!(
        engine.shutdown().await,
        Err(DomainError::Storage(_))
    ));
    assert!(revoked_bearers.lock().unwrap().is_empty());

    // Heal `head` writes: shutdown reconciles selector back to A, promotes the retained grant
    // handle for B, revokes `Bearer at-b-deferred` on `/v3/logout`, and returns Ok(())!
    store.fail_head.store(false, Ordering::SeqCst);
    engine.shutdown().await.unwrap();
    assert_eq!(
        revoked_bearers.lock().unwrap().as_slice(),
        &["Bearer at-b-deferred".to_string()],
        "rolled-back login grant MUST be revoked once selector rollback succeeds"
    );
    let restored = alkemio_auth::read_stored_session_record(&*store)
        .unwrap()
        .expect("session A must remain restored on disk");
    assert_eq!(restored.session.actor_id, actor_a);
    assert_eq!(restored.session.access_token, "at-a");

    // Second live engine on the SAME `data_dir` MUST be rejected until `engine` drops!
    assert!(matches!(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        ),
        Err(DomainError::Unavailable(_))
    ));
    drop(engine);

    // Part 2 (Round 22 Finding 3): `logout()` reconciling an earlier `RestoreHead` promotes
    // and revokes the deferred rejected grant immediately without waiting for `shutdown()`!
    revoked_bearers.lock().unwrap().clear();
    let store2 = Arc::new(UncertainHeadStore {
        inner: InMemorySecureStore::default(),
        fail_head: AtomicBool::new(false),
        wrote_once: AtomicBool::new(false),
    });
    let engine2 = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            tmp.path().to_path_buf(),
            OidcConfig::default(),
        ),
        store2.clone(),
    )
    .unwrap();
    engine2
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-a2".into()),
            access_token: "at-a2".into(),
            refresh_token: Some("rt-a2".into()),
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();
    let req2 = engine2.begin_login().await.unwrap();
    *last_device.lock().unwrap() = req2.device_id.as_str().to_string();
    store2.fail_head.store(true, Ordering::SeqCst);
    assert!(matches!(
        engine2.complete_login("code-b2", &req2.state).await,
        Err(DomainError::Storage(_))
    ));
    assert!(revoked_bearers.lock().unwrap().is_empty());

    // Heal `head` writes and run `logout()` -> reconciles `RestoreHead`, clears A, AND
    // promotes+revokes B (`Bearer at-b-deferred`)!
    store2.fail_head.store(false, Ordering::SeqCst);
    engine2.logout().await.unwrap();
    for _ in 0..40 {
        if revoked_bearers
            .lock()
            .unwrap()
            .iter()
            .any(|b| b == "Bearer at-b-deferred")
        {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    assert!(
        revoked_bearers
            .lock()
            .unwrap()
            .iter()
            .any(|b| b == "Bearer at-b-deferred"),
        "logout reconciling RestoreHead must promote and revoke deferred login grant"
    );
    engine2.shutdown().await.unwrap();
    drop(engine2);

    // Part 3 (Round 24 Finding 2): Failed sign-out (`503` on Matrix `/v3/logout`) leaves a
    // retry in `pending_matrix_logouts`; `shutdown()` MUST retry it (failing reversibly while
    // 503 persists and revoking the device once the server recovers) instead of returning Ok(())!
    let fail_logout_503 = Arc::new(AtomicBool::new(true));
    let fail_logout_503_srv = fail_logout_503.clone();
    let revoked_logout = Arc::new(Mutex::new(Vec::<String>::new()));
    let revoked_logout_srv = revoked_logout.clone();
    let listener3 = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr3 = listener3.local_addr().unwrap();
    let base3 = Url::parse(&format!("http://{addr3}")).unwrap();
    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener3.accept().await else {
                break;
            };
            let fail = fail_logout_503_srv.clone();
            let rev = revoked_logout_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let raw = String::from_utf8_lossy(&buf[..n]);
                let first = raw.lines().next().unwrap_or("");
                let auth = raw
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        if k.eq_ignore_ascii_case("authorization") {
                            Some(v.trim().to_string())
                        } else {
                            None
                        }
                    })
                    .unwrap_or_default();
                let (status, body) = if first.starts_with("POST /_matrix/client/v3/logout") {
                    if fail.load(Ordering::SeqCst) {
                        (503, r#"{"errcode":"M_UNKNOWN"}"#)
                    } else {
                        rev.lock().unwrap().push(auth);
                        (200, "{}")
                    }
                } else {
                    (404, "{}")
                };
                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });
    let engine3 = MessengerEngine::new(
        EngineConfig::new(
            base3.clone(),
            base3.join("/graphql").unwrap(),
            "alkem.io",
            tmp.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine3
        .login_with_session(AuthSession {
            homeserver_url: base3.clone(),
            graphql_url: base3.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-lo-503".into()),
            access_token: "at-lo-503".into(),
            refresh_token: Some("rt-lo-503".into()),
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();
    assert!(matches!(
        engine3.logout().await,
        Err(DomainError::Unavailable(_))
    ));
    // Shutdown while 503 persists MUST fail reversibly instead of dropping the live grant!
    assert!(matches!(
        engine3.shutdown().await,
        Err(DomainError::Unavailable(_))
    ));
    // Server recovers -> retry `shutdown()` revokes `Bearer at-lo-503` and succeeds!
    fail_logout_503.store(false, Ordering::SeqCst);
    engine3.shutdown().await.unwrap();
    assert_eq!(
        revoked_logout.lock().unwrap().as_slice(),
        &["Bearer at-lo-503".to_string()]
    );
    drop(engine3);

    // Part 4 (Round 25 Findings 2 & 3):
    // (a) Concurrent `logout()` enqueuing while `shutdown()` is running MUST be observed and
    //     drained before `shutdown()` returns Ok(())!
    // (b) When logout's refresh receives 503 after dispatch (spending the single-use refresh
    //     token), the retry returns `Unauthenticated` and sets the sticky warning so graceful
    //     `shutdown()` keeps surfacing it instead of returning Ok(()) until `force_shutdown()`!
    let stall_logout4 = Arc::new(AtomicBool::new(true));
    let stall_logout4_srv = stall_logout4.clone();
    let logout4_hit = Arc::new(tokio::sync::Notify::new());
    let logout4_hit_srv = logout4_hit.clone();
    let logout4_release = Arc::new(tokio::sync::Notify::new());
    let logout4_release_srv = logout4_release.clone();
    let logout4_revoked = Arc::new(Mutex::new(Vec::<String>::new()));
    let logout4_revoked_srv = logout4_revoked.clone();
    let listener4 = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr4 = listener4.local_addr().unwrap();
    let base4 = Url::parse(&format!("http://{addr4}")).unwrap();
    let base4_srv = base4.to_string();
    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener4.accept().await else {
                break;
            };
            let b = base4_srv.clone();
            let stall = stall_logout4_srv.clone();
            let hit = logout4_hit_srv.clone();
            let rel = logout4_release_srv.clone();
            let rev = logout4_revoked_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let raw = String::from_utf8_lossy(&buf[..n]);
                let first = raw.lines().next().unwrap_or("");
                let auth = raw
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        if k.eq_ignore_ascii_case("authorization") {
                            Some(v.trim().to_string())
                        } else {
                            None
                        }
                    })
                    .unwrap_or_default();
                let (status, body) = if first.starts_with("GET /_matrix/client/v1/auth_metadata") {
                    (
                        200,
                        format!(
                            r#"{{"issuer":"{b}","authorization_endpoint":"{b}auth","token_endpoint":"{b}token"}}"#
                        ),
                    )
                } else if first.starts_with("POST /token") {
                    (503, r#"{"error":"temporarily_unavailable"}"#.to_string())
                } else if first.starts_with("POST /_matrix/client/v3/logout") {
                    if auth == "Bearer at-lo-conc" {
                        if stall.load(Ordering::SeqCst) {
                            hit.notify_one();
                            rel.notified().await;
                        }
                        rev.lock().unwrap().push(auth);
                        (200, "{}".to_string())
                    } else {
                        (401, r#"{"errcode":"M_UNKNOWN_TOKEN"}"#.to_string())
                    }
                } else {
                    (404, "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    // (a) Concurrent logout during shutdown: `logout()` enters stalled `/v3/logout`,
    //     `shutdown_with_timeout(80ms)` MUST NOT return Ok(()) while logout is still running;
    //     once released, `shutdown()` drains it cleanly!
    let engine4 = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base4.clone(),
                base4.join("/graphql").unwrap(),
                "alkem.io",
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    engine4
        .login_with_session(AuthSession {
            homeserver_url: base4.clone(),
            graphql_url: base4.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-lo-conc".into()),
            access_token: "at-lo-conc".into(),
            refresh_token: Some("rt-lo-conc".into()),
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();
    let e4_lo = engine4.clone();
    let lo_task = tokio::spawn(async move { e4_lo.logout().await });
    logout4_hit.notified().await;
    assert!(matches!(
        engine4
            .shutdown_with_timeout(Some(std::time::Duration::from_millis(80)))
            .await,
        Err(DomainError::Unavailable(_))
    ));
    stall_logout4.store(false, Ordering::SeqCst);
    logout4_release.notify_waiters();
    lo_task.await.unwrap().unwrap();
    engine4.shutdown().await.unwrap();
    assert_eq!(
        logout4_revoked.lock().unwrap().as_slice(),
        &["Bearer at-lo-conc".to_string()]
    );
    drop(engine4);

    // (b) Expired bearer + refresh 503 spends single-use refresh token -> retry hits
    //     `Unauthenticated` (no refresh token) -> sticky warning MUST persist across
    //     subsequent graceful `shutdown()` retries until explicit `force_shutdown()`!
    let engine5 = MessengerEngine::new(
        EngineConfig::new(
            base4.clone(),
            base4.join("/graphql").unwrap(),
            "alkem.io",
            tmp.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine5
        .login_with_session(AuthSession {
            homeserver_url: base4.clone(),
            graphql_url: base4.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-lo-spent".into()),
            access_token: "at-lo-expired".into(),
            refresh_token: Some("rt-lo-spent".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    // First logout hits refresh 503 (entry stays queued, refresh token already WAL-erased).
    assert!(engine5.logout().await.is_err());
    // First graceful shutdown retries -> hits Unauthenticated (no refresh token), sets sticky warning!
    assert!(engine5.shutdown().await.is_err());
    // Second graceful shutdown retry MUST STILL fail with sticky warning (never Ok(()))!
    assert!(matches!(
        engine5.shutdown().await,
        Err(DomainError::Network(_))
    ));
    engine5.force_shutdown().await;
    drop(engine5);

    // Part 5 (Round 26 Findings 1 & 2):
    // In-flight `register_push_token` admitted before `shutdown()` while a concurrent `logout()`
    // clears the session -> compensating orphan `unsubscribePush` returns 503 -> `shutdown()`
    // MUST wait for the admitted registration, reject any late `register_push_token` during
    // shutdown, fail reversibly while orphan `unsubscribePush` returns 503, and succeed once
    // orphan `unsubscribePush` recovers!
    let sub_orphan_id = Uuid::new_v4();
    let sub_hit = Arc::new(tokio::sync::Notify::new());
    let sub_hit_srv = sub_hit.clone();
    let sub_release = Arc::new(tokio::sync::Notify::new());
    let sub_release_srv = sub_release.clone();
    let fail_unsub = Arc::new(AtomicBool::new(true));
    let fail_unsub_srv = fail_unsub.clone();
    let unsub_ok = Arc::new(AtomicBool::new(false));
    let unsub_ok_srv = unsub_ok.clone();
    let late_sub_hits = Arc::new(AtomicUsize::new(0));
    let late_sub_hits_srv = late_sub_hits.clone();
    let listener5 = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr5 = listener5.local_addr().unwrap();
    let base5 = Url::parse(&format!("http://{addr5}")).unwrap();
    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener5.accept().await else {
                break;
            };
            let hit = sub_hit_srv.clone();
            let rel = sub_release_srv.clone();
            let fail_u = fail_unsub_srv.clone();
            let u_ok = unsub_ok_srv.clone();
            let late_hits = late_sub_hits_srv.clone();
            tokio::spawn(async move {
                let mut raw_bytes = Vec::new();
                let mut chunk = [0u8; 4096];
                let mut header_end = None;
                let mut content_len = 0usize;
                loop {
                    let n = socket.read(&mut chunk).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw_bytes.extend_from_slice(&chunk[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw_bytes.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        let end = pos + 4;
                        header_end = Some(end);
                        let hdr = String::from_utf8_lossy(&raw_bytes[..pos]);
                        for line in hdr.lines() {
                            if let Some((k, v)) = line.split_once(':')
                                && k.eq_ignore_ascii_case("content-length")
                            {
                                content_len = v.trim().parse().unwrap_or(0);
                            }
                        }
                    }
                    if let Some(end) = header_end
                        && raw_bytes.len() >= end + content_len
                    {
                        break;
                    }
                }
                let raw = String::from_utf8_lossy(&raw_bytes);
                let first = raw.lines().next().unwrap_or("");
                let (status, body) = if first.starts_with("POST /_matrix/client/v3/logout") {
                    (200, "{}".to_string())
                } else if first.starts_with("POST /graphql") && raw.contains("unsubscribePush") {
                    if fail_u.load(Ordering::SeqCst) {
                        (503, r#"{"errors":[{"message":"db down"}]}"#.to_string())
                    } else {
                        // Record success ONLY when the original orphan subscription UUID is unsubscribed.
                        if raw.contains(&sub_orphan_id.to_string()) {
                            u_ok.store(true, Ordering::SeqCst);
                        }
                        (200, r#"{"data":{"unsubscribePush":true}}"#.to_string())
                    }
                } else if first.starts_with("POST /graphql") && raw.contains("subscribePush") {
                    // Gate ONLY the original `ep-orphan-shut` registration and return a distinct
                    // UUID for any other endpoint so a bypassed late call can never spoof
                    // cleanup of `sub_orphan_id` or hang the test.
                    let returned_id = if raw.contains("ep-orphan-shut") {
                        hit.notify_one();
                        rel.notified().await;
                        sub_orphan_id
                    } else {
                        late_hits.fetch_add(1, Ordering::SeqCst);
                        Uuid::new_v4()
                    };
                    (
                        200,
                        json!({
                            "data": {
                                "subscribePush": {
                                    "id": returned_id.to_string(),
                                    "transport": "apns",
                                    "status": "ACTIVE",
                                    "userAgent": null
                                }
                            }
                        })
                        .to_string(),
                    )
                } else {
                    (404, "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });
    let engine6 = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base5.clone(),
                base5.join("/graphql").unwrap(),
                "alkem.io",
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    engine6
        .login_with_session(AuthSession {
            homeserver_url: base5.clone(),
            graphql_url: base5.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-push-shut".into()),
            access_token: "at-push-shut".into(),
            refresh_token: Some("rt-push-shut".into()),
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();
    let e6_reg = engine6.clone();
    let reg_task = tokio::spawn(async move {
        e6_reg
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-orphan-shut", None)
            .await
    });
    tokio::time::timeout(std::time::Duration::from_secs(3), sub_hit.notified())
        .await
        .expect("timed out waiting for initial subscribePush");
    // Start graceful `shutdown()` while `subscribePush` is still in flight; observe the
    // shutdown admission fence via read-only `is_closing_or_shut_down()` (without mutating
    // push state!), then verify a single late registration is rejected immediately and never
    // reaches the server.
    let e6_shut = engine6.clone();
    let shut_task = tokio::spawn(async move { e6_shut.shutdown().await });
    tokio::time::timeout(std::time::Duration::from_secs(3), async {
        while !engine6.is_closing_or_shut_down() {
            tokio::task::yield_now().await;
        }
    })
    .await
    .expect("timed out waiting for shutdown admission fence");
    let late_reg = engine6
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-late-shut", None)
        .await;
    assert!(
        matches!(late_reg, Err(DomainError::Unavailable(_))),
        "shutdown fence must reject late register_push_token, got {late_reg:?}"
    );
    assert_eq!(
        late_sub_hits.load(Ordering::SeqCst),
        0,
        "late register_push_token must never reach subscribePush"
    );
    // Synchronize deterministically on `CoreEvent::SessionChanged { authenticated: false }`
    // so local sign-out has definitely cleared credentials before releasing `subscribePush`!
    let mut ev_rx = engine6.subscribe();
    let e6_lo = engine6.clone();
    let lo6 = tokio::spawn(async move { e6_lo.logout().await });
    tokio::time::timeout(std::time::Duration::from_secs(3), async {
        loop {
            if let Ok(CoreEvent::SessionChanged {
                authenticated: false,
            }) = ev_rx.recv().await
            {
                break;
            }
        }
    })
    .await
    .expect("timed out waiting for local sign-out event");
    sub_release.notify_one();
    let _ = tokio::time::timeout(std::time::Duration::from_secs(3), reg_task)
        .await
        .expect("reg_task timed out");
    let _ = tokio::time::timeout(std::time::Duration::from_secs(3), lo6)
        .await
        .expect("logout task timed out");
    assert!(
        tokio::time::timeout(std::time::Duration::from_secs(3), shut_task)
            .await
            .expect("shutdown task timed out")
            .unwrap()
            .is_err(),
        "shutdown must fail while admitted push registration's orphan unsubscribePush returns 503"
    );
    // Heal `unsubscribePush` -> retry `shutdown()` drains the orphan unsubscribe and succeeds!
    fail_unsub.store(false, Ordering::SeqCst);
    tokio::time::timeout(std::time::Duration::from_secs(3), engine6.shutdown())
        .await
        .expect("retry shutdown timed out")
        .unwrap();
    assert!(unsub_ok.load(Ordering::SeqCst));
}

#[tokio::test]
async fn markdown_code_blocks_format_on_send_and_edit_and_actor_profile_derives_avatar_mxc() {
    let actor_id = Uuid::new_v4();
    let other_actor_id = Uuid::new_v4();
    let room_id = Uuid::new_v4();
    let avatar_file_id = Uuid::new_v4();
    let avatar_locator_id = Uuid::new_v4();
    assert_ne!(avatar_file_id, avatar_locator_id);
    let sent_event_id = Uuid::new_v4();
    let edit_event_id = Uuid::new_v4();
    let codec = MatrixIdCodec::new("alkem.io").unwrap();

    let recorded_matrix: Arc<std::sync::Mutex<Vec<serde_json::Value>>> =
        Arc::new(std::sync::Mutex::new(Vec::new()));
    let recorded_srv = recorded_matrix.clone();
    let send_done = Arc::new(tokio::sync::Notify::new());
    let send_done_srv = send_done.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let recorded_srv = recorded_srv.clone();
            let send_done_srv = send_done_srv.clone();
            tokio::spawn(async move {
                let mut raw_bytes = Vec::new();
                let mut chunk = [0u8; 4096];
                let mut header_end = None;
                let mut content_len = 0usize;
                loop {
                    let n = socket.read(&mut chunk).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw_bytes.extend_from_slice(&chunk[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw_bytes.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        let end = pos + 4;
                        header_end = Some(end);
                        let hdr = String::from_utf8_lossy(&raw_bytes[..pos]);
                        for line in hdr.lines() {
                            if let Some((k, v)) = line.split_once(':')
                                && k.eq_ignore_ascii_case("content-length")
                            {
                                content_len = v.trim().parse().unwrap_or(0);
                            }
                        }
                    }
                    if let Some(end) = header_end
                        && raw_bytes.len() >= end + content_len
                    {
                        break;
                    }
                }
                let end = header_end.unwrap_or(raw_bytes.len());
                let head = String::from_utf8_lossy(&raw_bytes[..end]);
                let first = head.lines().next().unwrap_or("");
                let body_str = String::from_utf8_lossy(&raw_bytes[end..]);

                let (status, body) = if first.starts_with("PUT /_matrix/client/v3/rooms/") {
                    let val: serde_json::Value =
                        serde_json::from_str(&body_str).unwrap_or_default();
                    let is_edit = val.get("m.new_content").is_some();
                    recorded_srv.lock().unwrap().push(val);
                    if !is_edit {
                        send_done_srv.notify_one();
                    }
                    let ev = if is_edit {
                        edit_event_id
                    } else {
                        sent_event_id
                    };
                    (200, json!({ "event_id": format!("${ev}") }).to_string())
                } else if first.starts_with("GET /_matrix/client/v3/profile/") {
                    (
                        200,
                        json!({
                            "displayname": "Grace Hopper",
                            "avatar_url": format!("mxc://alkem.io/{avatar_locator_id}")
                        })
                        .to_string(),
                    )
                } else if first.starts_with("POST /graphql")
                    && body_str.contains("AlkemioActorProfile")
                {
                    let is_other = body_str.contains(&other_actor_id.to_string());
                    let target_id = if is_other { other_actor_id } else { actor_id };
                    (
                        200,
                        json!({
                            "data": {
                                "node": {
                                    "__typename": "User",
                                    "id": target_id,
                                    "actorType": "user",
                                    "handle": if is_other { "org-admin" } else { "grace" },
                                    "about": {
                                        "displayName": if is_other { "Managed Actor" } else { "Grace Hopper" },
                                        "tagline": "Compiler pioneer",
                                        "description": "Ship reliable code",
                                        "location": { "city": "Arlington", "country": "US" },
                                        "facets": [{
                                            "namespace": "profile",
                                            "name": "avatar",
                                            "value": { "file_id": avatar_file_id }
                                        }]
                                    },
                                    "can": {
                                        "read": true,
                                        "update": true,
                                        "delete": false,
                                        "message": true,
                                        "invite": false
                                    },
                                    "firstName": "Grace",
                                    "lastName": "Hopper",
                                    "email": "grace@alkem.io",
                                    "phone": null,
                                    "skills": ["Compilers"],
                                    "keywords": ["Rust"],
                                    "links": []
                                }
                            }
                        })
                        .to_string(),
                    )
                } else if first.starts_with("POST /graphql")
                    && body_str.contains("AlkemioUpdateActor")
                {
                    (
                        200,
                        json!({
                            "data": {
                                "updateActor": {
                                    "__typename": "User",
                                    "id": actor_id,
                                    "actorType": "user",
                                    "handle": "grace",
                                    "about": {
                                        "displayName": "Grace H.",
                                        "tagline": "Updated tagline",
                                        "description": "Ship reliable code",
                                        "location": { "city": "Arlington", "country": "US" },
                                        "facets": [{
                                            "namespace": "profile",
                                            "name": "avatar",
                                            "value": { "file_id": avatar_file_id }
                                        }]
                                    },
                                    "can": {
                                        "read": true,
                                        "update": true,
                                        "delete": false,
                                        "message": true,
                                        "invite": false
                                    },
                                    "firstName": "Grace",
                                    "lastName": "Hopper",
                                    "email": "grace@alkem.io",
                                    "phone": null,
                                    "skills": [],
                                    "keywords": [],
                                    "links": []
                                }
                            }
                        })
                        .to_string(),
                    )
                } else {
                    (200, "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            tmp.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: ActorId(actor_id),
            matrix_user_id: codec.format_user(ActorId(actor_id)),
            device_id: DeviceId("dev-code-profile".into()),
            access_token: "at-code-profile".into(),
            refresh_token: Some("rt-code-profile".into()),
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();

    // 1. Send Markdown code block -> local echo + Matrix wire payload carry org.matrix.custom.html
    let md = "Try `make ci`:\n```rust\nlet x = 1 < 2;\n```";
    engine
        .enqueue_text_message(
            RoomId(room_id),
            MessageBody {
                plain: md.into(),
                html: None,
                mentions: Mentions::default(),
            },
            None,
            None,
        )
        .await
        .unwrap();
    tokio::time::timeout(std::time::Duration::from_secs(3), send_done.notified())
        .await
        .expect("timed out waiting for outbox worker to send formatted message");

    // 2. Edit with inline code -> m.new_content carries org.matrix.custom.html
    engine
        .edit_message(
            RoomId(room_id),
            MessageId(sent_event_id),
            MessageBody {
                plain: "Updated `cargo test`".into(),
                html: None,
                mentions: Mentions::default(),
            },
        )
        .await
        .unwrap();

    let sent_payloads = recorded_matrix.lock().unwrap().clone();
    assert_eq!(sent_payloads.len(), 2);
    assert_eq!(sent_payloads[0]["format"], "org.matrix.custom.html");
    let formatted0 = sent_payloads[0]["formatted_body"].as_str().unwrap();
    assert!(formatted0.contains("<code>make ci</code>"));
    assert!(
        formatted0.contains("<pre><code class=\"language-rust\">let x = 1 &lt; 2;</code></pre>")
    );

    assert_eq!(
        sent_payloads[1]["m.new_content"]["format"],
        "org.matrix.custom.html"
    );
    assert!(
        sent_payloads[1]["m.new_content"]["formatted_body"]
            .as_str()
            .unwrap()
            .contains("<code>cargo test</code>")
    );

    // 3. Rich Actor Profile & update_my_profile return GraphQL results immediately (without
    //    fabricating `mxc://` from `avatar_file_id` or blocking on Matrix `/v3/profile`),
    //    while `actor_avatar_mxc` resolves the server-issued Matrix locator `avatar_url`.
    let mine = engine.my_profile().await.unwrap();
    assert!(mine.is_self);
    assert_eq!(mine.display_name.as_deref(), Some("Grace Hopper"));
    assert_eq!(mine.avatar_file_id, Some(avatar_file_id));
    assert!(mine.avatar_mxc_uri.is_none());

    let avatar_mxc = engine.actor_avatar_mxc(ActorId(actor_id)).await.unwrap();
    assert_eq!(
        avatar_mxc.as_deref(),
        Some(format!("mxc://alkem.io/{avatar_locator_id}").as_str())
    );

    let other = engine.actor_profile(ActorId(other_actor_id)).await.unwrap();
    assert!(!other.is_self);
    assert!(other.can.update);

    let updated = engine
        .update_my_profile(alkemio_domain::UpdateActorProfileInput {
            display_name: Some("Grace H.".into()),
            tagline: Some("Updated tagline".into()),
            ..alkemio_domain::UpdateActorProfileInput::default()
        })
        .await
        .unwrap();
    assert!(updated.is_self);
    assert_eq!(updated.display_name.as_deref(), Some("Grace H."));
    assert!(updated.avatar_mxc_uri.is_none());

    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn stalled_avatar_and_graphql_profile_calls_are_interrupted_on_shutdown_and_release_dir_lock()
{
    let actor_id = Uuid::new_v4();
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let profile_hit = Arc::new(tokio::sync::Notify::new());
    let profile_hit_srv = profile_hit.clone();
    let gql_read_hit = Arc::new(tokio::sync::Notify::new());
    let gql_read_hit_srv = gql_read_hit.clone();
    let gql_save_hit = Arc::new(tokio::sync::Notify::new());
    let gql_save_hit_srv = gql_save_hit.clone();
    let media_hit = Arc::new(tokio::sync::Notify::new());
    let media_hit_srv = media_hit.clone();
    let hold_socket = Arc::new(tokio::sync::Notify::new());
    let hold_socket_srv = hold_socket.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let hit = profile_hit_srv.clone();
            let gql_r = gql_read_hit_srv.clone();
            let gql_s = gql_save_hit_srv.clone();
            let med_h = media_hit_srv.clone();
            let hold = hold_socket_srv.clone();
            tokio::spawn(async move {
                let mut raw_bytes = Vec::new();
                let mut chunk = [0u8; 4096];
                let mut header_end = None;
                let mut content_len = 0usize;
                loop {
                    let n = socket.read(&mut chunk).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw_bytes.extend_from_slice(&chunk[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw_bytes.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        let end = pos + 4;
                        header_end = Some(end);
                        let hdr = String::from_utf8_lossy(&raw_bytes[..pos]);
                        for line in hdr.lines() {
                            if let Some((k, v)) = line.split_once(':')
                                && k.eq_ignore_ascii_case("content-length")
                            {
                                content_len = v.trim().parse().unwrap_or(0);
                            }
                        }
                    }
                    if let Some(end) = header_end
                        && raw_bytes.len() >= end + content_len
                    {
                        break;
                    }
                }
                let raw = String::from_utf8_lossy(&raw_bytes);
                let first = raw.lines().next().unwrap_or("");
                if first.starts_with("GET /_matrix/client/v3/profile/") {
                    hit.notify_one();
                    hold.notified().await;
                } else if first.starts_with("POST /graphql") && raw.contains("AlkemioActorProfile")
                {
                    gql_r.notify_one();
                    hold.notified().await;
                } else if first.starts_with("POST /graphql") && raw.contains("AlkemioUpdateActor") {
                    gql_s.notify_one();
                    hold.notified().await;
                } else if first.starts_with("GET /_matrix/client/v1/media/thumbnail/") {
                    med_h.notify_one();
                    hold.notified().await;
                } else {
                    let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}";
                    let _ = socket.write_all(resp.as_bytes()).await;
                }
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let data_dir = tmp.path().to_path_buf();
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                data_dir.clone(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: ActorId(actor_id),
            matrix_user_id: codec.format_user(ActorId(actor_id)),
            device_id: DeviceId("dev-stalled-avatar".into()),
            access_token: "at-stalled-avatar".into(),
            refresh_token: Some("rt-stalled-avatar".into()),
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();

    // Launch stalled avatar lookup, GraphQL profile read, AND GraphQL profile save holding
    // `Arc<MessengerEngine>` (mirroring UniFFI async tasks).
    let eng_avatar = engine.clone();
    let avatar_task =
        tokio::spawn(async move { eng_avatar.actor_avatar_mxc(ActorId(actor_id)).await });
    let eng_read = engine.clone();
    let read_task = tokio::spawn(async move { eng_read.my_profile().await });
    let eng_save = engine.clone();
    let save_task = tokio::spawn(async move {
        eng_save
            .update_my_profile(alkemio_domain::UpdateActorProfileInput {
                display_name: Some("Stalled Save".into()),
                ..alkemio_domain::UpdateActorProfileInput::default()
            })
            .await
    });
    let eng_thumb = engine.clone();
    let thumb_mxc = format!("mxc://alkem.io/{}", Uuid::new_v4());
    let thumb_task = tokio::spawn(async move {
        eng_thumb
            .fetch_media_path(
                &thumb_mxc,
                alkemio_domain::MediaVariant::Thumbnail {
                    width: 64,
                    height: 64,
                },
            )
            .await
    });

    tokio::time::timeout(std::time::Duration::from_secs(3), profile_hit.notified())
        .await
        .expect("timed out waiting for stalled profile request");
    tokio::time::timeout(std::time::Duration::from_secs(3), gql_read_hit.notified())
        .await
        .expect("timed out waiting for stalled GraphQL profile read");
    tokio::time::timeout(std::time::Duration::from_secs(3), gql_save_hit.notified())
        .await
        .expect("timed out waiting for stalled GraphQL profile save");
    tokio::time::timeout(std::time::Duration::from_secs(3), media_hit.notified())
        .await
        .expect("timed out waiting for stalled avatar thumbnail download");

    // Graceful shutdown interrupts ALL four stalled tasks immediately so they drop their
    // `Arc<MessengerEngine>` handles and release `EngineDirLock` for a replacement engine!
    tokio::time::timeout(std::time::Duration::from_secs(3), engine.shutdown())
        .await
        .expect("shutdown timed out")
        .unwrap();
    let avatar_res = tokio::time::timeout(std::time::Duration::from_secs(2), avatar_task)
        .await
        .expect("stalled avatar lookup was not interrupted by shutdown")
        .unwrap();
    assert!(matches!(avatar_res, Err(DomainError::Unavailable(_))));
    let read_res = tokio::time::timeout(std::time::Duration::from_secs(2), read_task)
        .await
        .expect("stalled GraphQL profile read was not interrupted by shutdown")
        .unwrap();
    assert!(matches!(read_res, Err(DomainError::Unavailable(_))));
    let save_res = tokio::time::timeout(std::time::Duration::from_secs(2), save_task)
        .await
        .expect("stalled GraphQL profile save was not interrupted by shutdown")
        .unwrap();
    assert!(matches!(
        save_res,
        Err(DomainError::Unavailable(msg)) if msg.contains("may already reflect your changes")
    ));
    let thumb_res = tokio::time::timeout(std::time::Duration::from_secs(2), thumb_task)
        .await
        .expect("stalled avatar thumbnail download was not interrupted by shutdown")
        .unwrap();
    assert!(matches!(thumb_res, Err(DomainError::Unavailable(_))));

    drop(engine);

    // Opening a replacement engine on the SAME data_dir must succeed immediately!
    let replacement = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            data_dir,
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .expect("replacement engine should acquire data_dir lock immediately");
    replacement.shutdown().await.unwrap();
    hold_socket.notify_waiters();
}

#[tokio::test]
async fn reconcile_preserves_concurrent_dirty_room_and_target_revisions() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use tokio::sync::Notify;

    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_id = RoomId(Uuid::new_v4());
    let sender = ActorId(Uuid::new_v4());
    let sender_str = codec.format_user(sender);
    let target_ev = MessageId(Uuid::now_v7());
    let msg_ev = MessageId(Uuid::now_v7());
    let target_str = codec.format_event(target_ev);
    let msg_str = codec.format_event(msg_ev);

    let first_event_entered = Arc::new(Notify::new());
    let release_first_event = Arc::new(Notify::new());
    let event_call_num = Arc::new(AtomicUsize::new(0));
    let messages_call_num = Arc::new(AtomicUsize::new(0));

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();

    let entered_srv = first_event_entered.clone();
    let release_srv = release_first_event.clone();
    let ev_num_srv = event_call_num.clone();
    let msg_num_srv = messages_call_num.clone();
    let sender_srv = sender_str.clone();
    let target_srv = target_str.clone();
    let msg_srv = msg_str.clone();
    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let entered = entered_srv.clone();
            let release = release_srv.clone();
            let ev_num = ev_num_srv.clone();
            let msg_num = msg_num_srv.clone();
            let sender = sender_srv.clone();
            let target = target_srv.clone();
            let msg = msg_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                let path = req
                    .lines()
                    .next()
                    .and_then(|l| l.split_whitespace().nth(1))
                    .unwrap_or("");
                let body = if path.contains("/messages?") {
                    let c = msg_num.fetch_add(1, Ordering::SeqCst);
                    let text = if c == 0 { "msg-v1" } else { "msg-v2" };
                    serde_json::to_vec(&json!({
                        "chunk": [{
                            "type": "m.room.message",
                            "event_id": msg,
                            "sender": sender,
                            "origin_server_ts": 2000,
                            "content": { "msgtype": "m.text", "body": text }
                        }]
                    }))
                    .unwrap()
                } else if path.contains("/event/") {
                    let c = ev_num.fetch_add(1, Ordering::SeqCst);
                    if c == 0 {
                        entered.notify_one();
                        release.notified().await;
                    }
                    let text = if c == 0 { "target-v1" } else { "target-v2" };
                    serde_json::to_vec(&json!({
                        "type": "m.room.message",
                        "event_id": target,
                        "sender": sender,
                        "origin_server_ts": 1000,
                        "content": { "msgtype": "m.text", "body": text }
                    }))
                    .unwrap()
                } else {
                    b"{}".to_vec()
                };
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.write_all(&body).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-rev".into()),
            access_token: "tok-rev".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            tmp.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Group,
            title: "CAS Race Room".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: None,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();
    acct_store
        .mark_dirty_targets(&[(room_id, target_ev)])
        .unwrap();

    let eng_bg = engine.clone();
    let rec_task = tokio::spawn(async move { eng_bg.reconcile_pending_rooms().await.unwrap() });
    tokio::time::timeout(
        std::time::Duration::from_secs(3),
        first_event_entered.notified(),
    )
    .await
    .expect("reconcile did not reach /event fetch");

    // Simulate a newer Sliding Sync tick marking BOTH the room AND the same target event
    // dirty again while the older reconcile pass is still in flight.
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();
    acct_store
        .mark_dirty_targets(&[(room_id, target_ev)])
        .unwrap();
    release_first_event.notify_one();
    rec_task.await.unwrap();

    // Older reconcile MUST NOT clear the newer dirty room or target revision.
    assert_eq!(acct_store.list_dirty_rooms().unwrap(), vec![room_id]);
    assert_eq!(
        acct_store.list_dirty_targets(room_id).unwrap(),
        vec![target_ev]
    );

    // Follow-up reconcile drains the newer revision cleanly and updates the target to v2.
    engine.reconcile_pending_rooms().await.unwrap();
    assert!(acct_store.list_dirty_rooms().unwrap().is_empty());
    assert!(acct_store.list_dirty_targets(room_id).unwrap().is_empty());
    let tl = engine.cached_timeline(room_id, None, 10).unwrap();
    let target_item = tl.iter().find(|m| m.id == target_ev).unwrap();
    match &target_item.content {
        alkemio_domain::MessageContent::Text(b) => assert_eq!(b.plain, "target-v2"),
        other => panic!("expected target-v2 text, got {other:?}"),
    }
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn start_sync_retries_transient_reconcile_failure_on_empty_tick() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_id = RoomId(Uuid::new_v4());
    let room_str = codec.format_room(room_id);
    let actor = ActorId(Uuid::new_v4());
    let user_str = codec.format_user(actor);
    let ev1 = MessageId(Uuid::now_v7());
    let ev1_str = codec.format_event(ev1);

    let sync_step = Arc::new(AtomicUsize::new(0));
    let sync_step_srv = sync_step.clone();
    let fail_first_messages = Arc::new(AtomicBool::new(true));
    let fail_srv = fail_first_messages.clone();

    let (base, _) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            let body = serde_json::to_vec(&json!({
                "versions": ["v1.11"],
                "unstable_features": { "org.matrix.simplified_msc3575": true }
            }))
            .unwrap();
            (200, body)
        } else if req
            .path
            .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        {
            let step = sync_step_srv.fetch_add(1, Ordering::SeqCst);
            if step == 0 {
                let body = serde_json::to_vec(&json!({
                    "pos": "1",
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                    "rooms": {
                        room_str.clone(): {
                            "name": "Quiet Room",
                            "initial": true,
                            "required_state": [{
                                "type": "m.room.create",
                                "state_key": "",
                                "sender": user_str,
                                "origin_server_ts": 1000,
                                "event_id": "$01960f0c-6c2d-7a2b-8f1e-000000000101",
                                "content": {}
                            }],
                            "timeline": [{
                                "type": "m.room.message",
                                "event_id": ev1_str,
                                "sender": user_str,
                                "origin_server_ts": 1000,
                                "content": { "msgtype": "m.text", "body": "quiet hello" }
                            }]
                        }
                    }
                }))
                .unwrap();
                (200, body)
            } else {
                // Empty Sliding Sync tick with NO changed rooms or dirty targets.
                std::thread::sleep(std::time::Duration::from_millis(60));
                let body = serde_json::to_vec(&json!({
                    "pos": format!("{}", step + 1),
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                    "rooms": {}
                }))
                .unwrap();
                (200, body)
            }
        } else if req.method == "GET" && req.path.contains("/messages?") {
            if fail_srv.swap(false, Ordering::SeqCst) {
                return (503, b"{\"errcode\":\"M_UNKNOWN\"}".to_vec());
            }
            let body = serde_json::to_vec(&json!({
                "chunk": [{
                    "type": "m.room.message",
                    "event_id": ev1_str,
                    "sender": user_str,
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "quiet hello" }
                }]
            }))
            .unwrap();
            (200, body)
        } else {
            (200, b"{}".to_vec())
        }
    })
    .await;

    let tmp = tempfile::tempdir().unwrap();
    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            tmp.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-retry".into()),
            access_token: "tok-retry".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    engine.start_sync().await.unwrap();
    let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(4);
    loop {
        if let Ok(tl) = engine.cached_timeline(room_id, None, 10)
            && tl.iter().any(|m| m.id == ev1)
        {
            break;
        }
        assert!(
            tokio::time::Instant::now() < deadline,
            "transient /messages 503 was not retried on subsequent empty sync ticks"
        );
        tokio::time::sleep(std::time::Duration::from_millis(30)).await;
    }
    engine.stop_sync().await;
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn reconcile_updates_and_clears_chat_preview_on_edit_and_redaction() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_id = RoomId(Uuid::new_v4());
    let room_str = codec.format_room(room_id);
    let actor = ActorId(Uuid::new_v4());
    let user_str = codec.format_user(actor);
    let ev1 = MessageId(Uuid::now_v7());
    let edit_ev = MessageId(Uuid::now_v7());
    let redact_ev = MessageId(Uuid::now_v7());
    let ev1_str = codec.format_event(ev1);
    let edit_ev_str = codec.format_event(edit_ev);
    let redact_ev_str = codec.format_event(redact_ev);

    // Phase: 0 = original, 1 = edited, 2 = redacted
    let phase = Arc::new(AtomicUsize::new(0));
    let phase_srv = phase.clone();
    let sync_step = Arc::new(AtomicUsize::new(0));
    let sync_step_srv = sync_step.clone();

    let (base, _) = spawn_mock(move |req| {
        let cur_phase = phase_srv.load(Ordering::SeqCst);
        if req.path == "/_matrix/client/versions" {
            let body = serde_json::to_vec(&json!({
                "versions": ["v1.11"],
                "unstable_features": { "org.matrix.simplified_msc3575": true }
            }))
            .unwrap();
            (200, body)
        } else if req
            .path
            .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        {
            let step = sync_step_srv.fetch_add(1, Ordering::SeqCst);
            if step == 0 {
                let body = serde_json::to_vec(&json!({
                    "pos": "1",
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                    "rooms": {
                        room_str.clone(): {
                            "name": "Preview Room",
                            "initial": true,
                            "required_state": [{
                                "type": "m.room.create",
                                "state_key": "",
                                "sender": user_str,
                                "origin_server_ts": 1000,
                                "event_id": "$01960f0c-6c2d-7a2b-8f1e-000000000201",
                                "content": {}
                            }],
                            "timeline": [{
                                "type": "m.room.message",
                                "event_id": ev1_str,
                                "sender": user_str,
                                "origin_server_ts": 1000,
                                "content": { "msgtype": "m.text", "body": "secret original" }
                            }]
                        }
                    }
                }))
                .unwrap();
                (200, body)
            } else if cur_phase == 1 && step == 1 {
                let body = serde_json::to_vec(&json!({
                    "pos": "2",
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                    "rooms": {
                        room_str.clone(): {
                            "timeline": [{
                                "type": "m.room.message",
                                "event_id": edit_ev_str,
                                "sender": user_str,
                                "origin_server_ts": 2000,
                                "content": {
                                    "msgtype": "m.text",
                                    "body": "* edited public",
                                    "m.new_content": { "msgtype": "m.text", "body": "edited public" },
                                    "m.relates_to": {
                                        "rel_type": "m.replace",
                                        "event_id": ev1_str
                                    }
                                }
                            }]
                        }
                    }
                }))
                .unwrap();
                (200, body)
            } else if cur_phase == 2 && step >= 2 {
                let rooms_obj = if step == 2 {
                    json!({
                        room_str.clone(): {
                            "timeline": [{
                                "type": "m.room.redaction",
                                "event_id": redact_ev_str,
                                "sender": user_str,
                                "origin_server_ts": 3000,
                                "redacts": ev1_str,
                                "content": {}
                            }]
                        }
                    })
                } else {
                    std::thread::sleep(std::time::Duration::from_millis(50));
                    json!({})
                };
                let body = serde_json::to_vec(&json!({
                    "pos": format!("{}", step + 1),
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                    "rooms": rooms_obj
                }))
                .unwrap();
                (200, body)
            } else {
                std::thread::sleep(std::time::Duration::from_millis(25));
                // Hold step counter until the test advances `phase`.
                sync_step_srv.fetch_sub(1, Ordering::SeqCst);
                let body = serde_json::to_vec(&json!({
                    "pos": format!("hold-{step}"),
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                    "rooms": {}
                }))
                .unwrap();
                (200, body)
            }
        } else if req.method == "GET" && (req.path.contains("/messages?") || req.path.contains("/event/")) {
            let ev_json = match cur_phase {
                0 => json!({
                    "type": "m.room.message",
                    "event_id": ev1_str,
                    "sender": user_str,
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "secret original" }
                }),
                1 => json!({
                    "type": "m.room.message",
                    "event_id": ev1_str,
                    "sender": user_str,
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "secret original" },
                    "unsigned": {
                        "m.relations": {
                            "m.replace": {
                                "type": "m.room.message",
                                "event_id": edit_ev_str,
                                "content": {
                                    "msgtype": "m.text",
                                    "body": "* edited public",
                                    "m.new_content": { "msgtype": "m.text", "body": "edited public" }
                                }
                            }
                        }
                    }
                }),
                _ => json!({
                    "type": "m.room.message",
                    "event_id": ev1_str,
                    "sender": user_str,
                    "origin_server_ts": 1000,
                    "content": {},
                    "unsigned": {
                        "redacted_because": {
                            "type": "m.room.redaction",
                            "event_id": redact_ev_str,
                            "sender": user_str,
                            "origin_server_ts": 3000,
                            "redacts": ev1_str,
                            "content": {}
                        }
                    }
                }),
            };
            let body = if req.path.contains("/messages?") {
                serde_json::to_vec(&json!({ "chunk": [ev_json] })).unwrap()
            } else {
                serde_json::to_vec(&ev_json).unwrap()
            };
            (200, body)
        } else {
            (200, b"{}".to_vec())
        }
    })
    .await;

    let tmp = tempfile::tempdir().unwrap();
    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            tmp.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-prev".into()),
            access_token: "tok-prev".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    engine.start_sync().await.unwrap();

    let wait_preview = |expected: Option<&str>| {
        let engine = &engine;
        let expected = expected.map(str::to_string);
        async move {
            let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(4);
            loop {
                if let Ok(rooms) =
                    engine.cached_conversations(&alkemio_domain::ChatFilter::All, false)
                    && let Some(r) = rooms.iter().find(|r| r.id == room_id)
                    && r.last_message_preview == expected
                {
                    return;
                }
                assert!(
                    tokio::time::Instant::now() < deadline,
                    "timed out waiting for last_message_preview == {expected:?}"
                );
                tokio::time::sleep(std::time::Duration::from_millis(25)).await;
            }
        }
    };

    // Phase 0: initial preview shows "secret original".
    wait_preview(Some("secret original")).await;

    // Phase 1: edit arrives -> preview updates to "edited public".
    phase.store(1, Ordering::SeqCst);
    wait_preview(Some("edited public")).await;

    // Phase 2: redaction arrives -> preview explicitly clears to None.
    phase.store(2, Ordering::SeqCst);
    wait_preview(None).await;

    engine.stop_sync().await;

    // Simulate a restart sync_rooms tick carrying either omitted preview OR the stale pre-redaction
    // event id: redacted preview MUST stay cleared (None).
    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            tmp.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor,
        ),
        1024 * 1024,
    )
    .unwrap();
    let current = acct_store.get_room(room_id).unwrap().unwrap();
    let mut stale_restart_room = current.clone();
    stale_restart_room.last_message_id = Some(ev1);
    stale_restart_room.last_message_preview = Some("secret original".into());
    acct_store.sync_rooms(&[stale_restart_room]).unwrap();
    assert_eq!(
        acct_store
            .get_room(room_id)
            .unwrap()
            .unwrap()
            .last_message_preview,
        None,
        "redacted last message preview must not reappear after restart sync_rooms"
    );

    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn stale_reconcile_cannot_clear_or_overwrite_rejoined_room_membership_generation() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use tokio::sync::Notify;

    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_id = RoomId(Uuid::new_v4());
    let sender = ActorId(Uuid::new_v4());
    let sender_str = codec.format_user(sender);
    let old_ev = MessageId(Uuid::now_v7());
    let new_ev = MessageId(Uuid::now_v7());
    let old_ev_str = codec.format_event(old_ev);
    let new_ev_str = codec.format_event(new_ev);

    let entered_first = Arc::new(Notify::new());
    let release_first = Arc::new(Notify::new());
    let entered_forbidden = Arc::new(Notify::new());
    let release_forbidden = Arc::new(Notify::new());
    let call_num = Arc::new(AtomicUsize::new(0));

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();

    let e1 = entered_first.clone();
    let r1 = release_first.clone();
    let e2 = entered_forbidden.clone();
    let r2 = release_forbidden.clone();
    let cn = call_num.clone();
    let s_str = sender_str.clone();
    let old_s = old_ev_str.clone();
    let new_s = new_ev_str.clone();
    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let e1 = e1.clone();
            let r1 = r1.clone();
            let e2 = e2.clone();
            let r2 = r2.clone();
            let cn = cn.clone();
            let s_str = s_str.clone();
            let old_s = old_s.clone();
            let new_s = new_s.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let _ = socket.read(&mut buf).await;
                let idx = cn.fetch_add(1, Ordering::SeqCst);
                let (status, body) = match idx {
                    0 => {
                        // First pass (gen 1): pause while room leaves and rejoins under gen 2!
                        e1.notify_one();
                        r1.notified().await;
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "chunk": [{
                                    "type": "m.room.message",
                                    "event_id": old_s,
                                    "sender": s_str,
                                    "origin_server_ts": 1000,
                                    "content": { "msgtype": "m.text", "body": "stale-gen1" }
                                }]
                            }))
                            .unwrap(),
                        )
                    }
                    1 => {
                        // Second pass (gen 2): pause and return 403 Forbidden AFTER room leaves & rejoins under gen 3!
                        e2.notify_one();
                        r2.notified().await;
                        (403, b"{\"errcode\":\"M_FORBIDDEN\"}".to_vec())
                    }
                    _ => (
                        200,
                        serde_json::to_vec(&json!({
                            "chunk": [{
                                "type": "m.room.message",
                                "event_id": new_s,
                                "sender": s_str,
                                "origin_server_ts": 2000,
                                "content": { "msgtype": "m.text", "body": "fresh-gen3" }
                            }]
                        }))
                        .unwrap(),
                    ),
                };
                let status_text = if status == 200 { "OK" } else { "Forbidden" };
                let resp = format!(
                    "HTTP/1.1 {status} {status_text}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.write_all(&body).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-rejoin".into()),
            access_token: "tok-rejoin".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            tmp.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor,
        ),
        1024 * 1024,
    )
    .unwrap();
    let room_summary = alkemio_domain::RoomSummary {
        id: room_id,
        matrix_room_id: codec.format_room(room_id),
        kind: alkemio_domain::RoomKind::Group,
        title: "Rejoin Room".into(),
        topic: None,
        avatar_mxc: None,
        avatar_monogram: String::new(),
        avatar_color_index: 0,
        unread_count: 0,
        highlight_count: 0,
        last_message_id: None,
        last_message_preview: None,
        last_message_ts_ms: None,
        typing_actors: vec![],
        typing_names: Vec::new(),
        is_pinned: false,
        is_muted: false,
        is_archived: false,
        is_marked_unread: false,
        draft_text: None,
        peer_presence: None,
        fully_read_event_id: None,
        fully_read_up_to_ts_ms: None,
        peer_read_event_id: None,
        peer_read_up_to_ts_ms: None,
        direct_peer_id: None,
        is_virtual_contributor: false,
        active_call_id: None,
        active_call_participants: vec![],
        active_call_memberships: vec![],
        folder_ids: Vec::new(),
        context: None,
        capabilities: alkemio_domain::RoomCapabilities::default(),
    };
    acct_store
        .sync_rooms(std::slice::from_ref(&room_summary))
        .unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();

    // Pass 1 (gen 1, dirty_rev 1): pause in flight, leave room, rejoin room (gen 2, dirty_rev 1!).
    let eng1 = engine.clone();
    let t1 = tokio::spawn(async move { eng1.reconcile_pending_rooms().await.unwrap() });
    tokio::time::timeout(std::time::Duration::from_secs(3), entered_first.notified())
        .await
        .expect("pass 1 did not reach /messages");
    acct_store.sync_rooms(&[]).unwrap(); // leave deletes room_sync_state!
    acct_store
        .sync_rooms(std::slice::from_ref(&room_summary))
        .unwrap(); // rejoin bumps membership_gen!
    acct_store.mark_rooms_dirty(&[room_id]).unwrap(); // dirty_rev starts at 1 again!
    release_first.notify_one();
    t1.await.unwrap();

    // Stale pass 1 MUST NOT clear gen 2's dirty flag, install old_ev cursor, or write old_ev!
    assert_eq!(acct_store.list_dirty_rooms().unwrap(), vec![room_id]);
    assert_eq!(acct_store.get_last_synced_event_id(room_id).unwrap(), None);
    assert!(
        engine
            .cached_timeline(room_id, None, 10)
            .unwrap()
            .is_empty()
    );

    // Pass 2 (gen 2): pause in flight, leave & rejoin (gen 3), then return 403 Forbidden from gen 2!
    let eng2 = engine.clone();
    let t2 = tokio::spawn(async move { eng2.reconcile_pending_rooms().await.unwrap() });
    tokio::time::timeout(
        std::time::Duration::from_secs(3),
        entered_forbidden.notified(),
    )
    .await
    .expect("pass 2 did not reach /messages");
    acct_store.sync_rooms(&[]).unwrap();
    acct_store
        .sync_rooms(std::slice::from_ref(&room_summary))
        .unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();
    release_forbidden.notify_one();
    t2.await.unwrap();

    // Stale 403 departure cleanup from gen 2 MUST NOT wipe gen 3's dirty flag!
    assert_eq!(acct_store.list_dirty_rooms().unwrap(), vec![room_id]);

    // Pass 3 (gen 3): succeeds cleanly and installs fresh_ev!
    engine.reconcile_pending_rooms().await.unwrap();
    assert!(acct_store.list_dirty_rooms().unwrap().is_empty());
    assert_eq!(
        acct_store.get_last_synced_event_id(room_id).unwrap(),
        Some(new_ev)
    );
    let tl = engine.cached_timeline(room_id, None, 10).unwrap();
    assert_eq!(tl.len(), 1);
    assert_eq!(tl[0].id, new_ev);
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn overlapping_reconcile_pending_rooms_passes_are_serialized() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use tokio::sync::Notify;

    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_id = RoomId(Uuid::new_v4());
    let sender = ActorId(Uuid::new_v4());
    let sender_str = codec.format_user(sender);
    let ev1 = MessageId(Uuid::now_v7());
    let ev1_str = codec.format_event(ev1);

    let entered_pass1 = Arc::new(Notify::new());
    let release_pass1 = Arc::new(Notify::new());
    let inflight = Arc::new(AtomicUsize::new(0));
    let max_inflight = Arc::new(AtomicUsize::new(0));
    let call_num = Arc::new(AtomicUsize::new(0));

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();

    let e1 = entered_pass1.clone();
    let r1 = release_pass1.clone();
    let inf = inflight.clone();
    let max_inf = max_inflight.clone();
    let cn = call_num.clone();
    let s_str = sender_str.clone();
    let ev_s = ev1_str.clone();
    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let e1 = e1.clone();
            let r1 = r1.clone();
            let inf = inf.clone();
            let max_inf = max_inf.clone();
            let cn = cn.clone();
            let s_str = s_str.clone();
            let ev_s = ev_s.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let _ = socket.read(&mut buf).await;
                let active = inf.fetch_add(1, Ordering::SeqCst) + 1;
                max_inf.fetch_max(active, Ordering::SeqCst);
                let idx = cn.fetch_add(1, Ordering::SeqCst);
                let body = if idx == 0 {
                    e1.notify_one();
                    r1.notified().await;
                    serde_json::to_vec(&json!({
                        "chunk": [{
                            "type": "m.room.message",
                            "event_id": ev_s,
                            "sender": s_str,
                            "origin_server_ts": 1000,
                            "content": { "msgtype": "m.text", "body": "before-redaction" }
                        }]
                    }))
                    .unwrap()
                } else {
                    serde_json::to_vec(&json!({
                        "chunk": [{
                            "type": "m.room.message",
                            "event_id": ev_s,
                            "sender": s_str,
                            "origin_server_ts": 1000,
                            "content": {},
                            "unsigned": { "redacted_because": { "type": "m.room.redaction" } }
                        }]
                    }))
                    .unwrap()
                };
                inf.fetch_sub(1, Ordering::SeqCst);
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.write_all(&body).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-serial".into()),
            access_token: "tok-serial".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            tmp.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Group,
            title: "Serial Room".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: None,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();

    // Start pass 1, pause it inside /messages, mark room dirty again for redaction, and start pass 2.
    let eng1 = engine.clone();
    let t1 = tokio::spawn(async move { eng1.reconcile_pending_rooms().await.unwrap() });
    tokio::time::timeout(std::time::Duration::from_secs(3), entered_pass1.notified())
        .await
        .expect("pass 1 did not reach /messages");
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();
    let eng2 = engine.clone();
    let t2 = tokio::spawn(async move { eng2.reconcile_pending_rooms().await.unwrap() });

    // Give pass 2 a chance to run if serialization were missing.
    tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    assert_eq!(
        max_inflight.load(Ordering::SeqCst),
        1,
        "overlapping reconciliation passes must be serialized per engine"
    );

    release_pass1.notify_one();
    t1.await.unwrap();
    t2.await.unwrap();

    // Final cached state MUST be the newer Redacted response from pass 2 (never overwritten by pass 1).
    let tl = engine.cached_timeline(room_id, None, 10).unwrap();
    assert_eq!(tl.len(), 1);
    assert!(matches!(
        tl[0].content,
        alkemio_domain::MessageContent::Redacted
    ));
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn sliding_sync_redaction_clears_preview_immediately_while_reconcile_is_stalled() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_id = RoomId(Uuid::new_v4());
    let room_str = codec.format_room(room_id);
    let actor = ActorId(Uuid::new_v4());
    let user_str = codec.format_user(actor);
    let ev1 = MessageId(Uuid::now_v7());
    let redact_ev = MessageId(Uuid::now_v7());
    let ev1_str = codec.format_event(ev1);
    let redact_ev_str = codec.format_event(redact_ev);

    let sync_step = Arc::new(AtomicUsize::new(0));
    let sync_step_srv = sync_step.clone();
    let deliver_redaction = Arc::new(AtomicBool::new(false));
    let deliver_redaction_srv = deliver_redaction.clone();

    let (base, _) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            let body = serde_json::to_vec(&json!({
                "versions": ["v1.11"],
                "unstable_features": { "org.matrix.simplified_msc3575": true }
            }))
            .unwrap();
            (200, body)
        } else if req
            .path
            .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        {
            let step = sync_step_srv.fetch_add(1, Ordering::SeqCst);
            if step == 0 {
                let body = serde_json::to_vec(&json!({
                    "pos": "1",
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                    "rooms": {
                        room_str.clone(): {
                            "name": "Stalled Redact Room",
                            "initial": true,
                            "required_state": [{
                                "type": "m.room.create",
                                "state_key": "",
                                "sender": user_str,
                                "origin_server_ts": 1000,
                                "event_id": "$01960f0c-6c2d-7a2b-8f1e-000000000301",
                                "content": {}
                            }],
                            "timeline": [{
                                "type": "m.room.message",
                                "event_id": ev1_str,
                                "sender": user_str,
                                "origin_server_ts": 1000,
                                "content": { "msgtype": "m.text", "body": "sensitive secret" }
                            }]
                        }
                    }
                }))
                .unwrap();
                (200, body)
            } else if deliver_redaction_srv.swap(false, Ordering::SeqCst) {
                let body = serde_json::to_vec(&json!({
                    "pos": format!("{}", step + 1),
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                    "rooms": {
                        room_str.clone(): {
                            "timeline": [{
                                "type": "m.room.redaction",
                                "event_id": redact_ev_str,
                                "sender": user_str,
                                "origin_server_ts": 2000,
                                "redacts": ev1_str,
                                "content": {}
                            }]
                        }
                    }
                }))
                .unwrap();
                (200, body)
            } else {
                std::thread::sleep(std::time::Duration::from_millis(30));
                let body = serde_json::to_vec(&json!({
                    "pos": format!("{}", step + 1),
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                    "rooms": {}
                }))
                .unwrap();
                (200, body)
            }
        } else if req.method == "GET" && (req.path.contains("/messages?") || req.path.contains("/event/")) {
            // Reconciliation is permanently failing with 503!
            (503, b"{\"errcode\":\"M_UNKNOWN\"}".to_vec())
        } else {
            (200, b"{}".to_vec())
        }
    })
    .await;

    let tmp = tempfile::tempdir().unwrap();
    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            tmp.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-stalled-redact".into()),
            access_token: "tok-stalled-redact".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    engine.start_sync().await.unwrap();

    // First verify initial preview appears on batch 1 while /messages is returning 503.
    let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(3);
    loop {
        if let Ok(rooms) = engine.cached_conversations(&alkemio_domain::ChatFilter::All, false)
            && let Some(r) = rooms.iter().find(|r| r.id == room_id)
            && r.last_message_preview.as_deref() == Some("sensitive secret")
        {
            break;
        }
        assert!(tokio::time::Instant::now() < deadline);
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }

    // Now deliver m.room.redaction via Sliding Sync while /messages & /event STILL return 503:
    // persisted chat preview MUST clear immediately to None!
    deliver_redaction.store(true, Ordering::SeqCst);
    let deadline2 = tokio::time::Instant::now() + std::time::Duration::from_secs(3);
    loop {
        if let Ok(rooms) = engine.cached_conversations(&alkemio_domain::ChatFilter::All, false)
            && let Some(r) = rooms.iter().find(|r| r.id == room_id)
            && r.last_message_preview.is_none()
        {
            break;
        }
        assert!(
            tokio::time::Instant::now() < deadline2,
            "redacted preview remained visible while /messages reconciliation was returning 503"
        );
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }

    engine.stop_sync().await;
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn pre_redaction_messages_response_cannot_restore_redacted_preview_or_body() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use tokio::sync::Notify;

    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_id = RoomId(Uuid::new_v4());
    let sender = ActorId(Uuid::new_v4());
    let sender_str = codec.format_user(sender);
    let ev1 = MessageId(Uuid::now_v7());
    let ev1_str = codec.format_event(ev1);

    let entered = Arc::new(Notify::new());
    let release = Arc::new(Notify::new());
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();

    let entered_srv = entered.clone();
    let release_srv = release.clone();
    let sender_srv = sender_str.clone();
    let ev1_srv = ev1_str.clone();
    tokio::spawn(async move {
        if let Ok((mut socket, _)) = listener.accept().await {
            let mut buf = vec![0u8; 4096];
            let _ = socket.read(&mut buf).await;
            entered_srv.notify_one();
            release_srv.notified().await;
            // Pre-redaction response still containing deleted text!
            let body = serde_json::to_vec(&json!({
                "chunk": [{
                    "type": "m.room.message",
                    "event_id": ev1_srv,
                    "sender": sender_srv,
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "top secret" }
                }]
            }))
            .unwrap();
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            let _ = socket.write_all(resp.as_bytes()).await;
            let _ = socket.write_all(&body).await;
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-tomb".into()),
            access_token: "tok-tomb".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            tmp.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Group,
            title: "Tombstone Room".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: Some(ev1),
            last_message_preview: Some("top secret".into()),
            last_message_ts_ms: Some(1000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();

    let eng_bg = engine.clone();
    let rec_task = tokio::spawn(async move { eng_bg.reconcile_pending_rooms().await.unwrap() });
    tokio::time::timeout(std::time::Duration::from_secs(3), entered.notified())
        .await
        .expect("reconcile did not reach /messages");

    // Sliding Sync delivers redaction while pre-redaction /messages is still in flight.
    acct_store.record_redactions(&[(room_id, ev1)]).unwrap();
    assert_eq!(
        acct_store
            .get_room(room_id)
            .unwrap()
            .unwrap()
            .last_message_preview,
        None
    );

    // Release pre-redaction /messages response -> MUST NOT restore "top secret" in timeline or preview!
    release.notify_one();
    rec_task.await.unwrap();

    let room = acct_store.get_room(room_id).unwrap().unwrap();
    assert_eq!(room.last_message_preview, None);
    let tl = engine.cached_timeline(room_id, None, 10).unwrap();
    assert_eq!(tl.len(), 1);
    assert!(matches!(
        tl[0].content,
        alkemio_domain::MessageContent::Redacted
    ));
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn late_forbidden_cannot_erase_newer_dirty_target_in_same_membership_generation() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use tokio::sync::Notify;

    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_id = RoomId(Uuid::new_v4());
    let newer_target = MessageId(Uuid::now_v7());

    let entered = Arc::new(Notify::new());
    let release = Arc::new(Notify::new());
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();

    let entered_srv = entered.clone();
    let release_srv = release.clone();
    tokio::spawn(async move {
        if let Ok((mut socket, _)) = listener.accept().await {
            let mut buf = vec![0u8; 4096];
            let _ = socket.read(&mut buf).await;
            entered_srv.notify_one();
            release_srv.notified().await;
            let body = b"{\"errcode\":\"M_FORBIDDEN\"}";
            let resp = format!(
                "HTTP/1.1 403 Forbidden\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            let _ = socket.write_all(resp.as_bytes()).await;
            let _ = socket.write_all(body).await;
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-403rev".into()),
            access_token: "tok-403rev".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            tmp.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Group,
            title: "Same Gen 403".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: None,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();

    let eng_bg = engine.clone();
    let rec_task = tokio::spawn(async move { eng_bg.reconcile_pending_rooms().await.unwrap() });
    tokio::time::timeout(std::time::Duration::from_secs(3), entered.notified())
        .await
        .expect("reconcile did not reach /messages");

    // Queue newer dirty target in the SAME membership generation while rev 1 is in flight.
    acct_store
        .mark_dirty_targets(&[(room_id, newer_target)])
        .unwrap();
    release.notify_one();
    rec_task.await.unwrap();

    assert_eq!(acct_store.list_dirty_rooms().unwrap(), vec![room_id]);
    assert_eq!(
        acct_store.list_dirty_targets(room_id).unwrap(),
        vec![newer_target]
    );
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn manual_reconcile_cancels_on_same_actor_relogin_and_cannot_commit_stale_data() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use tokio::sync::Notify;

    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_id = RoomId(Uuid::new_v4());
    let actor = ActorId(Uuid::new_v4());
    let sender_str = codec.format_user(actor);
    let ev1 = MessageId(Uuid::now_v7());
    let ev1_str = codec.format_event(ev1);

    let entered_old = Arc::new(Notify::new());
    let release_old = Arc::new(Notify::new());
    let call_num = Arc::new(AtomicUsize::new(0));

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();

    let e_old = entered_old.clone();
    let r_old = release_old.clone();
    let cn = call_num.clone();
    let s_str = sender_str.clone();
    let ev_s = ev1_str.clone();
    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let e_old = e_old.clone();
            let r_old = r_old.clone();
            let cn = cn.clone();
            let s_str = s_str.clone();
            let ev_s = ev_s.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let _ = socket.read(&mut buf).await;
                let idx = cn.fetch_add(1, Ordering::SeqCst);
                let body = if idx == 0 {
                    e_old.notify_one();
                    r_old.notified().await;
                    serde_json::to_vec(&json!({
                        "chunk": [{
                            "type": "m.room.message",
                            "event_id": ev_s,
                            "sender": s_str,
                            "origin_server_ts": 1000,
                            "content": { "msgtype": "m.text", "body": "stale-runtime-1" }
                        }]
                    }))
                    .unwrap()
                } else {
                    serde_json::to_vec(&json!({
                        "chunk": [{
                            "type": "m.room.message",
                            "event_id": ev_s,
                            "sender": s_str,
                            "origin_server_ts": 1000,
                            "content": { "msgtype": "m.text", "body": "fresh-runtime-2" }
                        }]
                    }))
                    .unwrap()
                };
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.write_all(&body).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let make_session = |dev: &str| AuthSession {
        homeserver_url: base.clone(),
        graphql_url: base.join("/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: actor,
        matrix_user_id: codec.format_user(actor),
        device_id: DeviceId(dev.into()),
        access_token: format!("tok-{dev}"),
        refresh_token: None,
        expires_at_unix_secs: None,
    };
    engine
        .login_with_session(make_session("dev-1"))
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            tmp.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Group,
            title: "Relogin Room".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: None,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();

    // Start manual reconcile on runtime 1 and pause it inside /messages.
    let eng1 = engine.clone();
    let old_rec = tokio::spawn(async move { eng1.reconcile_pending_rooms().await });
    tokio::time::timeout(std::time::Duration::from_secs(3), entered_old.notified())
        .await
        .expect("runtime 1 reconcile did not reach /messages");

    // Re-sign-in as the SAME actor -> displaces runtime 1, cancelling `old_rec` immediately!
    engine
        .login_with_session(make_session("dev-2"))
        .await
        .unwrap();
    let old_res = tokio::time::timeout(std::time::Duration::from_secs(3), old_rec)
        .await
        .expect("displaced manual reconcile did not cancel promptly")
        .unwrap();
    assert!(matches!(old_res, Err(DomainError::Unavailable(_))));

    // Runtime 2 reconciles cleanly and persists "fresh-runtime-2".
    engine.reconcile_pending_rooms().await.unwrap();
    release_old.notify_one();
    tokio::time::sleep(std::time::Duration::from_millis(30)).await;

    let tl = engine.cached_timeline(room_id, None, 10).unwrap();
    assert_eq!(tl.len(), 1);
    match &tl[0].content {
        alkemio_domain::MessageContent::Text(b) => assert_eq!(b.plain, "fresh-runtime-2"),
        other => panic!("expected fresh-runtime-2, got {other:?}"),
    }
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn redaction_tombstones_govern_upsert_room_history_apis_and_timeline_events() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_id = RoomId(Uuid::new_v4());
    let room_str = codec.format_room(room_id);
    let actor = ActorId(Uuid::new_v4());
    let user_str = codec.format_user(actor);
    let ev1 = MessageId(Uuid::now_v7());
    let redact_ev = MessageId(Uuid::now_v7());
    let ev1_str = codec.format_event(ev1);
    let redact_ev_str = codec.format_event(redact_ev);

    let sync_step = Arc::new(AtomicUsize::new(0));
    let sync_step_srv = sync_step.clone();
    let deliver_redaction = Arc::new(AtomicBool::new(false));
    let deliver_redaction_srv = deliver_redaction.clone();
    let fail_messages = Arc::new(AtomicBool::new(true));
    let fail_messages_srv = fail_messages.clone();

    let (base, _) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            let body = serde_json::to_vec(&json!({
                "versions": ["v1.11"],
                "unstable_features": { "org.matrix.simplified_msc3575": true }
            }))
            .unwrap();
            (200, body)
        } else if req
            .path
            .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        {
            let step = sync_step_srv.fetch_add(1, Ordering::SeqCst);
            if step == 0 {
                let body = serde_json::to_vec(&json!({
                    "pos": "1",
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                    "rooms": {
                        room_str.clone(): {
                            "name": "Tombstone Full Room",
                            "initial": true,
                            "required_state": [{
                                "type": "m.room.create",
                                "state_key": "",
                                "sender": user_str,
                                "origin_server_ts": 1000,
                                "event_id": "$01960f0c-6c2d-7a2b-8f1e-000000000401",
                                "content": {}
                            }],
                            "timeline": [{
                                "type": "m.room.message",
                                "event_id": ev1_str,
                                "sender": user_str,
                                "origin_server_ts": 1000,
                                "content": { "msgtype": "m.text", "body": "classified" }
                            }]
                        }
                    }
                }))
                .unwrap();
                (200, body)
            } else if deliver_redaction_srv.swap(false, Ordering::SeqCst) {
                let body = serde_json::to_vec(&json!({
                    "pos": format!("{}", step + 1),
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                    "rooms": {
                        room_str.clone(): {
                            "timeline": [{
                                "type": "m.room.redaction",
                                "event_id": redact_ev_str,
                                "sender": user_str,
                                "origin_server_ts": 2000,
                                "redacts": ev1_str,
                                "content": {}
                            }]
                        }
                    }
                }))
                .unwrap();
                (200, body)
            } else {
                std::thread::sleep(std::time::Duration::from_millis(30));
                let body = serde_json::to_vec(&json!({
                    "pos": format!("{}", step + 1),
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 1 } },
                    "rooms": {}
                }))
                .unwrap();
                (200, body)
            }
        } else if req.method == "GET" && req.path.contains("/messages?") {
            if fail_messages_srv.load(Ordering::SeqCst) {
                return (503, b"{\"errcode\":\"M_UNKNOWN\"}".to_vec());
            }
            // Stale pre-redaction history page still containing "classified"!
            let body = serde_json::to_vec(&json!({
                "chunk": [{
                    "type": "m.room.message",
                    "event_id": ev1_str,
                    "sender": user_str,
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "classified" }
                }]
            }))
            .unwrap();
            (200, body)
        } else if req.method == "GET"
            && (req.path.contains("/relations/") || req.path.contains("/threads"))
        {
            let body = serde_json::to_vec(&json!({
                "chunk": [{
                    "type": "m.room.message",
                    "event_id": ev1_str,
                    "sender": user_str,
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "classified" }
                }]
            }))
            .unwrap();
            (200, body)
        } else {
            (200, b"{}".to_vec())
        }
    })
    .await;

    let tmp = tempfile::tempdir().unwrap();
    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            tmp.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-tomb-full".into()),
            access_token: "tok-tomb-full".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            tmp.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor,
        ),
        1024 * 1024,
    )
    .unwrap();

    // Seed cached timeline message before redaction arrives while /messages returns 503.
    acct_store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: ev1,
            matrix_event_id: codec.format_event(ev1),
            room_id,
            sender_id: actor,
            sender_name: None,
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 1000,
            content: alkemio_domain::MessageContent::Text(alkemio_domain::MessageBody {
                plain: "classified".into(),
                html: None,
                mentions: alkemio_domain::Mentions::default(),
            }),
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: Vec::new(),
            send_state: alkemio_domain::SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();

    let mut events = engine.subscribe();
    engine.start_sync().await.unwrap();

    // Wait for batch-1 room summary with preview "classified".
    let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(3);
    loop {
        if let Ok(rooms) = engine.cached_conversations(&alkemio_domain::ChatFilter::All, false)
            && let Some(r) = rooms.iter().find(|r| r.id == room_id)
            && r.last_message_preview.as_deref() == Some("classified")
        {
            break;
        }
        assert!(tokio::time::Instant::now() < deadline);
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }

    // Capture a stale summary BEFORE redaction (simulating concurrent pin/archive read).
    let mut stale_pinned = acct_store.get_room(room_id).unwrap().unwrap();
    stale_pinned.is_pinned = true;

    // Drain prior events, then deliver Sliding Sync redaction while /messages returns 503:
    // MUST emit TimelineUpdated { room_id } AND coerce cached message to Redacted immediately!
    while events.try_recv().is_ok() {}
    deliver_redaction.store(true, Ordering::SeqCst);

    let tl_event = tokio::time::timeout(std::time::Duration::from_secs(3), async {
        loop {
            if let Ok(alkemio_core::CoreEvent::TimelineUpdated { room_id: rid }) =
                events.recv().await
                && rid == room_id
            {
                return;
            }
        }
    })
    .await;
    assert!(
        tl_event.is_ok(),
        "Sliding Sync redaction must emit TimelineUpdated for mutated cached message even while /messages fails"
    );
    let cached = engine.cached_timeline(room_id, None, 10).unwrap();
    assert!(matches!(
        cached[0].content,
        alkemio_domain::MessageContent::Redacted
    ));

    // Finding 1: Stale upsert_room (pin/archive) MUST NOT restore deleted preview.
    acct_store.upsert_room(&stale_pinned).unwrap();
    let after_pin = acct_store.get_room(room_id).unwrap().unwrap();
    assert!(after_pin.is_pinned);
    assert_eq!(after_pin.last_message_preview, None);

    // Finding 3: History / thread APIs MUST return tombstone-sanitized Redacted items even
    // when server serves a stale pre-redaction payload.
    engine.stop_sync().await;
    fail_messages.store(false, Ordering::SeqCst);
    let hist = engine.fetch_room_history(room_id, None, 10).await.unwrap();
    assert!(matches!(
        hist.items[0].content,
        alkemio_domain::MessageContent::Redacted
    ));
    let replies = engine
        .fetch_thread_replies(room_id, ev1, None, 10)
        .await
        .unwrap();
    assert!(matches!(
        replies.items[0].content,
        alkemio_domain::MessageContent::Redacted
    ));
    let threads = engine.fetch_room_threads(room_id, None, 10).await.unwrap();
    assert!(matches!(
        threads.items[0].content,
        alkemio_domain::MessageContent::Redacted
    ));

    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn history_first_redaction_clears_preview_and_preserves_thread_root() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_id = RoomId(Uuid::new_v4());
    let actor = ActorId(Uuid::new_v4());
    let user_str = codec.format_user(actor);
    let root_ev = MessageId(Uuid::now_v7());
    let reply_ev = MessageId(Uuid::now_v7());
    let cold_unresolved_ev = MessageId(Uuid::now_v7());
    let cold_redacted_thread_root = MessageId(Uuid::now_v7());
    let surviving_reply = MessageId(Uuid::now_v7());
    let root_str = codec.format_event(root_ev);
    let reply_str = codec.format_event(reply_ev);
    let cold_unresolved_str = codec.format_event(cold_unresolved_ev);
    let cold_root_str = codec.format_event(cold_redacted_thread_root);
    let surviving_reply_str = codec.format_event(surviving_reply);

    let (base, _) = spawn_mock(move |req| {
        if req.method == "GET" && req.path.contains("/messages?") {
            // Room history returns:
            // 1. cold_redacted_thread_root: cold redacted root WITH thread summary (must stay in main timeline!),
            // 2. cold_unresolved_ev: cold wire-redacted event with NO thread summary (must stay out!),
            // 3. reply_ev: previously cached thread reply now redacted (server-go strips m.relates_to),
            // 4. root_ev: previously cached root message now redacted.
            let body = serde_json::to_vec(&json!({
                "chunk": [
                    {
                        "type": "m.room.message",
                        "event_id": cold_root_str,
                        "sender": user_str,
                        "origin_server_ts": 4000,
                        "content": {},
                        "unsigned": {
                            "redacted_because": { "type": "m.room.redaction" },
                            "m.relations": {
                                "m.thread": {
                                    "count": 1,
                                    "current_user_participated": true,
                                    "latest_event": {
                                        "event_id": surviving_reply_str,
                                        "origin_server_ts": 4500
                                    }
                                }
                            }
                        }
                    },
                    {
                        "type": "m.room.message",
                        "event_id": cold_unresolved_str,
                        "sender": user_str,
                        "origin_server_ts": 3000,
                        "content": {},
                        "unsigned": { "redacted_because": { "type": "m.room.redaction" } }
                    },
                    {
                        "type": "m.room.message",
                        "event_id": reply_str,
                        "sender": user_str,
                        "origin_server_ts": 2000,
                        "content": {},
                        "unsigned": { "redacted_because": { "type": "m.room.redaction" } }
                    },
                    {
                        "type": "m.room.message",
                        "event_id": root_str,
                        "sender": user_str,
                        "origin_server_ts": 1000,
                        "content": {},
                        "unsigned": { "redacted_because": { "type": "m.room.redaction" } }
                    }
                ]
            }))
            .unwrap();
            (200, body)
        } else {
            (200, b"{}".to_vec())
        }
    })
    .await;

    let tmp = tempfile::tempdir().unwrap();
    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            tmp.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-hist-red".into()),
            access_token: "tok-hist-red".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            tmp.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor,
        ),
        1024 * 1024,
    )
    .unwrap();

    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Group,
            title: "Thread Redact Room".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: Some(cold_unresolved_ev),
            last_message_preview: Some("stale cold preview".into()),
            last_message_ts_ms: Some(3000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();

    // Seed known cached root AND known cached thread reply BEFORE redaction.
    acct_store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: root_ev,
            matrix_event_id: codec.format_event(root_ev),
            room_id,
            sender_id: actor,
            sender_name: None,
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 1000,
            content: alkemio_domain::MessageContent::Text(alkemio_domain::MessageBody {
                plain: "root message".into(),
                html: None,
                mentions: alkemio_domain::Mentions::default(),
            }),
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: Vec::new(),
            send_state: alkemio_domain::SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();
    acct_store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: reply_ev,
            matrix_event_id: codec.format_event(reply_ev),
            room_id,
            sender_id: actor,
            sender_name: None,
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 2000,
            content: alkemio_domain::MessageContent::Text(alkemio_domain::MessageBody {
                plain: "thread reply".into(),
                html: None,
                mentions: alkemio_domain::Mentions::default(),
            }),
            is_edited: false,
            reply_to: None,
            thread_root_id: Some(root_ev),
            thread_summary: None,
            reactions: Vec::new(),
            send_state: alkemio_domain::SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();

    let mut events = engine.subscribe();

    // 1. History-first fetch via `/messages` discovers all four redacted events.
    let hist = engine.fetch_room_history(room_id, None, 10).await.unwrap();
    // Returned page MUST contain ONLY the main-timeline roots (`root_ev` + `cold_redacted_thread_root`):
    // - `reply_ev` (cached thread reply) is excluded from main history page,
    // - `cold_unresolved_ev` (cold redacted event with NO thread summary) is excluded,
    // - `cold_redacted_thread_root` (cold redacted root WITH thread summary) is KEPT so replies remain reachable!
    assert_eq!(hist.items.len(), 2);
    assert_eq!(hist.items[0].id, root_ev);
    assert!(matches!(
        hist.items[0].content,
        alkemio_domain::MessageContent::Redacted
    ));
    assert_eq!(hist.items[1].id, cold_redacted_thread_root);
    assert!(matches!(
        hist.items[1].content,
        alkemio_domain::MessageContent::Redacted
    ));
    assert_eq!(
        hist.items[1].thread_summary.as_ref().map(|s| s.reply_count),
        Some(1)
    );

    // Preview matching cold redacted event MUST STILL be cleared & RoomsUpdated emitted!
    assert_eq!(
        acct_store
            .get_room(room_id)
            .unwrap()
            .unwrap()
            .last_message_preview,
        None
    );
    let mut saw_rooms_updated = false;
    while let Ok(ev) = events.try_recv() {
        if let alkemio_core::CoreEvent::RoomsUpdated(rooms) = ev
            && rooms
                .iter()
                .any(|r| r.id == room_id && r.last_message_preview.is_none())
        {
            saw_rooms_updated = true;
        }
    }
    assert!(
        saw_rooms_updated,
        "fetch_room_history must emit RoomsUpdated when a history-first redaction clears a preview"
    );

    // 2. Main cached timeline has ONLY `root_ev` + `cold_redacted_thread_root`
    //    (neither `reply_ev` nor `cold_unresolved_ev`)!
    let main_tl = engine.cached_timeline(room_id, None, 10).unwrap();
    assert_eq!(main_tl.len(), 2);
    assert_eq!(main_tl[0].id, root_ev);
    assert_eq!(main_tl[1].id, cold_redacted_thread_root);
    let thread_tl = engine.cached_thread(room_id, root_ev, 20).unwrap();
    assert!(thread_tl.iter().any(|m| m.id == reply_ev
        && m.thread_root_id == Some(root_ev)
        && matches!(m.content, alkemio_domain::MessageContent::Redacted)));

    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn toggle_reaction_works_against_server_go_key_count_aggregates_and_cross_client_reactions() {
    let dir = tempfile::tempdir().unwrap();
    let actor = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let target_id = MessageId(Uuid::new_v4());
    let web_rxn_id = MessageId(Uuid::new_v4());
    let app_rxn_id = MessageId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();

    // Live server-side reaction rows for `target_id`: starts with a reaction placed from
    // `client-web` (so local SQLite `room_my_reactions` knows nothing about it yet!).
    let live_reactions: Arc<Mutex<Vec<(String, MessageId)>>> =
        Arc::new(Mutex::new(vec![("👍".to_string(), web_rxn_id)]));
    let live_reactions_srv = live_reactions.clone();
    let codec_srv = codec.clone();

    let encoded_room: String =
        url::form_urlencoded::byte_serialize(codec.format_room(room_id).as_bytes()).collect();
    let encoded_target: String =
        url::form_urlencoded::byte_serialize(codec.format_event(target_id).as_bytes()).collect();
    let relations_path = format!(
        "/_matrix/client/v1/rooms/{encoded_room}/relations/{encoded_target}/m.annotation/m.reaction?dir=f&limit=100"
    );
    let event_path = format!("/_matrix/client/v3/rooms/{encoded_room}/event/{encoded_target}");
    let send_rxn_prefix = format!("/_matrix/client/v3/rooms/{encoded_room}/send/m.reaction/");
    let redact_prefix = format!("/_matrix/client/v3/rooms/{encoded_room}/redact/");

    let (base, _recorded) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                serde_json::to_vec(&json!({
                    "versions": ["v1.11"],
                    "unstable_features": { "org.matrix.simplified_msc3575": true }
                }))
                .unwrap(),
            );
        }
        if req
            .path
            .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        {
            return (
                200,
                serde_json::to_vec(&json!({
                    "pos": "1",
                    "lists": {
                        "direct_messages": { "count": 0 },
                        "group_conversations": { "count": 0 }
                    },
                    "rooms": {}
                }))
                .unwrap(),
            );
        }
        if req.method == "GET" && req.path == relations_path {
            let chunk: Vec<serde_json::Value> = live_reactions_srv
                .lock()
                .unwrap()
                .iter()
                .map(|(k, id)| {
                    json!({
                        "type": "m.reaction",
                        "event_id": codec_srv.format_event(*id),
                        "sender": codec_srv.format_user(actor),
                        "origin_server_ts": 2000,
                        "content": {
                            "m.relates_to": {
                                "rel_type": "m.annotation",
                                "event_id": codec_srv.format_event(target_id),
                                "key": k
                            }
                        }
                    })
                })
                .collect();
            return (200, serde_json::to_vec(&json!({ "chunk": chunk })).unwrap());
        }
        if req.method == "PUT" && req.path.starts_with(&send_rxn_prefix) {
            let body: serde_json::Value = serde_json::from_str(&req.body).unwrap();
            let key = body["m.relates_to"]["key"].as_str().unwrap().to_string();
            live_reactions_srv.lock().unwrap().push((key, app_rxn_id));
            return (
                200,
                serde_json::to_vec(&json!({ "event_id": codec_srv.format_event(app_rxn_id) }))
                    .unwrap(),
            );
        }
        if req.method == "PUT" && req.path.starts_with(&redact_prefix) {
            let rest = &req.path[redact_prefix.len()..];
            let encoded_id = rest.split('/').next().unwrap_or("");
            let decoded_id = url::form_urlencoded::parse(format!("x={encoded_id}").as_bytes())
                .next()
                .map(|(_, v)| v.into_owned())
                .unwrap_or_default();
            if let Ok(parsed) = codec_srv.parse_event(&decoded_id) {
                live_reactions_srv
                    .lock()
                    .unwrap()
                    .retain(|(_, id)| *id != parsed);
            }
            return (
                200,
                serde_json::to_vec(
                    &json!({ "event_id": codec_srv.format_event(MessageId(Uuid::new_v4())) }),
                )
                .unwrap(),
            );
        }
        if req.method == "GET" && req.path == event_path {
            // Exact `alkem-io/server-go` aggregate shape: ONLY `{type, key, count}` — NO `sender`, NO `event_id`!
            let mut counts: std::collections::BTreeMap<String, usize> =
                std::collections::BTreeMap::new();
            for (k, _) in live_reactions_srv.lock().unwrap().iter() {
                *counts.entry(k.clone()).or_default() += 1;
            }
            let agg: Vec<serde_json::Value> = counts
                .into_iter()
                .map(|(k, c)| json!({ "type": "m.reaction", "key": k, "count": c }))
                .collect();
            return (
                200,
                serde_json::to_vec(&json!({
                    "type": "m.room.message",
                    "event_id": codec_srv.format_event(target_id),
                    "sender": codec_srv.format_user(actor),
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "react to me" },
                    "unsigned": {
                        "m.relations": {
                            "m.annotation": { "chunk": agg }
                        }
                    }
                }))
                .unwrap(),
            );
        }
        (200, b"{}".to_vec())
    })
    .await;

    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-rxn-toggle".into()),
            access_token: "tok-rxn-toggle".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    // Seed cached message with the server-go aggregate (`reacted_by_me: false`, `my_reaction_event_id: None`).
    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: target_id,
            matrix_event_id: codec.format_event(target_id),
            room_id,
            sender_id: actor,
            sender_name: Some("Alice".into()),
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 1000,
            content: alkemio_domain::MessageContent::Text(alkemio_domain::MessageBody {
                plain: "react to me".into(),
                html: None,
                mentions: alkemio_domain::Mentions::default(),
            }),
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![alkemio_domain::ReactionGroup {
                key: "👍".into(),
                count: 1,
                reacted_by_me: false,
                my_reaction_event_id: None,
                preview_senders: Vec::new(),
            }],
            send_state: alkemio_domain::SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();

    // 1. Toggle `👍` placed on `client-web`: MUST detect & redact `web_rxn_id` (returns `false`), never duplicate!
    let added = engine
        .toggle_reaction(room_id, target_id, "👍")
        .await
        .unwrap();
    assert!(
        !added,
        "cross-client 👍 reaction must be removed, not duplicated"
    );
    let tl1 = engine.cached_timeline(room_id, None, 10).unwrap();
    assert!(tl1[0].reactions.is_empty());

    // 2. Toggle `🔥` on: sends reaction, refreshes `/event` with `{key, count}` only, AND hydrates `reacted_by_me = true`!
    let added2 = engine
        .toggle_reaction(room_id, target_id, "🔥")
        .await
        .unwrap();
    assert!(added2, "new 🔥 reaction must be added");
    let tl2 = engine.cached_timeline(room_id, None, 10).unwrap();
    assert_eq!(tl2[0].reactions.len(), 1);
    assert_eq!(tl2[0].reactions[0].key, "🔥");
    assert_eq!(tl2[0].reactions[0].count, 1);
    assert!(tl2[0].reactions[0].reacted_by_me);
    assert_eq!(tl2[0].reactions[0].my_reaction_event_id, Some(app_rxn_id));

    // 3. Toggle `🔥` off: redacts `app_rxn_id` and returns `false`.
    let added3 = engine
        .toggle_reaction(room_id, target_id, "🔥")
        .await
        .unwrap();
    assert!(
        !added3,
        "existing 🔥 reaction must be removed on second toggle"
    );
    let tl3 = engine.cached_timeline(room_id, None, 10).unwrap();
    assert!(tl3[0].reactions.is_empty());

    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn concurrent_toggle_reaction_serializes_add_then_remove_without_duplicate_error() {
    let dir = tempfile::tempdir().unwrap();
    let actor = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let target_id = MessageId(Uuid::new_v4());
    let rxn_id = MessageId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();

    let live_reactions: Arc<Mutex<Vec<(String, MessageId)>>> = Arc::new(Mutex::new(Vec::new()));
    let live_reactions_srv = live_reactions.clone();
    let relations_calls = Arc::new(AtomicUsize::new(0));
    let relations_calls_srv = relations_calls.clone();
    let codec_srv = codec.clone();

    let encoded_room: String =
        url::form_urlencoded::byte_serialize(codec.format_room(room_id).as_bytes()).collect();
    let encoded_target: String =
        url::form_urlencoded::byte_serialize(codec.format_event(target_id).as_bytes()).collect();
    let relations_path = format!(
        "/_matrix/client/v1/rooms/{encoded_room}/relations/{encoded_target}/m.annotation/m.reaction?dir=f&limit=100"
    );
    let event_path = format!("/_matrix/client/v3/rooms/{encoded_room}/event/{encoded_target}");
    let send_rxn_prefix = format!("/_matrix/client/v3/rooms/{encoded_room}/send/m.reaction/");
    let redact_prefix = format!("/_matrix/client/v3/rooms/{encoded_room}/redact/");

    let (base, _recorded) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                serde_json::to_vec(&json!({
                    "versions": ["v1.11"],
                    "unstable_features": { "org.matrix.simplified_msc3575": true }
                }))
                .unwrap(),
            );
        }
        if req
            .path
            .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        {
            return (
                200,
                serde_json::to_vec(&json!({
                    "pos": "1",
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 0 } },
                    "rooms": {}
                }))
                .unwrap(),
            );
        }
        if req.method == "GET" && req.path == relations_path {
            if relations_calls_srv.fetch_add(1, Ordering::SeqCst) == 0 {
                // Slow first read so an unserialized second click would definitely race here!
                std::thread::sleep(std::time::Duration::from_millis(60));
            }
            let chunk: Vec<serde_json::Value> = live_reactions_srv
                .lock()
                .unwrap()
                .iter()
                .map(|(k, id)| {
                    json!({
                        "type": "m.reaction",
                        "event_id": codec_srv.format_event(*id),
                        "sender": codec_srv.format_user(actor),
                        "origin_server_ts": 2000,
                        "content": {
                            "m.relates_to": {
                                "rel_type": "m.annotation",
                                "event_id": codec_srv.format_event(target_id),
                                "key": k
                            }
                        }
                    })
                })
                .collect();
            return (200, serde_json::to_vec(&json!({ "chunk": chunk })).unwrap());
        }
        if req.method == "PUT" && req.path.starts_with(&send_rxn_prefix) {
            let body: serde_json::Value = serde_json::from_str(&req.body).unwrap();
            let key = body["m.relates_to"]["key"].as_str().unwrap().to_string();
            let mut guard = live_reactions_srv.lock().unwrap();
            if guard.iter().any(|(k, _)| k == &key) {
                // Mirror `server-go`'s duplicate reaction rejection!
                return (
                    400,
                    b"{\"errcode\":\"M_UNKNOWN\",\"error\":\"duplicate reaction\"}".to_vec(),
                );
            }
            guard.push((key, rxn_id));
            return (
                200,
                serde_json::to_vec(&json!({ "event_id": codec_srv.format_event(rxn_id) })).unwrap(),
            );
        }
        if req.method == "PUT" && req.path.starts_with(&redact_prefix) {
            live_reactions_srv.lock().unwrap().clear();
            return (
                200,
                serde_json::to_vec(&json!({ "event_id": codec_srv.format_event(MessageId(Uuid::new_v4())) }))
                    .unwrap(),
            );
        }
        if req.method == "GET" && req.path == event_path {
            let agg: Vec<serde_json::Value> = live_reactions_srv
                .lock()
                .unwrap()
                .iter()
                .map(|(k, _)| json!({ "type": "m.reaction", "key": k, "count": 1 }))
                .collect();
            return (
                200,
                serde_json::to_vec(&json!({
                    "type": "m.room.message",
                    "event_id": codec_srv.format_event(target_id),
                    "sender": codec_srv.format_user(actor),
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "double click me" },
                    "unsigned": { "m.relations": { "m.annotation": { "chunk": agg } } }
                }))
                .unwrap(),
            );
        }
        (200, b"{}".to_vec())
    })
    .await;

    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-rxn-race".into()),
            access_token: "tok-rxn-race".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    // Two concurrent clicks on the same (room, target, emoji) MUST serialize: first adds, second removes!
    let (r1, r2) = tokio::join!(
        engine.toggle_reaction(room_id, target_id, "🎉"),
        engine.toggle_reaction(room_id, target_id, "🎉"),
    );
    let b1 = r1.expect("first toggle must succeed");
    let b2 = r2.expect("second toggle must serialize and undo instead of failing with duplicate");
    assert_ne!(
        b1, b2,
        "one toggle must add (true) and the other remove (false)"
    );
    assert!(live_reactions.lock().unwrap().is_empty());

    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn catchup_messages_redacted_reaction_clears_my_reaction_ownership_when_other_user_still_reacted()
 {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let target_id = MessageId(Uuid::new_v4());
    let my_rxn_id = MessageId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();

    let encoded_room: String =
        url::form_urlencoded::byte_serialize(codec.format_room(room_id).as_bytes()).collect();
    let encoded_target: String =
        url::form_urlencoded::byte_serialize(codec.format_event(target_id).as_bytes()).collect();
    let messages_prefix = format!("/_matrix/client/v3/rooms/{encoded_room}/messages");
    let event_path = format!("/_matrix/client/v3/rooms/{encoded_room}/event/{encoded_target}");
    let codec_srv = codec.clone();

    let (base, _recorded) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                serde_json::to_vec(&json!({
                    "versions": ["v1.11"],
                    "unstable_features": { "org.matrix.simplified_msc3575": true }
                }))
                .unwrap(),
            );
        }
        if req
            .path
            .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        {
            return (
                200,
                serde_json::to_vec(&json!({
                    "pos": "1",
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 0 } },
                    "rooms": {}
                }))
                .unwrap(),
            );
        }
        if req.method == "GET" && req.path.starts_with(&messages_prefix) {
            // Catch-up `/messages` discovers ONLY the redacted `m.reaction` (`content: {}`, `redacted_because`).
            return (
                200,
                serde_json::to_vec(&json!({
                    "chunk": [{
                        "type": "m.reaction",
                        "event_id": codec_srv.format_event(my_rxn_id),
                        "sender": codec_srv.format_user(me),
                        "origin_server_ts": 2000,
                        "content": {},
                        "unsigned": {
                            "redacted_because": { "type": "m.room.redaction" }
                        }
                    }]
                }))
                .unwrap(),
            );
        }
        if req.method == "GET" && req.path == event_path {
            // Another user STILL has `👍` on `target_id` (`count: 1`, no `sender`/`event_id`).
            return (
                200,
                serde_json::to_vec(&json!({
                    "type": "m.room.message",
                    "event_id": codec_srv.format_event(target_id),
                    "sender": codec_srv.format_user(me),
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "two people reacted" },
                    "unsigned": {
                        "m.relations": {
                            "m.annotation": {
                                "chunk": [{ "type": "m.reaction", "key": "👍", "count": 1 }]
                            }
                        }
                    }
                }))
                .unwrap(),
            );
        }
        (200, b"{}".to_vec())
    })
    .await;

    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId("dev-rxn-catchup".into()),
            access_token: "tok-rxn-catchup".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            me,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Peer".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: Some(target_id),
            last_message_preview: Some("two people reacted".into()),
            last_message_ts_ms: Some(1000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();
    // Seed cached message where both `me` (`my_rxn_id`) and another user had reacted `👍`.
    acct_store
        .record_my_reaction(room_id, target_id, "👍", my_rxn_id)
        .unwrap();
    acct_store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: target_id,
            matrix_event_id: codec.format_event(target_id),
            room_id,
            sender_id: me,
            sender_name: Some("Alice".into()),
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 1000,
            content: alkemio_domain::MessageContent::Text(alkemio_domain::MessageBody {
                plain: "two people reacted".into(),
                html: None,
                mentions: alkemio_domain::Mentions::default(),
            }),
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![alkemio_domain::ReactionGroup {
                key: "👍".into(),
                count: 2,
                reacted_by_me: true,
                my_reaction_event_id: Some(my_rxn_id),
                preview_senders: Vec::new(),
            }],
            send_state: alkemio_domain::SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();

    // Run catch-up reconciliation: discovers `my_rxn_id` redacted via `/messages` and refreshes `target_id`.
    engine.reconcile_pending_rooms().await.unwrap();

    let tl = engine.cached_timeline(room_id, None, 10).unwrap();
    assert_eq!(tl.len(), 1);
    assert_eq!(tl[0].reactions.len(), 1);
    assert_eq!(tl[0].reactions[0].key, "👍");
    assert_eq!(tl[0].reactions[0].count, 1);
    assert!(
        !tl[0].reactions[0].reacted_by_me,
        "other user's remaining 👍 MUST NOT be hydrated as reacted_by_me after our reaction was redacted in catch-up"
    );
    assert_eq!(tl[0].reactions[0].my_reaction_event_id, None);

    // Delayed `/relations` write MUST NOT resurrect ownership of a tombstoned reaction ID!
    acct_store
        .set_my_reactions_for_target(room_id, target_id, &[("👍".to_string(), my_rxn_id)])
        .unwrap();
    acct_store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: target_id,
            matrix_event_id: codec.format_event(target_id),
            room_id,
            sender_id: me,
            sender_name: Some("Alice".into()),
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 1000,
            content: alkemio_domain::MessageContent::Text(alkemio_domain::MessageBody {
                plain: "two people reacted".into(),
                html: None,
                mentions: alkemio_domain::Mentions::default(),
            }),
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![alkemio_domain::ReactionGroup {
                key: "👍".into(),
                count: 1,
                reacted_by_me: false,
                my_reaction_event_id: None,
                preview_senders: Vec::new(),
            }],
            send_state: alkemio_domain::SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();
    let tl_after_stale = engine.cached_timeline(room_id, None, 10).unwrap();
    assert!(
        !tl_after_stale[0].reactions[0].reacted_by_me,
        "tombstoned reaction ID must never be reinserted by delayed set_my_reactions_for_target"
    );

    engine.shutdown().await.unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn queued_toggle_reaction_rejected_after_account_switch_and_different_emojis_serialize() {
    let dir = tempfile::tempdir().unwrap();
    let actor_a = ActorId(Uuid::new_v4());
    let actor_b = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let target_id = MessageId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();

    let live_reactions: Arc<Mutex<Vec<(String, MessageId)>>> = Arc::new(Mutex::new(Vec::new()));
    let live_reactions_srv = live_reactions.clone();
    let saw_b_mutation = Arc::new(AtomicBool::new(false));
    let saw_b_mutation_srv = saw_b_mutation.clone();
    let gate_entered = Arc::new(tokio::sync::Notify::new());
    let gate_entered_srv = gate_entered.clone();
    let release_gate = Arc::new(AtomicBool::new(false));
    let release_gate_srv = release_gate.clone();
    let relations_calls = Arc::new(AtomicUsize::new(0));
    let relations_calls_srv = relations_calls.clone();
    let codec_srv = codec.clone();

    let encoded_room: String =
        url::form_urlencoded::byte_serialize(codec.format_room(room_id).as_bytes()).collect();
    let encoded_target: String =
        url::form_urlencoded::byte_serialize(codec.format_event(target_id).as_bytes()).collect();
    let relations_path = format!(
        "/_matrix/client/v1/rooms/{encoded_room}/relations/{encoded_target}/m.annotation/m.reaction?dir=f&limit=100"
    );
    let event_path = format!("/_matrix/client/v3/rooms/{encoded_room}/event/{encoded_target}");
    let send_rxn_prefix = format!("/_matrix/client/v3/rooms/{encoded_room}/send/m.reaction/");

    let (base, _recorded) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                serde_json::to_vec(&json!({
                    "versions": ["v1.11"],
                    "unstable_features": { "org.matrix.simplified_msc3575": true }
                }))
                .unwrap(),
            );
        }
        if req
            .path
            .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        {
            return (
                200,
                serde_json::to_vec(&json!({
                    "pos": "1",
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 0 } },
                    "rooms": {}
                }))
                .unwrap(),
            );
        }
        if req.method == "GET" && req.path == relations_path {
            let call_idx = relations_calls_srv.fetch_add(1, Ordering::SeqCst);
            if call_idx == 2 {
                // Hold the 3rd `/relations` call (Account A's first click in phase 2) until switched to B!
                gate_entered_srv.notify_one();
                let deadline = std::time::Instant::now() + std::time::Duration::from_secs(30);
                while !release_gate_srv.load(Ordering::SeqCst)
                    && std::time::Instant::now() < deadline
                {
                    std::thread::sleep(std::time::Duration::from_millis(5));
                }
            }
            let chunk: Vec<serde_json::Value> = live_reactions_srv
                .lock()
                .unwrap()
                .iter()
                .map(|(k, id)| {
                    json!({
                        "type": "m.reaction",
                        "event_id": codec_srv.format_event(*id),
                        "sender": codec_srv.format_user(actor_a),
                        "origin_server_ts": 2000,
                        "content": {
                            "m.relates_to": {
                                "rel_type": "m.annotation",
                                "event_id": codec_srv.format_event(target_id),
                                "key": k
                            }
                        }
                    })
                })
                .collect();
            return (200, serde_json::to_vec(&json!({ "chunk": chunk })).unwrap());
        }
        if req.method == "PUT" && req.path.starts_with(&send_rxn_prefix) {
            if req.auth.as_deref() == Some("Bearer tok-account-b") {
                saw_b_mutation_srv.store(true, Ordering::SeqCst);
            }
            let body: serde_json::Value = serde_json::from_str(&req.body).unwrap();
            let key = body["m.relates_to"]["key"].as_str().unwrap().to_string();
            let id = MessageId(Uuid::new_v4());
            live_reactions_srv.lock().unwrap().push((key, id));
            return (
                200,
                serde_json::to_vec(&json!({ "event_id": codec_srv.format_event(id) })).unwrap(),
            );
        }
        if req.method == "GET" && req.path == event_path {
            let agg: Vec<serde_json::Value> = live_reactions_srv
                .lock()
                .unwrap()
                .iter()
                .map(|(k, _)| json!({ "type": "m.reaction", "key": k, "count": 1 }))
                .collect();
            return (
                200,
                serde_json::to_vec(&json!({
                    "type": "m.room.message",
                    "event_id": codec_srv.format_event(target_id),
                    "sender": codec_srv.format_user(actor_a),
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "serialize emojis" },
                    "unsigned": { "m.relations": { "m.annotation": { "chunk": agg } } }
                }))
                .unwrap(),
            );
        }
        (200, b"{}".to_vec())
    })
    .await;

    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                dir.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: codec.format_user(actor_a),
            device_id: DeviceId("dev-a".into()),
            access_token: "tok-account-a".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    // Phase 1: Two concurrent DIFFERENT emojis on the same message serialize so neither
    // parent-event refresh overwrites the other!
    let (r_up, r_fire) = tokio::join!(
        engine.toggle_reaction(room_id, target_id, "👍"),
        engine.toggle_reaction(room_id, target_id, "🔥"),
    );
    assert!(r_up.unwrap());
    assert!(r_fire.unwrap());
    let tl = engine.cached_timeline(room_id, None, 10).unwrap();
    assert_eq!(tl[0].reactions.len(), 2);
    assert!(tl[0].reactions.iter().all(|g| g.reacted_by_me));

    // Phase 2: Account A starts toggle 1 (blocked at `/relations`), queues toggle 2 on the
    // per-target lock, then engine switches to Account B. Toggle 2 MUST reject with
    // `Unauthenticated` and NEVER mutate under Account B's bearer token!
    let eng1 = engine.clone();
    let t1 = tokio::spawn(async move { eng1.toggle_reaction(room_id, target_id, "🚀").await });
    gate_entered.notified().await;

    let eng2 = engine.clone();
    let t2 = tokio::spawn(async move { eng2.toggle_reaction(room_id, target_id, "🎯").await });
    tokio::time::sleep(std::time::Duration::from_millis(20)).await;

    // Switch session to Account B while `t2` is queued waiting on the per-target lock!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: codec.format_user(actor_b),
            device_id: DeviceId("dev-b".into()),
            access_token: "tok-account-b".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    release_gate.store(true, Ordering::SeqCst);
    let _ = t1.await.unwrap();
    let res2 = t2.await.unwrap();
    assert!(
        matches!(res2, Err(DomainError::Unauthenticated(_))),
        "queued reaction from Account A must reject after switch to Account B, got {res2:?}"
    );
    assert!(
        !saw_b_mutation.load(Ordering::SeqCst),
        "displaced Account A toggle must NEVER send a mutation with Account B's bearer token"
    );

    engine.shutdown().await.unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn stale_background_reconcile_does_not_overwrite_newer_reaction_toggle_aggregate() {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let target_id = MessageId(Uuid::new_v4());
    let rxn_id = MessageId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();

    let live_reactions: Arc<Mutex<Vec<(String, MessageId)>>> = Arc::new(Mutex::new(Vec::new()));
    let live_reactions_srv = live_reactions.clone();
    let reconcile_in_messages = Arc::new(tokio::sync::Notify::new());
    let reconcile_in_messages_srv = reconcile_in_messages.clone();
    let release_reconcile = Arc::new(AtomicBool::new(false));
    let release_reconcile_srv = release_reconcile.clone();
    let codec_srv = codec.clone();

    let encoded_room: String =
        url::form_urlencoded::byte_serialize(codec.format_room(room_id).as_bytes()).collect();
    let encoded_target: String =
        url::form_urlencoded::byte_serialize(codec.format_event(target_id).as_bytes()).collect();
    let messages_prefix = format!("/_matrix/client/v3/rooms/{encoded_room}/messages");
    let relations_path = format!(
        "/_matrix/client/v1/rooms/{encoded_room}/relations/{encoded_target}/m.annotation/m.reaction?dir=f&limit=100"
    );
    let event_path = format!("/_matrix/client/v3/rooms/{encoded_room}/event/{encoded_target}");
    let send_rxn_prefix = format!("/_matrix/client/v3/rooms/{encoded_room}/send/m.reaction/");

    let (base, _recorded) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                serde_json::to_vec(&json!({
                    "versions": ["v1.11"],
                    "unstable_features": { "org.matrix.simplified_msc3575": true }
                }))
                .unwrap(),
            );
        }
        if req
            .path
            .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        {
            return (
                200,
                serde_json::to_vec(&json!({
                    "pos": "1",
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 0 } },
                    "rooms": {}
                }))
                .unwrap(),
            );
        }
        if req.method == "GET" && req.path.starts_with(&messages_prefix) {
            // Reconcile captures stale pre-toggle snapshot (0 reactions), then pauses until
            // `toggle_reaction` has already written the newer aggregate (`count: 1`)!
            let stale_resp = serde_json::to_vec(&json!({
                "chunk": [{
                    "type": "m.room.message",
                    "event_id": codec_srv.format_event(target_id),
                    "sender": codec_srv.format_user(me),
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "race reconcile vs toggle" }
                }]
            }))
            .unwrap();
            reconcile_in_messages_srv.notify_one();
            let deadline = std::time::Instant::now() + std::time::Duration::from_secs(30);
            while !release_reconcile_srv.load(Ordering::SeqCst)
                && std::time::Instant::now() < deadline
            {
                std::thread::sleep(std::time::Duration::from_millis(5));
            }
            return (200, stale_resp);
        }
        if req.method == "GET" && req.path == relations_path {
            return (200, b"{\"chunk\":[]}".to_vec());
        }
        if req.method == "PUT" && req.path.starts_with(&send_rxn_prefix) {
            let body: serde_json::Value = serde_json::from_str(&req.body).unwrap();
            let key = body["m.relates_to"]["key"].as_str().unwrap().to_string();
            live_reactions_srv.lock().unwrap().push((key, rxn_id));
            return (
                200,
                serde_json::to_vec(&json!({ "event_id": codec_srv.format_event(rxn_id) })).unwrap(),
            );
        }
        if req.method == "GET" && req.path == event_path {
            let agg: Vec<serde_json::Value> = live_reactions_srv
                .lock()
                .unwrap()
                .iter()
                .map(|(k, _)| json!({ "type": "m.reaction", "key": k, "count": 1 }))
                .collect();
            return (
                200,
                serde_json::to_vec(&json!({
                    "type": "m.room.message",
                    "event_id": codec_srv.format_event(target_id),
                    "sender": codec_srv.format_user(me),
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "race reconcile vs toggle" },
                    "unsigned": { "m.relations": { "m.annotation": { "chunk": agg } } }
                }))
                .unwrap(),
            );
        }
        (200, b"{}".to_vec())
    })
    .await;

    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                dir.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId("dev-rxn-reconcile".into()),
            access_token: "tok-rxn-reconcile".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            me,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Peer".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: Some(target_id),
            last_message_preview: Some("race reconcile vs toggle".into()),
            last_message_ts_ms: Some(1000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();

    // 1. Start background reconcile; wait until it has captured its stale pre-toggle `/messages` payload.
    let eng_rec = engine.clone();
    let rec_task = tokio::spawn(async move { eng_rec.reconcile_pending_rooms().await.unwrap() });
    reconcile_in_messages.notified().await;

    // 2. Run foreground `toggle_reaction` adding `🔥` while reconcile is still in flight.
    assert!(
        engine
            .toggle_reaction(room_id, target_id, "🔥")
            .await
            .unwrap()
    );

    // 3. Now let the stale reconcile commit!
    release_reconcile.store(true, Ordering::SeqCst);
    rec_task.await.unwrap();

    // 4. Cached message MUST retain `🔥` (`count: 1, reacted_by_me: true`), NOT the stale 0-reaction reconcile!
    let tl = engine.cached_timeline(room_id, None, 10).unwrap();
    assert_eq!(tl.len(), 1);
    assert_eq!(tl[0].reactions.len(), 1);
    assert_eq!(tl[0].reactions[0].key, "🔥");
    assert_eq!(tl[0].reactions[0].count, 1);
    assert!(tl[0].reactions[0].reacted_by_me);

    engine.shutdown().await.unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn stalled_reaction_toggle_refresh_does_not_overwrite_newer_reconciliation() {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let target_id = MessageId(Uuid::new_v4());
    let rxn_id = MessageId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();

    let toggle_in_event = Arc::new(tokio::sync::Notify::new());
    let toggle_in_event_srv = toggle_in_event.clone();
    let release_toggle_event = Arc::new(AtomicBool::new(false));
    let release_toggle_event_srv = release_toggle_event.clone();
    let codec_srv = codec.clone();

    let encoded_room: String =
        url::form_urlencoded::byte_serialize(codec.format_room(room_id).as_bytes()).collect();
    let encoded_target: String =
        url::form_urlencoded::byte_serialize(codec.format_event(target_id).as_bytes()).collect();
    let messages_prefix = format!("/_matrix/client/v3/rooms/{encoded_room}/messages");
    let relations_path = format!(
        "/_matrix/client/v1/rooms/{encoded_room}/relations/{encoded_target}/m.annotation/m.reaction?dir=f&limit=100"
    );
    let event_path = format!("/_matrix/client/v3/rooms/{encoded_room}/event/{encoded_target}");
    let send_rxn_prefix = format!("/_matrix/client/v3/rooms/{encoded_room}/send/m.reaction/");

    let event_hits = Arc::new(AtomicUsize::new(0));
    let event_hits_srv = event_hits.clone();
    let (base, _recorded) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                serde_json::to_vec(&json!({
                    "versions": ["v1.11"],
                    "unstable_features": { "org.matrix.simplified_msc3575": true }
                }))
                .unwrap(),
            );
        }
        if req
            .path
            .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        {
            return (
                200,
                serde_json::to_vec(&json!({
                    "pos": "1",
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 0 } },
                    "rooms": {}
                }))
                .unwrap(),
            );
        }
        if req.method == "GET" && req.path == relations_path {
            return (200, b"{\"chunk\":[]}".to_vec());
        }
        if req.method == "PUT" && req.path.starts_with(&send_rxn_prefix) {
            return (
                200,
                serde_json::to_vec(&json!({ "event_id": codec_srv.format_event(rxn_id) })).unwrap(),
            );
        }
        if req.method == "GET" && req.path == event_path {
            if event_hits_srv.fetch_add(1, Ordering::SeqCst) == 0 {
                // `toggle_reaction`'s `/event` fetch stalls while holding an older snapshot (count: 1, original body).
                let older_toggle_resp = serde_json::to_vec(&json!({
                    "type": "m.room.message",
                    "event_id": codec_srv.format_event(target_id),
                    "sender": codec_srv.format_user(me),
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "original body" },
                    "unsigned": {
                        "m.relations": {
                            "m.annotation": {
                                "chunk": [{ "type": "m.reaction", "key": "🔥", "count": 1 }]
                            }
                        }
                    }
                }))
                .unwrap();
                toggle_in_event_srv.notify_one();
                let deadline = std::time::Instant::now() + std::time::Duration::from_secs(30);
                while !release_toggle_event_srv.load(Ordering::SeqCst)
                    && std::time::Instant::now() < deadline
                {
                    std::thread::sleep(std::time::Duration::from_millis(5));
                }
                return (200, older_toggle_resp);
            }
            // Newer post-mutation reconciliation target refresh returns the newer edited body + count: 2!
            return (
                200,
                serde_json::to_vec(&json!({
                    "type": "m.room.message",
                    "event_id": codec_srv.format_event(target_id),
                    "sender": codec_srv.format_user(me),
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "edited newer body" },
                    "unsigned": {
                        "m.relations": {
                            "m.annotation": {
                                "chunk": [{ "type": "m.reaction", "key": "🔥", "count": 2 }]
                            }
                        }
                    }
                }))
                .unwrap(),
            );
        }
        if req.method == "GET" && req.path.starts_with(&messages_prefix) {
            // Newer post-mutation reconciliation fetches BOTH an edit AND count: 2!
            return (
                200,
                serde_json::to_vec(&json!({
                    "chunk": [{
                        "type": "m.room.message",
                        "event_id": codec_srv.format_event(target_id),
                        "sender": codec_srv.format_user(me),
                        "origin_server_ts": 1000,
                        "content": { "msgtype": "m.text", "body": "edited newer body" },
                        "unsigned": {
                            "m.relations": {
                                "m.annotation": {
                                    "chunk": [{ "type": "m.reaction", "key": "🔥", "count": 2 }]
                                }
                            }
                        }
                    }]
                }))
                .unwrap(),
            );
        }
        (200, b"{}".to_vec())
    })
    .await;

    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                dir.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId("dev-rxn-reverse".into()),
            access_token: "tok-rxn-reverse".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            me,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Peer".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: Some(target_id),
            last_message_preview: Some("original body".into()),
            last_message_ts_ms: Some(1000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();

    // 1. Start `toggle_reaction`: mutates server, bumps `mutation_write_rev`, then stalls on `/event`.
    let eng_toggle = engine.clone();
    let toggle_task = tokio::spawn(async move {
        eng_toggle
            .toggle_reaction(room_id, target_id, "🔥")
            .await
            .unwrap()
    });
    toggle_in_event.notified().await;

    // 2. While `toggle_reaction`'s `/event` is stalled, a newer reconciliation runs and commits
    //    `edited newer body` + `count: 2`, bumping `room_event_write_revs` past `mutation_write_rev`.
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();
    engine.reconcile_pending_rooms().await.unwrap();

    // 3. Release stalled `toggle_reaction` `/event` response (older `original body` + `count: 1`).
    release_toggle_event.store(true, Ordering::SeqCst);
    assert!(toggle_task.await.unwrap());

    // 4. Cached message MUST retain the newer reconciliation (`edited newer body`, `count: 2`, `reacted_by_me: true`)!
    let tl = engine.cached_timeline(room_id, None, 10).unwrap();
    assert_eq!(tl.len(), 1);
    match &tl[0].content {
        alkemio_domain::MessageContent::Text(b) => assert_eq!(b.plain, "edited newer body"),
        other => panic!("expected edited newer body, got {other:?}"),
    }
    assert_eq!(tl[0].reactions.len(), 1);
    assert_eq!(tl[0].reactions[0].key, "🔥");
    assert_eq!(tl[0].reactions[0].count, 2);
    assert!(tl[0].reactions[0].reacted_by_me);

    engine.shutdown().await.unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn cancelled_reaction_toggle_keeps_target_dirty_past_stale_in_flight_reconcile() {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let target_id = MessageId(Uuid::new_v4());
    let rxn_id = MessageId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();

    let live_reactions: Arc<Mutex<Vec<(String, MessageId)>>> = Arc::new(Mutex::new(Vec::new()));
    let live_reactions_srv = live_reactions.clone();
    let reconcile_paused = Arc::new(tokio::sync::Notify::new());
    let reconcile_paused_srv = reconcile_paused.clone();
    let release_reconcile = Arc::new(AtomicBool::new(false));
    let release_reconcile_srv = release_reconcile.clone();
    let toggle_in_event = Arc::new(tokio::sync::Notify::new());
    let toggle_in_event_srv = toggle_in_event.clone();
    let release_toggle_event = Arc::new(AtomicBool::new(false));
    let release_toggle_event_srv = release_toggle_event.clone();
    let messages_calls = Arc::new(AtomicUsize::new(0));
    let messages_calls_srv = messages_calls.clone();
    let event_calls = Arc::new(AtomicUsize::new(0));
    let event_calls_srv = event_calls.clone();
    let codec_srv = codec.clone();

    let encoded_room: String =
        url::form_urlencoded::byte_serialize(codec.format_room(room_id).as_bytes()).collect();
    let encoded_target: String =
        url::form_urlencoded::byte_serialize(codec.format_event(target_id).as_bytes()).collect();
    let messages_prefix = format!("/_matrix/client/v3/rooms/{encoded_room}/messages");
    let relations_path = format!(
        "/_matrix/client/v1/rooms/{encoded_room}/relations/{encoded_target}/m.annotation/m.reaction?dir=f&limit=100"
    );
    let event_path = format!("/_matrix/client/v3/rooms/{encoded_room}/event/{encoded_target}");
    let send_rxn_prefix = format!("/_matrix/client/v3/rooms/{encoded_room}/send/m.reaction/");

    let (base, _recorded) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                serde_json::to_vec(&json!({
                    "versions": ["v1.11"],
                    "unstable_features": { "org.matrix.simplified_msc3575": true }
                }))
                .unwrap(),
            );
        }
        if req
            .path
            .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        {
            return (
                200,
                serde_json::to_vec(&json!({
                    "pos": "1",
                    "lists": { "direct_messages": { "count": 0 }, "group_conversations": { "count": 0 } },
                    "rooms": {}
                }))
                .unwrap(),
            );
        }
        if req.method == "GET" && req.path.starts_with(&messages_prefix) {
            if messages_calls_srv.fetch_add(1, Ordering::SeqCst) == 0 {
                // First reconcile stalls holding a stale pre-toggle `/messages` snapshot (0 reactions).
                reconcile_paused_srv.notify_one();
                let deadline = std::time::Instant::now() + std::time::Duration::from_secs(30);
                while !release_reconcile_srv.load(Ordering::SeqCst)
                    && std::time::Instant::now() < deadline
                {
                    std::thread::sleep(std::time::Duration::from_millis(5));
                }
                return (
                    200,
                    serde_json::to_vec(&json!({
                        "chunk": [{
                            "type": "m.room.message",
                            "event_id": codec_srv.format_event(target_id),
                            "sender": codec_srv.format_user(me),
                            "origin_server_ts": 1000,
                            "content": { "msgtype": "m.text", "body": "cancel toggle test" }
                        }]
                    }))
                    .unwrap(),
                );
            }
            return (200, b"{\"chunk\":[]}".to_vec());
        }
        if req.method == "GET" && req.path == relations_path {
            return (200, b"{\"chunk\":[]}".to_vec());
        }
        if req.method == "PUT" && req.path.starts_with(&send_rxn_prefix) {
            let body: serde_json::Value = serde_json::from_str(&req.body).unwrap();
            let key = body["m.relates_to"]["key"].as_str().unwrap().to_string();
            live_reactions_srv.lock().unwrap().push((key, rxn_id));
            return (
                200,
                serde_json::to_vec(&json!({ "event_id": codec_srv.format_event(rxn_id) })).unwrap(),
            );
        }
        if req.method == "GET" && req.path == event_path {
            if event_calls_srv.fetch_add(1, Ordering::SeqCst) == 0 {
                // First `/event` call comes from `toggle_reaction`; pause so the test can abort it!
                toggle_in_event_srv.notify_one();
                let deadline = std::time::Instant::now() + std::time::Duration::from_secs(30);
                while !release_toggle_event_srv.load(Ordering::SeqCst)
                    && std::time::Instant::now() < deadline
                {
                    std::thread::sleep(std::time::Duration::from_millis(5));
                }
            }
            let agg: Vec<serde_json::Value> = live_reactions_srv
                .lock()
                .unwrap()
                .iter()
                .map(|(k, _)| json!({ "type": "m.reaction", "key": k, "count": 1 }))
                .collect();
            return (
                200,
                serde_json::to_vec(&json!({
                    "type": "m.room.message",
                    "event_id": codec_srv.format_event(target_id),
                    "sender": codec_srv.format_user(me),
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "cancel toggle test" },
                    "unsigned": { "m.relations": { "m.annotation": { "chunk": agg } } }
                }))
                .unwrap(),
            );
        }
        (200, b"{}".to_vec())
    })
    .await;

    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                dir.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId("dev-rxn-cancel".into()),
            access_token: "tok-rxn-cancel".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            me,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Peer".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: Some(target_id),
            last_message_preview: Some("cancel toggle test".into()),
            last_message_ts_ms: Some(1000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();
    acct_store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: target_id,
            matrix_event_id: codec.format_event(target_id),
            room_id,
            sender_id: me,
            sender_name: Some("Alice".into()),
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 1000,
            content: alkemio_domain::MessageContent::Text(alkemio_domain::MessageBody {
                plain: "cancel toggle test".into(),
                html: None,
                mentions: alkemio_domain::Mentions::default(),
            }),
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![],
            send_state: alkemio_domain::SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();
    acct_store
        .mark_dirty_targets(&[(room_id, target_id)])
        .unwrap();

    // 1. Start older reconcile; pause it inside `/messages`.
    let eng_rec = engine.clone();
    let rec_task = tokio::spawn(async move { eng_rec.reconcile_pending_rooms().await.unwrap() });
    reconcile_paused.notified().await;

    // 2. Start `toggle_reaction` adding `🔥`; once it has mutated the server, reserved the
    //    mutation, and entered `/event`, CANCEL (`abort()`) the task!
    let eng_toggle = engine.clone();
    let toggle_task = tokio::spawn(async move {
        let _ = eng_toggle.toggle_reaction(room_id, target_id, "🔥").await;
    });
    toggle_in_event.notified().await;
    toggle_task.abort();
    let _ = toggle_task.await;
    release_toggle_event.store(true, Ordering::SeqCst);

    // 3. Release the older reconcile: it MUST skip overwriting `target_id` AND MUST NOT clear
    //    `target_id`'s newer `dirty_rev`!
    release_reconcile.store(true, Ordering::SeqCst);
    rec_task.await.unwrap();

    // 4. Follow-up reconcile MUST still see `target_id` as dirty and converge to `🔥` (`count: 1`, `reacted_by_me: true`)!
    assert!(
        acct_store.snapshot_dirty_room(room_id).unwrap().is_some(),
        "target must remain dirty after cancelled toggle + older reconcile"
    );
    engine.reconcile_pending_rooms().await.unwrap();
    let tl = engine.cached_timeline(room_id, None, 10).unwrap();
    assert_eq!(tl[0].reactions.len(), 1);
    assert_eq!(tl[0].reactions[0].key, "🔥");
    assert_eq!(tl[0].reactions[0].count, 1);
    assert!(tl[0].reactions[0].reacted_by_me);

    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn room_mute_optimistic_mark_read_and_url_preview_ssrf_guard() {
    let dir = tempfile::tempdir().unwrap();
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let me = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let read_event_id = MessageId(Uuid::new_v4());
    let older_event_id = MessageId(Uuid::new_v4());

    let read_marker_hits = Arc::new(AtomicUsize::new(0));
    let read_marker_hits_srv = read_marker_hits.clone();
    let authoritative_wire = codec.format_event(read_event_id);

    let (base, _reqs) = spawn_mock(move |req| {
        if req.method == "POST" && req.path.ends_with("/read_markers") {
            read_marker_hits_srv.fetch_add(1, Ordering::SeqCst);
            return (200, b"{}".to_vec());
        }
        if req.method == "GET" && req.path.ends_with("/account_data/m.fully_read") {
            return (
                200,
                serde_json::to_vec(&json!({ "event_id": authoritative_wire })).unwrap(),
            );
        }
        (200, b"{}".to_vec())
    })
    .await;

    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    let mut rx = engine.subscribe();

    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId("dev-m2e".into()),
            access_token: "tok-m2e".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            me,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Bob".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 5,
            highlight_count: 1,
            last_message_id: Some(read_event_id),
            last_message_preview: Some("unread msg".into()),
            last_message_ts_ms: Some(2000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();
    acct_store
        .upsert_messages_batch(&[
            alkemio_domain::TimelineItem {
                id: older_event_id,
                matrix_event_id: codec.format_event(older_event_id),
                room_id,
                sender_id: alkemio_domain::ActorId(Uuid::new_v4()),
                sender_name: Some("Bob".into()),
                sender_avatar_mxc: None,
                sender_avatar_monogram: String::new(),
                sender_avatar_color_index: 0,
                sender_is_virtual_contributor: false,
                timestamp_ms: 1000,
                content: alkemio_domain::MessageContent::Text(alkemio_domain::MessageBody {
                    plain: "older msg".into(),
                    html: None,
                    mentions: Default::default(),
                }),
                is_edited: false,
                reply_to: None,
                thread_root_id: None,
                thread_summary: None,
                reactions: vec![],
                send_state: alkemio_domain::SendState::Sent,
                local_echo_id: None,
                server_ts_observed: true,
            },
            alkemio_domain::TimelineItem {
                id: read_event_id,
                matrix_event_id: codec.format_event(read_event_id),
                room_id,
                sender_id: alkemio_domain::ActorId(Uuid::new_v4()),
                sender_name: Some("Bob".into()),
                sender_avatar_mxc: None,
                sender_avatar_monogram: String::new(),
                sender_avatar_color_index: 0,
                sender_is_virtual_contributor: false,
                timestamp_ms: 2000,
                content: alkemio_domain::MessageContent::Text(alkemio_domain::MessageBody {
                    plain: "unread msg".into(),
                    html: None,
                    mentions: Default::default(),
                }),
                is_edited: false,
                reply_to: None,
                thread_root_id: None,
                thread_summary: None,
                reactions: vec![],
                send_state: alkemio_domain::SendState::Sent,
                local_echo_id: None,
                server_ts_observed: true,
            },
        ])
        .unwrap();

    // 1. Local room mute persists & emits RoomsUpdated.
    engine.set_room_muted(room_id, true).await.unwrap();
    let rooms = engine
        .cached_conversations(&alkemio_domain::ChatFilter::All, false)
        .unwrap();
    assert!(rooms[0].is_muted);

    // 2. `mark_read` posts `/read_markers` AND immediately updates `fully_read_event_id` + clears unread.
    engine
        .mark_read(room_id, read_event_id, false, None)
        .await
        .unwrap();
    assert_eq!(read_marker_hits.load(Ordering::SeqCst), 1);
    let rooms_after_read = engine
        .cached_conversations(&alkemio_domain::ChatFilter::All, false)
        .unwrap();
    assert_eq!(rooms_after_read[0].fully_read_event_id, Some(read_event_id));
    assert_eq!(rooms_after_read[0].unread_count, 0);
    assert_eq!(rooms_after_read[0].highlight_count, 0);

    // 2b. A stale `mark_read(older_event_id)` where `POST /read_markers` returns HTTP 200 but
    //     server-authoritative `GET .../account_data/m.fully_read` still returns `read_event_id`
    //     MUST NOT move `fully_read_event_id` backward!
    engine
        .mark_read(room_id, older_event_id, false, None)
        .await
        .unwrap();
    let rooms_after_stale = engine
        .cached_conversations(&alkemio_domain::ChatFilter::All, false)
        .unwrap();
    assert_eq!(
        rooms_after_stale[0].fully_read_event_id,
        Some(read_event_id)
    );

    // Confirm `RoomsUpdated` events were emitted.
    let mut saw_rooms_updated = false;
    while let Ok(ev) = rx.try_recv() {
        if matches!(ev, alkemio_core::CoreEvent::RoomsUpdated(_)) {
            saw_rooms_updated = true;
        }
    }
    assert!(saw_rooms_updated);

    // 3. `fetch_url_preview` strictly rejects loopback/private/metadata URLs without network I/O.
    assert_eq!(
        engine
            .fetch_url_preview("http://127.0.0.1:8080/internal")
            .await
            .unwrap(),
        None
    );
    assert_eq!(
        engine
            .fetch_url_preview("http://169.254.169.254/latest/meta-data/")
            .await
            .unwrap(),
        None
    );

    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn reconcile_resolves_non_message_reaction_fully_read_marker_timestamp_via_event_api() {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let peer = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let parent_msg_id = MessageId(Uuid::new_v4());
    let rxn_marker_id = MessageId(Uuid::new_v4());
    let unread_msg_id = MessageId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();
    let codec_srv = codec.clone();

    let encoded_room: String =
        url::form_urlencoded::byte_serialize(codec.format_room(room_id).as_bytes()).collect();
    let encoded_rxn: String =
        url::form_urlencoded::byte_serialize(codec.format_event(rxn_marker_id).as_bytes())
            .collect();
    let encoded_parent: String =
        url::form_urlencoded::byte_serialize(codec.format_event(parent_msg_id).as_bytes())
            .collect();
    let rxn_event_path = format!("/_matrix/client/v3/rooms/{encoded_room}/event/{encoded_rxn}");
    let parent_event_path =
        format!("/_matrix/client/v3/rooms/{encoded_room}/event/{encoded_parent}");

    let rxn_event_hits = Arc::new(AtomicUsize::new(0));
    let rxn_event_hits_srv = rxn_event_hits.clone();

    let (base, _recorded) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                serde_json::to_vec(&json!({
                    "versions": ["v1.11"],
                    "unstable_features": { "org.matrix.simplified_msc3575": true }
                }))
                .unwrap(),
            );
        }
        if req.method == "GET" && req.path == rxn_event_path {
            rxn_event_hits_srv.fetch_add(1, Ordering::SeqCst);
            return (
                200,
                serde_json::to_vec(&json!({
                    "type": "m.reaction",
                    "event_id": codec_srv.format_event(rxn_marker_id),
                    "sender": codec_srv.format_user(peer),
                    "origin_server_ts": 3500,
                    "content": {
                        "m.relates_to": {
                            "rel_type": "m.annotation",
                            "event_id": codec_srv.format_event(parent_msg_id),
                            "key": "👍"
                        }
                    }
                }))
                .unwrap(),
            );
        }
        if req.method == "GET" && req.path == parent_event_path {
            return (
                200,
                serde_json::to_vec(&json!({
                    "type": "m.room.message",
                    "event_id": codec_srv.format_event(parent_msg_id),
                    "sender": codec_srv.format_user(peer),
                    "origin_server_ts": 2000,
                    "content": { "msgtype": "m.text", "body": "parent msg" }
                }))
                .unwrap(),
            );
        }
        (200, b"{\"chunk\":[]}".to_vec())
    })
    .await;

    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId("dev-rxn-marker".into()),
            access_token: "tok-rxn-marker".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let mut rx = engine.subscribe();
    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            me,
        ),
        1024 * 1024,
    )
    .unwrap();
    // Simulate a room whose `m.fully_read` points at an `m.reaction` event (`rxn_marker_id`).
    acct_store
        .sync_rooms(&[alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Peer".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 1,
            highlight_count: 0,
            last_message_id: Some(unread_msg_id),
            last_message_preview: Some("unread after reaction".into()),
            last_message_ts_ms: Some(4000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: Some(rxn_marker_id),
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        }])
        .unwrap();
    assert_eq!(
        acct_store.list_dirty_targets(room_id).unwrap(),
        vec![rxn_marker_id]
    );

    // Reconcile fetches `/event/{rxn_marker_id}` (`m.reaction` -> `item = None`, `origin_server_ts = 3500`),
    // resolves `fully_read_up_to_ts_ms = Some(3500)`, clears dirty target, and omits the reaction from timeline.
    engine.reconcile_pending_rooms().await.unwrap();
    assert_eq!(rxn_event_hits.load(Ordering::SeqCst), 1);
    assert!(acct_store.list_dirty_targets(room_id).unwrap().is_empty());

    let rooms = engine
        .cached_conversations(&alkemio_domain::ChatFilter::All, false)
        .unwrap();
    assert_eq!(rooms[0].fully_read_event_id, Some(rxn_marker_id));
    assert_eq!(rooms[0].fully_read_up_to_ts_ms, Some(3500));
    assert_eq!(rooms[0].unread_count, 1);

    let timeline = engine.cached_timeline(room_id, None, 20).unwrap();
    assert!(
        !timeline.iter().any(|item| item.id == rxn_marker_id),
        "m.reaction event must remain omitted from rendered timeline"
    );

    let mut saw_rooms_updated = false;
    while let Ok(ev) = rx.try_recv() {
        if matches!(ev, alkemio_core::CoreEvent::RoomsUpdated(_)) {
            saw_rooms_updated = true;
        }
    }
    assert!(saw_rooms_updated);

    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn reconcile_causally_resolves_b_to_c_sync_skipping_http_installed_404_marker_a() {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let peer = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let ev_b = MessageId(Uuid::new_v4());
    let ev_a_404 = MessageId(Uuid::new_v4());
    let ev_c = MessageId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();
    let codec_srv = codec.clone();

    let encoded_room: String =
        url::form_urlencoded::byte_serialize(codec.format_room(room_id).as_bytes()).collect();
    let encoded_user: String =
        url::form_urlencoded::byte_serialize(codec.format_user(me).as_bytes()).collect();
    let encoded_a: String =
        url::form_urlencoded::byte_serialize(codec.format_event(ev_a_404).as_bytes()).collect();
    let event_a_path = format!("/_matrix/client/v3/rooms/{encoded_room}/event/{encoded_a}");
    let fully_read_path = format!(
        "/_matrix/client/v3/user/{encoded_user}/rooms/{encoded_room}/account_data/m.fully_read"
    );

    // Server's authoritative `m.fully_read` starts at `ev_a_404` and later advances to `ev_c`.
    let server_marker = Arc::new(Mutex::new(ev_a_404));
    let server_marker_srv = server_marker.clone();
    let fail_probe_with_503 = Arc::new(AtomicBool::new(false));
    let fail_probe_with_503_srv = fail_probe_with_503.clone();
    let gate_probe = Arc::new(AtomicBool::new(false));
    let gate_probe_srv = gate_probe.clone();
    let probe_entered = Arc::new(tokio::sync::Notify::new());
    let probe_entered_srv = probe_entered.clone();
    let release_probe = Arc::new(AtomicBool::new(false));
    let release_probe_srv = release_probe.clone();
    let other_room_id = RoomId(Uuid::new_v4());
    let encoded_other_room: String =
        url::form_urlencoded::byte_serialize(codec.format_room(other_room_id).as_bytes()).collect();
    let ev_fresh_msg = MessageId(Uuid::new_v4());
    let ev_fresh_msg_2 = MessageId(Uuid::new_v4());
    let ev_other_room_msg = MessageId(Uuid::new_v4());
    let emit_fresh_msg = Arc::new(AtomicBool::new(false));
    let emit_fresh_msg_srv = emit_fresh_msg.clone();
    let emit_second_batch = Arc::new(AtomicBool::new(false));
    let emit_second_batch_srv = emit_second_batch.clone();
    let get_fully_read_hits = Arc::new(AtomicUsize::new(0));
    let get_fully_read_hits_srv = get_fully_read_hits.clone();
    let event_a_hits = Arc::new(AtomicUsize::new(0));
    let event_a_hits_srv = event_a_hits.clone();

    let (base, _recorded) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                serde_json::to_vec(&json!({
                    "versions": ["v1.11"],
                    "unstable_features": { "org.matrix.simplified_msc3575": true }
                }))
                .unwrap(),
            );
        }
        if req.method == "GET" && req.path == event_a_path {
            event_a_hits_srv.fetch_add(1, Ordering::SeqCst);
            return (404, b"{\"errcode\":\"M_NOT_FOUND\"}".to_vec());
        }
        if req.method == "GET" && req.path == fully_read_path {
            get_fully_read_hits_srv.fetch_add(1, Ordering::SeqCst);
            if gate_probe_srv.load(Ordering::SeqCst) {
                probe_entered_srv.notify_one();
                let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
                while !release_probe_srv.load(Ordering::SeqCst)
                    && std::time::Instant::now() < deadline
                {
                    std::thread::sleep(std::time::Duration::from_millis(5));
                }
            }
            if fail_probe_with_503_srv.load(Ordering::SeqCst) {
                return (503, b"{\"errcode\":\"M_UNKNOWN\"}".to_vec());
            }
            let cur = *server_marker_srv.lock().unwrap();
            return (
                200,
                serde_json::to_vec(&json!({ "event_id": codec_srv.format_event(cur) })).unwrap(),
            );
        }
        if emit_second_batch_srv.load(Ordering::SeqCst)
            && req.path.contains(&encoded_other_room)
            && req.path.contains("/messages")
        {
            return (
                200,
                serde_json::to_vec(&json!({
                    "chunk": [{
                        "type": "m.room.message",
                        "event_id": codec_srv.format_event(ev_other_room_msg),
                        "sender": codec_srv.format_user(peer),
                        "origin_server_ts": 7100,
                        "content": { "msgtype": "m.text", "body": "other room while probe gated" }
                    }]
                }))
                .unwrap(),
            );
        }
        if emit_second_batch_srv.load(Ordering::SeqCst) && req.path.contains("/messages") {
            return (
                200,
                serde_json::to_vec(&json!({
                    "chunk": [
                        {
                            "type": "m.room.message",
                            "event_id": codec_srv.format_event(ev_fresh_msg_2),
                            "sender": codec_srv.format_user(peer),
                            "origin_server_ts": 7000,
                            "content": { "msgtype": "m.text", "body": "second batch while probe gated" }
                        },
                        {
                            "type": "m.room.message",
                            "event_id": codec_srv.format_event(ev_fresh_msg),
                            "sender": codec_srv.format_user(peer),
                            "origin_server_ts": 6500,
                            "content": { "msgtype": "m.text", "body": "fresh during 503 probe" }
                        }
                    ]
                }))
                .unwrap(),
            );
        }
        if emit_fresh_msg_srv.load(Ordering::SeqCst) && req.path.contains("/messages") {
            return (
                200,
                serde_json::to_vec(&json!({
                    "chunk": [{
                        "type": "m.room.message",
                        "event_id": codec_srv.format_event(ev_fresh_msg),
                        "sender": codec_srv.format_user(peer),
                        "origin_server_ts": 6500,
                        "content": { "msgtype": "m.text", "body": "fresh during 503 probe" }
                    }]
                }))
                .unwrap(),
            );
        }
        (200, b"{\"chunk\":[]}".to_vec())
    })
    .await;

    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId("dev-404-recheck".into()),
            access_token: "tok-404-recheck".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            me,
        ),
        1024 * 1024,
    )
    .unwrap();

    let make_sync_room = |marker: Option<MessageId>| alkemio_domain::RoomSummary {
        id: room_id,
        matrix_room_id: codec.format_room(room_id),
        kind: alkemio_domain::RoomKind::Direct,
        title: "Peer".into(),
        topic: None,
        avatar_mxc: None,
        avatar_monogram: String::new(),
        avatar_color_index: 0,
        unread_count: 1,
        highlight_count: 0,
        last_message_id: Some(ev_c),
        last_message_preview: Some("C".into()),
        last_message_ts_ms: Some(6000),
        typing_actors: vec![],
        typing_names: Vec::new(),
        is_pinned: false,
        is_muted: false,
        is_archived: false,
        is_marked_unread: false,
        draft_text: None,
        peer_presence: None,
        fully_read_event_id: marker,
        fully_read_up_to_ts_ms: None,
        peer_read_event_id: None,
        peer_read_up_to_ts_ms: None,
        direct_peer_id: None,
        is_virtual_contributor: false,
        active_call_id: None,
        active_call_participants: vec![],
        active_call_memberships: vec![],
        folder_ids: Vec::new(),
        context: None,
        capabilities: alkemio_domain::RoomCapabilities::default(),
    };

    // 1. Room starts synced with `None`, messages `B (2000)` and `C (6000)` cached; HTTP read-back
    //    installs `ev_a_404` which returns 404 on reconcile.
    acct_store.sync_rooms(&[make_sync_room(None)]).unwrap();
    let _ = acct_store
        .upsert_messages_batch(&[
            alkemio_domain::TimelineItem {
                id: ev_b,
                matrix_event_id: codec.format_event(ev_b),
                room_id,
                sender_id: peer,
                sender_name: Some("Peer".into()),
                sender_avatar_mxc: None,
                sender_avatar_monogram: String::new(),
                sender_avatar_color_index: 0,
                sender_is_virtual_contributor: false,
                timestamp_ms: 2000,
                content: alkemio_domain::MessageContent::Text(alkemio_domain::MessageBody {
                    plain: "B".into(),
                    html: None,
                    mentions: Default::default(),
                }),
                is_edited: false,
                reply_to: None,
                thread_root_id: None,
                thread_summary: None,
                reactions: vec![],
                send_state: alkemio_domain::SendState::Sent,
                local_echo_id: None,
                server_ts_observed: true,
            },
            alkemio_domain::TimelineItem {
                id: ev_c,
                matrix_event_id: codec.format_event(ev_c),
                room_id,
                sender_id: peer,
                sender_name: Some("Peer".into()),
                sender_avatar_mxc: None,
                sender_avatar_monogram: String::new(),
                sender_avatar_color_index: 0,
                sender_is_virtual_contributor: false,
                timestamp_ms: 6000,
                content: alkemio_domain::MessageContent::Text(alkemio_domain::MessageBody {
                    plain: "C".into(),
                    html: None,
                    mentions: Default::default(),
                }),
                is_edited: false,
                reply_to: None,
                thread_root_id: None,
                thread_summary: None,
                reactions: vec![],
                send_state: alkemio_domain::SendState::Sent,
                local_echo_id: None,
                server_ts_observed: true,
            },
        ])
        .unwrap();
    // 1. HTTP read-back installs `ev_a_404` (sync NEVER observes `ev_a_404`!); reconcile hits 404
    //    on `/event/ev_a_404` and fresh GET confirms server is at `ev_a_404`.
    acct_store
        .set_room_fully_read(room_id, ev_a_404, None)
        .unwrap();
    engine.reconcile_pending_rooms().await.unwrap();
    assert_eq!(event_a_hits.load(Ordering::SeqCst), 1);
    assert_eq!(get_fully_read_hits.load(Ordering::SeqCst), 1);
    assert_eq!(
        acct_store
            .get_room(room_id)
            .unwrap()
            .unwrap()
            .fully_read_event_id,
        Some(ev_a_404)
    );

    // 2. Stale sync tick replays cached `ev_b` while server is still at `ev_a_404` -> fresh GET
    //    keeps `ev_a_404`, and repeated replays of `ev_b` are deduped with zero extra HTTP calls!
    acct_store
        .sync_rooms(&[make_sync_room(Some(ev_b))])
        .unwrap();
    engine.reconcile_pending_rooms().await.unwrap();
    assert_eq!(event_a_hits.load(Ordering::SeqCst), 1);
    assert_eq!(get_fully_read_hits.load(Ordering::SeqCst), 2);
    assert_eq!(
        acct_store
            .get_room(room_id)
            .unwrap()
            .unwrap()
            .fully_read_event_id,
        Some(ev_a_404)
    );
    acct_store
        .sync_rooms(&[make_sync_room(Some(ev_b))])
        .unwrap();
    engine.reconcile_pending_rooms().await.unwrap();
    assert_eq!(
        get_fully_read_hits.load(Ordering::SeqCst),
        2,
        "repeated stale sync B must not re-probe"
    );

    // 3. Server advances to `ev_c`, and sync skips `ev_a_404` directly (`B -> C`).
    //    Gate the probe request while `/messages` returns batch 1 (`ev_fresh_msg`):
    //    - `ev_fresh_msg` MUST ALREADY be committed in `cached_timeline` BEFORE the probe finishes.
    //    - A SECOND batch arriving on BOTH `room_id` (`ev_fresh_msg_2`) AND `other_room_id`
    //      (`ev_other_room_msg`) while the probe remains gated MUST ALSO reconcile and commit
    //      immediately because the probe runs outside `reconcile_lock`!
    //    - Then release the probe with 503 -> `has_fully_read_recheck_rooms()` MUST stay `true`
    //      so the independent recheck worker retries automatically and advances to `ev_c`!
    let make_other_room = || alkemio_domain::RoomSummary {
        id: other_room_id,
        matrix_room_id: codec.format_room(other_room_id),
        kind: alkemio_domain::RoomKind::Direct,
        title: "Other Room".into(),
        topic: None,
        avatar_mxc: None,
        avatar_monogram: String::new(),
        avatar_color_index: 0,
        unread_count: 1,
        highlight_count: 0,
        last_message_id: None,
        last_message_preview: None,
        last_message_ts_ms: None,
        typing_actors: vec![],
        typing_names: Vec::new(),
        is_pinned: false,
        is_muted: false,
        is_archived: false,
        is_marked_unread: false,
        draft_text: None,
        peer_presence: None,
        fully_read_event_id: None,
        fully_read_up_to_ts_ms: None,
        peer_read_event_id: None,
        peer_read_up_to_ts_ms: None,
        direct_peer_id: None,
        is_virtual_contributor: false,
        active_call_id: None,
        active_call_participants: vec![],
        active_call_memberships: vec![],
        folder_ids: Vec::new(),
        context: None,
        capabilities: alkemio_domain::RoomCapabilities::default(),
    };
    let engine = Arc::new(engine);
    *server_marker.lock().unwrap() = ev_c;
    gate_probe.store(true, Ordering::SeqCst);
    release_probe.store(false, Ordering::SeqCst);
    fail_probe_with_503.store(true, Ordering::SeqCst);
    emit_fresh_msg.store(true, Ordering::SeqCst);
    acct_store
        .sync_rooms(&[make_sync_room(Some(ev_c)), make_other_room()])
        .unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();
    let eng_bg = engine.clone();
    let reconcile_task =
        tokio::spawn(async move { eng_bg.reconcile_pending_rooms().await.unwrap() });
    probe_entered.notified().await;
    // BEFORE releasing the stalled probe, batch 1 (`ev_fresh_msg`) MUST ALREADY be committed!
    assert!(
        engine
            .cached_timeline(room_id, None, 20)
            .unwrap()
            .iter()
            .any(|m| m.id == ev_fresh_msg),
        "stalled m.fully_read probe must never hold fetched messages before timeline commit"
    );
    // STILL WHILE THE PROBE IS GATED: deliver a second batch for BOTH `room_id` and `other_room_id`!
    // Timeline reconciliation MUST acquire `reconcile_lock` immediately and commit both rooms!
    emit_second_batch.store(true, Ordering::SeqCst);
    acct_store
        .mark_rooms_dirty(&[room_id, other_room_id])
        .unwrap();
    tokio::time::timeout(
        std::time::Duration::from_secs(2),
        engine.reconcile_pending_rooms(),
    )
    .await
    .expect("second timeline batch must NOT block on stalled m.fully_read probe")
    .unwrap();
    assert!(
        engine
            .cached_timeline(room_id, None, 20)
            .unwrap()
            .iter()
            .any(|m| m.id == ev_fresh_msg_2),
        "second timeline batch on the same room must commit while probe remains gated"
    );
    assert!(
        engine
            .cached_timeline(other_room_id, None, 20)
            .unwrap()
            .iter()
            .any(|m| m.id == ev_other_room_msg),
        "timeline batch on another room must commit while probe remains gated"
    );
    release_probe.store(true, Ordering::SeqCst);
    reconcile_task.await.unwrap();
    gate_probe.store(false, Ordering::SeqCst);
    assert_eq!(get_fully_read_hits.load(Ordering::SeqCst), 3);
    assert!(
        !acct_store.has_dirty_rooms().unwrap(),
        "timeline reconciliation must be clean after committing batches 1 and 2"
    );
    assert!(
        acct_store.has_fully_read_recheck_rooms().unwrap(),
        "failed 503 probe must keep has_fully_read_recheck_rooms()==true so background retry wakes"
    );
    assert!(
        acct_store
            .snapshot_dirty_room(room_id)
            .unwrap()
            .unwrap()
            .needs_fully_read_recheck,
        "failed 503 probe must remain pending for retry"
    );

    // Probe recovers -> retries automatically and advances `fully_read_event_id` to `ev_c`!
    fail_probe_with_503.store(false, Ordering::SeqCst);
    engine.reconcile_pending_rooms().await.unwrap();
    assert_eq!(event_a_hits.load(Ordering::SeqCst), 1);
    assert_eq!(get_fully_read_hits.load(Ordering::SeqCst), 4);
    assert!(!acct_store.has_dirty_rooms().unwrap());
    assert!(!acct_store.has_fully_read_recheck_rooms().unwrap());
    let final_room = acct_store.get_room(room_id).unwrap().unwrap();
    assert_eq!(final_room.fully_read_event_id, Some(ev_c));
    assert_eq!(final_room.fully_read_up_to_ts_ms, Some(6000));

    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn dual_503_reconciler_and_recheck_workers_respect_backoff() {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let ev_a = MessageId(Uuid::new_v4());
    let ev_c = MessageId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();

    let messages_hits = Arc::new(AtomicUsize::new(0));
    let messages_hits_srv = messages_hits.clone();
    let recheck_hits = Arc::new(AtomicUsize::new(0));
    let recheck_hits_srv = recheck_hits.clone();
    let stop_sync_mock = Arc::new(AtomicBool::new(false));
    let stop_sync_mock_srv = stop_sync_mock.clone();

    let (base, _recorded) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                serde_json::to_vec(&json!({
                    "versions": ["v1.11"],
                    "unstable_features": { "org.matrix.simplified_msc3575": true }
                }))
                .unwrap(),
            );
        }
        if req.path.contains("/sync") {
            // Park Sliding Sync so no sync ticks arrive during the backoff measurement window.
            let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
            while !stop_sync_mock_srv.load(Ordering::SeqCst) && std::time::Instant::now() < deadline
            {
                std::thread::sleep(std::time::Duration::from_millis(10));
            }
            return (200, b"{\"pos\":\"1\",\"rooms\":{},\"lists\":{}}".to_vec());
        }
        if req.path.contains("/messages") {
            messages_hits_srv.fetch_add(1, Ordering::SeqCst);
            return (503, b"{\"errcode\":\"M_UNKNOWN\"}".to_vec());
        }
        if req.path.contains("/account_data/m.fully_read") {
            recheck_hits_srv.fetch_add(1, Ordering::SeqCst);
            return (503, b"{\"errcode\":\"M_UNKNOWN\"}".to_vec());
        }
        (200, b"{}".to_vec())
    })
    .await;

    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId("dev-backoff".into()),
            access_token: "tok-backoff".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            me,
        ),
        1024 * 1024,
    )
    .unwrap();
    let mut room = alkemio_domain::RoomSummary {
        id: room_id,
        matrix_room_id: codec.format_room(room_id),
        kind: alkemio_domain::RoomKind::Direct,
        title: "Backoff Room".into(),
        topic: None,
        avatar_mxc: None,
        avatar_monogram: String::new(),
        avatar_color_index: 0,
        unread_count: 1,
        highlight_count: 0,
        last_message_id: None,
        last_message_preview: None,
        last_message_ts_ms: None,
        typing_actors: vec![],
        typing_names: Vec::new(),
        is_pinned: false,
        is_muted: false,
        is_archived: false,
        is_marked_unread: false,
        draft_text: None,
        peer_presence: None,
        fully_read_event_id: Some(ev_a),
        fully_read_up_to_ts_ms: None,
        peer_read_event_id: None,
        peer_read_up_to_ts_ms: None,
        direct_peer_id: None,
        is_virtual_contributor: false,
        active_call_id: None,
        active_call_participants: vec![],
        active_call_memberships: vec![],
        folder_ids: Vec::new(),
        context: None,
        capabilities: alkemio_domain::RoomCapabilities::default(),
    };
    acct_store.sync_rooms(std::slice::from_ref(&room)).unwrap();
    let snap = acct_store.snapshot_dirty_room(room_id).unwrap().unwrap();
    let _ = acct_store
        .complete_room_reconcile(alkemio_store::RoomReconcileCommit {
            room_id,
            items: &[],
            event_timestamps: &[],
            missing_events: &[ev_a],
            rechecked_fully_read: alkemio_store::FullyReadRecheckOutcome::Confirmed {
                expected_prev: Some(ev_a),
                server_marker: Some(ev_a),
            },
            relation_links: &[],
            redacted_reactions: &[],
            newest_event_id: None,
            expected_fence: Some((snap.membership_gen, snap.dirty_rev)),
            max_event_write_seq: Some(snap.event_write_seq),
            cleared_targets: &snap.dirty_targets,
        })
        .unwrap();
    // Queue BOTH a pending `m.fully_read` recheck AND a dirty timeline room.
    room.fully_read_event_id = Some(ev_c);
    acct_store.sync_rooms(std::slice::from_ref(&room)).unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();
    assert!(acct_store.has_dirty_rooms().unwrap());
    assert!(acct_store.has_fully_read_recheck_rooms().unwrap());

    engine.start_sync().await.unwrap();
    let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(3);
    while (messages_hits.load(Ordering::SeqCst) == 0 || recheck_hits.load(Ordering::SeqCst) == 0)
        && tokio::time::Instant::now() < deadline
    {
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    let m0 = messages_hits.load(Ordering::SeqCst);
    let r0 = recheck_hits.load(Ordering::SeqCst);
    assert!(m0 >= 1 && r0 >= 1, "both workers must attempt initial pass");

    // Sleep well inside the 250ms initial backoff window; cross-worker notifications must NOT
    // bypass retry sleeps and spin either endpoint!
    tokio::time::sleep(std::time::Duration::from_millis(180)).await;
    let m1 = messages_hits.load(Ordering::SeqCst);
    let r1 = recheck_hits.load(Ordering::SeqCst);
    assert!(
        m1 - m0 <= 1 && r1 - r0 <= 1,
        "dual 503 workers must honor retry backoff instead of waking each other in a tight loop (messages {m0}->{m1}, recheck {r0}->{r1})"
    );

    stop_sync_mock.store(true, Ordering::SeqCst);
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn unbundled_messages_replace_folds_on_reconcile_and_persists_across_history_pagination() {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let peer = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let orig_id = MessageId(Uuid::new_v4());
    let edit1_id = MessageId(Uuid::new_v4());
    let edit2_id = MessageId(Uuid::new_v4());
    let reply_id = MessageId(Uuid::new_v4());
    let reply_edit_id = MessageId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();
    let codec_srv = codec.clone();
    // Phase 0: `/messages` returns newer page with ONLY `edit2_id` (ts=3000) + `reply_edit_id` (ts=4000)
    // Phase 1: `/messages` returns older page with `orig_id` (ts=1000) + EARLIER `edit1_id` (ts=2000)
    //          (must NOT overwrite newer `edit2_id`!)
    // Phase 2: `/relations/{orig_id}/m.thread` returns raw unedited `reply_id` (zero `m.replace`
    //          events, matching server-go `timeline_relations.go:72` + `timeline_threads.go:92`!)
    let phase = Arc::new(AtomicUsize::new(0));
    let phase_srv = phase.clone();

    let edit_redacted = Arc::new(AtomicBool::new(false));
    let edit_redacted_srv = edit_redacted.clone();
    let orig_id_enc = orig_id.0.to_string();
    let reply_id_enc = reply_id.0.to_string();

    let (base, _recorded) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                serde_json::to_vec(&json!({
                    "versions": ["v1.11"],
                    "unstable_features": { "org.matrix.simplified_msc3575": true }
                }))
                .unwrap(),
            );
        }
        if req.path.contains("/event/") && req.path.contains(&orig_id_enc) {
            // Match `alkem-io/server-go`'s `ReadConversationContext`, which returns `/event/{id}`
            // WITHOUT bundled `unsigned.m.relations.m.replace`, requiring `/relations/{id}/m.replace`.
            let ev = json!({
                "type": "m.room.message",
                "event_id": codec_srv.format_event(orig_id),
                "sender": codec_srv.format_user(peer),
                "origin_server_ts": 1000,
                "content": { "msgtype": "m.text", "body": "original text" }
            });
            return (200, serde_json::to_vec(&ev).unwrap());
        }
        if req.path.contains("/relations/")
            && req.path.contains(&orig_id_enc)
            && req.path.contains("/m.replace")
        {
            assert!(
                req.path.contains("dir=b"),
                "expected descending dir=b on /relations/m.replace, got {}",
                req.path
            );
            let chunk = if edit_redacted_srv.load(Ordering::SeqCst) {
                vec![]
            } else {
                vec![
                    // Spoofed edit from a different sender with newer timestamp MUST be ignored.
                    json!({
                        "type": "m.room.message",
                        "event_id": codec_srv.format_event(MessageId(Uuid::new_v4())),
                        "sender": codec_srv.format_user(me),
                        "origin_server_ts": 9999,
                        "content": {
                            "msgtype": "m.text",
                            "body": "* spoofed",
                            "m.new_content": { "msgtype": "m.text", "body": "spoofed" },
                            "m.relates_to": {
                                "rel_type": "m.replace",
                                "event_id": codec_srv.format_event(orig_id)
                            }
                        }
                    }),
                    json!({
                        "type": "m.room.message",
                        "event_id": codec_srv.format_event(edit2_id),
                        "sender": codec_srv.format_user(peer),
                        "origin_server_ts": 3000,
                        "content": {
                            "msgtype": "m.text",
                            "body": "* edit 2 newest",
                            "m.new_content": {
                                "msgtype": "m.text",
                                "body": "edit 2 newest",
                                "format": "org.matrix.custom.html",
                                "formatted_body": "<strong>edit 2 newest</strong>"
                            },
                            "m.relates_to": {
                                "rel_type": "m.replace",
                                "event_id": codec_srv.format_event(orig_id)
                            }
                        }
                    }),
                ]
            };
            return (200, serde_json::to_vec(&json!({ "chunk": chunk })).unwrap());
        }
        if req.path.contains("/relations/")
            && req.path.contains(&reply_id_enc)
            && req.path.contains("/m.replace")
        {
            return (
                200,
                serde_json::to_vec(&json!({
                    "chunk": [{
                        "type": "m.room.message",
                        "event_id": codec_srv.format_event(reply_edit_id),
                        "sender": codec_srv.format_user(peer),
                        "origin_server_ts": 4000,
                        "content": {
                            "msgtype": "m.text",
                            "body": "* edited thread reply",
                            "m.new_content": {
                                "msgtype": "m.text",
                                "body": "edited thread reply"
                            },
                            "m.relates_to": {
                                "rel_type": "m.replace",
                                "event_id": codec_srv.format_event(reply_id)
                            }
                        }
                    }]
                }))
                .unwrap(),
            );
        }
        if req.path.contains("/event/") && req.path.contains(&reply_id_enc) {
            let ev = json!({
                "type": "m.room.message",
                "event_id": codec_srv.format_event(reply_id),
                "sender": codec_srv.format_user(peer),
                "origin_server_ts": 3500,
                "content": {
                    "msgtype": "m.text",
                    "body": "original thread reply",
                    "m.relates_to": {
                        "rel_type": "m.thread",
                        "event_id": codec_srv.format_event(orig_id)
                    }
                },
                "unsigned": {
                    "m.relations": {
                        "m.replace": {
                            "type": "m.room.message",
                            "event_id": codec_srv.format_event(reply_edit_id),
                            "sender": codec_srv.format_user(peer),
                            "origin_server_ts": 4000,
                            "content": {
                                "msgtype": "m.text",
                                "body": "* edited thread reply",
                                "m.new_content": {
                                    "msgtype": "m.text",
                                    "body": "edited thread reply"
                                }
                            }
                        }
                    }
                }
            });
            return (200, serde_json::to_vec(&ev).unwrap());
        }
        if req.path.contains("/relations/") && req.path.contains("/m.thread") {
            return (
                200,
                serde_json::to_vec(&json!({
                    "chunk": [{
                        "type": "m.room.message",
                        "event_id": codec_srv.format_event(reply_id),
                        "sender": codec_srv.format_user(peer),
                        "origin_server_ts": 3500,
                        "content": {
                            "msgtype": "m.text",
                            "body": "original thread reply",
                            "m.relates_to": {
                                "rel_type": "m.thread",
                                "event_id": codec_srv.format_event(orig_id)
                            }
                        }
                    }]
                }))
                .unwrap(),
            );
        }
        if req.path.contains("/messages") {
            let chunk = match phase_srv.load(Ordering::SeqCst) {
                0 => vec![
                    json!({
                        "type": "m.room.message",
                        "event_id": codec_srv.format_event(reply_edit_id),
                        "sender": codec_srv.format_user(peer),
                        "origin_server_ts": 4000,
                        "content": {
                            "msgtype": "m.text",
                            "body": "* edited thread reply",
                            "m.new_content": {
                                "msgtype": "m.text",
                                "body": "edited thread reply"
                            },
                            "m.relates_to": {
                                "rel_type": "m.replace",
                                "event_id": codec_srv.format_event(reply_id)
                            }
                        }
                    }),
                    json!({
                        "type": "m.room.message",
                        "event_id": codec_srv.format_event(edit2_id),
                        "sender": codec_srv.format_user(peer),
                        "origin_server_ts": 3000,
                        "content": {
                            "msgtype": "m.text",
                            "body": "* edit 2 newest",
                            "m.new_content": {
                                "msgtype": "m.text",
                                "body": "edit 2 newest",
                                "format": "org.matrix.custom.html",
                                "formatted_body": "<strong>edit 2 newest</strong>"
                            },
                            "m.relates_to": {
                                "rel_type": "m.replace",
                                "event_id": codec_srv.format_event(orig_id)
                            }
                        }
                    }),
                ],
                _ => vec![
                    json!({
                        "type": "m.room.message",
                        "event_id": codec_srv.format_event(edit1_id),
                        "sender": codec_srv.format_user(peer),
                        "origin_server_ts": 2000,
                        "content": {
                            "msgtype": "m.text",
                            "body": "* edit 1 older",
                            "m.new_content": {
                                "msgtype": "m.text",
                                "body": "edit 1 older"
                            },
                            "m.relates_to": {
                                "rel_type": "m.replace",
                                "event_id": codec_srv.format_event(orig_id)
                            }
                        }
                    }),
                    json!({
                        "type": "m.room.message",
                        "event_id": codec_srv.format_event(orig_id),
                        "sender": codec_srv.format_user(peer),
                        "origin_server_ts": 1000,
                        "content": { "msgtype": "m.text", "body": "original text" }
                    }),
                ],
            };
            return (200, serde_json::to_vec(&json!({ "chunk": chunk })).unwrap());
        }
        (200, b"{}".to_vec())
    })
    .await;

    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId("dev-unbundled-edit".into()),
            access_token: "tok-unbundled-edit".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            me,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .sync_rooms(&[alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Peer".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 1,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: None,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        }])
        .unwrap();

    // 0. Cold thread load (empty SQLite `messages` cache, BEFORE any `fetch_room_history` call!)
    //    MUST still resolve the edited thread reply via `/relations/{reply_id}/m.replace`!
    let cold_thread_page = engine
        .fetch_thread_replies(room_id, orig_id, None, 20)
        .await
        .unwrap();
    assert_eq!(cold_thread_page.items.len(), 1);
    assert_eq!(cold_thread_page.items[0].id, reply_id);
    assert!(cold_thread_page.items[0].is_edited);
    assert!(
        matches!(&cold_thread_page.items[0].content, alkemio_domain::MessageContent::Text(b) if b.plain == "edited thread reply"),
        "cold thread load with empty cache must still resolve edited thread replies"
    );

    // 1. Newer history page contains ONLY `edit2_id` (ts=3000) and `reply_edit_id` (ts=4000)
    //    without their original messages -> `fetch_room_history` refreshes both targets
    //    authoritatively via `GET /event/{id}` and persists them without injecting out-of-page
    //    items into `page1.items`.
    let page1 = engine.fetch_room_history(room_id, None, 20).await.unwrap();
    assert!(page1.items.is_empty());
    assert_eq!(page1.persisted_main_item_ids, vec![orig_id]);

    // 2. Older history page contains `orig_id` (ts=1000) + EARLIER `edit1_id` (ts=2000).
    //    Authoritative `GET /event/{orig_id}` returns `"edit 2 newest"`, beating BOTH
    //    `"original text"` and `"edit 1 older"`.
    phase.store(1, Ordering::SeqCst);
    let page2 = engine
        .fetch_room_history(room_id, Some("tok2"), 20)
        .await
        .unwrap();
    assert_eq!(page2.items.len(), 1);
    assert_eq!(page2.items[0].id, orig_id);
    assert_eq!(page2.persisted_main_item_ids, vec![orig_id]);
    assert!(page2.items[0].is_edited);
    assert!(
        matches!(&page2.items[0].content, alkemio_domain::MessageContent::Text(b) if b.plain == "edit 2 newest"),
        "authoritative /event refresh must beat both original and earlier edit on older page"
    );
    let timeline_after = engine.cached_timeline(room_id, None, 20).unwrap();
    assert!(timeline_after[0].is_edited);
    assert!(
        matches!(&timeline_after[0].content, alkemio_domain::MessageContent::Text(b) if b.plain == "edit 2 newest")
    );

    // 3. `fetch_thread_replies` hits `/relations/{orig_id}/m.thread`, which on `server-go`
    //    returns raw unedited `reply_id` with NO `m.replace` events. Refreshing the thread
    //    authoritatively via `GET /event/{reply_id}` preserves `"edited thread reply"` both
    //    on return and in SQLite (works identically for pre-upgrade DBs too).
    let thread_page = engine
        .fetch_thread_replies(room_id, orig_id, None, 20)
        .await
        .unwrap();
    assert_eq!(thread_page.items.len(), 1);
    assert_eq!(thread_page.items[0].id, reply_id);
    assert!(thread_page.items[0].is_edited);
    assert!(
        matches!(&thread_page.items[0].content, alkemio_domain::MessageContent::Text(b) if b.plain == "edited thread reply"),
        "thread refresh must not overwrite or lose edited thread reply content"
    );
    let cached_thread = engine.cached_thread(room_id, orig_id, 20).unwrap();
    assert_eq!(cached_thread.len(), 1);
    assert!(cached_thread[0].is_edited);
    assert!(
        matches!(&cached_thread[0].content, alkemio_domain::MessageContent::Text(b) if b.plain == "edited thread reply")
    );
    // Refreshing the thread a second time STILL preserves the cached edited reply.
    let thread_page_2 = engine
        .fetch_thread_replies(room_id, orig_id, None, 20)
        .await
        .unwrap();
    assert!(thread_page_2.items[0].is_edited);
    assert!(
        matches!(&thread_page_2.items[0].content, alkemio_domain::MessageContent::Text(b) if b.plain == "edited thread reply")
    );

    // 4. Redacting the edit on the server causes `GET /event/{orig_id}` to return the unedited
    //    original; even when a stale `/messages` page still mentions an earlier `m.replace`,
    //    authoritative refresh clears the edit cleanly without resurrecting edited text.
    edit_redacted.store(true, Ordering::SeqCst);
    let page_after_redact = engine
        .fetch_room_history(room_id, Some("tok2"), 20)
        .await
        .unwrap();
    assert_eq!(page_after_redact.items.len(), 1);
    assert!(!page_after_redact.items[0].is_edited);
    assert!(
        matches!(&page_after_redact.items[0].content, alkemio_domain::MessageContent::Text(b) if b.plain == "original text"),
        "redacted edit must clear cleanly to original text via authoritative /event refresh"
    );
    let timeline_final = engine.cached_timeline(room_id, None, 20).unwrap();
    assert!(!timeline_final[0].is_edited);
    assert!(
        matches!(&timeline_final[0].content, alkemio_domain::MessageContent::Text(b) if b.plain == "original text")
    );

    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn failing_replace_lookup_does_not_block_timeline_commit_and_retries_out_of_lock() {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let peer = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let msg1_id = MessageId(Uuid::new_v4());
    let msg2_id = MessageId(Uuid::new_v4());
    let edit1_id = MessageId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();
    let codec_srv = codec.clone();
    let msg1_enc = msg1_id.0.to_string();
    let fail_replace = Arc::new(AtomicBool::new(true));
    let fail_replace_srv = fail_replace.clone();

    let (base, _recorded) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                serde_json::to_vec(&json!({
                    "versions": ["v1.11"],
                    "unstable_features": { "org.matrix.simplified_msc3575": true }
                }))
                .unwrap(),
            );
        }
        if req.path.contains("/messages") {
            return (
                200,
                serde_json::to_vec(&json!({
                    "chunk": [
                        {
                            "type": "m.room.message",
                            "event_id": codec_srv.format_event(msg2_id),
                            "sender": codec_srv.format_user(peer),
                            "origin_server_ts": 3000,
                            "content": { "msgtype": "m.text", "body": "unrelated fresh message" }
                        },
                        {
                            "type": "m.room.message",
                            "event_id": codec_srv.format_event(edit1_id),
                            "sender": codec_srv.format_user(peer),
                            "origin_server_ts": 2000,
                            "content": {
                                "msgtype": "m.text",
                                "body": "* msg1 edited",
                                "m.new_content": { "msgtype": "m.text", "body": "msg1 edited" },
                                "m.relates_to": {
                                    "rel_type": "m.replace",
                                    "event_id": codec_srv.format_event(msg1_id)
                                }
                            }
                        },
                        {
                            "type": "m.room.message",
                            "event_id": codec_srv.format_event(msg1_id),
                            "sender": codec_srv.format_user(peer),
                            "origin_server_ts": 1000,
                            "content": { "msgtype": "m.text", "body": "msg1 original" }
                        }
                    ]
                }))
                .unwrap(),
            );
        }
        if req.path.contains("/event/") && req.path.contains(&msg1_enc) {
            return (
                200,
                serde_json::to_vec(&json!({
                    "type": "m.room.message",
                    "event_id": codec_srv.format_event(msg1_id),
                    "sender": codec_srv.format_user(peer),
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "msg1 original" }
                }))
                .unwrap(),
            );
        }
        if req.path.contains("/relations/")
            && req.path.contains(&msg1_enc)
            && req.path.contains("/m.replace")
        {
            if fail_replace_srv.load(Ordering::SeqCst) {
                return (
                    503,
                    b"{\"errcode\":\"M_UNKNOWN\",\"error\":\"replace unavailable\"}".to_vec(),
                );
            }
            return (
                200,
                serde_json::to_vec(&json!({
                    "chunk": [{
                        "type": "m.room.message",
                        "event_id": codec_srv.format_event(edit1_id),
                        "sender": codec_srv.format_user(peer),
                        "origin_server_ts": 2000,
                        "content": {
                            "msgtype": "m.text",
                            "body": "* msg1 edited",
                            "m.new_content": { "msgtype": "m.text", "body": "msg1 edited" },
                            "m.relates_to": {
                                "rel_type": "m.replace",
                                "event_id": codec_srv.format_event(msg1_id)
                            }
                        }
                    }]
                }))
                .unwrap(),
            );
        }
        (200, b"{}".to_vec())
    })
    .await;

    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId("dev-503-replace".into()),
            access_token: "tok-503-replace".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            me,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .sync_rooms(&[alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Peer".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 1,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: None,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        }])
        .unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();

    // 1. `/relations/{msg1}/m.replace` returns 503, yet BOTH already-fetched timeline messages
    //    MUST commit immediately and `msg1` stays queued in `room_pending_edit_refreshes`!
    engine.reconcile_pending_rooms().await.unwrap();
    let tl_during_503 = engine.cached_timeline(room_id, None, 20).unwrap();
    assert_eq!(
        tl_during_503.len(),
        2,
        "503 on /m.replace must NOT abort already-fetched timeline commits"
    );
    assert!(tl_during_503.iter().any(|m| m.id == msg2_id));
    assert!(!acct_store.has_dirty_rooms().unwrap());
    assert!(acct_store.has_pending_edit_refreshes().unwrap());

    // 2. Once `/relations/{msg1}/m.replace` recovers, the out-of-lock edit pass converges `msg1`
    //    to `"msg1 edited"` cleanly!
    fail_replace.store(false, Ordering::SeqCst);
    engine.reconcile_pending_rooms().await.unwrap();
    let tl_after = engine.cached_timeline(room_id, None, 20).unwrap();
    let msg1 = tl_after.iter().find(|m| m.id == msg1_id).unwrap();
    assert!(msg1.is_edited);
    assert!(matches!(
        &msg1.content,
        alkemio_domain::MessageContent::Text(b) if b.plain == "msg1 edited"
    ));
    assert!(!acct_store.has_pending_edit_refreshes().unwrap());

    // 3. A 503 on `/relations/{msg1}/m.replace` during a foreground `fetch_room_history` /
    //    `fetch_thread_replies` MUST NOT discard the page, MUST preserve already-cached edited
    //    text, and MUST queue a background edit refresh for convergence.
    fail_replace.store(true, Ordering::SeqCst);
    let hist_during_503 = engine.fetch_room_history(room_id, None, 20).await.unwrap();
    assert_eq!(hist_during_503.items.len(), 2);
    let hist_msg1 = hist_during_503
        .items
        .iter()
        .find(|m| m.id == msg1_id)
        .unwrap();
    assert!(hist_msg1.is_edited);
    assert!(matches!(
        &hist_msg1.content,
        alkemio_domain::MessageContent::Text(b) if b.plain == "msg1 edited"
    ));
    assert!(acct_store.has_pending_edit_refreshes().unwrap());

    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn reconcile_applies_messages_redaction_immediately_even_when_event_lookup_returns_503() {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let peer = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let parent_id = MessageId(Uuid::new_v4());
    let edit_id = MessageId(Uuid::new_v4());
    let redaction_ev_id = MessageId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();
    let codec_srv = codec.clone();

    let (base, _recorded) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                serde_json::to_vec(&json!({
                    "versions": ["v1.11"],
                    "unstable_features": { "org.matrix.simplified_msc3575": true }
                }))
                .unwrap(),
            );
        }
        if req.path.contains("/messages") {
            if req.path.contains("from=page-2-token") {
                // Page 2 returns HTTP 403 (simulating room departure mid-pagination):
                // page 1's redaction MUST ALREADY have been committed before page 2!
                return (
                    403,
                    serde_json::to_vec(&json!({
                        "errcode": "M_FORBIDDEN",
                        "error": "not in room"
                    }))
                    .unwrap(),
                );
            }
            // Page 1 returns ONLY the explicit `m.room.redaction` targeting `edit_id`
            // plus a pagination token `end: "page-2-token"` so incremental catch-up requests page 2.
            return (
                200,
                serde_json::to_vec(&json!({
                    "chunk": [{
                        "type": "m.room.redaction",
                        "event_id": codec_srv.format_event(redaction_ev_id),
                        "sender": codec_srv.format_user(peer),
                        "origin_server_ts": 5000,
                        "redacts": codec_srv.format_event(edit_id),
                        "content": {}
                    }],
                    "end": "page-2-token"
                }))
                .unwrap(),
            );
        }
        if req.path.contains("/event/") || req.path.contains("/relations/") {
            // Follow-up `/event/{id}` and `/relations/.../m.replace` fail with HTTP 503!
            return (
                503,
                serde_json::to_vec(&json!({
                    "errcode": "M_UNKNOWN",
                    "error": "upstream unavailable"
                }))
                .unwrap(),
            );
        }
        (200, b"{}".to_vec())
    })
    .await;

    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId("dev-redaction-503".into()),
            access_token: "tok-redaction-503".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            me,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .sync_rooms(&[alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Redaction 503 Room".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: Some(parent_id),
            last_message_preview: Some("SECRET EDITED BODY".into()),
            last_message_ts_ms: Some(2000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        }])
        .unwrap();
    let seed_fence = acct_store.snapshot_room_read_fence(room_id).unwrap();
    let cached_parent = alkemio_domain::TimelineItem {
        id: parent_id,
        matrix_event_id: codec.format_event(parent_id),
        room_id,
        sender_id: peer,
        sender_name: None,
        sender_avatar_mxc: None,
        sender_avatar_monogram: String::new(),
        sender_avatar_color_index: 0,
        sender_is_virtual_contributor: false,
        timestamp_ms: 2000,
        content: alkemio_domain::MessageContent::Text(alkemio_domain::MessageBody {
            plain: "SECRET EDITED BODY".into(),
            html: None,
            mentions: Default::default(),
        }),
        is_edited: true,
        reply_to: None,
        thread_root_id: None,
        thread_summary: None,
        reactions: Vec::new(),
        send_state: alkemio_domain::SendState::Sent,
        local_echo_id: None,
        server_ts_observed: true,
    };
    let _ = acct_store
        .upsert_messages_batch_fenced(
            room_id,
            seed_fence,
            std::slice::from_ref(&cached_parent),
            &std::collections::HashMap::from([(parent_id, edit_id)]),
            &std::collections::HashMap::new(),
            &std::collections::HashSet::from([parent_id]),
            &[],
        )
        .unwrap();
    // Establish `last_synced_event_id = Some(parent_id)` so catch-up paginates into page 2
    // (which returns HTTP 403), proving page 1's redaction committed BEFORE requesting page 2!
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();
    let anchor_snap = acct_store.snapshot_dirty_room(room_id).unwrap().unwrap();
    let _ = acct_store
        .complete_room_reconcile(alkemio_store::RoomReconcileCommit {
            room_id,
            items: &[],
            event_timestamps: &[],
            missing_events: &[],
            rechecked_fully_read: alkemio_store::FullyReadRecheckOutcome::NotRequested,
            relation_links: &[],
            redacted_reactions: &[],
            newest_event_id: Some(parent_id),
            expected_fence: Some((anchor_snap.membership_gen, anchor_snap.dirty_rev)),
            max_event_write_seq: Some(anchor_snap.event_write_seq),
            cleared_targets: &anchor_snap.dirty_targets,
        })
        .unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();

    // Run reconciliation: page 1 delivers the explicit `m.room.redaction`, then page 2 returns
    // HTTP 403 so reconciliation exits immediately. Page 1's redaction MUST ALREADY have
    // suppressed the deleted edit body in SQLite and cleared the room preview!
    engine.reconcile_pending_rooms().await.unwrap();

    let tl = engine.cached_timeline(room_id, None, 20).unwrap();
    assert_eq!(tl.len(), 1);
    assert!(
        !tl[0].is_edited
            && matches!(&tl[0].content, alkemio_domain::MessageContent::Text(b) if b.plain.is_empty()),
        "deleted edit body must be suppressed immediately before page 2 returns 403"
    );
    let rooms = engine
        .cached_conversations(&alkemio_domain::ChatFilter::All, false)
        .unwrap();
    assert_eq!(
        rooms[0].last_message_preview, None,
        "room preview matching deleted edit must be cleared immediately before page 2 returns 403"
    );

    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn reconcile_merges_fresh_reactions_and_thread_summary_onto_cached_edited_messages_when_replace_returns_503()
 {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let peer = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let msg_in_page_id = MessageId(Uuid::new_v4());
    let msg_in_page_edit_id = MessageId(Uuid::new_v4());
    let msg_off_page_id = MessageId(Uuid::new_v4());
    let msg_off_page_edit_id = MessageId(Uuid::new_v4());
    let reply_id = MessageId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();
    let codec_srv = codec.clone();
    let off_page_enc = msg_off_page_id.0.to_string();

    let (base, _recorded) = spawn_mock(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                serde_json::to_vec(&json!({
                    "versions": ["v1.11"],
                    "unstable_features": { "org.matrix.simplified_msc3575": true }
                }))
                .unwrap(),
            );
        }
        if req.path.contains("/relations/") && req.path.contains("/m.replace") {
            return (
                503,
                serde_json::to_vec(&json!({
                    "errcode": "M_UNKNOWN",
                    "error": "replace lookup unavailable"
                }))
                .unwrap(),
            );
        }
        if req.path.contains("/messages") {
            // `/messages` returns unbundled `msg_in_page_id` carrying fresh `reactions` (`🔥: 5`)
            // and fresh `thread_summary` (`reply_count = 2`).
            return (
                200,
                serde_json::to_vec(&json!({
                    "chunk": [{
                        "type": "m.room.message",
                        "event_id": codec_srv.format_event(msg_in_page_id),
                        "sender": codec_srv.format_user(peer),
                        "origin_server_ts": 2000,
                        "content": { "msgtype": "m.text", "body": "raw unedited original" },
                        "unsigned": {
                            "m.relations": {
                                "m.annotation": {
                                    "chunk": [{ "type": "m.reaction", "key": "🔥", "count": 5 }]
                                },
                                "m.thread": {
                                    "count": 2,
                                    "latest_event": {
                                        "event_id": codec_srv.format_event(reply_id),
                                        "origin_server_ts": 3000
                                    }
                                }
                            }
                        }
                    }]
                }))
                .unwrap(),
            );
        }
        if req.path.contains("/event/") && req.path.contains(&off_page_enc) {
            // `/event/{msg_off_page_id}` returns unbundled message with fresh `🎉: 3` reactions!
            return (
                200,
                serde_json::to_vec(&json!({
                    "type": "m.room.message",
                    "event_id": codec_srv.format_event(msg_off_page_id),
                    "sender": codec_srv.format_user(peer),
                    "origin_server_ts": 1000,
                    "content": { "msgtype": "m.text", "body": "off-page raw original" },
                    "unsigned": {
                        "m.relations": {
                            "m.annotation": {
                                "chunk": [{ "type": "m.reaction", "key": "🎉", "count": 3 }]
                            }
                        }
                    }
                }))
                .unwrap(),
            );
        }
        (200, b"{}".to_vec())
    })
    .await;

    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId("dev-reconcile-meta-503".into()),
            access_token: "tok-reconcile-meta-503".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let acct_store = alkemio_store::LocalStore::open(
        &alkemio_core::account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            me,
        ),
        1024 * 1024,
    )
    .unwrap();
    acct_store
        .sync_rooms(&[alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Meta 503 Room".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: Some(msg_in_page_id),
            last_message_preview: Some("verified in-page edit".into()),
            last_message_ts_ms: Some(2000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        }])
        .unwrap();
    let seed_fence = acct_store.snapshot_room_read_fence(room_id).unwrap();
    let make_edited = |id: MessageId, ts: i64, text: &str| alkemio_domain::TimelineItem {
        id,
        matrix_event_id: codec.format_event(id),
        room_id,
        sender_id: peer,
        sender_name: None,
        sender_avatar_mxc: None,
        sender_avatar_monogram: String::new(),
        sender_avatar_color_index: 0,
        sender_is_virtual_contributor: false,
        timestamp_ms: ts,
        content: alkemio_domain::MessageContent::Text(alkemio_domain::MessageBody {
            plain: text.into(),
            html: None,
            mentions: Default::default(),
        }),
        is_edited: true,
        reply_to: None,
        thread_root_id: None,
        thread_summary: None,
        reactions: Vec::new(),
        send_state: alkemio_domain::SendState::Sent,
        local_echo_id: None,
        server_ts_observed: true,
    };
    let _ = acct_store
        .upsert_messages_batch_fenced(
            room_id,
            seed_fence,
            &[
                make_edited(msg_off_page_id, 1000, "verified off-page edit"),
                make_edited(msg_in_page_id, 2000, "verified in-page edit"),
            ],
            &std::collections::HashMap::from([
                (msg_in_page_id, msg_in_page_edit_id),
                (msg_off_page_id, msg_off_page_edit_id),
            ]),
            &std::collections::HashMap::new(),
            &std::collections::HashSet::from([msg_in_page_id, msg_off_page_id]),
            &[],
        )
        .unwrap();
    acct_store.mark_rooms_dirty(&[room_id]).unwrap();
    acct_store
        .mark_dirty_targets(&[(room_id, msg_off_page_id)])
        .unwrap();

    // Run reconciliation while `/m.replace` returns 503: BOTH the `/messages` in-page edited
    // message AND the `/event/{id}` off-page edited message MUST keep their verified edit bodies
    // AND immediately receive their fresh reactions + thread_summary!
    engine.reconcile_pending_rooms().await.unwrap();

    let in_page = acct_store
        .get_message(room_id, msg_in_page_id)
        .unwrap()
        .unwrap();
    assert!(
        in_page.is_edited
            && matches!(&in_page.content, alkemio_domain::MessageContent::Text(b) if b.plain == "verified in-page edit"),
        "in-page cached edit body must be preserved during /m.replace 503"
    );
    assert_eq!(in_page.reactions.len(), 1);
    assert_eq!(in_page.reactions[0].key, "🔥");
    assert_eq!(in_page.reactions[0].count, 5);
    assert_eq!(
        in_page.thread_summary.as_ref().map(|t| t.reply_count),
        Some(2)
    );

    let off_page = acct_store
        .get_message(room_id, msg_off_page_id)
        .unwrap()
        .unwrap();
    assert!(
        off_page.is_edited
            && matches!(&off_page.content, alkemio_domain::MessageContent::Text(b) if b.plain == "verified off-page edit"),
        "off-page cached edit body must be preserved during /m.replace 503"
    );
    assert_eq!(off_page.reactions.len(), 1);
    assert_eq!(off_page.reactions[0].key, "🎉");
    assert_eq!(off_page.reactions[0].count, 3);
    assert!(acct_store.has_pending_edit_refreshes().unwrap());

    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn logout_handle_binds_retry_even_when_session_b_queues_before_a_retries() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();

    let a_first_500 = Arc::new(AtomicBool::new(true));
    let b_logout_started = Arc::new(tokio::sync::Notify::new());
    let b_logout_release = Arc::new(tokio::sync::Notify::new());

    let a_first_srv = a_first_500.clone();
    let b_started_srv = b_logout_started.clone();
    let b_release_srv = b_logout_release.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let a_first = a_first_srv.clone();
            let b_started = b_started_srv.clone();
            let b_release = b_release_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                if n == 0 {
                    return;
                }
                let req = String::from_utf8_lossy(&buf[..n]).to_string();
                let auth = req
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("authorization")
                            .then(|| v.trim().to_string())
                    })
                    .unwrap_or_default();

                let (status, body) = if auth == "Bearer at-a" {
                    if a_first.swap(false, Ordering::SeqCst) {
                        (500, r#"{"error":"transient"}"#)
                    } else {
                        (200, "{}")
                    }
                } else if auth == "Bearer at-b" {
                    b_started.notify_one();
                    b_release.notified().await;
                    (200, "{}")
                } else {
                    (404, "{}")
                };

                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                format!("127.0.0.1:{port}"),
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );

    let actor_a = ActorId(Uuid::new_v4());
    let actor_b = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: actor_a,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", actor_a.0),
            device_id: DeviceId("dev-a".into()),
            access_token: "at-a".into(),
            refresh_token: Some("rt-a".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();

    // 1. Session A begins logout and its first `finish_logout` fails transiently (HTTP 500),
    //    leaving A queued in `pending_matrix_logouts`.
    let handle_a = engine.begin_logout().await.unwrap();
    assert!(engine.finish_logout(&handle_a).await.is_err());

    // 2. BEFORE A even starts retrying, Session B signs in, queues a higher-seq logout, and
    //    pauses mid-flight inside B's `/logout`.
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: actor_b,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", actor_b.0),
            device_id: DeviceId("dev-b".into()),
            access_token: "at-b".into(),
            refresh_token: Some("rt-b".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();
    let handle_b = engine.begin_logout().await.unwrap();
    let engine_b = engine.clone();
    let handle_b_task = handle_b.clone();
    let logout_b_task = tokio::spawn(async move { engine_b.finish_logout(&handle_b_task).await });
    b_logout_started.notified().await;

    // 3. Now A retries `finish_logout(&handle_a)` while BOTH A and B are in the queue and B is
    //    paused: A MUST complete immediately without awaiting B and return ONLY A's credentials!
    let a_revoked = tokio::time::timeout(
        std::time::Duration::from_secs(3),
        engine.finish_logout(&handle_a),
    )
    .await
    .expect("A's retry must not block on B's paused logout")
    .expect("A's retry should succeed")
    .expect("A's retry should return A's confirmed session");
    assert_eq!(a_revoked.actor_id, actor_a);
    assert_eq!(a_revoked.access_token, "at-a");
    assert_eq!(a_revoked.refresh_token.as_deref(), Some("rt-a"));
    assert!(
        !logout_b_task.is_finished(),
        "B's logout must still be in flight"
    );

    // 4. Release B's logout and verify it returns B's credentials.
    b_logout_release.notify_one();
    let b_revoked = logout_b_task
        .await
        .unwrap()
        .expect("logout B should succeed")
        .expect("logout B should return B's confirmed session");
    assert_eq!(b_revoked.actor_id, actor_b);
    assert_eq!(b_revoked.access_token, "at-b");
    assert_eq!(b_revoked.refresh_token.as_deref(), Some("rt-b"));

    srv.abort();
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn logout_handle_preserves_confirmed_matrix_logout_across_late_orphan_push_retry() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();

    let sub_id = Uuid::new_v4();
    let sub_started = Arc::new(tokio::sync::Notify::new());
    let sub_release = Arc::new(tokio::sync::Notify::new());
    let unsub_attempts = Arc::new(std::sync::atomic::AtomicUsize::new(0));

    let sub_started_srv = sub_started.clone();
    let sub_release_srv = sub_release.clone();
    let unsub_attempts_srv = unsub_attempts.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let sub_started = sub_started_srv.clone();
            let sub_release = sub_release_srv.clone();
            let unsub_attempts = unsub_attempts_srv.clone();
            tokio::spawn(async move {
                let mut raw = Vec::new();
                let mut tmp_buf = [0u8; 4096];
                let mut header_end: Option<usize> = None;
                let mut content_len: usize = 0;
                loop {
                    let n = socket.read(&mut tmp_buf).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw.extend_from_slice(&tmp_buf[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        header_end = Some(pos + 4);
                        let headers = String::from_utf8_lossy(&raw[..pos]);
                        content_len = headers
                            .lines()
                            .find_map(|l| {
                                let (k, v) = l.split_once(':')?;
                                k.eq_ignore_ascii_case("content-length")
                                    .then(|| v.trim().parse::<usize>().ok())
                                    .flatten()
                            })
                            .unwrap_or(0);
                    }
                    if let Some(end) = header_end
                        && raw.len() >= end + content_len
                    {
                        break;
                    }
                }
                if raw.is_empty() {
                    return;
                }
                let req = String::from_utf8_lossy(&raw).to_string();
                let path = req
                    .lines()
                    .next()
                    .and_then(|l| l.split_whitespace().nth(1))
                    .unwrap_or("");

                let (status, body) = if path == "/_matrix/client/v3/logout" {
                    (200, "{}".to_string())
                } else if path == "/graphql" && req.contains("unsubscribePush") {
                    let hit = unsub_attempts.fetch_add(1, Ordering::SeqCst);
                    // Fail BOTH the orphan inline attempt (hit 0) and first logout drain (hit 1),
                    // then succeed on the retry (hit 2)!
                    if hit < 2 {
                        (500, r#"{"error":"transient push glitch"}"#.to_string())
                    } else {
                        (200, r#"{"data":{"unsubscribePush":true}}"#.to_string())
                    }
                } else if path == "/graphql" && req.contains("subscribePush") {
                    sub_started.notify_one();
                    sub_release.notified().await;
                    (
                        200,
                        format!(
                            r#"{{"data":{{"subscribePush":{{"id":"{sub_id}","transport":"apns","status":"ACTIVE","userAgent":null}}}}}}"#
                        ),
                    )
                } else {
                    (404, "{}".to_string())
                };

                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                format!("127.0.0.1:{port}"),
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );

    let actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", actor.0),
            device_id: DeviceId("dev-late-push".into()),
            access_token: "late-push-at".into(),
            refresh_token: Some("late-push-rt".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();

    // 1. Start `register_push_token` and pause it mid-request.
    let engine_reg = engine.clone();
    let reg_task = tokio::spawn(async move {
        engine_reg
            .register_push_token(
                alkemio_domain::PushTransport::Apns,
                "apns-token-late",
                Some("test"),
            )
            .await
    });
    sub_started.notified().await;

    // 2. Begin logout while `subscribePush` is still in flight, then release `subscribePush` so it
    //    finishes after local sign-out and queues a late orphan `PendingPushUnsubscribe` that fails 500.
    let handle = engine.begin_logout().await.unwrap();
    let engine_finish = engine.clone();
    let handle_attempt1 = handle.clone();
    let attempt1_task =
        tokio::spawn(async move { engine_finish.finish_logout(&handle_attempt1).await });
    sub_release.notify_one();
    assert!(reg_task.await.unwrap().is_err());

    // Attempt 1 succeeds on Matrix `/logout` (removing the Matrix entry) but fails on the late
    // orphan push unsubscribe.
    assert!(attempt1_task.await.unwrap().is_err());

    // 3. Retry `finish_logout(&handle)`: push cleanup succeeds and `handle` MUST still return the
    //    confirmed revoked Matrix session!
    let revoked = engine
        .finish_logout(&handle)
        .await
        .expect("retry finishing late orphan push should succeed")
        .expect("confirmed Matrix logout session must be preserved across late push retry");
    assert_eq!(revoked.actor_id, actor);
    assert_eq!(revoked.access_token, "late-push-at");
    assert_eq!(revoked.refresh_token.as_deref(), Some("late-push-rt"));
    assert_eq!(unsub_attempts.load(Ordering::SeqCst), 3);

    srv.abort();
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn logout_handle_returns_none_after_unconfirmed_unauthenticated_logout() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();
    let base_srv = base.to_string();

    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let base_url = base_srv.trim_end_matches('/').to_string();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                if n == 0 {
                    return;
                }
                let req = String::from_utf8_lossy(&buf[..n]).to_string();
                let path = req
                    .lines()
                    .next()
                    .and_then(|l| l.split_whitespace().nth(1))
                    .unwrap_or("");

                let (status, body) = if path == "/_matrix/client/v1/auth_metadata" {
                    (
                        200,
                        format!(
                            r#"{{"issuer":"{base_url}/","authorization_endpoint":"{base_url}/oauth2/auth","token_endpoint":"{base_url}/oauth2/token"}}"#
                        ),
                    )
                } else if path == "/oauth2/token" {
                    (400, r#"{"error":"invalid_grant"}"#.to_string())
                } else if path == "/_matrix/client/v3/logout" {
                    (
                        401,
                        r#"{"errcode":"M_UNKNOWN_TOKEN","error":"expired"}"#.to_string(),
                    )
                } else {
                    (404, "{}".to_string())
                };

                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            format!("127.0.0.1:{port}"),
            tmp.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();

    let actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", actor.0),
            device_id: DeviceId("dev-unauth".into()),
            access_token: "stale-at".into(),
            refresh_token: Some("spent-rt".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();

    // 1. Terminal `Unauthenticated` fails revocation and removes the entry without confirming it.
    let handle = engine.begin_logout().await.unwrap();
    let err = engine
        .finish_logout(&handle)
        .await
        .expect_err("unconfirmed Unauthenticated logout must error");
    assert!(
        matches!(err, alkemio_domain::DomainError::Unauthenticated(_)),
        "expected Unauthenticated, got {err:?}"
    );

    // 2. Subsequent `finish_logout(&handle)` drains an empty queue and MUST return `Ok(None)` —
    //    never `Ok(Some(...))` for the unconfirmed grant!
    let second = engine
        .finish_logout(&handle)
        .await
        .expect("subsequent empty drain should return Ok(None)");
    assert!(
        second.is_none(),
        "unconfirmed revocation must never be reported as Some(session): {second:?}"
    );

    srv.abort();
    // Shutdown surfaces the preserved ambiguous-revocation warning as expected.
    let _ = engine.shutdown().await;
}

#[tokio::test]
async fn logout_handle_retry_not_blocked_by_same_account_relogin_stalled_push_work() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();

    let a_first_500 = Arc::new(AtomicBool::new(true));
    let b_sub_started = Arc::new(tokio::sync::Notify::new());
    let b_sub_release = Arc::new(tokio::sync::Notify::new());

    let a_first_srv = a_first_500.clone();
    let b_started_srv = b_sub_started.clone();
    let b_release_srv = b_sub_release.clone();
    let sub_id = Uuid::new_v4();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let a_first = a_first_srv.clone();
            let b_started = b_started_srv.clone();
            let b_release = b_release_srv.clone();
            tokio::spawn(async move {
                let mut raw = Vec::new();
                let mut tmp_buf = [0u8; 4096];
                let mut header_end: Option<usize> = None;
                let mut content_len: usize = 0;
                loop {
                    let n = socket.read(&mut tmp_buf).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw.extend_from_slice(&tmp_buf[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        header_end = Some(pos + 4);
                        let headers = String::from_utf8_lossy(&raw[..pos]);
                        content_len = headers
                            .lines()
                            .find_map(|l| {
                                let (k, v) = l.split_once(':')?;
                                k.eq_ignore_ascii_case("content-length")
                                    .then(|| v.trim().parse::<usize>().ok())
                                    .flatten()
                            })
                            .unwrap_or(0);
                    }
                    if let Some(end) = header_end
                        && raw.len() >= end + content_len
                    {
                        break;
                    }
                }
                if raw.is_empty() {
                    return;
                }
                let req = String::from_utf8_lossy(&raw).to_string();
                let path = req
                    .lines()
                    .next()
                    .and_then(|l| l.split_whitespace().nth(1))
                    .unwrap_or("");
                let auth = req
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("authorization")
                            .then(|| v.trim().to_string())
                    })
                    .unwrap_or_default();

                let (status, body) = if path == "/_matrix/client/v3/logout" && auth == "Bearer at-a"
                {
                    if a_first.swap(false, Ordering::SeqCst) {
                        (500, r#"{"error":"transient"}"#.to_string())
                    } else {
                        (200, "{}".to_string())
                    }
                } else if path == "/_matrix/client/v3/logout" {
                    (200, "{}".to_string())
                } else if path == "/graphql" && req.contains("unsubscribePush") {
                    (200, r#"{"data":{"unsubscribePush":true}}"#.to_string())
                } else if path == "/graphql" && req.contains("subscribePush") {
                    b_started.notify_one();
                    b_release.notified().await;
                    (
                        200,
                        format!(
                            r#"{{"data":{{"subscribePush":{{"id":"{sub_id}","transport":"apns","status":"ACTIVE","userAgent":null}}}}}}"#
                        ),
                    )
                } else {
                    (404, "{}".to_string())
                };

                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                format!("127.0.0.1:{port}"),
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );

    // Same account `actor` signs in as Session A, begins logout, and fails attempt 1 with 500.
    let same_actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: same_actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", same_actor.0),
            device_id: DeviceId("dev-same-a".into()),
            access_token: "at-a".into(),
            refresh_token: Some("rt-a".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();
    let handle_a = engine.begin_logout().await.unwrap();
    assert!(engine.finish_logout(&handle_a).await.is_err());

    // Re-sign in under the EXACT SAME account (Session B) and start a stalled `register_push_token`.
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: same_actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", same_actor.0),
            device_id: DeviceId("dev-same-b".into()),
            access_token: "at-b".into(),
            refresh_token: Some("rt-b".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();
    let engine_reg = engine.clone();
    let reg_b_task = tokio::spawn(async move {
        engine_reg
            .register_push_token(
                alkemio_domain::PushTransport::Apns,
                "apns-same-actor-b",
                Some("test"),
            )
            .await
    });
    b_sub_started.notified().await;

    // Retrying `finish_logout(&handle_a)` MUST complete immediately without blocking on Session B's
    // stalled push registration for the same account!
    let revoked_a = tokio::time::timeout(
        std::time::Duration::from_secs(3),
        engine.finish_logout(&handle_a),
    )
    .await
    .expect("Session A logout retry must not block on same-account Session B stalled push work")
    .expect("Session A logout retry should succeed")
    .expect("Session A logout retry should return A's confirmed session");
    assert_eq!(revoked_a.access_token, "at-a");
    assert_eq!(revoked_a.refresh_token.as_deref(), Some("rt-a"));
    assert!(
        !reg_b_task.is_finished(),
        "Session B push registration should still be stalled"
    );

    b_sub_release.notify_one();
    let _ = reg_b_task.await.unwrap().unwrap();
    engine.logout().await.unwrap();
    srv.abort();
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn logout_handle_rejects_cross_engine_finish_without_draining_target_engine() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();

    let logout_auths = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
    let logout_auths_srv = logout_auths.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let auths = logout_auths_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                if n == 0 {
                    return;
                }
                let req = String::from_utf8_lossy(&buf[..n]).to_string();
                let auth = req
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("authorization")
                            .then(|| v.trim().to_string())
                    })
                    .unwrap_or_default();
                auths.lock().unwrap().push(auth);
                let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}";
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let tmp_a = tempfile::tempdir().unwrap();
    let tmp_b = tempfile::tempdir().unwrap();
    let engine_a = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            format!("127.0.0.1:{port}"),
            tmp_a.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    let engine_b = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            format!("127.0.0.1:{port}"),
            tmp_b.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();

    let actor_a = ActorId(Uuid::new_v4());
    let actor_b = ActorId(Uuid::new_v4());
    engine_a
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: actor_a,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", actor_a.0),
            device_id: DeviceId("dev-eng-a".into()),
            access_token: "eng-a-at".into(),
            refresh_token: Some("eng-a-rt".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();
    engine_b
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: actor_b,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", actor_b.0),
            device_id: DeviceId("dev-eng-b".into()),
            access_token: "eng-b-at".into(),
            refresh_token: Some("eng-b-rt".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();

    // Both engines begin logout and assign `matrix_seq = 1`.
    let handle_a = engine_a.begin_logout().await.unwrap();
    let handle_b = engine_b.begin_logout().await.unwrap();

    // Passing engine A's handle to engine B MUST be rejected before draining B's pending logout!
    let err = engine_b
        .finish_logout(&handle_a)
        .await
        .expect_err("wrong-engine LogoutHandle must be rejected");
    assert!(
        matches!(err, alkemio_domain::DomainError::InvalidConfig(_)),
        "expected InvalidConfig, got {err:?}"
    );
    assert!(
        logout_auths.lock().unwrap().is_empty(),
        "rejected cross-engine handle must not drain target engine's pending logout"
    );

    // Finishing each handle on its own owning engine succeeds and returns its own credentials.
    let revoked_a = engine_a.finish_logout(&handle_a).await.unwrap().unwrap();
    let revoked_b = engine_b.finish_logout(&handle_b).await.unwrap().unwrap();
    assert_eq!(revoked_a.access_token, "eng-a-at");
    assert_eq!(revoked_b.access_token, "eng-b-at");

    srv.abort();
    engine_a.shutdown().await.unwrap();
    engine_b.shutdown().await.unwrap();
}

#[tokio::test]
async fn logout_handle_transfers_reused_push_subscription_cleanup_to_superseding_session_b() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();

    // `server-go` reuses the same subscription UUID when the same endpoint registers again.
    let reused_sub_id = Uuid::new_v4();
    let b_sub_started = Arc::new(tokio::sync::Notify::new());
    let b_sub_release = Arc::new(tokio::sync::Notify::new());
    let fail_unsub = Arc::new(AtomicBool::new(true));
    let unsub_auths = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));

    let b_started_srv = b_sub_started.clone();
    let b_release_srv = b_sub_release.clone();
    let fail_unsub_srv = fail_unsub.clone();
    let unsub_auths_srv = unsub_auths.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let b_started = b_started_srv.clone();
            let b_release = b_release_srv.clone();
            let fail_unsub = fail_unsub_srv.clone();
            let unsub_auths = unsub_auths_srv.clone();
            tokio::spawn(async move {
                let mut raw = Vec::new();
                let mut tmp_buf = [0u8; 4096];
                let mut header_end: Option<usize> = None;
                let mut content_len: usize = 0;
                loop {
                    let n = socket.read(&mut tmp_buf).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw.extend_from_slice(&tmp_buf[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        header_end = Some(pos + 4);
                        let headers = String::from_utf8_lossy(&raw[..pos]);
                        content_len = headers
                            .lines()
                            .find_map(|l| {
                                let (k, v) = l.split_once(':')?;
                                k.eq_ignore_ascii_case("content-length")
                                    .then(|| v.trim().parse::<usize>().ok())
                                    .flatten()
                            })
                            .unwrap_or(0);
                    }
                    if let Some(end) = header_end
                        && raw.len() >= end + content_len
                    {
                        break;
                    }
                }
                if raw.is_empty() {
                    return;
                }
                let req = String::from_utf8_lossy(&raw).to_string();
                let path = req
                    .lines()
                    .next()
                    .and_then(|l| l.split_whitespace().nth(1))
                    .unwrap_or("");
                let auth = req
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("authorization")
                            .then(|| v.trim().to_string())
                    })
                    .unwrap_or_default();

                let (status, body) = if path == "/_matrix/client/v3/logout" {
                    (200, "{}".to_string())
                } else if path == "/graphql" && req.contains("unsubscribePush") {
                    unsub_auths.lock().unwrap().push(auth);
                    if fail_unsub.load(Ordering::SeqCst) {
                        (500, r#"{"error":"transient push glitch"}"#.to_string())
                    } else {
                        (200, r#"{"data":{"unsubscribePush":true}}"#.to_string())
                    }
                } else if path == "/graphql" && req.contains("subscribePush") {
                    if auth == "Bearer at-b" {
                        b_started.notify_one();
                        b_release.notified().await;
                    }
                    (
                        200,
                        format!(
                            r#"{{"data":{{"subscribePush":{{"id":"{reused_sub_id}","transport":"apns","status":"ACTIVE","userAgent":null}}}}}}"#
                        ),
                    )
                } else {
                    (404, "{}".to_string())
                };

                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                format!("127.0.0.1:{port}"),
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );

    let same_actor = ActorId(Uuid::new_v4());
    // 1. Session A registers `ep-reuse` (getting `reused_sub_id`), then logs out with failing
    //    `unsubscribePush` so A's pending unsubscribe stays queued for `(same_actor, reused_sub_id)`.
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: same_actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", same_actor.0),
            device_id: DeviceId("dev-reuse-a".into()),
            access_token: "at-a".into(),
            refresh_token: Some("rt-a".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-reuse", Some("a"))
        .await
        .unwrap();
    let handle_a = engine.begin_logout().await.unwrap();
    assert!(engine.finish_logout(&handle_a).await.is_err());

    // 2. Session B signs in under the same account, starts registering `ep-reuse`, and then
    //    begins logout while B's `subscribePush` is still in flight -> B's registration becomes
    //    orphaned and its inline `unsubscribePush` fails with 500, transferring cleanup ownership
    //    of `reused_sub_id` to Session B!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: same_actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", same_actor.0),
            device_id: DeviceId("dev-reuse-b".into()),
            access_token: "at-b".into(),
            refresh_token: Some("rt-b".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();
    let engine_reg = engine.clone();
    let reg_b_task = tokio::spawn(async move {
        engine_reg
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-reuse", Some("b"))
            .await
    });
    b_sub_started.notified().await;

    let handle_b = engine.begin_logout().await.unwrap();
    let engine_b = engine.clone();
    let handle_b_1 = handle_b.clone();
    let b_attempt1 = tokio::spawn(async move { engine_b.finish_logout(&handle_b_1).await });
    b_sub_release.notify_one();
    assert!(reg_b_task.await.unwrap().is_err());

    // B's first `finish_logout` MUST FAIL (not treat the reused subscription as A's background work!).
    assert!(
        b_attempt1.await.unwrap().is_err(),
        "Session B logout must not report success while its orphaned reused subscription is still active"
    );

    // 3. Once `unsubscribePush` recovers, B's retry drains `reused_sub_id` with B's bearer and
    //    returns B's confirmed revoked session.
    unsub_auths.lock().unwrap().clear();
    fail_unsub.store(false, Ordering::SeqCst);
    let revoked_b = engine
        .finish_logout(&handle_b)
        .await
        .expect("Session B retry should succeed once unsubscribePush recovers")
        .expect("Session B retry should return B's confirmed session");
    assert_eq!(revoked_b.access_token, "at-b");
    assert!(
        unsub_auths
            .lock()
            .unwrap()
            .iter()
            .any(|a| a == "Bearer at-b"),
        "reused subscription cleanup must run under Session B's credentials, saw {:?}",
        *unsub_auths.lock().unwrap()
    );

    srv.abort();
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn logout_handle_retry_with_queued_push_not_blocked_by_stalled_same_endpoint_reg_and_preserves_b_sub()
 {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();

    let sub_id = Uuid::new_v4();
    let a_logout_500 = Arc::new(AtomicBool::new(true));
    let a_unsub_500 = Arc::new(AtomicBool::new(true));
    let b_sub_started = Arc::new(tokio::sync::Notify::new());
    let b_sub_release = Arc::new(tokio::sync::Notify::new());
    let unsub_auths = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));

    let a_logout_srv = a_logout_500.clone();
    let a_unsub_srv = a_unsub_500.clone();
    let b_started_srv = b_sub_started.clone();
    let b_release_srv = b_sub_release.clone();
    let unsub_auths_srv = unsub_auths.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let a_logout = a_logout_srv.clone();
            let a_unsub = a_unsub_srv.clone();
            let b_started = b_started_srv.clone();
            let b_release = b_release_srv.clone();
            let unsub_auths = unsub_auths_srv.clone();
            tokio::spawn(async move {
                let mut raw = Vec::new();
                let mut tmp_buf = [0u8; 4096];
                let mut header_end: Option<usize> = None;
                let mut content_len: usize = 0;
                loop {
                    let n = socket.read(&mut tmp_buf).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw.extend_from_slice(&tmp_buf[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        header_end = Some(pos + 4);
                        let headers = String::from_utf8_lossy(&raw[..pos]);
                        content_len = headers
                            .lines()
                            .find_map(|l| {
                                let (k, v) = l.split_once(':')?;
                                k.eq_ignore_ascii_case("content-length")
                                    .then(|| v.trim().parse::<usize>().ok())
                                    .flatten()
                            })
                            .unwrap_or(0);
                    }
                    if let Some(end) = header_end
                        && raw.len() >= end + content_len
                    {
                        break;
                    }
                }
                if raw.is_empty() {
                    return;
                }
                let req = String::from_utf8_lossy(&raw).to_string();
                let path = req
                    .lines()
                    .next()
                    .and_then(|l| l.split_whitespace().nth(1))
                    .unwrap_or("");
                let auth = req
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("authorization")
                            .then(|| v.trim().to_string())
                    })
                    .unwrap_or_default();

                let (status, body) = if path == "/_matrix/client/v3/logout" && auth == "Bearer at-a"
                {
                    if a_logout.swap(false, Ordering::SeqCst) {
                        (500, r#"{"error":"transient"}"#.to_string())
                    } else {
                        (200, "{}".to_string())
                    }
                } else if path == "/_matrix/client/v3/logout" {
                    (200, "{}".to_string())
                } else if path == "/graphql" && req.contains("unsubscribePush") {
                    unsub_auths.lock().unwrap().push(auth.clone());
                    if auth == "Bearer at-a" && a_unsub.swap(false, Ordering::SeqCst) {
                        (500, r#"{"error":"transient push"}"#.to_string())
                    } else {
                        (200, r#"{"data":{"unsubscribePush":true}}"#.to_string())
                    }
                } else if path == "/graphql" && req.contains("subscribePush") {
                    if auth == "Bearer at-b" {
                        b_started.notify_one();
                        b_release.notified().await;
                    }
                    (
                        200,
                        format!(
                            r#"{{"data":{{"subscribePush":{{"id":"{sub_id}","transport":"apns","status":"ACTIVE","userAgent":null}}}}}}"#
                        ),
                    )
                } else {
                    (404, "{}".to_string())
                };

                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                format!("127.0.0.1:{port}"),
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );

    let same_actor = ActorId(Uuid::new_v4());
    // 1. Session A registers `ep-same`, begins logout, and fails attempt 1 (leaving BOTH Matrix
    //    logout and A's `PendingPushUnsubscribe` for `ep-same` queued!).
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: same_actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", same_actor.0),
            device_id: DeviceId("dev-ep-a".into()),
            access_token: "at-a".into(),
            refresh_token: Some("rt-a".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-same", Some("a"))
        .await
        .unwrap();
    let handle_a = engine.begin_logout().await.unwrap();
    assert!(engine.finish_logout(&handle_a).await.is_err());

    // 2. Same account signs back in as Session B and stalls inside `register_push_token("ep-same")`,
    //    holding the `(same_actor, "ep-same")` lock.
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: same_actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", same_actor.0),
            device_id: DeviceId("dev-ep-b".into()),
            access_token: "at-b".into(),
            refresh_token: Some("rt-b".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();
    let engine_reg = engine.clone();
    let reg_b_task = tokio::spawn(async move {
        engine_reg
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-same", Some("b"))
            .await
    });
    b_sub_started.notified().await;
    unsub_auths.lock().unwrap().clear();

    // 3. Retry A's `finish_logout(&handle_a)` while A has queued push cleanup on `ep-same` AND B
    //    holds `(same_actor, "ep-same")` lock: A MUST finish promptly without blocking on B!
    let revoked_a = tokio::time::timeout(
        std::time::Duration::from_secs(3),
        engine.finish_logout(&handle_a),
    )
    .await
    .expect("A's retry must not block on B's stalled registration on the same endpoint")
    .expect("A's retry should succeed")
    .expect("A's retry should return A's confirmed session");
    assert_eq!(revoked_a.access_token, "at-a");
    assert!(
        !reg_b_task.is_finished(),
        "B's registration must still be stalled"
    );

    // 4. Release B's registration (reusing `sub_id`) and yield so A's deferred background task
    //    acquires `actor_push_lock` and observes `active_subs.contains_key(&sub_key)`: A MUST NOT
    //    delete B's active subscription!
    b_sub_release.notify_one();
    let _ = reg_b_task.await.unwrap().unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    assert!(
        unsub_auths.lock().unwrap().is_empty(),
        "A's deferred push cleanup must NEVER delete B's newly registered subscription, saw {:?}",
        *unsub_auths.lock().unwrap()
    );

    // 5. Logging out B now cleanly unsubscribes `sub_id` under B's bearer.
    engine.logout().await.unwrap();
    assert_eq!(
        *unsub_auths.lock().unwrap(),
        vec!["Bearer at-b".to_string()]
    );

    srv.abort();
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn logout_handle_defers_at_lock_acquisition_on_opposite_order_and_preserves_lost_response_b_sub()
 {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();
    let base_srv = base.to_string();

    let sub_id = Uuid::new_v4();
    let a_refresh_started = Arc::new(tokio::sync::Notify::new());
    let a_refresh_release = Arc::new(tokio::sync::Notify::new());
    let b_sub_started = Arc::new(tokio::sync::Notify::new());
    let b_sub_release = Arc::new(tokio::sync::Notify::new());
    let a_logout_500 = Arc::new(AtomicBool::new(true));
    let a_unsub_500 = Arc::new(AtomicBool::new(true));
    let server_sub_ua = Arc::new(std::sync::Mutex::new(String::new()));
    let list_calls = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let unsub_auths = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));

    let a_ref_started_srv = a_refresh_started.clone();
    let a_ref_release_srv = a_refresh_release.clone();
    let b_started_srv = b_sub_started.clone();
    let b_release_srv = b_sub_release.clone();
    let a_logout_srv = a_logout_500.clone();
    let a_unsub_srv = a_unsub_500.clone();
    let server_ua_srv = server_sub_ua.clone();
    let list_calls_srv = list_calls.clone();
    let unsub_auths_srv = unsub_auths.clone();

    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let base_url = base_srv.trim_end_matches('/').to_string();
            let a_ref_started = a_ref_started_srv.clone();
            let a_ref_release = a_ref_release_srv.clone();
            let b_started = b_started_srv.clone();
            let b_release = b_release_srv.clone();
            let a_logout = a_logout_srv.clone();
            let a_unsub = a_unsub_srv.clone();
            let server_ua = server_ua_srv.clone();
            let list_calls = list_calls_srv.clone();
            let unsub_auths = unsub_auths_srv.clone();
            tokio::spawn(async move {
                let mut raw = Vec::new();
                let mut tmp_buf = [0u8; 4096];
                let mut header_end: Option<usize> = None;
                let mut content_len: usize = 0;
                loop {
                    let n = socket.read(&mut tmp_buf).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw.extend_from_slice(&tmp_buf[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        header_end = Some(pos + 4);
                        let headers = String::from_utf8_lossy(&raw[..pos]);
                        content_len = headers
                            .lines()
                            .find_map(|l| {
                                let (k, v) = l.split_once(':')?;
                                k.eq_ignore_ascii_case("content-length")
                                    .then(|| v.trim().parse::<usize>().ok())
                                    .flatten()
                            })
                            .unwrap_or(0);
                    }
                    if let Some(end) = header_end
                        && raw.len() >= end + content_len
                    {
                        break;
                    }
                }
                if raw.is_empty() {
                    return;
                }
                let req = String::from_utf8_lossy(&raw).to_string();
                let path = req
                    .lines()
                    .next()
                    .and_then(|l| l.split_whitespace().nth(1))
                    .unwrap_or("");
                let auth = req
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("authorization")
                            .then(|| v.trim().to_string())
                    })
                    .unwrap_or_default();
                let req_body = req.split("\r\n\r\n").nth(1).unwrap_or("");

                if path == "/_matrix/client/v1/auth_metadata" {
                    let body = format!(
                        r#"{{"issuer":"{base_url}/","authorization_endpoint":"{base_url}/oauth2/auth","token_endpoint":"{base_url}/oauth2/token"}}"#
                    );
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = socket.write_all(resp.as_bytes()).await;
                    return;
                }
                if path == "/oauth2/token" {
                    // Pause A's token refresh inside `run_or_coalesce_push_unsubscribe` (AFTER
                    // `drain_pending_logout_cleanups` already took its queue snapshot!) so B can
                    // start registering BEFORE A reaches `try_lock_for_cleanup`.
                    a_ref_started.notify_one();
                    a_ref_release.notified().await;
                    let body = r#"{"access_token":"at-a-refreshed","token_type":"Bearer","expires_in":3600,"refresh_token":"rt-a-refreshed"}"#;
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = socket.write_all(resp.as_bytes()).await;
                    return;
                }
                if path == "/graphql"
                    && req_body.contains("subscribePush")
                    && !req_body.contains("unsubscribePush")
                    && auth == "Bearer at-b"
                {
                    // Commit B's registration on the server (updating `userAgent` with B's
                    // `[alkemio-reg:<uuid>]` tag on the REUSED `sub_id`), stall until released,
                    // then DROP the socket to simulate a lost HTTP response!
                    if let Ok(parsed) = serde_json::from_str::<serde_json::Value>(req_body)
                        && let Some(ua) = parsed
                            .get("variables")
                            .and_then(|v| v.get("userAgent"))
                            .and_then(|v| v.as_str())
                    {
                        *server_ua.lock().unwrap() = ua.to_string();
                    }
                    b_started.notify_one();
                    b_release.notified().await;
                    drop(socket);
                    return;
                }

                let (status, body) = if path == "/_matrix/client/v3/logout"
                    && (auth == "Bearer at-a" || auth == "Bearer at-a-refreshed")
                {
                    if a_logout.swap(false, Ordering::SeqCst) {
                        (500, r#"{"error":"transient"}"#.to_string())
                    } else {
                        (200, "{}".to_string())
                    }
                } else if path == "/_matrix/client/v3/logout" {
                    (200, "{}".to_string())
                } else if path == "/graphql" && req_body.contains("unsubscribePush") {
                    unsub_auths.lock().unwrap().push(auth.clone());
                    if (auth == "Bearer at-a" || auth == "Bearer at-a-refreshed")
                        && a_unsub.swap(false, Ordering::SeqCst)
                    {
                        (500, r#"{"error":"transient push"}"#.to_string())
                    } else {
                        (200, r#"{"data":{"unsubscribePush":true}}"#.to_string())
                    }
                } else if path == "/graphql" && req_body.contains("pushSubscriptions") {
                    list_calls.fetch_add(1, Ordering::SeqCst);
                    let cur_ua = server_ua.lock().unwrap().clone();
                    let payload = serde_json::json!({
                        "data": {
                            "viewer": {
                                "pushSubscriptions": [{
                                    "id": sub_id.to_string(),
                                    "transport": "apns",
                                    "status": "ACTIVE",
                                    "userAgent": cur_ua,
                                }]
                            }
                        }
                    });
                    (200, payload.to_string())
                } else if path == "/graphql" && req_body.contains("subscribePush") {
                    if let Ok(parsed) = serde_json::from_str::<serde_json::Value>(req_body)
                        && let Some(ua) = parsed
                            .get("variables")
                            .and_then(|v| v.get("userAgent"))
                            .and_then(|v| v.as_str())
                    {
                        *server_ua.lock().unwrap() = ua.to_string();
                    }
                    (
                        200,
                        format!(
                            r#"{{"data":{{"subscribePush":{{"id":"{sub_id}","transport":"apns","status":"ACTIVE","userAgent":null}}}}}}"#
                        ),
                    )
                } else {
                    (404, "{}".to_string())
                };

                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                format!("127.0.0.1:{port}"),
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );

    let same_actor = ActorId(Uuid::new_v4());
    // 1. Session A registers `ep-lost`, then marks its access token expired so `finish_logout`
    //    pauses inside `/oauth2/token` AFTER `drain_pending_logout_cleanups` took its queue snapshot.
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: same_actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", same_actor.0),
            device_id: DeviceId("dev-lost-a".into()),
            access_token: "at-a".into(),
            refresh_token: Some("rt-a".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-lost", Some("a"))
        .await
        .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: same_actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", same_actor.0),
            device_id: DeviceId("dev-lost-a".into()),
            access_token: "at-a".into(),
            refresh_token: Some("rt-a".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    let handle_a = engine.begin_logout().await.unwrap();

    // 2. OPPOSITE ORDERING: Start A's `finish_logout(&handle_a)` FIRST (Session B has NOT even
    //    signed in yet!), and pause A inside `/oauth2/token` AFTER `drain_pending_logout_cleanups`
    //    already snapshotted `sync_push`.
    let engine_a = engine.clone();
    let handle_a_task = handle_a.clone();
    let a_finish_task = tokio::spawn(async move { engine_a.finish_logout(&handle_a_task).await });
    a_refresh_started.notified().await;

    // 3. NOW Session B signs in under the same account and stalls inside `register_push_token("ep-lost")`,
    //    acquiring `(same_actor, "ep-lost")` lock BEFORE A reaches `try_lock_for_cleanup`!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: same_actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", same_actor.0),
            device_id: DeviceId("dev-lost-b".into()),
            access_token: "at-b".into(),
            refresh_token: Some("rt-b".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();
    let engine_reg = engine.clone();
    let reg_b_task = tokio::spawn(async move {
        engine_reg
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-lost", Some("b"))
            .await
    });
    b_sub_started.notified().await;

    // 4. Release A's refresh: A reaches `try_lock_for_cleanup` while B holds the endpoint lock.
    //    First call fails on Matrix `/logout` 500; retry succeeds on Matrix `/logout` AND defers
    //    push cleanup at lock acquisition without blocking on B!
    a_refresh_release.notify_one();
    assert!(
        tokio::time::timeout(std::time::Duration::from_secs(3), a_finish_task)
            .await
            .expect("A attempt 1 must not block on B's stalled endpoint lock")
            .unwrap()
            .is_err()
    );
    let revoked_a = tokio::time::timeout(
        std::time::Duration::from_secs(3),
        engine.finish_logout(&handle_a),
    )
    .await
    .expect("A retry must defer at lock acquisition instead of blocking on B")
    .expect("A retry should succeed")
    .expect("A retry should return A's confirmed rotated session");
    assert_eq!(revoked_a.access_token, "at-a-refreshed");
    assert!(!reg_b_task.is_finished(), "B must still be stalled");

    // 5. Release B's registration: server COMMITS B's `[alkemio-reg:<uuid>]` on the reused
    //    `sub_id` and DROPS the socket (lost response), so B records `active_unconfirmed_endpoints`
    //    and releases `(same_actor, "ep-lost")` lock. A's deferred background unsubscribe acquires
    //    the lock, queries `viewer.pushSubscriptions`, sees B's active `reg_tag` on `sub_id`, and
    //    MUST NOT delete B's subscription!
    unsub_auths.lock().unwrap().clear();
    b_sub_release.notify_one();
    assert!(reg_b_task.await.unwrap().is_err());
    tokio::time::sleep(std::time::Duration::from_millis(150)).await;
    assert!(
        list_calls.load(Ordering::SeqCst) >= 1,
        "A's deferred cleanup must resolve B's unconfirmed registration via viewer.pushSubscriptions"
    );
    assert!(
        unsub_auths.lock().unwrap().is_empty(),
        "A's deferred cleanup must NEVER delete B's committed lost-response subscription, saw {:?}",
        *unsub_auths.lock().unwrap()
    );

    // 6. Logging out B now resolves B's unconfirmed registration and deletes `sub_id` under B's bearer.
    engine.logout().await.unwrap();
    assert_eq!(
        *unsub_auths.lock().unwrap(),
        vec!["Bearer at-b".to_string()]
    );

    srv.abort();
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn logout_handle_defers_on_attempt1_after_graphql_401_refresh() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();
    let base_srv = base.to_string();

    let sub_id = Uuid::new_v4();
    let unsub_401_sent = Arc::new(tokio::sync::Notify::new());
    let unsub_401_hits = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let matrix_logout_release = Arc::new(tokio::sync::Notify::new());
    let a_refresh_started = Arc::new(tokio::sync::Notify::new());
    let a_refresh_release = Arc::new(tokio::sync::Notify::new());
    let b_sub_started = Arc::new(tokio::sync::Notify::new());
    let b_sub_release = Arc::new(tokio::sync::Notify::new());
    let unsub_auths = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));

    let unsub_401_sent_srv = unsub_401_sent.clone();
    let unsub_401_hits_srv = unsub_401_hits.clone();
    let matrix_release_srv = matrix_logout_release.clone();
    let a_ref_started_srv = a_refresh_started.clone();
    let a_ref_release_srv = a_refresh_release.clone();
    let b_started_srv = b_sub_started.clone();
    let b_release_srv = b_sub_release.clone();
    let unsub_auths_srv = unsub_auths.clone();

    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let base_url = base_srv.trim_end_matches('/').to_string();
            let unsub_401_sent = unsub_401_sent_srv.clone();
            let unsub_401_hits = unsub_401_hits_srv.clone();
            let matrix_release = matrix_release_srv.clone();
            let a_ref_started = a_ref_started_srv.clone();
            let a_ref_release = a_ref_release_srv.clone();
            let b_started = b_started_srv.clone();
            let b_release = b_release_srv.clone();
            let unsub_auths = unsub_auths_srv.clone();
            tokio::spawn(async move {
                let mut raw = Vec::new();
                let mut tmp_buf = [0u8; 4096];
                let mut header_end: Option<usize> = None;
                let mut content_len: usize = 0;
                loop {
                    let n = socket.read(&mut tmp_buf).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw.extend_from_slice(&tmp_buf[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        header_end = Some(pos + 4);
                        let headers = String::from_utf8_lossy(&raw[..pos]);
                        content_len = headers
                            .lines()
                            .find_map(|l| {
                                let (k, v) = l.split_once(':')?;
                                k.eq_ignore_ascii_case("content-length")
                                    .then(|| v.trim().parse::<usize>().ok())
                                    .flatten()
                            })
                            .unwrap_or(0);
                    }
                    if let Some(end) = header_end
                        && raw.len() >= end + content_len
                    {
                        break;
                    }
                }
                if raw.is_empty() {
                    return;
                }
                let req = String::from_utf8_lossy(&raw).to_string();
                let path = req
                    .lines()
                    .next()
                    .and_then(|l| l.split_whitespace().nth(1))
                    .unwrap_or("");
                let auth = req
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("authorization")
                            .then(|| v.trim().to_string())
                    })
                    .unwrap_or_default();
                let req_body = req.split("\r\n\r\n").nth(1).unwrap_or("");

                let (status, body) = if path == "/_matrix/client/v1/auth_metadata" {
                    (
                        200,
                        format!(
                            r#"{{"issuer":"{base_url}/","authorization_endpoint":"{base_url}/oauth2/auth","token_endpoint":"{base_url}/oauth2/token"}}"#
                        ),
                    )
                } else if path == "/oauth2/token" {
                    // Only GraphQL `unsubscribePush`'s 401 can trigger this refresh (Matrix
                    // `/logout` stays paused on `matrix_release` and returns 200 without 401!).
                    // Hold the refresh open until B owns the endpoint lock before attempt 1.
                    a_ref_started.notify_one();
                    a_ref_release.notified().await;
                    (
                        200,
                        r#"{"access_token":"at-a-rot","token_type":"Bearer","expires_in":3600,"refresh_token":"rt-a-rot"}"#.to_string(),
                    )
                } else if path == "/_matrix/client/v3/logout" && auth == "Bearer at-a" {
                    // Hold Matrix `/logout` until after push cleanup's attempt-0 401 + refresh
                    // completes so Matrix never triggers the refresh or switches tokens to Static.
                    matrix_release.notified().await;
                    (200, "{}".to_string())
                } else if path == "/_matrix/client/v3/logout" {
                    (200, "{}".to_string())
                } else if path == "/graphql" && req_body.contains("unsubscribePush") {
                    if auth == "Bearer at-a" {
                        unsub_401_hits.fetch_add(1, Ordering::SeqCst);
                        unsub_401_sent.notify_one();
                        (
                            401,
                            r#"{"errors":[{"message":"unauthorized"}]}"#.to_string(),
                        )
                    } else {
                        unsub_auths.lock().unwrap().push(auth);
                        (200, r#"{"data":{"unsubscribePush":true}}"#.to_string())
                    }
                } else if path == "/graphql"
                    && req_body.contains("subscribePush")
                    && !req_body.contains("unsubscribePush")
                {
                    if auth == "Bearer at-b" {
                        b_started.notify_one();
                        b_release.notified().await;
                    }
                    (
                        200,
                        format!(
                            r#"{{"data":{{"subscribePush":{{"id":"{sub_id}","transport":"apns","status":"ACTIVE","userAgent":null}}}}}}"#
                        ),
                    )
                } else {
                    (404, "{}".to_string())
                };

                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = Arc::new(
        MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                format!("127.0.0.1:{port}"),
                tmp.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );

    let same_actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: same_actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", same_actor.0),
            device_id: DeviceId("dev-401-a".into()),
            access_token: "at-a".into(),
            refresh_token: Some("rt-a".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-401", Some("a"))
        .await
        .unwrap();

    // 1. A begins logout; gate B's start strictly on GraphQL `unsubscribePush` returning 401
    //    (proving attempt 0 acquired and released the endpoint lock) AND entering `/oauth2/token`
    //    refresh (while Matrix `/logout` is still held and never returns 401).
    let handle_a = engine.begin_logout().await.unwrap();
    let engine_a = engine.clone();
    let handle_a_task = handle_a.clone();
    let a_finish = tokio::spawn(async move { engine_a.finish_logout(&handle_a_task).await });
    unsub_401_sent.notified().await;
    assert_eq!(
        unsub_401_hits.load(Ordering::SeqCst),
        1,
        "GraphQL unsubscribePush attempt 0 must have acquired lock and received 401"
    );
    a_refresh_started.notified().await;

    // 2. NOW Session B (same account) signs in and stalls inside `register_push_token("ep-401")`,
    //    acquiring the endpoint lock strictly between attempt 0's 401 and attempt 1!
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: same_actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", same_actor.0),
            device_id: DeviceId("dev-401-b".into()),
            access_token: "at-b".into(),
            refresh_token: Some("rt-b".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();
    let engine_reg = engine.clone();
    let reg_b = tokio::spawn(async move {
        engine_reg
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-401", Some("b"))
            .await
    });
    b_sub_started.notified().await;

    // 3. Release A's refresh and Matrix `/logout`: attempt 1 MUST defer at lock re-acquisition
    //    instead of blocking on B!
    a_refresh_release.notify_one();
    matrix_logout_release.notify_one();
    let revoked_a = tokio::time::timeout(std::time::Duration::from_secs(3), a_finish)
        .await
        .expect("A attempt 1 after 401 refresh must defer instead of stalling on B")
        .unwrap()
        .expect("A logout should succeed")
        .expect("A logout should return rotated session");
    assert_eq!(revoked_a.actor_id, same_actor);
    assert_eq!(revoked_a.device_id, DeviceId("dev-401-a".into()));
    assert!(
        revoked_a.access_token == "at-a" || revoked_a.access_token == "at-a-rot",
        "unexpected revoked session token: {}",
        revoked_a.access_token
    );
    assert!(!reg_b.is_finished(), "B must still be stalled");

    // 4. Release B -> B installs `sub_id`, A's deferred attempt 1 never deletes B's active sub.
    b_sub_release.notify_one();
    let _ = reg_b.await.unwrap().unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    assert!(
        unsub_auths.lock().unwrap().is_empty(),
        "A's deferred attempt 1 must not delete B's subscription, saw {:?}",
        *unsub_auths.lock().unwrap()
    );

    engine.logout().await.unwrap();
    assert_eq!(
        *unsub_auths.lock().unwrap(),
        vec!["Bearer at-b".to_string()]
    );
    srv.abort();
    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn logout_handle_lookup_not_found_does_not_wedge_shutdown() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();

    let sub_id = Uuid::new_v4();
    let a_unsub_500 = Arc::new(AtomicBool::new(true));
    let lookup_not_found = Arc::new(AtomicBool::new(true));
    let server_sub_ua = Arc::new(std::sync::Mutex::new(String::new()));
    let unsub_auths = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));

    let a_unsub_srv = a_unsub_500.clone();
    let lookup_nf_srv = lookup_not_found.clone();
    let server_ua_srv = server_sub_ua.clone();
    let unsub_auths_srv = unsub_auths.clone();

    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let a_unsub = a_unsub_srv.clone();
            let lookup_nf = lookup_nf_srv.clone();
            let server_ua = server_ua_srv.clone();
            let unsub_auths = unsub_auths_srv.clone();
            tokio::spawn(async move {
                let mut raw = Vec::new();
                let mut tmp_buf = [0u8; 4096];
                let mut header_end: Option<usize> = None;
                let mut content_len: usize = 0;
                loop {
                    let n = socket.read(&mut tmp_buf).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw.extend_from_slice(&tmp_buf[..n]);
                    if header_end.is_none()
                        && let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n")
                    {
                        header_end = Some(pos + 4);
                        let headers = String::from_utf8_lossy(&raw[..pos]);
                        content_len = headers
                            .lines()
                            .find_map(|l| {
                                let (k, v) = l.split_once(':')?;
                                k.eq_ignore_ascii_case("content-length")
                                    .then(|| v.trim().parse::<usize>().ok())
                                    .flatten()
                            })
                            .unwrap_or(0);
                    }
                    if let Some(end) = header_end
                        && raw.len() >= end + content_len
                    {
                        break;
                    }
                }
                if raw.is_empty() {
                    return;
                }
                let req = String::from_utf8_lossy(&raw).to_string();
                let path = req
                    .lines()
                    .next()
                    .and_then(|l| l.split_whitespace().nth(1))
                    .unwrap_or("");
                let auth = req
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("authorization")
                            .then(|| v.trim().to_string())
                    })
                    .unwrap_or_default();
                let req_body = req.split("\r\n\r\n").nth(1).unwrap_or("");

                if path == "/graphql"
                    && req_body.contains("subscribePush")
                    && !req_body.contains("unsubscribePush")
                    && auth == "Bearer at-b"
                {
                    // Drop B's registration socket BEFORE committing on the server so B records
                    // an active unconfirmed registration while `sub_id` still belongs to A.
                    drop(socket);
                    return;
                }

                let (status, body) = if path == "/_matrix/client/v3/logout" {
                    (200, "{}".to_string())
                } else if path == "/graphql" && req_body.contains("unsubscribePush") {
                    if a_unsub.swap(false, Ordering::SeqCst) {
                        (500, r#"{"error":"transient push"}"#.to_string())
                    } else {
                        unsub_auths.lock().unwrap().push(auth);
                        (200, r#"{"data":{"unsubscribePush":true}}"#.to_string())
                    }
                } else if path == "/graphql" && req_body.contains("pushSubscriptions") {
                    if lookup_nf.swap(false, Ordering::SeqCst) {
                        (
                            200,
                            r#"{"errors":[{"message":"viewer not found","extensions":{"code":"NOT_FOUND"}}]}"#.to_string(),
                        )
                    } else {
                        let cur_ua = server_ua.lock().unwrap().clone();
                        let payload = serde_json::json!({
                            "data": {
                                "viewer": {
                                    "pushSubscriptions": [{
                                        "id": sub_id.to_string(),
                                        "transport": "apns",
                                        "status": "ACTIVE",
                                        "userAgent": cur_ua,
                                    }]
                                }
                            }
                        });
                        (200, payload.to_string())
                    }
                } else if path == "/graphql" && req_body.contains("subscribePush") {
                    if let Ok(parsed) = serde_json::from_str::<serde_json::Value>(req_body)
                        && let Some(ua) = parsed
                            .get("variables")
                            .and_then(|v| v.get("userAgent"))
                            .and_then(|v| v.as_str())
                    {
                        *server_ua.lock().unwrap() = ua.to_string();
                    }
                    (
                        200,
                        format!(
                            r#"{{"data":{{"subscribePush":{{"id":"{sub_id}","transport":"apns","status":"ACTIVE","userAgent":null}}}}}}"#
                        ),
                    )
                } else {
                    (404, "{}".to_string())
                };

                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            format!("127.0.0.1:{port}"),
            tmp.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();

    let same_actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: same_actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", same_actor.0),
            device_id: DeviceId("dev-nf-a".into()),
            access_token: "at-a".into(),
            refresh_token: Some("rt-a".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();
    engine
        .register_push_token(alkemio_domain::PushTransport::Apns, "ep-nf", Some("a"))
        .await
        .unwrap();

    // 1. A logs out with failing `unsubscribePush` (leaving A's pending unsubscribe queued).
    let handle_a = engine.begin_logout().await.unwrap();
    assert!(engine.finish_logout(&handle_a).await.is_err());

    // 2. B signs in under the same account and hits a lost-response `subscribePush("ep-nf")`,
    //    so A's next retry must query `viewer.pushSubscriptions`.
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: same_actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", same_actor.0),
            device_id: DeviceId("dev-nf-b".into()),
            access_token: "at-b".into(),
            refresh_token: Some("rt-b".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();
    assert!(
        engine
            .register_push_token(alkemio_domain::PushTransport::Apns, "ep-nf", Some("b"))
            .await
            .is_err()
    );

    // 3. First `viewer.pushSubscriptions` lookup returns GraphQL `NOT_FOUND`: A's retry MUST return
    //    `Err(NotFound)` (NOT mark the queued entry Done(Ok(()))!).
    let err = engine
        .finish_logout(&handle_a)
        .await
        .expect_err("NOT_FOUND from viewer.pushSubscriptions lookup must be a retryable failure");
    assert!(
        matches!(err, alkemio_domain::DomainError::NotFound(_)),
        "expected NotFound, got {err:?}"
    );

    // 4. Subsequent graceful `shutdown()` retries the queued unsubscribe (lookup now succeeds,
    //    `unsubscribePush` succeeds) and exits cleanly without wedging!
    tokio::time::timeout(std::time::Duration::from_secs(3), engine.shutdown())
        .await
        .expect("shutdown must not wedge after a NOT_FOUND lookup error")
        .expect("shutdown should drain the retried unsubscribe cleanly");
    assert_eq!(
        *unsub_auths.lock().unwrap(),
        vec!["Bearer at-a".to_string()]
    );
    srv.abort();
}

#[tokio::test]
async fn outbox_retries_transient_503_maintenance_with_same_txn_id_and_sends_user_agent() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();

    let attempts = Arc::new(AtomicUsize::new(0));
    let seen_paths = Arc::new(Mutex::new(Vec::<String>::new()));
    let seen_user_agents = Arc::new(Mutex::new(Vec::<String>::new()));
    let confirmed_event_id = MessageId(Uuid::new_v4());

    let attempts_srv = attempts.clone();
    let paths_srv = seen_paths.clone();
    let uas_srv = seen_user_agents.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let attempts = attempts_srv.clone();
            let paths = paths_srv.clone();
            let uas = uas_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let raw = String::from_utf8_lossy(&buf[..n]);
                let first_line = raw.lines().next().unwrap_or("");
                let path = first_line
                    .split_whitespace()
                    .nth(1)
                    .unwrap_or("")
                    .to_string();
                let ua = raw
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("user-agent")
                            .then(|| v.trim().to_string())
                    })
                    .unwrap_or_default();
                if path.contains("/send/m.room.message/") {
                    paths.lock().unwrap().push(path.clone());
                    uas.lock().unwrap().push(ua);
                    let n_attempt = attempts.fetch_add(1, Ordering::SeqCst);
                    let resp = if n_attempt < 2 {
                        let body = "<!doctype html><html lang=\"en\" data-alkemio-maintenance><body>Maintenance</body></html>";
                        format!(
                            "HTTP/1.1 503 Service Unavailable\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            body.len(),
                            body
                        )
                    } else {
                        let body = format!("{{\"event_id\":\"${}\"}}", confirmed_event_id.0);
                        format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            body.len(),
                            body
                        )
                    };
                    let _ = socket.write_all(resp.as_bytes()).await;
                    let _ = socket.shutdown().await;
                } else {
                    let _ = socket
                        .write_all(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}")
                        .await;
                    let _ = socket.shutdown().await;
                }
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let mut cfg = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        format!("127.0.0.1:{port}"),
        dir.path().to_path_buf(),
        OidcConfig::default(),
    );
    cfg.outbox_retry_backoffs_ms = vec![15, 30, 50];
    let engine = MessengerEngine::new(cfg, Arc::new(InMemorySecureStore::default())).unwrap();
    let actor = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", actor.0),
            device_id: DeviceId("dev-503".into()),
            access_token: "at-503".into(),
            refresh_token: Some("rt-503".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();

    let mut rx = engine.subscribe();
    let outbox_item = engine
        .enqueue_text_message(
            room_id,
            MessageBody {
                plain: "survives brief 503".into(),
                html: None,
                mentions: Mentions::default(),
            },
            None,
            None,
        )
        .await
        .unwrap();

    // Wait for outbox promotion to confirmed server event.
    let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(3);
    loop {
        if let Ok(items) = engine.cached_timeline(room_id, None, 10)
            && items
                .iter()
                .any(|m| m.id == confirmed_event_id && m.send_state == SendState::Sent)
        {
            break;
        }
        assert!(
            tokio::time::Instant::now() < deadline,
            "timed out waiting for retried outbox message promotion"
        );
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }

    // Drain events and assert NO CoreEvent::Error was emitted!
    while let Ok(ev) = rx.try_recv() {
        assert!(
            !matches!(ev, CoreEvent::Error { .. }),
            "unexpected error event during recovered 503 retry: {ev:?}"
        );
    }

    let paths = seen_paths.lock().unwrap().clone();
    assert_eq!(paths.len(), 3, "expected 2 transient 503s + 1 success");
    assert!(
        paths
            .iter()
            .all(|p| p.ends_with(&outbox_item.txn_id.to_string())),
        "all retries MUST reuse the exact same idempotent txn_id: {paths:?}"
    );
    let uas = seen_user_agents.lock().unwrap().clone();
    assert!(
        uas.iter().all(|ua| ua.starts_with("AlkemioMessenger/")),
        "expected AlkemioMessenger User-Agent on all requests, got {uas:?}"
    );

    engine.shutdown().await.unwrap();
    srv.abort();
}

#[tokio::test]
async fn edit_message_updates_cache_and_list_message_reactions_hydrates_profiles_and_draft_noop_skips_broadcast()
 {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();
    let server_name = format!("127.0.0.1:{port}");
    let codec = alkemio_domain::MatrixIdCodec::new(&server_name).unwrap();

    let me = ActorId(Uuid::new_v4());
    let peer = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let msg_id = MessageId(Uuid::new_v4());
    let edit_event_id = MessageId(Uuid::new_v4());
    let rxn_event_id = MessageId(Uuid::new_v4());

    let codec_srv = codec.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let codec = codec_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let raw = String::from_utf8_lossy(&buf[..n]);
                let first_line = raw.lines().next().unwrap_or("");
                let path = first_line.split_whitespace().nth(1).unwrap_or("");
                let body = if path.contains("/send/m.room.message/") {
                    serde_json::json!({ "event_id": codec.format_event(edit_event_id) }).to_string()
                } else if path.contains("/m.annotation/m.reaction") {
                    serde_json::json!({
                        "chunk": [{
                            "type": "m.reaction",
                            "event_id": codec.format_event(rxn_event_id),
                            "sender": codec.format_user(peer),
                            "origin_server_ts": 4242,
                            "content": {
                                "m.relates_to": {
                                    "rel_type": "m.annotation",
                                    "event_id": codec.format_event(msg_id),
                                    "key": "🚀"
                                }
                            }
                        }]
                    })
                    .to_string()
                } else if path.contains("/joined_members") {
                    serde_json::json!({
                        "joined": {
                            codec.format_user(peer): {
                                "display_name": "Elena Petrova",
                                "avatar_url": "mxc://alkem.io/ep"
                            }
                        }
                    })
                    .to_string()
                } else {
                    "{}".to_string()
                };
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    body.len(),
                    body
                );
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.shutdown().await;
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let cfg = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        server_name.clone(),
        dir.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine = MessengerEngine::new(cfg, Arc::new(InMemorySecureStore::default())).unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: server_name.clone(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId("dev-edit-rxn".into()),
            access_token: "at-edit-rxn".into(),
            refresh_token: Some("rt-edit-rxn".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();

    // Seed cached room + message.
    let acct_dir = alkemio_core::account_storage_dir(
        dir.path(),
        &base,
        &base.join("/graphql").unwrap(),
        &server_name,
        me,
    );
    let acct_store = alkemio_store::LocalStore::open(&acct_dir, 1024 * 1024).unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Elena Petrova".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "EP".into(),
            avatar_color_index: 1,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: Some(msg_id),
            last_message_preview: Some("original text".into()),
            last_message_ts_ms: Some(1000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();
    acct_store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: msg_id,
            matrix_event_id: codec.format_event(msg_id),
            room_id,
            sender_id: me,
            sender_name: None,
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 1000,
            content: MessageContent::Text(MessageBody {
                plain: "original text".into(),
                html: None,
                mentions: Mentions::default(),
            }),
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![],
            send_state: SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();

    let mut rx = engine.subscribe();

    // 1. `edit_message` immediately updates SQLite timeline + room preview and emits events.
    let returned_edit_id = engine
        .edit_message(
            room_id,
            msg_id,
            MessageBody {
                plain: "updated text".into(),
                html: None,
                mentions: Mentions::default(),
            },
        )
        .await
        .unwrap();
    assert_eq!(returned_edit_id, edit_event_id);

    let timeline = engine.cached_timeline(room_id, None, 10).unwrap();
    assert!(timeline[0].is_edited);
    assert!(matches!(&timeline[0].content, MessageContent::Text(b) if b.plain == "updated text"));
    let rooms = engine
        .cached_conversations(&alkemio_domain::ChatFilter::All, false)
        .unwrap();
    assert_eq!(
        rooms[0].last_message_preview.as_deref(),
        Some("updated text")
    );

    let mut saw_tl = false;
    let mut saw_rooms = false;
    while let Ok(ev) = rx.try_recv() {
        match ev {
            CoreEvent::TimelineUpdated { room_id: rid } if rid == room_id => saw_tl = true,
            CoreEvent::RoomsUpdated(_) => saw_rooms = true,
            _ => {}
        }
    }
    assert!(
        saw_tl && saw_rooms,
        "edit_message must emit TimelineUpdated and RoomsUpdated"
    );

    // 2. `list_message_reactions` fetches unknown reactor via `/joined_members` and returns hydrated profile.
    let reactors = engine
        .list_message_reactions(room_id, msg_id)
        .await
        .unwrap();
    assert_eq!(reactors.len(), 1);
    assert_eq!(reactors[0].emoji_key, "🚀");
    assert_eq!(reactors[0].actor_id, peer);
    assert_eq!(reactors[0].display_name.as_deref(), Some("Elena Petrova"));
    assert_eq!(reactors[0].avatar_mxc.as_deref(), Some("mxc://alkem.io/ep"));
    assert_eq!(reactors[0].avatar_monogram, "EP");
    assert_eq!(reactors[0].event_id, rxn_event_id);
    assert_eq!(reactors[0].timestamp_ms, 4242);

    // 3. No-op `save_draft` / `clear_draft` must not broadcast redundant `RoomsUpdated`.
    while rx.try_recv().is_ok() {}
    engine.clear_draft(room_id).unwrap();
    assert!(
        rx.try_recv().is_err(),
        "clearing an already-absent draft must not broadcast RoomsUpdated"
    );
    let draft = alkemio_domain::Draft {
        room_id,
        text: "typing...".into(),
        reply_to_message_id: None,
        thread_root_id: None,
        editing_message_id: None,
        updated_at_ms: 100,
    };
    engine.save_draft(&draft).unwrap();
    assert!(matches!(rx.try_recv(), Ok(CoreEvent::RoomsUpdated(_))));
    engine
        .save_draft(&alkemio_domain::Draft {
            updated_at_ms: 200,
            ..draft
        })
        .unwrap();
    assert!(
        rx.try_recv().is_err(),
        "saving identical draft text must not broadcast RoomsUpdated"
    );

    engine.shutdown().await.unwrap();
    srv.abort();
}

#[tokio::test]
async fn media_upload_503_is_never_auto_retried_while_post_upload_send_503_retries_idempotently() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();

    let upload_calls = Arc::new(AtomicUsize::new(0));
    let send_calls = Arc::new(AtomicUsize::new(0));
    let send_paths = Arc::new(Mutex::new(Vec::<String>::new()));
    let fail_upload = Arc::new(AtomicBool::new(true));
    let confirmed_media_id = MessageId(Uuid::new_v4());

    let upload_srv = upload_calls.clone();
    let send_srv = send_calls.clone();
    let paths_srv = send_paths.clone();
    let fail_upload_srv = fail_upload.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let upload_calls = upload_srv.clone();
            let send_calls = send_srv.clone();
            let send_paths = paths_srv.clone();
            let fail_upload = fail_upload_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let raw = String::from_utf8_lossy(&buf[..n]);
                let first_line = raw.lines().next().unwrap_or("");
                let path = first_line
                    .split_whitespace()
                    .nth(1)
                    .unwrap_or("")
                    .to_string();
                let resp = if path.contains("/_matrix/media/v3/upload") {
                    upload_calls.fetch_add(1, Ordering::SeqCst);
                    if fail_upload.load(Ordering::SeqCst) {
                        let body = "<!doctype html><html data-alkemio-maintenance></html>";
                        format!(
                            "HTTP/1.1 503 Service Unavailable\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            body.len(),
                            body
                        )
                    } else {
                        let body = r#"{"content_uri":"mxc://alkem.io/media-idempotent"}"#;
                        format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            body.len(),
                            body
                        )
                    }
                } else if path.contains("/send/m.room.message/") {
                    send_paths.lock().unwrap().push(path);
                    let attempt = send_calls.fetch_add(1, Ordering::SeqCst);
                    if attempt == 0 {
                        let body = "<!doctype html><html data-alkemio-maintenance></html>";
                        format!(
                            "HTTP/1.1 503 Service Unavailable\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            body.len(),
                            body
                        )
                    } else {
                        let body = format!("{{\"event_id\":\"${}\"}}", confirmed_media_id.0);
                        format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            body.len(),
                            body
                        )
                    }
                } else {
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}".to_string()
                };
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.shutdown().await;
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let sample_file = dir.path().join("photo.png");
    std::fs::write(&sample_file, b"fake-png-bytes").unwrap();

    let mut cfg = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        format!("127.0.0.1:{port}"),
        dir.path().to_path_buf(),
        OidcConfig::default(),
    );
    cfg.outbox_retry_backoffs_ms = vec![15, 30, 50];
    let engine = MessengerEngine::new(cfg, Arc::new(InMemorySecureStore::default())).unwrap();
    let actor = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", actor.0),
            device_id: DeviceId("dev-media-retry".into()),
            access_token: "at-media".into(),
            refresh_token: Some("rt-media".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();

    // Seed `room_id` in `rooms` so `enqueue_media_message`'s membership-generation check admits it.
    {
        let server_name = format!("127.0.0.1:{port}");
        let acct_dir = alkemio_core::account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            &server_name,
            actor,
        );
        let acct_store = alkemio_store::LocalStore::open(&acct_dir, 1024 * 1024).unwrap();
        acct_store
            .upsert_room(&alkemio_domain::RoomSummary {
                id: room_id,
                matrix_room_id: format!("!{}:{server_name}", room_id.0),
                kind: alkemio_domain::RoomKind::Direct,
                title: "Media Retry Room".into(),
                topic: None,
                avatar_mxc: None,
                avatar_monogram: "MR".into(),
                avatar_color_index: 0,
                unread_count: 0,
                highlight_count: 0,
                last_message_id: None,
                last_message_preview: None,
                last_message_ts_ms: None,
                typing_actors: vec![],
                typing_names: Vec::new(),
                is_pinned: false,
                is_muted: false,
                is_archived: false,
                is_marked_unread: false,
                draft_text: None,
                peer_presence: None,
                fully_read_event_id: None,
                fully_read_up_to_ts_ms: None,
                peer_read_event_id: None,
                peer_read_up_to_ts_ms: None,
                direct_peer_id: None,
                is_virtual_contributor: false,
                active_call_id: None,
                active_call_participants: vec![],
                active_call_memberships: vec![],
                folder_ids: Vec::new(),
                context: None,
                capabilities: alkemio_domain::RoomCapabilities::default(),
            })
            .unwrap();
    }

    // 1. Non-idempotent POST /upload returning 503 MUST fail immediately after 1 attempt.
    let first = engine
        .enqueue_media_message(alkemio_core::EnqueueMediaRequest {
            room_id,
            local_path: sample_file.to_string_lossy().to_string(),
            filename: "photo.png".into(),
            mime_type: "image/png".into(),
            caption: None,
            is_voice_note: false,
            reply_to: None,
            thread_root: None,
            clear_draft_rev: None,
            expected_membership_gen: None,
        })
        .await
        .unwrap();
    let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(2);
    loop {
        if let Ok(items) = engine.cached_timeline(room_id, None, 10)
            && items
                .iter()
                .any(|m| m.id == first.local_echo_id && m.send_state == SendState::Failed)
        {
            break;
        }
        assert!(tokio::time::Instant::now() < deadline);
        tokio::time::sleep(std::time::Duration::from_millis(15)).await;
    }
    tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    assert_eq!(
        upload_calls.load(Ordering::SeqCst),
        1,
        "non-idempotent media upload must never be auto-retried"
    );

    // 2. Once POST /upload succeeds, transient 503 on PUT /send MUST retry ONLY the send
    //    using the exact same txn_id without re-uploading bytes!
    fail_upload.store(false, Ordering::SeqCst);
    let second = engine
        .enqueue_media_message(alkemio_core::EnqueueMediaRequest {
            room_id,
            local_path: sample_file.to_string_lossy().to_string(),
            filename: "photo.png".into(),
            mime_type: "image/png".into(),
            caption: None,
            is_voice_note: false,
            reply_to: None,
            thread_root: None,
            clear_draft_rev: None,
            expected_membership_gen: None,
        })
        .await
        .unwrap();
    let deadline2 = tokio::time::Instant::now() + std::time::Duration::from_secs(3);
    loop {
        if let Ok(items) = engine.cached_timeline(room_id, None, 10)
            && items
                .iter()
                .any(|m| m.id == confirmed_media_id && m.send_state == SendState::Sent)
        {
            break;
        }
        assert!(tokio::time::Instant::now() < deadline2);
        tokio::time::sleep(std::time::Duration::from_millis(15)).await;
    }
    assert_eq!(
        upload_calls.load(Ordering::SeqCst),
        2,
        "second media item must upload once and reuse uploaded_mxc across send retries"
    );
    let paths = send_paths.lock().unwrap().clone();
    assert_eq!(paths.len(), 2);
    assert!(
        paths
            .iter()
            .all(|p| p.ends_with(&second.txn_id.to_string())),
        "post-upload media send retry must reuse exact txn_id: {paths:?}"
    );

    engine.shutdown().await.unwrap();
    srv.abort();
}

#[tokio::test]
async fn outbox_backoff_preserves_same_room_order_does_not_block_other_rooms_and_allows_cancellation()
 {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();

    let room_a = RoomId(Uuid::new_v4());
    let room_b = RoomId(Uuid::new_v4());
    let confirmed_b = MessageId(Uuid::new_v4());
    let confirmed_a2 = MessageId(Uuid::new_v4());
    let room_a_attempts = Arc::new(AtomicUsize::new(0));
    let room_a_attempted = Arc::new(tokio::sync::Notify::new());
    let seen_a_paths = Arc::new(Mutex::new(Vec::<String>::new()));
    let fail_a_txn = Arc::new(Mutex::new(String::new()));

    let room_a_hex = room_a.0.to_string();
    let attempts_srv = room_a_attempts.clone();
    let attempted_srv = room_a_attempted.clone();
    let seen_a_srv = seen_a_paths.clone();
    let fail_a_srv = fail_a_txn.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let room_a_hex = room_a_hex.clone();
            let attempts = attempts_srv.clone();
            let attempted = attempted_srv.clone();
            let seen_a = seen_a_srv.clone();
            let fail_a = fail_a_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let raw = String::from_utf8_lossy(&buf[..n]);
                let first_line = raw.lines().next().unwrap_or("");
                let path = first_line
                    .split_whitespace()
                    .nth(1)
                    .unwrap_or("")
                    .to_string();
                let resp = if path.contains(&room_a_hex) {
                    seen_a.lock().unwrap().push(path.clone());
                    let fail_target = fail_a.lock().unwrap().clone();
                    if fail_target.is_empty() || path.ends_with(&fail_target) {
                        attempts.fetch_add(1, Ordering::SeqCst);
                        attempted.notify_one();
                        let body = "<!doctype html><html data-alkemio-maintenance></html>";
                        format!(
                            "HTTP/1.1 503 Service Unavailable\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            body.len(),
                            body
                        )
                    } else {
                        let body = format!("{{\"event_id\":\"${}\"}}", confirmed_a2.0);
                        format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            body.len(),
                            body
                        )
                    }
                } else {
                    let body = format!("{{\"event_id\":\"${}\"}}", confirmed_b.0);
                    format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    )
                };
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.shutdown().await;
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let mut cfg = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        format!("127.0.0.1:{port}"),
        dir.path().to_path_buf(),
        OidcConfig::default(),
    );
    // Long 5-second backoff for room A so any head-of-line sleep would immediately fail our 1s assertion.
    cfg.outbox_retry_backoffs_ms = vec![5_000];
    let engine = MessengerEngine::new(cfg, Arc::new(InMemorySecureStore::default())).unwrap();
    let actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", actor.0),
            device_id: DeviceId("dev-nonblocking".into()),
            access_token: "at-nb".into(),
            refresh_token: Some("rt-nb".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();

    // 1. Enqueue room A msg 1 (hits 503 and enters 5s scheduled backoff).
    let item_a1 = engine
        .enqueue_text_message(
            room_a,
            MessageBody {
                plain: "first in room A".into(),
                html: None,
                mentions: Mentions::default(),
            },
            None,
            None,
        )
        .await
        .unwrap();
    *fail_a_txn.lock().unwrap() = item_a1.txn_id.to_string();
    tokio::time::timeout(
        std::time::Duration::from_secs(2),
        room_a_attempted.notified(),
    )
    .await
    .expect("room A initial attempt should fire");
    tokio::time::sleep(std::time::Duration::from_millis(50)).await;

    // 2. Enqueue a SECOND message in the SAME room A while msg 1 is waiting in backoff:
    //    msg 2 MUST wait behind msg 1 (never reversing message order in room A!).
    let item_a2 = engine
        .enqueue_text_message(
            room_a,
            MessageBody {
                plain: "second in room A".into(),
                html: None,
                mentions: Mentions::default(),
            },
            None,
            None,
        )
        .await
        .unwrap();

    // 3. Enqueue room B while room A is waiting in its 5s backoff: room B MUST send immediately!
    let started_b = tokio::time::Instant::now();
    engine
        .enqueue_text_message(
            room_b,
            MessageBody {
                plain: "fast in room B".into(),
                html: None,
                mentions: Mentions::default(),
            },
            None,
            None,
        )
        .await
        .unwrap();
    let deadline_b = started_b + std::time::Duration::from_millis(1000);
    loop {
        if let Ok(items) = engine.cached_timeline(room_b, None, 10)
            && items
                .iter()
                .any(|m| m.id == confirmed_b && m.send_state == SendState::Sent)
        {
            break;
        }
        assert!(
            tokio::time::Instant::now() < deadline_b,
            "room B send was blocked by room A's 5s backoff!"
        );
        tokio::time::sleep(std::time::Duration::from_millis(15)).await;
    }

    // Confirm room A's msg 2 has STILL not bypassed msg 1!
    {
        let a_paths = seen_a_paths.lock().unwrap();
        assert_eq!(
            a_paths.len(),
            1,
            "msg 2 in room A must wait behind backed-off msg 1: {a_paths:?}"
        );
        assert!(a_paths[0].ends_with(&item_a1.txn_id.to_string()));
    }

    // 4. Cancelling msg 1 during backoff MUST succeed immediately AND unblock msg 2 right away!
    engine
        .cancel_outbox_item(item_a1.txn_id)
        .await
        .expect("cancelling an outbox item waiting in backoff must succeed");

    let deadline_a2 = tokio::time::Instant::now() + std::time::Duration::from_secs(2);
    loop {
        if let Ok(items) = engine.cached_timeline(room_a, None, 10)
            && items
                .iter()
                .any(|m| m.id == confirmed_a2 && m.send_state == SendState::Sent)
        {
            break;
        }
        assert!(
            tokio::time::Instant::now() < deadline_a2,
            "msg 2 in room A did not send promptly after cancelling msg 1"
        );
        tokio::time::sleep(std::time::Duration::from_millis(15)).await;
    }
    let a_items = engine.cached_timeline(room_a, None, 10).unwrap();
    assert_eq!(a_items.len(), 1);
    assert_eq!(a_items[0].id, confirmed_a2);
    assert!(
        seen_a_paths
            .lock()
            .unwrap()
            .last()
            .is_some_and(|p| p.ends_with(&item_a2.txn_id.to_string()))
    );
    assert_eq!(room_a_attempts.load(Ordering::SeqCst), 1);

    engine.shutdown().await.unwrap();
    srv.abort();
}

#[tokio::test]
async fn stalled_list_message_reactions_is_cancelled_immediately_by_shutdown() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();

    let rxn_started = Arc::new(tokio::sync::Notify::new());
    let rxn_started_srv = rxn_started.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let started = rxn_started_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let raw = String::from_utf8_lossy(&buf[..n]);
                if raw.contains("/m.annotation/m.reaction") {
                    started.notify_one();
                    // Hold connection open indefinitely until cancelled.
                    tokio::time::sleep(std::time::Duration::from_secs(60)).await;
                } else {
                    let _ = socket
                        .write_all(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}")
                        .await;
                }
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let cfg = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        format!("127.0.0.1:{port}"),
        dir.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(cfg, Arc::new(InMemorySecureStore::default())).unwrap());
    let actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: format!("127.0.0.1:{port}"),
            actor_id: actor,
            matrix_user_id: format!("@{}:127.0.0.1:{port}", actor.0),
            device_id: DeviceId("dev-rxn-cancel".into()),
            access_token: "at-rxn-cancel".into(),
            refresh_token: Some("rt-rxn-cancel".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();

    let engine_task = engine.clone();
    let lookup = tokio::spawn(async move {
        engine_task
            .list_message_reactions(RoomId(Uuid::new_v4()), MessageId(Uuid::new_v4()))
            .await
    });
    tokio::time::timeout(std::time::Duration::from_secs(2), rxn_started.notified())
        .await
        .expect("reaction request should reach mock server");

    engine.shutdown().await.unwrap();
    let res = tokio::time::timeout(std::time::Duration::from_secs(1), lookup)
        .await
        .expect("stalled list_message_reactions must abort immediately on shutdown")
        .unwrap();
    assert!(
        matches!(res, Err(alkemio_domain::DomainError::Unavailable(_))),
        "expected Unavailable cancellation error, got {res:?}"
    );
    srv.abort();
}

#[tokio::test]
async fn wp_m3_moderation_vc_reset_and_leave_room_update_local_state_and_events() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();

    let me = ActorId(Uuid::new_v4());
    let vc_peer = ActorId(Uuid::new_v4());
    let banned_peer = ActorId(Uuid::new_v4());
    let dm_room = RoomId(Uuid::new_v4());
    let group_room = RoomId(Uuid::new_v4());
    let msg_id = MessageId(Uuid::new_v4());
    let server_name = format!("127.0.0.1:{port}");
    let codec = alkemio_domain::MatrixIdCodec::new(&server_name).unwrap();

    let gql_profile_hits = Arc::new(AtomicUsize::new(0));
    let gql_reset_hits = Arc::new(AtomicUsize::new(0));
    let leave_hits = Arc::new(AtomicUsize::new(0));
    let unban_hits = Arc::new(AtomicUsize::new(0));

    let gql_profile_srv = gql_profile_hits.clone();
    let gql_reset_srv = gql_reset_hits.clone();
    let leave_srv = leave_hits.clone();
    let unban_srv = unban_hits.clone();
    let banned_mxid = codec.format_user(banned_peer);
    let vc_id_str = vc_peer.0.to_string();
    let dm_id_str = dm_room.0.to_string();

    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let gql_profile = gql_profile_srv.clone();
            let gql_reset = gql_reset_srv.clone();
            let leave = leave_srv.clone();
            let unban = unban_srv.clone();
            let banned_mxid = banned_mxid.clone();
            let vc_id_str = vc_id_str.clone();
            let dm_id_str = dm_id_str.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16384];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let raw = String::from_utf8_lossy(&buf[..n]);
                let first_line = raw.lines().next().unwrap_or("");
                let path = first_line.split_whitespace().nth(1).unwrap_or("");
                let body_str = raw.split("\r\n\r\n").nth(1).unwrap_or("");

                let resp_body = if path == "/graphql" {
                    if body_str.contains("AlkemioActorProfile") {
                        gql_profile.fetch_add(1, Ordering::SeqCst);
                        format!(
                            r#"{{"data":{{"node":{{"__typename":"Agent","id":"{vc_id_str}","actorType":"virtual_contributor","kind":"VC","handle":"guide","about":{{"displayName":"Alkemio Guide","tagline":null,"description":null,"location":null,"facets":[]}},"can":{{"read":true,"update":false,"delete":false,"message":true,"invite":false}},"knowledgeDescription":"Help","keywords":[],"links":[]}}}}}}"#
                        )
                    } else if body_str.contains("AlkemioResetConversation") {
                        gql_reset.fetch_add(1, Ordering::SeqCst);
                        format!(r#"{{"data":{{"resetConversation":{{"id":"{dm_id_str}"}}}}}}"#)
                    } else {
                        r#"{"data":{}}"#.to_string()
                    }
                } else if path.contains("/_matrix/media/v3/upload") {
                    r#"{"content_uri":"mxc://127.0.0.1/new-group-avatar"}"#.to_string()
                } else if path.ends_with("/state/m.room.name")
                    || path.ends_with("/state/m.room.avatar")
                {
                    r#"{"event_id":"$state-updated"}"#.to_string()
                } else if path.contains("/members?membership=ban") {
                    format!(
                        r#"{{"chunk":[{{"type":"m.room.member","state_key":"{banned_mxid}","content":{{"membership":"ban","displayname":"Blocked Bob"}}}}]}}"#
                    )
                } else if path.ends_with("/unban") {
                    unban.fetch_add(1, Ordering::SeqCst);
                    "{}".to_string()
                } else if path.ends_with("/leave") {
                    leave.fetch_add(1, Ordering::SeqCst);
                    "{}".to_string()
                } else {
                    "{}".to_string()
                };
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    resp_body.len(),
                    resp_body
                );
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.shutdown().await;
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let cfg = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        server_name.clone(),
        dir.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine = MessengerEngine::new(cfg, Arc::new(InMemorySecureStore::default())).unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: server_name.clone(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId("dev-m3".into()),
            access_token: "at-m3".into(),
            refresh_token: Some("rt-m3".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();

    let acct_dir = alkemio_core::account_storage_dir(
        dir.path(),
        &base,
        &base.join("/graphql").unwrap(),
        &server_name,
        me,
    );
    let acct_store = alkemio_store::LocalStore::open(&acct_dir, 1024 * 1024).unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: dm_room,
            matrix_room_id: codec.format_room(dm_room),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Alkemio Guide".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "AG".into(),
            avatar_color_index: 2,
            unread_count: 1,
            highlight_count: 0,
            last_message_id: Some(msg_id),
            last_message_preview: Some("Ask me anything".into()),
            last_message_ts_ms: Some(2000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: Some(vc_peer),
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: group_room,
            matrix_room_id: codec.format_room(group_room),
            kind: alkemio_domain::RoomKind::Group,
            title: "Old Group".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "OG".into(),
            avatar_color_index: 3,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: Some(1500),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities {
                can_send_message: true,
                can_react: true,
                can_edit_info: true,
                can_invite: true,
                can_kick_ban: true,
                can_manage_roles: true,
                ..alkemio_domain::RoomCapabilities::default()
            },
        })
        .unwrap();
    acct_store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: msg_id,
            matrix_event_id: codec.format_event(msg_id),
            room_id: dm_room,
            sender_id: vc_peer,
            sender_name: Some("Alkemio Guide".into()),
            sender_avatar_mxc: None,
            sender_avatar_monogram: "AG".into(),
            sender_avatar_color_index: 2,
            sender_is_virtual_contributor: false,
            timestamp_ms: 2000,
            content: MessageContent::Text(MessageBody {
                plain: "Ask me anything".into(),
                html: None,
                mentions: Mentions::default(),
            }),
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![],
            send_state: SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();

    let mut rx = engine.subscribe();

    // 1. `refresh_direct_peer_kind` identifies Virtual Contributor once and caches it in SQLite.
    assert!(engine.refresh_direct_peer_kind(dm_room).await.unwrap());
    assert_eq!(gql_profile_hits.load(Ordering::SeqCst), 1);
    assert!(engine.refresh_direct_peer_kind(dm_room).await.unwrap());
    assert_eq!(
        gql_profile_hits.load(Ordering::SeqCst),
        1,
        "second refresh_direct_peer_kind must hit SQLite cache"
    );
    let rooms = engine
        .cached_conversations(&alkemio_domain::ChatFilter::All, false)
        .unwrap();
    let dm_summary = rooms.iter().find(|r| r.id == dm_room).unwrap();
    assert!(dm_summary.is_virtual_contributor);
    assert!(dm_summary.capabilities.can_reset_conversation);

    // 2. `reset_virtual_contributor_conversation` clears local timeline + summary & emits events.
    while rx.try_recv().is_ok() {}
    engine
        .reset_virtual_contributor_conversation(dm_room)
        .await
        .unwrap();
    assert_eq!(gql_reset_hits.load(Ordering::SeqCst), 1);
    assert!(
        engine
            .cached_timeline(dm_room, None, 20)
            .unwrap()
            .is_empty()
    );
    let mut saw_tl = false;
    let mut saw_rooms = false;
    while let Ok(ev) = rx.try_recv() {
        match ev {
            CoreEvent::TimelineUpdated { room_id } if room_id == dm_room => saw_tl = true,
            CoreEvent::RoomsUpdated(list) => {
                if let Some(dm_r) = list.iter().find(|r| r.id == dm_room) {
                    assert_eq!(dm_r.last_message_preview, None);
                    assert_eq!(dm_r.unread_count, 0);
                    saw_rooms = true;
                }
            }
            _ => {}
        }
    }
    assert!(saw_tl && saw_rooms);

    // 3. `set_room_name` + `set_room_avatar_from_file` + `list_banned_members` + `unban_member`.
    engine.set_room_name(group_room, "Core Team").await.unwrap();
    let avatar_path = dir.path().join("group.png");
    std::fs::write(&avatar_path, [0x89, b'P', b'N', b'G']).unwrap();
    let mxc = engine
        .set_room_avatar_from_file(
            group_room,
            avatar_path.to_str().unwrap(),
            "group.png",
            "image/png",
        )
        .await
        .unwrap();
    assert_eq!(mxc, "mxc://127.0.0.1/new-group-avatar");
    let rooms_after_mod = engine
        .cached_conversations(&alkemio_domain::ChatFilter::All, false)
        .unwrap();
    let grp = rooms_after_mod.iter().find(|r| r.id == group_room).unwrap();
    assert_eq!(grp.title, "Core Team");
    assert_eq!(grp.avatar_monogram, "CT");
    assert_eq!(
        grp.avatar_mxc.as_deref(),
        Some("mxc://127.0.0.1/new-group-avatar")
    );

    let banned = engine.list_banned_members(group_room).await.unwrap();
    assert_eq!(banned.len(), 1);
    assert_eq!(banned[0].actor_id, banned_peer);
    engine.unban_member(group_room, banned_peer).await.unwrap();
    assert_eq!(unban_hits.load(Ordering::SeqCst), 1);

    // 4. `leave_room` removes room locally and broadcasts `RoomsUpdated`.
    engine.leave_room(group_room).await.unwrap();
    assert_eq!(leave_hits.load(Ordering::SeqCst), 1);
    let remaining = engine
        .cached_conversations(&alkemio_domain::ChatFilter::All, false)
        .unwrap();
    assert!(remaining.iter().all(|r| r.id != group_room));

    engine.shutdown().await.unwrap();
    srv.abort();
}

#[tokio::test]
async fn wp_m3_review_fixes_join_token_leave_room_serialization_and_stale_pre_reset_history() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();

    let me = ActorId(Uuid::new_v4());
    let peer = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let msg_id = MessageId(Uuid::new_v4());
    let server_name = format!("127.0.0.1:{port}");
    let codec = alkemio_domain::MatrixIdCodec::new(&server_name).unwrap();

    let delay_counter = Arc::new(AtomicUsize::new(0));
    let send_delay_hits = Arc::new(AtomicUsize::new(0));
    let notify_bodies = Arc::new(Mutex::new(Vec::<String>::new()));
    let left_room = Arc::new(AtomicBool::new(false));
    let leave_entered = Arc::new(tokio::sync::Notify::new());
    let release_leave = Arc::new(tokio::sync::Notify::new());
    let history_entered = Arc::new(tokio::sync::Notify::new());
    let release_history = Arc::new(tokio::sync::Notify::new());

    let delay_counter_s = delay_counter.clone();
    let send_delay_s = send_delay_hits.clone();
    let notify_bodies_s = notify_bodies.clone();
    let left_room_s = left_room.clone();
    let leave_entered_s = leave_entered.clone();
    let release_leave_s = release_leave.clone();
    let history_entered_s = history_entered.clone();
    let release_history_s = release_history.clone();
    let base_str = base.to_string();
    let room_id_str = room_id.0.to_string();
    let ev_str = codec.format_event(msg_id);
    let peer_str = codec.format_user(peer);

    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let delay_counter = delay_counter_s.clone();
            let send_delay = send_delay_s.clone();
            let notify_bodies = notify_bodies_s.clone();
            let left_room = left_room_s.clone();
            let leave_entered = leave_entered_s.clone();
            let release_leave = release_leave_s.clone();
            let history_entered = history_entered_s.clone();
            let release_history = release_history_s.clone();
            let base_str = base_str.clone();
            let room_id_str = room_id_str.clone();
            let ev_str = ev_str.clone();
            let peer_str = peer_str.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16384];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let raw = String::from_utf8_lossy(&buf[..n]);
                let first_line = raw.lines().next().unwrap_or("");
                let path = first_line.split_whitespace().nth(1).unwrap_or("");
                let (status, resp_body) = if path.contains("/rtc/transports") {
                    (
                        "200 OK",
                        format!(
                            r#"{{"rtc_transports":[{{"type":"livekit","livekit_service_url":"{base_str}lk/"}}]}}"#
                        ),
                    )
                } else if path.contains("/openid/request_token") {
                    (
                        "200 OK",
                        r#"{"access_token":"oid","token_type":"Bearer","matrix_server_name":"test","expires_in":3600}"#
                            .to_string(),
                    )
                } else if path.contains("/lk/sfu/get") {
                    if left_room.load(Ordering::SeqCst) {
                        (
                            "403 Forbidden",
                            r#"{"errcode":"M_FORBIDDEN","error":"not in room"}"#.to_string(),
                        )
                    } else {
                        (
                            "200 OK",
                            r#"{"url":"wss://lk.test","jwt":"jwt-token"}"#.to_string(),
                        )
                    }
                } else if path.contains("/state/org.matrix.msc3401.call.member/") {
                    if left_room.load(Ordering::SeqCst) {
                        (
                            "403 Forbidden",
                            r#"{"errcode":"M_FORBIDDEN","error":"left room"}"#.to_string(),
                        )
                    } else {
                        let seq = delay_counter.load(Ordering::SeqCst) + 1;
                        ("200 OK", format!(r#"{{"event_id":"$cm-{seq}"}}"#))
                    }
                } else if path.contains("/send/org.matrix.msc4075.rtc.notification/") {
                    let body_str = raw.split("\r\n\r\n").nth(1).unwrap_or("").to_string();
                    notify_bodies.lock().unwrap().push(body_str);
                    ("200 OK", format!(r#"{{"event_id":"{ev_str}"}}"#))
                } else if path.contains("/delayed_event/org.matrix.msc3401.call.member/") {
                    let id = delay_counter.fetch_add(1, Ordering::SeqCst) + 1;
                    ("200 OK", format!(r#"{{"delay_id":"delay-{id}"}}"#))
                } else if path.contains("/delayed_events/") && path.ends_with("/send") {
                    send_delay.fetch_add(1, Ordering::SeqCst);
                    ("200 OK", "{}".to_string())
                } else if path.contains("/delayed_events/") {
                    ("200 OK", "{}".to_string())
                } else if path.ends_with("/leave") {
                    leave_entered.notify_one();
                    release_leave.notified().await;
                    left_room.store(true, Ordering::SeqCst);
                    ("200 OK", "{}".to_string())
                } else if path.contains("/messages") {
                    history_entered.notify_one();
                    release_history.notified().await;
                    (
                        "200 OK",
                        format!(
                            r#"{{"chunk":[{{"type":"m.room.message","event_id":"{ev_str}","sender":"{peer_str}","origin_server_ts":1000,"content":{{"msgtype":"m.text","body":"deleted pre-reset message"}}}}],"end":"prev-tok"}}"#
                        ),
                    )
                } else if path == "/graphql" {
                    (
                        "200 OK",
                        format!(r#"{{"data":{{"resetConversation":{{"id":"{room_id_str}"}}}}}}"#),
                    )
                } else {
                    ("200 OK", "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    resp_body.len(),
                    resp_body
                );
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.shutdown().await;
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let cfg = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        server_name.clone(),
        dir.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(cfg, Arc::new(InMemorySecureStore::default())).unwrap());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: server_name.clone(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId("dev-m3-r2".into()),
            access_token: "at-m3-r2".into(),
            refresh_token: Some("rt-m3-r2".into()),
            expires_at_unix_secs: Some(i64::MAX / 2),
        })
        .await
        .unwrap();

    let acct_dir = alkemio_core::account_storage_dir(
        dir.path(),
        &base,
        &base.join("/graphql").unwrap(),
        &server_name,
        me,
    );
    let acct_store = alkemio_store::LocalStore::open(&acct_dir, 1024 * 1024).unwrap();
    acct_store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Guide".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "G".into(),
            avatar_color_index: 1,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: Some(1000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: Some(peer),
            is_virtual_contributor: true,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();

    // Finding #7: in-flight `fetch_room_history` started BEFORE VC reset MUST return an empty
    // page (never the pre-reset messages) once `reset_virtual_contributor_conversation` completes.
    let eng_hist = engine.clone();
    let hist_task =
        tokio::spawn(async move { eng_hist.fetch_room_history(room_id, None, 20).await });
    history_entered.notified().await;
    engine
        .reset_virtual_contributor_conversation(room_id)
        .await
        .unwrap();
    release_history.notify_one();
    let stale_page = hist_task.await.unwrap().unwrap();
    assert!(
        stale_page.items.is_empty(),
        "pre-reset history response must not return deleted messages"
    );
    assert_eq!(stale_page.next_batch, None);
    assert!(
        engine
            .cached_timeline(room_id, None, 20)
            .unwrap()
            .is_empty()
    );

    // Finding #1 & #2: stale `join_token` rollback MUST NOT tear down replacement join, AND
    // `send_call_notify` MUST reject stale/inactive join tokens while linking the active
    // attempt's `member_event_id` via MSC4075 `m.reference`.
    let creds1 = engine.join_call(room_id, "call-1").await.unwrap();
    let creds2 = engine.join_call(room_id, "call-2").await.unwrap();
    assert_ne!(creds1.join_token, creds2.join_token);
    assert_eq!(creds1.member_event_id.as_deref(), Some("$cm-1"));
    assert_eq!(creds2.member_event_id.as_deref(), Some("$cm-2"));
    assert!(
        matches!(
            engine
                .send_call_notify(room_id, "call-1", &creds1.join_token, true)
                .await,
            Err(alkemio_domain::DomainError::Unavailable(_))
        ),
        "stale join_token must not send a call notification"
    );
    assert!(notify_bodies.lock().unwrap().is_empty());

    engine
        .send_call_notify(room_id, "call-2", &creds2.join_token, true)
        .await
        .unwrap();
    {
        let sent = notify_bodies.lock().unwrap();
        assert_eq!(sent.len(), 1);
        let parsed: serde_json::Value = serde_json::from_str(&sent[0]).unwrap();
        assert_eq!(parsed["m.relates_to"]["rel_type"], "m.reference");
        assert_eq!(parsed["m.relates_to"]["event_id"], "$cm-2");
    }

    let sends_before = send_delay_hits.load(Ordering::SeqCst);
    engine
        .leave_call_attempt(room_id, &creds1.join_token)
        .await
        .unwrap();
    assert_eq!(
        send_delay_hits.load(Ordering::SeqCst),
        sends_before,
        "stale join_token leave must be a no-op and keep replacement call active"
    );
    // Matching `creds2.join_token` DOES leave the active call.
    engine
        .leave_call_attempt(room_id, &creds2.join_token)
        .await
        .unwrap();
    assert_eq!(send_delay_hits.load(Ordering::SeqCst), sends_before + 1);
    // After leaving, `send_call_notify` must also refuse to send an unlinked ring.
    assert!(matches!(
        engine
            .send_call_notify(room_id, "call-2", &creds2.join_token, true)
            .await,
        Err(alkemio_domain::DomainError::Unavailable(_))
    ));
    assert_eq!(notify_bodies.lock().unwrap().len(), 1);

    // Finding #2: `leave_room` holds `call_lock` across `/leave`, fencing out a concurrent `join_call`.
    let eng_leave = engine.clone();
    let leave_task = tokio::spawn(async move { eng_leave.leave_room(room_id).await });
    leave_entered.notified().await;
    let eng_join = engine.clone();
    let join_task = tokio::spawn(async move { eng_join.join_call(room_id, "race-call").await });
    tokio::time::sleep(std::time::Duration::from_millis(40)).await;
    assert!(
        !join_task.is_finished(),
        "join_call must block behind leave_room's call_lock until room departure finishes"
    );
    release_leave.notify_one();
    leave_task.await.unwrap().unwrap();
    let join_res = join_task.await.unwrap();
    assert!(
        join_res.is_err(),
        "join_call serialized after leave_room must fail cleanly, got {join_res:?}"
    );

    engine.shutdown().await.unwrap();
    srv.abort();
}

#[tokio::test]
async fn wp_m3b_media_transfer_progress_and_cancellation() {
    use std::sync::atomic::AtomicUsize;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let server_name = "alkem.io".to_string();
    let actor_id = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new(&server_name).unwrap();

    let slow_upload_entered = Arc::new(tokio::sync::Notify::new());
    let slow_upload_release = Arc::new(tokio::sync::Notify::new());
    let slow_download_release = Arc::new(tokio::sync::Notify::new());
    let send_hits = Arc::new(AtomicUsize::new(0));
    let fast_payload: Arc<Vec<u8>> = Arc::new((0..(160 * 1024)).map(|i| (i % 251) as u8).collect());

    let slow_dl_id = Uuid::new_v4();
    let fast_dl_id = Uuid::new_v4();
    let slow_dl_mxc = format!("mxc://alkem.io/{slow_dl_id}");
    let fast_dl_mxc = format!("mxc://alkem.io/{fast_dl_id}");
    let slow_dl_path = format!("/_matrix/client/v1/media/download/alkem.io/{slow_dl_id}");
    let fast_dl_path = format!("/_matrix/client/v1/media/download/alkem.io/{fast_dl_id}");

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}/")).unwrap();

    let slow_up_in = slow_upload_entered.clone();
    let slow_up_rel = slow_upload_release.clone();
    let slow_dl_rel = slow_download_release.clone();
    let send_hits_s = send_hits.clone();
    let fast_payload_s = fast_payload.clone();
    let slow_dl_path_s = slow_dl_path.clone();
    let fast_dl_path_s = fast_dl_path.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let slow_up_in = slow_up_in.clone();
            let slow_up_rel = slow_up_rel.clone();
            let slow_dl_rel = slow_dl_rel.clone();
            let send_hits = send_hits_s.clone();
            let fast_payload = fast_payload_s.clone();
            let slow_dl_path = slow_dl_path_s.clone();
            let fast_dl_path = fast_dl_path_s.clone();
            tokio::spawn(async move {
                // Read HTTP headers first (headers always fit within 16 KiB).
                let mut raw = Vec::new();
                let mut tmp = [0u8; 4096];
                let header_end = loop {
                    let n = socket.read(&mut tmp).await.unwrap_or(0);
                    if n == 0 {
                        return;
                    }
                    raw.extend_from_slice(&tmp[..n]);
                    if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                        break pos + 4;
                    }
                };
                let header_str = String::from_utf8_lossy(&raw[..header_end]).to_string();
                let first_line = header_str.lines().next().unwrap_or("");
                let path = first_line.split_whitespace().nth(1).unwrap_or("");
                let content_len: usize = header_str
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("content-length")
                            .then(|| v.trim().parse().ok())
                            .flatten()
                    })
                    .unwrap_or(0);

                // Drain request body if Content-Length is set.
                let mut body_received = raw.len().saturating_sub(header_end);
                while body_received < content_len {
                    let n = socket.read(&mut tmp).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    body_received += n;
                }

                if path.starts_with("/_matrix/media/v3/upload") && path.contains("stall.bin") {
                    slow_up_in.notify_one();
                    slow_up_rel.notified().await;
                    let resp_body = r#"{"content_uri":"mxc://alkem.io/never-used"}"#;
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        resp_body.len(),
                        resp_body
                    );
                    let _ = socket.write_all(resp.as_bytes()).await;
                } else if path.starts_with("/_matrix/media/v3/upload") {
                    let resp_body = r#"{"content_uri":"mxc://alkem.io/uploaded-fast"}"#;
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        resp_body.len(),
                        resp_body
                    );
                    let _ = socket.write_all(resp.as_bytes()).await;
                } else if path.contains("/send/m.room.message/") {
                    send_hits.fetch_add(1, Ordering::SeqCst);
                    let ev = format!("${}", Uuid::new_v4());
                    let resp_body = format!(r#"{{"event_id":"{ev}"}}"#);
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        resp_body.len(),
                        resp_body
                    );
                    let _ = socket.write_all(resp.as_bytes()).await;
                } else if path == slow_dl_path {
                    let total = 128 * 1024;
                    let headers = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: {total}\r\nConnection: close\r\n\r\n"
                    );
                    let _ = socket.write_all(headers.as_bytes()).await;
                    let first_chunk = vec![0xABu8; 40 * 1024];
                    let _ = socket.write_all(&first_chunk).await;
                    let _ = socket.flush().await;
                    slow_dl_rel.notified().await;
                    let rest = vec![0xCDu8; total - first_chunk.len()];
                    let _ = socket.write_all(&rest).await;
                } else if path == fast_dl_path {
                    let headers = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        fast_payload.len()
                    );
                    let _ = socket.write_all(headers.as_bytes()).await;
                    let _ = socket.write_all(&fast_payload).await;
                } else {
                    let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}";
                    let _ = socket.write_all(resp.as_bytes()).await;
                }
                let _ = socket.shutdown().await;
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let cfg = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        server_name.clone(),
        dir.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(cfg, Arc::new(InMemorySecureStore::default())).unwrap());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: server_name.clone(),
            actor_id,
            matrix_user_id: codec.format_user(actor_id),
            device_id: DeviceId("DEV-M3B".into()),
            access_token: "tok-m3b".into(),
            refresh_token: None,
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();

    let acct_dir = alkemio_core::account_storage_dir(
        dir.path(),
        &base,
        &base.join("/graphql").unwrap(),
        &server_name,
        actor_id,
    );
    let store = alkemio_store::LocalStore::open(&acct_dir, 4 * 1024 * 1024).unwrap();
    store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Media Room".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "MR".into(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: None,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();

    let mut events_rx = engine.subscribe();

    // 1. Active upload cancel during `POST /upload` aborts BEFORE `PUT /send/{txn}` and cleans up
    //    the outbox row, local echo, and staged media file on disk.
    let stall_file = dir.path().join("stall.bin");
    std::fs::write(&stall_file, vec![0x55u8; 96 * 1024]).unwrap();
    let stalled_item = engine
        .enqueue_media_message(EnqueueMediaRequest {
            room_id,
            local_path: stall_file.to_string_lossy().into_owned(),
            filename: "stall.bin".into(),
            mime_type: "application/octet-stream".into(),
            caption: None,
            is_voice_note: false,
            reply_to: None,
            thread_root: None,
            clear_draft_rev: None,
            expected_membership_gen: None,
        })
        .await
        .unwrap();
    let staged_path = match &stalled_item.payload {
        alkemio_domain::OutboxPayload::Media { local_path, .. } => local_path.clone(),
        other => panic!("expected media payload, got {other:?}"),
    };
    assert!(std::path::Path::new(&staged_path).is_file());

    slow_upload_entered.notified().await;
    let cancel_tid = stalled_item.local_echo_id.0.to_string();
    assert!(
        engine.cancel_media_transfer(&cancel_tid).await.unwrap(),
        "cancelling active upload must return true"
    );

    // Wait for terminal `MediaTransferProgress { done: true }` + outbox removal.
    let mut saw_cancel_done = false;
    let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(3);
    while tokio::time::Instant::now() < deadline {
        if let Ok(Ok(ev)) =
            tokio::time::timeout(std::time::Duration::from_millis(200), events_rx.recv()).await
            && let CoreEvent::MediaTransferProgress {
                transfer_id,
                is_upload: true,
                done: true,
                ..
            } = ev
            && transfer_id == cancel_tid
        {
            saw_cancel_done = true;
            break;
        }
    }
    assert!(
        saw_cancel_done,
        "expected terminal done:true event on upload cancel"
    );

    // Allow outbox loop to finish `cancel_sending_upload_with_echo` + staged file cleanup.
    for _ in 0..40 {
        if store.list_outbox_for_room(room_id).unwrap().is_empty()
            && !std::path::Path::new(&staged_path).exists()
        {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    }
    assert!(store.list_outbox_for_room(room_id).unwrap().is_empty());
    assert!(
        engine
            .cached_timeline(room_id, None, 20)
            .unwrap()
            .is_empty()
    );
    assert!(
        !std::path::Path::new(&staged_path).exists(),
        "staged file must be deleted on upload cancel"
    );
    assert_eq!(
        send_hits.load(Ordering::SeqCst),
        0,
        "cancelled upload must never invoke PUT /send"
    );
    slow_upload_release.notify_one();

    // 2. Non-cancelled 160 KiB media upload emits streaming progress and promotes to Sent.
    let fast_file = dir.path().join("fast.bin");
    std::fs::write(&fast_file, &*fast_payload).unwrap();
    let fast_item = engine
        .enqueue_media_message(EnqueueMediaRequest {
            room_id,
            local_path: fast_file.to_string_lossy().into_owned(),
            filename: "fast.bin".into(),
            mime_type: "application/octet-stream".into(),
            caption: None,
            is_voice_note: false,
            reply_to: None,
            thread_root: None,
            clear_draft_rev: None,
            expected_membership_gen: None,
        })
        .await
        .unwrap();
    let fast_tid = fast_item.local_echo_id.0.to_string();
    let mut upload_ticks = Vec::new();
    let mut saw_upload_done = false;
    let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(3);
    while tokio::time::Instant::now() < deadline {
        if let Ok(Ok(ev)) =
            tokio::time::timeout(std::time::Duration::from_millis(200), events_rx.recv()).await
            && let CoreEvent::MediaTransferProgress {
                transfer_id,
                is_upload: true,
                bytes_transferred,
                total_bytes,
                done,
                ..
            } = ev
            && transfer_id == fast_tid
        {
            upload_ticks.push((bytes_transferred, total_bytes, done));
            if done {
                saw_upload_done = true;
                break;
            }
        }
    }
    assert!(
        saw_upload_done,
        "expected upload done:true event: {upload_ticks:?}"
    );
    assert!(
        upload_ticks
            .iter()
            .any(|(b, t, d)| *b > 0 && *t == Some(fast_payload.len() as u64) && !*d),
        "expected intermediate upload progress ticks: {upload_ticks:?}"
    );
    for _ in 0..40 {
        if send_hits.load(Ordering::SeqCst) == 1
            && store.list_outbox_for_room(room_id).unwrap().is_empty()
        {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    }
    assert_eq!(send_hits.load(Ordering::SeqCst), 1);

    // 3. Active download cancel aborts mid-stream, emits done:true, and NEVER writes partial bytes
    //    to `media_cache`.
    let slow_dl_tid = "dl-slow-1".to_string();
    let eng_dl = engine.clone();
    let tid_clone = slow_dl_tid.clone();
    let slow_mxc_clone = slow_dl_mxc.clone();
    let slow_dl_task = tokio::spawn(async move {
        eng_dl
            .fetch_media_path_tracked(
                &slow_mxc_clone,
                alkemio_domain::MediaVariant::Original,
                Some(tid_clone),
                Some(room_id),
            )
            .await
    });

    // Wait for first non-zero download progress tick (after 40 KiB chunk arrives).
    let mut saw_partial_dl = false;
    let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(3);
    while tokio::time::Instant::now() < deadline {
        if let Ok(Ok(ev)) =
            tokio::time::timeout(std::time::Duration::from_millis(200), events_rx.recv()).await
            && let CoreEvent::MediaTransferProgress {
                transfer_id,
                is_upload: false,
                bytes_transferred,
                done: false,
                ..
            } = ev
            && transfer_id == slow_dl_tid
            && bytes_transferred >= 32 * 1024
        {
            saw_partial_dl = true;
            break;
        }
    }
    assert!(
        saw_partial_dl,
        "expected intermediate download progress tick"
    );
    assert!(engine.cancel_media_transfer(&slow_dl_tid).await.unwrap());
    let dl_err = slow_dl_task.await.unwrap();
    assert!(
        matches!(dl_err, Err(alkemio_domain::DomainError::Unavailable(_))),
        "cancelled download must return Unavailable, got {dl_err:?}"
    );
    assert_eq!(
        store
            .get_cached_media(&slow_dl_mxc, alkemio_domain::MediaVariant::Original)
            .unwrap(),
        None,
        "cancelled download must never write partial bytes to media_cache"
    );
    slow_download_release.notify_one();

    // 4. Completed tracked download emits progress + done:true and caches exact bytes.
    let fast_dl_tid = "dl-fast-1".to_string();
    let cached_path = engine
        .fetch_media_path_tracked(
            &fast_dl_mxc,
            alkemio_domain::MediaVariant::Original,
            Some(fast_dl_tid.clone()),
            Some(room_id),
        )
        .await
        .unwrap();
    assert_eq!(std::fs::read(&cached_path).unwrap(), *fast_payload);

    let mut saw_fast_dl_done = false;
    while let Ok(ev) = events_rx.try_recv() {
        if let CoreEvent::MediaTransferProgress {
            transfer_id,
            is_upload: false,
            bytes_transferred,
            total_bytes,
            done: true,
            ..
        } = ev
            && transfer_id == fast_dl_tid
        {
            assert_eq!(bytes_transferred, fast_payload.len() as u64);
            assert_eq!(total_bytes, Some(fast_payload.len() as u64));
            saw_fast_dl_done = true;
        }
    }
    assert!(saw_fast_dl_done, "expected download done:true event");

    engine.shutdown().await.unwrap();
    srv.abort();
}

#[tokio::test]
async fn wp_m3b_forward_message_thread_drafts_and_mark_unread() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let server_name = "alkem.io".to_string();
    let actor_id = ActorId(Uuid::new_v4());
    let peer_id = ActorId(Uuid::new_v4());
    let room_a = RoomId(Uuid::new_v4());
    let room_b = RoomId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new(&server_name).unwrap();

    let sent_bodies: Arc<std::sync::Mutex<Vec<(String, String)>>> =
        Arc::new(std::sync::Mutex::new(Vec::new()));
    let img_bytes: Arc<Vec<u8>> = Arc::new(b"\x89PNG\r\n\x1a\nfake-png-payload".to_vec());
    let src_img_id = Uuid::new_v4();
    let reupload_img_id = Uuid::new_v4();
    let src_img_mxc = format!("mxc://alkem.io/{src_img_id}");
    let reupload_img_mxc = format!("mxc://alkem.io/{reupload_img_id}");
    let src_img_path = format!("/_matrix/client/v1/media/download/alkem.io/{src_img_id}");

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}/")).unwrap();

    let sent_bodies_s = sent_bodies.clone();
    let img_bytes_s = img_bytes.clone();
    let src_img_path_s = src_img_path.clone();
    let reupload_img_mxc_s = reupload_img_mxc.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let sent_bodies = sent_bodies_s.clone();
            let img_bytes = img_bytes_s.clone();
            let src_img_path = src_img_path_s.clone();
            let reupload_img_mxc = reupload_img_mxc_s.clone();
            tokio::spawn(async move {
                let mut raw = Vec::new();
                let mut tmp = [0u8; 4096];
                let header_end = loop {
                    let n = socket.read(&mut tmp).await.unwrap_or(0);
                    if n == 0 {
                        return;
                    }
                    raw.extend_from_slice(&tmp[..n]);
                    if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                        break pos + 4;
                    }
                };
                let header_str = String::from_utf8_lossy(&raw[..header_end]).to_string();
                let first_line = header_str.lines().next().unwrap_or("");
                let path = first_line
                    .split_whitespace()
                    .nth(1)
                    .unwrap_or("")
                    .to_string();
                let content_len: usize = header_str
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("content-length")
                            .then(|| v.trim().parse().ok())
                            .flatten()
                    })
                    .unwrap_or(0);
                while raw.len().saturating_sub(header_end) < content_len {
                    let n = socket.read(&mut tmp).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw.extend_from_slice(&tmp[..n]);
                }
                let req_body = String::from_utf8_lossy(&raw[header_end..]).to_string();

                if path == src_img_path
                    || path.starts_with("/_matrix/client/v1/media/download/alkem.io/")
                {
                    let headers = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        img_bytes.len()
                    );
                    let _ = socket.write_all(headers.as_bytes()).await;
                    let _ = socket.write_all(&img_bytes).await;
                } else if path.starts_with("/_matrix/media/v3/upload") {
                    let resp_body = format!(r#"{{"content_uri":"{reupload_img_mxc}"}}"#);
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        resp_body.len(),
                        resp_body
                    );
                    let _ = socket.write_all(resp.as_bytes()).await;
                } else if path.contains("/send/m.room.message/") {
                    sent_bodies.lock().unwrap().push((path, req_body));
                    let ev = format!("${}", Uuid::new_v4());
                    let resp_body = format!(r#"{{"event_id":"{ev}"}}"#);
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        resp_body.len(),
                        resp_body
                    );
                    let _ = socket.write_all(resp.as_bytes()).await;
                } else if path.contains("/account_data/m.fully_read") {
                    let resp = "HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}";
                    let _ = socket.write_all(resp.as_bytes()).await;
                } else {
                    let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}";
                    let _ = socket.write_all(resp.as_bytes()).await;
                }
                let _ = socket.shutdown().await;
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let cfg = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        server_name.clone(),
        dir.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(cfg, Arc::new(InMemorySecureStore::default())).unwrap());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: server_name.clone(),
            actor_id,
            matrix_user_id: codec.format_user(actor_id),
            device_id: DeviceId("DEV-FWD".into()),
            access_token: "tok-fwd".into(),
            refresh_token: None,
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();

    let acct_dir = alkemio_core::account_storage_dir(
        dir.path(),
        &base,
        &base.join("/graphql").unwrap(),
        &server_name,
        actor_id,
    );
    let store = alkemio_store::LocalStore::open(&acct_dir, 4 * 1024 * 1024).unwrap();
    let make_room =
        |id: RoomId, title: &str, last_id: Option<MessageId>| alkemio_domain::RoomSummary {
            id,
            matrix_room_id: codec.format_room(id),
            kind: alkemio_domain::RoomKind::Group,
            title: title.into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "R".into(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: last_id,
            last_message_preview: None,
            last_message_ts_ms: Some(1_000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        };

    let text_msg_id = MessageId(Uuid::new_v4());
    let img_msg_id = MessageId(Uuid::new_v4());
    let redacted_msg_id = MessageId(Uuid::new_v4());
    let room_b_tail = MessageId(Uuid::new_v4());
    store
        .upsert_room(&make_room(room_a, "Source Room", Some(img_msg_id)))
        .unwrap();
    store
        .upsert_room(&make_room(room_b, "Target Room", Some(room_b_tail)))
        .unwrap();

    // Seed sent messages in room_a.
    let mk_item = |id: MessageId, ts: i64, content: alkemio_domain::MessageContent| {
        alkemio_domain::TimelineItem {
            id,
            matrix_event_id: codec.format_event(id),
            room_id: room_a,
            sender_id: peer_id,
            sender_name: Some("Alice".into()),
            sender_avatar_mxc: None,
            sender_avatar_monogram: "A".into(),
            sender_avatar_color_index: 1,
            sender_is_virtual_contributor: false,
            timestamp_ms: ts,
            content,
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![],
            send_state: alkemio_domain::SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        }
    };
    for msg in [
        mk_item(
            text_msg_id,
            1_000,
            alkemio_domain::MessageContent::Text(MessageBody {
                plain: "Hello @peer **bold**".into(),
                html: Some("Hello @peer <strong>bold</strong>".into()),
                mentions: Mentions {
                    user_ids: vec![peer_id],
                    room: true,
                },
            }),
        ),
        mk_item(
            img_msg_id,
            2_000,
            alkemio_domain::MessageContent::Image {
                caption: Some(MessageBody {
                    plain: "Look at this".into(),
                    html: None,
                    mentions: Mentions {
                        user_ids: vec![peer_id],
                        room: false,
                    },
                }),
                media: alkemio_domain::MediaAttachment {
                    mxc_uri: src_img_mxc.clone(),
                    filename: Some("photo.png".into()),
                    mime_type: Some("image/png".into()),
                    size_bytes: Some(img_bytes.len() as u64),
                    width: None,
                    height: None,
                    duration_ms: None,
                    thumbnail_mxc_uri: None,
                },
            },
        ),
        mk_item(
            redacted_msg_id,
            3_000,
            alkemio_domain::MessageContent::Redacted,
        ),
    ] {
        store.upsert_message(&msg).unwrap();
    }

    // Save main draft in room_b & thread draft in room_a.
    engine
        .save_draft(&alkemio_domain::Draft {
            room_id: room_b,
            text: "Keep my room B draft".into(),
            reply_to_message_id: None,
            thread_root_id: None,
            editing_message_id: None,
            updated_at_ms: 1_000,
        })
        .unwrap();
    engine
        .save_thread_draft(room_a, text_msg_id, "WIP thread reply")
        .unwrap();
    assert_eq!(
        engine
            .get_thread_draft(room_a, text_msg_id)
            .unwrap()
            .as_deref(),
        Some("WIP thread reply")
    );

    // 1. Forward text + image to room_b; reject redacted message.
    engine
        .forward_message(room_a, text_msg_id, room_b)
        .await
        .unwrap();
    engine
        .forward_message(room_a, img_msg_id, room_b)
        .await
        .unwrap();
    assert!(matches!(
        engine
            .forward_message(room_a, redacted_msg_id, room_b)
            .await,
        Err(alkemio_domain::DomainError::InvalidConfig(_))
    ));

    // Wait for both forwarded messages to dispatch via outbox.
    for _ in 0..60 {
        if sent_bodies.lock().unwrap().len() >= 2
            && store.list_outbox_for_room(room_b).unwrap().is_empty()
        {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    }
    let bodies = sent_bodies.lock().unwrap().clone();
    assert_eq!(bodies.len(), 2, "expected text + image forwarded to room_b");
    let fwd_text: serde_json::Value = serde_json::from_str(&bodies[0].1).unwrap();
    assert_eq!(fwd_text["msgtype"], "m.text");
    assert_eq!(fwd_text["body"], "Hello @peer **bold**");
    assert_eq!(
        fwd_text["formatted_body"],
        "Hello @peer <strong>bold</strong>"
    );
    assert!(
        fwd_text.get("m.mentions").is_none(),
        "forwarded message must strip mentions: {fwd_text}"
    );
    let fwd_img: serde_json::Value = serde_json::from_str(&bodies[1].1).unwrap();
    assert_eq!(fwd_img["msgtype"], "m.image");
    assert_eq!(fwd_img["url"], reupload_img_mxc);
    assert_eq!(fwd_img["body"], "Look at this");
    assert!(
        fwd_img.get("m.mentions").is_none(),
        "forwarded media caption must strip mentions: {fwd_img}"
    );

    // Target room's main draft MUST remain untouched after forwarding!
    assert_eq!(
        engine.get_draft(room_b).unwrap().map(|d| d.text).as_deref(),
        Some("Keep my room B draft")
    );

    // 2. Sending a thread reply clears ONLY that thread's draft.
    engine
        .enqueue_text_message(
            room_a,
            MessageBody {
                plain: "Actual thread reply".into(),
                html: None,
                mentions: Mentions::default(),
            },
            None,
            Some(text_msg_id),
        )
        .await
        .unwrap();
    assert_eq!(engine.get_thread_draft(room_a, text_msg_id).unwrap(), None);

    // 3. Mark chat as unread -> appears in ChatFilter::Unread -> auto-clears on mark_read.
    engine.set_room_marked_unread(room_b, true).await.unwrap();
    let unread = engine
        .cached_conversations(&alkemio_domain::ChatFilter::Unread, false)
        .unwrap();
    assert_eq!(unread.len(), 1);
    assert_eq!(unread[0].id, room_b);
    assert!(unread[0].is_marked_unread);

    engine
        .mark_read(room_b, room_b_tail, false, None)
        .await
        .unwrap();
    assert!(
        engine
            .cached_conversations(&alkemio_domain::ChatFilter::Unread, false)
            .unwrap()
            .is_empty()
    );

    engine.shutdown().await.unwrap();
    srv.abort();
}

#[tokio::test]
async fn wp_m3b_round1_forward_redacted_mid_download_fenced_mark_read_and_thread_attachment_draft()
{
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let server_name = "alkem.io".to_string();
    let actor_id = ActorId(Uuid::new_v4());
    let peer_id = ActorId(Uuid::new_v4());
    let room_a = RoomId(Uuid::new_v4());
    let room_b = RoomId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new(&server_name).unwrap();

    let src_img_id = Uuid::new_v4();
    let src_img_mxc = format!("mxc://alkem.io/{src_img_id}");
    let src_img_path = format!("/_matrix/client/v1/media/download/alkem.io/{src_img_id}");
    let img_bytes: Arc<Vec<u8>> = Arc::new(b"\x89PNG\r\n\x1a\nmid-download-redact".to_vec());

    let dl_entered = Arc::new(tokio::sync::Notify::new());
    let dl_release = Arc::new(tokio::sync::Notify::new());
    let mark_entered = Arc::new(tokio::sync::Notify::new());
    let mark_release = Arc::new(tokio::sync::Notify::new());

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}/")).unwrap();

    let src_img_path_s = src_img_path.clone();
    let img_bytes_s = img_bytes.clone();
    let dl_in = dl_entered.clone();
    let dl_rel = dl_release.clone();
    let mr_in = mark_entered.clone();
    let mr_rel = mark_release.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let src_img_path = src_img_path_s.clone();
            let img_bytes = img_bytes_s.clone();
            let dl_in = dl_in.clone();
            let dl_rel = dl_rel.clone();
            let mr_in = mr_in.clone();
            let mr_rel = mr_rel.clone();
            tokio::spawn(async move {
                let mut raw = Vec::new();
                let mut tmp = [0u8; 4096];
                let header_end = loop {
                    let n = socket.read(&mut tmp).await.unwrap_or(0);
                    if n == 0 {
                        return;
                    }
                    raw.extend_from_slice(&tmp[..n]);
                    if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                        break pos + 4;
                    }
                };
                let header_str = String::from_utf8_lossy(&raw[..header_end]).to_string();
                let first_line = header_str.lines().next().unwrap_or("");
                let path = first_line.split_whitespace().nth(1).unwrap_or("");
                if path == src_img_path
                    || path.starts_with("/_matrix/client/v1/media/download/alkem.io/")
                {
                    dl_in.notify_one();
                    dl_rel.notified().await;
                    let headers = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        img_bytes.len()
                    );
                    let _ = socket.write_all(headers.as_bytes()).await;
                    let _ = socket.write_all(&img_bytes).await;
                } else if path.contains("/read_markers") {
                    mr_in.notify_one();
                    mr_rel.notified().await;
                    let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}";
                    let _ = socket.write_all(resp.as_bytes()).await;
                } else if path.contains("/account_data/m.fully_read") {
                    let resp = "HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}";
                    let _ = socket.write_all(resp.as_bytes()).await;
                } else if path.starts_with("/_matrix/media/v3/upload") {
                    let resp_body =
                        format!(r#"{{"content_uri":"mxc://alkem.io/{}"}}"#, Uuid::new_v4());
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        resp_body.len(),
                        resp_body
                    );
                    let _ = socket.write_all(resp.as_bytes()).await;
                } else if path.contains("/send/m.room.message/") {
                    let resp_body = format!(r#"{{"event_id":"${}"}}"#, Uuid::new_v4());
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        resp_body.len(),
                        resp_body
                    );
                    let _ = socket.write_all(resp.as_bytes()).await;
                } else {
                    let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}";
                    let _ = socket.write_all(resp.as_bytes()).await;
                }
                let _ = socket.shutdown().await;
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let cfg = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        server_name.clone(),
        dir.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(cfg, Arc::new(InMemorySecureStore::default())).unwrap());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: server_name.clone(),
            actor_id,
            matrix_user_id: codec.format_user(actor_id),
            device_id: DeviceId("DEV-R1".into()),
            access_token: "tok-r1".into(),
            refresh_token: None,
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();

    let acct_dir = alkemio_core::account_storage_dir(
        dir.path(),
        &base,
        &base.join("/graphql").unwrap(),
        &server_name,
        actor_id,
    );
    let store = alkemio_store::LocalStore::open(&acct_dir, 4 * 1024 * 1024).unwrap();
    let img_msg_id = MessageId(Uuid::new_v4());
    let tail_b = MessageId(Uuid::new_v4());
    for (rid, last_id) in [(room_a, img_msg_id), (room_b, tail_b)] {
        store
            .upsert_room(&alkemio_domain::RoomSummary {
                id: rid,
                matrix_room_id: codec.format_room(rid),
                kind: alkemio_domain::RoomKind::Group,
                title: "Room".into(),
                topic: None,
                avatar_mxc: None,
                avatar_monogram: "R".into(),
                avatar_color_index: 0,
                unread_count: 0,
                highlight_count: 0,
                last_message_id: Some(last_id),
                last_message_preview: None,
                last_message_ts_ms: Some(1_000),
                typing_actors: vec![],
                typing_names: Vec::new(),
                is_pinned: false,
                is_muted: false,
                is_archived: false,
                is_marked_unread: false,
                draft_text: None,
                peer_presence: None,
                fully_read_event_id: None,
                fully_read_up_to_ts_ms: None,
                peer_read_event_id: None,
                peer_read_up_to_ts_ms: None,
                direct_peer_id: None,
                is_virtual_contributor: false,
                active_call_id: None,
                active_call_participants: vec![],
                active_call_memberships: vec![],
                folder_ids: Vec::new(),
                context: None,
                capabilities: alkemio_domain::RoomCapabilities::default(),
            })
            .unwrap();
    }
    store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: img_msg_id,
            matrix_event_id: codec.format_event(img_msg_id),
            room_id: room_a,
            sender_id: peer_id,
            sender_name: Some("Peer".into()),
            sender_avatar_mxc: None,
            sender_avatar_monogram: "P".into(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 1_000,
            content: alkemio_domain::MessageContent::Image {
                caption: Some(MessageBody {
                    plain: "Secret image".into(),
                    html: None,
                    mentions: Mentions::default(),
                }),
                media: alkemio_domain::MediaAttachment {
                    mxc_uri: src_img_mxc.clone(),
                    filename: Some("secret.png".into()),
                    mime_type: Some("image/png".into()),
                    size_bytes: Some(img_bytes.len() as u64),
                    width: None,
                    height: None,
                    duration_ms: None,
                    thumbnail_mxc_uri: None,
                },
            },
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![],
            send_state: alkemio_domain::SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();

    // Finding #3: Source message is redacted WHILE media forward download is in flight ->
    // outbox commit MUST reject with InvalidConfig, leave 0 outbox items, and clean up staged file.
    let eng_fwd = engine.clone();
    let fwd_task =
        tokio::spawn(async move { eng_fwd.forward_message(room_a, img_msg_id, room_b).await });
    dl_entered.notified().await;
    store.record_redactions(&[(room_a, img_msg_id)]).unwrap();
    dl_release.notify_one();
    let fwd_res = fwd_task.await.unwrap();
    assert!(
        matches!(fwd_res, Err(alkemio_domain::DomainError::InvalidConfig(_))),
        "redacted-mid-download forward must fail cleanly, got {fwd_res:?}"
    );
    assert!(store.list_outbox_for_room(room_b).unwrap().is_empty());
    assert!(engine.cached_timeline(room_b, None, 20).unwrap().is_empty());

    // Finding #7: Delayed `mark_read` ack must NOT erase a newer manual `set_room_marked_unread(true)`.
    let eng_mr = engine.clone();
    let mr_task = tokio::spawn(async move { eng_mr.mark_read(room_b, tail_b, false, None).await });
    mark_entered.notified().await;
    engine.set_room_marked_unread(room_b, true).await.unwrap();
    mark_release.notify_one();
    mr_task.await.unwrap().unwrap();
    assert!(
        store.get_room(room_b).unwrap().unwrap().is_marked_unread,
        "delayed mark_read ack must preserve newer manual unread mark"
    );

    // Finding #6 & Round 3 #1: Thread attachment enqueue with `clear_draft_rev` atomically
    // clears ONLY that exact persisted `draft_rev` while preserving any newer edit (even with
    // identical text!).
    let root_id = MessageId(Uuid::new_v4());
    let local_bin = dir.path().join("att.png");
    std::fs::write(&local_bin, &*img_bytes).unwrap();
    let th_rev1 = engine
        .save_thread_draft(room_a, root_id, "submitted thread caption")
        .unwrap();
    assert!(th_rev1 >= 1);
    engine
        .enqueue_media_message(EnqueueMediaRequest {
            room_id: room_a,
            local_path: local_bin.to_string_lossy().into_owned(),
            filename: "att.png".into(),
            mime_type: "image/png".into(),
            caption: Some(MessageBody {
                plain: "submitted thread caption".into(),
                html: None,
                mentions: Mentions::default(),
            }),
            is_voice_note: false,
            reply_to: None,
            thread_root: Some(root_id),
            clear_draft_rev: Some(th_rev1),
            expected_membership_gen: None,
        })
        .await
        .unwrap();
    assert_eq!(engine.get_thread_draft(room_a, root_id).unwrap(), None);

    let th_rev2 = engine
        .save_thread_draft(room_a, root_id, "submitted thread caption")
        .unwrap();
    assert!(th_rev2 > th_rev1);
    engine
        .enqueue_media_message(EnqueueMediaRequest {
            room_id: room_a,
            local_path: local_bin.to_string_lossy().into_owned(),
            filename: "att.png".into(),
            mime_type: "image/png".into(),
            caption: Some(MessageBody {
                plain: "retried old caption".into(),
                html: None,
                mentions: Mentions::default(),
            }),
            is_voice_note: false,
            reply_to: None,
            thread_root: Some(root_id),
            clear_draft_rev: Some(th_rev1),
            expected_membership_gen: None,
        })
        .await
        .unwrap();
    assert_eq!(
        engine.get_thread_draft(room_a, root_id).unwrap().as_deref(),
        Some("submitted thread caption")
    );

    // Round 2 #1 & Round 3 #1: Main-composer attachment with caption + `clear_draft_rev`
    // atomically consumes ONLY the exact `draft_rev`, preserving newer edits even with identical text.
    let main_rev1 = engine
        .save_draft(&alkemio_domain::Draft {
            room_id: room_a,
            text: "main attachment caption".into(),
            reply_to_message_id: None,
            thread_root_id: None,
            editing_message_id: None,
            updated_at_ms: 2_000,
        })
        .unwrap();
    assert!(main_rev1 > th_rev2);
    engine
        .enqueue_media_message(EnqueueMediaRequest {
            room_id: room_a,
            local_path: local_bin.to_string_lossy().into_owned(),
            filename: "main-att.png".into(),
            mime_type: "image/png".into(),
            caption: Some(MessageBody {
                plain: "main attachment caption".into(),
                html: None,
                mentions: Mentions::default(),
            }),
            is_voice_note: false,
            reply_to: None,
            thread_root: None,
            clear_draft_rev: Some(main_rev1),
            expected_membership_gen: None,
        })
        .await
        .unwrap();
    assert_eq!(engine.get_draft(room_a).unwrap(), None);

    let main_rev2 = engine
        .save_draft(&alkemio_domain::Draft {
            room_id: room_a,
            text: "main attachment caption".into(),
            reply_to_message_id: None,
            thread_root_id: None,
            editing_message_id: None,
            updated_at_ms: 2_100,
        })
        .unwrap();
    assert!(main_rev2 > main_rev1);
    engine
        .enqueue_media_message(EnqueueMediaRequest {
            room_id: room_a,
            local_path: local_bin.to_string_lossy().into_owned(),
            filename: "main-att2.png".into(),
            mime_type: "image/png".into(),
            caption: Some(MessageBody {
                plain: "older main caption".into(),
                html: None,
                mentions: Mentions::default(),
            }),
            is_voice_note: false,
            reply_to: None,
            thread_root: None,
            clear_draft_rev: Some(main_rev1),
            expected_membership_gen: None,
        })
        .await
        .unwrap();
    assert_eq!(
        engine.get_draft(room_a).unwrap().map(|d| d.text).as_deref(),
        Some("main attachment caption")
    );

    // Round 2 #6 & Round 3 #6: Media forward paused mid-download when EITHER the source room OR
    // the destination room is reset (bumping `membership_gen`) MUST fail at outbox commit with
    // InvalidConfig and enqueue 0 rows in `room_b`.
    let reset_img_msg = MessageId(Uuid::new_v4());
    let reset_img_mxc = format!("mxc://alkem.io/{}", Uuid::new_v4());
    store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: reset_img_msg,
            matrix_event_id: codec.format_event(reset_img_msg),
            room_id: room_a,
            sender_id: peer_id,
            sender_name: Some("Peer".into()),
            sender_avatar_mxc: None,
            sender_avatar_monogram: "P".into(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 2_500,
            content: alkemio_domain::MessageContent::Image {
                caption: Some(MessageBody {
                    plain: "Pre-reset image".into(),
                    html: None,
                    mentions: Mentions::default(),
                }),
                media: alkemio_domain::MediaAttachment {
                    mxc_uri: reset_img_mxc,
                    filename: Some("pre-reset.png".into()),
                    mime_type: Some("image/png".into()),
                    size_bytes: Some(img_bytes.len() as u64),
                    width: None,
                    height: None,
                    duration_ms: None,
                    thumbnail_mxc_uri: None,
                },
            },
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![],
            send_state: alkemio_domain::SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();
    // 6a. Destination room (`room_b`) reset mid-download:
    let eng_fwd_dest = engine.clone();
    let fwd_dest_task = tokio::spawn(async move {
        eng_fwd_dest
            .forward_message(room_a, reset_img_msg, room_b)
            .await
    });
    dl_entered.notified().await;
    store.reset_room_conversation_cache(room_b, None).unwrap();
    dl_release.notify_one();
    let fwd_dest_res = fwd_dest_task.await.unwrap();
    assert!(
        matches!(
            fwd_dest_res,
            Err(alkemio_domain::DomainError::InvalidConfig(_))
        ),
        "forward whose destination room was reset mid-download must fail with InvalidConfig, got {fwd_dest_res:?}"
    );
    assert!(store.list_outbox_for_room(room_b).unwrap().is_empty());
    assert!(engine.cached_timeline(room_b, None, 20).unwrap().is_empty());

    // 6b. Source room (`room_a`) reset mid-download (fresh uncached mxc):
    let src_reset_msg = MessageId(Uuid::new_v4());
    let src_reset_mxc = format!("mxc://alkem.io/{}", Uuid::new_v4());
    store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: src_reset_msg,
            matrix_event_id: codec.format_event(src_reset_msg),
            room_id: room_a,
            sender_id: peer_id,
            sender_name: Some("Peer".into()),
            sender_avatar_mxc: None,
            sender_avatar_monogram: "P".into(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 2_600,
            content: alkemio_domain::MessageContent::Image {
                caption: None,
                media: alkemio_domain::MediaAttachment {
                    mxc_uri: src_reset_mxc,
                    filename: Some("src-reset.png".into()),
                    mime_type: Some("image/png".into()),
                    size_bytes: Some(img_bytes.len() as u64),
                    width: None,
                    height: None,
                    duration_ms: None,
                    thumbnail_mxc_uri: None,
                },
            },
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![],
            send_state: alkemio_domain::SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();
    let eng_fwd_reset = engine.clone();
    let fwd_reset_task = tokio::spawn(async move {
        eng_fwd_reset
            .forward_message(room_a, src_reset_msg, room_b)
            .await
    });
    dl_entered.notified().await;
    store.reset_room_conversation_cache(room_a, None).unwrap();
    dl_release.notify_one();
    let fwd_reset_res = fwd_reset_task.await.unwrap();
    assert!(
        matches!(
            fwd_reset_res,
            Err(alkemio_domain::DomainError::InvalidConfig(_))
        ),
        "forward whose source room was reset mid-download must fail with InvalidConfig, got {fwd_reset_res:?}"
    );
    assert!(store.list_outbox_for_room(room_b).unwrap().is_empty());
    assert!(engine.cached_timeline(room_b, None, 20).unwrap().is_empty());

    // Round 4 #5 + Round 5 #3:
    // (a) Absent/departed room is rejected immediately at admission with `NotFound` (never skips
    //     membership fencing or inserts an echo/outbox row).
    let departed_room = RoomId(Uuid::new_v4());
    let absent_res = engine
        .enqueue_media_message(EnqueueMediaRequest {
            room_id: departed_room,
            local_path: local_bin.to_string_lossy().into_owned(),
            filename: "departed.png".into(),
            mime_type: "image/png".into(),
            caption: None,
            is_voice_note: false,
            reply_to: None,
            thread_root: None,
            clear_draft_rev: None,
            expected_membership_gen: None,
        })
        .await;
    assert!(
        matches!(absent_res, Err(alkemio_domain::DomainError::NotFound(_))),
        "media enqueue to an absent/departed room must fail with NotFound, got {absent_res:?}"
    );
    assert!(
        store
            .list_outbox_for_room(departed_room)
            .unwrap()
            .is_empty()
    );

    engine.shutdown().await.unwrap();
    srv.abort();
}

#[tokio::test]
async fn wp_m3b_round6_batch_gen_fence_and_authoritative_mark_room_as_read() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let server_name = "alkem.io".to_string();
    let actor_id = ActorId(Uuid::new_v4());
    let peer_id = ActorId(Uuid::new_v4());
    let room_a = RoomId(Uuid::new_v4());
    let room_empty = RoomId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new(&server_name).unwrap();

    let ev_b = MessageId(Uuid::new_v4());
    let ev_c = MessageId(Uuid::new_v4());
    let read_marker_bodies: Arc<std::sync::Mutex<Vec<String>>> =
        Arc::new(std::sync::Mutex::new(Vec::new()));
    let empty_hist_entered = Arc::new(tokio::sync::Notify::new());
    let empty_hist_release = Arc::new(tokio::sync::Notify::new());

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}/")).unwrap();

    let rm_bodies_s = read_marker_bodies.clone();
    let eh_in = empty_hist_entered.clone();
    let eh_rel = empty_hist_release.clone();
    let empty_room_uuid = room_empty.0.to_string();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let rm_bodies = rm_bodies_s.clone();
            let eh_in = eh_in.clone();
            let eh_rel = eh_rel.clone();
            let empty_room_uuid = empty_room_uuid.clone();
            tokio::spawn(async move {
                let mut raw = Vec::new();
                let mut tmp = [0u8; 4096];
                let header_end = loop {
                    let n = socket.read(&mut tmp).await.unwrap_or(0);
                    if n == 0 {
                        return;
                    }
                    raw.extend_from_slice(&tmp[..n]);
                    if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                        break pos + 4;
                    }
                };
                let header_str = String::from_utf8_lossy(&raw[..header_end]).to_string();
                let first_line = header_str.lines().next().unwrap_or("");
                let path = first_line.split_whitespace().nth(1).unwrap_or("");
                let content_len: usize = header_str
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("content-length")
                            .then(|| v.trim().parse().ok())
                            .flatten()
                    })
                    .unwrap_or(0);
                while raw.len().saturating_sub(header_end) < content_len {
                    let n = socket.read(&mut tmp).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw.extend_from_slice(&tmp[..n]);
                }
                let req_body = String::from_utf8_lossy(&raw[header_end..]).to_string();

                let (status, resp_body) = if path.contains("/read_markers") {
                    rm_bodies.lock().unwrap().push(req_body);
                    ("200 OK", "{}".to_string())
                } else if path.contains("/account_data/m.fully_read") {
                    ("404 Not Found", "{}".to_string())
                } else if path.contains("/messages") && path.contains(&empty_room_uuid) {
                    eh_in.notify_one();
                    eh_rel.notified().await;
                    ("200 OK", r#"{"chunk":[]}"#.to_string())
                } else if path.contains("/messages") {
                    ("200 OK", r#"{"chunk":[]}"#.to_string())
                } else if path.starts_with("/_matrix/media/v3/upload") {
                    (
                        "200 OK",
                        format!(r#"{{"content_uri":"mxc://alkem.io/{}"}}"#, Uuid::new_v4()),
                    )
                } else if path.contains("/send/m.room.message/") {
                    ("200 OK", format!(r#"{{"event_id":"${}"}}"#, Uuid::new_v4()))
                } else {
                    ("200 OK", "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    resp_body.len(),
                    resp_body
                );
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.shutdown().await;
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let cfg = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        server_name.clone(),
        dir.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(cfg, Arc::new(InMemorySecureStore::default())).unwrap());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: server_name.clone(),
            actor_id,
            matrix_user_id: codec.format_user(actor_id),
            device_id: DeviceId("DEV-R6".into()),
            access_token: "tok-r6".into(),
            refresh_token: None,
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();

    let acct_dir = alkemio_core::account_storage_dir(
        dir.path(),
        &base,
        &base.join("/graphql").unwrap(),
        &server_name,
        actor_id,
    );
    let store = alkemio_store::LocalStore::open(&acct_dir, 4 * 1024 * 1024).unwrap();

    // Finding #4: Room A has stale preview `ev_b` (own ts = 5000) paired with newer SDK room
    // activity `last_message_ts_ms = 5500`, while `messages` already holds `ev_c` (own ts = 5400).
    // `mark_room_as_read` MUST target `ev_c` (NEVER `ev_b`)!
    store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_a,
            matrix_room_id: codec.format_room(room_a),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Divergent Preview".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "DP".into(),
            avatar_color_index: 0,
            unread_count: 1,
            highlight_count: 0,
            last_message_id: Some(ev_b),
            last_message_preview: Some("old preview".into()),
            last_message_ts_ms: Some(5_500),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: true,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();
    for (id, ts, text) in [(ev_b, 5_000, "old preview"), (ev_c, 5_400, "newer cached")] {
        store
            .upsert_message(&alkemio_domain::TimelineItem {
                id,
                matrix_event_id: codec.format_event(id),
                room_id: room_a,
                sender_id: peer_id,
                sender_name: Some("Peer".into()),
                sender_avatar_mxc: None,
                sender_avatar_monogram: "P".into(),
                sender_avatar_color_index: 0,
                sender_is_virtual_contributor: false,
                timestamp_ms: ts,
                content: alkemio_domain::MessageContent::Text(MessageBody {
                    plain: text.into(),
                    html: None,
                    mentions: Mentions::default(),
                }),
                is_edited: false,
                reply_to: None,
                thread_root_id: None,
                thread_summary: None,
                reactions: vec![],
                send_state: alkemio_domain::SendState::Sent,
                local_echo_id: None,
                server_ts_observed: true,
            })
            .unwrap();
    }

    let _ = engine.mark_room_as_read(room_a).await.unwrap();
    let rm_sent = read_marker_bodies.lock().unwrap().clone();
    assert_eq!(rm_sent.len(), 1);
    let rm_json: serde_json::Value = serde_json::from_str(&rm_sent[0]).unwrap();
    assert_eq!(
        rm_json["m.read"],
        codec.format_event(ev_c),
        "mark_room_as_read must compare own timestamps and target ev_c (5400), never stale preview ev_b (5000)"
    );

    // Finding #5: Empty room marked unread -> `mark_room_as_read` pauses on `/messages` -> room
    // resets and user marks it unread again -> SQLite-fenced fallback MUST be a no-op (`Ok(false)`)
    // and preserve `is_marked_unread == true`!
    store
        .upsert_room(&alkemio_domain::RoomSummary {
            id: room_empty,
            matrix_room_id: codec.format_room(room_empty),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Empty Room".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "ER".into(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: None,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: true,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        })
        .unwrap();

    let eng_empty = engine.clone();
    let empty_task = tokio::spawn(async move { eng_empty.mark_room_as_read(room_empty).await });
    empty_hist_entered.notified().await;
    store
        .reset_room_conversation_cache(room_empty, None)
        .unwrap();
    engine
        .set_room_marked_unread(room_empty, true)
        .await
        .unwrap();
    empty_hist_release.notify_one();
    let cleared = empty_task.await.unwrap().unwrap();
    assert!(
        !cleared,
        "stale empty-room mark_room_as_read must return false after reset + re-mark"
    );
    assert!(
        store
            .get_room(room_empty)
            .unwrap()
            .unwrap()
            .is_marked_unread,
        "fenced SQLite fallback must preserve newer manual unread mark"
    );

    // Finding #1: Multi-file batch captures `batch_gen` once; file 1 succeeds, room resets,
    // file 2 passes `expected_membership_gen: Some(batch_gen)` -> rejected with `InvalidConfig`
    // and leaves 0 rows in the reset room!
    let batch_gen = engine.room_membership_gen(room_a).unwrap().unwrap();
    let file_path = dir.path().join("batch.png");
    std::fs::write(&file_path, b"\x89PNG\r\n\x1a\nbatch").unwrap();
    engine
        .enqueue_media_message(EnqueueMediaRequest {
            room_id: room_a,
            local_path: file_path.to_string_lossy().into_owned(),
            filename: "file1.png".into(),
            mime_type: "image/png".into(),
            caption: None,
            is_voice_note: false,
            reply_to: None,
            thread_root: None,
            clear_draft_rev: None,
            expected_membership_gen: Some(batch_gen),
        })
        .await
        .unwrap();
    store.reset_room_conversation_cache(room_a, None).unwrap();
    let file2_res = engine
        .enqueue_media_message(EnqueueMediaRequest {
            room_id: room_a,
            local_path: file_path.to_string_lossy().into_owned(),
            filename: "file2.png".into(),
            mime_type: "image/png".into(),
            caption: None,
            is_voice_note: false,
            reply_to: None,
            thread_root: None,
            clear_draft_rev: None,
            expected_membership_gen: Some(batch_gen),
        })
        .await;
    assert!(
        matches!(
            file2_res,
            Err(alkemio_domain::DomainError::InvalidConfig(_))
        ),
        "second file in batch must fail when room reset occurred after file 1, got {file2_res:?}"
    );
    assert!(store.list_outbox_for_room(room_a).unwrap().is_empty());
    assert!(engine.cached_timeline(room_a, None, 20).unwrap().is_empty());

    engine.shutdown().await.unwrap();
    srv.abort();
}

#[tokio::test]
async fn wp_m3b_round7_mark_room_as_read_clock_skew_pagination_cold_cache_and_repeat_unread() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let server_name = "alkem.io".to_string();
    let codec = alkemio_domain::MatrixIdCodec::new(&server_name).unwrap();
    let actor_id = ActorId(Uuid::new_v4());
    let peer_id = ActorId(Uuid::new_v4());

    let room_clock = RoomId(Uuid::new_v4());
    let ev_clock_old = MessageId(Uuid::new_v4());
    let ev_clock_outbox = MessageId(Uuid::new_v4());
    let ev_clock_newer = MessageId(Uuid::new_v4());

    let room_paged = RoomId(Uuid::new_v4());
    let ev_paged_msg = MessageId(Uuid::new_v4());

    let room_cold = RoomId(Uuid::new_v4());
    let ev_cold_msg = MessageId(Uuid::new_v4());

    let room_repeat_empty = RoomId(Uuid::new_v4());

    let read_markers_sent: Arc<std::sync::Mutex<Vec<(String, String)>>> =
        Arc::new(std::sync::Mutex::new(Vec::new()));
    let repeat_hist_entered = Arc::new(tokio::sync::Notify::new());
    let repeat_hist_release = Arc::new(tokio::sync::Notify::new());

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}/")).unwrap();

    let peer_mxid = codec.format_user(peer_id);
    let actor_mxid = codec.format_user(actor_id);
    let clock_room_key = room_clock.0.to_string();
    let paged_room_key = room_paged.0.to_string();
    let cold_room_key = room_cold.0.to_string();
    let repeat_room_key = room_repeat_empty.0.to_string();

    let clock_chunk_json = serde_json::json!({
        "chunk": [
            {
                "type": "m.room.message",
                "event_id": codec.format_event(ev_clock_newer),
                "sender": peer_mxid,
                "origin_server_ts": 2_500,
                "content": { "msgtype": "m.text", "body": "newer server msg" }
            },
            {
                "type": "m.room.message",
                "event_id": codec.format_event(ev_clock_outbox),
                "sender": actor_mxid,
                "origin_server_ts": 1_500,
                "content": { "msgtype": "m.text", "body": "my outbox msg" }
            }
        ]
    })
    .to_string();

    // 20 reaction events (decoded into 0 TimelineItems) followed by `end: "page2"`.
    let reactions_page1: Vec<serde_json::Value> = (0..20)
        .map(|i| {
            serde_json::json!({
                "type": "m.reaction",
                "event_id": codec.format_event(MessageId(Uuid::new_v4())),
                "sender": peer_mxid,
                "origin_server_ts": 4_100 + i,
                "content": {
                    "m.relates_to": {
                        "rel_type": "m.annotation",
                        "event_id": codec.format_event(ev_paged_msg),
                        "key": "👍"
                    }
                }
            })
        })
        .collect();
    let paged_page1_json = serde_json::json!({
        "chunk": reactions_page1,
        "end": "page2"
    })
    .to_string();
    let paged_page2_json = serde_json::json!({
        "chunk": [
            {
                "type": "m.room.message",
                "event_id": codec.format_event(ev_paged_msg),
                "sender": peer_mxid,
                "origin_server_ts": 4_000,
                "content": { "msgtype": "m.text", "body": "message on page 2" }
            }
        ]
    })
    .to_string();
    let cold_chunk_json = serde_json::json!({
        "chunk": [
            {
                "type": "m.room.message",
                "event_id": codec.format_event(ev_cold_msg),
                "sender": peer_mxid,
                "origin_server_ts": 5_000,
                "content": { "msgtype": "m.text", "body": "cold tail msg" }
            }
        ]
    })
    .to_string();

    let rm_sent_s = read_markers_sent.clone();
    let rh_in = repeat_hist_entered.clone();
    let rh_rel = repeat_hist_release.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let rm_sent = rm_sent_s.clone();
            let rh_in = rh_in.clone();
            let rh_rel = rh_rel.clone();
            let clock_room_key = clock_room_key.clone();
            let paged_room_key = paged_room_key.clone();
            let cold_room_key = cold_room_key.clone();
            let repeat_room_key = repeat_room_key.clone();
            let clock_chunk_json = clock_chunk_json.clone();
            let paged_page1_json = paged_page1_json.clone();
            let paged_page2_json = paged_page2_json.clone();
            let cold_chunk_json = cold_chunk_json.clone();
            tokio::spawn(async move {
                let mut raw = Vec::new();
                let mut tmp = [0u8; 4096];
                let header_end = loop {
                    let n = socket.read(&mut tmp).await.unwrap_or(0);
                    if n == 0 {
                        return;
                    }
                    raw.extend_from_slice(&tmp[..n]);
                    if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                        break pos + 4;
                    }
                };
                let header_str = String::from_utf8_lossy(&raw[..header_end]).to_string();
                let first_line = header_str.lines().next().unwrap_or("");
                let path = first_line.split_whitespace().nth(1).unwrap_or("");
                let content_len: usize = header_str
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("content-length")
                            .then(|| v.trim().parse().ok())
                            .flatten()
                    })
                    .unwrap_or(0);
                while raw.len().saturating_sub(header_end) < content_len {
                    let n = socket.read(&mut tmp).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw.extend_from_slice(&tmp[..n]);
                }
                let req_body = String::from_utf8_lossy(&raw[header_end..]).to_string();

                let (status, resp_body) = if path.contains("/read_markers") {
                    rm_sent.lock().unwrap().push((path.to_string(), req_body));
                    ("200 OK", "{}".to_string())
                } else if path.contains("/account_data/m.fully_read") {
                    ("404 Not Found", "{}".to_string())
                } else if path.contains("/messages") && path.contains(&clock_room_key) {
                    ("200 OK", clock_chunk_json)
                } else if path.contains("/messages") && path.contains(&paged_room_key) {
                    if path.contains("from=page2") {
                        ("200 OK", paged_page2_json)
                    } else {
                        ("200 OK", paged_page1_json)
                    }
                } else if path.contains("/messages") && path.contains(&cold_room_key) {
                    ("200 OK", cold_chunk_json)
                } else if path.contains("/messages") && path.contains(&repeat_room_key) {
                    rh_in.notify_one();
                    rh_rel.notified().await;
                    ("200 OK", r#"{"chunk":[]}"#.to_string())
                } else {
                    ("200 OK", "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    resp_body.len(),
                    resp_body
                );
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.shutdown().await;
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let cfg = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        server_name.clone(),
        dir.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(cfg, Arc::new(InMemorySecureStore::default())).unwrap());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: server_name.clone(),
            actor_id,
            matrix_user_id: codec.format_user(actor_id),
            device_id: DeviceId("DEV-R7".into()),
            access_token: "tok-r7".into(),
            refresh_token: None,
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();

    let acct_dir = alkemio_core::account_storage_dir(
        dir.path(),
        &base,
        &base.join("/graphql").unwrap(),
        &server_name,
        actor_id,
    );
    let store = alkemio_store::LocalStore::open(&acct_dir, 4 * 1024 * 1024).unwrap();

    let make_summary = |id: RoomId,
                        title: &str,
                        unread_count: u32,
                        highlight_count: u32,
                        last_message_ts_ms: Option<i64>,
                        is_marked_unread: bool| {
        alkemio_domain::RoomSummary {
            id,
            matrix_room_id: codec.format_room(id),
            kind: alkemio_domain::RoomKind::Direct,
            title: title.into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "R7".into(),
            avatar_color_index: 0,
            unread_count,
            highlight_count,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        }
    };

    // Finding #1: Outbox-confirmed message with fast client clock (`99_999`, `server_ts_observed=0`)
    // MUST NOT outrank genuinely newer server event (`ev_clock_newer`, `2_500`) or inflate
    // `local_read_receipt_ts_ms`!
    store
        .upsert_room(&make_summary(
            room_clock,
            "Clock Skew",
            1,
            0,
            Some(2_500),
            true,
        ))
        .unwrap();
    store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: ev_clock_old,
            matrix_event_id: codec.format_event(ev_clock_old),
            room_id: room_clock,
            sender_id: peer_id,
            sender_name: Some("Peer".into()),
            sender_avatar_mxc: None,
            sender_avatar_monogram: "P".into(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 1_000,
            content: alkemio_domain::MessageContent::Text(MessageBody {
                plain: "old server msg".into(),
                html: None,
                mentions: Mentions::default(),
            }),
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![],
            send_state: alkemio_domain::SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();
    let txn_clock = Uuid::new_v4();
    let echo_clock = MessageId(txn_clock);
    let outbox_clock = alkemio_domain::OutboxItem {
        txn_id: txn_clock,
        room_id: room_clock,
        local_echo_id: echo_clock,
        state: alkemio_domain::OutboxState::Pending,
        attempts: 0,
        last_error: None,
        payload: alkemio_domain::OutboxPayload::Text {
            body: MessageBody {
                plain: "my outbox msg".into(),
                html: None,
                mentions: Mentions::default(),
            },
            reply_to: None,
            thread_root: None,
        },
        created_at_ms: 99_999,
    };
    let echo_item = alkemio_domain::TimelineItem {
        id: echo_clock,
        matrix_event_id: codec.format_event(echo_clock),
        room_id: room_clock,
        sender_id: actor_id,
        sender_name: None,
        sender_avatar_mxc: None,
        sender_avatar_monogram: "M".into(),
        sender_avatar_color_index: 0,
        sender_is_virtual_contributor: false,
        timestamp_ms: 99_999,
        content: alkemio_domain::MessageContent::Text(MessageBody {
            plain: "my outbox msg".into(),
            html: None,
            mentions: Mentions::default(),
        }),
        is_edited: false,
        reply_to: None,
        thread_root_id: None,
        thread_summary: None,
        reactions: vec![],
        send_state: alkemio_domain::SendState::LocalEcho,
        local_echo_id: None,
        server_ts_observed: false,
    };
    store
        .enqueue_outbox_with_echo(&outbox_clock, &echo_item, false)
        .unwrap();
    let claimed_attempt = store.claim_outbox_item(txn_clock).unwrap().unwrap();
    let confirmed_clock = alkemio_domain::TimelineItem {
        id: ev_clock_outbox,
        matrix_event_id: codec.format_event(ev_clock_outbox),
        send_state: alkemio_domain::SendState::Sent,
        ..echo_item
    };
    assert!(
        store
            .complete_outbox_with_confirmed(
                txn_clock,
                claimed_attempt,
                echo_clock,
                &confirmed_clock,
            )
            .unwrap()
    );

    assert!(engine.mark_room_as_read(room_clock).await.unwrap());
    let rm_clock_body = read_markers_sent
        .lock()
        .unwrap()
        .iter()
        .find(|(p, _)| p.contains(&room_clock.0.to_string()))
        .map(|(_, b)| b.clone())
        .expect("read marker posted for clock room");
    let rm_clock_json: serde_json::Value = serde_json::from_str(&rm_clock_body).unwrap();
    assert_eq!(
        rm_clock_json["m.read"],
        codec.format_event(ev_clock_newer),
        "mark_room_as_read must ignore client-clock outbox row and target ev_clock_newer (2500)"
    );
    // Future sync at ts=3000 MUST surface unread_count = 1 (receipt watermark is 2500, NOT 99_999).
    store
        .sync_rooms(&[make_summary(
            room_clock,
            "Clock Skew",
            1,
            0,
            Some(3_000),
            false,
        )])
        .unwrap();
    assert_eq!(store.get_room(room_clock).unwrap().unwrap().unread_count, 1);

    // Finding #2: Page 1 of `/messages` contains 20 reactions (`page.items` empty) + `end = page2`,
    // page 2 contains `ev_paged_msg`. `mark_room_as_read` MUST paginate and post receipt for
    // `ev_paged_msg` instead of mistaking the room for empty!
    store
        .upsert_room(&make_summary(
            room_paged,
            "Paged Reactions",
            1,
            0,
            Some(4_000),
            true,
        ))
        .unwrap();
    assert!(engine.mark_room_as_read(room_paged).await.unwrap());
    let rm_paged_body = read_markers_sent
        .lock()
        .unwrap()
        .iter()
        .find(|(p, _)| p.contains(&room_paged.0.to_string()))
        .map(|(_, b)| b.clone())
        .expect("mark_room_as_read must paginate past reactions and send receipt for page 2 msg");
    let rm_paged_json: serde_json::Value = serde_json::from_str(&rm_paged_body).unwrap();
    assert_eq!(rm_paged_json["m.read"], codec.format_event(ev_paged_msg));
    let paged_after = store.get_room(room_paged).unwrap().unwrap();
    assert_eq!(paged_after.unread_count, 0);
    assert!(!paged_after.is_marked_unread);

    // Finding #3: Cold-cache room (`messages` empty, `unread_count = 2`, `highlight_count = 1`,
    // `last_message_ts_ms = Some(5_000)`) MUST use the fetched server timestamp (`5_000`) to clear
    // unread immediately and return `Ok(true)`.
    store
        .upsert_room(&make_summary(
            room_cold,
            "Cold Cache",
            2,
            1,
            Some(5_000),
            true,
        ))
        .unwrap();
    assert!(
        engine.mark_room_as_read(room_cold).await.unwrap(),
        "cold-cache mark_room_as_read must retain fetched origin_server_ts and return true"
    );
    let cold_after = store.get_room(room_cold).unwrap().unwrap();
    assert_eq!(cold_after.unread_count, 0);
    assert_eq!(cold_after.highlight_count, 0);
    assert!(!cold_after.is_marked_unread);
    assert_eq!(cold_after.fully_read_up_to_ts_ms, Some(5_000));

    // Finding #4: Empty room ALREADY `is_marked_unread = true` (NO room reset, SAME `membership_gen`):
    // `mark_room_as_read` pauses on `/messages`, user explicitly calls `set_room_marked_unread(true)`
    // again -> revision bumps -> older `mark_room_as_read` returns `Ok(false)` and preserves unread!
    store
        .upsert_room(&make_summary(
            room_repeat_empty,
            "Repeat Unread",
            0,
            0,
            None,
            true,
        ))
        .unwrap();
    let gen_before = engine.room_membership_gen(room_repeat_empty).unwrap();
    let eng_repeat = engine.clone();
    let repeat_task =
        tokio::spawn(async move { eng_repeat.mark_room_as_read(room_repeat_empty).await });
    repeat_hist_entered.notified().await;
    engine
        .set_room_marked_unread(room_repeat_empty, true)
        .await
        .unwrap();
    assert_eq!(
        engine.room_membership_gen(room_repeat_empty).unwrap(),
        gen_before,
        "test must exercise same membership_gen without resetting the room"
    );
    repeat_hist_release.notify_one();
    let repeat_cleared = repeat_task.await.unwrap().unwrap();
    assert!(
        !repeat_cleared,
        "explicit repeat set_room_marked_unread(true) must invalidate older in-flight mark_room_as_read"
    );
    assert!(
        store
            .get_room(room_repeat_empty)
            .unwrap()
            .unwrap()
            .is_marked_unread
    );

    engine.shutdown().await.unwrap();
    srv.abort();
}

#[tokio::test]
async fn wp_m3b_round8_thread_reply_unthreaded_receipt_cancelled_history_and_stalled_cursor() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let server_name = "alkem.io".to_string();
    let codec = alkemio_domain::MatrixIdCodec::new(&server_name).unwrap();
    let actor_id = ActorId(Uuid::new_v4());
    let peer_id = ActorId(Uuid::new_v4());

    let room_thread = RoomId(Uuid::new_v4());
    let ev_thread_root = MessageId(Uuid::new_v4());
    let ev_thread_reply = MessageId(Uuid::new_v4());

    let room_stalled = RoomId(Uuid::new_v4());
    let room_cancel = RoomId(Uuid::new_v4());
    let ev_cancel_msg = MessageId(Uuid::new_v4());

    let receipt_paths: Arc<std::sync::Mutex<Vec<String>>> =
        Arc::new(std::sync::Mutex::new(Vec::new()));
    let read_markers_sent: Arc<std::sync::Mutex<Vec<(String, String)>>> =
        Arc::new(std::sync::Mutex::new(Vec::new()));
    let cancel_hist_entered = Arc::new(tokio::sync::Notify::new());
    let cancel_hist_release = Arc::new(tokio::sync::Notify::new());

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}/")).unwrap();

    let peer_mxid = codec.format_user(peer_id);
    let thread_room_key = room_thread.0.to_string();
    let stalled_room_key = room_stalled.0.to_string();
    let cancel_room_key = room_cancel.0.to_string();

    let thread_chunk_json = serde_json::json!({
        "chunk": [
            {
                "type": "m.room.message",
                "event_id": codec.format_event(ev_thread_reply),
                "sender": peer_mxid,
                "origin_server_ts": 4_500,
                "content": {
                    "msgtype": "m.text",
                    "body": "latest thread reply",
                    "m.relates_to": {
                        "rel_type": "m.thread",
                        "event_id": codec.format_event(ev_thread_root)
                    }
                }
            }
        ]
    })
    .to_string();

    let stalled_chunk_json = serde_json::json!({
        "chunk": [
            {
                "type": "m.reaction",
                "event_id": codec.format_event(MessageId(Uuid::new_v4())),
                "sender": peer_mxid,
                "origin_server_ts": 5_000,
                "content": {
                    "m.relates_to": {
                        "rel_type": "m.annotation",
                        "event_id": codec.format_event(ev_thread_root),
                        "key": "👍"
                    }
                }
            }
        ],
        "end": "stalled-tok"
    })
    .to_string();

    let cancel_chunk_json = serde_json::json!({
        "chunk": [
            {
                "type": "m.room.message",
                "event_id": codec.format_event(ev_cancel_msg),
                "sender": peer_mxid,
                "origin_server_ts": 6_000,
                "content": { "msgtype": "m.text", "body": "msg during cancel" }
            }
        ]
    })
    .to_string();

    let rcpt_s = receipt_paths.clone();
    let rm_s = read_markers_sent.clone();
    let ch_in = cancel_hist_entered.clone();
    let ch_rel = cancel_hist_release.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let rcpt = rcpt_s.clone();
            let rm = rm_s.clone();
            let ch_in = ch_in.clone();
            let ch_rel = ch_rel.clone();
            let thread_room_key = thread_room_key.clone();
            let stalled_room_key = stalled_room_key.clone();
            let cancel_room_key = cancel_room_key.clone();
            let thread_chunk_json = thread_chunk_json.clone();
            let stalled_chunk_json = stalled_chunk_json.clone();
            let cancel_chunk_json = cancel_chunk_json.clone();
            tokio::spawn(async move {
                let mut raw = Vec::new();
                let mut tmp = [0u8; 4096];
                let header_end = loop {
                    let n = socket.read(&mut tmp).await.unwrap_or(0);
                    if n == 0 {
                        return;
                    }
                    raw.extend_from_slice(&tmp[..n]);
                    if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                        break pos + 4;
                    }
                };
                let header_str = String::from_utf8_lossy(&raw[..header_end]).to_string();
                let first_line = header_str.lines().next().unwrap_or("");
                let path = first_line.split_whitespace().nth(1).unwrap_or("");
                let content_len: usize = header_str
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("content-length")
                            .then(|| v.trim().parse().ok())
                            .flatten()
                    })
                    .unwrap_or(0);
                while raw.len().saturating_sub(header_end) < content_len {
                    let n = socket.read(&mut tmp).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw.extend_from_slice(&tmp[..n]);
                }
                let req_body = String::from_utf8_lossy(&raw[header_end..]).to_string();

                let (status, resp_body) = if path.contains("/receipt/") {
                    rcpt.lock().unwrap().push(path.to_string());
                    // Mirror server-go rejecting `thread_id: "main"` on a thread reply.
                    (
                        "400 Bad Request",
                        r#"{"errcode":"M_INVALID_PARAM"}"#.to_string(),
                    )
                } else if path.contains("/read_markers") {
                    rm.lock().unwrap().push((path.to_string(), req_body));
                    ("200 OK", "{}".to_string())
                } else if path.contains("/account_data/m.fully_read") {
                    ("404 Not Found", "{}".to_string())
                } else if path.contains("/messages") && path.contains(&thread_room_key) {
                    ("200 OK", thread_chunk_json)
                } else if path.contains("/messages") && path.contains(&stalled_room_key) {
                    ("200 OK", stalled_chunk_json)
                } else if path.contains("/messages") && path.contains(&cancel_room_key) {
                    ch_in.notify_one();
                    ch_rel.notified().await;
                    ("200 OK", cancel_chunk_json)
                } else {
                    ("200 OK", "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    resp_body.len(),
                    resp_body
                );
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.shutdown().await;
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let cfg = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        server_name.clone(),
        dir.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(cfg, Arc::new(InMemorySecureStore::default())).unwrap());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: server_name.clone(),
            actor_id,
            matrix_user_id: codec.format_user(actor_id),
            device_id: DeviceId("DEV-R8".into()),
            access_token: "tok-r8".into(),
            refresh_token: None,
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();

    let acct_dir = alkemio_core::account_storage_dir(
        dir.path(),
        &base,
        &base.join("/graphql").unwrap(),
        &server_name,
        actor_id,
    );
    let store = alkemio_store::LocalStore::open(&acct_dir, 4 * 1024 * 1024).unwrap();

    let make_room =
        |id: RoomId, title: &str, unread: u32, ts: Option<i64>| alkemio_domain::RoomSummary {
            id,
            matrix_room_id: codec.format_room(id),
            kind: alkemio_domain::RoomKind::Direct,
            title: title.into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "R8".into(),
            avatar_color_index: 0,
            unread_count: unread,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: ts,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: true,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        };

    // Finding #1: Latest event in room is a thread reply -> `mark_room_as_read` MUST use
    // unthreaded `/read_markers` (NEVER `/receipt/` with `thread_id: "main"` which server-go rejects).
    store
        .upsert_room(&make_room(room_thread, "Thread Tail", 1, Some(4_500)))
        .unwrap();
    assert!(engine.mark_room_as_read(room_thread).await.unwrap());
    assert!(
        receipt_paths.lock().unwrap().is_empty(),
        "mark_room_as_read must not send /receipt/ with thread_id:main for thread replies"
    );
    let rm_thread = read_markers_sent
        .lock()
        .unwrap()
        .iter()
        .find(|(p, _)| p.contains(&room_thread.0.to_string()))
        .map(|(_, b)| b.clone())
        .expect("unthreaded /read_markers posted for thread reply");
    let rm_thread_json: serde_json::Value = serde_json::from_str(&rm_thread).unwrap();
    assert_eq!(
        rm_thread_json["m.read"],
        codec.format_event(ev_thread_reply)
    );
    assert_eq!(
        rm_thread_json["m.fully_read"],
        codec.format_event(ev_thread_reply)
    );
    let thread_after = store.get_room(room_thread).unwrap().unwrap();
    assert_eq!(thread_after.unread_count, 0);
    assert!(!thread_after.is_marked_unread);

    // Finding #4: Repeated `end` pagination cursor MUST error and preserve `is_marked_unread`!
    store
        .upsert_room(&make_room(room_stalled, "Stalled Cursor", 0, None))
        .unwrap();
    let stalled_res = engine.mark_room_as_read(room_stalled).await;
    assert!(
        matches!(
            stalled_res,
            Err(alkemio_domain::DomainError::Unavailable(_))
        ),
        "stalled pagination cursor must fail instead of treating room as empty, got {stalled_res:?}"
    );
    assert!(
        store
            .get_room(room_stalled)
            .unwrap()
            .unwrap()
            .is_marked_unread,
        "stalled pagination must preserve manual unread state"
    );

    // Finding #2: Cancelling/shutting down during an in-flight `/messages` fetch MUST abort and
    // NEVER post `/read_markers` on the retired runtime!
    store
        .upsert_room(&make_room(room_cancel, "Cancelled History", 1, Some(6_000)))
        .unwrap();
    let eng_cancel = engine.clone();
    let cancel_task = tokio::spawn(async move { eng_cancel.mark_room_as_read(room_cancel).await });
    cancel_hist_entered.notified().await;
    engine.shutdown().await.unwrap();
    cancel_hist_release.notify_one();
    let cancel_res = cancel_task.await.unwrap();
    assert!(
        matches!(cancel_res, Err(alkemio_domain::DomainError::Unavailable(_))),
        "cancelled mark_room_as_read must return Unavailable, got {cancel_res:?}"
    );
    assert!(
        !read_markers_sent
            .lock()
            .unwrap()
            .iter()
            .any(|(p, _)| p.contains(&room_cancel.0.to_string())),
        "retired runtime must never post /read_markers after cancellation"
    );

    srv.abort();
}

#[tokio::test]
async fn wp_m3b_round9_mark_room_as_read_reset_before_post_and_cancel_during_read_markers() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let server_name = "alkem.io".to_string();
    let codec = alkemio_domain::MatrixIdCodec::new(&server_name).unwrap();
    let actor_id = ActorId(Uuid::new_v4());
    let peer_id = ActorId(Uuid::new_v4());

    let room_reset = RoomId(Uuid::new_v4());
    let ev_post_reset = MessageId(Uuid::new_v4());
    let room_post_cancel = RoomId(Uuid::new_v4());
    let ev_cached_sent = MessageId(Uuid::new_v4());

    let read_markers_sent: Arc<std::sync::Mutex<Vec<String>>> =
        Arc::new(std::sync::Mutex::new(Vec::new()));
    let reset_hist_entered = Arc::new(tokio::sync::Notify::new());
    let reset_hist_release = Arc::new(tokio::sync::Notify::new());
    let post_rm_entered = Arc::new(tokio::sync::Notify::new());
    let post_rm_release = Arc::new(tokio::sync::Notify::new());

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}/")).unwrap();

    let peer_mxid = codec.format_user(peer_id);
    let reset_room_key = room_reset.0.to_string();
    let post_cancel_room_key = room_post_cancel.0.to_string();
    let post_reset_chunk = serde_json::json!({
        "chunk": [
            {
                "type": "m.room.message",
                "event_id": codec.format_event(ev_post_reset),
                "sender": peer_mxid,
                "origin_server_ts": 9_000,
                "content": { "msgtype": "m.text", "body": "post-reset msg" }
            }
        ]
    })
    .to_string();

    let rm_s = read_markers_sent.clone();
    let rh_in = reset_hist_entered.clone();
    let rh_rel = reset_hist_release.clone();
    let pm_in = post_rm_entered.clone();
    let pm_rel = post_rm_release.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let rm = rm_s.clone();
            let rh_in = rh_in.clone();
            let rh_rel = rh_rel.clone();
            let pm_in = pm_in.clone();
            let pm_rel = pm_rel.clone();
            let reset_room_key = reset_room_key.clone();
            let post_cancel_room_key = post_cancel_room_key.clone();
            let post_reset_chunk = post_reset_chunk.clone();
            tokio::spawn(async move {
                let mut raw = Vec::new();
                let mut tmp = [0u8; 4096];
                let header_end = loop {
                    let n = socket.read(&mut tmp).await.unwrap_or(0);
                    if n == 0 {
                        return;
                    }
                    raw.extend_from_slice(&tmp[..n]);
                    if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                        break pos + 4;
                    }
                };
                let header_str = String::from_utf8_lossy(&raw[..header_end]).to_string();
                let first_line = header_str.lines().next().unwrap_or("");
                let path = first_line.split_whitespace().nth(1).unwrap_or("");
                let content_len: usize = header_str
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("content-length")
                            .then(|| v.trim().parse().ok())
                            .flatten()
                    })
                    .unwrap_or(0);
                while raw.len().saturating_sub(header_end) < content_len {
                    let n = socket.read(&mut tmp).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw.extend_from_slice(&tmp[..n]);
                }

                let (status, resp_body) =
                    if path.contains("/read_markers") && path.contains(&post_cancel_room_key) {
                        rm.lock().unwrap().push(path.to_string());
                        pm_in.notify_one();
                        pm_rel.notified().await;
                        ("200 OK", "{}".to_string())
                    } else if path.contains("/read_markers") {
                        rm.lock().unwrap().push(path.to_string());
                        ("200 OK", "{}".to_string())
                    } else if path.contains("/messages") && path.contains(&reset_room_key) {
                        rh_in.notify_one();
                        rh_rel.notified().await;
                        ("200 OK", post_reset_chunk)
                    } else {
                        ("200 OK", "{}".to_string())
                    };
                let resp = format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    resp_body.len(),
                    resp_body
                );
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.shutdown().await;
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let cfg = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        server_name.clone(),
        dir.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(cfg, Arc::new(InMemorySecureStore::default())).unwrap());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: server_name.clone(),
            actor_id,
            matrix_user_id: codec.format_user(actor_id),
            device_id: DeviceId("DEV-R9".into()),
            access_token: "tok-r9".into(),
            refresh_token: None,
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();

    let acct_dir = alkemio_core::account_storage_dir(
        dir.path(),
        &base,
        &base.join("/graphql").unwrap(),
        &server_name,
        actor_id,
    );
    let store = alkemio_store::LocalStore::open(&acct_dir, 4 * 1024 * 1024).unwrap();

    let make_room =
        |id: RoomId, title: &str, unread: u32, ts: Option<i64>| alkemio_domain::RoomSummary {
            id,
            matrix_room_id: codec.format_room(id),
            kind: alkemio_domain::RoomKind::Direct,
            title: title.into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "R9".into(),
            avatar_color_index: 0,
            unread_count: unread,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: ts,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: true,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        };

    // Finding #2: Room resets while `/messages` is in flight -> `/messages` returns a post-reset
    // message -> `mark_room_as_read` MUST re-check the room generation BEFORE dispatching
    // `/read_markers`, return `Ok(false)`, and send ZERO `/read_markers` requests!
    store
        .upsert_room(&make_room(room_reset, "Reset Mid-History", 1, Some(8_000)))
        .unwrap();
    let eng_reset = engine.clone();
    let reset_task = tokio::spawn(async move { eng_reset.mark_room_as_read(room_reset).await });
    reset_hist_entered.notified().await;
    store
        .reset_room_conversation_cache(room_reset, None)
        .unwrap();
    reset_hist_release.notify_one();
    let reset_res = reset_task.await.unwrap().unwrap();
    assert!(
        !reset_res,
        "stale mark_room_as_read after room reset must return false"
    );
    assert!(
        !read_markers_sent
            .lock()
            .unwrap()
            .iter()
            .any(|p| p.contains(&room_reset.0.to_string())),
        "stale mark_room_as_read must NEVER dispatch /read_markers into a reset room"
    );

    // Finding #1: Cancellation/shutdown while `POST /read_markers` is stalled MUST abort
    // immediately (WITHOUT waiting for `post_rm_release`!) and return `Unavailable`.
    store
        .upsert_room(&make_room(
            room_post_cancel,
            "Cancel Mid-POST",
            1,
            Some(5_000),
        ))
        .unwrap();
    store
        .upsert_message(&alkemio_domain::TimelineItem {
            id: ev_cached_sent,
            matrix_event_id: codec.format_event(ev_cached_sent),
            room_id: room_post_cancel,
            sender_id: peer_id,
            sender_name: Some("Peer".into()),
            sender_avatar_mxc: None,
            sender_avatar_monogram: "P".into(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 5_000,
            content: alkemio_domain::MessageContent::Text(MessageBody {
                plain: "cached server msg".into(),
                html: None,
                mentions: Mentions::default(),
            }),
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![],
            send_state: alkemio_domain::SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        })
        .unwrap();

    let eng_post = engine.clone();
    let post_task = tokio::spawn(async move { eng_post.mark_room_as_read(room_post_cancel).await });
    post_rm_entered.notified().await;
    engine.shutdown().await.unwrap();
    // Intentionally DO NOT notify `post_rm_release` yet: `post_task` must abort immediately!
    let post_res = tokio::time::timeout(std::time::Duration::from_secs(2), post_task)
        .await
        .expect("mark_room_as_read must abort stalled /read_markers immediately on shutdown")
        .unwrap();
    assert!(
        matches!(post_res, Err(alkemio_domain::DomainError::Unavailable(_))),
        "cancelled /read_markers POST must return Unavailable, got {post_res:?}"
    );
    post_rm_release.notify_one();

    srv.abort();
}

#[tokio::test]
async fn mark_read_aborts_before_read_markers_when_vc_reset_runs_during_receipt() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use tokio::sync::Notify;

    let server_name = "alkem.io".to_string();
    let codec = MatrixIdCodec::new(server_name.clone()).unwrap();
    let actor_id = ActorId(Uuid::new_v4());
    let room_vc_live = RoomId(Uuid::new_v4());
    let room_vc_cache = RoomId(Uuid::new_v4());
    let room_missing = RoomId(Uuid::new_v4());
    let room_leave = RoomId(Uuid::new_v4());
    let pre_reset_ev_live = MessageId(Uuid::new_v4());
    let pre_reset_ev_cache = MessageId(Uuid::new_v4());
    let missing_ev = MessageId(Uuid::new_v4());
    let leave_ev = MessageId(Uuid::new_v4());

    let receipt_live_entered = Arc::new(Notify::new());
    let receipt_live_release = Arc::new(Notify::new());
    let receipt_cache_entered = Arc::new(Notify::new());
    let receipt_cache_release = Arc::new(Notify::new());
    let leave_rm_entered = Arc::new(Notify::new());
    let leave_rm_release = Arc::new(Notify::new());
    let receipts_sent: Arc<std::sync::Mutex<Vec<String>>> =
        Arc::new(std::sync::Mutex::new(Vec::new()));
    let read_markers_sent: Arc<std::sync::Mutex<Vec<String>>> =
        Arc::new(std::sync::Mutex::new(Vec::new()));

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();

    let live_key = room_vc_live.0.to_string();
    let cache_key = room_vc_cache.0.to_string();
    let leave_key = room_leave.0.to_string();
    let rl_in = receipt_live_entered.clone();
    let rl_rel = receipt_live_release.clone();
    let rc_in = receipt_cache_entered.clone();
    let rc_rel = receipt_cache_release.clone();
    let lr_in = leave_rm_entered.clone();
    let lr_rel = leave_rm_release.clone();
    let rcpt_s = receipts_sent.clone();
    let rm_s = read_markers_sent.clone();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let live_key = live_key.clone();
            let cache_key = cache_key.clone();
            let leave_key = leave_key.clone();
            let rl_in = rl_in.clone();
            let rl_rel = rl_rel.clone();
            let rc_in = rc_in.clone();
            let rc_rel = rc_rel.clone();
            let lr_in = lr_in.clone();
            let lr_rel = lr_rel.clone();
            let rcpt = rcpt_s.clone();
            let rm = rm_s.clone();
            tokio::spawn(async move {
                let mut raw = Vec::new();
                let mut tmp = [0u8; 4096];
                let header_end = loop {
                    let n = socket.read(&mut tmp).await.unwrap_or(0);
                    if n == 0 {
                        return;
                    }
                    raw.extend_from_slice(&tmp[..n]);
                    if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                        break pos + 4;
                    }
                };
                let header_str = String::from_utf8_lossy(&raw[..header_end]).to_string();
                let first_line = header_str.lines().next().unwrap_or("");
                let path = first_line.split_whitespace().nth(1).unwrap_or("");
                let content_len: usize = header_str
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        k.eq_ignore_ascii_case("content-length")
                            .then(|| v.trim().parse().ok())
                            .flatten()
                    })
                    .unwrap_or(0);
                while raw.len().saturating_sub(header_end) < content_len {
                    let n = socket.read(&mut tmp).await.unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw.extend_from_slice(&tmp[..n]);
                }

                let (status, resp_body) = if path.contains("/graphql") {
                    (
                        "200 OK",
                        r#"{"data":{"resetConversation":true}}"#.to_string(),
                    )
                } else if path.contains("/receipt/") && path.contains(&live_key) {
                    rcpt.lock().unwrap().push(path.to_string());
                    rl_in.notify_one();
                    rl_rel.notified().await;
                    ("200 OK", "{}".to_string())
                } else if path.contains("/receipt/") && path.contains(&cache_key) {
                    rcpt.lock().unwrap().push(path.to_string());
                    rc_in.notify_one();
                    rc_rel.notified().await;
                    ("200 OK", "{}".to_string())
                } else if path.contains("/receipt/") {
                    rcpt.lock().unwrap().push(path.to_string());
                    ("200 OK", "{}".to_string())
                } else if path.contains("/read_markers") && path.contains(&leave_key) {
                    lr_in.notify_one();
                    lr_rel.notified().await;
                    ("200 OK", "{}".to_string())
                } else if path.contains("/read_markers") {
                    rm.lock().unwrap().push(path.to_string());
                    ("200 OK", "{}".to_string())
                } else {
                    ("200 OK", "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    resp_body.len(),
                    resp_body
                );
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.shutdown().await;
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let cfg = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        server_name.clone(),
        dir.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(cfg, Arc::new(InMemorySecureStore::default())).unwrap());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: server_name.clone(),
            actor_id,
            matrix_user_id: codec.format_user(actor_id),
            device_id: DeviceId("DEV-R72".into()),
            access_token: "tok-r72".into(),
            refresh_token: None,
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();

    let acct_dir = alkemio_core::account_storage_dir(
        dir.path(),
        &base,
        &base.join("/graphql").unwrap(),
        &server_name,
        actor_id,
    );
    let store = alkemio_store::LocalStore::open(&acct_dir, 4 * 1024 * 1024).unwrap();

    let make_vc_room = |id: RoomId, title: &str| alkemio_domain::RoomSummary {
        id,
        matrix_room_id: codec.format_room(id),
        kind: alkemio_domain::RoomKind::Direct,
        title: title.into(),
        topic: None,
        avatar_mxc: None,
        avatar_monogram: "VC".into(),
        avatar_color_index: 0,
        unread_count: 1,
        highlight_count: 0,
        last_message_id: None,
        last_message_preview: None,
        last_message_ts_ms: Some(1_000),
        typing_actors: vec![],
        typing_names: Vec::new(),
        is_pinned: false,
        is_muted: false,
        is_archived: false,
        is_marked_unread: false,
        draft_text: None,
        peer_presence: None,
        fully_read_event_id: None,
        fully_read_up_to_ts_ms: None,
        peer_read_event_id: None,
        peer_read_up_to_ts_ms: None,
        direct_peer_id: None,
        is_virtual_contributor: true,
        active_call_id: None,
        active_call_participants: vec![],
        active_call_memberships: vec![],
        folder_ids: Vec::new(),
        context: None,
        capabilities: alkemio_domain::RoomCapabilities::default(),
    };

    // (1) Full VC reset while `/receipt` is in flight aborts `mark_read` immediately and NEVER
    // sends `/read_markers` for the pre-reset event.
    store
        .upsert_room(&make_vc_room(room_vc_live, "VC Live Reset"))
        .unwrap();
    let eng_live = engine.clone();
    let live_task = tokio::spawn(async move {
        eng_live
            .mark_read(room_vc_live, pre_reset_ev_live, false, None)
            .await
    });
    receipt_live_entered.notified().await;
    engine
        .reset_virtual_contributor_conversation(room_vc_live)
        .await
        .unwrap();
    tokio::time::timeout(std::time::Duration::from_secs(2), live_task)
        .await
        .expect("mark_read must abort stalled /receipt immediately when VC reset runs")
        .unwrap()
        .unwrap();
    receipt_live_release.notify_one();

    // (2) Even if `/receipt` already completed after `membership_gen` bumped (cache reset),
    // the pre-`/read_markers` fence MUST still skip `/read_markers`.
    store
        .upsert_room(&make_vc_room(room_vc_cache, "VC Cache Reset"))
        .unwrap();
    let eng_cache = engine.clone();
    let cache_task = tokio::spawn(async move {
        eng_cache
            .mark_read(room_vc_cache, pre_reset_ev_cache, false, None)
            .await
    });
    receipt_cache_entered.notified().await;
    store
        .reset_room_conversation_cache(room_vc_cache, None)
        .unwrap();
    receipt_cache_release.notify_one();
    cache_task.await.unwrap().unwrap();

    assert!(
        read_markers_sent.lock().unwrap().is_empty(),
        "stale pre-reset mark_read must NEVER dispatch /read_markers: {:?}",
        read_markers_sent.lock().unwrap()
    );

    // (3) Round 73 Finding #1 & Round 74 Finding #4: Absent room row at `mark_read` entry sends
    // ZERO `/receipt` and ZERO `/read_markers` requests for BOTH main-timeline and thread receipts.
    let before_rcpt_count = receipts_sent.lock().unwrap().len();
    engine
        .mark_read(room_missing, missing_ev, false, None)
        .await
        .unwrap();
    engine
        .mark_read(
            room_missing,
            missing_ev,
            false,
            Some(MessageId(Uuid::new_v4())),
        )
        .await
        .unwrap();
    assert_eq!(
        receipts_sent.lock().unwrap().len(),
        before_rcpt_count,
        "mark_read for an absent room row (main or thread) must not dispatch /receipt"
    );
    assert!(
        read_markers_sent.lock().unwrap().is_empty(),
        "mark_read for an absent room row must not dispatch /read_markers"
    );

    // (4) Round 73 Finding #2: `leave_room` immediately signals `room_reset_rx` and aborts an
    // in-flight `mark_read` whose `/read_markers` HTTP future is stalled (without waiting for
    // `leave_rm_release`).
    store
        .upsert_room(&make_vc_room(room_leave, "Leave Mid-ReadMarkers"))
        .unwrap();
    let eng_leave = engine.clone();
    let leave_mr_task =
        tokio::spawn(async move { eng_leave.mark_read(room_leave, leave_ev, false, None).await });
    leave_rm_entered.notified().await;
    engine.leave_room(room_leave).await.unwrap();
    tokio::time::timeout(std::time::Duration::from_secs(2), leave_mr_task)
        .await
        .expect("leave_room must abort stalled /read_markers future immediately")
        .unwrap()
        .unwrap();
    leave_rm_release.notify_one();

    engine.shutdown().await.unwrap();
    srv.abort();
}

#[tokio::test]
async fn open_or_create_direct_reuses_cached_unarchives_and_resolves_duplicate_race() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let me = ActorId(Uuid::new_v4());
    let peer_active = ActorId(Uuid::new_v4());
    let peer_archived = ActorId(Uuid::new_v4());
    let peer_race = ActorId(Uuid::new_v4());
    let peer_lookup_503 = ActorId(Uuid::new_v4());
    let peer_forbidden = ActorId(Uuid::new_v4());
    let peer_new = ActorId(Uuid::new_v4());

    let room_active = RoomId(Uuid::new_v4());
    let room_archived = RoomId(Uuid::new_v4());
    let room_race = RoomId(Uuid::new_v4());
    let room_new = RoomId(Uuid::new_v4());

    let peer_race_mxid = codec.format_user(peer_race);
    let peer_lookup_503_mxid = codec.format_user(peer_lookup_503);
    let peer_forbidden_mxid = codec.format_user(peer_forbidden);
    let peer_new_mxid = codec.format_user(peer_new);
    let room_race_mxid = codec.format_room(room_race);
    let room_new_mxid = codec.format_room(room_new);
    let fail_m_direct = Arc::new(AtomicBool::new(false));
    let fail_m_direct_h = fail_m_direct.clone();

    let (base, recorded) = spawn_mock(move |req| {
        if req.method == "DELETE" && req.path.ends_with("/tags/m.lowpriority") {
            (200, b"{}".to_vec())
        } else if req.method == "POST" && req.path == "/_matrix/client/v3/createRoom" {
            if req.body.contains(&peer_race_mxid) || req.body.contains(&peer_lookup_503_mxid) {
                (
                    403,
                    serde_json::to_vec(&json!({
                        "errcode": "M_FORBIDDEN",
                        "error": "direct conversation already exists"
                    }))
                    .unwrap(),
                )
            } else if req.body.contains(&peer_forbidden_mxid) {
                (
                    403,
                    serde_json::to_vec(&json!({
                        "errcode": "M_FORBIDDEN",
                        "error": "recipient is not accepting new messages"
                    }))
                    .unwrap(),
                )
            } else if req.body.contains(&peer_new_mxid) {
                (
                    200,
                    serde_json::to_vec(&json!({ "room_id": room_new_mxid })).unwrap(),
                )
            } else {
                (500, b"{\"errcode\":\"M_UNKNOWN\"}".to_vec())
            }
        } else if req.method == "GET" && req.path.ends_with("/account_data/m.direct") {
            if fail_m_direct_h.load(Ordering::SeqCst) {
                return (
                    503,
                    b"{\"errcode\":\"M_UNKNOWN\",\"error\":\"busy\"}".to_vec(),
                );
            }
            let body = serde_json::to_vec(&json!({
                peer_race_mxid.clone(): [room_race_mxid]
            }))
            .unwrap();
            (200, body)
        } else {
            (200, b"{}".to_vec())
        }
    })
    .await;

    let tmp = tempfile::tempdir().unwrap();
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine = MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId(Uuid::new_v4().to_string()),
            access_token: "tok-direct-open".into(),
            refresh_token: None,
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();

    let acct_dir = alkemio_core::account_storage_dir(
        tmp.path(),
        &base,
        &base.join("/graphql").unwrap(),
        "alkem.io",
        me,
    );
    let store = alkemio_store::LocalStore::open(&acct_dir, 4 * 1024 * 1024).unwrap();
    let make_dm = |id: RoomId, peer: ActorId, archived: bool| alkemio_domain::RoomSummary {
        id,
        matrix_room_id: codec.format_room(id),
        kind: alkemio_domain::RoomKind::Direct,
        title: "Person".into(),
        topic: None,
        avatar_mxc: None,
        avatar_monogram: "PE".into(),
        avatar_color_index: 0,
        unread_count: 0,
        highlight_count: 0,
        last_message_id: None,
        last_message_preview: None,
        last_message_ts_ms: Some(1_000),
        typing_actors: vec![],
        typing_names: Vec::new(),
        is_pinned: false,
        is_muted: false,
        is_archived: archived,
        is_marked_unread: false,
        draft_text: None,
        peer_presence: None,
        fully_read_event_id: None,
        fully_read_up_to_ts_ms: None,
        peer_read_event_id: None,
        peer_read_up_to_ts_ms: None,
        direct_peer_id: Some(peer),
        is_virtual_contributor: false,
        active_call_id: None,
        active_call_participants: vec![],
        active_call_memberships: vec![],
        folder_ids: Vec::new(),
        context: None,
        capabilities: alkemio_domain::RoomCapabilities::default(),
    };

    store
        .upsert_room(&make_dm(room_active, peer_active, false))
        .unwrap();
    store
        .upsert_room(&make_dm(room_archived, peer_archived, true))
        .unwrap();

    // 1. Cached active chat returns immediately without hitting `/createRoom`.
    assert_eq!(
        engine.open_or_create_direct(peer_active).await.unwrap(),
        room_active
    );
    assert!(
        recorded
            .lock()
            .unwrap()
            .iter()
            .all(|r| r.path != "/_matrix/client/v3/createRoom")
    );

    // 2. Cached archived chat unarchives (`DELETE .../tags/m.lowpriority`) and returns existing ID.
    assert_eq!(
        engine.open_or_create_direct(peer_archived).await.unwrap(),
        room_archived
    );
    assert!(
        !store.get_room(room_archived).unwrap().unwrap().is_archived,
        "archived direct chat must be unarchived when reopened"
    );
    assert!(
        recorded
            .lock()
            .unwrap()
            .iter()
            .any(|r| r.method == "DELETE" && r.path.ends_with("/tags/m.lowpriority"))
    );

    // 3. Uncached duplicate race (`403 direct conversation already exists`) resolves via `m.direct`
    //    and idempotently unarchives on the server without fabricating synthetic SQLite rows.
    let before_unarchive_count = recorded
        .lock()
        .unwrap()
        .iter()
        .filter(|r| r.method == "DELETE" && r.path.ends_with("/tags/m.lowpriority"))
        .count();
    assert_eq!(
        engine.open_or_create_direct(peer_race).await.unwrap(),
        room_race
    );
    assert!(
        recorded
            .lock()
            .unwrap()
            .iter()
            .any(|r| r.method == "GET" && r.path.ends_with("/account_data/m.direct"))
    );
    let after_unarchive_count = recorded
        .lock()
        .unwrap()
        .iter()
        .filter(|r| r.method == "DELETE" && r.path.ends_with("/tags/m.lowpriority"))
        .count();
    assert_eq!(
        after_unarchive_count,
        before_unarchive_count + 1,
        "uncached m.direct room must be idempotently unarchived"
    );
    assert!(
        store.get_room(room_race).unwrap().is_none(),
        "Sliding Sync remains the sole authoritative writer of cached room summaries"
    );

    // 3b. Transient 503 during `m.direct` lookup propagates `Unavailable`, NOT `Forbidden`.
    fail_m_direct.store(true, Ordering::SeqCst);
    let lookup_err = engine
        .open_or_create_direct(peer_lookup_503)
        .await
        .unwrap_err();
    assert!(
        matches!(lookup_err, DomainError::Unavailable(_)),
        "expected Unavailable on m.direct 503, got {lookup_err:?}"
    );
    fail_m_direct.store(false, Ordering::SeqCst);

    // 4. Unrelated 403 error is preserved and NOT swallowed.
    let err = engine
        .open_or_create_direct(peer_forbidden)
        .await
        .unwrap_err();
    assert!(matches!(err, DomainError::Forbidden(_)));

    // 5. Genuine new chat creates normally via `POST /createRoom`.
    assert_eq!(
        engine.open_or_create_direct(peer_new).await.unwrap(),
        room_new
    );

    engine.shutdown().await.unwrap();
}

#[tokio::test]
async fn open_or_create_direct_rejects_departed_or_rejoined_membership_during_unarchive() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();

    let me = ActorId(Uuid::new_v4());
    let peer = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();

    let unarchive_entered = Arc::new(tokio::sync::Notify::new());
    let release_unarchive = Arc::new(tokio::sync::Notify::new());
    let put_entered = Arc::new(tokio::sync::Notify::new());
    let server_archived = Arc::new(AtomicBool::new(true));
    let tag_ops: Arc<Mutex<Vec<&'static str>>> = Arc::new(Mutex::new(Vec::new()));
    let unarchive_entered_s = unarchive_entered.clone();
    let release_unarchive_s = release_unarchive.clone();
    let put_entered_s = put_entered.clone();
    let server_archived_s = server_archived.clone();
    let tag_ops_s = tag_ops.clone();

    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let unarchive_entered = unarchive_entered_s.clone();
            let release_unarchive = release_unarchive_s.clone();
            let put_entered = put_entered_s.clone();
            let server_archived = server_archived_s.clone();
            let tag_ops = tag_ops_s.clone();
            tokio::spawn(async move {
                let mut buf = [0u8; 4096];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                if n == 0 {
                    return;
                }
                let raw = String::from_utf8_lossy(&buf[..n]);
                let first_line = raw.lines().next().unwrap_or("");
                let (status, body) = if first_line.starts_with("DELETE ")
                    && first_line.contains("/tags/m.lowpriority")
                {
                    unarchive_entered.notify_one();
                    release_unarchive.notified().await;
                    tag_ops.lock().unwrap().push("DELETE");
                    server_archived.store(false, Ordering::SeqCst);
                    ("200 OK", "{}")
                } else if first_line.starts_with("PUT ")
                    && first_line.contains("/tags/m.lowpriority")
                {
                    put_entered.notify_one();
                    tag_ops.lock().unwrap().push("PUT");
                    server_archived.store(true, Ordering::SeqCst);
                    ("200 OK", "{}")
                } else if first_line.starts_with("POST ") && first_line.contains("/leave") {
                    tag_ops.lock().unwrap().push("LEAVE");
                    ("200 OK", "{}")
                } else if first_line.starts_with("PUT ") && first_line.contains("/send/") {
                    (
                        "403 Forbidden",
                        r#"{"errcode":"M_FORBIDDEN","error":"HTTP 403 raw protocol error"}"#,
                    )
                } else {
                    ("200 OK", "{}")
                };
                let resp = format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );
    let engine =
        Arc::new(MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId(Uuid::new_v4().to_string()),
            access_token: "tok-unarchive-gen".into(),
            refresh_token: None,
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();

    let acct_dir = alkemio_core::account_storage_dir(
        tmp.path(),
        &base,
        &base.join("/graphql").unwrap(),
        "alkem.io",
        me,
    );
    let store = alkemio_store::LocalStore::open(&acct_dir, 4 * 1024 * 1024).unwrap();
    let archived_dm = alkemio_domain::RoomSummary {
        id: room_id,
        matrix_room_id: codec.format_room(room_id),
        kind: alkemio_domain::RoomKind::Direct,
        title: "Maya Lin".into(),
        topic: None,
        avatar_mxc: None,
        avatar_monogram: "ML".into(),
        avatar_color_index: 0,
        unread_count: 0,
        highlight_count: 0,
        last_message_id: None,
        last_message_preview: None,
        last_message_ts_ms: Some(1_000),
        typing_actors: vec![],
        typing_names: Vec::new(),
        is_pinned: false,
        is_muted: false,
        is_archived: true,
        is_marked_unread: false,
        draft_text: None,
        peer_presence: None,
        fully_read_event_id: None,
        fully_read_up_to_ts_ms: None,
        peer_read_event_id: None,
        peer_read_up_to_ts_ms: None,
        direct_peer_id: Some(peer),
        is_virtual_contributor: false,
        active_call_id: None,
        active_call_participants: vec![],
        active_call_memberships: vec![],
        folder_ids: Vec::new(),
        context: None,
        capabilities: alkemio_domain::RoomCapabilities::default(),
    };
    store.upsert_room(&archived_dm).unwrap();

    // 1. Pause during `DELETE .../tags/m.lowpriority`, leave + rejoin the same room ID as archived,
    //    then release unarchive: the stale call must fail with `Unavailable` AND leave the rejoined
    //    membership's SQLite archive state untouched. (Deterministic lock-contention ordering
    //    across `leave_room`, `set_room_archived`, uncached fallback, and cache-miss is proved
    //    with zero sleeps in `alkemio-core::tests::archive_lock_deterministically_serializes_*`.)
    let engine_t = engine.clone();
    let mut open_task = tokio::spawn(async move { engine_t.open_or_create_direct(peer).await });
    tokio::select! {
        _ = unarchive_entered.notified() => {}
        res = &mut open_task => panic!("open_task exited before unarchive: {res:?}"),
    }
    store.remove_room_locally(room_id).unwrap();
    store.upsert_room(&archived_dm).unwrap();
    release_unarchive.notify_one();

    let res = open_task.await.unwrap();
    assert!(
        matches!(res, Err(DomainError::Unavailable(_))),
        "stale unarchive across leave/rejoin must return Unavailable, got {res:?}"
    );
    assert!(
        store.get_room(room_id).unwrap().unwrap().is_archived,
        "stale unarchive must not overwrite rejoined membership archive state"
    );

    // 2. Explicit `set_room_archived(true)` updates both stateful server and SQLite cleanly.
    tag_ops.lock().unwrap().clear();
    server_archived.store(false, Ordering::SeqCst);
    engine.set_room_archived(room_id, true).await.unwrap();
    assert_eq!(*tag_ops.lock().unwrap(), vec!["PUT"]);
    assert!(server_archived.load(Ordering::SeqCst));
    assert!(store.get_room(room_id).unwrap().unwrap().is_archived);
    let _ = &put_entered;

    // 3. Outbox send failure emits plain user-facing CoreEvent::Error (zero raw protocol jargon).
    let mut rx = engine.subscribe();
    engine
        .enqueue_text_message(
            room_id,
            MessageBody {
                plain: "hello".into(),
                html: None,
                mentions: Mentions::default(),
            },
            None,
            None,
        )
        .await
        .unwrap();
    let err_msg = tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            if let Ok(CoreEvent::Error { message }) = rx.recv().await {
                break message;
            }
        }
    })
    .await
    .expect("must receive CoreEvent::Error on send 403");
    assert!(
        !err_msg.contains("M_FORBIDDEN") && !err_msg.contains("HTTP "),
        "CoreEvent::Error must not leak raw protocol error text: {err_msg}"
    );
    assert!(
        err_msg.contains("permission"),
        "expected plain-language permission message, got: {err_msg}"
    );

    engine.shutdown().await.unwrap();
    srv.abort();
}

#[tokio::test]
async fn slice4_send_read_receipts_false_uses_private_read_markers_for_mark_room_as_read() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let me = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let ev_id = MessageId(Uuid::new_v4());
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let ev_wire = codec.format_event(ev_id);

    let read_markers_bodies: Arc<std::sync::Mutex<Vec<serde_json::Value>>> =
        Arc::new(std::sync::Mutex::new(Vec::new()));
    let receipt_paths: Arc<std::sync::Mutex<Vec<String>>> =
        Arc::new(std::sync::Mutex::new(Vec::new()));

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let rm_s = read_markers_bodies.clone();
    let rp_s = receipt_paths.clone();
    let ev_wire_s = ev_wire.clone();

    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut sock, _)) = listener.accept().await else {
                break;
            };
            let rm_c = rm_s.clone();
            let rp_c = rp_s.clone();
            let ev_wire_c = ev_wire_s.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 32768];
                let n = sock.read(&mut buf).await.unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                let first_line = req.lines().next().unwrap_or("");
                let path = first_line.split_whitespace().nth(1).unwrap_or("");
                let body = req.split("\r\n\r\n").nth(1).unwrap_or("");
                let resp_body = if path.contains("/read_markers") {
                    if let Ok(json_val) = serde_json::from_str::<serde_json::Value>(body) {
                        rm_c.lock().unwrap().push(json_val);
                    }
                    "{}".to_string()
                } else if path.contains("/receipt/") {
                    rp_c.lock().unwrap().push(path.to_string());
                    "{}".to_string()
                } else if path.contains("/account_data/m.fully_read") {
                    serde_json::json!({ "event_id": ev_wire_c }).to_string()
                } else {
                    "{}".to_string()
                };
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    resp_body.len(),
                    resp_body
                );
                let _ = sock.write_all(resp.as_bytes()).await;
            });
        }
    });

    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let tmp = tempfile::tempdir().unwrap();
    let engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            tmp.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: me,
            matrix_user_id: codec.format_user(me),
            device_id: DeviceId(Uuid::new_v4().to_string()),
            access_token: "tok-read-privacy".into(),
            refresh_token: None,
            expires_at_unix_secs: Some(9_999_999_999),
        })
        .await
        .unwrap();

    let account_dir = alkemio_core::account_storage_dir(
        tmp.path(),
        &base,
        &base.join("/graphql").unwrap(),
        "alkem.io",
        me,
    );
    let store = alkemio_store::LocalStore::open(&account_dir, 1024 * 1024).unwrap();
    let mut room = alkemio_domain::RoomSummary {
        id: room_id,
        matrix_room_id: codec.format_room(room_id),
        kind: alkemio_domain::RoomKind::Direct,
        title: "Privacy Room".into(),
        topic: None,
        avatar_mxc: None,
        avatar_monogram: "PR".into(),
        avatar_color_index: 0,
        unread_count: 2,
        highlight_count: 0,
        last_message_id: Some(ev_id),
        last_message_preview: Some("hello".into()),
        last_message_ts_ms: Some(1_000),
        typing_actors: vec![],
        typing_names: vec![],
        is_pinned: false,
        is_muted: false,
        is_archived: false,
        is_marked_unread: false,
        draft_text: None,
        fully_read_event_id: None,
        fully_read_up_to_ts_ms: None,
        peer_read_event_id: None,
        peer_read_up_to_ts_ms: None,
        direct_peer_id: Some(ActorId(Uuid::new_v4())),
        peer_presence: None,
        is_virtual_contributor: false,
        active_call_id: None,
        active_call_participants: vec![],
        active_call_memberships: vec![],
        folder_ids: Vec::new(),
        context: None,
        capabilities: alkemio_domain::RoomCapabilities::default(),
    };
    store.upsert_room(&room).unwrap();
    let mut msg = alkemio_domain::TimelineItem {
        id: ev_id,
        matrix_event_id: ev_wire.clone(),
        room_id,
        sender_id: ActorId(Uuid::new_v4()),
        sender_name: Some("Peer".into()),
        sender_avatar_mxc: None,
        sender_avatar_monogram: "PE".into(),
        sender_avatar_color_index: 0,
        sender_is_virtual_contributor: false,
        timestamp_ms: 1_000,
        content: MessageContent::Text(MessageBody::plain("hello")),
        is_edited: false,
        reply_to: None,
        thread_root_id: None,
        thread_summary: None,
        reactions: vec![],
        send_state: SendState::Sent,
        local_echo_id: None,
        server_ts_observed: true,
    };
    store.upsert_message(&msg).unwrap();

    // Disable public read receipts in device-local AppPreferences.
    let mut prefs = engine.app_preferences().unwrap();
    prefs.send_read_receipts = false;
    engine.update_app_preferences(prefs).await.unwrap();

    // 1. `mark_room_as_read` MUST send `m.read.private` + `m.fully_read` and ZERO public `m.read`.
    assert!(engine.mark_room_as_read(room_id).await.unwrap());
    {
        let bodies = read_markers_bodies.lock().unwrap();
        assert_eq!(bodies.len(), 1);
        assert_eq!(bodies[0]["m.fully_read"], ev_wire);
        assert_eq!(bodies[0]["m.read.private"], ev_wire);
        assert!(
            bodies[0].get("m.read").is_none(),
            "mark_room_as_read with send_read_receipts=false must not send public m.read: {:?}",
            bodies[0]
        );
    }

    // 2. `mark_read(..., private=false)` MUST ALSO upgrade to `m.read.private` and omit `m.read`.
    read_markers_bodies.lock().unwrap().clear();
    receipt_paths.lock().unwrap().clear();
    room.unread_count = 1;
    msg.timestamp_ms = 2_000;
    store.upsert_room(&room).unwrap();
    engine.mark_read(room_id, ev_id, false, None).await.unwrap();
    {
        let rpaths = receipt_paths.lock().unwrap();
        assert_eq!(rpaths.len(), 1);
        assert!(
            rpaths[0].contains("/receipt/m.read.private/"),
            "expected private receipt path, got {}",
            rpaths[0]
        );
        let bodies = read_markers_bodies.lock().unwrap();
        assert_eq!(bodies.len(), 1);
        assert_eq!(bodies[0]["m.fully_read"], ev_wire);
        assert!(
            bodies[0].get("m.read").is_none(),
            "mark_read with send_read_receipts=false must omit public m.read: {:?}",
            bodies[0]
        );
    }

    engine.shutdown().await.unwrap();
    srv.abort();
}
