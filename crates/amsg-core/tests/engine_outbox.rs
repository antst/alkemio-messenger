use std::sync::Arc;

use amsg_auth::{InMemorySecureStore, OidcConfig};
use amsg_core::{CoreEvent, EngineConfig, MessengerEngine};
use amsg_domain::{
    ActorId, AuthSession, DeviceId, MatrixIdCodec, Mentions, MessageBody, MessageContent,
    MessageId, RoomId, SendState,
};
use serde_json::json;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use url::Url;
use uuid::Uuid;

#[tokio::test]
async fn optimistic_outbox_writes_local_echo_and_promotes_to_confirmed_event() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let confirmed_id = MessageId(Uuid::now_v7());
    let confirmed_event_str = codec.format_event(confirmed_id);

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let ev_str = confirmed_event_str.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16 * 1024];
                let _ = socket.read(&mut buf).await;
                let body = serde_json::to_vec(&json!({ "event_id": ev_str })).unwrap();
                let header = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&body).await;
            });
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let config = EngineConfig::new(
        base.clone(),
        base.join("/graphql").unwrap(),
        "alkem.io",
        tmp.path().to_path_buf(),
        OidcConfig::default(),
    );

    let engine = MessengerEngine::new(config, Arc::new(InMemorySecureStore::default())).unwrap();
    let mut events = engine.subscribe();

    let actor = ActorId(Uuid::new_v4());
    engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-core-test".into()),
            access_token: "test-tok".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let room_id = RoomId(Uuid::new_v4());
    let receipt = engine
        .enqueue_text_message(
            room_id,
            MessageBody {
                plain: "Hello Telegram-style outbox!".into(),
                html: None,
                mentions: Mentions::default(),
            },
            None,
            None,
        )
        .await
        .unwrap();

    // Wait briefly for the background outbox worker to promote the local echo.
    let mut promoted = false;
    for _ in 0..20 {
        let tl = engine.cached_timeline(room_id, None, 10).unwrap();
        if tl.len() == 1 && tl[0].id == confirmed_id && tl[0].send_state == SendState::Sent {
            match &tl[0].content {
                MessageContent::Text(b) => assert_eq!(b.plain, "Hello Telegram-style outbox!"),
                other => panic!("unexpected content: {other:?}"),
            }
            promoted = true;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    }

    assert!(
        promoted,
        "local echo {} was not promoted to confirmed server event",
        receipt.local_echo_id.0
    );

    // Ensure at least one TimelineUpdated event was broadcast.
    let mut saw_timeline = false;
    while let Ok(ev) = events.try_recv() {
        if matches!(ev, CoreEvent::TimelineUpdated { room_id: rid } if rid == room_id) {
            saw_timeline = true;
        }
    }
    assert!(saw_timeline);
}
